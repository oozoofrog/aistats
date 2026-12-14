import AppKit
import Combine
import StatsCore
import Swiftal

@MainActor
class MainPanelWindow: NSWindow {
    static let cornerRadius: CGFloat = 12
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(contentViewController: NSViewController, size: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: size),
                   styleMask: [.borderless],
                   backing: .buffered,
                   defer: false)
        self.contentViewController = contentViewController
        title = "AIStats"
        setContentSize(size)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
    }

    override func performClose(_ sender: Any?) {
        if delegate?.windowShouldClose?(self) ?? true {
            close()
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "w":
            performClose(nil)
            return true
        case "q":
            NSApp.terminate(nil)
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}

@MainActor
final class PanelHost {
    let crt: CRTController
    var isClosingCRT: Bool { crt.isClosing }
    let controller = NSViewController()
    let standalone: Bool
    let bezelless: Bool
    private(set) var swiftalHostView: SwiftalHostView?
    private let id: String
    private let selection = PanelSelection()
    private let processes = SwiftalProcessController(defaults: .standard)
    private var streams: SwiftalPanelChartStreams?
    private var root: Signal<SwiftalMainPanelView>?
    private var rotors = FanRotorBank()
    private var transition: CRTTransitionKind?
    private var bootEpoch: Double?
    private var resultEpochs: [AgentTarget: Double] = [:]
    private let model: AppModel
    private var theme: Theme
    private var dimensions: CGSize
    private let confirm: (PanelHost, AgentTarget) -> Void
    private let terminate: (PanelHost, OrphanReport.Row) -> Void
    private let traceClose: (String) -> Void
    private var updates: AnyCancellable?
    private var exposure: Exposure?
    private var pendingScrollOffset: Float?
    private var focusRequest: FocusRequest?
    private var applicationHidden = false
    private var minimizing = false
    private var wantsImmediateSample = false

    weak var window: NSWindow?
    private(set) var shown = false
    private(set) var presentation: UInt64 = 0
    var isExposed: Bool { exposure?.isCurrent == true }
    var size: CGSize { dimensions }
    private(set) var appliedData: PanelData?
    private(set) var appliedFocusRequest: FocusRequest?

    init(id: String, model: AppModel, theme: Theme,
         standalone: Bool = false,
         bezelless: Bool = false,
         crt: CRTController? = nil,
         traceClose: @escaping (String) -> Void = { PanelTrace.event("Close start", $0) },
         confirm: @escaping (PanelHost, AgentTarget) -> Void,
         terminate: @escaping (PanelHost, OrphanReport.Row) -> Void = { _, _ in }) {
        self.standalone = standalone
        self.bezelless = standalone || bezelless
        self.model = model
        let crt = crt ?? CRTController()
        self.crt = crt
        self.theme = theme
        crt.reduceMotion = theme.options.reduceMotion
        self.confirm = confirm
        self.terminate = terminate
        self.traceClose = traceClose
        self.id = id
        dimensions = S.fit(CGSize(width: S.panelWidth, height: S.panelHeight), on: NSScreen.main)
        controller.view = NSView(frame: CGRect(origin: .zero, size: dimensions))
        controller.preferredContentSize = dimensions
    }

    func open(on screen: NSScreen?, suppressCRTTransition: Bool = false) {
        resize(on: screen)
        wantsImmediateSample = true
        guard !shown || crt.isClosing else { return }
        minimizing = false
        if !shown {
            shown = true
            presentation += 1
            bootEpoch = nil
        }
        if suppressCRTTransition {
            crt.snapOpen()
            return
        }
        crt.playTurnOn()
        if isExposed { play(.powerOn) }
        CyberSoundPlayer.shared.play(.crtOn)
    }

    /// Zero-relayout GPU morph expanding the panel layer from the HUD rectangle into full panel bounds.
    func animateMorphIn(fromHUDFrame hudFrame: CGRect, windowFrame: CGRect, reduceMotion: Bool,
                        completion: @escaping @MainActor () -> Void) {
        guard let host = swiftalHostView else { completion(); return }
        _ = host.engine.buildSceneSync()
        guard !reduceMotion, let layer = host.layer else {
            clearMorphAnimation()
            completion()
            return
        }
        let start = OverlayPanelPlacement.morphTransform(from: hudFrame, to: windowFrame, anchorPoint: layer.anchorPoint)
        layer.removeAnimation(forKey: "morph")
        layer.transform = CATransform3DIdentity
        layer.opacity = 1
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            Task { @MainActor in completion() }
        }
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = start
        move.toValue = CATransform3DIdentity
        move.duration = 0.24
        move.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = Float(0)
        fade.toValue = Float(1)
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.duration = 0.24
        layer.add(group, forKey: "morph")
        CATransaction.commit()
    }

    /// Zero-relayout GPU morph collapsing the panel layer back into the HUD rectangle.
    func animateMorphOut(toHUDFrame hudFrame: CGRect, windowFrame: CGRect, reduceMotion: Bool,
                         completion: @escaping @MainActor () -> Void) {
        guard !reduceMotion, let layer = swiftalHostView?.layer else {
            completion()
            return
        }
        let end = OverlayPanelPlacement.morphTransform(from: hudFrame, to: windowFrame, anchorPoint: layer.anchorPoint)
        layer.removeAnimation(forKey: "morph")
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            Task { @MainActor in completion() }
        }
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = CATransform3DIdentity
        move.toValue = end
        move.duration = 0.20
        move.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = Float(1)
        fade.toValue = Float(0)
        fade.duration = 0.18
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)

        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.duration = 0.20
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        layer.add(group, forKey: "morph")
        CATransaction.commit()
    }

    func clearMorphAnimation() {
        guard let layer = swiftalHostView?.layer else { return }
        layer.removeAnimation(forKey: "morph")
        layer.transform = CATransform3DIdentity
        layer.opacity = 1
    }

    func requestClose(completion: @escaping @MainActor () -> Void) {
        guard shown else { completion(); return }
        if !crt.isClosing {
            CyberSoundPlayer.shared.play(.crtOff)
            play(.powerOff)
        }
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
        controller.preferredContentSize = new
        controller.view.frame.size = new
        render()
        window?.setContentSize(new)
    }

    func settings(_ theme: Theme) {
        self.theme = theme
        crt.reduceMotion = theme.options.reduceMotion
        if theme.options.reduceMotion {
            cancelTransition()
            bootEpoch = nil
        }
        render()
        PanelTrace.event("Display options applied", id)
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

    private func cancelTransition() {
        transition = nil
        swiftalHostView?.stopCRTTransition()
    }

    private func play(_ kind: CRTTransitionKind) {
        guard let host = swiftalHostView, !theme.options.reduceMotion, isExposed else { return }
        transition = kind
        updateEffect()
        host.playCRTTransition(CRTMath.transition(kind)) { [weak self, weak host] in
            guard let self, self.swiftalHostView === host, self.transition == kind else { return }
            self.transition = nil
            if kind == .powerOn && self.model.crtEffectEnabled {
                self.play(.glitch)
            } else {
                self.updateEffect()
            }
        }
    }

    private func updateEffect() {
        guard let host = swiftalHostView, let data = appliedData else { return }
        let options = theme.options
        let enabled = data.screen.crtEffectEnabled
        if !enabled && transition == .glitch { cancelTransition() }
        let overdrive = data.strain.tier == .cyberpsychosis
        host.setScreenEffect(enabled ? .panel(options: options, launching: transition == .powerOn,
                                              overdrive: overdrive && transition != .powerOff) : .off)
        host.animationSuspended = options.reduceMotion
        let fast = transition != nil || !data.strain.faults.isEmpty || overdrive
        host.frameRatePolicy = options.reduceMotion ? .onDemand : fast ? .capped(60)
            : .adaptive(maximum: Int(Motion.quietGutterFPS), lowPower: 0)
    }

    func attachExposedContent(from snapshots: AnyPublisher<ScreenSnapshot, Never>? = nil) {
        guard shown, exposure == nil else { return }
        let token = Exposure()
        exposure = token
        if case .turningOn = crt.phase, !theme.options.reduceMotion { bootEpoch = GPUMotionClock.now() }
        let source = snapshots ?? model.screenUpdates.prepend(model.screen).eraseToAnyPublisher()
        updates = source.sink { [weak self] snapshot in
            guard let self, self.exposure === token, token.isCurrent else { return }
            self.apply(snapshot)
        }
        if case .turningOn = crt.phase { play(.powerOn) }
        if let request = focusRequest {
            focusRequest = nil
            applyFocus(request)
        } else if let host = swiftalHostView {
            window?.makeFirstResponder(host.metalView)
        }
        PanelTrace.event("Exposure start", id)
        let sampled = model.setExposed(id, exposed: true)
        requestSampleIfNeeded(alreadyRequested: sampled)
    }

    private func apply(_ snapshot: ScreenSnapshot) {
        if let streams { streams.update(snapshot) }
        else { streams = SwiftalPanelChartStreams(snapshot) }
        for (target, row) in snapshot.registrations {
            if row.message == nil { resultEpochs[target] = nil }
            else if let previous = appliedData, row.resultID != 0,
                    previous.screen.registrations[target]?.resultID != row.resultID {
                resultEpochs[target] = GPUMotionClock.now()
            }
        }
        appliedData = PanelData(snapshot)
        render()
        PanelTrace.event("Screen update", id)
    }

    private func render() {
        guard let data = appliedData, let streams, let exposure else { return }
        var state = SwiftalPanelState(data: data, theme: theme, size: dimensions, selectedMetric: selection.metric,
                                      resultEpochs: resultEpochs, showMenuBarOptions: selection.showMenuBarOptions,
                                      bootEpoch: bootEpoch, standalone: standalone, bezelless: bezelless)
        rotors.update(fanCount: MacAnatomyLayout(data.screen.hardware.formFactor).fans.count,
                      readings: state.readings, allowMotion: state.animated)
        state.fanRotors = rotors.rotors
        if root?.peek().state != state {
            let view = SwiftalMainPanelView(state: state, actions: actions(for: exposure), streams: streams, processes: processes)
            if let root {
                root.value = view
            } else {
                do {
                    let signal = Signal(view)
                    let host = try SwiftalHostView(clearColor: bezelless ? .clear : Ink.ground.rgba,
                                                   context: SwiftalMetalContext.shared()) {
                        signal.value
                    }
                    host.frame = controller.view.bounds
                    host.autoresizingMask = [.width, .height]
                    host.allowsKeyboardFocus = true
                    if bezelless {
                        host.allowsWindowDrag = standalone
                        host.acceptsFirstMouseClick = true
                        host.wantsLayer = true
                        host.layer?.cornerRadius = MainPanelWindow.cornerRadius
                        host.layer?.masksToBounds = true
                        host.onEscape = { [weak self] in self?.window?.performClose(nil) }
                    }
                    processes.attach(to: host) { [weak self] in self?.appliedData?.screen.tree }
                    controller.view.addSubview(host)
                    swiftalHostView = host
                    root = signal
                    if bezelless { window?.invalidateShadow() }
                    if let offset = pendingScrollOffset {
                        Task { @MainActor [weak self] in
                            await host.engine.waitUntilIdle()
                            guard let self, self.exposure === exposure else { return }
                            self.pendingScrollOffset = nil
                            host.setScrollOffsetY(offset)
                        }
                    }
                } catch {
                    NSLog("Cannot initialize Swiftal panel: %@", error.localizedDescription)
                    return
                }
            }
        }
        updateEffect()
    }

    private func actions(for token: Exposure) -> SwiftalPanelActions {
        let run: @Sendable (@escaping @MainActor @Sendable (PanelHost) -> Void) -> Void = { [weak self] action in
            Task { @MainActor [weak self] in
                guard let self, self.exposure === token, token.isCurrent else { return }
                action(self)
            }
        }
        let onClose: (@Sendable () -> Void)?
        if standalone {
            onClose = { run { host in host.window?.performClose(nil) } }
        } else {
            onClose = nil
        }
        return SwiftalPanelActions(
            onSelectMetric: { metric in run {
                $0.selection.metric = metric
                CyberSoundPlayer.shared.play(.select)
                $0.render()
            } },
            perform: { action, target in run { $0.model.perform(action, target) } },
            confirm: { target in run { $0.confirm($0, target) } },
            refreshRegistrations: { run { $0.model.refreshRegistrations() } },
            setMenuBarOptions: { options in run { $0.model.setMenuBarOptions(options) } },
            setOverlayOptions: { options in run { $0.model.setOverlayOptions(options) } },
            toggleOverlayMoveMode: { run { $0.model.toggleOverlayMoveMode() } },
            setCRT: { enabled in run { $0.model.setCRTEffectEnabled(enabled) } },
            setSound: { enabled in run { $0.model.setSoundEnabled(enabled) } },
            openLoginItemsSettings: { run { $0.model.openLoginItemsSettings() } },
            onClose: onClose,
            onQuit: { run { _ in NSApp.terminate(nil) } },
            onTerminateOrphan: { row in run { $0.terminate($0, row) } },
            onToggleMenuBarOptions: { run { $0.toggleSettings() } },
            onSetLaunchAtLogin: { enabled in run { $0.model.setLaunchAtLogin(enabled) } })
    }

    private func toggleSettings() {
        selection.showMenuBarOptions.toggle()
        render()
        guard selection.showMenuBarOptions, let host = swiftalHostView else { return }
        Task { @MainActor [weak self] in
            await host.engine.waitUntilIdle()
            if self?.swiftalHostView === host { host.setScrollOffsetY(host.scrollOverflow) }
        }
    }

    private func requestSampleIfNeeded(alreadyRequested: Bool = false) {
        guard wantsImmediateSample else { return }
        wantsImmediateSample = false
        if !alreadyRequested { model.refresh() }
    }

    func interact() {
        guard isExposed, let host = swiftalHostView else { return }
        if window?.firstResponder !== host.metalView { window?.makeFirstResponder(host.metalView) }
    }

    func restoreFocus(_ target: FocusTarget, presentation: UInt64) {
        guard shown, self.presentation == presentation else { return }
        let request = FocusRequest(target: target)
        if isExposed { applyFocus(request) }
        else { focusRequest = request }
    }

    private func applyFocus(_ request: FocusRequest) {
        appliedFocusRequest = request
        window?.makeKey()
        Task { @MainActor [weak self] in
            guard let host = self?.swiftalHostView else { return }
            await host.engine.waitUntilIdle()
            guard let self, self.swiftalHostView === host, self.appliedFocusRequest == request, let data = self.appliedData,
                  let focus = PanelFocus.restored(request.target, in: data.screen) else { return }
            host.setFocus(id: focus.id)
        }
    }

    private func detach(closing: Bool = false, updateState: () -> Void = {}) {
        let wasExposed = exposure != nil
        if wasExposed { model.setExposed(id, exposed: false) }
        if closing {
            traceClose(id)
            shown = false
            focusRequest = nil
            wantsImmediateSample = false
        }
        updateState()
        guard closing || wasExposed else { return }
        cancelTransition()
        updates = nil
        exposure?.invalidate()
        exposure = nil
        rotors.freeze(at: GPUMotionClock.now())
        if let host = swiftalHostView {
            if pendingScrollOffset == nil, host.scrollOffsetY > 0 { pendingScrollOffset = host.scrollOffsetY }
            swiftalHostView = nil
            host.retire()
        }
        root = nil
        streams = nil
        appliedData = nil
        appliedFocusRequest = nil
        resultEpochs.removeAll()
        if wasExposed { PanelTrace.event("Exposure end", id) }
    }
}

extension SwiftalHostView {
    /// Detach synchronously. GPU completion owns only this retired surface, never its replacement.
    func retire() {
        animationSuspended = true
        frameRatePolicy = .onDemand
        removeFromSuperview()
        Task {
            // Swiftal drains in-flight frames on its render queue and calls
            // context.purgeUnusedResources() after dropping this renderer's atlas lease.
            await releaseResources(.allRecreatable)
        }
    }
}
