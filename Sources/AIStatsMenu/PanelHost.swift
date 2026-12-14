import AppKit
import Combine
import StatsCore
import SwiftUI

@MainActor
final class PanelHost {
    let crt: CRTController
    var isClosingCRT: Bool { crt.isClosing }
    let controller: NSHostingController<HostShell>
    private let model: AppModel
    private let motion: HostMotion
    private let screenDriver = CRTScreenDriver()
    private var pendingLaunch = false
    private var sparkUpdates: AnyCancellable?
    private var theme: Theme
    private var dimensions: CGSize
    private let confirm: (PanelHost, AgentTarget) -> Void
    private let terminate: (PanelHost, OrphanReport.Row) -> Void
    private let traceClose: (String) -> Void
    private var updates: AnyCancellable?
    private var content: PanelContent?
    private var exposure: Exposure?
    private var focusRequest: FocusRequest?
    private var applicationHidden = false
    private var minimizing = false
    private var wantsImmediateSample = false

    weak var window: NSWindow?
    private(set) var shown = false
    private(set) var presentation: UInt64 = 0
    var isExposed: Bool { exposure?.isCurrent == true }
    var size: CGSize { dimensions }
    var appliedData: PanelData? { content?.data }
    var appliedFocusRequest: FocusRequest? { content?.focusRequest }

    init(id: String, model: AppModel, clock: AnimationClock, theme: Theme,
         crt: CRTController? = nil,
         traceClose: @escaping (String) -> Void = { PanelTrace.event("Close start", $0) },
         confirm: @escaping (PanelHost, AgentTarget) -> Void,
         terminate: @escaping (PanelHost, OrphanReport.Row) -> Void = { _, _ in }) {
        self.model = model
        let crt = crt ?? CRTController()
        self.crt = crt
        self.theme = theme
        crt.reduceMotion = theme.options.reduceMotion
        self.confirm = confirm
        self.terminate = terminate
        self.traceClose = traceClose
        motion = HostMotion(host: id, clock: clock)
        motion.settings(theme.options)
        dimensions = S.fit(CGSize(width: S.panelWidth, height: S.panelHeight), on: NSScreen.main)
        controller = NSHostingController(rootView: HostShell(crt: crt, size: dimensions, screenDriver: screenDriver))
        // The Host owns its explicit content size.
        controller.sizingOptions = []
    }

    func open(on screen: NSScreen?) {
        resize(on: screen)
        wantsImmediateSample = true
        guard !shown || crt.isClosing else { return }
        minimizing = false
        if !shown {
            shown = true
            presentation += 1
            motion.opened()
        }
        crt.playTurnOn()
        pendingLaunch = true
        if let content { updateEffect(content.data) }
        CyberSoundPlayer.shared.play(.crtOn)
    }

    func requestClose(completion: @escaping @MainActor () -> Void) {
        guard shown else { completion(); return }
        if !crt.isClosing { CyberSoundPlayer.shared.play(.crtOff) }
        pendingLaunch = false
        screenDriver.stop()
        crt.playTurnOff(completion: completion)
    }

    func close() {
        guard shown else { return }
        detach(closing: true)
        // A native close supersedes pending delegate callbacks.
        if crt.isClosing { crt.snapOpen() }
        if crt.phase != .off { crt.snapClosed() }
    }

    func setApplicationHidden(_ hidden: Bool) {
        if hidden {
            detach { applicationHidden = true }
            return
        }
        applicationHidden = hidden
        reconcile()
    }

    func setMinimizing(_ minimizing: Bool) {
        if minimizing {
            detach { self.minimizing = true }
            return
        }
        self.minimizing = false
        wantsImmediateSample = true
        reconcile()
    }

    func resize(on screen: NSScreen?) {
        let new = S.fit(CGSize(width: S.panelWidth, height: S.panelHeight), on: screen)
        guard dimensions != new else { return }
        dimensions = new
        if let content {
            content.size = new
        } else {
            controller.rootView = HostShell(crt: crt, size: new, screenDriver: screenDriver)
        }
        window?.setContentSize(new)
    }

    func settings(_ theme: Theme) {
        self.theme = theme
        crt.reduceMotion = theme.options.reduceMotion
        motion.settings(theme.options)
        content?.theme = theme
        if let content { updateEffect(content.data) }
        PanelTrace.event("Display options applied", motion.host)
    }

    func reconcile() {
        guard shown, !applicationHidden, !minimizing, let window, window.isVisible, !window.isMiniaturized, !NSApp.isHidden,
              window.occlusionState.contains(.visible) else {
            detach()
            return
        }
        guard exposure == nil else {
            requestSampleIfNeeded()
            return
        }
        attachExposedContent()
    }

    private func updateEffect(_ data: PanelData) {
        screenDriver.configure(enabled: data.screen.crtEffectEnabled, options: theme.options,
                               overdrive: !crt.isClosing && data.strain.tier == .cyberpsychosis,
                               launch: pendingLaunch)
        pendingLaunch = false
    }

    func attachExposedContent() {
        guard shown, exposure == nil else { return }
        let token = Exposure()
        exposure = token
        let decoration = DecorationContext(host: motion.host, exposure: token)
        let data = PanelData(model.screen)
        motion.expose(token, data: data)
        updateEffect(data)
        sparkUpdates = motion.cells[.spark]?.$frame.sink { [weak self] _ in self?.screenDriver.spark() }
        let content = PanelContent(data: data, theme: theme, size: dimensions, decoration: decoration, cells: motion.cells,
                                   perform: { [weak self] action, target in
                                       guard token.isCurrent else { return }
                                       self?.model.perform(action, target)
                                   },
                                   refreshRegistrations: { [weak self] in
                                       guard token.isCurrent else { return }
                                       self?.model.refreshRegistrations()
                                   },
                                   confirm: { [weak self] target in
                                       guard let self, token.isCurrent else { return }
                                       self.confirm(self, target)
                                   },
                                   terminate: { [weak self] row in
                                       guard let self, token.isCurrent else { return }
                                       self.terminate(self, row)
                                   },
                                   setMenuBarOptions: { [weak self] options in
                                       guard token.isCurrent else { return }
                                       self?.model.setMenuBarOptions(options)
                                   },
                                   setOverlayOptions: { [weak self] options in
                                       guard token.isCurrent else { return }
                                       self?.model.setOverlayOptions(options)
                                   },
                                   toggleOverlayMoveMode: { [weak self] in
                                       guard token.isCurrent else { return }
                                       self?.model.toggleOverlayMoveMode()
                                   },
                                   setCRTEffectEnabled: { [weak self] enabled in
                                       guard token.isCurrent else { return }
                                       self?.model.setCRTEffectEnabled(enabled)
                                   },
                                   setSoundEnabled: { [weak self] enabled in
                                       guard token.isCurrent else { return }
                                       self?.model.setSoundEnabled(enabled)
                                   },
                                   setLaunchAtLogin: { [weak self] enabled in
                                       guard token.isCurrent else { return }
                                       self?.model.setLaunchAtLogin(enabled)
                                   },
                                   openLoginItemsSettings: { [weak self] in
                                       guard token.isCurrent else { return }
                                       self?.model.openLoginItemsSettings()
                                   })
        content.focusRequest = focusRequest
        content.isSheddingMotion = motion.isShedding
        focusRequest = nil
        self.content = content
        controller.rootView = HostShell(crt: crt, size: dimensions, panel: content, screenDriver: screenDriver,
                                        entered: { [weak self] in self?.interact() })
        updates = model.screenUpdates.sink { [weak self, weak content] snapshot in
            guard let self, let content, self.exposure === token, token.isCurrent else { return }
            let data = PanelData(snapshot)
            self.updateEffect(data)
            self.motion.update(data)
            if content.isSheddingMotion != self.motion.isShedding {
                content.isSheddingMotion = self.motion.isShedding
            }
            content.data = data
            PanelTrace.event("Screen update", self.motion.host)
        }
        PanelTrace.event("Exposure start", motion.host)
        PanelTrace.event("Screen update", motion.host)
        let sampled = model.setExposed(motion.host, exposed: true)
        requestSampleIfNeeded(alreadyRequested: sampled)
    }

    private func requestSampleIfNeeded(alreadyRequested: Bool = false) {
        guard wantsImmediateSample else { return }
        wantsImmediateSample = false
        if !alreadyRequested { model.refresh() }
    }

    func interact() {
        if isExposed { motion.interact() }
    }

    func restoreFocus(_ target: FocusTarget, presentation: UInt64) {
        guard shown, self.presentation == presentation else { return }
        let request = FocusRequest(target: target)
        if let content, isExposed {
            window?.makeKey()
            content.focusRequest = request
        } else {
            focusRequest = request
        }
    }

    private func detach(closing: Bool = false, updateState: () -> Void = {}) {
        let wasExposed = exposure != nil
        if wasExposed { model.setExposed(motion.host, exposed: false) }
        if closing {
            traceClose(motion.host)
            shown = false
            focusRequest = nil
            wantsImmediateSample = false
        }
        updateState()
        guard closing || wasExposed else { return }
        pendingLaunch = false
        sparkUpdates = nil
        screenDriver.stop()
        updates?.cancel()
        updates = nil
        exposure?.invalidate()
        exposure = nil
        motion.pause(closing: closing)
        content = nil
        if wasExposed {
            controller.rootView = HostShell(crt: crt, size: dimensions, screenDriver: screenDriver)
            PanelTrace.event("Exposure end", motion.host)
        }
    }
}

// The AppKit scroll view must surround the shader. Keep the raster stationary
// and translate only its clipped body by the native scroll distance.
@Observable final class PanelScroll {
    var offset: CGFloat = 0
    var overflow: CGFloat = 0
}

struct ScrollingCRTPanel<Content: View>: View {
    let scroll: PanelScroll
    let content: Content

    var body: some View {
        ScrollView {
            content
                .offset(y: scroll.offset)
                .padding(.bottom, scroll.overflow)
                .onGeometryChange(for: CGFloat.self) { -$0.frame(in: .scrollView).minY } action: {
                    scroll.offset = $0
                }
        }
        .scrollIndicators(.never)
        .accessibilityIdentifier("panel-body")
    }
}

struct HostShell: View {
    let crt: CRTController
    let size: CGSize
    var panel: PanelContent?
    var screenDriver: CRTScreenDriver
    var entered: (() -> Void)?

    var body: some View {
        CRTStage(controller: crt, screenDriver: screenDriver, scroll: panel?.scroll) {
            if let panel {
                PanelView(content: panel)
            } else {
                Ink.ground.color.frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .background(PointerEntry(entered: entered))
    }
}

private struct PointerEntry: NSViewRepresentable {
    let entered: (() -> Void)?

    func makeNSView(context: Context) -> TrackingView { TrackingView() }
    func updateNSView(_ view: TrackingView, context: Context) { view.entered = entered }

    final class TrackingView: NSView {
        var entered: (() -> Void)?
        private var tracking: NSTrackingArea?

        override func updateTrackingAreas() {
            if tracking == nil {
                let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                          owner: self, userInfo: nil)
                addTrackingArea(area)
                tracking = area
            }
            super.updateTrackingAreas()
        }

        override func mouseEntered(with event: NSEvent) { entered?() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
