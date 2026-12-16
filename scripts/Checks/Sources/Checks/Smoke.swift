import Darwin
import Foundation

private struct SmokeFailure: LocalizedError, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
    var errorDescription: String? { description }
}

private extension Dictionary where Key == String, Value == Any {
    func field<T>(_ key: String, as type: T.Type = T.self) throws -> T {
        guard let value = self[key] as? T else {
            throw SmokeFailure("Expected \(key) to contain \(type)")
        }
        return value
    }

    func objects(_ key: String) throws -> [Object] { try field(key) }
    func object(_ key: String) throws -> Object { try field(key) }
    func int(_ key: String) throws -> Int { try field(key) }
}

private func jsonObject(_ data: Data) throws -> Object {
    guard let object = try JSONSerialization.jsonObject(with: data) as? Object else {
        throw SmokeFailure("Expected a JSON object")
    }
    return object
}

private func jsonLines(_ objects: [Object]) throws -> Data {
    var data = Data()
    for object in objects {
        data.append(try JSONSerialization.data(withJSONObject: object))
        data.append(10)
    }
    return data
}

private func rpc(_ method: String, id: Int? = nil, params: Object? = nil) -> Object {
    var request: Object = ["jsonrpc": "2.0", "method": method]
    request["id"] = id
    request["params"] = params
    return request
}

private let handshake = rpc("initialize", id: 1, params: [
    "protocolVersion": "2025-06-18", "capabilities": Object(),
    "clientInfo": ["name": "smoke-agent", "version": "1"],
])

private func tool(_ id: Int, _ name: String, _ arguments: Object = [:]) -> Object {
    rpc("tools/call", id: id, params: ["name": name, "arguments": arguments])
}

private struct SmokeReplies {
    struct Reply {
        let object: Object
        let line: Data
    }

    var replies = [Int: Reply]()
    var order = [Int]()
    var nullErrors = [Int]()

    init(_ data: Data) throws {
        for line in data.split(separator: 10) {
            let object = try jsonObject(line)
            try require(object["jsonrpc"] as? String == "2.0", "Invalid JSON-RPC response")
            if object["id"] is NSNull {
                nullErrors.append(try object.object("error").int("code"))
            } else {
                let id = try object.int("id")
                try require(replies[id] == nil, "Duplicate JSON-RPC response for id \(id)")
                replies[id] = Reply(object: object, line: line)
                order.append(id)
            }
        }
    }

    func reply(_ id: Int) throws -> Reply {
        guard let reply = replies[id] else { throw SmokeFailure("Missing JSON-RPC response for id \(id)") }
        return reply
    }

    func result(_ id: Int) throws -> Object { try reply(id).object.object("result") }
    func content(_ id: Int) throws -> Object { try result(id).object("structuredContent") }
    func errorCode(_ id: Int) throws -> Int { try reply(id).object.object("error").int("code") }
    func wireSize(_ id: Int) throws -> Int { try reply(id).line.count + 1 }
}

// Capture the actual bytes from the failing session, including the wire framing.
private func checkedSession<T>(
    _ h: Harness, _ input: Data, hold: TimeInterval = 0, tail: Data = Data(),
    check: (SmokeReplies) throws -> T
) throws -> T {
    let data = try h.mcpWire(input, hold: hold, tail: tail)
    do {
        return try check(SmokeReplies(data))
    } catch {
        if let path = ProcessInfo.processInfo.environment["SMOKE_KEEP"], !path.isEmpty {
            try data.write(to: URL(fileURLWithPath: path))
        }
        throw error
    }
}

private func cliOutput(_ h: Harness, _ args: [String]) throws -> Data {
    let output = try h.run(args)
    try require(output.status == 0, "\(args.joined(separator: " ")): \(String(decoding: output.stderr, as: UTF8.self))")
    return output.stdout
}

private func checkInitialSession(_ h: Harness) throws {
    var requests = try jsonLines([
        handshake, rpc("notifications/initialized"), rpc("tools/list", id: 2),
        tool(3, "get_system_stats"), tool(4, "get_top_processes", ["sort": "memory", "limit": 3]),
        tool(5, "get_stats_history", ["minutes": 5]), tool(6, "nope"), rpc("nope", id: 7),
    ])
    requests.append(Data("not json\n".utf8))
    requests.append(try jsonLines([["jsonrpc": "1.0", "id": 9, "method": "ping"]]))
    requests.append(Data(#"""
    []
    [{"jsonrpc":"2.0","id":10,"method":"ping"}]
    42

    """#.utf8))
    requests.append(try jsonLines([
        ["jsonrpc": "2.0", "id": true, "method": "ping"],
        ["jsonrpc": "2.0", "id": String(repeating: "y", count: 300), "method": "ping"],
        ["jsonrpc": "2.0", "id": 11, "method": "ping", "result": Object()],
        tool(12, "get_simulator_usage"), tool(13, "get_developer_storage"), tool(14, "get_orphan_processes"), tool(15, "get_external_devices"),
    ]))

    try checkedSession(h, requests) { r in
        let initResult = try r.result(1)
        try require(initResult["protocolVersion"] as? String == "2025-06-18"
                    && initResult.field("instructions", as: String.self).contains("diagnose_system"), "Initialize")
        let names = try r.result(2).objects("tools").map { try $0.field("name", as: String.self) }
        try require(names == [
            "get_system_stats", "get_top_processes", "get_stats_history", "diagnose_system", "find_processes",
            "track_processes", "wait_for", "get_environment", "get_process_tree", "get_simulator_usage",
            "get_developer_storage", "get_agent_sessions", "get_orphan_processes", "get_external_devices",
        ], "Unexpected tool list: \(names)")
        let stats = try r.content(3)
        let cpu = try stats.object("cpu")
        let unavailableCPU = (stats["unavailable"] as? [String])?.contains("cpu") == true
        let validCPU = unavailableCPU ? cpu["usagePercent"] is NSNull : (0...100).contains(try cpu.field("usagePercent", as: Double.self))
        try require(validCPU && stats.object("memory").int("totalBytes") > 0 && stats.objects("topProcesses").count <= 5, "System stats")
        try require(r.content(4).objects("processes").count == 3, "Top processes limit")
        try require(r.content(5)["recording"] as? Bool == false
                    && (r.result(5).objects("content").first?["text"] as? String)?.contains("not running") == true,
                    "History without a running app")
        try require(r.errorCode(6) == -32602 && r.errorCode(7) == -32601, "Unknown tool and method errors")
        try require(r.nullErrors == [-32700, -32600, -32600, -32600, -32600, -32600], "Invalid input errors: \(r.nullErrors)")
        try require(r.errorCode(11) == -32600 && r.reply(11).object["result"] == nil, "Request carrying a result")
        try require(r.errorCode(9) == -32600 && r.replies[10] == nil, "Unsupported protocol version and batch")

        try require(r.result(15)["isError"] as? Bool == false && r.wireSize(15) <= 4096, "External devices response")
        let sim = try r.content(12), storage = try r.content(13), orphans = try r.content(14)
        let privateKeys: Set<String> = ["udid", "name", "runtime", "owner"]
        let devices = try sim.objects("devices")
        try require(r.result(12)["isError"] as? Bool == false && sim.int("bootedCount") >= devices.count
                    && sim["hostServices"] == nil && r.wireSize(12) <= 9216
                    && devices.allSatisfy { $0["ownerUnknown"] as? String == "no_source" && privateKeys.isDisjoint(with: $0.keys) },
                    "Simulator usage identity, devices or message size")
        try require(r.result(13)["isError"] as? Bool == false && storage["storage"] is NSNull
                    && storage["storageReason"] as? String == "no_report" && storage["appRunning"] as? Bool == false
                    && storage.field("startCommand", as: String.self).contains("open -b")
                    && storage.objects("volumes").first?["mountPath"] as? String == "/" && storage["drain"] != nil
                    && JSONSerialization.data(withJSONObject: storage, options: [.withoutEscapingSlashes]).count <= 4096
                    && r.wireSize(13) <= 9216, "Developer storage without a report")
        try require(r.result(14)["isError"] as? Bool == false && orphans.objects("processes").isEmpty
                    && orphans["coverageSince"] is NSNull && orphans["reason"] is NSNull
                    && orphans.int("matched") == 0 && orphans.int("evictedRecords") == 0 && r.wireSize(14) <= 9216
                    && !FileManager.default.fileExists(atPath: h.home.appendingPathComponent("lineage").path),
                    "Orphan report without lineage")
        for (command, badOption, report) in [("sims", "--bogus", sim), ("storage", "--bogus", storage), ("orphans", "--kill", orphans)] {
            let cli = try jsonObject(cliOutput(h, [command, "--json"]))
            try require(Set(cli.keys) == Set(report.keys), "\(command) CLI/MCP keys")
            switch command {
            case "sims":
                try require(cli.objects("devices").allSatisfy { privateKeys.isDisjoint(with: $0.keys) }, "CLI device identity")
            case "storage":
                try require(cli["storage"] is NSNull && cli["storageReason"] as? String == "no_report", "CLI empty storage")
            default:
                try require(cli.objects("processes").isEmpty, "CLI empty orphan report")
            }
            try require(h.run([command, badOption]).status != 0, "\(command) accepted \(badOption)")
        }
    }
}

private func checkHistory(_ h: Harness) throws {
    let now = Date(), formatter = ISO8601DateFormatter()
    var samples = [Object]()
    for i in 0..<90 {
        samples.append([
            "t": formatter.string(from: now.addingTimeInterval(Double((i - 89) * 2))),
            "cpuPercent": i % 10 * 10, "memoryUsedPercent": 50, "memoryUsedBytes": 1,
            "memoryPressure": i == 40 ? "warning" : "normal", "receivedBytesPerSecond": 1000,
            "sentBytesPerSecond": 10, "diskAvailableBytes": 1_000_000_000 - i * 1_000_000,
        ])
    }
    try jsonLines(samples).write(to: h.home.appendingPathComponent("history.jsonl"))
    let requests = try jsonLines([handshake, tool(5, "get_stats_history", ["minutes": 5]),
                                 tool(8, "get_stats_history", ["minutes": 5, "maxPoints": 0])])
    try checkedSession(h, requests) { r in
        let history = try r.content(5), summary = try history.object("summary")
        try require(history["recording"] as? Bool == true && summary.object("cpuPercent").int("max") == 90
                    && summary["worstMemoryPressure"] as? String == "warning" && summary.int("diskAvailableChangeBytes") == -89_000_000
                    && summary.objects("points").count == 10, "Default history summary and points")
        let compact = try r.content(8).object("summary")
        try require(compact.objects("points").isEmpty && compact.int("sampleCount") == 90, "Summary-only history")
    }
    let agents = try cliOutput(h, ["agents", "--no-attribute", "--calls", "20"])
    try require(String(decoding: agents, as: UTF8.self).contains("smoke-agent  get_stats_history (5m)"), "Agent activity log")
}

// Hidden entry point for the child whose fork activity the real server measures.
// The deadline also ends this fixture if its driver disappears.
func smokeSpawnLoop() throws {
    let parent = getppid()
    let deadline = ProcessInfo.processInfo.systemUptime + 90
    let executable = strdup("/usr/bin/true")
    defer { free(executable) }
    guard let executable else { throw SmokeFailure("Unable to allocate fixture argument") }
    var argv: [UnsafeMutablePointer<CChar>?] = [executable, nil]
    while getppid() == parent && ProcessInfo.processInfo.systemUptime < deadline {
        var child: pid_t = 0
        let error = posix_spawn(&child, executable, nil, nil, &argv, environ)
        guard error == 0 else { throw SmokeFailure("posix_spawn fixture child: \(String(cString: strerror(error)))") }
        while waitpid(child, nil, 0) == -1 && errno == EINTR {}
        usleep(15_000)
    }
}

private func checkProcessSession(_ h: Harness) throws {
    var children = [Process]()
    func start(_ path: String, _ args: [String]) throws -> Int {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: path)
        child.arguments = args
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        children.append(child)
        return Int(child.processIdentifier)
    }
    defer {
        for child in children {
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }
    }

    let sleeper = try start("/bin/sleep", ["120"])
    let spawner = try start(CommandLine.arguments[0], ["fixture-spawn-loop"])
    let daemonArg = "120.51\(getpid())", clientArg = "120.25\(getpid())"
    let daemon = try start("/bin/sleep", [daemonArg])
    _ = try start("/bin/sleep", [clientArg])
    let short = try start("/bin/sleep", ["2"])
    let cancelled = try start("/bin/sleep", ["3"])

    func cancel(_ id: Int) -> Object {
        rpc("notifications/cancelled", params: ["requestId": id, "reason": "smoke"])
    }
    let calls = try jsonLines([
        handshake,
        tool(30, "track_processes", ["action": "start", "pid": spawner, "includeChildren": true,
                                     "durationSeconds": 30, "intervalSeconds": 1, "spikeCpuPercent": 10]),
        tool(31, "track_processes", ["action": "start", "name": "sleep", "durationSeconds": 30, "intervalSeconds": 1]),
        tool(20, "find_processes", ["pid": sleeper]), tool(21, "find_processes", ["name": "SLEEP", "limit": 15]),
        tool(22, "find_processes", ["path": "/bin/sl*", "match": "glob", "limit": 3]),
        tool(27, "find_processes", ["path": "/bin/sleep", "argsContain": daemonArg]),
        tool(28, "find_processes", ["pid": daemon, "argsContain": "x"]),
        tool(33, "track_processes", ["action": "start", "name": "sleep", "argsContain": daemonArg,
                                     "durationSeconds": 30, "intervalSeconds": 1]),
        tool(48, "wait_for", ["condition": "cpu_idle", "name": "sleep", "argsContain": clientArg, "belowPercent": 50, "timeoutSeconds": 6]),
        tool(23, "find_processes", ["pid": 1]), tool(24, "find_processes", ["pid": sleeper, "startToken": "1"]),
        tool(25, "diagnose_system", ["purpose": "heavy_work"]), tool(26, "get_environment"),
        tool(47, "get_system_stats"), cancel(47),
        tool(40, "wait_for", ["condition": "cpu_idle", "pid": spawner, "belowPercent": 0, "timeoutSeconds": 4]),
        rpc("ping", id: 41), tool(42, "wait_for", ["condition": "process_exit", "pid": short, "timeoutSeconds": 10]),
        tool(43, "wait_for", ["condition": "process_exit", "pid": cancelled, "timeoutSeconds": 20]), cancel(43),
        tool(44, "wait_for", ["condition": "memory_pressure_normal", "timeoutSeconds": 2]),
        tool(45, "wait_for", ["condition": "cpu_idle", "timeoutSeconds": 3, "belowPercent": 0]),
        tool(46, "wait_for", ["condition": "process_exit", "pid": 1]),
    ])
    let tail = try jsonLines([tool(32, "track_processes", ["action": "list"])])
    let track: String = try checkedSession(h, calls, hold: 8, tail: tail) { r in
        let lookup = try r.content(20).objects("processes")
        guard let process = lookup.first else { throw SmokeFailure("Sleeper not found") }
        try require(process.int("pid") == sleeper && process["name"] as? String == "sleep"
                    && !process.field("startToken", as: String.self).isEmpty && process.int("footprintBytes") > 0
                    && process["path"] == nil && process.int("ppid") > 0, "Find process by PID")
        let byName = try r.content(21), sameName = try byName.objects("processes")
        try require(byName.int("matched") >= 1 && !sameName.isEmpty && sameName.count <= 15
                    && sameName.allSatisfy { $0["name"] as? String == "sleep" && $0["path"] == nil }
                    && byName["scope"] as? String == "current_user", "Case-insensitive process name")
        let byPath = try r.content(22).objects("processes")
        try require(!byPath.isEmpty && byPath.count <= 3 && byPath.allSatisfy { ($0["path"] as? String)?.hasPrefix("/bin/sl") == true }, "Path glob")
        let restricted = try r.content(23)
        guard let otherProcess = try restricted.objects("processes").first else { throw SmokeFailure("Missing PID 1") }
        try require(otherProcess["footprintBytes"] == nil && otherProcess.field("unreadable", as: [String].self).contains("footprintBytes")
                    && restricted.field("note", as: String.self).contains("another user"), "Unreadable process")
        let reused = try r.content(24)
        try require(reused.objects("processes").isEmpty && reused.field("note", as: String.self).contains("reused"), "PID reuse")

        let diagnosis = try r.content(25), load = try diagnosis.field("loadAverage", as: [Double].self)
        try require(["issue_detected", "no_clear_issue", "insufficient_data"].contains(diagnosis.field("status"))
                    && ["ready", "caution", "unknown"].contains(diagnosis.field("readiness"))
                    && diagnosis.objects("evidence").count <= 4 && diagnosis.objects("topProcesses").count <= 3
                    && load.count == 3 && load.allSatisfy { $0 >= 0 }, "Diagnosis and load averages")
        let environment = try r.content(26)
        try require(environment.int("logicalCores") > 0 && environment.int("memoryBytes") > 0
                    && !environment.object("toolchain").field("swiftVersion", as: String.self).isEmpty, "Environment and Swift version")

        let filtered = try r.content(27), filteredTrack = try r.content(33), filteredWait = try r.content(48)
        try require(filtered.objects("processes").map { try $0.int("pid") } == [daemon]
                    && filtered.int("matched") == 1 && filtered["argsUnreadable"] != nil, "Find by argument")
        try require(r.result(28)["isError"] as? Bool == true, "Argument filter with PID")
        try require(filteredTrack["argsFilter"] as? Bool == true && filteredTrack["argsUnreadable"] != nil
                    && filteredTrack.objects("instances").map { try $0.int("pid") } == [daemon], "Track by argument")
        try require(filteredWait["state"] as? String == "met" && filteredWait["argsUnreadable"] != nil, "Wait by argument")
        for id in [27, 33, 48] {
            let line = String(decoding: try r.reply(id).line, as: UTF8.self)
            try require(!line.contains(daemonArg) && !line.contains(clientArg), "Response \(id) disclosed argument")
        }

        let started = try r.content(30), named = try r.content(31)
        try require(started["state"] as? String == "running" && started["includeChildren"] as? Bool == true
                    && started.object("aggregate")["cpuPercent"] == nil && started.int("validSamples") == 0, "Initial track sample")
        try require(named["state"] as? String == "running" && named.int("restartCount") == 0
                    && named.object("aggregate").int("membersSeen") >= 2, "Track by name")
        guard let ping = r.order.firstIndex(of: 41), let wait = r.order.firstIndex(of: 40) else {
            throw SmokeFailure("Missing concurrent ping or CPU wait")
        }
        try require(ping < wait, "Ping blocked behind wait")
        let busy = try r.content(40), exited = try r.content(42), memory = try r.content(44)
        try require(busy["state"] as? String == "timed_out" && busy.objects("culprits").first?["pid"] as? Int == spawner, "Busy process culprit")
        try require(exited["state"] as? String == "met" && exited.field("elapsedSeconds", as: Double.self) < 5, "Process exit wait")
        try require(r.replies[43] == nil && r.replies[47] == nil, "Cancelled waits or queued calls responded")
        try require(["met", "timed_out"].contains(memory.field("state"))
                    && !memory.object("lastObservation").field("memoryPressure", as: String.self).isEmpty, "Memory pressure wait")
        try require(r.content(45)["state"] as? String == "timed_out" && r.content(45)["culprits"] != nil, "System idle timeout")
        try require(r.content(46)["state"] as? String == "unavailable", "Inaccessible process exit wait")
        let track = try started.field("trackId", as: String.self)
        try require(r.content(32).objects("tracks").contains { $0["trackId"] as? String == track && $0["inThisSession"] as? Bool == true },
                    "Active track missing from list")
        for id in r.order where id >= 20 {
            try require(r.wireSize(id) <= 4096, "Response \(id) exceeds 4 KiB (\(try r.wireSize(id)) bytes)")
        }
        return track
    }
    let activity = try Data(contentsOf: h.home.appendingPathComponent("activity.jsonl"))
    let activityText = String(decoding: activity, as: UTF8.self)
    try require(!activityText.contains(daemonArg) && !activityText.contains(clientArg), "Activity disclosed argument")
    let activityRows = try activity.split(separator: 10).map(jsonObject)
    for (name, detail) in [("find_processes", "by path with args filter"), ("track_processes", "start by name with args filter"),
                           ("wait_for", "cpu_idle with args filter")] {
        try require(activityRows.contains { $0["tool"] as? String == name && $0["detail"] as? String == detail }, "Missing activity: \(detail)")
    }
    try checkSavedTrack(h, track: track, daemon: daemon)
    let rowsURL = h.home.appendingPathComponent("rows.jsonl")
    let summary = try jsonObject(cliOutput(h, ["track", "--pid", String(spawner), "--children", "--duration", "10", "--interval", "1", "--jsonl", rowsURL.path]))
    let rows = try Data(contentsOf: rowsURL).split(separator: 10).map(jsonObject)
    try require(summary["state"] as? String == "ended" && summary["endReason"] as? String == "duration_elapsed"
                && summary.object("spawn").int("forks") >= 10 && rows.count >= 5 && (try rows.last?.int("forks") ?? 0) > 0,
                "CLI track summary and JSONL fork samples")
}

private func checkSavedTrack(_ h: Harness, track: String, daemon: Int) throws {
    let query = try jsonLines([handshake, tool(50, "track_processes", ["action": "status", "trackId": track])])
    try checkedSession(h, query) { r in
        let saved = try r.content(50), spawn = try saved.object("spawn"), aggregate = try saved.object("aggregate")
        try require(saved["state"] as? String == "stopped" && saved["endReason"] as? String == "session_ended"
                    && saved.int("validSamples") >= 3 && aggregate.object("cpuPercent").field("max", as: Double.self) > 0,
                    "Track summary after session ended")
        try require(aggregate["lifetimeMaxFootprintBytes"] == nil && aggregate.int("largestProcessLifetimePeakBytes") > 0,
                    "Track footprint peak")
        let forks = try spawn.int("forks")
        try require(spawn["method"] as? String == "kqueue+polling" && forks >= 10
                    && spawn.int("unattributedForks") == max(0, forks - spawn.int("childrenAttributed"))
                    && spawn.field("forksPerBucket", as: [Int].self).reduce(0, +) == forks
                    && r.wireSize(50) <= 4096, "Fork counts, buckets and saved response size")
    }

    let runs = try String(contentsOf: h.home.appendingPathComponent("durations/v1.jsonl"), encoding: .utf8).split(separator: "\n")
    let pattern = #"^\{"durationSeconds":[0-9.]+,"exitResolutionSeconds":[0-9.]+,"exitedAt":"[0-9TZ:-]{20}","pid":[0-9]+,"sig":"[0-9a-f]{64}","startToken":"[0-9]+"\}$"#
    try require(!runs.isEmpty && runs.allSatisfy { $0.range(of: pattern, options: .regularExpression) != nil }, "Signed duration record format")

    let lookup = try jsonLines([handshake, tool(60, "find_processes", ["pid": daemon, "includeBaseline": true])])
    try checkedSession(h, lookup) { r in
        let content = try r.content(60)
        guard let baseline = try content.objects("baselines").first else { throw SmokeFailure("Missing persisted baseline") }
        try require(baseline["label"] as? String == "sleep" && baseline.int("runs") >= 1
                    && content.objects("processes").first?["baselineIndex"] as? Int == 0, "Persisted baseline lookup")
    }
    _ = try cliOutput(h, ["baselines", "clear"])
    try checkedSession(h, lookup) { r in
        let content = try r.content(60), rows = try content.objects("processes")
        try require(content.objects("baselines").isEmpty && rows.first?["pid"] as? Int == daemon
                    && rows.first?["baselineIndex"] == nil, "Baseline clear")
    }
}

func smoke(_ h: Harness) throws {
    try checkInitialSession(h)
    try checkHistory(h)
    try checkProcessSession(h)
    print("MCP smoke test passed")
}
