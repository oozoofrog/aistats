import AppKit
import Combine
import UserNotifications
import StatsCore
import Swiftal

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private let model = AppModel()
    private let storage = StorageScheduler.live()
    private let lineage = LineageController.live()
    private var closedPanelRecording = UserDefaults.standard.bool(forKey: Lineage.closedPanelKey)
    private var theme = Theme(options: .current)
    private var popoverWindow: MainPanelWindow?
    private var popoverOutsideClickMonitor: AnyCancellable?
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var statusPresentation: StatusPresentation?
    private var statusReadingsWritten: TimeInterval?
    private enum StandalonePanelMode: Equatable {
        case closed
        case charging(hudFrame: CGRect, panelFrame: CGRect, corner: OverlayCorner)
        case hoverExpanded(hudFrame: CGRect, initialOrigin: CGPoint, corner: OverlayCorner)
        case collapsing
        case pinned
    }

    private var window: NSWindow?
    private let morph = SwiftalMorphController()
    private var standaloneMode: StandalonePanelMode = .closed
    private var isPositioningWindow = false
    private var morphGeneration: UInt64 = 0
    private var hoverExitMonitor: AnyCancellable?
    private var hoverCollapseTask: Task<Void, Never>?
    private var allowImmediatePopoverClose = false
    private var allowImmediateWindowClose = false
    private var dialog: ConfirmationDialog?
    private var observers = Set<AnyCancellable>()
    private var appearanceObservation: NSKeyValueObservation?
    private var eventMonitor: Any?
    private lazy var overlayHost = OverlayHost(model: model, theme: theme)
    private lazy var popupHost = makeHost("popover", bezelless: true)
    private lazy var windowHost = makeHost("window", standalone: true)

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        UserDefaults.standard.bool(forKey: "originAlerts") ? [.banner, .list] : []
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if OriginAlertRule.supportsNotifications {
            UNUserNotificationCenter.current().delegate = self
        }
        _ = PanelFonts.shared
        storage.observeConditions()
        storage.start()
        model.exposureChanged = { [lineage] exposed in lineage.update { $0.exposed = exposed } }
        model.sessionsChanged = { [lineage] in lineage.sessionsChanged() }
        lineage.sessionsChanged()
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                let on = UserDefaults.standard.bool(forKey: Lineage.closedPanelKey)
                guard on != self.closedPanelRecording else { return }
                self.closedPanelRecording = on
                self.lineage.update { $0.closedPanel = on }
            }
            .store(in: &observers)
        if let button = statusItem.button {
            button.setAccessibilityIdentifier("aistats.statusItem")
            button.setAccessibilityHelp(L10n.text("menu.help"))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.action = #selector(handleStatusItemClick)
            button.font = S.statusFont
            appearanceObservation = button.observe(\.effectiveAppearance) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateButton() }
            }
        }
        model.statusUpdates.sink { [weak self] in self?.updateButton() }.store(in: &observers)
        updateButton()
        overlayHost.onHoverChargeStart = { [weak self] anchorFrame, corner, screen in
            self?.beginHoverCharge(fromHUDFrame: anchorFrame, corner: corner, on: screen)
        }
        overlayHost.onHoverChargeCancel = { [weak self] in
            self?.cancelHoverCharge()
        }
        overlayHost.onOpenPanel = { [weak self] anchorFrame, corner, screen in
            self?.openMainPanelSeamlessly(fromHUDFrame: anchorFrame, corner: corner, on: screen)
        }
        overlayHost.restore()

        DisplayOptions.observeChanges { [weak self] in self?.updateSettings() }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self, self.popupHost.isExposed || self.windowHost.isExposed else { return }
                self.model.refreshLaunchAtLogin()
            }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in
                guard let self, self.popoverWindow?.isVisible == true, self.dialog == nil else { return }
                self.closePopoverWithCRT()
            }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)
            .sink { [weak self] note in
                guard let self, let window = note.object as? NSWindow else { return }
                if window === self.window { self.windowHost.reconcile() }
                if window === self.popupHost.window { self.popupHost.reconcile() }
            }
            .store(in: &observers)
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            if let self, let window = event.window {
                if window === self.window {
                    if event.type == .leftMouseDown, !window.isKeyWindow {
                        NSApp.activate(ignoringOtherApps: true)
                        window.makeKey()
                    }
                    self.windowHost.interact()
                }
                if window === self.popupHost.window { self.popupHost.interact() }
            }
            return event
        }
        if ProcessInfo.processInfo.environment["AISTATS_OPEN_WINDOW"] == "1" { showWindow() }
    }

    private func makeHost(_ id: String, standalone: Bool = false, bezelless: Bool = false) -> PanelHost {
        PanelHost(id: id, model: model, theme: theme, standalone: standalone, bezelless: bezelless,
                  confirm: { [weak self] in self?.confirmReplace(from: $0, target: $1) },
                  terminate: { [weak self] in self?.confirmTermination(from: $0, row: $1) })
    }

    func applicationWillTerminate(_ notification: Notification) { lineage.shutdown() }

    private func updateSettings() {
        let next = DisplayOptions.current
        guard theme.options != next else { return }
        theme = Theme(options: next)
        overlayHost.settings(theme)
        popupHost.settings(theme)
        windowHost.settings(theme)
        dialog?.settings(theme)
        updateButton()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func applicationWillHide(_ notification: Notification) {
        stopHoverExitMonitoring()
        popupHost.setApplicationHidden(true)
        windowHost.setApplicationHidden(true)
    }

    func applicationDidUnhide(_ notification: Notification) {
        popupHost.setApplicationHidden(false)
        windowHost.setApplicationHidden(false)
    }

    private func beginHoverCharge(fromHUDFrame hudFrame: CGRect, corner: OverlayCorner, on screen: NSScreen) {
        guard dialog == nil, !theme.options.reduceMotion else { return }
        switch standaloneMode {
        case .closed, .collapsing: break
        case .charging, .hoverExpanded, .pinned: return
        }
        morphGeneration &+= 1
        windowHost.resize(on: screen)
        let panelFrame = OverlayPanelPlacement.morphFrame(for: windowHost.size, over: hudFrame,
                                                          corner: corner, visibleFrame: screen.visibleFrame)
        if window == nil {
            let w = MainPanelWindow(contentViewController: windowHost.controller, size: panelFrame.size)
            w.delegate = self
            window = w
        }
        guard let window else { return }
        isPositioningWindow = true
        window.setFrame(panelFrame, display: false)
        isPositioningWindow = false
        window.level = .floating
        window.hasShadow = false
        window.ignoresMouseEvents = true

        let hudPres = overlayHost.currentPresentation
            ?? OverlayPresentation(screen: model.screen, agentActiveRecently: model.agentActiveRecently, options: theme.options)
        let hudRect = HUDElementGeometry.hudRectInPanel(hudFrame: hudFrame, panelFrame: panelFrame)
        let targets = MorphTargets.extract(from: nil, panelSize: panelFrame.size)
        let state = SwiftalMorphState(hud: hudPres, panel: PanelData(model.screen), theme: theme, corner: corner,
                                      hudRectInPanel: hudRect, targets: targets,
                                      fanRotors: overlayHost.currentFanRotors,
                                      selectedMetric: windowHost.selectedMetric, bloom: 0, progress: 0)
        guard morph.prepare(in: windowHost.controller.view, state: state) != nil else { return }
        standaloneMode = .charging(hudFrame: hudFrame, panelFrame: panelFrame, corner: corner)
        window.orderFrontRegardless()
        overlayHost.setChargeHidden(true)
        morph.animate(on: window, duration: 0.50, bloom: 1, progress: 0, isMorphPhase: false) {}
    }

    private func cancelHoverCharge() {
        guard case .charging = standaloneMode, let window else {
            overlayHost.setChargeHidden(false)
            return
        }
        morphGeneration &+= 1
        let generation = morphGeneration
        standaloneMode = .collapsing
        morph.animate(on: window, duration: 0.14, bloom: 0, progress: 0, isMorphPhase: false) { [weak self, weak window] in
            guard let self, self.morphGeneration == generation else { return }
            self.overlayHost.setChargeHidden(false)
            self.morph.teardown()
            if let window {
                window.ignoresMouseEvents = false
                self.finishImmediateWindowClose(window)
            }
            self.standaloneMode = .closed
        }
    }

    private func openMainPanelSeamlessly(fromHUDFrame hudFrame: CGRect, corner: OverlayCorner, on screen: NSScreen) {
        guard dialog == nil else { return }
        if case .pinned = standaloneMode, let window, window.isVisible {
            showWindow(anchoredNear: hudFrame, on: screen)
            return
        }
        morphGeneration &+= 1
        let generation = morphGeneration
        stopHoverExitMonitoring()
        windowHost.resize(on: screen)
        let panelFrame = OverlayPanelPlacement.morphFrame(for: windowHost.size, over: hudFrame,
                                                          corner: corner, visibleFrame: screen.visibleFrame)
        if window == nil {
            let w = MainPanelWindow(contentViewController: windowHost.controller, size: panelFrame.size)
            w.delegate = self
            window = w
        }
        guard let window else { return }
        windowHost.window = window
        isPositioningWindow = true
        window.setFrame(panelFrame, display: false)
        isPositioningWindow = false
        window.level = .floating
        window.ignoresMouseEvents = false
        window.hasShadow = theme.options.reduceMotion
        standaloneMode = .hoverExpanded(hudFrame: hudFrame, initialOrigin: panelFrame.origin, corner: corner)
        windowHost.open(on: screen, suppressCRTTransition: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
        windowHost.reconcile()
        overlayHost.setSuppressedForPanel(true, animated: false)

        if theme.options.reduceMotion {
            morph.teardown()
            windowHost.clearMorphAnimation()
            window.hasShadow = true
            window.invalidateShadow()
            startHoverExitMonitoring()
            return
        }

        let targets = windowHost.extractMorphTargets()
        let hudPres = overlayHost.currentPresentation
            ?? OverlayPresentation(screen: model.screen, agentActiveRecently: model.agentActiveRecently, options: theme.options)
        let hudRect = HUDElementGeometry.hudRectInPanel(hudFrame: hudFrame, panelFrame: panelFrame)
        let rotors = overlayHost.currentFanRotors.isEmpty ? windowHost.currentFanRotors : overlayHost.currentFanRotors
        let startState = SwiftalMorphState(hud: hudPres, panel: windowHost.appliedData ?? PanelData(model.screen),
                                           theme: theme, corner: corner, hudRectInPanel: hudRect, targets: targets,
                                           fanRotors: rotors, selectedMetric: windowHost.selectedMetric,
                                           bloom: 1, progress: 0)
        windowHost.swiftalHostView?.layer?.opacity = 0
        if morph.prepare(in: windowHost.controller.view, state: startState) != nil {
            morph.animate(on: window, duration: 0.34, bloom: 1, progress: 1, isMorphPhase: true,
                          panelHost: { [weak self] in self?.windowHost.swiftalHostView }) { [weak self, weak window] in
                guard let self, self.morphGeneration == generation, let window, window.isVisible else { return }
                self.morph.teardown()
                self.windowHost.clearMorphAnimation()
                window.hasShadow = true
                window.invalidateShadow()
            }
        } else {
            windowHost.clearMorphAnimation()
            window.hasShadow = true
            window.invalidateShadow()
        }
        startHoverExitMonitoring()
    }

    private func startHoverExitMonitoring() {
        stopHoverExitMonitoring()
        let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            self?.handleHoverExitPointer(NSEvent.mouseLocation)
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            self?.handleHoverExitPointer(NSEvent.mouseLocation)
            return event
        }
        hoverExitMonitor = AnyCancellable {
            if let global { NSEvent.removeMonitor(global) }
            if let local { NSEvent.removeMonitor(local) }
        }
    }

    private func stopHoverExitMonitoring() {
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
        hoverExitMonitor = nil
    }

    private func handleHoverExitPointer(_ screenPoint: NSPoint) {
        guard case .hoverExpanded = standaloneMode, let window, window.isVisible, dialog == nil else { return }
        let activeBounds = window.frame.insetBy(dx: -8, dy: -8)
        if activeBounds.contains(screenPoint) || NSEvent.pressedMouseButtons != 0 {
            hoverCollapseTask?.cancel()
            hoverCollapseTask = nil
            return
        }
        guard hoverCollapseTask == nil else { return }
        hoverCollapseTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.collapseHoverPanelToHUD(requireExit: false)
        }
    }

    private func pinStandaloneWindow() {
        guard case .hoverExpanded = standaloneMode else { return }
        standaloneMode = .pinned
        stopHoverExitMonitoring()
        morph.teardown()
        windowHost.clearMorphAnimation()
        if let window {
            window.level = .normal
            window.ignoresMouseEvents = false
            window.hasShadow = true
            window.invalidateShadow()
        }
        overlayHost.setSuppressedForPanel(false, animated: !theme.options.reduceMotion, requireExit: false)
    }

    private func collapseHoverPanelToHUD(requireExit: Bool) {
        guard case .hoverExpanded(let hudFrame, _, let corner) = standaloneMode, let window, dialog == nil else { return }
        if !requireExit {
            let activeBounds = window.frame.insetBy(dx: -8, dy: -8)
            if activeBounds.contains(NSEvent.mouseLocation) || NSEvent.pressedMouseButtons != 0 {
                hoverCollapseTask = nil
                return
            }
        }
        stopHoverExitMonitoring()
        standaloneMode = .collapsing
        morphGeneration &+= 1
        let generation = morphGeneration
        window.hasShadow = false
        let reduceMotion = theme.options.reduceMotion
        if !reduceMotion && window.isVisible {
            let targetHUDFrame = overlayHost.panel.frame.isEmpty ? hudFrame : overlayHost.panel.frame
            let hudRect = HUDElementGeometry.hudRectInPanel(hudFrame: targetHUDFrame, panelFrame: window.frame)
            let targets = windowHost.extractMorphTargets()
            let hudPres = overlayHost.currentPresentation
                ?? OverlayPresentation(screen: model.screen, agentActiveRecently: model.agentActiveRecently, options: theme.options)
            let startState = SwiftalMorphState(hud: hudPres, panel: windowHost.appliedData ?? PanelData(model.screen),
                                               theme: theme, corner: corner, hudRectInPanel: hudRect, targets: targets,
                                               fanRotors: windowHost.currentFanRotors,
                                               selectedMetric: windowHost.selectedMetric, bloom: 0, progress: 1)
            if morph.prepare(in: windowHost.controller.view, state: startState) != nil {
                morph.animate(on: window, duration: 0.26, bloom: 0, progress: 0, isMorphPhase: true,
                              panelHost: { [weak self] in self?.windowHost.swiftalHostView }) { [weak self, weak window] in
                    guard let self, self.morphGeneration == generation, let window else { return }
                    self.overlayHost.setSuppressedForPanel(false, animated: false, requireExit: requireExit)
                    self.morph.teardown()
                    self.finishImmediateWindowClose(window)
                }
                return
            }
        }
        morph.teardown()
        overlayHost.setSuppressedForPanel(false, animated: false, requireExit: requireExit)
        finishImmediateWindowClose(window)
    }

    private func finishImmediateWindowClose(_ window: NSWindow) {
        allowImmediateWindowClose = true
        window.close()
        allowImmediateWindowClose = false
    }

    private func showWindow(anchoredNear hudFrame: CGRect? = nil, on screen: NSScreen? = nil) {
        stopHoverExitMonitoring()
        morph.teardown()
        morphGeneration &+= 1
        overlayHost.setChargeHidden(false)
        if overlayHost.suppressedForPanel {
            overlayHost.setSuppressedForPanel(false, animated: false, requireExit: false)
        }
        if window == nil {
            let w = MainPanelWindow(contentViewController: windowHost.controller, size: windowHost.size)
            w.delegate = self
            if hudFrame == nil { w.center() }
            window = w
        }
        guard let window else { return }
        window.level = .normal
        window.ignoresMouseEvents = false
        window.hasShadow = true
        standaloneMode = .pinned
        isPositioningWindow = true
        windowHost.openStandalone(window, anchoredNear: hudFrame, on: screen)
        isPositioningWindow = false
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        windowHost.reconcile()
        windowHost.clearMorphAnimation()
    }

    private func updateButton() {
        guard let button = statusItem.button else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let isDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let next = StatusPresentation(model: model, increaseContrast: theme.options.increaseContrast, isDarkAppearance: isDark)
            .holdingTitle(of: statusPresentation, writtenAt: statusReadingsWritten, now: now)
        guard next != statusPresentation else { return }
        if next.readingSignature != statusPresentation?.readingSignature { statusReadingsWritten = now }
        next.apply(to: button, after: statusPresentation)
        statusPresentation = next
    }

    @objc private func handleStatusItemClick() {
        guard let event = NSApp.currentEvent,
              event.type == .rightMouseUp || (event.type == .leftMouseUp && event.modifierFlags.contains(.control)) else {
            togglePopover()
            return
        }
        guard dialog == nil, let button = statusItem.button else { return }
        if popoverWindow?.isVisible == true {
            closePopoverImmediately()
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let options = model.menuBarOptions
        func option(_ title: String, value: Any, selected: Bool) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: #selector(selectMenuOption(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = selected ? .on : .off
            return item
        }
        menu.addItem(withTitle: L10n.text("menu.items"), action: nil, keyEquivalent: "").isEnabled = false
        for metric in MenuBarMetric.allCases {
            _ = option(metric.tag, value: metric, selected: options.metrics.contains(metric))
        }
        menu.addItem(.separator())
        let overlay = model.overlayOptions
        let hud = menu.addItem(withTitle: L10n.text("settings.hud"), action: #selector(toggleOverlay), keyEquivalent: "")
        hud.target = self
        hud.state = overlay.isEnabled ? .on : .off
        if overlay.isEnabled {
            let styles = NSMenu()
            for style in OverlayStyle.allCases {
                let item = styles.addItem(withTitle: style.label, action: #selector(selectMenuOption(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = style
                item.state = overlay.style == style ? .on : .off
            }
            menu.addItem(withTitle: L10n.text("settings.style"), action: nil, keyEquivalent: "").submenu = styles
            let move = menu.addItem(withTitle: L10n.text("menu.move"), action: #selector(toggleOverlayMoveMode), keyEquivalent: "")
            move.target = self
            move.state = model.screen.overlayUnlocked ? .on : .off
            let positions = NSMenu()
            for corner in OverlayCorner.allCases {
                let item = positions.addItem(withTitle: corner.fullLabel, action: #selector(selectMenuOption(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = corner
                item.state = overlay.preset == corner ? .on : .off
            }
            menu.addItem(withTitle: L10n.text("settings.corner"), action: nil, keyEquivalent: "").submenu = positions
        }
        menu.addItem(.separator())
        let soundItem = menu.addItem(withTitle: L10n.text("settings.sound"), action: #selector(toggleSoundEffects), keyEquivalent: "")
        soundItem.target = self
        soundItem.state = model.soundEnabled ? .on : .off
        let crtItem = menu.addItem(withTitle: L10n.text("settings.crt"), action: #selector(toggleCRTEffects), keyEquivalent: "")
        crtItem.target = self
        crtItem.state = model.crtEffectEnabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.text("menu.open"), action: #selector(togglePopover), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.text("action.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 5), in: button)
    }

    @objc private func selectMenuOption(_ sender: NSMenuItem) {
        if let metric = sender.representedObject as? MenuBarMetric {
            model.setMenuBarOptions(model.menuBarOptions.toggling(metric))
        } else if let style = sender.representedObject as? OverlayStyle {
            var next = model.overlayOptions
            next.style = style
            model.setOverlayOptions(next)
        } else if let corner = sender.representedObject as? OverlayCorner {
            model.setOverlayOptions(model.overlayOptions.pinned(to: corner))
        }
    }

    @objc private func toggleOverlay() {
        var next = model.overlayOptions
        next.isEnabled.toggle()
        model.setOverlayOptions(next)
    }

    @objc private func toggleOverlayMoveMode() {
        overlayHost.toggleMoveMode()
    }

    @objc private func toggleCRTEffects() {
        model.setCRTEffectEnabled(!model.crtEffectEnabled)
    }

    @objc private func toggleSoundEffects() {
        model.setSoundEnabled(!model.soundEnabled)
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if let w = popoverWindow, w.isVisible {
            if popupHost.isClosingCRT {
                popupHost.open(on: button.window?.screen ?? NSScreen.main)
            } else if dialog == nil {
                closePopoverWithCRT()
            }
            return
        }
        let screen = button.window?.screen ?? NSScreen.main
        popupHost.open(on: screen)
        let w = popoverWindow ?? makePopoverWindow()
        popoverWindow = w
        w.setContentSize(popupHost.size)
        let buttonRect = button.window.map { $0.convertToScreen(button.convert(button.bounds, to: nil)) } ?? .zero
        let visibleFrame = (screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let origin = OverlayPanelPlacement.menuBarOrigin(for: popupHost.size, under: buttonRect, visibleFrame: visibleFrame)
        w.setFrameOrigin(origin)
        popupHost.window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        popupHost.reconcile()
        startPopoverOutsideClickMonitor()
    }

    private func makePopoverWindow() -> MainPanelWindow {
        let w = MainPanelWindow(contentViewController: popupHost.controller, size: popupHost.size)
        w.isMovableByWindowBackground = false
        w.level = .floating
        w.collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle]
        w.setAccessibilityIdentifier("aistats.popover")
        w.setAccessibilityLabel(L10n.text("menu.popover"))
        w.delegate = self
        return w
    }

    private func startPopoverOutsideClickMonitor() {
        stopPopoverOutsideClickMonitor()
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let global = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] _ in
            guard let self, let w = self.popoverWindow, w.isVisible, self.dialog == nil else { return }
            let point = NSEvent.mouseLocation
            if w.frame.contains(point) { return }
            if let button = self.statusItem.button, let bw = button.window,
               bw.convertToScreen(button.convert(button.bounds, to: nil)).contains(point) { return }
            self.closePopoverWithCRT()
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            if let self, let w = self.popoverWindow, w.isVisible, self.dialog == nil,
               event.window !== w, event.window !== self.statusItem.button?.window {
                self.closePopoverWithCRT()
            }
            return event
        }
        popoverOutsideClickMonitor = AnyCancellable {
            if let global { NSEvent.removeMonitor(global) }
            if let local { NSEvent.removeMonitor(local) }
        }
    }

    private func stopPopoverOutsideClickMonitor() {
        popoverOutsideClickMonitor = nil
    }

    private func closePopoverImmediately() {
        stopPopoverOutsideClickMonitor()
        guard let w = popoverWindow else { return }
        allowImmediatePopoverClose = true
        w.close()
        allowImmediatePopoverClose = false
    }

    private func closePopoverWithCRT() {
        guard let w = popoverWindow, w.isVisible, !popupHost.isClosingCRT else { return }
        if theme.options.reduceMotion || !popupHost.shown {
            closePopoverImmediately()
            return
        }
        popupHost.requestClose { [weak self, weak w] in
            guard let self, let w else { return }
            self.stopPopoverOutsideClickMonitor()
            self.allowImmediatePopoverClose = true
            w.close()
            self.allowImmediatePopoverClose = false
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard dialog == nil else { return false }
        if sender === popoverWindow {
            if allowImmediatePopoverClose || theme.options.reduceMotion || !popupHost.shown { return true }
            closePopoverWithCRT()
            return false
        }
        if allowImmediateWindowClose { return true }
        if case .collapsing = standaloneMode { return false }
        if case .hoverExpanded = standaloneMode {
            collapseHoverPanelToHUD(requireExit: true)
            return false
        }
        if theme.options.reduceMotion || !windowHost.shown { return true }
        guard !windowHost.isClosingCRT else { return false }
        windowHost.requestClose { [weak self, weak sender] in
            guard let self, let sender else { return }
            self.allowImmediateWindowClose = true
            sender.close()
            self.allowImmediateWindowClose = false
        }
        return false
    }

    func windowDidMove(_ notification: Notification) {
        guard !isPositioningWindow, case .hoverExpanded(_, let initialOrigin, _) = standaloneMode,
              let window, window === notification.object as? NSWindow else { return }
        let dx = window.frame.origin.x - initialOrigin.x
        let dy = window.frame.origin.y - initialOrigin.y
        if hypot(dx, dy) > 2 {
            pinStandaloneWindow()
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let sender = notification.object as? NSWindow, sender === popoverWindow {
            stopPopoverOutsideClickMonitor()
            popupHost.close()
            popupHost.window = nil
            DispatchQueue.main.async { [weak self] in
                guard let self, let w = self.popoverWindow, !w.isVisible, !self.popupHost.shown else { return }
                w.contentViewController = nil
                self.popoverWindow = nil
            }
            return
        }
        stopHoverExitMonitoring()
        morph.teardown()
        standaloneMode = .closed
        overlayHost.setChargeHidden(false)
        if overlayHost.suppressedForPanel {
            overlayHost.setSuppressedForPanel(false, animated: false, requireExit: true)
        }
        windowHost.close()
        windowHost.window = nil
        DispatchQueue.main.async { [weak self] in
            guard let self, let w = self.window, !w.isVisible, !self.windowHost.shown else { return }
            w.contentViewController = nil
            self.window = nil
        }
    }
    func windowWillMiniaturize(_ notification: Notification) {
        if notification.object as? NSWindow === window { windowHost.setMinimizing(true) }
    }
    func windowDidMiniaturize(_ notification: Notification) {
        if notification.object as? NSWindow === window { windowHost.setMinimizing(true) }
    }
    func windowDidDeminiaturize(_ notification: Notification) {
        if notification.object as? NSWindow === window { windowHost.setMinimizing(false) }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if let sender = notification.object as? NSWindow, sender === popoverWindow {
            popupHost.resize(on: sender.screen)
            popupHost.reconcile()
            return
        }
        windowHost.resize(on: window?.screen)
        windowHost.reconcile()
    }

    private func confirmReplace(from host: PanelHost, target: AgentTarget) {
        guard let consent = ReplacementConsent(target: target, row: model.screen.registrations[target]) else { return }
        present(consent, from: host)
    }

    private func confirmTermination(from host: PanelHost, row: OrphanReport.Row) {
        present(TerminationConsent(row: row), from: host)
    }

    /// One app-modal panel per action (ADR 0007). The consent runs its action only after an explicit confirmation.
    /// Focus returns to the initiating row or action if the Host remains open.
    private func present(_ consent: some Consent, from host: PanelHost) {
        guard dialog == nil, host.isExposed, !host.isClosingCRT else { return }
        let modal = ConfirmationDialog(consent.dialog, theme: theme, screen: host.window?.screen)
        let presentation = host.presentation
        dialog = modal
        overlayHost.setModalSuspended(true)
        let confirmed = modal.run()
        dialog = nil
        overlayHost.setModalSuspended(false)
        if confirmed { consent.confirm(model) }
        let focus = consent.focus
        DispatchQueue.main.async { [weak host] in host?.restoreFocus(focus, presentation: presentation) }
    }
}

extension PanelHost {
    func openStandalone(_ window: NSWindow, anchoredNear hudFrame: CGRect?, on screen: NSScreen?) {
        // A reopen can beat the deferred controller cleanup in windowWillClose.
        self.window = window
        guard let hudFrame, let screen, !window.isVisible, !window.isMiniaturized else {
            open(on: window.screen ?? NSScreen.main)
            return
        }
        open(on: screen)
        let bounds = screen.visibleFrame
        var frame = window.frame
        frame.size.width = min(frame.width, bounds.width)
        frame.size.height = min(frame.height, bounds.height)
        frame.origin = OverlayPanelPlacement.windowOrigin(for: frame.size, anchoredNear: hudFrame, visibleFrame: bounds)
        window.setFrame(frame, display: false)
    }
}

MainActor.assumeIsolated {
    let arguments = CommandLine.arguments
    if arguments.dropFirst() == ["--verify-fonts"] { exit(verifyPanelFonts()) }
    if arguments.count == 2, ["--bench-overlay", "--bench-panel"].contains(arguments[1]) {
        let app = NSApplication.shared
        Task { @MainActor in
            do {
                if arguments[1] == "--bench-panel" {
                    try await PanelBenchmark.run()
                } else {
                    try await PanelFixtures.benchmarkOverlay()
                }
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("Benchmark failed: \(error)\n".utf8))
                exit(1)
            }
        }
        app.run()
        exit(1)
    }
    if arguments.dropFirst().first == "--render-fixtures" {
        let language = arguments.count == 5 && arguments[3] == "--locale"
            ? L10n.Language(rawValue: arguments[4]) : nil
        guard arguments.count == 3 || language != nil else {
            FileHandle.standardError.write(Data("Usage: --render-fixtures DIRECTORY [--locale en|ko]\n".utf8))
            exit(2)
        }
        do {
            try PanelFixtures.render(to: URL(fileURLWithPath: arguments[2], isDirectory: true), language: language)
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
    if arguments.count == 3, arguments[1] == "--render-demo" {
        do {
            try PanelFixtures.renderDemoFrames(to: URL(fileURLWithPath: arguments[2], isDirectory: true))
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
    let app = NSApplication.shared
    // Xcode hosts menu tests in the app. Don't start a second sampler or status item.
    if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
        app.run()
        return
    }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}

/// Submit the full scene offscreen so the display link cannot coalesce benchmark frames.
@MainActor
private enum PanelBenchmark {
    enum Failure: Error { case invalidUpdate, emptyFrame }

    static func run() async throws {
        _ = PanelFonts.shared
        var sample = try PanelFixtures.cyberpsychosisScreen()
        let streams = SwiftalPanelChartStreams(sample)
        let state = SwiftalPanelState(data: PanelData(sample), size: CGSize(width: S.panelWidth, height: S.panelHeight),
                                      showMenuBarOptions: true)
        let root = SwiftalMainPanelView(state: state, streams: streams)
        let host = try root.makeHost(context: SwiftalMetalContext.shared())
        host.engine.setViewport(host.engine.viewport, scale: 2)
        await host.engine.waitUntilIdle()
        guard let scene = host.engine.latestScene, scene.scale == 2,
              scene.primitives.contains(where: { $0.streamID == streams.cpu.id }),
              scene.accessibilityNodes.contains(where: { $0.identifier == "panel.quit" }) else { throw Failure.invalidUpdate }
        var effect = CRTScreenEffect.screen(glitch: 0.22, time: 0, options: .init())
        effect.clockDriven = true
        host.setScreenEffect(effect)
        let count = 60
        func mean(_ total: Double) -> String {
            String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), total / Double(count))
        }
        print("| Main Panel | Frames | Main ms/frame | BG layout ms/frame | Encode ms/frame | GPU ms/frame | Wall ms/frame | Layout passes |")
        print("|---|---:|---:|---:|---:|---:|---:|---:|")
        for burst in [false, true] {
            var main = 0.0, layout = 0.0, encode = 0.0, gpu = 0.0, elapsed = 0.0
            let initial = host.engine.layoutPassCount
            // Offscreen measurement defaults to time zero. Advance a deterministic 60 Hz clock
            // and restart the GPU glitch on its own timeline throughout the burst sample.
            let origin = GPUMotionClock.now()
            for i in 1...(count + 8) {
                let time = origin + Double(i - 1) / 60
                if burst && i % 16 == 1 {
                    var transition = CRTMath.transition(.glitch)
                    transition.timeline.startTime = time
                    host.playCRTTransition(transition)
                }
                let before = host.engine.layoutPassCount
                let start = CACurrentMediaTime()
                let point = CPUPoint(id: UInt64(100 + i), value: Double(i * 13 % 100))
                sample.cpuHistory = Array((sample.cpuHistory + [point]).suffix(AppModel.sparklineLength))
                sample.gpuHistory = Array((sample.gpuHistory + [point]).suffix(AppModel.sparklineLength))
                streams.update(sample)
                let submitted = CACurrentMediaTime()
                await host.engine.waitUntilIdle()
                let metrics = try host.metalView.renderer.measureSubmittedFrame(animationClock: time)
                guard metrics.primitiveCount > 0 else { throw Failure.emptyFrame }
                if i > 8 {
                    if host.engine.layoutPassCount != before { layout += (host.engine.latestScene?.layoutDurationUs ?? 0) / 1000 }
                    main += (submitted - start) * 1000
                    encode += metrics.cpuEncodeMS
                    gpu += metrics.gpuMS
                    elapsed += (CACurrentMediaTime() - start) * 1000
                }
            }
            let passes = host.engine.layoutPassCount - initial
            print("| \(burst ? "CRT burst" : "Ambient") | \(count) | \(mean(main)) | \(mean(layout)) | \(mean(encode)) | \(mean(gpu)) | \(mean(elapsed)) | \(passes) |")
            guard passes == 0 else { throw Failure.invalidUpdate }
        }
    }
}
