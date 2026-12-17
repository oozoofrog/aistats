import Combine
import Foundation
import Testing
import CydeckCore
@testable import CydeckMenu

@MainActor
struct PanelViewModelTests {
    /// Synchronous inputs keep these state transitions independent of windows and sampling services.
    @MainActor private final class Source: PanelModel {
        var screen = ScreenSnapshot()
        let screenUpdates = PassthroughSubject<ScreenSnapshot, Never>()
        var historyPoints: [HistoryPoint] = []
        var observedScans: [HistoryScan] = []
        var recordedCalls: [ActivityStore.Call] = []
        var historyThrough = Date(timeIntervalSinceReferenceDate: 650_000_000)
        var notificationRequested = false

        init() throws {
            screen = try PanelFixtures.screen()
            screen.panelAppearance = .his
            let sample = try #require(screen.sample)
            historyPoints = [HistoryPoint(snapshot: sample)]
            historyThrough = sample.timestamp
            observedScans = [HistoryScan(at: historyThrough, rows: [
                .init(name: "compiler", pid: 42, cpu: 65, agent: nil)
            ])]
        }

        func setExposed(_ id: String, exposed: Bool) -> Bool { false }
        func refresh() {}
        func perform(_ action: AppModel.Action, _ target: AgentTarget) {}
        func refreshRegistrations() {}
        func setMenuBarOptions(_ next: MenuBarOptions) {}
        func setOverlayOptions(_ next: OverlayHUDOptions) {}
        func setPanelAppearance(_ appearance: PanelAppearance) { screen.panelAppearance = appearance }
        func setCRTEffectEnabled(_ enabled: Bool) {}
        func setICEShield(_ level: ICEShieldLevel) {}
        func setSoundEnabled(_ enabled: Bool) { screen.soundEnabled = enabled }
        func openLoginItemsSettings() {}
        func setLaunchAtLogin(_ enabled: Bool) {}
        func requestMemoryReliefNotification() { notificationRequested = true }
        func cancelMemoryReliefNotification() { notificationRequested = false }
    }

    private func state(_ panel: PanelViewModel) throws -> SwiftalPanelState {
        let data = try #require(panel.appliedData)
        return panel.makeState(data, theme: Theme(), size: CGSize(width: 380, height: 680))
    }

    @Test func pinFreezesActivityWhileHardwareKeepsUpdating() throws {
        let source = try Source()
        let panel = PanelViewModel(model: source)
        panel.apply(source.screen)
        let live = try #require(try state(panel).history)
        #expect(live.scans.first?.rows.first?.name == "compiler")
        #expect(panel.historyAction(.pin(live.index)))
        source.observedScans.removeAll()
        panel.apply(try PanelFixtures.screen(warning: true))
        let pinned = try state(panel)
        #expect(pinned.history?.pinned == live.index)
        #expect(pinned.history?.scans == live.scans)
        #expect(!pinned.data.warnings.isEmpty)
        #expect(panel.historyAction(.live))
        let resumed = try #require(try state(panel).history)
        #expect(resumed.pinned == nil && resumed.scans.isEmpty)
    }

    @Test func memoryReviewRestoresThePinnedIntervalAfterTracing() throws {
        let source = try Source()
        let panel = PanelViewModel(model: source)
        panel.apply(source.screen)
        #expect(panel.historyAction(.pin(14)))
        #expect(panel.memoryAction(.open) == .focus("history.memory.back"))
        #expect(panel.memoryAction(.trace(42, token: "expired")) == nil)
        #expect(panel.memoryAction(.notify) == nil)
        #expect(source.notificationRequested)
        #expect(panel.memoryAction(.cancel) == nil)
        #expect(!source.notificationRequested)
        panel.pushCrumb(process: .init(), focusID: nil, leavingHistory: true)
        panel.enter(.processes)
        let review = try state(panel)
        #expect(review.canGoBack && review.history == nil && panel.inspection == nil)
        let crumb = try #require(panel.popCrumb())
        panel.enter(crumb.stratum)
        #expect(panel.memoryPanel == .details)
        #expect(panel.memoryAction(.close) == .focus("history.memory"))
        let restored = try state(panel)
        #expect(restored.history?.pinned == 14 && !restored.canGoBack)
    }

    @Test func onlySettingsCanChangeTheThemeAndDiscardItsHistory() throws {
        let source = try Source()
        let panel = PanelViewModel(model: source)
        panel.apply(source.screen)
        #expect(panel.historyAction(.pin(7)))
        panel.close(retireSurface: false)
        #expect(panel.inspection?.index == 7)
        #expect(panel.chooseAppearance(.cydeck) == nil)
        #expect(source.screen.panelAppearance == .his)
        panel.send(.settings(true))
        #expect(!panel.historyAction(.live))
        panel.send(.sound(false))
        #expect(!source.screen.soundEnabled)
        let snapshot = try #require(panel.chooseAppearance(.cydeck))
        panel.apply(snapshot)
        let settings = try state(panel)
        #expect(settings.showSettingsSheet && settings.data.screen.panelAppearance == .cydeck)
        #expect(panel.inspection == nil && panel.crumbs.isEmpty)
    }
}
