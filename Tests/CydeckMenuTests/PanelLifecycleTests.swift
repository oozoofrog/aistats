import Swiftal
import AppKit
import Combine
import os
import CydeckCore
import Testing
@testable import CydeckMenu

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor
private func waitUntil(seconds: Double = 3, sourceLocation: SourceLocation = #_sourceLocation,
                       _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while !condition(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(condition(), sourceLocation: sourceLocation)
}

@Test(KoreanUI()) @MainActor func firstExposureAppliesRegistrationResultsToHostRows() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let environment = RegistrationEnvironment(home: directory, variables: [:], cliSearchPaths: [], appSearchPaths: [])
    let registrar = AgentRegistrar(binaryPath: "/fixtures/cydeck", environment: environment)
    let complete = DispatchSemaphore(value: 0)
    let operations = AppModel.RegistrationOperations(status: {
        _ = complete.wait(timeout: .now() + 3)
        return registrar.status($0)
    }, perform: { _, target in registrar.uninstall(target) })
    let model = AppModel(directory: directory, registration: operations)
    let host = PanelHost(id: "window", model: model, theme: Theme()) { _, _ in }
    host.open(on: nil)
    host.attachExposedContent()
    defer { host.close() }
    let checking = try #require(host.appliedData)
    #expect(checking.agentRows.count == 5)
    #expect(checking.agentRows.values.allSatisfy { $0.registration.operation == "확인 중…" })

    for _ in AgentTarget.allCases { complete.signal() }
    try await waitUntil { host.appliedData?.agentRows.values.allSatisfy { $0.registration.state != nil } == true }
    let applied = try #require(host.appliedData)
    #expect(applied.screen.revision > checking.screen.revision)
    for target in AgentTarget.allCases {
        #expect(applied.agentRows[target] != checking.agentRows[target])
        #expect(applied.agentRows[target]?.registration.state == .agentNotFound)
        #expect(applied.agentRows[target]?.registration.busy == false)
    }

    host.close()
    var closedUpdates = 0
    let subscription = model.screenUpdates.sink { _ in closedUpdates += 1 }
    defer { subscription.cancel() }
    model.refreshRegistrations()
    for _ in AgentTarget.allCases { complete.signal() }
    try await waitUntil { model.screen.registrations.values.allSatisfy { !$0.busy } }
    #expect(closedUpdates == 0)
    #expect(host.appliedData == nil)
}

@Test func lastExposureRejectsScanPausedImmediatelyBeforeEnumeration() async {
    let gate = ProcessGeneration()
    let reachedEntry = DispatchSemaphore(value: 0)
    let resumeScan = DispatchSemaphore(value: 0)
    _ = gate.setExposed("window", true)
    let queued = gate.ticket()
    let result = await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            var enumerations = 0
            let sample = SystemSampler().sample { _ in
                reachedEntry.signal()
                _ = resumeScan.wait(timeout: .now() + 3)
                return gate.enumerate(queued) {
                    enumerations += 1
                    return []
                }
            }
            continuation.resume(returning: (enumerations, sample.topProcesses))
        }
        #expect(reachedEntry.wait(timeout: .now() + 3) == .success)
        #expect(gate.setExposed("window", false) == .last)
        #expect(gate.setExposed("window", true) == .first)
        resumeScan.signal()
    }
    #expect(result.0 == 0)
    #expect(result.1 == nil)
    #expect(gate.enumerate(gate.ticket()) { [42] } == [42])
}

@Test @MainActor func lastHostCloseRevokesQueuedScanBeforeCloseTraceAndStateChange() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let environment = RegistrationEnvironment(home: directory, variables: [:], cliSearchPaths: [], appSearchPaths: [])
    let registrar = AgentRegistrar(binaryPath: "/fixtures/cydeck", environment: environment)
    let gate = ProcessGeneration()
    let model = AppModel(directory: directory, registration: .init(registrar), processGate: gate)
    let reachedEntry = DispatchSemaphore(value: 0)
    let resumeScan = DispatchSemaphore(value: 0)
    let scanFinished = DispatchSemaphore(value: 0)
    let enumerated = OSAllocatedUnfairLock(initialState: false)
    weak var closingHost: PanelHost?
    var closeTraces = 0
    let host = PanelHost(id: "window", model: model, theme: Theme(),
                         traceClose: { _ in
                             closeTraces += 1
                             #expect(closingHost?.shown == true)
                             resumeScan.signal()
                             #expect(scanFinished.wait(timeout: .now() + 3) == .success)
                             #expect(!enumerated.withLock { $0 })
                         }) { _, _ in }
    closingHost = host
    host.open(on: nil)
    host.attachExposedContent()
    let queued = try #require(gate.ticket())
    DispatchQueue.global().async {
        _ = SystemSampler().sample { _ in
            reachedEntry.signal()
            _ = resumeScan.wait(timeout: .now() + 3)
            return gate.enumerate(queued) {
                enumerated.withLock { $0 = true }
                return []
            }
        }
        scanFinished.signal()
    }
    #expect(reachedEntry.wait(timeout: .now() + 3) == .success)
    host.close()
    #expect(closeTraces == 1)
    #expect(!host.shown)
    #expect(!host.isExposed)
}

@Test @MainActor func confirmedReplacementWaitsForRecheckAndKeepsTheCapturedFingerprint() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let support = directory.appendingPathComponent("Library/Application Support/Claude")
    let apps = directory.appendingPathComponent("Applications")
    let config = support.appendingPathComponent("claude_desktop_config.json")
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: apps.appendingPathComponent("Claude.app"), withIntermediateDirectories: true)
    try #"{"mcpServers":{"cydeck":{"command":"/foreign","args":[]}}}"#
        .write(to: config, atomically: true, encoding: .utf8)
    let environment = RegistrationEnvironment(home: directory, variables: [:], cliSearchPaths: [], appSearchPaths: [apps.path])
    let registrar = AgentRegistrar(binaryPath: "/fixtures/cydeck", environment: environment)
    let real = AppModel.RegistrationOperations(registrar)
    let canCheck = DispatchSemaphore(value: 0)
    let calls = OSAllocatedUnfairLock(initialState: [AppModel.Action]())
    let target = AgentTarget.claudeDesktop
    let operations = AppModel.RegistrationOperations(status: {
        if $0 == target { _ = canCheck.wait(timeout: .now() + 3) }
        return real.status($0)
    }, perform: { action, target in
        calls.withLock { $0.append(action) }
        return real.perform(action, target)
    })
    let model = AppModel(directory: directory, registration: operations)

    model.setExposed("window", exposed: true)
    canCheck.signal()
    try await waitUntil { model.screen.registrations[target]?.busy == false }
    let consent = try #require(ReplacementConsent(target: target, row: model.screen.registrations[target]))
    model.setExposed("window", exposed: false)
    model.setExposed("window", exposed: true)
    #expect(model.screen.registrations[target]?.busy == true)

    let otherEntry = #"{"mcpServers":{"cydeck":{"command":"/different","args":[]}}}"#
    try otherEntry.write(to: config, atomically: true, encoding: .utf8)
    let replace = AppModel.Action.replace(fingerprint: consent.fingerprint)
    model.perform(replace, target)
    model.perform(replace, target)
    #expect(calls.withLock { $0.isEmpty })

    canCheck.signal()
    try await waitUntil { model.screen.registrations[target]?.resultID == 1 }
    #expect(calls.withLock { $0 } == [replace])
    #expect(model.screen.registrations[target]?.messageIsError == true)
    #expect(try String(contentsOf: config, encoding: .utf8) == otherEntry)
}

@Test @MainActor func displayOptionsNotificationRunsInModalPanelMode() {
    let center = NotificationCenter()
    var deliveredIn: RunLoop.Mode?
    let observer = DisplayOptions.observeChanges(in: center) {
        deliveredIn = RunLoop.current.currentMode
        CFRunLoopStop(CFRunLoopGetMain())
    }
    defer { observer.cancel() }
    let timer = Timer(timeInterval: 1, repeats: false) { _ in }
    RunLoop.main.add(timer, forMode: .modalPanel)
    defer { timer.invalidate() }
    center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    _ = RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(1))
    #expect(deliveredIn == .modalPanel)
}

@Test @MainActor func closeDoesNotPublishToOldFrameCells() throws {
    let motion = HostMotion(host: "window", clock: AnimationClock(time: { 10 }))
    let first = Exposure()
    motion.opened()
    motion.expose(first, data: PanelData(try PanelFixtures.screen(warning: true)))
    let oldGrid = try #require(motion.cells[.grid])
    let oldBoot = try #require(motion.cells[.boot])
    var deliveries = 0
    let subscriptions = [oldGrid, oldBoot].map { cell in
        cell.$frame.dropFirst().sink { _ in deliveries += 1 }
    }
    defer { subscriptions.forEach { $0.cancel() } }

    first.invalidate()
    motion.pause(closing: true)
    motion.expose(Exposure(), data: PanelData(ScreenSnapshot()))
    #expect(motion.cells[.grid] !== oldGrid)
    #expect(motion.cells[.boot] !== oldBoot)
    #expect(deliveries == 0)
    motion.pause(closing: true)
}

@Test @MainActor func chartUsesNewExposureSeedUntilItsFirstDraw() throws {
    let motion = HostMotion(host: "window", clock: AnimationClock(time: { 10 }))
    var screen = ScreenSnapshot(cpuHistory: [.init(id: 1, value: 10)])
    let first = Exposure()
    motion.expose(first, data: PanelData(screen))
    let old = try #require(motion.cells[.chartChange])
    old.recordDraw(old.frame)
    first.invalidate()
    motion.pause(closing: true)

    screen.cpuHistory.append(.init(id: 2, value: 30))
    motion.expose(Exposure(), data: PanelData(screen))
    screen.cpuHistory.append(.init(id: 3, value: 60))
    motion.update(PanelData(screen))
    motion.tick(10)
    let current = try #require(motion.cells[.chartChange])
    guard case .plot(let points) = current.frame else { Issue.record("Missing chart frame"); return }
    #expect(points.map(\.alpha) == [1, 1, 0])
    #expect(points.map(\.slot) == [58, 59, 59])
    motion.pause(closing: true)
}

@Test @MainActor func nativeHostsRetireAndRecreateTheirOwnSurface() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(directory: directory)
    let popup = PanelHost(id: "popover", model: model, theme: Theme(), confirm: { _, _ in })
    let standalone = PanelHost(id: "window", model: model, theme: Theme(), confirm: { _, _ in })
    let popover = NSPopover()
    popover.contentViewController = popup.controller
    let window = NSWindow(contentViewController: standalone.controller)
    standalone.window = window
    for host in [popup, standalone] {
        host.open(on: nil)
        host.attachExposedContent()
    }
    defer { popup.close(); standalone.close() }
    let a = try #require(popup.swiftalHostView)
    let b = try #require(standalone.swiftalHostView)
    #expect(a !== b && a.metalView.renderer.context === b.metalView.renderer.context)
    #expect(window.contentView === standalone.controller.view)
    #expect(popover.contentViewController?.view.subviews.first === a)
    popup.setApplicationHidden(true)
    #expect(a.animationSuspended && !b.animationSuspended)
    standalone.setMinimizing(true)
    #expect(b.animationSuspended && standalone.appliedData == nil)
    #expect(popup.swiftalHostView == nil && standalone.swiftalHostView == nil)
    #expect(a.superview == nil && b.superview == nil)
    popup.setApplicationHidden(false)
    standalone.setMinimizing(false)
    for host in [popup, standalone] { host.attachExposedContent() }
    let c = try #require(popup.swiftalHostView)
    let d = try #require(standalone.swiftalHostView)
    #expect(c !== a && d !== b)
    #expect(!c.animationSuspended && !d.animationSuspended)
    popup.close()
    #expect(c.animationSuspended && !d.animationSuspended)
}

@Test @MainActor func registrationFocusRestoresOnlyForCurrentPresentation() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(directory: directory)
    let panel = PanelHost(id: "window", model: model, theme: Theme(), confirm: { _, _ in })
    panel.open(on: nil)
    let original = panel.presentation
    panel.close()
    panel.open(on: nil)
    panel.attachExposedContent()
    defer { panel.close() }
    let host = try #require(panel.swiftalHostView)
    panel.selectStratum(.agents, animated: false)
    await host.engine.waitUntilIdle()
    panel.restoreFocus(.agent(.codex), presentation: original)
    #expect(panel.appliedFocusRequest == nil)
    panel.restoreFocus(.agent(.codex), presentation: panel.presentation)
    try await waitUntil { host.focusedID == PanelFocus.restored(.agent(.codex), in: model.screen)?.id }
    let scene = try #require(host.engine.latestScene)
    let node = try #require(scene.accessibilityNodes.first { $0.focusID == host.focusedID })
    #expect(node.frame.minY - host.scrollOffsetY >= scene.scrollViewport.minY)
    #expect(node.frame.maxY - host.scrollOffsetY <= scene.scrollViewport.maxY)
}

@Test @MainActor func exposedHostStreamsHistoryAndRestoresConfirmationFocus() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var screen = try PanelFixtures.processScreen()
    let sample = try #require(screen.sample)
    let environment = RegistrationEnvironment(home: directory, variables: [:], cliSearchPaths: [], appSearchPaths: [])
    let registrar = AgentRegistrar(binaryPath: "/fixtures/cydeck", environment: environment)
    let model = AppModel(directory: directory, registration: .init(registrar),
                         lanes: .init(fast: { sample }, processes: { _ in .init() }))
    var confirmed: AgentTarget?
    let panel = PanelHost(id: "popover", model: model, theme: Theme(),
                          confirm: { host, target in
                              confirmed = target
                              host.restoreFocus(.agent(target), presentation: host.presentation)
                          })
    // Feed only the two chart snapshots under measurement. The live sampling lanes
    // can independently publish registration, login and process changes.
    let source = CurrentValueSubject<ScreenSnapshot, Never>(screen)
    panel.open(on: nil)
    panel.crt.snapOpen()
    panel.attachExposedContent(from: source.eraseToAnyPublisher())
    defer { panel.close() }
    let host = try #require(panel.swiftalHostView)
    await host.engine.waitUntilIdle()
    let passes = host.engine.layoutPassCount
    let scene = try #require(host.engine.latestScene)
    let slot = try #require(scene.primitives.first { $0.kind == .sparklineSlot })
    func pixels() throws -> Data {
        let image = try host.metalView.renderer.renderOffscreen(scene: scene, animationClock: 1)
        return try #require(image.dataProvider?.data) as Data
    }
    let original = try pixels()
    let before = SwiftalPanelState(data: PanelData(screen), size: panel.size)
    screen.revision += 1
    screen.cpuHistory = screen.gpuHistory
    #expect(SwiftalPanelState(data: PanelData(screen), size: panel.size) == before)
    source.send(screen)
    await host.engine.waitUntilIdle()
    #expect(host.engine.layoutPassCount == passes)
    #expect(host.engine.latestScene?.primitives.first { $0.kind == .sparklineSlot }?.streamID == slot.streamID)
    #expect(try pixels() != original)

    panel.selectStratum(.agents, animated: false)
    await host.engine.waitUntilIdle()
    let replace = PanelFocus.action(.claudeDesktop, L10n.text("agent.replace")).id
    host.setFocus(id: replace)
    #expect(host.engine.activateFocus())
    host.setFocus(id: nil)
    try await waitUntil { confirmed == .claudeDesktop && host.focusedID == replace }
    screen.registrations[.claudeDesktop]?.operation = L10n.text("agent.replacing")
    source.send(screen)
    panel.restoreFocus(.agent(.claudeDesktop), presentation: panel.presentation)
    try await waitUntil { host.focusedID == PanelFocus.row(.claudeDesktop).id }
    panel.selectStratum(.processes, animated: false)
    await host.engine.waitUntilIdle()
    host.setFocus(id: "process.tab.orphan")
    try #require(host.engine.activateFocus())
    // The tab action restores its focus asynchronously after layout.
    host.setFocus(id: nil)
    try await waitUntil { host.focusedID == "process.tab.orphan" }
    let orphan = try #require(screen.orphans?.processes.last)
    try await waitUntil { host.engine.latestScene?.accessibilityNodes.contains { $0.focusID == orphan.terminationFocusID } == true }
    panel.restoreFocus(.orphan(orphan.pid, orphan.startToken), presentation: panel.presentation)
    try await waitUntil { host.focusedID == orphan.terminationFocusID }
}

@MainActor
func waitForPurge(_ view: SwiftalHostView, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    try await waitUntil(sourceLocation: sourceLocation) {
        let snapshot = view.resourceSnapshot()
        return snapshot.intermediateTextureBytes == 0 && snapshot.geometryBufferBytes == 0
            && snapshot.glyphBufferBytes == 0 && snapshot.streamBufferBytes == 0
    }
}

@MainActor
struct PanelLifecycleTests {
    @Test func rapidReopenRestoresSelectionAndScrollWhileOldRendererDrains() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(directory: directory)
        let panel = PanelHost(id: "window", model: model, theme: Theme(), confirm: { _, _ in })
        let source = CurrentValueSubject<ScreenSnapshot, Never>(try PanelFixtures.processScreen())
        func open() throws -> SwiftalHostView {
            panel.open(on: nil)
            panel.crt.snapOpen()
            panel.attachExposedContent(from: source.eraseToAnyPublisher())
            return try #require(panel.swiftalHostView)
        }
        let old = try open()
        defer { panel.close() }
        await old.engine.waitUntilIdle()
        old.setFocus(id: "metric.gpu")
        try #require(old.engine.activateFocus())
        func selected(_ view: SwiftalHostView) -> Bool {
            view.engine.latestScene?.accessibilityNodes.contains { $0.identifier == "metric.gpu" && $0.isSelected } == true
        }
        try await waitUntil { selected(old) }
        // Scroll memory is per stratum: scroll `Z1 PROC` (the TRACE tree overflows), keep `Z0` at its top.
        let token = try #require(source.value.tree?.nodes[4821]?.startToken)
        panel.traceProcess(4821, token: token, metric: nil)
        try await waitUntil { old.engine.latestScene?.scrollRegions.first?.id == PanelStratum.processes.scrollRegion }
        // L1 focuses the revealed TRACE row (which may scroll); scroll only after that settles.
        try await waitUntil { old.focusedID?.hasPrefix("process.tree.") == true }
        try #require(old.scrollOverflow > 80)
        old.setScrollOffsetY(80)
        let offset = old.scrollOffsetY
        try #require(offset > 0)
        let scene = try #require(old.engine.latestScene)
        _ = try old.metalView.renderer.renderOffscreen(scene: scene, screenEffect: .cyberpunkCRT())
        let live = old.resourceSnapshot()
        try #require(live.intermediateTextureBytes > 0 && live.geometryBufferBytes > 0 && live.glyphBufferBytes > 0)
        panel.close()
        #expect(panel.swiftalHostView == nil && panel.appliedData == nil && old.superview == nil)
        let current = try open()
        try await waitForPurge(old)
        try await waitUntil { panel.stratum == .processes && current.scrollOffsetY == offset }
        #expect(current !== old && panel.swiftalHostView === current && panel.isExposed)
        // Back on Z0 the selection survived and Z1's offset never leaked onto it.
        panel.selectStratum(.system)
        try await waitUntil { selected(current) }
        #expect(current.scrollOffsetY == 0)
        #expect(panel.scrollOffset(for: .processes) == offset)
    }

    @Test func hundredCyclesReturnSharedResourcesToBaseline() async throws {
        try await SharedGPUBaseline.exclusive { try await hundredCycles() }
    }

    private func hundredCycles() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sample = try #require(PanelFixtures.screen().sample)
        let model = AppModel(directory: directory, lanes: .init(fast: { sample }, processes: { _ in .init() }))
        let panel = PanelHost(id: "cycles", model: model, theme: Theme(), confirm: { _, _ in })
        defer { panel.close() }
        var screen = try PanelFixtures.processScreen()
        let source = CurrentValueSubject<ScreenSnapshot, Never>(screen)
        let context = try SwiftalMetalContext.shared()
        // Other Swift Testing suites may also be rendering into this singleton.
        try await waitUntil(seconds: 15) {
            let snapshot = context.resourceSnapshot()
            return snapshot.activeRendererCount == 0 && snapshot.atlasBytes == 0
        }
        let baseline = context.resourceSnapshot()
        var peak = 0
        for _ in 0..<100 {
            weak var retired: SwiftalHostView?
            try autoreleasepool {
                panel.open(on: nil)
                panel.crt.snapOpen()
                panel.attachExposedContent(from: source.eraseToAnyPublisher())
                let host = try #require(panel.swiftalHostView)
                retired = host
                screen.crtEffectEnabled.toggle()
                source.send(screen)
                #expect(panel.appliedData?.screen.crtEffectEnabled == screen.crtEffectEnabled)
                let scene = host.engine.buildSceneSync()
                _ = try host.metalView.renderer.renderOffscreen(scene: scene,
                    screenEffect: screen.crtEffectEnabled ? .cyberpunkCRT() : .off)
                let live = host.resourceSnapshot()
                try #require(live.geometryBufferBytes > 0 && live.glyphBufferBytes > 0)
                // 2.5D panel: depth is memoryless and there are zero `Mesh3D`s, so neither allocates system memory.
                #expect(scene.meshes3D.isEmpty && live.depthTextureBytes == 0)
                // Swiftal 0.9.0 Liquid Glass allocates backdrop/intermediate textures while live (with or without CRT),
                // and releases 100% of them back to 0 B on `panel.close()`.
                #expect(live.intermediateTextureBytes > 0)
                peak = max(peak, live.geometryBufferBytes + live.glyphBufferBytes + live.streamBufferBytes
                    + live.intermediateTextureBytes + live.atlasBytes)
                panel.close()
                #expect(panel.swiftalHostView == nil && panel.appliedData == nil)
            }
            try await waitUntil { retired == nil && context.resourceSnapshot() == baseline }
        }
        let settled = context.resourceSnapshot()
        #expect(settled.depthTextureBytes == 0 && settled.meshBufferBytes == 0 && settled.atlasBytes == 0)
        print("100 panel cycles, peak recreatable bytes \(peak), each close returned to \(baseline); depth "
              + "\(settled.depthTextureBytes) B, mesh \(settled.meshBufferBytes) B, atlas \(settled.atlasBytes) B")
    }

    @Test func deckPanelIsBezellessNonactivatingDraggableAndClosable() async throws {
        final class CloseSpy: NSObject, NSWindowDelegate {
            var closeRequests = 0
            func windowShouldClose(_ sender: NSWindow) -> Bool {
                closeRequests += 1
                return false
            }
        }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(directory: directory)
        let standalone = PanelHost(id: "window", model: model, theme: Theme(options: .init(reduceMotion: true)),
                                   standalone: true, confirm: { _, _ in })
        let popup = PanelHost(id: "popover", model: model, theme: Theme(options: .init(reduceMotion: true)),
                              confirm: { _, _ in })
        let window = CydeckDeckPanel()
        window.contentViewController = standalone.controller
        window.setContentSize(standalone.size)
        let spy = CloseSpy()
        window.delegate = spy
        standalone.window = window
        #expect(!window.styleMask.contains(.titled))
        #expect(window.styleMask == [.borderless, .nonactivatingPanel])
        // Key only once the deck is more than half open (Spotlight-style: never activates the app).
        #expect(!window.canBecomeKey && !window.canBecomeMain)
        window.expansion = 0.5
        #expect(!window.canBecomeKey)
        window.expansion = 1
        #expect(window.canBecomeKey && !window.canBecomeMain)
        #expect(!window.isOpaque && window.backgroundColor == .clear && window.hasShadow)
        #expect(window.isMovableByWindowBackground)
        #expect(window.frame.size == standalone.size)

        standalone.open(on: nil)
        standalone.attachExposedContent()
        popup.open(on: nil)
        popup.attachExposedContent()
        defer { standalone.close(); popup.close() }

        let host = try #require(standalone.swiftalHostView)
        let popHost = try #require(popup.swiftalHostView)
        #expect(host.allowsWindowDrag && host.acceptsFirstMouseClick)
        #expect(host.layer?.cornerRadius == CydeckDeckPanel.cornerRadius && host.layer?.masksToBounds == true)
        #expect(!popHost.allowsWindowDrag && popHost.onEscape == nil)

        await host.engine.waitUntilIdle()
        await popHost.engine.waitUntilIdle()
        let closeNode = host.engine.latestScene?.accessibilityNodes.first { $0.identifier == "panel.close" }
        #expect(closeNode?.role == .button)
        #expect(popHost.engine.latestScene?.accessibilityNodes.contains { $0.identifier == "panel.close" } == false)

        host.setFocus(id: "panel.close")
        #expect(host.engine.activateFocus())
        try await waitUntil { spy.closeRequests == 1 }

        host.onEscape?()
        #expect(spy.closeRequests == 2)

        let cmdW = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: "w", charactersIgnoringModifiers: "w",
                                                 isARepeat: false, keyCode: 13))
        #expect(window.performKeyEquivalent(with: cmdW))
        #expect(spy.closeRequests == 3)

        // Bezelless menu-bar popup host: rounded/transparent/Esc-closable, no window drag or standalone close button.
        let starSuite = "cydeck.tests.star.\(UUID().uuidString)"
        let starDefaults = try #require(UserDefaults(suiteName: starSuite))
        defer { starDefaults.removePersistentDomain(forName: starSuite) }
        var openedURLs: [URL] = []
        let menuPopup = PanelHost(id: "popover", model: model, theme: Theme(options: .init(reduceMotion: true)),
                                  bezelless: true, openURL: { openedURLs.append($0) },
                                  starRepository: { completion in completion(.fallbackToBrowser) },
                                  starDefaults: starDefaults, confirm: { _, _ in })
        let menuWindow = CydeckDeckPanel()
        menuWindow.contentViewController = menuPopup.controller
        menuWindow.setContentSize(menuPopup.size)
        menuWindow.expansion = 1
        menuWindow.isMovableByWindowBackground = false
        let menuSpy = CloseSpy()
        menuWindow.delegate = menuSpy
        menuPopup.window = menuWindow
        menuPopup.open(on: nil)
        menuPopup.attachExposedContent()
        defer { menuPopup.close() }
        let menuHost = try #require(menuPopup.swiftalHostView)
        await menuHost.engine.waitUntilIdle()
        #expect(!menuHost.allowsWindowDrag && menuHost.acceptsFirstMouseClick)
        #expect(menuHost.layer?.cornerRadius == CydeckDeckPanel.cornerRadius && menuHost.layer?.masksToBounds == true)
        #expect(menuHost.engine.latestScene?.clearColor == .clear)
        #expect(menuHost.engine.latestScene?.accessibilityNodes.contains { $0.identifier == "panel.close" } == false)
        let starNode = try #require(menuHost.engine.latestScene?.accessibilityNodes.first { $0.identifier == PanelFocus.starGitHub.id })
        #expect(starNode.role == .button)
        menuHost.setFocus(id: PanelFocus.starGitHub.id)
        #expect(menuHost.engine.activateFocus())
        try await waitUntil { openedURLs == [PanelHost.gitHubRepositoryURL] }
        menuHost.onEscape?()
        #expect(menuSpy.closeRequests == 1)

        // Menu-bar dropdown origin centers beneath the status item and clamps inside screen bounds.
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let size = CGSize(width: 380, height: 600)
        let centerButton = CGRect(x: 700, y: 875, width: 40, height: 25)
        let centerOrigin = OverlayPanelPlacement.menuBarOrigin(for: size, under: centerButton, visibleFrame: screen)
        #expect(centerOrigin.x == 530 && centerOrigin.y == 875 - 6 - 600)
        let rightButton = CGRect(x: 1390, y: 875, width: 40, height: 25)
        let rightOrigin = OverlayPanelPlacement.menuBarOrigin(for: size, under: rightButton, visibleFrame: screen)
        #expect(rightOrigin.x == 1440 - 380 - 6 && rightOrigin.y == 875 - 6 - 600)
    }

    @Test func gitHubStarServiceCallsGhPutEndpointAndFallsBackOnError() {
        nonisolated(unsafe) var capturedCLI: String?
        nonisolated(unsafe) var capturedArgs: [String] = []
        let ok = GitHubStarService(findCLI: { "/opt/homebrew/bin/gh" }, runCLI: { cli, args, _ in
            capturedCLI = cli
            capturedArgs = args
            return 0
        })
        #expect(ok.starSync() == .starredViaAPI)
        #expect(capturedCLI == "/opt/homebrew/bin/gh")
        #expect(capturedArgs == ["api", "-X", "PUT", "/user/starred/oozoofrog/cydeck"])

        let unauthenticated = GitHubStarService(findCLI: { "/opt/homebrew/bin/gh" }, runCLI: { _, _, _ in 1 })
        #expect(unauthenticated.starSync() == .fallbackToBrowser)

        let missing = GitHubStarService(findCLI: { nil }, runCLI: { _, _, _ in 0 })
        #expect(missing.starSync() == .fallbackToBrowser)
    }

    @Test func gitHubStarButtonStarsViaAPIThenOpensRepoOnSecondClick() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "cydeck.tests.star.api.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = AppModel(directory: directory)
        var openedURLs: [URL] = []
        var starCalls = 0
        let panel = PanelHost(id: "window", model: model, theme: Theme(options: .init(reduceMotion: true)),
                              standalone: true, openURL: { openedURLs.append($0) },
                              starRepository: { completion in
                                  starCalls += 1
                                  Task { @MainActor in completion(.starredViaAPI) }
                              },
                              starDefaults: defaults, confirm: { _, _ in })
        panel.open(on: nil)
        panel.attachExposedContent()
        defer { panel.close() }

        let host = try #require(panel.swiftalHostView)
        await host.engine.waitUntilIdle()
        #expect(panel.gitHubStarState == .idle)

        host.setFocus(id: PanelFocus.starGitHub.id)
        #expect(host.engine.activateFocus())
        try await waitUntil { panel.gitHubStarState == .starred }
        #expect(starCalls == 1)
        #expect(openedURLs.isEmpty)
        #expect(defaults.bool(forKey: GitHubStarService.starredDefaultsKey))

        await host.engine.waitUntilIdle()
        let starredText = host.engine.latestScene?.textRuns.map(\.text) ?? []
        #expect(starredText.contains(L10n.text("action.starred")))

        // Clicking again after starring opens the repository page directly.
        host.setFocus(id: PanelFocus.starGitHub.id)
        #expect(host.engine.activateFocus())
        try await waitUntil { openedURLs == [PanelHost.gitHubRepositoryURL] }
        #expect(starCalls == 1)
    }
}
