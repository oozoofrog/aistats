import AppKit
import Combine
import UserNotifications
import StatsCore
import SwiftUI
import class Swiftal.SwiftalHostView

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private let model = AppModel()
    private let storage = StorageScheduler.live()
    private let lineage = LineageController.live()
    private var closedPanelRecording = UserDefaults.standard.bool(forKey: Lineage.closedPanelKey)
    private let clock = AnimationClock()
    private var theme = Theme(options: .current)
    private let popover = NSPopover()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var statusPresentation: StatusPresentation?
    private var statusReadingsWritten: TimeInterval?
    private var window: NSWindow?
    private var allowImmediatePopoverClose = false
    private var allowImmediateWindowClose = false
    private var dialog: ConfirmationDialog?
    private var observers = Set<AnyCancellable>()
    private var appearanceObservation: NSKeyValueObservation?
    private var eventMonitor: Any?
    private lazy var overlayHost = OverlayHost(model: model, theme: theme)
    private lazy var popupHost = makeHost("popover")
    private lazy var windowHost = makeHost("window")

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
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = popupHost.controller
        model.statusUpdates.sink { [weak self] in self?.updateButton() }.store(in: &observers)
        updateButton()
        overlayHost.restore()

        DisplayOptions.observeChanges { [weak self] in self?.updateSettings() }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self, self.popupHost.isExposed || self.windowHost.isExposed else { return }
                self.model.refreshLaunchAtLogin()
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
                if window === self.window { self.windowHost.interact() }
                if window === self.popupHost.window { self.popupHost.interact() }
            }
            return event
        }
        if ProcessInfo.processInfo.environment["AISTATS_OPEN_WINDOW"] == "1" { showWindow() }
    }

    private func makeHost(_ id: String) -> PanelHost {
        PanelHost(id: id, model: model, clock: clock, theme: theme,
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
        popupHost.setApplicationHidden(true)
        windowHost.setApplicationHidden(true)
    }

    func applicationDidUnhide(_ notification: Notification) {
        popupHost.setApplicationHidden(false)
        windowHost.setApplicationHidden(false)
    }

    private func showWindow() {
        if window == nil {
            let w = NSWindow(contentViewController: windowHost.controller)
            w.title = "AIStats"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.setContentSize(windowHost.size)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
            windowHost.window = w
        }
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        windowHost.open(on: window.screen ?? NSScreen.main)
        if window.isMiniaturized {
            window.deminiaturize(nil)
            return
        }
        window.makeKeyAndOrderFront(nil)
        windowHost.reconcile()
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
        if popover.isShown {
            allowImmediatePopoverClose = true
            popover.performClose(nil)
            allowImmediatePopoverClose = false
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
        if popover.isShown {
            if popupHost.isClosingCRT {
                popupHost.open(on: button.window?.screen ?? NSScreen.main)
            } else if dialog == nil {
                closePopoverWithCRT()
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            popupHost.open(on: button.window?.screen ?? NSScreen.main)
            popover.contentSize = popupHost.size
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            attachPopoverWindow()
            popupHost.window?.makeKey()
        }
    }

    private func closePopoverWithCRT() {
        guard !popupHost.isClosingCRT else { return }
        popupHost.requestClose { [weak self] in
            guard let self else { return }
            self.allowImmediatePopoverClose = true
            self.popover.performClose(nil)
            self.allowImmediatePopoverClose = false
        }
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        guard dialog == nil else { return false }
        if allowImmediatePopoverClose || theme.options.reduceMotion || !popupHost.shown { return true }
        closePopoverWithCRT()
        return false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard dialog == nil else { return false }
        if allowImmediateWindowClose || theme.options.reduceMotion || !windowHost.shown { return true }
        guard !windowHost.isClosingCRT else { return false }
        windowHost.requestClose { [weak self, weak sender] in
            guard let self, let sender else { return }
            self.allowImmediateWindowClose = true
            sender.close()
            self.allowImmediateWindowClose = false
        }
        return false
    }

    private func attachPopoverWindow() {
        if let window = popupHost.controller.view.window {
            window.setAccessibilityIdentifier("aistats.popover")
            window.setAccessibilityLabel(L10n.text("menu.popover"))
            popupHost.window = window
            popupHost.reconcile()
        }
    }

    func popoverDidShow(_ notification: Notification) { attachPopoverWindow() }
    func popoverWillClose(_ notification: Notification) { popupHost.close() }
    func popoverDidClose(_ notification: Notification) { popupHost.window = nil }

    func windowWillClose(_ notification: Notification) {
        windowHost.close()
        windowHost.window = nil
        DispatchQueue.main.async { [weak self] in
            guard let self, let w = self.window, !w.isVisible, !self.windowHost.shown else { return }
            w.contentViewController = nil
            self.window = nil
        }
    }
    func windowWillMiniaturize(_ notification: Notification) { windowHost.setMinimizing(true) }
    func windowDidMiniaturize(_ notification: Notification) { windowHost.setMinimizing(true) }
    func windowDidDeminiaturize(_ notification: Notification) { windowHost.setMinimizing(false) }

    func windowDidChangeScreen(_ notification: Notification) {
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
        let fromPopover = host === popupHost
        if fromPopover { popover.behavior = .applicationDefined }
        let confirmed = modal.run()
        if fromPopover { popover.behavior = .transient }
        dialog = nil
        overlayHost.setModalSuspended(false)
        if confirmed { consent.confirm(model) }
        let focus = consent.focus
        DispatchQueue.main.async { [weak host] in host?.restoreFocus(focus, presentation: presentation) }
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

/// Exercise the two changing panel regions at the 380 pt layout. Like --bench-overlay,
/// complete each frame offscreen so display-link coalescing cannot skip any updates.
@MainActor
private enum PanelBenchmark {
    enum Failure: Error { case missingSurface, invalidUpdate, emptyFrame }

    struct Frame: View {
        let scene: SwiftalMacSchematic
        let history: [CPUPoint]
        let metal: Bool

        var body: some View {
            VStack(spacing: 0) {
                Group {
                    if metal {
                        SwiftalMacStageView(scene: scene, soundEnabled: false) { _ in }
                    } else {
                        MacSchematicCanvas(layout: scene.layout, readings: scene.readings,
                                           selection: scene.selection, options: scene.options)
                            .overlay {
                                SparkCanvas(layout: scene.layout, readings: scene.readings,
                                            phase: scene.phase ?? SparkGeometry.restingPhase, options: scene.options)
                            }
                    }
                }
                .frame(width: 128, height: MacAnatomyLayout.stageHeight)
                Group {
                    if metal {
                        SwiftalHistoryChartView(history: history)
                    } else {
                        StaticArtwork(artwork: .chart, decoration: nil,
                                      frame: .plot(.settled(PlotPoint.settled(history))))
                    }
                }
                .frame(width: 324, height: S.plotHeight)
            }
            .environment(\.swiftalLiveHost, metal)
        }
    }

    static func run() async throws {
        _ = PanelFonts.shared
        var sample = try PanelFixtures.cyberpsychosisScreen()
        func frame(_ i: Int, metal: Bool) -> Frame {
            let scene = SwiftalMacSchematic(layout: MacAnatomyLayout(sample.hardware.formFactor),
                readings: CutawayReadings(sample, strain: SystemStrain(sample.sample), options: .init()),
                selection: .cpu, options: .init(), phase: Double(i % 15) / 15)
            return Frame(scene: scene, history: sample.cpuHistory, metal: metal)
        }
        func container(_ metal: Bool) -> NSHostingView<Frame> {
            let view = NSHostingView(rootView: frame(0, metal: metal))
            view.sizingOptions = []
            view.frame.size = CGSize(width: 324, height: MacAnatomyLayout.stageHeight + S.plotHeight)
            view.layoutSubtreeIfNeeded()
            return view
        }
        func surfaces(_ view: NSView) -> [SwiftalHostView] {
            if let host = view as? SwiftalHostView { return [host] }
            return view.subviews.flatMap { surfaces($0) }
        }
        let live = container(true), baseline = container(false)
        let hosts = surfaces(live)
        guard hosts.count == 2, let chart = hosts.first(where: { $0.bounds.height == S.plotHeight }) else {
            throw Failure.missingSurface
        }
        for host in hosts {
            host.engine.setViewport(host.engine.viewport, scale: 2)
            await host.engine.waitUntilIdle()
        }
        guard let stage = hosts.first(where: { $0 !== chart }) else { throw Failure.missingSurface }
        let chartPasses = chart.engine.layoutPassCount
        let stagePasses = stage.engine.layoutPassCount
        var main = 0.0, layout = 0.0, encode = 0.0, gpu = 0.0, canvas = 0.0, elapsed = 0.0
        let count = 60
        for i in 1...(count + 8) {
            sample.revision = UInt64(i)
            if sample.cpuHistory.count >= AppModel.sparklineLength { sample.cpuHistory.removeFirst() }
            sample.cpuHistory.append(CPUPoint(id: UInt64(100 + i), value: Double(i * 13 % 100)))
            let next = frame(i, metal: true), legacy = frame(i, metal: false)
            let start = CACurrentMediaTime()
            live.rootView = next
            live.layoutSubtreeIfNeeded()
            let submitted = CACurrentMediaTime()
            for host in hosts {
                await host.engine.waitUntilIdle()
                guard let scene = host.engine.latestScene, scene.scale == 2 else { throw Failure.invalidUpdate }
                let metrics = try host.metalView.renderer.measureSubmittedFrame()
                guard metrics.primitiveCount > 0 else { throw Failure.emptyFrame }
                if i > 8 {
                    if host !== chart { layout += scene.layoutDurationUs / 1000 }
                    encode += metrics.cpuEncodeMS
                    gpu += metrics.gpuMS
                }
            }
            let end = CACurrentMediaTime()
            guard chart.engine.layoutPassCount == chartPasses, stage.engine.layoutPassCount == stagePasses + i,
                  surfaces(live) == hosts else { throw Failure.invalidUpdate }
            let begin = CACurrentMediaTime()
            try autoreleasepool {
                baseline.rootView = legacy
                baseline.layoutSubtreeIfNeeded()
                let renderer = ImageRenderer(content: baseline.rootView)
                renderer.scale = 2
                guard let image = renderer.cgImage, image.width == 648, image.height == 488 else { throw Failure.emptyFrame }
            }
            if i > 8 {
                canvas += (CACurrentMediaTime() - begin) * 1000
                main += (submitted - start) * 1000
                elapsed += (end - start) * 1000
            }
        }
        func mean(_ total: Double) -> String {
            String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), total / Double(count))
        }
        print("| Panel widgets | Frames | Main ms/frame | BG layout ms/frame | Encode ms/frame | GPU ms/frame | Wall ms/frame | Chart layout passes |")
        print("|---|---:|---:|---:|---:|---:|---:|---:|")
        print("| Swiftal | \(count) | \(mean(main)) | \(mean(layout)) | \(mean(encode)) | \(mean(gpu)) | \(mean(elapsed)) | \(chart.engine.layoutPassCount - chartPasses) |")
        print("| SwiftUI Canvas | \(count) | \(mean(canvas)) | — | — | — | \(mean(canvas)) | — |")
    }
}
