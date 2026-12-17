import Combine
import CydeckCore
import Foundation

/// One panel's presentation state and user intents. The host owns the window,
/// focus, scroll offsets and motion. No surface is needed to inspect a panel.
@MainActor final class PanelViewModel {
    private let model: any PanelModel
    private let selection = PanelSelection()
    var stratum: PanelStratum { selection.stratum }
    var metric: MetricID { selection.metric }
    var anatomyMode: AnatomyMode { selection.anatomyMode }
    var selectedImplant: ImplantSlotID { selection.selectedImplant }
    var showSettingsSheet: Bool { selection.showSettingsSheet }
    private(set) var appliedData: PanelData?
    /// Causal drill-down breadcrumb (`L1`–`L4` push, `⌘[` pops).
    private(set) var crumbs: [PanelCrumb] = []
    var appearance: PanelAppearance { model.screen.panelAppearance }
    var reviewingMemoryProcess: Bool {
        appearance == .his && selection.stratum == .processes && crumbs.last?.memoryDetails == true
    }
    private var historyPage: Int?
    private var liveActivity: HistoryActivity?
    private var historySpan: HistoryWindow.Span = .quarterHour
    private var liveWindow: HistoryWindow?
    private(set) var inspection: HistoryInspection?
    private(set) var memoryPanel: MemoryPanel = .closed

    init(model: any PanelModel) {
        self.model = model
    }

    var snapshots: AnyPublisher<ScreenSnapshot, Never> {
        model.screenUpdates.prepend(model.screen).eraseToAnyPublisher()
    }

    @discardableResult func setExposed(_ id: String, exposed: Bool) -> Bool {
        model.setExposed(id, exposed: exposed)
    }

    func restoreSelection(_ saved: PanelMotion) {
        selection.stratum = saved.stratum
        selection.showSettingsSheet = saved.settings
        selection.metric = saved.metric
        selection.anatomyMode = saved.anatomy
        selection.selectedImplant = saved.implant
    }

    enum Event {
        case metric(MetricID)
        case anatomy(AnatomyMode)
        case implant(ImplantSlotID)
        case settings(Bool)
        case refresh
        case perform(AppModel.Action, AgentTarget)
        case refreshRegistrations
        case menuBar(MenuBarOptions)
        case overlay(OverlayHUDOptions)
        case crt(Bool)
        case shield(ICEShieldLevel)
        case sound(Bool)
        case loginSettings
        case launchAtLogin(Bool)
    }

    func send(_ event: Event) {
        switch event {
        case let .metric(next): selection.metric = next
        case let .anatomy(next): selection.anatomyMode = next
        case let .implant(next): selection.selectedImplant = next
        case let .settings(open): selection.showSettingsSheet = open
        case .refresh: model.refresh()
        case let .perform(action, target): model.perform(action, target)
        case .refreshRegistrations: model.refreshRegistrations()
        case let .menuBar(options): model.setMenuBarOptions(options)
        case let .overlay(options): model.setOverlayOptions(options)
        case let .crt(enabled): model.setCRTEffectEnabled(enabled)
        case let .shield(level): model.setICEShield(level)
        case let .sound(enabled): model.setSoundEnabled(enabled)
        case .loginSettings: model.openLoginItemsSettings()
        case let .launchAtLogin(enabled): model.setLaunchAtLogin(enabled)
        }
    }

    /// A paused stream may not publish the updated appearance synchronously.
    func chooseAppearance(_ next: PanelAppearance) -> ScreenSnapshot? {
        guard selection.showSettingsSheet, next != appearance else { return nil }
        model.setPanelAppearance(next)
        guard let screen = appliedData?.screen, screen.panelAppearance != next else { return nil }
        return screen
    }

    @discardableResult func apply(_ snapshot: ScreenSnapshot) -> PanelData {
        var screen = snapshot
        screen.panelAppearance = appearance
        if let previous = appliedData, previous.screen.panelAppearance != appearance {
            close(retireSurface: true)
            clearCrumbs()
        }
        let data = PanelData(screen)
        appliedData = data
        return data
    }

    func makeState(_ data: PanelData, theme: Theme, size: CGSize) -> SwiftalPanelState {
        SwiftalPanelState(data: data, theme: theme, size: size, selectedMetric: selection.metric,
                          anatomyMode: selection.anatomyMode, selectedImplant: selection.selectedImplant,
                          stratum: selection.stratum, history: historyDisplay(), memoryPanel: memoryPanel,
                          showSettingsSheet: selection.showSettingsSheet,
                          canGoBack: !crumbs.isEmpty || memoryPanel != .closed)
    }

    func releaseData() { appliedData = nil }

    func close(retireSurface: Bool) {
        liveWindow = nil
        liveActivity = nil
        if retireSurface || appearance != .his {
            inspection = nil
            historyPage = nil
            memoryPanel = .closed
            crumbs.removeAll { $0.inspection != nil || $0.memoryDetails }
        }
    }

    func prepareForHUDExpand() {
        selection.showSettingsSheet = false
        guard appearance != .his else { return }
        clearCrumbs()
        inspection = nil
        memoryPanel = .closed
        selection.stratum = .system
    }

    func enter(_ next: PanelStratum) {
        if next != .system { memoryPanel = .closed }
        if next != selection.stratum { historyPage = nil }
        selection.stratum = next
    }

    func clearCrumbs() { crumbs.removeAll() }

    func pushCrumb(process: SwiftalProcessPanelState, focusID: String?, leavingHistory: Bool) {
        crumbs.append(PanelCrumb(stratum: selection.stratum, selectedMetric: selection.metric,
                                 process: process, focusID: focusID, inspection: inspection,
                                 memoryDetails: memoryPanel != .closed, historyPage: historyPage))
        if crumbs.count > 16 { crumbs.removeFirst(crumbs.count - 16) }
        if leavingHistory { inspection = nil }
    }

    func popCrumb() -> PanelCrumb? {
        guard let crumb = crumbs.popLast() else { return nil }
        memoryPanel = crumb.memoryDetails ? .details : .closed
        inspection = crumb.inspection
        if let inspection { historySpan = inspection.window.span }
        return crumb
    }

    func restorePage(_ page: Int?) { historyPage = page }

    func sessionFilter(_ target: AgentTarget) -> String? {
        guard let tree = appliedData?.screen.tree,
              let session = ProcessTreeRows.sessions(of: target, in: tree).first else { return nil }
        return ProcessTreeRows.sessionFilter(session, in: tree)
    }

    enum MemoryEffect: Equatable {
        case focus(String), trace(Int32, String), orphans, copyWait
    }

    /// Keep a pinned interval while reviewing live memory. Process links save it in a crumb.
    func memoryAction(_ action: MemoryAction) -> MemoryEffect? {
        guard appearance == .his, selection.stratum == .system, !selection.showSettingsSheet else { return nil }
        if memoryPanel == .closed {
            guard case .open = action else { return nil }
            memoryPanel = .details
            return .focus("history.memory.back")
        }
        switch action {
        case .open: break
        case .close:
            memoryPanel = .closed
            return .focus("history.memory")
        case let .trace(pid, token):
            guard appliedData?.screen.tree?.nodes[pid]?.startToken == token else { return nil }
            return .trace(pid, token)
        case .orphans: return .orphans
        case .notify: model.requestMemoryReliefNotification()
        case .cancel: model.cancelMemoryReliefNotification()
        case .copyWait: return .copyWait
        }
        return nil
    }

    func didCopyWait(_ copied: Bool) {
        memoryPanel = copied ? .copied : .copyFailed
    }

    // Freeze the chart, never the live hardware snapshot or its alert path.
    private func historyDisplay() -> HistoryDisplay? {
        guard appearance == .his, memoryPanel == .closed, !reviewingMemoryProcess, !selection.showSettingsSheet else { return nil }
        if let review = inspection {
            return HistoryDisplay(window: review.window, pinned: review.index, activity: review.activity, page: historyPage)
        }
        let last = model.historyPoints.last?.t
        if liveWindow?.span != historySpan || last != liveWindow?.latest {
            liveWindow = HistoryWindow(points: model.historyPoints, span: historySpan, through: model.historyThrough)
            liveActivity = nil
        }
        guard let window = liveWindow else { return nil }
        if liveActivity == nil {
            liveActivity = HistoryActivity(window: window, scans: model.observedScans, calls: model.recordedCalls)
        }
        return HistoryDisplay(window: window, pinned: nil, activity: liveActivity)
    }

    func historyAction(_ action: HistoryAction) -> Bool {
        guard let display = historyDisplay() else { return false }
        func pin(_ index: Int, in window: HistoryWindow) {
            let i = min(max(0, index), window.bins.count - 1)
            if inspection?.window == window, inspection?.index == i { return }
            historyPage = nil
            if window == display.window, let activity = display.activity {
                inspection = HistoryInspection(window: window, index: i, activity: activity)
            } else {
                inspection = HistoryInspection(window: window, index: i, scans: model.observedScans,
                                               calls: model.recordedCalls)
            }
        }
        switch action {
        case .live:
            historyPage = nil
            inspection = nil
            liveWindow = nil
            crumbs.removeAll()
        case .span(let span):
            guard display.window.span != span else { return false }
            historySpan = span
            liveWindow = nil
            if inspection != nil {
                let anchor = display.bin.start
                let through = min(display.window.through, anchor.addingTimeInterval(span.step * 15))
                let window = HistoryWindow(points: model.historyPoints, span: span, through: through)
                if let i = window.bins.lastIndex(where: { $0.start <= anchor }) { pin(i, in: window) }
            }
        case .pin(let index):
            pin(index, in: display.window)
        case .step(let delta):
            pin(display.index + delta, in: display.window)
        case .page(let page):
            guard page >= 0, page < display.pageCount(selection.stratum) else { return false }
            if inspection == nil { pin(display.index, in: display.window) }
            historyPage = page
        }
        return true
    }
}

/// Value projections are also usable on Swiftal's render queue, in its active locale.
struct PanelAgentPresentation {
    let state: RegistrationState?
    let status: String
    let help: String
    let busy: Bool
    let operation: String?
    let message: String?
    let messageDetail: String?
    let messageIsError: Bool
    let share: (sessions: Int, cpu: Double)?
}

extension PanelData {
    var visibleCalls: ArraySlice<ActivityStore.Call> {
        screen.recentCalls.prefix(AppModel.visibleCallLimit)
    }

    func agentPresentation(_ target: AgentTarget) -> PanelAgentPresentation {
        let item = agentRows[target]
        let row = item?.registration ?? .init()
        let sessions = item?.sessions ?? 0
        let status = (row.state.map(AppModel.stateLabel) ?? L10n.text("agent.checking"))
            + (sessions > 0 ? L10n.text("agent.sessions", sessions) : "")
        let help = [row.state?.detail, row.cliPath.map { L10n.text("agent.command", $0) }]
            .compactMap { $0 }.joined(separator: "\n")
        return PanelAgentPresentation(state: row.state, status: status, help: help,
                                      busy: row.busy || row.state == nil, operation: row.operation,
                                      message: row.message, messageDetail: row.messageDetail,
                                      messageIsError: row.messageIsError, share: liveShare(target))
    }

    /// Live CPU share of an agent's sessions in the process tree (`tree.total(pids)`). Nil while it has none.
    func liveShare(_ target: AgentTarget) -> (sessions: Int, cpu: Double)? {
        guard let tree = screen.tree else { return nil }
        let sessions = ProcessTreeRows.sessions(of: target, in: tree)
        guard !sessions.isEmpty else { return nil }
        return (sessions.count, tree.total(sessions.map(\.agentPid)).cpuPercent ?? 0)
    }
}
