import Foundation

/// Model Context Protocol server over stdio (newline-delimited JSON-RPC 2.0, no batches).
///
/// The main thread only reads stdin. Tool calls run one at a time on `work`; `wait_for` runs on its own
/// timer so `ping` and `notifications/cancelled` are answered while it waits. Every request can be
/// cancelled: a cancelled request gets no response. Every write to stdout goes through the serial `out`
/// queue, so messages never interleave. Memory stays bounded: requests are admitted only up to fixed
/// limits, input lines are capped, and the reader stops reading while too much output is waiting to be
/// written (a client that doesn't read stdout gets backpressure, not an ever-growing queue).
public final class MCPServer: @unchecked Sendable {
    static let supportedVersions = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
    /// Every tool response (the whole JSON-RPC line) stays within this many bytes.
    public static let maxResponseBytes = 4096
    /// Requests waiting for or running on the work queue, and pending `wait_for` calls, per session.
    static let maxQueuedCalls = 32
    static let maxPendingWaits = 8
    /// Longest accepted request id (string ids), in UTF-8 bytes.
    static let maxIDBytes = 256
    /// Longest accepted input line; longer messages are rejected unparsed.
    static let maxLineBytes = 1 << 20
    /// Output waiting to be written beyond which the reader pauses.
    static let maxPendingOutputBytes = 256 * 1024
    /// Returned by the stdin reader for a line over `maxLineBytes`.
    static let oversizedLine = "\u{0}cydeck-oversized-line"

    private let history: HistoryStore
    private let activity: ActivityStore
    private let tracks: TrackManager
    private let snapshotDelta = SnapshotDelta()
    private let sampler = SystemSampler()
    private let directory = ProcessDirectory()
    private let pid = ProcessInfo.processInfo.processIdentifier
    private let fixedName: String?
    private var agentName: String
    private var agentIdentity: (pid: Int32, token: String, name: String?)?
    private var clientName: String?
    private let connectedAt = Date()

    private let work = DispatchQueue(label: "cydeck.mcp.work", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let out = DispatchQueue(label: "cydeck.mcp.out", autoreleaseFrequency: .workItem)

    /// A request that has not been answered yet; `cancelled` suppresses its response.
    private final class Pending {
        let isWait: Bool
        var cancelled = false
        var waiter: Waiter?
        /// Cancels a subprocess the call runs (get_environment's toolchain probe).
        var token: CancelToken?
        init(isWait: Bool) { self.isWait = isWait }
    }
    private let pendingLock = NSLock()
    private var pending: [String: Pending] = [:]
    private var queuedCalls = 0
    private let shutdownLock = NSLock()
    private var didShutdown = false

    private let write: (Data) -> Void
    private let outputLock = NSCondition()
    private var pendingOutputBytes = 0

    /// `write` receives one complete message (with its trailing newline) at a time, in order.
    public init(history: HistoryStore, activity: ActivityStore, tracks: TrackManager, name: String?,
                write: @escaping (Data) -> Void = { FileHandle.standardOutput.write($0) }) {
        self.history = history
        self.activity = activity
        self.tracks = tracks
        self.fixedName = name.map { Self.cleanName($0) }
        self.agentName = self.fixedName ?? "agent"
        self.write = write
    }

    /// Where this server's tracks save their summaries.
    public var tracksHome: URL { tracks.home }

    /// Serves until `readLine` returns nil (stdin closed).
    public func run(readLine: (() -> String?)? = nil) {
        let reader = StdinLineReader(maxLine: Self.maxLineBytes)
        let next = readLine ?? { reader.next() }
        while true {
            waitForOutputRoom()
            guard let line = next() else { break }
            if line == Self.oversizedLine {
                send(errorResponse(id: NSNull(), code: -32600, message: "Invalid Request: message longer than \(Self.maxLineBytes) bytes"))
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
                send(errorResponse(id: NSNull(), code: -32700, message: "Parse error"))
                continue
            }
            if object is [Any] {
                send(errorResponse(id: NSNull(), code: -32600, message: "Invalid Request: JSON-RPC batches are not supported; send one message per line"))
            } else if let request = object as? [String: Any] {
                dispatch(request)
            } else {
                send(errorResponse(id: NSNull(), code: -32600, message: "Invalid Request: a message must be a JSON object"))
            }
        }
        shutdown()
    }

    /// Ends the session: drops pending waits without answering, lets queued calls finish, saves and
    /// stops tracks (reaping their captures), removes the presence record. Safe to call more than once
    /// and from a signal handler's queue.
    public func shutdown() {
        shutdownLock.lock(); defer { shutdownLock.unlock() }
        guard !didShutdown else { return }
        didShutdown = true
        pendingLock.lock()
        // Waits are dropped unanswered; calls already queued still run and answer.
        let waiters = pending.values.compactMap(\.waiter)
        let tokens = pending.values.compactMap(\.token)
        // Only waits that are actually waiting; a wait rejected for bad arguments is answered like any queued call.
        for (key, entry) in pending where entry.waiter != nil {
            entry.cancelled = true
            pending[key] = nil
        }
        pendingLock.unlock()
        waiters.forEach { $0.cancel() }
        // Queued calls still answer, but a slow toolchain probe doesn't hold up the exit.
        tokens.forEach { $0.cancel() }
        work.sync {}
        tracks.stopAll(reason: "session_ended")
        tracks.durations.drain()
        activity.removePresence(name: agentName, pid: pid)
        out.sync {}
    }

    // MARK: Dispatch

    /// JSON-RPC ids: a string (at most `maxIDBytes`) or an integer. MCP forbids null; booleans and
    /// fractions are not integers. Every id check (requests, responses, cancellations) uses this.
    static func validID(_ id: Any) -> Bool {
        if let n = id as? NSNumber {
            return CFGetTypeID(n) != CFBooleanGetTypeID() && !CFNumberIsFloatType(n)
        }
        if let s = id as? String { return s.utf8.count <= maxIDBytes }
        return false
    }

    /// Type-exact key for a valid id: the string "1" and the integer 1 are different requests.
    static func requestKey(_ id: Any?) -> String? {
        guard let id, validID(id) else { return nil }
        if let n = id as? NSNumber { return "n:\(n.stringValue)" }
        return "s:\(id as! String)"
    }

    private func dispatch(_ request: [String: Any]) {
        let rawID = request["id"]
        let echoID: Any = rawID.flatMap { Self.validID($0) ? $0 : nil } ?? NSNull()
        func invalid(_ why: String) { send(errorResponse(id: echoID, code: -32600, message: "Invalid Request: \(why)")) }

        guard request["jsonrpc"] as? String == "2.0" else { return invalid("jsonrpc must be \"2.0\"") }
        let hasResult = request["result"] != nil, hasError = request["error"] != nil
        guard let methodValue = request["method"] else {
            // A response (to a request we never sent): exactly one of result/error and a valid id; ignored.
            guard hasResult || hasError else { return invalid("method is required") }
            guard hasResult != hasError else { return invalid("a response has either result or error, not both") }
            guard let id = rawID, Self.validID(id) || (hasError && id is NSNull) else {
                return invalid("id must be a string (at most \(Self.maxIDBytes) bytes) or an integer")
            }
            return
        }
        guard !hasResult && !hasError else { return invalid("a request or notification can't carry result or error") }
        guard let method = methodValue as? String else { return invalid("method must be a string") }
        if let params = request["params"], !(params is [String: Any]) {
            return invalid("params must be an object")
        }
        let params = request["params"] as? [String: Any] ?? [:]

        guard let id = rawID else {
            // Notification: never answered. A cancellation names a request by a valid id of the same type.
            if method == "notifications/cancelled", let key = Self.requestKey(params["requestId"]) { cancel(key) }
            return
        }
        guard let key = Self.requestKey(id) else {
            return invalid("id must be a string (at most \(Self.maxIDBytes) bytes) or an integer")
        }

        if method == "ping" {
            send(result(id: id, [:]))
            return
        }
        // Every request counts against the limits before its arguments are looked at.
        let isWait = method == "tools/call" && params["name"] as? String == "wait_for"
        let entry = Pending(isWait: isWait)
        pendingLock.lock()
        if pending[key] != nil {
            pendingLock.unlock()
            send(errorResponse(id: id, code: -32600, message: "Invalid Request: id \(id) is already in use by a pending request"))
            return
        }
        let waits = pending.values.filter(\.isWait).count
        if isWait ? waits >= Self.maxPendingWaits : queuedCalls >= Self.maxQueuedCalls {
            pendingLock.unlock()
            send(errorResponse(id: id, code: -32000, message: isWait
                ? "too many pending wait_for calls (\(Self.maxPendingWaits)); cancel one or wait for it to finish"
                : "too many requests in progress (\(Self.maxQueuedCalls)); retry later"))
            return
        }
        pending[key] = entry
        if !isWait { queuedCalls += 1 }
        pendingLock.unlock()

        if isWait {
            startWait(id: id, key: key, entry: entry, params: params)
            return
        }
        work.async { [self] in
            let response: [String: Any]? = isCancelled(entry) ? nil : handle(method: method, id: id, params: params, entry: entry)
            pendingLock.lock()
            pending[key] = nil
            queuedCalls -= 1
            let drop = entry.cancelled
            pendingLock.unlock()
            if let response, !drop { send(response, toolCall: method == "tools/call") }
        }
    }

    private func isCancelled(_ entry: Pending) -> Bool {
        pendingLock.lock(); defer { pendingLock.unlock() }
        return entry.cancelled
    }

    /// `notifications/cancelled`: the request's response is suppressed; a pending wait stops at once.
    private func cancel(_ key: String) {
        pendingLock.lock()
        let entry = pending[key]
        entry?.cancelled = true
        if entry?.isWait == true { pending[key] = nil }
        let waiter = entry?.waiter, token = entry?.token
        pendingLock.unlock()
        waiter?.cancel()
        token?.cancel()
    }

    private func handle(method: String, id: Any, params: [String: Any], entry: Pending) -> [String: Any] {
        switch method {
        case "initialize":
            return result(id: id, initialize(params))
        case "tools/list":
            return result(id: id, ["tools": Self.tools])
        case "tools/call":
            guard let name = params["name"] as? String else {
                return errorResponse(id: id, code: -32602, message: "Invalid params: name (string) is required")
            }
            guard Self.toolNames.contains(name) else {
                return errorResponse(id: id, code: -32602, message: "Unknown tool: \(String(name.prefix(64)))")
            }
            if let a = params["arguments"], !(a is [String: Any]) {
                return errorResponse(id: id, code: -32602, message: "Invalid params: arguments must be an object")
            }
            return callTool(name: name, args: params["arguments"] as? [String: Any] ?? [:], id: id, entry: entry)
        case "resources/list":
            return result(id: id, ["resources": []])
        case "prompts/list":
            return result(id: id, ["prompts": []])
        default:
            return errorResponse(id: id, code: -32601, message: "Method not found: \(String(method.prefix(64)))")
        }
    }

    /// Client-supplied names end up in files and the app's UI: printable, at most 64 characters.
    static func cleanName(_ s: String) -> String {
        let printable = String(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init))
        var out = String(printable.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        while out.utf8.count > 128 { out.removeLast() }
        return out
    }

    static func parentIdentity(parent: () -> Int32 = getppid,
                               start: (Int32) -> UInt64? = { Proc.usage($0)?.start },
                               readName: (Int32) -> String? = Proc.name) -> (pid: Int32, token: String, name: String?)? {
        let pid = parent()
        guard pid > 1, let token = start(pid), token > 0 else { return nil }
        let name = readName(pid)
        guard parent() == pid, start(pid) == token else { return nil }
        return (pid, String(token), name)
    }

    private func initialize(_ params: [String: Any]) -> [String: Any] {
        let requested = params["protocolVersion"] as? String ?? ""
        let version = Self.supportedVersions.contains(requested) ? requested : Self.supportedVersions[2]
        if let info = params["clientInfo"] as? [String: Any], let name = info["name"] as? String {
            let cleaned = Self.cleanName(name)
            clientName = cleaned.isEmpty ? nil : cleaned
        }
        agentIdentity = Self.parentIdentity()
        agentName = activity.uniqueAgentName(fixedName ?? clientName ?? "agent", pid: pid)
        touchPresence()
        return [
            "protocolVersion": version,
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "cydeck", "version": CydeckVersion.current],
            "instructions": Self.instructions,
        ]
    }


    static let instructions = """
    Current user's processes only.
    Slow Mac, job readiness: diagnose_system
    Live readings: get_system_stats
    Rank CPU/mem: get_top_processes
    PID, name, path, port: find_processes
    Monitor over time: track_processes
    Wait for condition: wait_for
    OS, chip, toolchain: get_environment
    Past trends: get_stats_history
    Sessions, owners: get_agent_sessions
    Process tree: get_process_tree
    Simulators: get_simulator_usage
    Disk use: get_developer_storage
    Orphans: get_orphan_processes
    External devices: get_external_devices
    History needs the menu app. A wait lasts at most 55 seconds. Keep a startToken to guard against PID reuse. Structured content fits 4096 bytes. Omission counts mark trimmed lists.
    """

    private func touchPresence() {
        var presence = ActivityStore.Presence(name: agentName, pid: pid, client: clientName,
                                              connectedAt: connectedAt, lastSeen: Date(),
                                              startToken: Proc.usage(pid).map { String($0.start) })
        presence.agentPid = agentIdentity?.pid
        presence.agentStartToken = agentIdentity?.token
        presence.agentName = agentIdentity?.name
        activity.updatePresence(presence)
    }

    // MARK: Tools

    private static let portProperty: [String: Any] = ["type": "integer", "minimum": 1, "maximum": 65535]

    private static let selectorProperties: [String: [String: Any]] = [
        "pid": ["type": "integer", "minimum": 1, "description": "Process id."],
        "startToken": ["type": "string", "description": "From find_processes or get_top_processes; with pid, guards against pid reuse."],
        "name": ["type": "string", "minLength": 1, "maxLength": 64, "description": "Executable file name, case-insensitive."],
        "path": ["type": "string", "description": "Absolute executable path."],
        "match": ["type": "string", "enum": ["exact", "glob"], "default": "exact", "description": "How name/path are compared."],
        "argsContain": ["type": "string", "minLength": 1, "maxLength": 128,
                        "description": "With name or path: only processes with an argument (after argv[0]) containing this text, case-sensitive, e.g. --daemon. Processes whose arguments can't be read don't match (counted in argsUnreadable)."],
    ]

    private static let originIdentity: [String: Any] = [
        "type": "object", "required": ["pid", "startToken"], "additionalProperties": false,
        "properties": ["pid": ["type": "integer", "minimum": 1], "startToken": ["type": "string"]]
    ]

    private static let compactSelectorProperties: [String: Any] = selectorProperties.mapValues { field in
        var property = field
        property.removeValue(forKey: "description")
        return property
    }

    static let tools: [[String: Any]] = [
        [
            "name": "get_system_stats",
            "title": "System stats",
            "description": "Read current CPU, GPU, pressure, swap, disk, network, battery and thermal measurements over 0.5 s and the five CPU leaders. For a slowdown verdict use diagnose_system.",
            "inputSchema": ["type": "object", "properties": ["since": ["type": "string", "description": "Return changes since this snapshot cursor."]]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "get_top_processes",
            "title": "Top processes",
            "description": "Rank processes by CPU (percent of one core) or footprint. For one PID, name, path or listening port use find_processes.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "sort": ["type": "string", "enum": ["cpu", "memory"], "default": "cpu"],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 50, "default": 10],
                ],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "get_stats_history",
            "title": "Stats history",
            "description": "Read aggregates and evenly spaced points from the menu app's two-second history. maxPoints 0 returns window aggregates only.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "minutes": ["type": "integer", "minimum": 1, "maximum": 60, "default": 10],
                    "maxPoints": ["type": "integer", "minimum": 0, "maximum": 60, "default": 10],
                ],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "diagnose_system",
            "title": "Diagnose system",
            "description": "Explain a slowdown or assess readiness for heavy work using a one-second sample, three CPU leaders and up to four findings, severe first. Check CPU >=85%, load >=2x cores, memory pressure, thermal state, free disk <10 GiB and battery <20%.",
            "inputSchema": [
                "type": "object",
                "properties": ["purpose": ["type": "string", "enum": ["slowdown", "heavy_work"], "default": "slowdown"]],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "find_processes",
            "title": "Find processes",
            "description": "Find by one PID, name, path or listening TCP port. A missing listener does not mean a free port. probeFree can briefly prevent another bind. Results identify instances and unreadable fields.",
            "inputSchema": [
                "type": "object",
                "properties": selectorProperties.merging(["port": portProperty, "probeFree": ["type": "boolean", "default": false], "limit": ["type": "integer", "minimum": 1, "maximum": 15, "default": 8],
                                                          "includeBaseline": ["type": "boolean", "default": false, "description": "Add past run durations of each row's job."]]) { a, _ in a },
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "track_processes",
            "title": "Track processes",
            "description": "Monitor summed CPU (percent of one core) and footprint, plus the largest lifetime peak of one member. A restart follows all prior exits. An overlapping instance is additional. Include children for forks per minute and per executable. Up to four tracks can run per session. Start returns a trackId. Read status later, including after session exit. Stop applies only in the owning session.",
            "inputSchema": [
                "type": "object",
                "properties": compactSelectorProperties.merging([
                    "since": ["type": "string", "description": "Status changes since this track cursor."],
                    "action": ["type": "string", "enum": ["start", "status", "stop", "list"]],
                    "trackId": ["type": "string", "description": "For status and stop."],
                    "includeChildren": ["type": "boolean", "default": false],
                    "durationSeconds": ["type": "integer", "minimum": 10, "maximum": 7200, "default": 300],
                    "intervalSeconds": ["type": "number", "minimum": 1, "maximum": 60, "default": 2],
                    "spikeCpuPercent": ["type": "number", "minimum": 10, "maximum": 10000, "default": 150,
                                        "description": "A member at or above this CPU (percent of one core) records a spike with its busiest threads."],
                    "sampleOnSpike": ["type": "boolean", "default": false,
                                      "description": "Also run /usr/bin/sample for 1 s on a spike (at most once per 5 minutes); returns the file path and top frames."],
                ]) { a, _ in a },
                "required": ["action"],
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false],
        ],
        [
            "name": "wait_for",
            "title": "Wait for",
            "description": "Wait for a condition. cpu_idle needs two readings and a 2.5 s timeout (system CPU percent of all cores, process CPU percent of one core). Normal pressure needs 1.5 s. Only live matches count. No match or a lost target returns unavailable. On CPU timeout see the three busiest culprits. Short-lived processes can fall between polls.",
            "inputSchema": [
                "type": "object",
                "properties": compactSelectorProperties.merging([
                    "condition": ["type": "string", "enum": ["cpu_idle", "process_exit", "memory_pressure_normal", "port_listening", "process_started", "disk_free_above"]],
                    "newInstancesOnly": ["type": "boolean", "default": false],
                    "aboveGiB": ["type": "number", "exclusiveMinimum": 0],
                    "volumePath": ["type": "string", "default": "/"],
                    "port": portProperty,
                    "belowPercent": ["type": "number", "minimum": 0, "maximum": 10000, "default": 20],
                    "trackId": ["type": "string", "description": "cpu_idle for the members of a running track."],
                    "timeoutSeconds": ["type": "number", "minimum": 1, "maximum": 55, "default": 20],
                ]) { a, _ in a },
                "required": ["condition"],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "get_environment",
            "title": "Environment",
            "description": "Read macOS, chip, RAM and core count. Include the selected developer directory and cached toolchain versions when requested.",
            "inputSchema": [
                "type": "object",
                "properties": ["includeToolchain": ["type": "boolean", "default": true]],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "get_process_tree", "title": "Process tree",
            "description": "Show process trees, agent subtree CPU, memory footprint or disk I/O, shared hosts and unattributed work.",
            "inputSchema": ["type": "object", "properties": [
                "sort": ["type": "string", "enum": ["cpu", "mem", "disk"], "default": "cpu"],
                "limit": ["type": "integer", "minimum": 1, "maximum": 15, "default": 5],
                "format": ["type": "string", "enum": ["text", "json"], "default": "json"]]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false]
        ],
        [
            "name": "get_simulator_usage", "title": "Simulator usage",
            "description": "Sum CPU (percent of one core) and footprint per booted simulator device, keyed by its launchd_sim root. No UDID or owner.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "outputSchema": ["type": "object", "required": ["observedAt", "bootedCount", "devices", "truncated"], "properties": [
                "devices": ["type": "array", "items": ["type": "object", "properties": ["memoryBytes": ["type": "integer",
                    "description": "Sum of footprints; shared memory can be counted more than once."]]]]]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false]
        ],
        [
            "name": "get_developer_storage", "title": "Developer storage",
            "description": "Free space per volume, sizes of developer caches the app measured (DerivedData, simulators, package caches), and the disk drain rate.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": ["readOnlyHint": true, "openWorldHint": false]
        ],
        [
            "name": "get_agent_sessions",
            "description": "List live sessions, recent calls and CPU leaders by nearest agent. Subagents share their parent agent.",
            "inputSchema": ["type": "object", "properties": [
                "origin": ["type": "boolean", "default": false, "description": "Include launch chains. Select one metric and at most one session or ancestor."],
                "sort": ["type": "string", "enum": ["cpu", "memory", "disk"]],
                "session": originIdentity, "ancestor": originIdentity,
                "calls": ["type": "integer", "minimum": 0, "maximum": 20, "default": 5],
                "attribute": ["type": "boolean", "default": true],
                "limit": ["type": "integer", "minimum": 1, "maximum": 15, "default": 10]
            ]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false]
        ],
        [
            "name": "get_orphan_processes", "title": "Orphan processes",
            "description": "List live processes that ended agent sessions left behind, from lineage the menu app records. An empty list covers only the time since coverageSince. Never signals a process.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": ["readOnlyHint": true, "openWorldHint": false]
        ],
        [
            "name": "get_external_devices", "title": "External devices",
            "description": "List connected external devices grouped into six hardware slots (dock, optics, audio, storage, link, uplink) via non-root IOKit, display, volume, and CoreAudio probes.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": ["readOnlyHint": true, "openWorldHint": false]
        ],
    ]

    static let toolNames = Set(tools.compactMap { $0["name"] as? String })

    private func callTool(name: String, args: [String: Any], id: Any, entry: Pending) -> [String: Any] {
        touchPresence()
        do {
            switch name {
            case "get_process_tree":
                guard Set(args.keys).isSubset(of: ["sort", "format", "limit"]),
                      args.values.allSatisfy({ !($0 is NSNull) }),
                      args["limit"] == nil || args["limit"] is NSNumber else { throw ToolError("Invalid tree options") }
                let sort = try Args.optionalString(args, "sort") ?? "cpu"
                let format = try Args.optionalString(args, "format") ?? "json"
                guard let metric = OriginMetric.treeSort(sort), ["text", "json"].contains(format) else { throw ToolError("Invalid tree sort or format") }
                let limit = try Args.int(args, "limit", default: 5, in: 1...15)
                record(name)
                var report = ProcessTreeReport(ProcessTree.measure(store: activity), metric: metric, limit: limit)
                repeat {
                    let body: [String: Any]
                    if format == "text" {
                        let fields: [String: Any] = ["text": report.text(), "truncated": report.truncated,
                            "agentsOmitted": report.agentsOmitted, "unattributedOmitted": report.unattributedOmitted, "hostsOmitted": report.hostsOmitted]
                        body = toolResult(text: "Process tree.", data: try JSONSerialization.data(withJSONObject: fields))
                    } else { body = try toolResult(text: "Process tree.", json: report) }
                    if fits(body, id: id) { return result(id: id, body) }
                } while report.trim()
                throw ToolError("Process tree exceeds response budget")
            case "get_simulator_usage":
                guard args.isEmpty else { throw ToolError("get_simulator_usage takes no arguments") }
                record(name)
                return try simulatorResponse(SimulatorUsage.measure(store: activity), id: id)
            case "get_developer_storage":
                guard args.isEmpty else { throw ToolError("get_developer_storage takes no arguments") }
                record(name)
                return try storageResponse(DeveloperStorage.collect(home: history.directory), id: id)
            case "get_orphan_processes":
                guard args.isEmpty else { throw ToolError("get_orphan_processes takes no arguments") }
                record(name)
                return try orphanResponse(OrphanReport.collect(home: activity.directory, presences: activity.connectedAgents()), id: id)
            case "get_external_devices":
                guard args.isEmpty else { throw ToolError("get_external_devices takes no arguments") }
                record(name)
                return try externalDevicesResponse(ExternalDeviceProbe.collect(), id: id)
            case "get_agent_sessions":
                for key in ["calls", "limit"] where args[key] != nil && !(args[key] is NSNumber) {
                    throw ToolError("\(key) requires an integer")
                }
                if args["attribute"] is NSNull { throw ToolError("attribute requires a boolean") }
                let calls = try Args.int(args, "calls", default: 5, in: 0...20)
                let attribute = try Args.bool(args, "attribute", default: true)
                let limit = try Args.int(args, "limit", default: 10, in: 1...15)
                let (origin, metric, filter) = try Args.originOptions(args, attribute: attribute)
                record(name)
                var report = AgentSessions.collect(store: activity, caller: agentName, calls: calls, attribute: attribute, limit: limit,
                                                   origin: origin, sort: metric, filter: filter)
                let line = "Agent sessions and recent calls."
                try report.fit { try fits(toolResult(text: line, json: $0), id: id) }
                return result(id: id, try toolResult(text: line, json: report))

            case "get_system_stats":
                record(name)
                var snapshot = sampler.measure(interval: 0.5, includeProcesses: true)
                snapshot.topProcesses = sampler.topProcesses(sortedBy: .cpu, limit: 5, from: snapshot.topProcesses ?? [])
                return try snapshotResponse(snapshot, since: Args.optionalString(args, "since"), id: id)

            case "get_top_processes":
                let sort = try ProcessSort(rawValue: Args.string(args, "sort") ?? "cpu").orThrow("sort must be cpu or memory")
                let limit = try Args.int(args, "limit", default: 10, in: 1...50)
                record(name, "\(sort.rawValue) \(limit)")
                let snapshot = sampler.measure(interval: 1.0, includeProcesses: true)
                let top = sampler.topProcesses(sortedBy: sort, limit: limit, from: snapshot.topProcesses ?? [])
                return try topResponse(top, sort: sort, id: id)

            case "get_stats_history":
                let minutes = try Args.int(args, "minutes", default: 10, in: 1...60)
                let maxPoints = try Args.int(args, "maxPoints", default: 10, in: 0...60)
                record(name, "\(minutes)m")
                let points = history.points(since: Date().addingTimeInterval(-Double(minutes) * 60))
                let recording = history.isRecording()
                var summary = HistorySummary.make(from: points, maxPoints: maxPoints)
                let requested = min(maxPoints, points.count)
                var count = requested
                while true {
                    if var sampled = summary {
                        sampled.points = HistorySummary.downsample(points, to: count)
                        sampled.pointsOmitted = requested > count ? requested - count : nil
                        summary = sampled
                    }
                    let history = HistoryResult(minutes: minutes, recording: recording, summary: summary)
                    let body = try toolResult(text: history.text, json: history)
                    if fits(body, id: id) || count == 0 { return result(id: id, body) }
                    // Keep the default ten trend points and the full-window ranges.
                    if count <= 10, var trend = summary {
                        for i in trend.points.indices {
                            trend.points[i].receivedBytesPerSecond = nil
                            trend.points[i].sentBytesPerSecond = nil
                            trend.points[i].diskAvailableBytes = nil
                        }
                        let compact = HistoryResult(minutes: minutes, recording: recording, summary: trend)
                        let reduced = try toolResult(text: "Network and disk in summary only.", json: compact)
                        if fits(reduced, id: id) { return result(id: id, reduced) }
                    }
                    count -= 1
                }

            case "diagnose_system":
                let purpose = Args.string(args, "purpose") ?? "slowdown"
                guard ["slowdown", "heavy_work"].contains(purpose) else { throw ToolError("purpose must be slowdown or heavy_work") }
                record(name, purpose)
                let d = Diagnosis.run(purpose: purpose, sampler: sampler)
                return result(id: id, try leanResult(d.summaryLine, d))

            case "find_processes":
                let r = try Args.find(args, directory: directory, durations: tracks.durations)
                record(name, "by " + r.selector + (args["argsContain"] is String ? " with args filter" : ""))
                return try findResponse(r, id: id)

            case "track_processes":
                return try trackTool(args, id: id)

            case "get_environment":
                let toolchain = try Args.bool(args, "includeToolchain", default: true)
                record(name)
                // The toolchain probe runs xcrun (up to 15 s): a cancellation stops it.
                let token = CancelToken()
                pendingLock.lock()
                entry.token = token
                let cancelled = entry.cancelled
                pendingLock.unlock()
                if cancelled { token.cancel() }
                let env = EnvironmentProbe.collect(includeToolchain: toolchain, cancel: token)
                return result(id: id, try leanResult(env.summaryLine, env))

            default:
                return errorResponse(id: id, code: -32602, message: "Unknown tool: \(String(name.prefix(64)))")
            }
        } catch {
            return result(id: id, errorToolResult("\(error)"))
        }
    }

    func snapshotResponse(_ snapshot: Snapshot, since: String?, id: Any) throws -> [String: Any] {
        var snapshot = snapshot
        snapshot.topProcesses = snapshot.topProcesses?.map { row in
            var row = row
            row.name = TrackReport.clip(row.name, 24)
            return row
        }
        let raw = try snapshot.structuredData(using: Self.encoder)
        let fields = try JSONSerialization.jsonObject(with: raw) as! [String: Any]
        func body(_ object: [String: Any]) throws -> [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            let unchanged = object["unchanged"] as? [String]
            let summary = unchanged.map { "Unchanged: " + $0.joined(separator: ", ") } ?? snapshot.summary
            return toolResult(text: summary, data: data)
        }
        let projected = try snapshotDelta.response(fields, since: since,
                                                    now: ProcessInfo.processInfo.systemUptime) { try fits(body($0), id: id) }
        return result(id: id, try body(projected))
    }

    func topResponse(_ top: [ProcessUsage], sort: ProcessSort, id: Any) throws -> [String: Any] {
        var list = ProcessList(sort: sort.rawValue, processes: top.map { row in
            var row = row
            row.name = TrackReport.clip(row.name, 48)
            return row
        })
        while true {
            let summary = ProcessTable.text(list.processes)
            let body = try toolResult(text: summary, json: list)
            if fits(body, id: id) || list.processes.isEmpty { return result(id: id, body) }
            list.processes.removeLast()
            list.processesOmitted = top.count - list.processes.count
        }
    }

    func simulatorResponse(_ usage: SimulatorUsage, id: Any) throws -> [String: Any] {
        var report = usage
        repeat {
            var body = try toolResult(text: report.summaryLine, json: report)
            if fits(body, id: id) { return result(id: id, body) }
            // Preserve device rows before duplicating their JSON in the text block.
            body["content"] = [["type": "text", "text": report.summaryLine]]
            if fits(body, id: id) { return result(id: id, body) }
        } while report.trim()
        throw ToolError("Simulator usage exceeds response budget")
    }

    func orphanResponse(_ orphans: OrphanReport, id: Any) throws -> [String: Any] {
        var report = orphans
        repeat {
            let body = try toolResult(text: report.summaryLine, json: report)
            if fits(body, id: id) { return result(id: id, body) }
        } while report.trim()
        throw ToolError("Orphan report exceeds response budget")
    }

    func externalDevicesResponse(_ devices: ExternalDeviceReport, id: Any) throws -> [String: Any] {
        var report = devices
        let summary = "External devices: \(report.linkedCount)/\(report.slots.count) implant slots linked (\(report.totalDeviceCount) devices)."
        repeat {
            let body = try toolResult(text: summary, json: report)
            if fits(body, id: id) { return result(id: id, body) }
        } while report.trim()
        let body = try toolResult(text: summary, json: report)
        return result(id: id, body)
    }

    func storageResponse(_ storage: DeveloperStorage, id: Any) throws -> [String: Any] {
        var report = storage
        repeat {
            let body = try toolResult(text: report.summaryLine, json: report)
            if fits(body, id: id) { return result(id: id, body) }
        } while report.trim()
        report.clipPaths()
        let body = try toolResult(text: report.summaryLine, json: report)
        if fits(body, id: id) { return result(id: id, body) }
        throw ToolError("Developer storage exceeds response budget")
    }

    func findResponse(_ found: FindResult, id: Any) throws -> [String: Any] {
        var r = found
        // Long paths can push the rows past the budget: drop the smallest rows until it fits.
        while r.processes.count > 1, (try fittedSize(id: id, r.summaryLine, r)) > Self.maxResponseBytes {
            r.processes.removeLast()
            r.processesOmitted = (r.processesOmitted ?? 0) + 1
            r.truncated = true
            r.indexBaselines()
        }
        if r.processes.count == 1, try fittedSize(id: id, r.summaryLine, r) > Self.maxResponseBytes {
            r.processes[0].path = r.processes[0].path.map { TrackReport.clip($0, 80, keepTail: true) }
            r.processes[0].name = r.processes[0].name.map { TrackReport.clip($0, 48) }
        }
        return result(id: id, try leanResult(r.summaryLine, r))
    }

    private func trackTool(_ args: [String: Any], id: Any) throws -> [String: Any] {
        guard args["port"] == nil else { throw ToolError("track_processes does not accept port") }
        let name = "track_processes"
        guard let action = Args.string(args, "action") else { throw ToolError("action is required: start, status, stop or list") }
        if args["since"] != nil && action != "status" { throw ToolError("since requires track status") }
        switch action {
        case "start":
            let selector = try Args.selector(args)
            let options = try TrackOptions(
                selector: selector,
                includeChildren: try Args.bool(args, "includeChildren", default: false),
                durationSeconds: try Args.int(args, "durationSeconds", default: 300, in: TrackOptions.durationRange),
                intervalSeconds: try Args.double(args, "intervalSeconds", default: 2, in: TrackOptions.intervalRange),
                spikeCpuPercent: try Args.double(args, "spikeCpuPercent", default: 150, in: TrackOptions.spikeRange),
                sampleOnSpike: try Args.bool(args, "sampleOnSpike", default: false))
            record(name, "start by \(selector.kind)" + Self.argsNote(selector))
            return try trackResponse(try tracks.start(options), id: id)
        case "status", "stop":
            guard let trackID = Args.string(args, "trackId") else { throw ToolError("trackId is required for \(action)") }
            record(name, action)
            if action == "stop" { return try trackResponse(try tracks.stop(trackID), id: id) }
            guard let r = tracks.status(trackID) else { throw TrackError.notFound(trackID) }
            func body(_ fields: [String: Any]) throws -> [String: Any] {
                let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
                let summary = (fields["unchanged"] as? [String]).map { "Unchanged: " + $0.joined(separator: ", ") } ?? r.summaryLine
                return toolResult(text: summary, data: data)
            }
            let fields = try TrackDelta.response(report: r, home: tracks.home, since: Args.optionalString(args, "since")) { [self] fields in
                try Self.encodeLine(result(id: id, body(fields))).count
            }
            return result(id: id, try body(fields))
        case "list":
            record(name, "list")
            let rows = tracks.list()
            let line = rows.isEmpty ? "No tracks." : "\(rows.count) track(s): " + rows.prefix(4).map { "\($0.trackId) \($0.state)" }.joined(separator: ", ")
            return result(id: id, try leanResult(line, TrackList(tracks: rows)))
        default:
            throw ToolError("action must be start, status, stop or list")
        }
    }

    /// The whole JSON-RPC line for a track report, trimmed to `maxResponseBytes`.
    private func trackResponse(_ report: TrackReport, id: Any) throws -> [String: Any] {
        let fitted = report.fitting(maxBytes: Self.maxResponseBytes) { [self] r in
            (try? fittedSize(id: id, r.summaryLine, r)) ?? Int.max
        }
        return result(id: id, try leanResult(fitted.summaryLine, fitted))
    }

    /// Size in bytes of the final line (`leanResult` wrapped in a response, plus the newline).
    private func fittedSize<T: Encodable>(id: Any, _ line: String, _ value: T) throws -> Int {
        var data = Data()
        JSONWriter.write(result(id: id, try leanResult(line, value)), into: &data)
        return data.count + 1
    }

    // MARK: wait_for

    private func startWait(id: Any, key: String, entry: Pending, params: [String: Any]) {
        func finish(_ response: [String: Any]) {
            pendingLock.lock()
            let live = pending[key] === entry && !entry.cancelled
            if pending[key] === entry { pending[key] = nil }
            pendingLock.unlock()
            if live { send(response, toolCall: true) } // cancelled: no response
        }
        if let a = params["arguments"], !(a is [String: Any]) {
            finish(errorResponse(id: id, code: -32602, message: "Invalid params: arguments must be an object"))
            return
        }
        let args = params["arguments"] as? [String: Any] ?? [:]
        let condition: WaitCondition
        let timeout: Double
        do {
            condition = try Args.waitCondition(args)
            timeout = try Args.waitTimeout(args, condition: condition)
        } catch {
            let message = "\(error)"
            work.async { [self] in finish(result(id: id, errorToolResult(message))) }
            return
        }
        let waiter = Waiter(condition: condition, timeout: timeout, tracks: tracks, durations: tracks.durations)
        pendingLock.lock()
        entry.waiter = waiter
        let cancelledAlready = entry.cancelled
        pendingLock.unlock()
        if cancelledAlready { return }
        work.async { [self] in
            touchPresence()
            var note = ""
            if case .cpuIdle(.selector(let selector), _) = condition { note = Self.argsNote(selector) }
            record("wait_for", condition.name + note)
        }
        waiter.start { [weak self] r in
            guard let self else { return }
            var r = r
            while let count = r.processes?.count, count > 0,
                  (try? self.fittedSize(id: id, r.summaryLine, r)) ?? Int.max > Self.maxResponseBytes {
                r.processes?.removeLast()
                r.processesOmitted = (r.processesOmitted ?? 0) + 1
            }
            let response = (try? self.leanResult(r.summaryLine, r)) ?? self.errorToolResult("could not encode the result")
            finish(self.result(id: id, response))
        }
    }

    // MARK: Helpers

    /// The activity log says only that an argument filter was used, never what it was.
    static func argsNote(_ selector: ProcessSelector) -> String { selector.argsContain != nil ? " with args filter" : "" }

    private func record(_ tool: String, _ detail: String? = nil) {
        activity.record(.init(agent: agentName, tool: tool, detail: detail))
    }

    private struct ProcessList: Encodable {
        var sort: String
        var processes: [ProcessUsage]
        var processesOmitted: Int?
    }
    private struct TrackList: Encodable { var tracks: [TrackListRow] }

    private func toolResult<T: Encodable>(text: String, json: T) throws -> [String: Any] {
        try toolResult(text: text, data: Self.encoder.encode(json))
    }

    private func fits(_ body: [String: Any], id: Any) -> Bool {
        guard let data = (body["structuredContent"] as? RawJSON)?.data else { return false }
        guard data.count <= Self.maxResponseBytes else { return false }
        if Self.encodeLine(result(id: id, body)).count <= Self.maxResponseBytes { return true }
        let short = toolResult(text: "Result details follow.", data: data)
        return Self.encodeLine(result(id: id, short)).count <= Self.maxResponseBytes
    }

    private func toolResult(text: String, data: Data) -> [String: Any] {
        let summary: String
        if text.utf8.count <= 512 { summary = text }
        else {
            var bytes = 0
            summary = String(text.unicodeScalars.prefix { scalar in
                bytes += scalar.utf8.count
                return bytes <= 509
            }) + "…"
        }
        return ["content": [["type": "text", "text": summary + "\n\n" + String(decoding: data, as: UTF8.self)]],
                "isError": false, "structuredContent": RawJSON(data: data)]
    }

    func leanResult<T: Encodable>(_ line: String, _ json: T) throws -> [String: Any] {
        try toolResult(text: line, json: json)
    }

    private func errorToolResult(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }

    private func result(id: Any, _ value: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": value]
    }

    private func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    /// Queues one message. Error messages, and every `tools/call` response, are cut to fit
    /// `maxResponseBytes` as a whole line.
    private func send(_ object: [String: Any], toolCall: Bool = false) {
        let data = Self.line(object, toolCall: toolCall)
        outputLock.lock()
        pendingOutputBytes += data.count
        outputLock.unlock()
        out.async { [self] in
            write(data)
            outputLock.lock()
            pendingOutputBytes -= data.count
            outputLock.broadcast()
            outputLock.unlock()
        }
    }

    /// Backpressure: the reader waits while the client is not reading what was already written.
    private func waitForOutputRoom() {
        outputLock.lock()
        while pendingOutputBytes > Self.maxPendingOutputBytes { outputLock.wait() }
        outputLock.unlock()
    }

    static func encodeLine(_ object: Any) -> Data {
        var data = Data()
        JSONWriter.write(object, into: &data)
        data.append(UInt8(ascii: "\n"))
        return data
    }

    /// The serialized line. Error text (a JSON-RPC error's message, or a tool error's text, which can
    /// echo long client input) is clipped so the whole line fits `maxResponseBytes`. Successful results
    /// are sized by the tools themselves.
    static func line(_ object: [String: Any], toolCall: Bool) -> Data {
        let data = encodeLine(object)
        guard data.count > maxResponseBytes else { return data }
        if toolCall, let body = object["result"] as? [String: Any],
           let payload = body["structuredContent"] as? RawJSON {
            return ResponseBudget.fit(object, payload: payload.data, line: data)
        }
        if let error = object["error"] as? [String: Any], let message = error["message"] as? String {
            return clipped(message) { m in
                var e = error; e["message"] = m
                var o = object; o["error"] = e
                return o
            }
        }
        guard toolCall, let result = object["result"] as? [String: Any], result["isError"] as? Bool == true,
              let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String else { return data }
        return clipped(text) { m in
            var o = object
            o["result"] = ["content": [["type": "text", "text": m]], "isError": true] as [String: Any]
            return o
        }
    }

    private static func clipped(_ message: String, _ build: (String) -> [String: Any]) -> Data {
        var keep = message.count
        var data = encodeLine(build(message))
        while data.count > maxResponseBytes, keep > 0 {
            keep = max(0, min(keep - 1, keep * 3 / 4))
            data = encodeLine(build(String(message.prefix(keep)) + "…"))
        }
        return data
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
}

public struct ToolError: Error, CustomStringConvertible {
    public let description: String
    init(_ d: String) { description = d }
}

extension Optional {
    func orThrow(_ message: String) throws -> Wrapped {
        guard let self else { throw ToolError(message) }
        return self
    }
}

/// Typed access to tool arguments. Wrong types are errors, not silently defaulted.
package enum Args {
    static func string(_ args: [String: Any], _ key: String) -> String? {
        args[key] as? String
    }

    static func int(_ value: Any?) -> Int? {
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let d = n.doubleValue
            guard d.isFinite, d.rounded() == d, abs(d) < 1e12 else { return nil }
            return Int(d)
        }
        if let s = value as? String { return Int(s) }
        return nil
    }

    static func int(_ args: [String: Any], _ key: String, default value: Int, in range: ClosedRange<Int>) throws -> Int {
        guard let raw = args[key], !(raw is NSNull) else { return value }
        guard let n = int(raw), range.contains(n) else { throw ToolError("\(key) must be an integer from \(range.lowerBound) to \(range.upperBound)") }
        return n
    }

    static func double(_ args: [String: Any], _ key: String, default value: Double, in range: ClosedRange<Double>) throws -> Double {
        guard let raw = args[key], !(raw is NSNull) else { return value }
        var d: Double?
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { d = n.doubleValue } else if let s = raw as? String { d = Double(s) }
        guard let d, d.isFinite, range.contains(d) else { throw ToolError("\(key) must be a number from \(range.lowerBound) to \(range.upperBound)") }
        return d
    }

    static func bool(_ args: [String: Any], _ key: String, default value: Bool) throws -> Bool {
        guard let raw = args[key], !(raw is NSNull) else { return value }
        if let n = raw as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
        throw ToolError("\(key) must be true or false")
    }

    static func optionalString(_ args: [String: Any], _ key: String) throws -> String? {
        guard let raw = args[key], !(raw is NSNull) else { return nil }
        guard let s = raw as? String else { throw ToolError("\(key) must be a string") }
        return s
    }

    static func originOptions(_ args: [String: Any], attribute: Bool) throws -> (Bool, OriginMetric, OriginFilter) {
        guard !(args["origin"] is NSNull) else { throw ToolError("origin requires a boolean") }
        let enabled = try bool(args, "origin", default: false)
        let keys = ["sort", "session", "ancestor"]
        guard enabled ? attribute : keys.allSatisfy({ args[$0] == nil }) else {
            throw ToolError("Origin options require origin and attribution")
        }
        guard args["session"] == nil || args["ancestor"] == nil else { throw ToolError("Select one session or ancestor") }
        guard !(args["sort"] is NSNull), let metric = OriginMetric(rawValue: try optionalString(args, "sort") ?? "cpu") else {
            throw ToolError("sort must be cpu, memory or disk")
        }
        func identity(_ field: String) throws -> Proc.Key? {
            guard let raw = args[field] else { return nil }
            guard let pair = raw as? [String: Any], Set(pair.keys) == ["pid", "startToken"],
                  let n = pair["pid"] as? NSNumber, let value = int(n), let pid = Int32(exactly: value), pid > 0,
                  let token = pair["startToken"] as? String, let start = UInt64(token), String(start) == token, start > 0 else {
                throw ToolError("Origin selectors require pid and startToken")
            }
            return Proc.Key(pid: pid, start: start)
        }
        return try (enabled, metric, OriginFilter(session: identity("session"), ancestor: identity("ancestor")))
    }

    static func selector(_ args: [String: Any]) throws -> ProcessSelector {
        var pid: Int?
        if let raw = args["pid"], !(raw is NSNull) {
            guard let p = int(raw) else { throw ToolError("pid must be an integer") }
            pid = p
        }
        return try ProcessSelector.parse(pid: pid, startToken: optionalString(args, "startToken"),
                                         name: optionalString(args, "name"), path: optionalString(args, "path"),
                                         match: optionalString(args, "match"), argsContain: optionalString(args, "argsContain"))
    }

    package static func find(_ args: [String: Any], directory: ProcessDirectory = ProcessDirectory(),
                             durations: DurationStore? = nil) throws -> FindResult {
        let limit = try int(args, "limit", default: 8, in: 1...ProcessFinder.maxLimit)
        let includeBaseline = try bool(args, "includeBaseline", default: false)
        var result: FindResult
        if args["port"] != nil {
            let port = try port(args)
            result = PortLookup.find(port, probeFree: try bool(args, "probeFree", default: false), limit: limit)
        } else {
            guard args["probeFree"] == nil else { throw ToolError("probeFree requires port") }
            result = ProcessFinder.find(try selector(args), limit: limit, directory: directory)
        }
        if includeBaseline { result.attachBaselines(durations ?? .forHome(CydeckPaths.home)) }
        return result
    }

    static func port(_ args: [String: Any]) throws -> UInt16 {
        guard ["pid", "name", "path"].allSatisfy({ args[$0] == nil }) else {
            throw ToolError("give exactly one of pid, name, path and port")
        }
        guard args["argsContain"] == nil, args["startToken"] == nil,
              args["match"] == nil || args["match"] as? String == "exact" else {
            throw ToolError("port does not accept argsContain, startToken or glob matching")
        }
        guard let number = args["port"] as? NSNumber, let value = int(number),
              let port = UInt16(exactly: value), port > 0 else { throw ToolError("port must be an integer from 1 to 65535") }
        return port
    }

    package static func waitTimeout(_ args: [String: Any], condition: WaitCondition) throws -> Double {
        let timeout = try double(args, "timeoutSeconds", default: 20, in: -Double.greatestFiniteMagnitude...55)
        guard timeout >= condition.minimumTimeout else {
            throw ToolError("\(condition.name) requires at least \(condition.minimumTimeout) seconds")
        }
        return timeout
    }

    package static func waitCondition(_ args: [String: Any]) throws -> WaitCondition {
        guard let condition = string(args, "condition") else {
            throw ToolError("condition is required: cpu_idle, process_exit, memory_pressure_normal, process_started, disk_free_above or port_listening")
        }
        let allowed: [String: Set<String>] = [
            "cpu_idle": ["pid", "startToken", "name", "path", "argsContain", "trackId"],
            "process_exit": ["pid", "startToken"], "memory_pressure_normal": [],
            "process_started": ["name", "path", "argsContain"], "disk_free_above": ["aboveGiB"],
            "port_listening": ["port"]
        ]
        guard let keys = allowed[condition] else { throw ToolError("unknown wait condition") }
        let defaults: Set<String> = ["condition", "timeoutSeconds", "belowPercent", "match", "newInstancesOnly", "volumePath"]
        if let unused = args.keys.sorted().first(where: { !keys.contains($0) && !defaults.contains($0) }) {
            throw ToolError("\(unused) does not apply to \(condition)")
        }
        if args["startToken"] != nil && (args["pid"] == nil || args["pid"] is NSNull) {
            throw ToolError("startToken requires pid")
        }
        if condition == "disk_free_above" {
            guard args["aboveGiB"] is NSNumber else { throw ToolError("aboveGiB requires a number") }
            let raw = try double(args, "aboveGiB", default: 0, in: 0...Double(UInt64.max) / 1073741824)
            let bytes = (raw * 1073741824).rounded(.up)
            guard raw > 0, bytes < Double(UInt64.max) else { throw ToolError("aboveGiB must specify a positive representable disk size") }
            let path = try optionalString(args, "volumePath") ?? "/"
            guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw ToolError("volumePath must be absolute") }
            return .diskFree(path: path, bytes: UInt64(bytes))
        }
        if condition == "process_started" {
            return .processStarted(try selector(args), newOnly: try bool(args, "newInstancesOnly", default: false))
        }
        if condition == "port_listening" {
            guard args["trackId"] == nil, args["probeFree"] == nil else { throw ToolError("port_listening accepts neither trackId nor probeFree") }
            return .portListening(try port(args))
        }
        guard args["port"] == nil else { throw ToolError("port requires port_listening") }
        if args["argsContain"] != nil, !(args["argsContain"] is NSNull),
           condition != "cpu_idle" || !["name", "path"].contains(where: { args[$0] != nil && !(args[$0] is NSNull) }) {
            throw ToolError("argsContain goes with a name or path selector of cpu_idle")
        }
        switch condition {
        case "cpu_idle":
            let below = try double(args, "belowPercent", default: 20, in: 0...10_000)
            let hasSelector = ["pid", "name", "path"].contains { args[$0] != nil && !(args[$0] is NSNull) }
            if let track = try optionalString(args, "trackId") {
                if hasSelector { throw ToolError("give trackId or a pid/name/path selector, not both") }
                return .cpuIdle(.track(track), belowPercent: below)
            }
            if hasSelector { return .cpuIdle(.selector(try selector(args)), belowPercent: below) }
            return .cpuIdle(.system, belowPercent: below)
        case "process_exit":
            guard let raw = args["pid"], let pid = int(raw), pid > 0, pid <= Int(Int32.max) else {
                throw ToolError("process_exit needs pid")
            }
            let token = try optionalString(args, "startToken")
            if let token, UInt64(token) == nil { throw ToolError("startToken must be the string returned by find_processes") }
            return .processExit(pid: Int32(pid), startToken: token)
        case "memory_pressure_normal":
            return .memoryPressureNormal
        default:
            throw ToolError("unknown wait condition")
        }
    }
}

public enum ProcessTable {
    public static func text(_ processes: [ProcessUsage]) -> String {
        func pad(_ s: String, _ width: Int) -> String { String(repeating: " ", count: max(0, width - s.count)) + s }
        var lines = ["\(pad("PID", 7))  \(pad("CPU", 6))  \(pad("MEMORY", 9))  NAME"]
        for p in processes {
            lines.append("\(pad(String(p.pid), 7))  \(pad(String(format: "%.1f%%", p.cpuPercent), 6))  \(pad(Format.bytes(p.memoryBytes), 9))  \(p.name)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Already-encoded JSON (from JSONEncoder) embedded as-is in a response.
struct RawJSON { let data: Data }

public enum CydeckVersion { public static let current = "1.14.0" }

/// Serializes JSON-RPC messages. Unlike JSONSerialization it writes doubles in shortest form
/// (34.7, not 34.700000000000003) and can embed `RawJSON`, which keeps responses small.
enum JSONWriter {
    static func write(_ value: Any, into out: inout Data) {
        switch value {
        case let raw as RawJSON:
            out.append(raw.data)
        case let s as String:
            writeString(s, into: &out)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                out.append(contentsOf: Array((n.boolValue ? "true" : "false").utf8))
            } else if CFNumberIsFloatType(n) {
                let d = n.doubleValue
                if !d.isFinite { out.append(contentsOf: Array("null".utf8)) }
                else if d == d.rounded(), abs(d) < 1e15 { out.append(contentsOf: Array(String(Int64(d)).utf8)) }
                else { out.append(contentsOf: Array(String(d).utf8)) }
            } else {
                out.append(contentsOf: Array(n.stringValue.utf8))
            }
        case let dict as [String: Any]:
            out.append(UInt8(ascii: "{"))
            var first = true
            for key in dict.keys.sorted() {
                if !first { out.append(UInt8(ascii: ",")) }
                first = false
                writeString(key, into: &out)
                out.append(UInt8(ascii: ":"))
                write(dict[key]!, into: &out)
            }
            out.append(UInt8(ascii: "}"))
        case let array as [Any]:
            out.append(UInt8(ascii: "["))
            for (i, item) in array.enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                write(item, into: &out)
            }
            out.append(UInt8(ascii: "]"))
        default:
            out.append(contentsOf: Array("null".utf8))
        }
    }

    static func writeString(_ s: String, into out: inout Data) {
        out.append(UInt8(ascii: "\""))
        for u in s.unicodeScalars {
            switch u {
            case "\"": out.append(contentsOf: [0x5C, 0x22])
            case "\\": out.append(contentsOf: [0x5C, 0x5C])
            case "\n": out.append(contentsOf: [0x5C, 0x6E])
            case "\r": out.append(contentsOf: [0x5C, 0x72])
            case "\t": out.append(contentsOf: [0x5C, 0x74])
            default:
                if u.value < 0x20 {
                    out.append(contentsOf: Array(String(format: "\\u%04x", u.value).utf8))
                } else {
                    out.append(contentsOf: Array(String(u).utf8))
                }
            }
        }
        out.append(UInt8(ascii: "\""))
    }
}

/// Reads newline-delimited lines from stdin with a length cap: a longer line is skipped to its newline
/// and reported as `MCPServer.oversizedLine`, so one huge message can't grow memory without bound.
final class StdinLineReader {
    private let fd: Int32
    private let maxLine: Int
    private var buffer: [UInt8] = []
    private var start = 0
    private var eof = false
    private var discarding = false

    init(fd: Int32 = 0, maxLine: Int) { self.fd = fd; self.maxLine = maxLine }

    func next() -> String? {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            if let nl = buffer[start...].firstIndex(of: 0x0A) {
                let line = buffer[start..<nl]
                start = nl + 1
                if start > 64 * 1024 && start * 2 > buffer.count { buffer.removeFirst(start); start = 0 }
                if discarding { discarding = false; return MCPServer.oversizedLine }
                return line.count > maxLine ? MCPServer.oversizedLine : String(decoding: line, as: UTF8.self)
            }
            if buffer.count - start > maxLine {
                // No newline within the limit: drop what we have and skip to the next newline.
                discarding = true
                buffer.removeAll(keepingCapacity: true)
                start = 0
            }
            if eof {
                defer { buffer.removeAll(); start = 0; discarding = false }
                if discarding { return MCPServer.oversizedLine }
                return buffer.count > start ? String(decoding: buffer[start...], as: UTF8.self) : nil
            }
            let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n > 0 { buffer.append(contentsOf: chunk[0..<n]) }
            else if n == 0 || errno != EINTR { eof = true }
        }
    }
}
