import AppKit
import Combine
import Swiftal

class OverlayHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    var didOrderOut: (() -> Void)?

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        didOrderOut?()
    }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        hidesOnDeactivate = false
        canHide = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = true
        setAccessibilityElement(false)
    }
}

@MainActor
final class OverlayHost: NSObject, NSWindowDelegate {
    let panel: OverlayHUDPanel
    private let model: AppModel
    private(set) var transition: CRTTransitionKind?
    private var transitionID: UInt64 = 0
    private var pendingLaunch = false
    private var theme: Theme
    private var observers = Set<AnyCancellable>()
    private(set) var hostingView: SwiftalHostView?
    private var signal: Signal<SwiftalOverlayState>?
    private var presentation: OverlayPresentation?
    private var placement: OverlayHUDOptions?
    private var enabled = false
    private var unlocked = false
    var onOpenPanel: ((CGRect, CGRect, OverlayCorner, NSScreen) -> Void)?
    var hoverDwellDuration: Duration = .milliseconds(500)
    var pointerButtons: () -> Int = { Int(NSEvent.pressedMouseButtons) }
    private(set) var hovered = false
    private(set) var bloomScale: CGFloat = 1
    private(set) var suppressedForPanel = false
    private var requirePointerExitBeforeCharge = false
    private var hoverDwellTask: Task<Void, Never>?
    private var bloomDisplayLink: CADisplayLink?
    private var bloomRestFrame: CGRect?
    private var bloomStartTime: CFTimeInterval = 0
    private var bloomDuration: CFTimeInterval = 0.5
    private var bloomFrom: CGFloat = 0
    private var bloomTo: CGFloat = 0
    private var bloomProgress: CGFloat = 0
    private var suppressGeneration: UInt64 = 0
    // 11. Animated HUD frame resize (Minimal ↔ X-Ray, Move ↔ Lock, agent badge). The window lands on its
    // final frame at once (one layout pass); Core Animation then eases the Metal layer from the old size,
    // anchored on the fixed corner, so the transition costs zero layout passes and zero main-thread timers.
    static let frameAnimationKey = "cydeck.hudFrame"
    var isFrameAnimating: Bool { hostingView?.metalView.layer?.animation(forKey: Self.frameAnimationKey) != nil }
    private var lastPointerLocation: NSPoint?
    var currentFanRotors: [GPURotor] { fanRotors.rotors }
    var currentPresentation: OverlayPresentation? { presentation }
    private static let maxBloomScale: CGFloat = 1.07
    private var pointerMonitors: AnyCancellable?
    var isMonitoringPointer: Bool { pointerMonitors != nil }
    private var suspended = false
    private var asleep = false
    private var inactive = false
    private var awaitingOcclusion = true
    private var positioning = false
    private var positionedFrame: CGRect?
    private var dragSettle: Task<Void, Never>?
    private var fanRotors = FanRotorBank()
    private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var allowsMotion: Bool { !theme.options.reduceMotion && !lowPower && !inactive && !asleep }
    var isMotionRunning: Bool { hostingView?.isAnimating ?? false }
    var isSparkTimerRunning: Bool { false }

    deinit {
        dragSettle?.cancel()
        hoverDwellTask?.cancel()
        bloomDisplayLink?.invalidate()
    }

    init(model: AppModel, theme: Theme, panel: OverlayHUDPanel? = nil) {
        self.panel = panel ?? OverlayHUDPanel()
        self.model = model
        self.theme = theme
        super.init()
        self.panel.delegate = self
        self.panel.didOrderOut = { [weak self] in self?.updateInteraction() }
        self.panel.appearance = NSAppearance(named: .darkAqua)
        model.statusUpdates.sink { [weak self] in self?.sync() }.store(in: &observers)
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: self.panel)
            .sink { [weak self] _ in
                guard let self else { return }
                self.awaitingOcclusion = false
                if self.panel.isVisible { self.sync() }
                else { self.updateInteraction() }
            }.store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                self?.positionedFrame = nil
                self?.sync(reposition: true)
            }.store(in: &observers)
        NotificationCenter.default.publisher(for: NSNotification.Name.NSProcessInfoPowerStateDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                self.sync()
            }.store(in: &observers)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] note in
                guard let self else { return }
                switch note.name {
                case NSWorkspace.screensDidSleepNotification: self.asleep = true
                case NSWorkspace.screensDidWakeNotification: self.asleep = false
                case NSWorkspace.sessionDidResignActiveNotification: self.inactive = true
                default: self.inactive = false
                }
                self.sync(reposition: true)
            }.store(in: &observers)
        }
    }

    func restore() { sync(restoring: true) }

    func settings(_ theme: Theme) {
        self.theme = theme
        if !allowsMotion {
            finishFrameAnimation()
            resetBloomImmediate()
        }
        presentation = nil
        sync()
    }

    func toggleMoveMode() {
        guard !suspended else { return }
        model.toggleOverlayMoveMode()
    }

    func setModalSuspended(_ suspended: Bool) {
        self.suspended = suspended
        updateInteraction()
    }

    private var visible: Bool {
        enabled && !suppressedForPanel && !asleep && !inactive && panel.isVisible && panel.occlusionState.contains(.visible)
    }

    private func updateInteraction() {
        let active = enabled && !suppressedForPanel && panel.isVisible && !suspended && !asleep && !inactive
        let exposed = panel.occlusionState.contains(.visible)
        if exposed { awaitingOcclusion = false }
        // Keep Move usable immediately after orderFront, before the first occlusion notification.
        let movable = active && unlocked && (exposed || awaitingOcclusion)
        let monitor = active && !unlocked && exposed
        guard monitor != isMonitoringPointer || movable != panel.isMovableByWindowBackground else { return }
        if monitor {
            startMonitoringPointer()
        } else {
            pointerMonitors = nil
            cancelHoverCharge()
        }
        panel.ignoresMouseEvents = !movable
        panel.isMovableByWindowBackground = movable
        updateAccessibility(movable)
    }

    private func startMonitoringPointer() {
        let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            self?.handlePointerLocation(NSEvent.mouseLocation)
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            self?.handlePointerLocation(NSEvent.mouseLocation)
            return event
        }
        pointerMonitors = AnyCancellable {
            if let global { NSEvent.removeMonitor(global) }
            if let local { NSEvent.removeMonitor(local) }
        }
    }

    private func updateAccessibility(_ interactive: Bool) {
        panel.setAccessibilityElement(interactive)
        panel.setAccessibilityIdentifier(interactive ? "cydeck.overlay" : nil)
        panel.setAccessibilityLabel(interactive ? L10n.text("hud.label") : nil)
        hostingView?.setAccessibilityElement(interactive)
    }

    func handlePointerLocation(_ screenPoint: NSPoint) {
        guard isMonitoringPointer else { return }
        lastPointerLocation = screenPoint
        let inside = panel.frame.contains(screenPoint)
        if !inside {
            requirePointerExitBeforeCharge = false
            if hovered { cancelHoverCharge() }
            return
        }
        guard !requirePointerExitBeforeCharge, pointerButtons() == 0 else {
            if hovered { cancelHoverCharge() }
            return
        }
        guard !hovered else { return }
        startHoverCharge()
    }

    /// Begins a 0.5s in-place hover bloom directly on the HUD panel (zero window swap, zero relayout).
    /// If the pointer remains over the HUD throughout, hands off seamlessly to the Main Panel morph.
    private func startHoverCharge() {
        guard panel.screen != nil else { return }
        finishFrameAnimation()
        hovered = true
        panel.ignoresMouseEvents = true
        if allowsMotion {
            if bloomRestFrame == nil { bloomRestFrame = panel.frame }
            let seconds = Double(hoverDwellDuration.components.seconds)
                + Double(hoverDwellDuration.components.attoseconds) / 1e18
            startBloomAnimation(to: 1, duration: max(0.08, seconds))
        }
        hoverDwellTask?.cancel()
        let dwell = hoverDwellDuration
        hoverDwellTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: dwell) } catch { return }
            self?.completeHoverCharge()
        }
    }

    private func completeHoverCharge() {
        hoverDwellTask = nil
        guard hovered, visible, !unlocked, !suspended, !suppressedForPanel, pointerButtons() == 0,
              let screen = panel.screen else {
            cancelHoverCharge()
            return
        }
        if let last = lastPointerLocation, !panel.frame.contains(last) {
            cancelHoverCharge()
            return
        }
        let currentFrame = panel.frame
        let restFrame = bloomRestFrame ?? currentFrame
        let corner = model.overlayOptions.corner
        hovered = false
        stopBloomDisplayLink()
        onOpenPanel?(currentFrame, restFrame, corner, screen)
    }

    private func cancelHoverCharge(immediate: Bool = false) {
        hovered = false
        hoverDwellTask?.cancel()
        hoverDwellTask = nil
        if immediate || !allowsMotion || bloomProgress <= 0 {
            resetBloomImmediate()
        } else {
            startBloomAnimation(to: 0, duration: 0.16)
        }
    }

    private func startBloomAnimation(to target: CGFloat, duration: CFTimeInterval) {
        stopBloomDisplayLink()
        guard let rest = bloomRestFrame, let host = hostingView else { return }
        host.metalView.autoresizingMask = []
        host.metalView.frame = CGRect(origin: .zero, size: rest.size)
        bloomFrom = bloomProgress
        bloomTo = target
        bloomDuration = max(0.01, duration)
        bloomStartTime = CACurrentMediaTime()
        let link = panel.displayLink(target: self, selector: #selector(stepBloom(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        bloomDisplayLink = link
    }

    @objc private func stepBloom(_ link: CADisplayLink) {
        guard let rest = bloomRestFrame, let screen = panel.screen ?? NSScreen.main else {
            resetBloomImmediate()
            return
        }
        let raw = min(1.0, max(0.0, (CACurrentMediaTime() - bloomStartTime) / bloomDuration))
        let eased = CGFloat(1 - pow(1 - raw, 3))
        bloomProgress = bloomFrom + (bloomTo - bloomFrom) * eased
        let scale = 1 + (Self.maxBloomScale - 1) * bloomProgress
        bloomScale = scale
        let targetFrame = HUDElementGeometry.bloomedScreenFrame(rest, corner: model.overlayOptions.corner,
                                                                scale: scale, visibleFrame: screen.visibleFrame)
        applyBloomGeometry(frame: targetFrame, restSize: rest.size)
        if raw >= 1.0 {
            stopBloomDisplayLink()
            if bloomTo == 0 {
                resetBloomImmediate()
            }
        }
    }

    private func applyBloomGeometry(frame: CGRect, restSize: CGSize) {
        guard restSize.width > 0, restSize.height > 0 else { return }
        let sx = frame.width / restSize.width
        let sy = frame.height / restSize.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        positioning = true
        panel.setFrame(frame, display: true)
        positioning = false
        if let metal = hostingView?.metalView, let layer = metal.layer {
            metal.frame = CGRect(origin: .zero, size: restSize)
            let anchor = layer.anchorPoint
            let tx = (frame.width - restSize.width) * anchor.x
            let ty = (frame.height - restSize.height) * anchor.y
            var transform = CATransform3DMakeTranslation(tx, ty, 0)
            transform = CATransform3DScale(transform, sx, sy, 1)
            layer.transform = transform
        }
        CATransaction.commit()
    }

    private func stopBloomDisplayLink() {
        bloomDisplayLink?.invalidate()
        bloomDisplayLink = nil
    }

    private func resetBloomImmediate() {
        stopBloomDisplayLink()
        let rest = bloomRestFrame
        bloomRestFrame = nil
        bloomProgress = 0
        bloomScale = 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let metal = hostingView?.metalView {
            metal.layer?.transform = CATransform3DIdentity
            metal.autoresizingMask = [.width, .height]
            if let host = hostingView { metal.frame = host.bounds }
        }
        if let rest, panel.frame != rest {
            positioning = true
            panel.setFrame(rest, display: true)
            positioning = false
            if let host = hostingView { host.metalView.frame = host.bounds }
        }
        CATransaction.commit()
    }

    /// Suppresses the HUD while the Main Panel occupies its place during a seamless morph transition,
    /// without altering the persisted `overlayOptions`.
    func setSuppressedForPanel(_ suppressed: Bool, animated: Bool, requireExit: Bool = false) {
        suppressGeneration &+= 1
        if suppressed {
            guard !suppressedForPanel else { return }
            finishFrameAnimation()
            suppressedForPanel = true
            cancelHoverCharge(immediate: true)
            updateInteraction()
            guard panel.isVisible else { return }
            panel.orderOut(nil)
            panel.alphaValue = 1
            stopMotion()
            return
        }

        guard suppressedForPanel else { return }
        suppressedForPanel = false
        requirePointerExitBeforeCharge = requireExit
        guard enabled else { return }
        resetBloomImmediate()
        panel.alphaValue = 1
        sync(reposition: true, suppressLaunch: true)
        updateInteraction()
    }

    // Reconcile visibility before checking occlusion. An ordered-out panel is always occluded.
    private func sync(restoring: Bool = false, reposition: Bool = false, suppressLaunch: Bool = false) {
        let options = model.overlayOptions
        let toggled = enabled != options.isEnabled
        enabled = options.isEnabled
        let modeChanged = unlocked != model.screen.overlayUnlocked
        unlocked = model.screen.overlayUnlocked
        if modeChanged { presentation = nil }
        if toggled { awaitingOcclusion = enabled }
        updateInteraction()
        if toggled && !restoring && model.soundEnabled {
            CyberSoundPlayer.shared.play(enabled ? .crtOn : .crtOff)
        }
        guard enabled else {
            suppressedForPanel = false
            model.setOverlayVisible(false)
            if toggled {
                pendingLaunch = false
                close()
            } else if transition == .powerOff && !allowsMotion {
                finishClosing()
            }
            return
        }
        if suppressedForPanel {
            presentation = nil
            stopMotion()
            model.setOverlayVisible(false)
            return
        }
        if toggled || !allowsMotion { cancelTransition() }
        if asleep || inactive || !panel.occlusionState.contains(.visible) {
            stopMotion()
            model.setOverlayVisible(false)
        }
        guard !asleep, !inactive else { return }
        // Do not resize under the pointer, even if a sample changes the visible metrics.
        if unlocked, dragSettle != nil {
            if let presentation { updateEffect(presentation) }
            return
        }
        let opening = toggled || !panel.isVisible
        // Explicit settings changes must apply even before AppKit delivers its first occlusion update.
        guard opening || modeChanged || placement != options || panel.occlusionState.contains(.visible) else {
            if reposition, let presentation { position(presentation.estimatedSize(unlocked: unlocked)) }
            return
        }

        // The revision drives the fixture blade step and spark phase. Live motion
        // comes from the GPU clock, so identical samples must reuse the scene.
        var screen = model.screen
        screen.revision = 0
        let next = OverlayPresentation(screen: screen, agentActiveRecently: model.agentActiveRecently,
                                       options: theme.options)
        if let hostingView {
            hostingView.engine.withBatchedUpdates {
                apply(next, opening: opening, reposition: reposition, suppressLaunch: suppressLaunch)
            }
        } else {
            apply(next, opening: opening, reposition: reposition, suppressLaunch: suppressLaunch)
        }
    }

    private func apply(_ next: OverlayPresentation, opening: Bool, reposition: Bool, suppressLaunch: Bool = false) {
        let options = model.overlayOptions
        let size = next.estimatedSize(unlocked: unlocked)
        if opening || reposition || placement != options || positionedFrame?.size != size {
            // Style, lock and badge changes resize in place; corner, display and offset moves stay instant.
            let samePlace = placement.map { var anchored = $0; anchored.style = options.style; return anchored == options } ?? false
            position(size, animated: !opening && !reposition && samePlace && positionedFrame != nil)
        }
        if opening || presentation != next {
            guard install(next) else { return }
            presentation = next
        }
        if opening {
            pendingLaunch = !suppressLaunch
            panel.orderFrontRegardless()
            updateInteraction()
        }
        updateEffect(next)
    }

    private func updateEffect(_ next: OverlayPresentation) {
        model.setOverlayVisible(visible)
        // AppKit may deliver the first occlusion update after a settings change.
        // Keep hit regions current even while frame delivery is suspended.
        updateFanRotor(for: next)
        let updated = makeState(next)
        if signal?.peek() != updated { signal?.value = updated }
        guard visible else {
            stopMotion()
            return
        }
        guard let host = hostingView else { return }
        if pendingLaunch && allowsMotion {
            playLaunchStage(.powerOn, on: host)
        } else if transition == .glitch && !model.crtEffectEnabled {
            cancelTransition()
        }
        pendingLaunch = false
        let overdrive = next.strain.tier == .cyberpsychosis
        let viewport = CGSize(width: positionedFrame?.width ?? panel.frame.width,
                              height: next.estimatedSize(unlocked: unlocked).height)
        let tear = next.style == .xray ? Self.schematicTearRect(viewport: viewport) : .zero
        host.setScreenEffect(model.crtEffectEnabled
            ? .overlay(options: theme.options, launching: transition == .powerOn && allowsMotion,
                       overdrive: overdrive && allowsMotion,
                       strain: transition == .powerOff ? nil : next.strain, tearRect: tear) : .off)

        host.animationSuspended = !allowsMotion
        let fast = next.sparkPhase != nil || transition != nil || (overdrive && model.crtEffectEnabled)
            || (model.crtEffectEnabled && CRTStrainBand(next.strain) > .calm)
        if !allowsMotion || (!fast && !fanRotors.isSpinning) {
            host.frameRatePolicy = .onDemand
        } else if let override = Self.configuredOverlayFPS {
            host.frameRatePolicy = .capped(override)
        } else {
            host.frameRatePolicy = fast ? .capped(Int(Motion.loopFPS))
                : .adaptive(maximum: Int(Motion.quietGutterFPS), lowPower: 0)
        }
    }

    /// X-Ray miniature cutaway in HUD UV. The gauge (x ≥ 90) and every metric cell stay outside the tear.
    static func schematicTearRect(viewport: CGSize) -> SIMD4<Float> {
        guard viewport.width > 100, viewport.height > 90 else { return .zero }
        let w = Float(viewport.width), h = Float(viewport.height)
        return SIMD4(4 / w, 5 / h, 86 / w, 83 / h)
    }

    private func updateFanRotor(for next: OverlayPresentation) {
        let fanCount = next.style == .xray ? MacAnatomyLayout(next.formFactor).fans.count : 0
        fanRotors.update(fanCount: fanCount, readings: next.cutaway, allowMotion: allowsMotion)
    }

    private static let configuredOverlayFPS: Int? = {
        guard let raw = ProcessInfo.processInfo.environment["CYDECK_OVERLAY_FPS"],
              let fps = Int(raw), (1...120).contains(fps) else { return nil }
        return fps
    }()

    private func playLaunchStage(_ kind: CRTTransitionKind, on host: SwiftalHostView) {
        transition = kind
        transitionID &+= 1
        host.playCRTTransition(CRTMath.transition(kind)) { [weak self, transitionID] in
            guard let self, self.enabled, self.transitionID == transitionID,
                  let next = self.presentation, let host = self.hostingView else { return }
            self.transition = nil
            if kind == .powerOn && self.model.crtEffectEnabled && self.allowsMotion {
                self.playLaunchStage(.glitch, on: host)
            }
            self.updateEffect(next)
        }
    }

    private func close() {
        guard allowsMotion, panel.isVisible, panel.occlusionState.contains(.visible), let host = hostingView else {
            finishClosing()
            return
        }
        transition = .powerOff
        host.animationSuspended = false
        host.frameRatePolicy = .capped(Int(Motion.loopFPS))
        transitionID &+= 1
        host.playCRTTransition(CRTMath.transition(.powerOff)) { [weak self, transitionID] in
            guard let self, self.transitionID == transitionID else { return }
            self.finishClosing()
        }
    }

    private func cancelTransition() {
        guard transition != nil else { return }
        transitionID &+= 1
        hostingView?.stopCRTTransition()
        transition = nil
    }

    private func finishClosing() {
        guard !enabled else { return }
        finishFrameAnimation()
        stopMotion()
        dragSettle?.cancel()
        dragSettle = nil
        panel.orderOut(nil)
        panel.alphaValue = 1
        panel.contentView = nil
        hostingView?.retire()
        hostingView = nil
        signal = nil
        presentation = nil
    }

    private func stopMotion() {
        finishFrameAnimation()
        cancelTransition()
        fanRotors.freeze(at: GPUMotionClock.now())
        hostingView?.animationSuspended = true
        hostingView?.frameRatePolicy = .onDemand
    }

    private func makeState(_ next: OverlayPresentation) -> SwiftalOverlayState {
        let rotors: [GPURotor] = (next.style == .xray && !theme.options.reduceMotion) ? fanRotors.rotors : []
        return SwiftalOverlayState(presentation: next, theme: theme, unlocked: unlocked,
                                   availableWidth: positionedFrame?.width ?? panel.frame.width,
                                   fanRotors: rotors,
                                   sparkPhaseOverride: allowsMotion ? nil : next.sparkPhase)
    }

    private func install(_ next: OverlayPresentation) -> Bool {
        let opaque = !theme.options.gutterEffects
        let clear: ColorRGBA = opaque ? Ink.ground.rgba : .clear
        if signal == nil {
            _ = PanelFonts.shared
            updateFanRotor(for: next)
            let signal = Signal(makeState(next))
            let lock: @Sendable () -> Void = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.unlocked else { return }
                    self.toggleMoveMode()
                }
            }
            do {
                let view = try SwiftalHostView(clearColor: clear, context: SwiftalMetalContext.shared()) {
                    SwiftalOverlayHUDView(state: signal.value, onLock: lock)
                }
                view.allowsWindowDrag = true
                view.acceptsFirstMouseClick = true
                view.autoresizingMask = [.width, .height]
                view.wantsLayer = true
                view.layer?.masksToBounds = true
                self.hostingView = view
                self.signal = signal
            } catch {
                NSLog("Cydeck HUD Metal initialization failed: %@", String(describing: error))
                return false
            }
        }
        guard let hostingView else { return false }
        hostingView.layer?.cornerRadius = next.style.cornerRadius
        if hostingView.window == nil || (panel.contentView === hostingView) != opaque {
            if hostingView.window != nil {
                hostingView.updateClearColor(clear)
                if panel.contentView === hostingView { panel.contentView = nil }
                else { hostingView.removeFromSuperview() }
            }
            hostingView.frame = CGRect(origin: .zero, size: panel.frame.size)
            if opaque {
                panel.contentView = hostingView
            } else if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView(frame: hostingView.frame)
                glass.style = .clear
                glass.wantsLayer = true
                glass.layer?.masksToBounds = true
                glass.contentView = hostingView
                panel.contentView = glass
            } else {
                let blur = NSVisualEffectView(frame: hostingView.frame)
                blur.material = .hudWindow
                blur.blendingMode = .behindWindow
                blur.state = .active
                blur.wantsLayer = true
                blur.layer?.masksToBounds = true
                blur.addSubview(hostingView)
                panel.contentView = blur
            }
            updateAccessibility(panel.isMovableByWindowBackground || hovered)
        }
        if #available(macOS 26.0, *), let glass = panel.contentView as? NSGlassEffectView {
            glass.cornerRadius = next.style.cornerRadius
            glass.layer?.cornerRadius = next.style.cornerRadius
            let rgb = next.tint
            let tint = NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 0.56)
            if glass.tintColor != tint { glass.tintColor = tint }
        } else if let blur = panel.contentView as? NSVisualEffectView {
            blur.layer?.cornerRadius = next.style.cornerRadius
        }
        return true
    }

    private func position(_ size: CGSize, animated: Bool = false) {
        dragSettle?.cancel()
        dragSettle = nil
        let options = model.overlayOptions
        guard let screen = NSScreen.screens.first(where: { $0.overlayID == options.displayID })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = OverlayPlacement.frame(size: size, corner: options.corner,
                                           offset: CGPoint(x: options.offsetX, y: options.offsetY),
                                           visibleFrame: screen.visibleFrame)
        placement = options
        let previous = panel.frame
        let canAnimate = animated && visible && allowsMotion && !hovered && bloomRestFrame == nil
            && hostingView != nil && previous.size != frame.size
        finishFrameAnimation()
        positioning = true
        defer { positioning = false }
        if panel.frame != frame {
            cancelHoverCharge(immediate: true)
            panel.setFrame(frame, display: true)
            if isMonitoringPointer { handlePointerLocation(NSEvent.mouseLocation) }
        }
        positionedFrame = panel.frame
        if canAnimate { startFrameAnimation(from: previous, to: panel.frame) }
    }

    private func startFrameAnimation(from old: CGRect, to new: CGRect) {
        guard let metal = hostingView?.metalView, let layer = metal.layer,
              new.width > 0, new.height > 0, old.width > 0, old.height > 0 else { return }
        let sx = old.width / new.width, sy = old.height / new.height
        // The anchored HUD corner stays fixed: right/top edges that did not move pin the scale there.
        func pin(_ minEqual: Bool, _ maxEqual: Bool) -> CGFloat { maxEqual ? 1 : minEqual ? 0 : 0.5 }
        let fx = pin(abs(old.minX - new.minX) < 0.5, abs(old.maxX - new.maxX) < 0.5)
        let upward = pin(abs(old.minY - new.minY) < 0.5, abs(old.maxY - new.maxY) < 0.5)
        let fy = metal.superview?.isFlipped == true ? 1 - upward : upward
        let size = metal.bounds.size
        let anchor = layer.anchorPoint
        let tx = (fx - anchor.x) * size.width * (1 - sx)
        let ty = (fy - anchor.y) * size.height * (1 - sy)
        let from = CATransform3DScale(CATransform3DMakeTranslation(tx, ty, 0), sx, sy, 1)
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = NSValue(caTransform3D: from)
        animation.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        animation.duration = Motion.hudFrame
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.isRemovedOnCompletion = true
        layer.add(animation, forKey: Self.frameAnimationKey)
    }

    /// Lands the HUD resize on its final frame at once (drag, hide, close, hover bloom, Reduce Motion).
    private func finishFrameAnimation() {
        hostingView?.metalView.layer?.removeAnimation(forKey: Self.frameAnimationKey)
    }

    func windowDidMove(_ notification: Notification) {
        guard unlocked, !suspended, !positioning, panel.frame != positionedFrame else { return }
        finishFrameAnimation()
        scheduleDragSettle()
    }

    /// Snap and persist only after the live drag finishes, so `setFrame` never fights the pointer mid-drag.
    private func scheduleDragSettle() {
        dragSettle?.cancel()
        dragSettle = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            self?.commitDraggedFrame()
        }
    }

    private func commitDraggedFrame() {
        dragSettle = nil
        guard unlocked, !suspended, !positioning, panel.isVisible else { return }
        if (NSEvent.pressedMouseButtons & 1) != 0 {
            scheduleDragSettle()
            return
        }
        guard let screen = panel.screen else { return }
        let snap = OverlayPlacement.snapped(frame: panel.frame, visibleFrame: screen.visibleFrame)
        let next = OverlayHUDOptions(isEnabled: true, corner: snap.corner, offsetX: snap.offset.x,
                                     offsetY: snap.offset.y, displayID: screen.overlayID, style: model.overlayOptions.style)
        if next == model.overlayOptions {
            sync(reposition: true)
        } else {
            model.setOverlayOptions(next)
        }
    }
}

private extension NSScreen {
    var overlayID: UInt32? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 }
}
