import AppKit
import Combine
import SwiftUI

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

// Let AppKit move the borderless window from non-control content even when SwiftUI
// is the hit view. The lock button must also work on the first click in another app.
private final class OverlayHostingView: NSHostingView<CRTStage<OverlayHUDView>> {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class OverlayHost: NSObject, NSWindowDelegate {
    let panel = OverlayHUDPanel()
    private let model: AppModel
    private let crt = CRTController()
    private var theme: Theme
    private var observers = Set<AnyCancellable>()
    private var hostingView: OverlayHostingView?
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

    deinit { dragSettleTimer?.invalidate() }

    init(model: AppModel, theme: Theme) {
        self.model = model
        self.theme = theme
        super.init()
        panel.delegate = self
        panel.appearance = NSAppearance(named: .darkAqua)
        crt.reduceMotion = theme.options.reduceMotion
        model.statusUpdates.sink { [weak self] in self?.sync() }.store(in: &observers)
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: panel)
            .sink { [weak self] _ in self?.sync() }.store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                self?.positionedFrame = nil
                self?.sync(reposition: true)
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
        panel.setAccessibilityLabel(interactive ? "AIStats 오버레이 HUD" : nil)
        hostingView?.setAccessibilityElement(interactive)
    }

    // Reconcile visibility before checking occlusion. An ordered-out panel is always occluded.
    private func sync(restoring: Bool = false, reposition: Bool = false) {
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
        guard enabled else {
            if toggled {
                crt.playTurnOff { [weak self] in self?.panel.orderOut(nil) }
            }
            return
        }
        guard !asleep, !inactive else { return }
        // Do not resize under the pointer, even if a sample changes the visible metrics.
        if unlocked, dragSettleTimer != nil { return }
        let opening = toggled || !panel.isVisible || crt.isClosing
        // Explicit settings changes must apply even before AppKit delivers its first occlusion update.
        guard opening || modeChanged || placement != options || panel.occlusionState.contains(.visible) else {
            if reposition, let presentation { position(presentation.estimatedSize(unlocked: unlocked)) }
            return
        }

        let next = OverlayPresentation(screen: model.screen, agentActiveRecently: model.agentActiveRecently,
                                       options: theme.options)
        let size = next.estimatedSize(unlocked: unlocked)
        if opening || reposition || placement != options || positionedFrame?.size != size {
            position(size)
        }
        if opening { crt.playTurnOn() }
        if opening || presentation != next {
            install(next)
            presentation = next
        }
        if opening { panel.orderFrontRegardless() }
    }

    private func install(_ next: OverlayPresentation) {
        let root = CRTStage(controller: crt, backdrop: nil) {
            OverlayHUDView(presentation: next, theme: theme, isUnlocked: unlocked, fixtureBackdrop: false) { [weak self] in
                guard let self, self.unlocked else { return }
                self.toggleMoveMode()
            }
        }
        let opaque = !theme.options.gutterEffects
        if let hostingView, (hostingView === panel.contentView) == opaque {
            hostingView.rootView = root
        } else {
            let hostingView = OverlayHostingView(rootView: root)
            hostingView.sizingOptions = []
            hostingView.frame = CGRect(origin: .zero, size: panel.frame.size)
            hostingView.autoresizingMask = [.width, .height]
            self.hostingView = hostingView
            if opaque {
                // The SwiftUI capsule supplies the opaque fill, including during fixture rendering.
                panel.contentView = hostingView
            } else if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView(frame: hostingView.frame)
                glass.style = .regular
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
            let rgb = next.tint
            let tint = NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 0.56)
            if glass.tintColor != tint { glass.tintColor = tint }
        } else if let blur = panel.contentView as? NSVisualEffectView {
            blur.layer?.cornerRadius = next.style.cornerRadius
        }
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
