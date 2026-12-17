import AppKit
import Combine
import UserNotifications
import CydeckCore
import Swiftal

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let model = AppModel()
    private let updates = SoftwareUpdate(storage: .live())
    private let storage = StorageScheduler.live()
    private let lineage = LineageController.live()
    private var closedPanelRecording = UserDefaults.standard.bool(forKey: Lineage.closedPanelKey)
    private var theme = Theme(options: .current)
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var statusPresentation: StatusPresentation?
    private var statusReadingsWritten: TimeInterval?
    private var dialog: ConfirmationDialog?
    private weak var statusMenu: NSMenu?
    private var observers = Set<AnyCancellable>()
    private var appearanceObservation: NSKeyValueObservation?
    private var eventMonitor: Any?
    /// One window, one host, one view: the compact HUD and the Main Panel are states of the same deck.
    private lazy var deck = DeckHost(model: model, theme: theme, panel: makeHost("deck", standalone: true))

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
            button.setAccessibilityIdentifier("cydeck.statusItem")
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
        deck.statusItemFrame = { [weak self] in self?.statusItemFrame }
        deck.onUpdateTakeover = { [weak self] in
            self?.statusMenu?.cancelTracking()
            self?.dialog?.cancel()
        }
        deck.enableContinuity(.live())
        var restored = false
        updates.start(panel: deck.panel, anchor: { [weak self] in self?.statusItemFrame }, open: {
            deck.restore()
            restored = true
            openDeck()
        }, restore: { origin in
            let focus = deck.restoreUpdate(origin)
            restored = focus != nil
            return focus
        })
        if !restored { deck.restore() }

        DisplayOptions.observeChanges { [weak self] in self?.updateSettings() }
            .store(in: &observers)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in Task { @MainActor in await self?.updates.didWake() } }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self, self.deck.panel.isExposed else { return }
                self.model.refreshLaunchAtLogin()
            }
            .store(in: &observers)
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            if let self, event.window === self.deck.window { self.deck.panel.interact() }
            return event
        }
        if ProcessInfo.processInfo.environment["CYDECK_OPEN_WINDOW"] == "1" { openDeck() }
    }

    private func makeHost(_ id: String, standalone: Bool = false, bezelless: Bool = false) -> PanelHost {
        PanelHost(id: id, model: model, theme: theme, standalone: standalone, bezelless: bezelless,
                  confirm: { [weak self] in self?.confirmReplace(from: $0, target: $1) },
                  terminate: { [weak self] in self?.confirmTermination(from: $0, row: $1) })
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        updates.shouldTerminate(sender)
    }

    func applicationWillTerminate(_ notification: Notification) {
        deck.flushMotion()
        lineage.shutdown()
    }

    private func updateSettings() {
        let next = DisplayOptions.current
        guard theme.options != next else { return }
        theme = Theme(options: next)
        deck.settings(theme)
        dialog?.settings(theme)
        updateButton()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openDeck()
        return false
    }

    private var statusItemFrame: CGRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    /// Menu "Open", app reopen and `CYDECK_OPEN_WINDOW`: the HUD expands in place, or (HUD off) the deck opens
    /// under the status item.
    private func openDeck() {
        guard !updates.updateOwnsInput else { return }
        guard dialog == nil else { return }
        deck.open(statusItemFrame: statusItemFrame, screen: statusItem.button?.window?.screen)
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
        guard !updates.updateOwnsInput else { return }
        guard let event = NSApp.currentEvent,
              event.type == .rightMouseUp || (event.type == .leftMouseUp && event.modifierFlags.contains(.control)) else {
            toggleDeck()
            return
        }
        guard dialog == nil, let button = statusItem.button else { return }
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
        menu.addItem(withTitle: L10n.text("menu.open"), action: #selector(openDeckFromMenu), keyEquivalent: "").target = self
        let automatic = menu.addItem(withTitle: L10n.text("update.autoCheck"), action: #selector(toggleUpdateChecks), keyEquivalent: "")
        automatic.target = self
        automatic.state = updates.automaticChecks ? .on : .off
        menu.addItem(withTitle: L10n.text("update.check"), action: #selector(checkForUpdates), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.text("action.starLabel"), action: #selector(openGitHubRepository), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.text("action.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        statusMenu = menu
        defer { statusMenu = nil }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 5), in: button)
    }

    @objc private func toggleUpdateChecks() {
        updates.automaticChecks.toggle()
        if updates.automaticChecks { Task { await updates.check() } }
    }

    @objc private func checkForUpdates() {
        Task { await updates.check(manual: true) }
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

    @objc private func toggleCRTEffects() {
        model.setCRTEffectEnabled(!model.crtEffectEnabled)
    }

    @objc private func toggleSoundEffects() {
        model.setSoundEnabled(!model.soundEnabled)
    }

    @objc private func openGitHubRepository() {
        CyberSoundPlayer.shared.play(.select)
        if UserDefaults.standard.bool(forKey: GitHubStarService.starredDefaultsKey) {
            NSWorkspace.shared.open(PanelHost.gitHubRepositoryURL)
            return
        }
        GitHubStarService.live.star { [weak self] outcome in
            switch outcome {
            case .starredViaAPI:
                UserDefaults.standard.set(true, forKey: GitHubStarService.starredDefaultsKey)
                CyberSoundPlayer.shared.play(.success)
                self?.deck.panel.syncGitHubStarState()
            case .fallbackToBrowser:
                NSWorkspace.shared.open(PanelHost.gitHubRepositoryURL)
            }
        }
    }

    /// Status item click. HUD on: compact ↔ expanded in place. HUD off: open under the status item ↔ hidden.
    @objc private func toggleDeck() {
        guard !updates.updateOwnsInput else { return }
        guard dialog == nil else { return }
        updates.hideAlert()
        deck.toggle(statusItemFrame: statusItemFrame, screen: statusItem.button?.window?.screen)
    }

    @objc private func openDeckFromMenu() { openDeck() }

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
        guard !updates.updateOwnsInput, dialog == nil, host.isExposed, !host.isClosingCRT else { return }
        let modal = ConfirmationDialog(consent.dialog, theme: theme, screen: host.window?.screen)
        let presentation = host.presentation
        dialog = modal
        deck.setModalSuspended(true)
        let confirmed = modal.run()
        dialog = nil
        deck.setModalSuspended(false)
        guard !updates.updateOwnsInput else { return }
        if confirmed { consent.confirm(model) }
        let focus = consent.focus
        DispatchQueue.main.async { [weak host] in
            guard let host, host.softwareUpdate?.ownsInput != true else { return }
            host.restoreFocus(focus, presentation: presentation)
        }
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
            FileHandle.standardError.write(Data("Usage: --render-fixtures DIRECTORY [--locale \(L10n.Language.allCases.map(\.rawValue).joined(separator: "|"))]\n".utf8))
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
    if arguments.dropFirst().first == "--render-unified" {
        guard arguments.count == 3 else {
            FileHandle.standardError.write(Data("Usage: --render-unified DIRECTORY\n".utf8))
            exit(2)
        }
        do {
            try PanelFixtures.renderUnifiedSnapshots(to: URL(fileURLWithPath: arguments[2], isDirectory: true))
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
    if arguments.dropFirst().first == "--render-demo" {
        let language = arguments.count == 5 && arguments[3] == "--locale"
            ? (L10n.Language(rawValue: arguments[4]) ?? .en) : .en
        guard arguments.count == 3 || (arguments.count == 5 && arguments[3] == "--locale") else {
            FileHandle.standardError.write(Data("Usage: --render-demo DIRECTORY [--locale \(L10n.Language.allCases.map(\.rawValue).joined(separator: "|"))]\n".utf8))
            exit(2)
        }
        do {
            try PanelFixtures.renderDemoFrames(to: URL(fileURLWithPath: arguments[2], isDirectory: true), language: language)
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
    GPUMotionClock.usePersistentTimeline()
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
                                      showSettingsSheet: true)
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
