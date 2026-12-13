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
        if let at = row.endedAt { return "\(Self.elapsed(capturedAt.timeIntervalSince(at))) 전" }
        let after = row.endedAfter.map { Self.elapsed(capturedAt.timeIntervalSince($0)) } ?? "?"
        return "종료 시각을 알 수 없음 · 마지막 확인 후 \(after) 지남"
    }

    var dialog: DialogContent {
        DialogContent(title: "\(row.name) 프로세스를 종료할까요?",
                      message: "종료된 에이전트 세션이 남긴 프로세스입니다. 이 프로세스에만 SIGTERM을 한 번 보냅니다.",
                      details: [.init(label: "프로세스: ", value: "\(row.name) (PID \(row.pid))"), .init(label: "세션: ", value: row.session),
                                .init(label: "세션 종료: ", value: ended)],
                      note: "보내기 직전에 PID와 시작 토큰, 에이전트 종료를 다시 확인합니다. 하위 프로세스와 프로세스 그룹에는 보내지 않고, 강제 종료(SIGKILL)는 하지 않습니다.",
                      destructiveLabel: "프로세스 종료")
    }

    var focus: FocusTarget { .orphan(row.pid, row.startToken) }

    @MainActor func confirm(_ model: AppModel) { model.terminate(row) }

    static func elapsed(_ seconds: TimeInterval) -> String { elapsedText(seconds) }
}

/// A Korean elapsed time, coarse to fine: "59초", "12분", "3시간 5분", "2일 1시간".
/// Shared by the termination dialog, the orphan rows and the TRACE inspector.
func elapsedText(_ seconds: TimeInterval) -> String {
    let s = seconds.isFinite ? max(0, Int(seconds)) : 0
    if s < 60 { return "\(s)초" }
    if s < 3600 { return "\(s / 60)분" }
    if s < 86400 { return "\(s / 3600)시간 \(s % 3600 / 60)분" }
    return "\(s / 86400)일 \(s % 86400 / 3600)시간"
}

extension OrphanTermination.Outcome {
    var message: String {
        switch self {
        case .exited: return "종료됨"
        case .stillRunning: return "SIGTERM을 보냈지만 2초 뒤에도 실행 중입니다"
        case .refused("process_replaced"): return "PID가 다른 프로세스로 바뀌어 보내지 않았습니다"
        case .refused("agent_running"): return "에이전트가 실행 중이어서 보내지 않았습니다"
        case .refused("agent_ancestor"): return "실행 중인 에이전트 아래에 있어 보내지 않았습니다"
        case .refused("not_current_user"): return "현재 사용자의 프로세스가 아니어서 보내지 않았습니다"
        case .refused: return "다시 확인하지 못해 보내지 않았습니다"
        case .failed(let code): return "신호를 보내지 못했습니다: \(String(cString: strerror(code)))"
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
    private static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M월 d일 HH:mm"
        return f
    }()

    static func text(_ r: OrphanReport) -> String {
        guard r.reason == nil else { return "이 버전에서 읽을 수 없는 계보 기록 형식입니다." }
        guard let since = r.coverageSince else { return "계보 기록이 아직 없습니다. 에이전트 세션이 연결된 동안 기록합니다." }
        let head = r.matched == 0 ? "남은 프로세스 없음" : "남은 프로세스 \(r.matched)개"
        return "\(head) · \(date.string(from: since)) 이후 기록 기준 · 기록 공백 \(r.coverageGaps)회"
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
                        .accessibilityLabel("\(report.matched)개")
                }
                Spacer(minLength: 0)
            }
            Text(danger ? "종료된 세션이 남긴 프로세스" : "남은 프로세스 없음")
                .font(Theme.TypeRole.heading.font)
                .accessibilityAddTraits(.isHeader)
            ForEach(report.processes, id: \.startToken) { row in
                rowView(row, result: split.byRow["\(row.pid)/\(row.name)"])
            }
            if report.truncated {
                Text("외 \(max(0, report.matched - report.processes.count))개").font(Theme.TypeRole.body.font).foregroundStyle(theme.detail)
            }
            ForEach(split.unmatched, id: \.key) { outcome($0) }
            OrphanCoverage.line(report, theme: theme)
        }
        .padding(S.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { CardSurface(outline: danger ? .danger : .muted, opacity: danger ? 1 : FX.neutralOutline) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(danger ? "남은 프로세스 \(report.matched)개" : "프로세스 종료 결과")
    }

    private func ended(_ row: OrphanReport.Row) -> String {
        if let at = row.endedAt { return "세션 종료 \(elapsedText(report.observedAt.timeIntervalSince(at))) 전" }
        return "세션 종료 시각 불명"
    }

    private func cpu(_ seconds: Double) -> String {
        seconds < 60 ? String(format: "CPU %.1f초", seconds) : "CPU " + elapsedText(seconds)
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
                    Text("\(row.session) · \(ended(row)) · \(Format.bytes(row.memoryBytes)) · \(cpu(row.cpuSeconds))")
                        .font(Theme.TypeRole.data.font).monospacedDigit()
                        .foregroundStyle(theme.detail)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(row.endedAt == nil ? "종료 시각을 알 수 없음 · 마지막 확인 이후 계산" : "")
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: S.xs)
                Button { terminate(row) } label: {
                    HStack(spacing: S.xs) {
                        Image(systemName: "xmark.octagon").foregroundStyle(Ink.danger.color)
                        Text("종료…")
                    }
                }
                .buttonStyle(PanelButtonStyle(kind: .secondary, focused: focus == id, outline: .danger))
                .focusable().focusEffectDisabled().focused($focus, equals: id)
                .onKeyPress(keys: [.space, .return]) { _ in terminate(row); return .handled }
                .accessibilityLabel("\(row.name) PID \(row.pid) 종료")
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
                        Text("종료할 수 있는 프로세스는 아래 위험 카드에 있습니다.")
                            .foregroundStyle(theme.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(Theme.TypeRole.body.font)
                }
            } else {
                Text("계보 기록을 확인하는 중…").font(Theme.TypeRole.body.font).foregroundStyle(theme.detail)
            }
            KeyToggle(title: "패널을 닫아도 계보 기록", isOn: $closedPanel)
                .font(Theme.TypeRole.body.font)
        }
    }
}
