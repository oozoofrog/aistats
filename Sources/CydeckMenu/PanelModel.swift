import Combine
import CydeckCore
import Foundation

/// Live data and effects consumed by a panel view model.
@MainActor protocol PanelModel: AnyObject {
    var screen: ScreenSnapshot { get }
    var screenUpdates: PassthroughSubject<ScreenSnapshot, Never> { get }
    var historyPoints: [HistoryPoint] { get }
    var observedScans: [HistoryScan] { get }
    var recordedCalls: [ActivityStore.Call] { get }
    var historyThrough: Date { get }
    @discardableResult func setExposed(_ id: String, exposed: Bool) -> Bool
    func refresh()
    func perform(_ action: AppModel.Action, _ target: AgentTarget)
    func refreshRegistrations()
    func setMenuBarOptions(_ next: MenuBarOptions)
    func setOverlayOptions(_ next: OverlayHUDOptions)
    func setPanelAppearance(_ appearance: PanelAppearance)
    func setCRTEffectEnabled(_ enabled: Bool)
    func setICEShield(_ level: ICEShieldLevel)
    func setSoundEnabled(_ enabled: Bool)
    func openLoginItemsSettings()
    func setLaunchAtLogin(_ enabled: Bool)
    func requestMemoryReliefNotification()
    func cancelMemoryReliefNotification()
}

extension AppModel: PanelModel {
    var historyThrough: Date { Date() }
}
