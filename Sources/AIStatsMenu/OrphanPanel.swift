import Foundation
import StatsCore


/// Runs the Lineage Recorder only during Active Recording (ADR 0009), on its own queue and 1 s interval.
/// All state lives on the timeline's queue.
final class LineageController: @unchecked Sendable {
    struct Inputs { var exposed = false; var closedPanel = false }

    private let timeline: StorageTimeline
    private let recorder: LineageRecorder
    private let presences: () -> [ActivityStore.Presence]
    private let drain: (() -> Void) -> Void
    /// Keeps the recorder's timer on time while recording, for example with both Hosts closed (ORP-004). Returns the release.
    private let keepTimely: () -> () -> Void
    private var inputs = Inputs()
    private var lastLiveAt: Date?
    private var hadLive = false
    private var cancel: (() -> Void)?
    private var release: (() -> Void)?

    init(timeline: StorageTimeline, recorder: LineageRecorder, presences: @escaping () -> [ActivityStore.Presence],
         closedPanel: Bool, drain: @escaping (() -> Void) -> Void = { $0() }, keepTimely: @escaping () -> () -> Void = { {} }) {
        self.timeline = timeline
        self.recorder = recorder
        self.presences = presences
        self.drain = drain
        self.keepTimely = keepTimely
        inputs.closedPanel = closedPanel
    }

    static func live(home: URL = AIStatsPaths.home, defaults: UserDefaults = .standard) -> LineageController {
        let timeline = DispatchTimeline(label: "aistats.lineage")
        let activity = ActivityStore(directory: home)
        let cache = PresenceCache(activity: activity)
        return LineageController(timeline: timeline, recorder: LineageRecorder(home: home), presences: { cache.read() },
                                 closedPanel: defaults.bool(forKey: Lineage.closedPanelKey), drain: timeline.sync, keepTimely: {
            // App Nap can delay the timers of an accessory app without a visible window.
            let token = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Lineage recording")
            return { ProcessInfo.processInfo.endActivity(token) }
        })
    }

    /// Reuses `connectedAgents()` across 1 s ticks while the `agents/` folder is unchanged and every cached PID lives.
    /// Confined to the lineage timeline's serial queue.
    private final class PresenceCache: @unchecked Sendable {
        private let activity: ActivityStore
        private var token: String?
        private var lastRead = Date.distantPast
        private var cached: [ActivityStore.Presence] = []

        init(activity: ActivityStore) { self.activity = activity }

        func read() -> [ActivityStore.Presence] {
            let now = Date()
            let current = activity.changeToken()
            let allAlive = cached.allSatisfy { Proc.exists($0.pid) }
            if current == token, allAlive, now.timeIntervalSince(lastRead) < 30 {
                return cached
            }
            let fresh = activity.connectedAgents()
            token = activity.changeToken()
            lastRead = now
            cached = fresh
            return fresh
        }
    }

    var isRecording: Bool { recorder.recording }

    func update(_ change: @escaping (inout Inputs) -> Void) {
        _ = timeline.after(0) { [self] in
            change(&inputs)
            evaluate()
        }
    }

    /// The app's presence poll saw a change.
    func sessionsChanged() { _ = timeline.after(0) { [self] in evaluate() } }

    /// Ends the coverage interval before the app quits.
    func shutdown() { drain { [self] in halt() } }

    /// The 60 s grace counts from the first presence read without a live Session, also when recording did not run.
    private func wanted(_ live: [ActivityStore.Presence]) -> Bool {
        let now = timeline.now()
        if !live.isEmpty || hadLive { lastLiveAt = now }
        hadLive = !live.isEmpty
        return Lineage.shouldRecord(exposed: inputs.exposed, closedPanel: inputs.closedPanel, liveSessions: live.count,
                                    lastLiveAt: lastLiveAt, now: now)
    }

    private func evaluate() {
        if wanted(presences()) {
            if cancel == nil { schedule(0) }
        } else {
            halt()
        }
    }

    private func schedule(_ delay: TimeInterval) {
        if release == nil { release = keepTimely() }
        cancel = timeline.after(delay) { [self] in tick() }
    }

    private func halt() {
        cancel?()
        cancel = nil
        recorder.stop()
        release?()
        release = nil
    }

    /// Reads start 1 s apart. The pass time, including a compaction, shortens the wait to the next read.
    private func tick() {
        cancel = nil
        let started = timeline.now()
        let live = presences()
        guard wanted(live) else { return halt() }
        if recorder.recording { recorder.tick(presences: live) } else { recorder.start(presences: live) }
        schedule(max(0, Lineage.interval - timeline.now().timeIntervalSince(started)))
    }
}

/// The termination consent of ADR 0009, captured at presentation.
struct TerminationConsent: Consent {
    let row: OrphanReport.Row
    let capturedAt: Date

    init(row: OrphanReport.Row, now: Date = Date()) {
        self.row = row
        capturedAt = now
    }

    var ended: String {
        if let at = row.endedAt { return L10n.text("time.ago", Self.elapsed(capturedAt.timeIntervalSince(at))) }
        let after = row.endedAfter.map { Self.elapsed(capturedAt.timeIntervalSince($0)) } ?? "?"
        return L10n.text("orphan.lastSeen", after)
    }

    var dialog: DialogContent {
        DialogContent(title: L10n.text("termination.title", row.name),
                      message: L10n.text("termination.message"),
                      details: [.init(label: L10n.text("termination.process"), value: "\(row.name) (PID \(row.pid))"), .init(label: L10n.text("termination.session"), value: row.session),
                                .init(label: L10n.text("termination.ended"), value: ended)],
                      note: L10n.text("termination.note"),
                      destructiveLabel: L10n.text("termination.confirm"))
    }

    var focus: FocusTarget { .orphan(row.pid, row.startToken) }

    @MainActor func confirm(_ model: AppModel) { model.terminate(row) }

    static func elapsed(_ seconds: TimeInterval) -> String { elapsedText(seconds) }
}

/// Elapsed time in the two largest units.
/// Shared by the termination dialog, the orphan rows and the TRACE inspector.
func elapsedText(_ seconds: TimeInterval) -> String {
    let s = seconds.isFinite ? max(0, Int(seconds)) : 0
    if s < 60 { return L10n.text("time.seconds", s) }
    if s < 3600 { return L10n.text("time.minutes", s / 60) }
    if s < 86400 { return L10n.text("time.hours", s / 3600, s % 3600 / 60) }
    return L10n.text("time.days", s / 86400, s % 86400 / 3600)
}

extension OrphanTermination.Outcome {
    var message: String {
        switch self {
        case .exited: return L10n.text("termination.exited")
        case .stillRunning: return L10n.text("termination.running")
        case .refused("process_replaced"): return L10n.text("termination.replaced")
        case .refused("agent_running"): return L10n.text("termination.agent")
        case .refused("agent_ancestor"): return L10n.text("termination.ancestor")
        case .refused("not_current_user"): return L10n.text("termination.user")
        case .refused: return L10n.text("termination.refused")
        case .failed(let code): return L10n.text("termination.failed", String(cString: strerror(code)))
        }
    }
    var isError: Bool { self != .exited }
}

extension AppModel.TerminationResult {
    /// Stable identity of a result: a later result for the same pid and name replaces it (`AppModel.showTermination`).
    var key: String { "\(pid)/\(name)" }
    var isPending: Bool { !isError && message.hasSuffix("…") }
}

/// The coverage sentence and its tone. Healthy coverage is muted; gaps are amber; an unreadable store is magenta.
enum OrphanCoverage {
    private static var date: DateFormatter {
        let f = DateFormatter()
        f.locale = L10n.locale
        f.dateFormat = L10n.text("orphan.date")
        return f
    }

    static func text(_ r: OrphanReport) -> String {
        guard r.reason == nil else { return L10n.text("orphan.unsupported") }
        guard let since = r.coverageSince else { return L10n.text("orphan.empty") }
        let head = r.matched == 0 ? L10n.text("orphan.none") : L10n.text("orphan.count", r.matched)
        return L10n.text("orphan.coverage", head, date.string(from: since), r.coverageGaps)
    }

    /// Nil for healthy coverage.
    static func tone(_ r: OrphanReport) -> (symbol: String, ink: Ink)? {
        if r.reason != nil { return ("xmark.square", .magenta) }
        if r.coverageGaps > 0 || r.coverageSince == nil { return ("exclamationmark.triangle", .amber) }
        return nil
    }

}

extension OrphanReport.Row {
    var terminationFocusID: String { "orphan.\(pid).\(startToken)" }

    func summary(at observedAt: Date) -> String {
        let age = endedAt.map { L10n.text("orphan.ended", elapsedText(observedAt.timeIntervalSince($0))) }
            ?? L10n.text("orphan.unknown")
        let cpu = cpuSeconds < 60 ? String(format: L10n.text("orphan.cpu"), cpuSeconds) : "CPU " + elapsedText(cpuSeconds)
        return "\(session) · \(age) · \(Format.bytes(memoryBytes)) · \(cpu)"
    }
}

/// The danger card under the process module. It never hides behind a tab: it shows whenever an orphan is
/// matched, and also, without the danger chrome, while a termination result is still on screen.
enum OrphanDangerCard {
    static func isShown(_ report: OrphanReport?, results: [AppModel.TerminationResult]) -> Bool {
        isDanger(report) || (report != nil && !results.isEmpty)
    }

    static func isDanger(_ report: OrphanReport?) -> Bool { (report?.matched ?? 0) > 0 }

    /// Results matched to their live row by pid and name, and the rest in their given order.
    static func partition(rows: [OrphanReport.Row], results: [AppModel.TerminationResult])
        -> (byRow: [String: AppModel.TerminationResult], unmatched: [AppModel.TerminationResult]) {
        let live = Set(rows.map { "\($0.pid)/\($0.name)" })
        var byRow: [String: AppModel.TerminationResult] = [:]
        var unmatched: [AppModel.TerminationResult] = []
        for result in results {
            if live.contains(result.key) { if byRow[result.key] == nil { byRow[result.key] = result } }
            else if !unmatched.contains(where: { $0.key == result.key }) { unmatched.append(result) }
        }
        return (byRow, unmatched)
    }
}
