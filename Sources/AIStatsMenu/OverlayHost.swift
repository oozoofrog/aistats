import AppKit
import Combine
import Swiftal

final class OverlayHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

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
        ignoresMouseEvents = true
        setAccessibilityElement(false)
    }
}

@MainActor
final class OverlayHost: NSObject, NSWindowDelegate {
    let panel = OverlayHUDPanel()
    private let model: AppModel
    private let crt = CRTController()
    private let screenDriver = CRTScreenDriver(curvature: 0)
    private var pendingLaunch = false
    private var theme: Theme
    private var observers = Set<AnyCancellable>()
    private(set) var hostingView: SwiftalHostView?
    private var signal: Signal<SwiftalOverlayState>?
    private var presentation: OverlayPresentation?
    private var placement: OverlayHUDOptions?
    private var enabled = false
    private var unlocked = false
    private var suspended = false
    private var asleep = false
    private var inactive = false
    private var positioning = false
    private var positionedFrame: CGRect?
    private var dragSettleTimer: Timer?
    private var motionTimer: Timer?
    private var fanRotor = GPURotor()
    private var saturation = HighLoadPolicy.Saturation()
    private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    var isMotionRunning: Bool { motionTimer != nil || (hostingView?.isAnimating ?? false) }
    var isSparkTimerRunning: Bool { motionTimer != nil }
    var isSheddingMotion: Bool { saturation.isSaturated || lowPower }

    deinit {
        dragSettleTimer?.invalidate()
        motionTimer?.invalidate()
    }

    init(model: AppModel, theme: Theme) {
        self.model = model
        self.theme = theme
        super.init()
        panel.delegate = self
        panel.appearance = NSAppearance(named: .darkAqua)
        crt.reduceMotion = theme.options.reduceMotion
        crt.$phase.sink { [weak self] phase in
            guard let self else { return }
            self.hostingView?.setCRTEnvelope(CRTMath.frame(for: phase, reduceMotion: self.crt.reduceMotion).envelope)
        }.store(in: &observers)
        model.statusUpdates.sink { [weak self] in self?.sync() }.store(in: &observers)
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: panel)
            .sink { [weak self] _ in self?.sync() }.store(in: &observers)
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
        crt.reduceMotion = theme.options.reduceMotion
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

    private func updateInteraction() {
        let interactive = unlocked && !suspended
        panel.ignoresMouseEvents = !interactive
        panel.isMovableByWindowBackground = interactive
        panel.setAccessibilityElement(interactive)
        panel.setAccessibilityIdentifier(interactive ? "aistats.overlay" : nil)
        panel.setAccessibilityLabel(interactive ? L10n.text("hud.label") : nil)
        hostingView?.setAccessibilityElement(interactive)
    }

    // Reconcile visibility before checking occlusion. An ordered-out panel is always occluded.
    private func sync(restoring: Bool = false, reposition: Bool = false) {
        _ = saturation.update(model.screen.sample)
        let options = model.overlayOptions
        let toggled = enabled != options.isEnabled
        enabled = options.isEnabled
        let modeChanged = unlocked != model.screen.overlayUnlocked
        unlocked = model.screen.overlayUnlocked
        if modeChanged { presentation = nil }
        if toggled || modeChanged { updateInteraction() }
        if toggled && !restoring && model.soundEnabled {
            CyberSoundPlayer.shared.play(enabled ? .crtOn : .crtOff)
        }
        if !enabled || asleep || inactive || !panel.occlusionState.contains(.visible) {
            pendingLaunch = false
            screenDriver.stop()
            stopMotion()
            model.setOverlayVisible(false)
        }
        guard enabled else {
            if toggled {
                crt.playTurnOff { [weak self] in self?.panel.orderOut(nil) }
            }
            return
        }
        guard !asleep, !inactive else { return }
        // Do not resize under the pointer, even if a sample changes the visible metrics.
        if unlocked, dragSettleTimer != nil {
            if let presentation { updateEffect(presentation) }
            return
        }
        let opening = toggled || !panel.isVisible || crt.isClosing
        // Explicit settings changes must apply even before AppKit delivers its first occlusion update.
        guard opening || modeChanged || placement != options || panel.occlusionState.contains(.visible) else {
            if reposition, let presentation { position(presentation.estimatedSize(unlocked: unlocked)) }
            return
        }

        let next = OverlayPresentation(screen: model.screen, agentActiveRecently: model.agentActiveRecently,
                                       options: theme.options)
        if let hostingView {
            hostingView.engine.withBatchedUpdates { apply(next, opening: opening, reposition: reposition) }
        } else {
            apply(next, opening: opening, reposition: reposition)
        }
    }

    private func apply(_ next: OverlayPresentation, opening: Bool, reposition: Bool) {
        let options = model.overlayOptions
        let size = next.estimatedSize(unlocked: unlocked)
        if opening || reposition || placement != options || positionedFrame?.size != size {
            position(size)
        }
        if opening { crt.playTurnOn() }
        updateFanRotor(for: next)
        if opening || presentation != next {
            guard install(next) else { return }
            presentation = next
        }
        if opening {
            pendingLaunch = true
            panel.orderFrontRegardless()
        }
        updateEffect(next)
    }

    private func updateEffect(_ next: OverlayPresentation) {
        let visible = panel.isVisible && panel.occlusionState.contains(.visible) && enabled && !asleep && !inactive
        model.setOverlayVisible(visible)
        guard visible else {
            stopMotion()
            return
        }
        screenDriver.configure(enabled: model.crtEffectEnabled, options: theme.options,
                               overdrive: next.strain.tier == .cyberpsychosis, launch: pendingLaunch)
        pendingLaunch = false
        reconcileMotion(next)
    }

    private func updateFanRotor(for next: OverlayPresentation) {
        let now = GPUMotionClock.now()
        let spins = next.style == .xray && (next.fanRPM ?? 0) > 0
        let allowMotion = !theme.options.reduceMotion && !isSheddingMotion
        if allowMotion && spins {
            let speed = 0.45 + (next.fanFraction ?? 0.3) * 1.8
            fanRotor = fanRotor.rebased(rate: speed, at: now)
        } else {
            fanRotor = fanRotor.frozen(at: now)
        }
    }

    private func reconcileMotion(_ next: OverlayPresentation) {
        let spins = next.style == .xray && (next.fanRPM ?? 0) > 0
        let sparks = next.sparkPhase != nil
        let allowMotion = !theme.options.reduceMotion && !isSheddingMotion
        updateFanRotor(for: next)

        if let host = hostingView {
            host.animationSuspended = !allowMotion || asleep || inactive
            if !allowMotion || (!spins && !sparks) {
                host.frameRatePolicy = .onDemand
            } else if let override = Self.configuredOverlayFPS {
                host.frameRatePolicy = .capped(override)
            } else {
                host.frameRatePolicy = sparks ? .capped(Int(Motion.loopFPS)) : .adaptive(maximum: Int(Motion.quietGutterFPS), lowPower: 0)
            }
        }

        // Push updated rotor state even when `presentation` itself did not change (e.g. saturation/low-power flip).
        if let signal {
            let sparkOverride: Double? = (allowMotion && sparks)
                ? (ProcessInfo.processInfo.systemUptime / Motion.spark).truncatingRemainder(dividingBy: 1) : nil
            let updated = makeState(next, sparkOverride: sparkOverride)
            if signal.value != updated { signal.value = updated }
        }

        // Only fault sparks require a layout-driving timer; fan rotation runs purely on GPU with 0 layout passes.
        guard allowMotion && sparks else {
            stopSparkTimer()
            return
        }
        guard motionTimer == nil else { return }
        let timer = Timer(timeInterval: 1 / Motion.loopFPS, repeats: true) { [weak self] fired in
            MainActor.assumeIsolated {
                guard let self, self.motionTimer === fired else { return }
                self.tickMotion()
            }
        }
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)
        motionTimer = timer
    }

    private static let configuredOverlayFPS: Int? = {
        guard let raw = ProcessInfo.processInfo.environment["AISTATS_OVERLAY_FPS"],
              let fps = Int(raw), (1...120).contains(fps) else { return nil }
        return fps
    }()

    private func stopMotion() {
        stopSparkTimer()
        fanRotor = fanRotor.frozen(at: GPUMotionClock.now())
        hostingView?.animationSuspended = true
        hostingView?.frameRatePolicy = .onDemand
    }

    private func stopSparkTimer() {
        motionTimer?.invalidate()
        motionTimer = nil
    }

    private func tickMotion() {
        guard enabled, !asleep, !inactive, panel.isVisible, panel.occlusionState.contains(.visible),
              !theme.options.reduceMotion, !isSheddingMotion, let presentation, presentation.sparkPhase != nil,
              let signal else {
            stopSparkTimer()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let sparkPhase = (now / Motion.spark).truncatingRemainder(dividingBy: 1)
        let next = makeState(presentation, sparkOverride: sparkPhase)
        if signal.value != next { signal.value = next }
        screenDriver.spark()
    }

    private func makeState(_ next: OverlayPresentation, sparkOverride: Double?) -> SwiftalOverlayState {
        let rotor: GPURotor? = (next.style == .xray && !theme.options.reduceMotion && (next.fanRPM ?? 0) > 0)
            ? fanRotor : nil
        return SwiftalOverlayState(presentation: next, theme: theme, unlocked: unlocked,
                                   availableWidth: panel.frame.width,
                                   fanRotor: rotor,
                                   sparkPhaseOverride: sparkOverride)
    }

    private func install(_ next: OverlayPresentation) -> Bool {
        let opaque = !theme.options.gutterEffects
        let clear: ColorRGBA = opaque ? Ink.ground.rgba : .clear
        let sparkOverride: Double? = (!theme.options.reduceMotion && !isSheddingMotion && next.sparkPhase != nil)
            ? (ProcessInfo.processInfo.systemUptime / Motion.spark).truncatingRemainder(dividingBy: 1) : nil
        let state = makeState(next, sparkOverride: sparkOverride)
        if let signal {
            if signal.value != state { signal.value = state }
        } else {
            _ = PanelFonts.shared
            let signal = Signal(state)
            let lock: @Sendable () -> Void = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.unlocked else { return }
                    self.toggleMoveMode()
                }
            }
            do {
                let view = try SwiftalHostView(clearColor: clear) {
                    SwiftalOverlayHUDView(state: signal.value, onLock: lock)
                }
                view.allowsWindowDrag = true
                view.acceptsFirstMouseClick = true
                view.autoresizingMask = [.width, .height]
                view.setCRTEnvelope(crt.frame.envelope)
                screenDriver.attach(view)
                view.wantsLayer = true
                view.layer?.masksToBounds = true
                self.hostingView = view
                self.signal = signal
            } catch {
                NSLog("AIStats HUD Metal initialization failed: %@", String(describing: error))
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
            updateInteraction()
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

    private func position(_ size: CGSize) {
        dragSettleTimer?.invalidate()
        dragSettleTimer = nil
        let options = model.overlayOptions
        guard let screen = NSScreen.screens.first(where: { $0.overlayID == options.displayID })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = OverlayPlacement.frame(size: size, corner: options.corner,
                                           offset: CGPoint(x: options.offsetX, y: options.offsetY),
                                           visibleFrame: screen.visibleFrame)
        placement = options
        positioning = true
        defer { positioning = false }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        positionedFrame = panel.frame
    }

    func windowDidMove(_ notification: Notification) {
        guard unlocked, !suspended, !positioning, panel.frame != positionedFrame else { return }
        scheduleDragSettle()
    }

    /// Snap and persist only after the live drag finishes, so `setFrame` never fights the pointer mid-drag.
    private func scheduleDragSettle() {
        dragSettleTimer?.invalidate()
        let timer = Timer(timeInterval: 0.14, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.commitDraggedFrame() }
        }
        RunLoop.main.add(timer, forMode: .common)
        dragSettleTimer = timer
    }

    private func commitDraggedFrame() {
        dragSettleTimer = nil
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
