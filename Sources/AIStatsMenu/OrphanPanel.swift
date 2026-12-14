import Foundation
import StatsCore
import SwiftUI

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

    static func line(_ r: OrphanReport, theme: Theme) -> some View {
        let tone = tone(r)
        return HStack(alignment: .top, spacing: S.iconGap) {
            if let tone { Glyph(symbol: tone.symbol, color: tone.ink).padding(.top, S.xxs) }
            Text(text(r))
                .foregroundStyle(tone?.ink == .magenta ? Ink.magenta.color : theme.detail)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Theme.TypeRole.body.font)
        .accessibilityElement(children: .combine)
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
struct OrphanDangerCard: View {
    let report: OrphanReport
    let results: [AppModel.TerminationResult]
    let terminate: (OrphanReport.Row) -> Void
    let content: PanelContent
    @FocusState.Binding var focus: PanelFocus?
    @Environment(\.panelTheme) private var theme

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

    var body: some View {
        let danger = Self.isDanger(report)
        let split = Self.partition(rows: report.processes, results: results)
        VStack(alignment: .leading, spacing: S.rowGap) {
            if danger {
                StaticArtwork(artwork: .hazard, decoration: content.decoration).equatable()
                    .frame(height: S.hazardHeight)
            }
            HStack(alignment: .center, spacing: S.sm) {
                Glyph(symbol: danger ? "exclamationmark.triangle.fill" : "checkmark.square", color: danger ? .danger : .green,
                      size: S.warningGlyph)
                content.instrument("// ORPHANS", color: danger ? .danger : .muted)
                if danger {
                    Text(verbatim: "\(report.matched)")
                        .font(Theme.TypeRole.data.font.bold()).monospacedDigit()
                        .foregroundStyle(Ink.ground.color)
                        .padding(.horizontal, S.xs)
                        .background(Chamfer(cut: S.xs).fill(Ink.danger.color))
                        .accessibilityLabel(L10n.text("orphan.badge", report.matched))
                }
                Spacer(minLength: 0)
            }
            Text(danger ? L10n.text("orphan.title") : L10n.text("orphan.none"))
                .font(Theme.TypeRole.heading.font)
                .accessibilityAddTraits(.isHeader)
            ForEach(report.processes, id: \.startToken) { row in
                rowView(row, result: split.byRow["\(row.pid)/\(row.name)"])
            }
            if report.truncated {
                Text(L10n.text("orphan.more", max(0, report.matched - report.processes.count))).font(Theme.TypeRole.body.font).foregroundStyle(theme.detail)
            }
            ForEach(split.unmatched, id: \.key) { outcome($0) }
            OrphanCoverage.line(report, theme: theme)
        }
        .padding(S.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { CardSurface(outline: danger ? .danger : .muted, opacity: danger ? 1 : FX.neutralOutline) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(danger ? L10n.text("orphan.count", report.matched) : L10n.text("termination.result"))
    }

    private func rowView(_ row: OrphanReport.Row, result: AppModel.TerminationResult?) -> some View {
        let id = PanelFocus.orphan(row.pid, row.startToken)
        let shape = Chamfer(cut: S.smallChamfer)
        return VStack(alignment: .leading, spacing: S.xs) {
            HStack(alignment: .center, spacing: S.sm) {
                VStack(alignment: .leading, spacing: S.xxs) {
                    HStack(spacing: S.xs) {
                        Text(verbatim: "▲").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.danger.color)
                            .accessibilityHidden(true)
                        Text(row.name).font(Theme.TypeRole.heading.font).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: "PID \(row.pid)").font(Theme.TypeRole.data.font).monospacedDigit()
                            .foregroundStyle(theme.detail).fixedSize()
                    }
                    Text(row.summary(at: report.observedAt))
                        .font(Theme.TypeRole.data.font).monospacedDigit()
                        .foregroundStyle(theme.detail)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(row.endedAt == nil ? L10n.text("orphan.estimate") : "")
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: S.xs)
                Button { terminate(row) } label: {
                    HStack(spacing: S.xs) {
                        Image(systemName: "xmark.octagon").foregroundStyle(Ink.danger.color)
                        Text(L10n.text("termination.action"))
                    }
                }
                .buttonStyle(PanelButtonStyle(kind: .secondary, focused: focus == id, outline: .danger))
                .focusable().focusEffectDisabled().focused($focus, equals: id)
                .onKeyPress(keys: [.space, .return]) { _ in terminate(row); return .handled }
                .accessibilityLabel(L10n.text("termination.label", row.name, row.pid))
                .fixedSize()
            }
            if let result { outcome(result) }
        }
        .padding(S.sm)
        .background {
            shape.fill(Ink.ground.color.opacity(0.6))
                .overlay { shape.strokeBorder(theme.options.increaseContrast ? Ink.focus.color : Ink.danger.color.opacity(FX.neutralOutline),
                                              lineWidth: theme.boundary) }
                .accessibilityHidden(true)
        }
    }

    /// One termination outcome: a busy hexagon while pending, a check when it exited, a magenta mark on an error.
    private func outcome(_ result: AppModel.TerminationResult) -> some View {
        let symbol = result.isPending ? "hexagon" : result.isError ? "xmark.square" : "checkmark"
        let ink: Ink = result.isPending ? .cyan : result.isError ? .magenta : .green
        return HStack(alignment: .top, spacing: S.iconGap) {
            Glyph(symbol: symbol, color: ink).padding(.top, S.xxs)
            Text(verbatim: "\(result.name) (PID \(result.pid)): \(result.message)")
                .foregroundStyle(result.isError ? Ink.magenta.color : Ink.text.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Theme.TypeRole.body.font)
        .padding(.horizontal, S.xs)
        .accessibilityElement(children: .combine)
    }
}

/// The ORPHAN tab: coverage status and the lineage recording setting, apart from the danger card.
struct OrphanConfigTab: View {
    let report: OrphanReport?
    @AppStorage(Lineage.closedPanelKey) private var closedPanel = false
    @Environment(\.panelTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: S.rowGap) {
            if let report {
                OrphanCoverage.line(report, theme: theme)
                if report.matched > 0 {
                    HStack(spacing: S.iconGap) {
                        Glyph(symbol: "arrow.down", color: .danger)
                        Text(L10n.text("orphan.hint"))
                            .foregroundStyle(theme.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(Theme.TypeRole.body.font)
                }
            } else {
                Text(L10n.text("orphan.loading")).font(Theme.TypeRole.body.font).foregroundStyle(theme.detail)
            }
            KeyToggle(title: L10n.text("orphan.record"), isOn: $closedPanel)
                .font(Theme.TypeRole.body.font)
        }
    }
}
