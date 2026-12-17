import AppKit
import Combine
import UserNotifications
@preconcurrency import CydeckCore

struct CPUPoint: Equatable, Sendable {
    let id: UInt64
    let value: Double
}

struct ScreenSnapshot {
    var revision: UInt64 = 0
    var sample: Snapshot?
    var hardware = MacHardware.current()
    var gpuHistory: [CPUPoint] = []
    var cpuHistory: [CPUPoint] = []
    var topProcesses: [ProcessUsage] = []
    var tree: ProcessTree?
    var orphans: OrphanReport?
    var externalDevices: ExternalDeviceReport?
    var terminations: [AppModel.TerminationResult] = []
    var agents: [ActivityStore.Presence] = []
    var recentCalls: [ActivityStore.Call] = []
    var recordingError: String?
    var quietEvent: TimeInterval?
    var warningGeneration: UInt64 = 0
    var memoryRelief = MemoryReliefState.idle
    var registrations: [AgentTarget: AppModel.AgentRow] = [:]
    var menuBarOptions = MenuBarOptions()
    var overlayOptions = OverlayHUDOptions()
    var panelAppearance = PanelAppearance.cydeck
    var soundEnabled = true
    var crtEffectEnabled = true
    var iceShield = ICEShieldLevel.standard
    var launchAtLogin = LaunchAtLoginState()

    var canRequestMemoryReliefNotification: Bool { memoryRelief.canRequest(for: sample) }

    func sessionCount(_ target: AgentTarget) -> Int {
        agents.filter { AppModel.target(of: $0) == target }.count
    }

    var otherClients: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for p in agents where AppModel.target(of: p) == nil { counts[p.client ?? p.name, default: 0] += 1 }
        return counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map { ($0.key, $0.value) }
    }
}

@MainActor
final class AppModel {
    nonisolated static let refreshInterval: TimeInterval = 2
    nonisolated static let overlayRefreshInterval: TimeInterval = 1
    nonisolated static let slowMetricsInterval: TimeInterval = 30
    nonisolated static let agentRecheckInterval: TimeInterval = 30
    nonisolated static let sparklineLength = 60
    nonisolated static let visibleCallLimit = 6

    private(set) var screen = ScreenSnapshot()
    // Raw readings stay outside ScreenSnapshot so status/HUD updates never copy the history.
    private(set) var historyPoints: [HistoryPoint] = []
    private(set) var observedScans: [HistoryScan] = []
    private(set) var recordedCalls: [ActivityStore.Call] = []
    private let defaults: UserDefaults
    private let memoryRelief: MemoryRelief
    var menuBarOptions: MenuBarOptions { screen.menuBarOptions }
    var overlayOptions: OverlayHUDOptions { screen.overlayOptions }
    var crtEffectEnabled: Bool { screen.crtEffectEnabled }

    func requestMemoryReliefNotification() { memoryRelief.request(for: screen.sample) }

    func cancelMemoryReliefNotification() { memoryRelief.cancel() }

    func setPanelAppearance(_ appearance: PanelAppearance) {
        guard screen.panelAppearance != appearance else { return }
        defaults.set(appearance.rawValue, forKey: "panelAppearance")
        screen.panelAppearance = appearance
        publishScreen()
        statusUpdates.send()
    }

    func setCRTEffectEnabled(_ enabled: Bool) {
        guard enabled != crtEffectEnabled else { return }
        defaults.set(enabled, forKey: "crtEffectEnabled")
        screen.crtEffectEnabled = enabled
        publishScreen()
        statusUpdates.send()
    }

    var iceShield: ICEShieldLevel { screen.iceShield }

    /// CFG `ICE Shield`: persisted in `UserDefaults`; scales overload VFX only, never telemetry.
    func setICEShield(_ level: ICEShieldLevel) {
        guard level != iceShield else { return }
        level.save(to: defaults)
        screen.iceShield = level
        publishScreen()
        statusUpdates.send()
    }

    var soundEnabled: Bool { screen.soundEnabled }

    func setMenuBarOptions(_ next: MenuBarOptions) {
        let options = next.normalized()
        guard options != menuBarOptions else { return }
        options.save(to: defaults)
        screen.menuBarOptions = options
        CyberSoundPlayer.shared.play(.toggle)
        publishScreen()
        statusUpdates.send()
    }

    func setOverlayOptions(_ next: OverlayHUDOptions) {
        guard next != overlayOptions else { return }
        next.save(to: defaults)
        screen.overlayOptions = next
        publishScreen()
        statusUpdates.send()
    }

    func setSoundEnabled(_ enabled: Bool) {
        guard enabled != soundEnabled else { return }
        CyberSoundPlayer.shared.setEnabled(enabled, playFeedback: true)
        screen.soundEnabled = enabled
        publishScreen()
    }

    private var activeWarnings: [PanelWarning] = []
    var hasWarning: Bool { !activeWarnings.isEmpty }
    let screenUpdates = PassthroughSubject<ScreenSnapshot, Never>()
    let statusUpdates = PassthroughSubject<Void, Never>()

    struct AgentRow: Equatable {
        var state: RegistrationState?
        /// The agent CLI used to check or change the entry.
        var cliPath: String?
        /// Fingerprint of the existing entry; a confirmed replace names it.
        var fingerprint: String?
        var operation: String?
        var busy: Bool { operation != nil }
        var resultID: UInt64 = 0
        var busyGeneration: UInt64 = 0
        var message: String?
        var messageIsError = false
        /// The registrar's own (English) wording, shown on hover; also what `cydeck install` prints.
        var messageDetail: String?
    }

    /// What a heavy process scan needs; built on the main thread, read on the process queue.
    struct ProcessScanRequest: Sendable {
        let generation: UInt64
        let sessions: [ActivityStore.Presence]
        let rule: OriginAlertRule?
        let home: URL
    }

    struct ProcessScanResult: Sendable {
        /// False when the scan only primed per-process CPU counters, or the Host closed during the scan.
        var fresh = false
        var top: [ProcessUsage] = []
        var tree: ProcessTree?
        var orphans: OrphanReport?
        var alerts: [AgentSessions.Busy] = []
    }

    /// The two sampling lanes. The fast lane reads CPU/GPU/MEM/DISK/NET only and never touches the process
    /// table; the heavy lane enumerates processes, builds the origin tree, orphan report and alert crossings.
    /// Each lane owns its own `SystemSampler` (not thread-safe) and runs on its own serial queue.
    struct SamplingLanes: Sendable {
        let fast: @Sendable () -> Snapshot
        let processes: @Sendable (ProcessScanRequest) -> ProcessScanResult
        let externalDevices: @Sendable () -> ExternalDeviceReport

        init(fast: @escaping @Sendable () -> Snapshot,
             processes: @escaping @Sendable (ProcessScanRequest) -> ProcessScanResult,
             externalDevices: @escaping @Sendable () -> ExternalDeviceReport = { ExternalDeviceProbe.collect() }) {
            self.fast = fast
            self.processes = processes
            self.externalDevices = externalDevices
        }

        fileprivate static func live(gate: ProcessGeneration, orphanPoll: OrphanPoll) -> SamplingLanes {
            let sampler = SystemSampler(slowMetricsInterval: AppModel.slowMetricsInterval, includeImportantDiskUsage: false)
            // Its system metrics are discarded: cache disk and battery for good so the scan pays only for the
            // process table plus the cheap host counters.
            let processSampler = SystemSampler(slowMetricsInterval: .greatestFiniteMagnitude, includeImportantDiskUsage: false)
            let crossings = OriginCrossings()
            return SamplingLanes(fast: {
                let before = sampler.slowMetricReads
                let snapshot = sampler.sample(includeProcesses: false)
                if sampler.slowMetricReads != before { PanelTrace.marker("slow-sample") }
                return snapshot
            }, processes: { request in
                Self.scanProcesses(request, sampler: processSampler, gate: gate, crossings: crossings, orphanPoll: orphanPoll)
            })
        }

        private static func scanProcesses(_ request: ProcessScanRequest, sampler: SystemSampler, gate: ProcessGeneration,
                                          crossings: OriginCrossings, orphanPoll: OrphanPoll) -> ProcessScanResult {
            let generation = request.generation
            var entries: [Proc.Entry] = []
            let snapshot = sampler.sample { _ in
                gate.enumerate(generation) {
                    entries = Proc.currentUserTable() ?? []
                    return entries.map(\.pid)
                }
            }
            let processes = snapshot.topProcesses ?? []
            var result = ProcessScanResult()
            result.fresh = sampler.processCPUIsFresh && gate.allows(generation)
            let crossed = crossings.crossed(processes: result.fresh ? processes : [], rule: request.rule, generation: generation)
            guard result.fresh else { return result }
            result.top = sampler.topProcesses(sortedBy: .cpu, limit: 3, from: processes, includeParent: false)
            result.tree = ProcessTree(entries: entries, processes: processes, sessions: request.sessions, at: snapshot.timestamp)
            if !entries.isEmpty, orphanPoll.due() {
                result.orphans = OrphanReport.collect(home: request.home, presences: request.sessions, table: entries,
                                                      now: snapshot.timestamp)
            }
            if !crossed.isEmpty, let rule = request.rule {
                let origins = OriginSnapshot(processes: processes, entries: entries, sessions: request.sessions)
                result.alerts = crossed.compactMap { origins.explain($0, metric: rule.metric) }
            }
            return result
        }
    }

    nonisolated static let historyBacklogLimit = 30

    private let lanes: SamplingLanes
    private let history: HistoryStore
    private let activity: ActivityStore
    /// Fast lane. Work items carry their own QoS: user-initiated while a Host is exposed, utility when hidden.
    private let samplerQueue = DispatchQueue(label: "cydeck.sampler", qos: .utility, autoreleaseFrequency: .workItem)
    /// Heavy lane: process enumeration, origin tree, orphans and alert crossings. Runs only while exposed.
    private let processQueue = DispatchQueue(label: "cydeck.processes", qos: .utility, autoreleaseFrequency: .workItem)
    private let storeQueue = DispatchQueue(label: "cydeck.store", qos: .utility, autoreleaseFrequency: .workItem)
    private let registrationQueue = DispatchQueue(label: "cydeck.registration", qos: .userInitiated, attributes: .concurrent, autoreleaseFrequency: .workItem)
    private let loginItemQueue = DispatchQueue(label: "cydeck.loginItem", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let activityPoll = ActivityPoll()
    private let processGate: ProcessGeneration
    private let orphanPoll: OrphanPoll
    private let activityLease: ActivityLease
    private var activityToken: NSObjectProtocol?
    // Single-flight state for the background lanes; main-thread only.
    private var fastInFlight = false
    private var fastPending = false
    private var processInFlight = false
    private var processRescan = false
    private var scanPolicy = HighLoadPolicy()
    private var activityInFlight = false
    private var devicesInFlight = false
    private var lastDevicesSample: TimeInterval = -.infinity
    private var historyBacklog: [HistoryPoint] = []
    private var historyWriting = false
    private let termination: OrphanTermination.System
    private let launchAtLogin: LaunchAtLoginOperations
    /// Called when the first Host becomes exposed (true) or the last one stops being exposed (false).
    var exposureChanged: ((Bool) -> Void)?
    /// Called when the presence poll sees a change in the live Sessions.
    var sessionsChanged: (() -> Void)?
    private var timer: Timer?
    private var overlayVisible = false
    private var pointID: UInt64 = 0
    private lazy var registration = RegistrationOperations(AgentRegistrar(binaryPath: cliPath))
    private var checking: Set<AgentTarget> = []
    private var confirmedReplacements: [AgentTarget: String] = [:]

    @discardableResult
    func setExposed(_ id: String, exposed: Bool) -> Bool {
        switch processGate.setExposed(id, exposed) {
        case .first:
            if activityToken == nil { activityToken = activityLease.acquire() }
            scanPolicy.reset()
            if processInFlight { processRescan = true }
            exposureChanged?(true)
            refreshLaunchAtLogin()
            refreshRegistrations()
            refresh()
            return true
        case .last:
            if let token = activityToken {
                activityToken = nil
                activityLease.release(token)
            }
            processRescan = false
            exposureChanged?(false)
            orphanPoll.reset()
            observedScans.removeAll()
            if !screen.topProcesses.isEmpty || screen.tree != nil || screen.orphans != nil || screen.externalDevices != nil {
                screen.tree = nil
                screen.orphans = nil
                screen.topProcesses = []
                screen.externalDevices = nil
                lastDevicesSample = -.infinity
                publishScreen()
            }
        case .unchanged:
            break
        }
        return false
    }

    private func publishScreen() {
        screen.revision += 1
        if processGate.ticket() != nil { screenUpdates.send(screen) }
    }

    func setOverlayVisible(_ visible: Bool) {
        guard overlayVisible != visible else { return }
        overlayVisible = visible
        scheduleTimer()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let interval = overlayVisible ? Self.overlayRefreshInterval : Self.refreshInterval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = overlayVisible ? 0.05 : 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    init(directory: URL = CydeckPaths.home, registration: RegistrationOperations? = nil,
         processGate: ProcessGeneration = ProcessGeneration(), termination: OrphanTermination.System? = nil,
         launchAtLogin: LaunchAtLoginOperations = .live, defaults: UserDefaults = .standard,
         lanes: SamplingLanes? = nil, activityLease: ActivityLease = .live) {
        self.defaults = defaults
        memoryRelief = MemoryRelief(notifications: .live)
        self.activityLease = activityLease
        let orphanPoll = OrphanPoll()
        self.orphanPoll = orphanPoll
        self.lanes = lanes ?? .live(gate: processGate, orphanPoll: orphanPoll)
        screen.menuBarOptions = .load(from: defaults)
        screen.overlayOptions = .load(from: defaults)
        screen.panelAppearance = PanelAppearance(rawValue: defaults.string(forKey: "panelAppearance") ?? "") ?? .cydeck
        screen.crtEffectEnabled = defaults.object(forKey: "crtEffectEnabled") as? Bool ?? true
        screen.iceShield = .load(from: defaults)
        screen.soundEnabled = CyberSoundPlayer.loadEnabled(from: defaults)
        history = HistoryStore(directory: directory)
        self.termination = termination ?? .live(home: directory)
        self.launchAtLogin = launchAtLogin
        activity = ActivityStore(directory: directory)
        self.processGate = processGate
        memoryRelief.onChange = { [weak self] state in
            guard let self else { return }
            self.screen.memoryRelief = state
            self.publishScreen()
        }
        if let registration { self.registration = registration }
        refreshLaunchAtLogin()
        storeQueue.async { [weak self, history] in
            let stored = history.points(since: Date().addingTimeInterval(-3600))
            let cutoff = Date().addingTimeInterval(-Self.refreshInterval * Double(Self.sparklineLength))
            let recent = stored.filter { $0.t >= cutoff }
            DispatchQueue.main.async {
                guard let self else { return }
                // This read is queued before the first refresh. Keep samples delivered while reading.
                self.historyPoints.insert(contentsOf: stored, at: 0)
                if self.screen.cpuHistory.isEmpty {
                    self.screen.cpuHistory = recent.compactMap(\.cpuPercent).suffix(Self.sparklineLength).map { self.point($0) }
                }
                if self.screen.gpuHistory.isEmpty {
                    self.screen.gpuHistory = recent.compactMap(\.gpuPercent).suffix(Self.sparklineLength).map { self.point($0) }
                }
                if !self.screen.cpuHistory.isEmpty || !self.screen.gpuHistory.isEmpty {
                    self.publishScreen()
                    self.statusUpdates.send()
                }
            }
        }
        refresh()
        scheduleTimer()
    }

    deinit {
        timer?.invalidate()
        if let activityToken { activityLease.release(activityToken) }
    }

    private func point(_ value: Double) -> CPUPoint {
        pointID += 1
        return CPUPoint(id: pointID, value: value)
    }

    /// One timer tick. Each background lane is single-flight, so when a pass slows down under 100 % CPU the
    /// 2 s ticks coalesce instead of piling closures onto the queues.
    func refresh() {
        refreshTelemetry()
        refreshProcesses()
        refreshActivity()
        refreshExternalDevices()
    }

    /// Zero-TCC external implant probe, polled every 4s only while a Host is exposed.
    private func refreshExternalDevices() {
        guard processGate.ticket() != nil, !devicesInFlight else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard screen.externalDevices == nil || now - lastDevicesSample >= 4.0 else { return }
        devicesInFlight = true
        lastDevicesSample = now
        let gate = processGate
        let ticket = gate.ticket()
        samplerQueue.async(qos: .utility, flags: .enforceQoS) { [weak self, lanes] in
            let report = lanes.externalDevices()
            DispatchQueue.main.async {
                guard let self else { return }
                self.devicesInFlight = false
                guard let ticket, gate.allows(ticket) else { return }
                if self.screen.externalDevices?.slots != report.slots {
                    self.screen.externalDevices = report
                    self.publishScreen()
                }
            }
        }
    }

    /// Fast lane: system metrics, sparklines and the menu bar. One pass in flight plus one coalesced follow-up.
    private func refreshTelemetry() {
        guard !fastInFlight else {
            fastPending = true
            return
        }
        fastInFlight = true
        // An exposed Host is the user waiting on the panel: don't let a background compile starve its updates.
        let qos: DispatchQoS = (processGate.ticket() != nil || overlayVisible) ? .userInitiated : .utility
        samplerQueue.async(qos: qos, flags: .enforceQoS) { [weak self, lanes] in
            let snapshot = lanes.fast()
            let measuredAt = ContinuousClock.now
            DispatchQueue.main.async {
                guard let self else { return }
                self.fastInFlight = false
                self.apply(snapshot: snapshot, measuredAt: measuredAt)
                if self.fastPending {
                    self.fastPending = false
                    self.refreshTelemetry()
                }
            }
        }
    }

    private var currentCPUPercent: Double? {
        guard let sample = screen.sample, sample.isAvailable("cpu") else { return nil }
        return sample.cpu.usagePercent
    }

    /// Heavy lane: only while a Host is exposed, never two scans at once, spaced by `HighLoadPolicy`.
    private func refreshProcesses() {
        guard let generation = processGate.ticket(), !processInFlight else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard scanPolicy.isDue(at: now, cpuPercent: currentCPUPercent) else { return }
        scanPolicy.began(at: now)
        processInFlight = true
        let request = ProcessScanRequest(generation: generation, sessions: screen.agents,
                                         rule: OriginAlertRule.current(), home: history.directory)
        processQueue.async { [weak self, lanes] in
            let started = DispatchTime.now().uptimeNanoseconds
            let result = lanes.processes(request)
            let duration = Double(DispatchTime.now().uptimeNanoseconds &- started) / 1e9
            DispatchQueue.main.async {
                self?.finishProcessScan(result, request: request, duration: duration)
            }
        }
    }

    private func finishProcessScan(_ result: ProcessScanResult, request: ProcessScanRequest, duration: TimeInterval) {
        processInFlight = false
        scanPolicy.finished(duration: duration)
        if result.fresh, processGate.allows(request.generation) {
            if let tree = result.tree, !result.top.isEmpty {
                observedScans.append(HistoryScan(tree: tree, top: result.top))
                let cutoff = tree.observedAt.addingTimeInterval(-900)
                observedScans.removeAll { $0.at < cutoff || $0.at > tree.observedAt }
            }
            screen.tree = result.tree
            if let orphans = result.orphans { screen.orphans = orphans }
            if !result.top.isEmpty { screen.topProcesses = result.top }
            if !result.alerts.isEmpty, let rule = request.rule {
                notify(result.alerts, rule: rule, generation: request.generation)
            }
            publishScreen()
        }
        // A Host was exposed again while a stale scan ran: scan for the new generation now.
        if processRescan {
            processRescan = false
            refreshProcesses()
        }
    }

    /// Agent presence and recent calls. Skips the tick while the previous read is still on the store queue.
    private func refreshActivity() {
        guard !activityInFlight else { return }
        activityInFlight = true
        storeQueue.async { [weak self, activity, activityPoll] in
            let due = activityPoll.due(token: activity.changeToken(), recheck: Self.agentRecheckInterval)
            let agents = due ? activity.connectedAgents() : nil
            let records = due ? Array(activity.recentCalls(limit: ActivityStore.logCapacity).reversed()) : []
            let calls = Array(records.prefix(Self.visibleCallLimit))
            DispatchQueue.main.async {
                guard let self else { return }
                self.activityInFlight = false
                if due { self.recordedCalls = records }
                guard let agents, self.screen.agents != agents || self.screen.recentCalls != calls else { return }
                let sessionsChanged = self.screen.agents != agents
                self.screen.agents = agents
                if sessionsChanged { self.sessionsChanged?() }
                if calls.contains(where: { !self.screen.recentCalls.contains($0) }) {
                    self.screen.quietEvent = PanelTrace.now
                }
                self.screen.recentCalls = calls
                self.publishScreen()
                self.statusUpdates.send()
            }
        }
    }

    private func notify(_ rows: [AgentSessions.Busy], rule: OriginAlertRule, generation: UInt64?) {
        guard OriginAlertRule.supportsNotifications else { return }
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized else { return }
            for row in rows {
                guard processGate.allows(generation), OriginAlertRule.current() == rule else { return }
                let content = UNMutableNotificationContent()
                content.title = "\(row.name) · \(rule.metric.label) \(rule.metric.reading(row))"
                content.body = row.originLabel
                try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            }
        }
    }

    private func apply(snapshot: Snapshot, measuredAt: ContinuousClock.Instant) {
        guard snapshot.sampleIntervalSeconds > 0 else { return }
        let previousWarnings = activeWarnings
        let currentWarnings = PanelWarning.active(in: snapshot)
        activeWarnings = currentWarnings
        if currentWarnings.contains(where: { !previousWarnings.contains($0) }) {
            screen.quietEvent = PanelTrace.now
            if processGate.ticket() != nil { CyberSoundPlayer.shared.play(.warning) }
        }
        if previousWarnings.isEmpty, !currentWarnings.isEmpty { screen.warningGeneration += 1 }
        let historyPoint = HistoryPoint(snapshot: snapshot)
        if let last = historyPoints.last, last.t > historyPoint.t { historyPoints.removeAll() }
        historyPoints.append(historyPoint)
        if historyPoints.count > 3700 { historyPoints.removeFirst(historyPoints.count - 3600) }
        screen.sample = snapshot
        if snapshot.isAvailable("cpu") {
            screen.cpuHistory.append(point(snapshot.cpu.usagePercent))
            if screen.cpuHistory.count > Self.sparklineLength { screen.cpuHistory.removeFirst() }
        }
        if snapshot.isAvailable("gpu"), let gpu = snapshot.gpu {
            screen.gpuHistory.append(point(gpu.usagePercent))
            if screen.gpuHistory.count > Self.sparklineLength { screen.gpuHistory.removeFirst() }
        }
        PanelTrace.event("Sample published")
        publishScreen()
        statusUpdates.send()
        recordHistory(historyPoint)
        memoryRelief.observe(snapshot, at: measuredAt)
    }

    /// History writes: one batch on the store queue at a time; points that arrive meanwhile wait in a backlog
    /// capped at `historyBacklogLimit` (oldest dropped), so a disk stall never queues unbounded closures.
    private func recordHistory(_ point: HistoryPoint) {
        historyBacklog.append(point)
        if historyBacklog.count > Self.historyBacklogLimit {
            historyBacklog.removeFirst(historyBacklog.count - Self.historyBacklogLimit)
        }
        if !historyWriting { writeHistory() }
    }

    private func writeHistory() {
        guard !historyBacklog.isEmpty else { return }
        let batch = historyBacklog
        historyBacklog.removeAll()
        historyWriting = true
        storeQueue.async { [weak self, history] in
            var message: String?
            for point in batch {
                do {
                    try history.record(point)
                    message = nil
                } catch {
                    message = "\(error)"
                }
            }
            DispatchQueue.main.async { [message] in
                guard let self else { return }
                self.historyWriting = false
                if self.screen.recordingError != message {
                    self.screen.recordingError = message
                    self.publishScreen()
                }
                self.writeHistory()
            }
        }
    }

    // MARK: Orphans

    struct TerminationResult: Equatable {
        let pid: Int32
        let name: String
        let message: String
        let isError: Bool
    }

    /// Runs the confirmed termination off the main thread and shows its result (ORP-035).
    func terminate(_ row: OrphanReport.Row) {
        showTermination(.init(pid: row.pid, name: row.name, message: L10n.text("termination.sending"), isError: false))
        let language = L10n.language
        registrationQueue.async { [weak self, termination] in
            let outcome = OrphanTermination.run(pid: row.pid, startToken: row.startToken, agent: row.agent, system: termination)
            DispatchQueue.main.async {
                guard let self else { return }
                self.orphanPoll.reset()
                let message = L10n.withLocale(language.rawValue) { outcome.message }
                self.showTermination(.init(pid: row.pid, name: row.name, message: message, isError: outcome.isError))
            }
        }
    }

    private func showTermination(_ result: TerminationResult) {
        screen.terminations.removeAll { $0.pid == result.pid && $0.name == result.name }
        screen.terminations.insert(result, at: 0)
        screen.terminations = Array(screen.terminations.prefix(3))
        publishScreen()
    }

    // MARK: Menu bar

    /// A metric that couldn't be read shows "—", never 0%.
    nonisolated static func title(for s: Snapshot) -> String {
        let cpu = s.isAvailable("cpu") ? "\(Int(s.cpu.usagePercent.rounded()))%" : "—"
        let mem = s.isAvailable("memory") ? "\(Int(s.memory.usedPercent.rounded()))%" : "—"
        if s.gpu != nil || !s.isAvailable("gpu") {
            let gpu = (s.isAvailable("gpu") ? s.gpu.map { "\(Int($0.usagePercent.rounded()))%" } : nil) ?? "—"
            return "CPU \(cpu)  GPU \(gpu)  MEM \(mem)"
        }
        return "CPU \(cpu)  MEM \(mem)"
    }

    /// True for a few seconds after an agent called a tool, so the menu bar can show it.
    var agentActiveRecently: Bool {
        guard let last = screen.recentCalls.first else { return false }
        return Date().timeIntervalSince(last.date) < 6
    }

    var cliPath: String {
        let dir = Bundle.main.executableURL?.deletingLastPathComponent()
            ?? URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        return dir.appendingPathComponent("cydeck").path
    }

    // MARK: Launch at login

    func refreshLaunchAtLogin() {
        guard !screen.launchAtLogin.busy else { return }
        let language = L10n.language
        loginItemQueue.async { [weak self, launchAtLogin] in
            let status = launchAtLogin.status()
            let next = L10n.withLocale(language.rawValue) {
                LaunchAtLoginState.refreshed(from: status)
            }
            DispatchQueue.main.async {
                guard let self, !self.screen.launchAtLogin.busy, self.screen.launchAtLogin != next else { return }
                self.screen.launchAtLogin = next
                self.publishScreen()
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard !screen.launchAtLogin.busy else { return }
        let language = L10n.language
        screen.launchAtLogin.busy = true
        screen.launchAtLogin.message = nil
        screen.launchAtLogin.messageIsError = false
        screen.launchAtLogin.offerSettings = false
        publishScreen()
        loginItemQueue.async { [weak self, launchAtLogin] in
            let next: LaunchAtLoginState
            if launchAtLogin.status() == .unsupported {
                next = L10n.withLocale(language.rawValue) {
                    .applied(requested: enabled, after: .unsupported, error: nil)
                }
            } else {
                var failure: Error?
                do {
                    try launchAtLogin.setEnabled(enabled)
                } catch {
                    failure = error
                    LaunchAtLoginOperations.logFailure(error, enabled: enabled)
                }
                let finalStatus = launchAtLogin.status()
                next = L10n.withLocale(language.rawValue) {
                    .applied(requested: enabled, after: finalStatus, error: failure)
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.screen.launchAtLogin = next
                self.publishScreen()
            }
        }
    }

    func openLoginItemsSettings() {
        launchAtLogin.openSettings()
    }

    // MARK: Agent registration

    func refreshRegistrations() {
        let targets = AgentTarget.allCases.filter { screen.registrations[$0]?.busy != true }
        for t in targets {
            var row = screen.registrations[t] ?? AgentRow()
            if row.state != nil { row.busyGeneration += 1 }
            row.operation = L10n.text("agent.checking")
            screen.registrations[t] = row
            checking.insert(t)
            registrationQueue.async { [weak self, registration] in
                let status = registration.status(t)
                DispatchQueue.main.async {
                    guard let self else { return }
                    var row = self.screen.registrations[t] ?? AgentRow()
                    row.state = status.state
                    row.cliPath = status.cliPath
                    row.fingerprint = status.entryFingerprint
                    row.operation = nil
                    self.screen.registrations[t] = row
                    self.checking.remove(t)
                    if let fingerprint = self.confirmedReplacements.removeValue(forKey: t) {
                        self.perform(.replace(fingerprint: fingerprint), t)
                    } else {
                        self.publishScreen()
                    }
                }
            }
        }
        if !targets.isEmpty { publishScreen() }
    }

    enum Action: Equatable {
        case connect, disconnect
        /// Overwrite another server named cydeck; `fingerprint` names the entry the user confirmed.
        case replace(fingerprint: String)
    }

    struct RegistrationOperations {
        let status: @Sendable (AgentTarget) -> RegistrationStatus
        let perform: @Sendable (Action, AgentTarget) -> RegistrationOutcome

        init(status: @escaping @Sendable (AgentTarget) -> RegistrationStatus,
             perform: @escaping @Sendable (Action, AgentTarget) -> RegistrationOutcome) {
            self.status = status
            self.perform = perform
        }

        init(_ registrar: AgentRegistrar) {
            self.init(status: { registrar.status($0) }, perform: { action, target in
                switch action {
                case .connect: return registrar.install(target)
                case .disconnect: return registrar.uninstall(target)
                case .replace(let fingerprint): return registrar.replaceConfirmedConflict(target, fingerprint: fingerprint)
                }
            })
        }
    }

    func perform(_ action: Action, _ target: AgentTarget) {
        if case .replace(let fingerprint) = action, checking.contains(target) {
            if confirmedReplacements[target] == nil { confirmedReplacements[target] = fingerprint }
            return
        }
        guard screen.registrations[target]?.busy != true else { return }
        var row = screen.registrations[target] ?? AgentRow()
        if row.state != nil { row.busyGeneration += 1 }
        switch action {
        case .connect: row.operation = L10n.text("agent.connecting")
        case .disconnect: row.operation = L10n.text("agent.disconnecting")
        case .replace: row.operation = L10n.text("agent.replacing")
        }
        row.message = nil
        row.messageDetail = nil
        screen.registrations[target] = row
        publishScreen()
        let language = L10n.language
        registrationQueue.async { [weak self, registration] in
            let outcome = registration.perform(action, target)
            let message = L10n.withLocale(language.rawValue) { Self.message(for: outcome) }
            DispatchQueue.main.async {
                guard let self else { return }
                var row = self.screen.registrations[target] ?? AgentRow()
                row.operation = nil
                row.resultID += 1
                row.state = outcome.status.state
                row.cliPath = outcome.status.cliPath
                row.fingerprint = outcome.status.entryFingerprint
                row.messageIsError = !outcome.ok
                row.message = message
                row.messageDetail = outcome.ok ? nil : outcome.message
                self.screen.registrations[target] = row
                CyberSoundPlayer.shared.play(outcome.ok ? .success : .warning)
                self.publishScreen()
            }
        }
    }

    nonisolated static func message(for o: RegistrationOutcome) -> String {
        guard o.ok else {
            let backup = o.backup.map { L10n.text("agent.backup", ($0 as NSString).abbreviatingWithTildeInPath) } ?? ""
            // A change was attempted (a backup exists) or may have been: report the state read back afterwards,
            // not a guess like "left unchanged". The registrar's exact words are in the row's tooltip.
            if o.backup == nil {
                switch o.status.state {
                case .agentNotFound: return L10n.text("agent.missing", o.target.displayName)
                case .nameConflict: return L10n.text("agent.conflict")
                case .checkFailed: return L10n.text("agent.unreadable")
                default: break
                }
            }
            return L10n.text("agent.failure", stateLabel(o.status.state), backup)
        }
        let backup = o.backup.map { L10n.text("agent.backup", ($0 as NSString).abbreviatingWithTildeInPath) } ?? ""
        switch o.action {
        case "replaced":
            return L10n.text("agent.replaced", backup) + (o.target == .claudeDesktop ? L10n.text("agent.restart") : L10n.text("agent.newSession"))
        case "registered", "updated", "already_registered":
            return o.target == .claudeDesktop ? L10n.text("agent.registeredRestart") : L10n.text("agent.registeredSession")
        case "removed", "not_registered":
            return o.target == .claudeDesktop ? L10n.text("agent.disconnectedRestart") : L10n.text("agent.disconnected")
        default:
            return o.message
        }
    }

    /// Localized label for a registration state (the row's status text and failure summaries).
    nonisolated static func stateLabel(_ state: RegistrationState) -> String {
        switch state {
        case .notInstalled: return L10n.text("agent.offline")
        case .installed: return L10n.text("agent.registered")
        case .pathUpdateNeeded: return L10n.text("agent.pathChanged")
        case .nameConflict: return L10n.text("agent.otherEntry")
        case .checkFailed: return L10n.text("agent.checkFailed")
        case .agentNotFound: return L10n.text("agent.notInstalled")
        }
    }

    /// Which agent target a connected session belongs to (from its handshake name), if any.
    nonisolated static func target(of p: ActivityStore.Presence) -> AgentTarget? {
        target(client: p.client ?? p.name, agentName: p.agentName)
    }

    /// Agent target of a client or session name (`claude-code`, `codex`, …), if any.
    nonisolated static func target(client: String, agentName: String? = nil) -> AgentTarget? {
        let c = client.lowercased()
        if c.contains("claude-code") || c == "claude code" { return .claudeCode }
        if c.contains("codex") { return .codex }
        if c.contains("antigravity") || c == "agy" { return .antigravity }
        if c.contains("claude-ai") || c.contains("claude desktop") { return .claudeDesktop }
        if c.contains("cursor") { return .cursor }
        if agentName?.lowercased() == "agy" { return .antigravity }
        return nil
    }

}

/// Spaces orphan report reads 10 s apart while a Host is exposed.
private final class OrphanPoll: @unchecked Sendable {
    private let lock = NSLock()
    private var last: TimeInterval?

    func due(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.withLock {
            if let last, now - last < 10 { return false }
            last = now
            return true
        }
    }

    func reset() { lock.withLock { last = nil } }
}

/// Remembers the last activity change token; confined to the store queue.
private final class ActivityPoll: @unchecked Sendable {
    private var token: String?
    private var lastRead = Date.distantPast

    func due(token new: String, recheck: TimeInterval) -> Bool {
        let now = Date()
        guard new != token || now.timeIntervalSince(lastRead) >= recheck else { return false }
        token = new
        lastRead = now
        return true
    }
}
