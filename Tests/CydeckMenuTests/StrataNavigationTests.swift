import AppKit
import Combine
import Swiftal
import Testing
@_spi(Fixtures) @testable import CydeckCore
@testable import CydeckMenu

/// Causal Z-strata: `Z0 SYS`, `Z1 PROC` and `Z2 AGT` plus the `CFG` sheet. Only the active body is mounted; causal
/// jumps (`L1`–`L4`) push a breadcrumb that `⌘[` pops; the HUD morph always starts and ends on `Z0`.
@MainActor
@Suite(.serialized) struct StrataNavigationTests {
    /// Fixed chrome that every stratum shares (header, Z-depth rail, footer). Warnings add no banner.
    private static let chrome = ["stratum.", "panel.settings", "panel.back", "panel.pin", "panel.close", "panel.header",
                                 "panel.githubStar", "panel.quit"]

    private enum Body: CaseIterable, CustomStringConvertible {
        case system, processes, agents, settings
        var stratum: PanelStratum {
            switch self {
            case .system, .settings: .system
            case .processes: .processes
            case .agents: .agents
            }
        }
        var prefixes: [String] { self == .settings ? PanelStratum.settingsFocusPrefixes : stratum.focusPrefixes }
        var region: String { self == .settings ? PanelStratum.settingsScrollRegion : stratum.scrollRegion }
        var description: String { self == .settings ? "CFG" : stratum.tag }
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition(), sourceLocation: sourceLocation)
    }

    /// The process fixture with live thermal, memory and disk warnings.
    private static func warningScreen() throws -> ScreenSnapshot {
        var screen = try PanelFixtures.processScreen()
        screen.sample?.memory.pressure = "critical"
        screen.sample?.memory.swapUsedBytes = 2_147_483_648
        screen.sample?.thermalState = "serious"
        screen.sample?.disk?.availableBytes = 5_000_000_000
        return screen
    }

    /// Warnings, a 32-row TRACE tree under one agent session and 15 orphans: the worst case for small screens.
    private static func crowdedScreen() throws -> ScreenSnapshot {
        var screen = try warningScreen()
        let now = screen.sample?.timestamp ?? Date(timeIntervalSince1970: 650_000_000)
        func at(_ secondsAgo: Double) -> Date { now.addingTimeInterval(-secondsAgo) }
        typealias P = ProcessTree.FixtureProcess
        let mib: UInt64 = 1_048_576
        var processes = [
            P(pid: 300, ppid: 1, name: "iTerm2", started: at(9000), cpuPercent: 2.1, memoryBytes: 310 * mib),
            P(pid: 310, ppid: 300, name: "zsh", started: at(8000), cpuPercent: 0, memoryBytes: 4 * mib),
            P(pid: 400, ppid: 310, name: "claude", started: at(7000), cpuPercent: 9.4, memoryBytes: 420 * mib),
            P(pid: 401, ppid: 400, name: "cydeck", started: at(6900), cpuPercent: 0.4, memoryBytes: 18 * mib),
            P(pid: 500, ppid: 310, name: "codex", started: at(6000), cpuPercent: 3.0, memoryBytes: 260 * mib),
            P(pid: 501, ppid: 500, name: "cydeck", started: at(5900), cpuPercent: 0.2, memoryBytes: 17 * mib),
        ]
        for i in 0..<32 {
            processes.append(P(pid: Int32(4000 + i), ppid: 400, name: String(format: "worker-%02d-long-name", i),
                               started: at(Double(3000 - i)), cpuPercent: Double(40 - i), memoryBytes: UInt64(64 + i) * mib,
                               diskBytesPerSecond: Double(1000 * (i + 1))))
        }
        screen.tree = ProcessTree(fixture: processes, sessions: [(serverPid: 401, agentPid: 400, name: "claude-code"),
                                                                 (serverPid: 501, agentPid: 500, name: "codex")], at: now)
        let ended = LineageIdentity(pid: 90, startToken: "649990000")
        var rows: [OrphanReport.Row] = []
        for i in 0..<15 {
            let pid = Int32(7300 + i)
            let token = String(649_995_000 + i)
            let memory = UInt64(100 + i) * mib
            rows.append(OrphanReport.Row(pid: pid, startToken: token, name: "orphaned-node-\(i)", memoryBytes: memory,
                                         cpuSeconds: Double(i) * 3.1, startedAt: at(5000), session: "claude-7f3a",
                                         endedAt: at(240), endedAfter: nil, agent: ended))
        }
        screen.orphans = OrphanReport(observedAt: now, coverageSince: at(2 * 86400), coverageGaps: 1, processes: rows)
        return screen
    }

    private func state(_ screen: ScreenSnapshot, _ body: Body, width: CGFloat = S.panelWidth,
                       height: CGFloat = S.panelHeight) -> SwiftalPanelState {
        var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: width, height: height),
                                      stratum: body.stratum, showSettingsSheet: body == .settings, pinnedPhase: 0)
        if body == .processes, let tree = screen.tree {
            state.processState.reveal(4821, token: tree.nodes[4821]?.startToken, in: tree)
        }
        return state
    }

    private func scene(_ state: SwiftalPanelState) -> RenderScene {
        let root = SwiftalMainPanelView(state: state, streams: .init(state.data.screen))
        return SwiftalEngine(root: root, viewport: .init(width: Float(state.size.width), height: Float(state.size.height))).buildSceneSync()
    }

    private func press(_ host: SwiftalHostView, _ id: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        await host.engine.waitUntilIdle()
        let children = try #require(host.metalView.accessibilityChildren() as? [NSAccessibilityElement], sourceLocation: sourceLocation)
        let element = try #require(children.first { $0.accessibilityIdentifier() == id }, "missing \(id)", sourceLocation: sourceLocation)
        try #require(element.accessibilityPerformPress(), sourceLocation: sourceLocation)
    }

    private static func key(_ characters: String, keyCode: UInt16 = 0, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                      context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                      isARepeat: false, keyCode: keyCode))
    }

    // MARK: 1. Isolation

    @Test func inactiveStrataAreNeitherFocusableNorAccessible() async throws {
        let context = try SwiftalMetalContext.shared()
        let screen = try Self.warningScreen()
        for body in Body.allCases {
            let state = state(screen, body)
            let root = SwiftalMainPanelView(state: state, streams: .init(screen))
            let host = try SwiftalHostView(root: root, context: context)
            host.frame.size = state.size
            host.allowsKeyboardFocus = true
            await host.engine.waitUntilIdle()
            let scene = try #require(host.engine.latestScene)
            // Exactly one body is mounted: its own scroll region, nothing else.
            #expect(scene.scrollRegions.map(\.id) == [body.region], "\(body)")
            let foreign = Body.allCases.filter { $0 != body && $0.prefixes != body.prefixes }.flatMap(\.prefixes)
            func isForeign(_ id: String) -> Bool {
                foreign.contains { id.hasPrefix($0) } && !body.prefixes.contains { id.hasPrefix($0) }
            }
            func isOwn(_ id: String) -> Bool { (Self.chrome + body.prefixes).contains { id.hasPrefix($0) } }

            // Tab order: the full ring holds only the chrome and the active body's controls.
            var ring: [String] = []
            for _ in 0..<400 {
                guard host.engine.moveFocus(), let id = host.focusedID else { break }
                if ring.first == id { break }
                ring.append(id)
            }
            #expect(ring.count > PanelStratum.allCases.count + 1, "\(body) ring \(ring)")
            #expect(Array(ring.prefix(PanelStratum.allCases.count + 1)) == PanelStratum.allCases.map(\.focusID) + [PanelFocus.menuBarToggle.id])
            for id in ring { #expect(isOwn(id), "\(body) focuses \(id)") }
            #expect(ring.contains { id in body.prefixes.contains { id.hasPrefix($0) } }, "\(body) has no own control")

            // AX: no node of another stratum (or of the CFG sheet) is exposed.
            let children = try #require(host.metalView.accessibilityChildren() as? [NSAccessibilityElement])
            let axIDs = children.compactMap { $0.accessibilityIdentifier() }
            for id in axIDs { #expect(!isForeign(id), "\(body) exposes \(id)") }
            for node in scene.accessibilityNodes {
                for id in [node.identifier, node.focusID].compactMap({ $0 }) { #expect(!isForeign(id), "\(body) scene has \(id)") }
            }
            // The rail announces the active stratum (radio), the gear tracks the sheet (checkbox).
            for stratum in PanelStratum.allCases {
                let node = try #require(scene.accessibilityNodes.first { $0.identifier == stratum.focusID })
                // Under the CFG sheet no stratum is the active body; the gear carries the state.
                #expect(node.isSelected == (body != .settings && stratum == body.stratum), "\(body) \(stratum)")
                #expect(node.label?.contains(stratum.title) == true)
            }
        }
    }

    // MARK: 2. Causal jumps L1–L4 and ⌘[

    @Test func causalJumpsPushBreadcrumbsThatCommandBracketPops() async throws {
        // `L1` exists only for the metrics a process can own: CPU, memory and disk (never GPU, network or power).
        let processScreen = try PanelFixtures.processScreen()
        for metric in MetricID.allCases {
            var s = state(processScreen, .system)
            s.selectedMetric = metric
            let chip = scene(s).accessibilityNodes.first { $0.identifier == "inspector.trace" }
            #expect((chip != nil) == [.cpu, .memory, .disk].contains(metric), "\(metric)")
            #expect((metric.originMetric != nil) == [.cpu, .memory, .disk].contains(metric))
        }

        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(directory: directory)
        let panel = PanelHost(id: "strata", model: model, theme: Theme(options: .init(reduceMotion: true)), confirm: { _, _ in })
        let source = CurrentValueSubject<ScreenSnapshot, Never>(processScreen)
        panel.open(on: nil)
        panel.crt.snapOpen()
        panel.attachExposedContent(from: source.eraseToAnyPublisher())
        defer { panel.close() }
        let host = try #require(panel.swiftalHostView)
        let tree = try #require(processScreen.tree)
        let culprit = try #require(tree.nodes[4821])
        #expect(panel.stratum == .system && panel.breadcrumbs.isEmpty)

        // L1: Z0 inspector → Z1/TRACE with the culprit revealed and focused.
        try await press(host, "inspector.trace")
        try await eventually { panel.stratum == .processes }
        #expect(panel.processController.state.peek().tab == .trace)
        #expect(panel.processController.state.peek().selected == culprit.identity)
        #expect(panel.breadcrumbs.map(\.stratum) == [.system])
        try await eventually { host.focusedID == "process.tree." + culprit.identity }

        // L2: TRACE origin → the owning agent's Z2 row.
        try await press(host, "process.originAgent")
        try await eventually { panel.stratum == .agents }
        #expect(panel.breadcrumbs.map(\.stratum) == [.system, .processes])
        try await eventually { host.focusedID == PanelFocus.row(.claudeCode).id }

        // L3: agent row → Z1/TRACE filtered to its live session.
        try await press(host, "agent.trace." + AgentTarget.claudeCode.rawValue)
        try await eventually { panel.stratum == .processes }
        let session = try #require(ProcessTreeRows.sessions(of: .claudeCode, in: tree).first)
        #expect(panel.processController.state.peek().filter == ProcessTreeRows.sessionFilter(session, in: tree))
        #expect(panel.processController.state.peek().filter.hasPrefix("session/"))
        #expect(panel.breadcrumbs.map(\.stratum) == [.system, .processes, .agents])

        // ⌘[ pops the chain in reverse, restoring each stratum's own state.
        #expect(panel.handleShortcut(try Self.key("[", .command)))
        #expect(panel.stratum == .agents && panel.breadcrumbs.count == 2)
        #expect(panel.handleShortcut(try Self.key("[", .command)))
        #expect(panel.stratum == .processes && panel.breadcrumbs.count == 1)
        #expect(panel.processController.state.peek().filter == "all")
        #expect(panel.processController.state.peek().selected == culprit.identity)
        #expect(panel.handleShortcut(try Self.key("[", .command)))
        #expect(panel.stratum == .system && panel.breadcrumbs.isEmpty && panel.selectedMetric == .cpu)
        // Nothing to pop on Z0: ⌘[ stays.
        #expect(panel.handleShortcut(try Self.key("[", .command)))
        #expect(panel.stratum == .system)

        // A new warning never switches the stratum and adds no banner: the `Z0 SYS` rail segment gains a dot (or
        // its strain readout) and speaks every warning. Clicking it is `L4`: Z0, INTERNAL, the most severe slot.
        #expect(panel.handleShortcut(try Self.key("2", .command)))
        #expect(panel.stratum == .processes)
        let warned = try Self.warningScreen()
        source.send(warned)
        try await eventually { panel.appliedData?.warnings.isEmpty == false }
        await host.engine.waitUntilIdle()
        #expect(panel.stratum == .processes)
        let nodes = host.engine.latestScene?.accessibilityNodes ?? []
        #expect(!nodes.contains { $0.identifier == "panel.warningBar" || $0.identifier == "panel.warnings" })
        let data = try #require(panel.appliedData)
        let sys = try #require(nodes.first { $0.identifier == PanelStratum.system.focusID })
        #expect(data.warnings.allSatisfy { sys.label?.contains($0.text) == true })
        #expect(data.hardwareAlerts.allSatisfy { sys.label?.contains($0.text) == true })
        let worst = try #require(data.mostSevereAlertSlot)
        #expect(data.hardwareAlerts.first?.fault == data.hardwareAlerts.map(\.fault).max())
        panel.setAnatomyMode(.implants, animated: false)
        try await press(host, PanelStratum.system.focusID)
        try await eventually { panel.stratum == .system }
        #expect(panel.selectedMetric == worst && panel.anatomyMode == .internal)
        #expect(panel.breadcrumbs.map(\.stratum) == [.processes])
        try await eventually { host.focusedID == PanelFocus.metric(worst).id }
        await host.engine.waitUntilIdle()
        let cause = try #require(host.engine.latestScene?.accessibilityNodes.first { $0.identifier == "inspector.cause" })
        #expect(data.alerts(for: worst).allSatisfy { cause.label?.contains($0.text) == true })
        #expect(panel.handleShortcut(try Self.key("[", .command)))
        #expect(panel.stratum == .processes && panel.breadcrumbs.isEmpty)

        // Without a breadcrumb ⌘[ steps up one stratum; manual switches start a new chain.
        #expect(panel.handleShortcut(try Self.key("3", .command)))
        #expect(panel.stratum == .agents && panel.breadcrumbs.isEmpty)
        panel.goBack()
        #expect(panel.stratum == .processes)
        panel.goBack()
        #expect(panel.stratum == .system)

        // ⌃Tab / ⌃⇧Tab cycle; ⌘, opens CFG, ⌘[ or Esc closes it first, onto the same stratum.
        #expect(panel.handleShortcut(try Self.key("\t", keyCode: 48, .control)))
        #expect(panel.stratum == .processes)
        #expect(panel.handleShortcut(try Self.key("\t", keyCode: 48, [.control, .shift])))
        #expect(panel.handleShortcut(try Self.key("\t", keyCode: 48, [.control, .shift])))
        #expect(panel.stratum == .agents && panel.appearance == .cydeck)
        #expect(!panel.handleShortcut(try Self.key("4", .command)))
        #expect(panel.handleShortcut(try Self.key("3", .command)))
        #expect(panel.stratum == .agents)
        #expect(panel.handleShortcut(try Self.key(",", .command)))
        #expect(panel.isSettingsSheetOpen && panel.stratum == .agents)
        #expect(panel.handleShortcut(try Self.key("[", .command)))
        #expect(!panel.isSettingsSheetOpen && panel.stratum == .agents)
        #expect(panel.handleShortcut(try Self.key(",", .command)))
        panel.handleEscape()
        #expect(!panel.isSettingsSheetOpen && panel.stratum == .agents)
        // Bare keys and plain Tab are never captured.
        #expect(!panel.handleShortcut(try Self.key("1", [])))
        #expect(!panel.handleShortcut(try Self.key("\t", keyCode: 48, [])))
        #expect(!panel.handleShortcut(try Self.key("[", [])))
        #expect(panel.stratum == .agents)
    }

    @Test func settingsSelectAndPersistHISAndKeyboardKeepsTheActiveAppearance() async throws {
        let dir = try directory()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let model = AppModel(directory: dir, defaults: defaults)
        let panel = PanelHost(id: "his-theme", model: model, theme: Theme(options: .init(reduceMotion: true)), confirm: { _, _ in })
        let source = CurrentValueSubject<ScreenSnapshot, Never>(try PanelFixtures.screen())
        panel.open(on: nil)
        defer { panel.close() }
        panel.crt.snapOpen()
        panel.attachExposedContent(from: source.eraseToAnyPublisher())
        let host = try #require(panel.swiftalHostView)
        let rail = host.engine.buildSceneSync()
        #expect(!rail.accessibilityNodes.contains { $0.identifier == "stratum.history" })
        #expect(!rail.textRuns.contains { $0.text.contains("HIS") })
        try await press(host, "panel.settings")
        try await eventually { panel.isSettingsSheetOpen }
        try await press(host, "cydeck.theme.his")
        try await eventually { panel.stratum == .system && panel.appearance == .his && panel.isSettingsSheetOpen }
        try await press(host, "panel.settings")
        try await eventually { !panel.isSettingsSheetOpen }
        #expect(!panel.handleShortcut(try Self.key("4", .command)))
        #expect(defaults.string(forKey: "panelAppearance") == "his")
        #expect(AppModel(directory: dir, defaults: defaults).screen.panelAppearance == .his)
        for key in ["2", "3", "1", "3"] {
            #expect(panel.handleShortcut(try Self.key(key, .command)))
            #expect(panel.appearance == .his)
            let scene = host.engine.buildSceneSync()
            #expect(scene.accessibilityNodes.contains { $0.identifier == "history.section.system" })
            #expect(!scene.accessibilityNodes.contains { $0.identifier == "panel.header" })
        }
        panel.toggleSettings()
        try await press(host, "cydeck.theme.cydeck")
        try await eventually { panel.stratum == .agents && panel.appearance == .cydeck && panel.isSettingsSheetOpen }
        try await press(host, "panel.settings")
        try await eventually { !panel.isSettingsSheetOpen }
        #expect(defaults.string(forKey: "panelAppearance") == "cydeck")
        #expect(host.engine.buildSceneSync().accessibilityNodes.contains { $0.identifier == "agent.sessions" })
    }

    @Test func historyIsSelectableAndAlertsStayLive() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(directory: dir, defaults: defaults)
        model.setPanelAppearance(.his)
        let panel = PanelHost(id: "history", model: model, theme: Theme(options: .init(reduceMotion: true)), confirm: { _, _ in })
        let source = CurrentValueSubject<ScreenSnapshot, Never>(try PanelFixtures.screen())
        panel.open(on: nil)
        defer { panel.close() }
        panel.crt.snapOpen()
        panel.attachExposedContent(from: source.eraseToAnyPublisher())
        let host = try #require(panel.swiftalHostView)
        #expect(panel.stratum == .system && panel.appearance == .his)
        try await press(host, "metric.gpu")
        try await eventually { panel.selectedMetric == .gpu }
        try await press(host, "history.60")
        try await press(host, "history.plot")
        try await eventually { panel.inspection != nil }
        let selected = try #require(panel.inspection)
        #expect(selected.window.span == .hour)
        try await press(host, "history.section.processes")
        try await eventually { panel.stratum == .processes }
        #expect(panel.inspection == selected)
        try await press(host, "history.section.agents")
        try await eventually { panel.stratum == .agents }
        source.send(try Self.warningScreen())
        try await eventually { panel.appliedData?.mostSevereAlertSlot != nil }
        #expect(panel.inspection == selected && panel.stratum == .agents)
        try await press(host, "history.section.system")
        try await eventually { panel.stratum == .system }
        #expect(panel.selectedMetric == .gpu)
        #expect(panel.inspection == selected && panel.breadcrumbs.isEmpty && panel.appearance == .his)
        #expect(panel.handleShortcut(try Self.key("\t", keyCode: 48, [.control, .shift])))
        #expect(panel.stratum == .agents && panel.inspection == selected && panel.appearance == .his)
        panel.goBack()
        #expect(panel.stratum == .system && panel.inspection == selected)
        try await press(host, "history.live")
        try await eventually { panel.inspection == nil }
        #expect(!panel.handleShortcut(try Self.key("4", .command)))
        #expect(panel.stratum == .system && panel.appearance == .his)
        panel.historyAction(.step(-1))
        #expect(panel.inspection?.index == 28)
        panel.close()
        #expect(panel.inspection == nil)
    }

    @Test func memoryLinksAreLiveAndBackRestoresPinnedHistory() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(directory: dir, defaults: defaults)
        model.setPanelAppearance(.his)
        let panel = PanelHost(id: "memory", model: model, theme: Theme(options: .init(reduceMotion: true)), confirm: { _, _ in })
        let screen = try Self.crowdedScreen()
        let source = CurrentValueSubject<ScreenSnapshot, Never>(screen)
        panel.open(on: nil)
        defer { panel.close() }
        panel.crt.snapOpen()
        panel.attachExposedContent(from: source.eraseToAnyPublisher())
        let host = try #require(panel.swiftalHostView)
        #expect(panel.stratum == .system && panel.appearance == .his)
        try await press(host, "history.plot")
        try await eventually { panel.inspection != nil }
        let cursor = try #require(panel.inspection)
        try await press(host, "history.memory")
        try await eventually { panel.memoryPanel == .details }
        let top = try #require(screen.memoryLeaders.first)
        panel.memoryAction(.trace(top.pid, token: "reused-pid"))
        #expect(panel.stratum == .system && panel.inspection == cursor)
        try await press(host, "history.memory.task." + top.identity)
        try await eventually { panel.stratum == .processes }
        #expect(panel.inspection == nil && panel.memoryPanel == .closed)
        let selection = panel.processController.state.peek()
        #expect(selection.tab == .trace && selection.metric == .memory)
        #expect(selection.selected == top.identity)
        #expect(panel.appearance == .his)
        let trace = host.engine.buildSceneSync()
        #expect(trace.accessibilityNodes.contains { $0.identifier == "process.inspector" })
        #expect(!trace.accessibilityNodes.contains { $0.identifier == "panel.header" })
        try await press(host, "history.review.done")
        try await eventually { panel.memoryPanel == .details }
        #expect(panel.stratum == .system && panel.inspection == cursor && panel.memoryPanel == .details)
        try await press(host, "history.memory.orphans")
        try await eventually { panel.stratum == .processes }
        #expect(panel.processController.state.peek().tab == .orphan)
        #expect(panel.inspection == nil && panel.memoryPanel == .closed)
        #expect(panel.appearance == .his)
        let orphans = host.engine.buildSceneSync()
        #expect(orphans.accessibilityNodes.contains { $0.identifier == "orphan.record" })
        #expect(!orphans.accessibilityNodes.contains { $0.identifier == "panel.header" })
        panel.goBack()
        try await press(host, "history.memory.back")
        try await eventually { panel.memoryPanel == .closed }
        #expect(panel.stratum == .system && panel.inspection == cursor)
        try await press(host, "history.memory")
        try await eventually { panel.memoryPanel == .details }
        panel.handleEscape()
        #expect(panel.memoryPanel == .closed && panel.inspection == cursor)
        panel.close()
        #expect(panel.memoryPanel == .closed && panel.inspection == nil)
    }

    // MARK: 3. HUD re-entry and the Z0 return

    @Test func hudExpandLandsOnZ0AndCollapseReturnsInOneTwelfthOfASecond() async throws {
        #expect(Motion.stratum == 0.24 && Motion.zReturn == 0.12)
        #expect(PanelTransitionChannel.stratum.duration == Motion.stratum)
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(directory: directory)
        let screen = try PanelFixtures.processScreen()
        let source = CurrentValueSubject<ScreenSnapshot, Never>(screen)
        func make(_ id: String, reduceMotion: Bool) throws -> (PanelHost, SwiftalHostView) {
            let panel = PanelHost(id: id, model: model, theme: Theme(options: .init(reduceMotion: reduceMotion)), confirm: { _, _ in })
            panel.open(on: nil)
            panel.crt.snapOpen()
            panel.attachExposedContent(from: source.eraseToAnyPublisher())
            return (panel, try #require(panel.swiftalHostView))
        }
        let (fresh, freshHost) = try make("fresh", reduceMotion: true)
        defer { fresh.close() }
        await freshHost.engine.waitUntilIdle()
        let restTargets = fresh.extractMorphTargets()
        // The no-scene fallback matches the live Z0 layout (header + Z-depth rail + mode bar).
        let fallback = MorphTargets.extract(from: nil, panelSize: fresh.size)
        #expect(abs(fallback.gaugeRect.y - restTargets.gaugeRect.y) <= 1, "\(fallback.gaugeRect) vs \(restTargets.gaugeRect)")

        let (panel, host) = try make("hud", reduceMotion: false)
        defer { panel.close() }
        await host.engine.waitUntilIdle()

        // Expand always lands on Z0 at its top with the CFG sheet closed, whatever was open before.
        for away in [PanelStratum.processes, .agents] {
            panel.selectStratum(away, animated: false)
            panel.toggleSettings()
            #expect(panel.isSettingsSheetOpen)
            panel.prepareForHUDExpand()
            #expect(panel.stratum == .system && !panel.isSettingsSheetOpen && panel.breadcrumbs.isEmpty)
            #expect(panel.currentTransitions.stratumReveal == 1 && panel.currentTransitions.settingsReveal == 1)
            #expect(panel.extractMorphTargets() == restTargets, "\(away)")
            await host.engine.waitUntilIdle()
            #expect(host.engine.latestScene?.scrollRegions.map(\.id) == [PanelStratum.system.scrollRegion])
            #expect(panel.scrollOffset(for: .system) == 0)
        }

        // Collapse from Z0: immediate. From Z1, Z2 or CFG: a 0.12 s Z-return first, then the morph.
        var immediate = false
        panel.returnToSystemStratum { immediate = true }
        #expect(immediate)
        for away in [Body.processes, .agents, .settings] {
            panel.selectStratum(away.stratum, animated: false)
            if away == .settings { panel.toggleSettings() }
            try await eventually { panel.currentTransitions.settingsReveal == 1 && !panel.isTransitionTaskRunning }
            var landed: (stratum: PanelStratum, reveal: Float, regions: [String], targets: MorphTargets)?
            let start = ContinuousClock.now
            var calls = 0
            panel.returnToSystemStratum {
                calls += 1
                landed = (panel.stratum, panel.currentTransitions.stratumReveal,
                          host.engine.latestScene?.scrollRegions.map(\.id) ?? [], panel.extractMorphTargets())
            }
            #expect(landed == nil, "\(away) snapped")
            #expect(panel.stratum == .system && !panel.isSettingsSheetOpen)
            #expect(panel.currentTransitions.stratumReveal < 1)
            try await eventually { landed != nil }
            let elapsed = ContinuousClock.now - start
            #expect(elapsed >= .milliseconds(100) && elapsed < .milliseconds(600), "\(away) \(elapsed)")
            let result = try #require(landed)
            #expect(calls == 1)
            #expect(result.stratum == .system && result.reveal == 1)
            #expect(result.regions == [PanelStratum.system.scrollRegion], "\(away)")
            #expect(result.targets == restTargets, "\(away)")
        }

        // Reduce Motion snaps the return: the completion runs before `returnToSystemStratum` returns.
        let (still, _) = try make("still", reduceMotion: true)
        defer { still.close() }
        still.selectStratum(.agents)
        var snapped = false
        still.returnToSystemStratum { snapped = still.stratum == .system && still.currentTransitions.stratumReveal == 1 }
        #expect(snapped)

        // Menu-bar click / window reopen keeps the last stratum (only the HUD path resets to Z0).
        panel.selectStratum(.agents, animated: false)
        panel.close()
        panel.open(on: nil)
        panel.crt.snapOpen()
        panel.attachExposedContent(from: source.eraseToAnyPublisher())
        #expect(panel.stratum == .agents)
        let reopened = try #require(panel.swiftalHostView)
        await reopened.engine.waitUntilIdle()
        #expect(reopened.engine.latestScene?.scrollRegions.map(\.id) == [PanelStratum.agents.scrollRegion])
    }

    // MARK: 4. Small screens

    @Test(arguments: ["en", "ko"], [CGFloat(320), 380])
    func everyStratumFitsSmallScreens(language: String, width: CGFloat) throws {
        try L10n.withLocale(language) {
            let screen = try Self.crowdedScreen()
            let tree = try #require(screen.tree)
            let agent = try #require(tree.nodes[400])
            for height: CGFloat in [760, 696, 616, 576] {
                var cases: [(String, SwiftalPanelState)] = Body.allCases.map { ("\($0)", state(screen, $0, width: width, height: height)) }
                var trace = state(screen, .processes, width: width, height: height)
                trace.processState.tab = .trace
                trace.processState.expanded = ["agents", agent.identity]
                trace.processState.selected = nil
                let rows = ProcessTreeRows(tree: tree, metric: .cpu, scale: ProcessScale(),
                                           filter: "all", expanded: trace.processState.expanded).items
                #expect(rows.count >= 32)
                cases.append(("TRACE×\(rows.count)", trace))
                var orphans = state(screen, .processes, width: width, height: height)
                orphans.processState.tab = .orphan
                cases.append(("ORPHAN×15", orphans))
                for (name, state) in cases {
                    let label = "\(language) \(Int(width))×\(Int(height)) \(name)"
                    let scene = scene(state)
                    let viewport = scene.viewport
                    let nodes = scene.accessibilityNodes
                    // Fixed chrome: header, the full rail and the footer stay on screen.
                    let header = try #require(nodes.first { $0.identifier == "panel.header" }, "\(label)")
                    let quit = try #require(nodes.first { $0.identifier == "panel.quit" }, "\(label)")
                    let rail = nodes.filter { $0.identifier?.hasPrefix("stratum.") == true }
                    #expect(rail.count == PanelStratum.allCases.count, "\(label)")
                    for node in rail + [header, quit] {
                        #expect(node.frame.x >= 0 && node.frame.maxX <= viewport.width + 0.5, "\(label) \(node.identifier ?? "")")
                        #expect(node.frame.y >= 0 && node.frame.maxY <= viewport.height + 0.5, "\(label) \(node.identifier ?? "")")
                    }
                    // The one scrolling body sits between the rail and the footer.
                    let region = try #require(scene.scrollRegions.first, "\(label)")
                    #expect(scene.scrollRegions.count == 1)
                    let railBottom = rail.map(\.frame.maxY).max() ?? 0
                    #expect(region.viewport.y >= railBottom - 0.5, "\(label)")
                    #expect(region.viewport.maxY <= quit.frame.y + 0.5, "\(label)")
                    #expect(region.viewport.height >= 120, "\(label)")
                    // Nothing is clipped horizontally; every rail/header label fits its frame untruncated.
                    for node in nodes where node.focusID != nil {
                        #expect(node.frame.x >= -0.5 && node.frame.maxX <= viewport.width + 0.5, "\(label) \(node.identifier ?? "")")
                    }
                    for run in scene.textRuns {
                        #expect(run.frame.x >= -0.5 && run.frame.maxX <= viewport.width + 0.5, "\(label) \(run.text)")
                    }
                    for run in scene.textRuns where run.frame.maxY <= railBottom + 0.5 {
                        let measured = CoreTextMeasurer.shared.measure(run.text, font: run.font)
                        #expect(measured.width <= run.frame.width + 1, "\(label) \(run.text)")
                    }
                    if name == "\(Body.system)" && height == 760 && state.data.warnings.isEmpty {
                        #expect(scene.scrollOverflow == 0, "\(label)")
                    }
                }
            }
            // `Z0` is zero-scroll at 760 pt without warnings.
            let calm = try PanelFixtures.processScreen()
            #expect(scene(state(calm, .system, width: width)).scrollOverflow == 0, "\(language) \(Int(width))")
        }
    }

    // MARK: 5. Zero-layout parallax and 0-byte GPU retention across strata

    @Test func parallaxStaysOnTheGPUAndStrataCyclesRetainNoGPUMemory() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sample = try #require(PanelFixtures.screen().sample)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(directory: directory, defaults: defaults, lanes: .init(fast: { sample }, processes: { _ in .init() }))
        let panel = PanelHost(id: "strata-cycles", model: model, theme: Theme(), confirm: { _, _ in })
        defer { panel.close() }
        let screen = try Self.warningScreen()
        let source = CurrentValueSubject<ScreenSnapshot, Never>(screen)

        try await parallaxReachesTheRemountedStage(panel, source)
        try await SharedGPUBaseline.exclusive { try await retainNoGPUMemoryOver100StrataCycles(panel, source, model) }
    }

    /// Parallax first applied on Z1 still reaches the Z0 anatomy stage once Z0 settles (no detached cutaway).
    private func parallaxReachesTheRemountedStage(_ panel: PanelHost,
                                                  _ source: CurrentValueSubject<ScreenSnapshot, Never>) async throws {
        panel.open(on: nil)
        panel.crt.snapOpen()
        panel.attachExposedContent(from: source.eraseToAnyPublisher())
        let host = try #require(panel.swiftalHostView)
        panel.selectStratum(.processes, animated: false)
        await host.engine.waitUntilIdle()
        let corner = CGPoint(x: panel.size.width, y: 0)
        let expected = PanelSpatial.parallaxOffset(pointer: corner, in: panel.size)
        _ = panel.extractMorphTargets()
        await host.engine.waitUntilIdle()
        var passes = host.engine.layoutPassCount
        panel.pointerMoved(corner)
        #expect(host.camera(forViewport: PanelSpatial.viewportID)?.parallaxOffset == expected)
        await host.engine.waitUntilIdle()
        #expect(host.engine.layoutPassCount == passes)
        panel.selectStratum(.system)
        try await eventually { panel.currentTransitions.stratumReveal == 1 && !panel.isTransitionTaskRunning }
        try await eventually {
            PanelSpatial.parallaxViewports.allSatisfy { host.camera(forViewport: $0)?.parallaxOffset == expected }
        }
        // On a settled stratum the head moves the cameras only.
        await host.engine.waitUntilIdle()
        passes = host.engine.layoutPassCount
        panel.pointerMoved(CGPoint(x: 0, y: panel.size.height))
        panel.pointerMoved(corner)
        await host.engine.waitUntilIdle()
        #expect(host.engine.layoutPassCount == passes)
        panel.pointerMoved(nil)
        panel.close()
    }

    private static func bytes(_ s: MetalResourceSnapshot) -> [Int] {
        [s.atlasBytes, s.intermediateTextureBytes, s.geometryBufferBytes, s.glyphBufferBytes, s.streamBufferBytes,
         s.depthTextureBytes, s.meshBufferBytes, s.activeRendererCount, s.atlasPageCount]
    }

    private func retainNoGPUMemoryOver100StrataCycles(_ panel: PanelHost,
                                                       _ source: CurrentValueSubject<ScreenSnapshot, Never>,
                                                       _ model: AppModel) async throws {
        let context = try SwiftalMetalContext.shared()
        try await eventually {
            let snapshot = context.resourceSnapshot()
            return snapshot.activeRendererCount == 0 && snapshot.atlasBytes == 0
        }
        let baseline = context.resourceSnapshot()
        let bodies = Body.allCases
        for cycle in 0..<100 {
            let body = bodies[cycle % bodies.count]
            // Exercise all three layouts independently of the last tab a previous test opened.
            // Write the in-memory signal only, leaving persisted preferences untouched.
            if body == .processes {
                let tabs = ProcessTab.allCases
                let tab = tabs[(cycle / bodies.count) % tabs.count]
                panel.processController.state.value = SwiftalProcessPanelState(tab: tab)
            }
            // Each cycle is a synchronous open/render/close burst on the main actor; yield between bursts so
            // timing-sensitive tests in parallel suites (hover dwell, transition polls) keep getting turns.
            try await Task.sleep(for: .milliseconds(20))
            weak var retired: SwiftalHostView?
            try autoreleasepool {
                panel.open(on: nil)
                panel.crt.snapOpen()
                panel.attachExposedContent(from: source.eraseToAnyPublisher())
                let host = try #require(panel.swiftalHostView)
                retired = host
                panel.selectStratum(body.stratum, animated: false)
                if body == .settings { panel.toggleSettings() }
                let scene = host.engine.buildSceneSync()
                #expect(scene.scrollRegions.map(\.id) == [body.region], "\(body)")
                _ = try host.metalView.renderer.renderOffscreen(scene: scene, screenEffect: .off)
                let live = host.resourceSnapshot()
                try #require(live.geometryBufferBytes > 0 && live.glyphBufferBytes > 0)
                #expect(scene.meshes3D.isEmpty && live.depthTextureBytes == 0, "\(body)")
                // Swiftal 0.10 reports the spatial transform table under meshBufferBytes.
                // Its 80-byte entries are inline up to 4 KiB. Only TRACE exceeds that
                // limit in this fixture. No other allocation is expected, even while live.
                let tableBytes = (scene.viewports3D.count + scene.spatialLayers.count) * 80
                let trace = body == .processes && panel.processController.state.peek().tab == .trace
                #expect(live.meshBufferBytes == (trace && tableBytes > 4096 ? tableBytes : 0), "\(body)")
                if cycle.isMultiple(of: bodies.count) {
                    panel.selectStratum(.system, animated: false)
                    model.setPanelAppearance(.his)
                    source.send(source.value)
                    let history = host.engine.buildSceneSync()
                    #expect(history.meshes3D.contains { $0.id == HistoryBoard.meshID })
                    _ = try host.metalView.renderer.renderOffscreen(scene: history, screenEffect: .off)
                    #expect(host.resourceSnapshot().meshBufferBytes > 0)
                    model.setPanelAppearance(.cydeck)
                }
                panel.close()
            }
            // Every byte comes back; only the shared pipeline cache may warm up (it is never per panel).
            func released() -> Bool { retired == nil && Self.bytes(context.resourceSnapshot()) == Self.bytes(baseline) }
            let deadline = ContinuousClock.now + .seconds(3)
            while !released(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(released(), "cycle \(cycle) \(body): \(context.resourceSnapshot()) vs \(baseline)")
        }
        let settled = context.resourceSnapshot()
        #expect(settled.depthTextureBytes == 0 && settled.meshBufferBytes == 0 && settled.atlasBytes == 0)
        print("100 strata cycles; depth \(settled.depthTextureBytes) B, mesh \(settled.meshBufferBytes) B, "
              + "atlas \(settled.atlasBytes) B")
    }

    // MARK: 6. Localization across strata

    @Test(arguments: ["en", "ko"], [CGFloat(320), 380])
    func strataCopyIsLocalizedAndFits(language: String, width: CGFloat) throws {
        let keys = ["stratum.system", "stratum.processes", "stratum.agents", "stratum.history", "rail.warnings", "rail.back", "rail.help",
                    "rail.strain", "inspector.nominal", "glance.title", "glance.hint", "inspector.trace",
                    "inspector.traceLabel", "origin.agentJump", "agent.traceLabel"]
        for key in keys {
            let en = L10n.withLocale("en") { L10n.text(key) }
            let ko = L10n.withLocale("ko") { L10n.text(key) }
            #expect(en != key && ko != key && !en.isEmpty && !ko.isEmpty, "\(key)")
            #expect(en.components(separatedBy: "%@").count == ko.components(separatedBy: "%@").count, "\(key)")
        }
        try L10n.withLocale(language) {
            let screen = try Self.warningScreen()
            for body in Body.allCases {
                let label = "\(language) \(Int(width)) \(body)"
                let scene = scene(state(screen, body, width: width))
                let viewport = scene.viewport
                // Compact tags are language-neutral; full titles are spoken.
                for stratum in PanelStratum.allCases {
                    let node = try #require(scene.accessibilityNodes.first { $0.identifier == stratum.focusID })
                    #expect(node.label?.contains(stratum.title) == true, "\(label)")
                    #expect(scene.textRuns.contains { $0.text.contains(stratum.tag) }, "\(label) \(stratum.tag)")
                }
                // No banner anywhere: the `Z0 SYS` segment speaks the load readout and every warning instead.
                #expect(!scene.accessibilityNodes.contains { $0.identifier == "panel.warningBar" }, "\(label)")
                let sys = try #require(scene.accessibilityNodes.first { $0.identifier == PanelStratum.system.focusID })
                let data = PanelData(screen)
                #expect(sys.label?.contains(L10n.text("rail.strain", data.strain.score)) == true, "\(label)")
                #expect(data.warnings.allSatisfy { sys.label?.contains($0.text) == true }, "\(label)")
                // Jump hints (`PROC ⌘2`, `AGT ⌘3`, `‹ SYS`, `▸ PROC`) and `▸ TRACE · 148%` chips are never truncated.
                let tags = PanelStratum.allCases.map(\.tag) + ["TRACE"]
                let hints = scene.textRuns.filter { run in tags.contains { run.text.hasPrefix($0) || run.text.dropFirst(2).hasPrefix($0) } }
                if body == .agents { #expect(hints.contains { $0.text.hasPrefix("▸ TRACE · ") }, "\(label)") }
                for run in hints {
                    #expect(!run.text.hasSuffix("…"), "\(label) \(run.text)")
                    let measured = CoreTextMeasurer.shared.measure(run.text, font: run.font)
                    #expect(measured.width <= run.frame.width + 1, "\(label) \(run.text)")
                }
                for run in scene.textRuns {
                    if language == "en" {
                        #expect(!run.text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }, "\(label) \(run.text)")
                    }
                    #expect(run.frame.x >= -0.5 && run.frame.maxX <= viewport.width + 0.5, "\(label) \(run.text)")
                }
            }
        }
    }
}

extension StrataNavigationTests {
    /// Writes the six strata review snapshots (2×, real `SwiftalMainPanelView`) when
    /// `CYDECK_STRATA_SNAPSHOTS=<directory>` is set; skipped otherwise.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CYDECK_STRATA_SNAPSHOTS"] != nil))
    func renderStrataSnapshots() throws {
        let path = try #require(ProcessInfo.processInfo.environment["CYDECK_STRATA_SNAPSHOTS"])
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func write(_ name: String, _ state: SwiftalPanelState, offset: Float = 0) throws {
            let image = try PanelFixtures.renderPanel(state, offset: offset, scale: 2)
            #expect(image.width == Int(state.size.width * 2) && image.height == Int(state.size.height * 2))
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: directory.appendingPathComponent(name), options: .atomic)
            print(directory.appendingPathComponent(name).path)
        }
        try L10n.withLocale("en") {
            let calm = try PanelFixtures.processScreen()
            try write("01_z0_sys_internal.png", state(calm, .system))
            var implants = state(calm, .system)
            implants.anatomyMode = .implants
            implants.implantBlend = 1
            implants.selectedImplant = .dock
            try write("02_z0_sys_implants.png", implants)
            // TRACE with the culprit revealed, scrolled so its origin inspector (and the L2 chip) is in view.
            let warned = try Self.warningScreen()
            let trace = state(warned, .processes)
            let traceScene = scene(trace)
            let chip = try #require(traceScene.accessibilityNodes.first { $0.identifier == "process.originAgent" })
            let region = try #require(traceScene.scrollRegions.first)
            let offset = min(region.maxOffset.y, max(0, chip.frame.maxY + 12 - region.viewport.maxY))
            try write("03_z1_proc_trace.png", trace, offset: offset)
            try write("04_z2_agt_origin.png", state(calm, .agents))
            var settings = calm
            settings.menuBarOptions.metrics = MenuBarMetric.allCases
            settings.overlayOptions.isEnabled = true
            try write("05_cfg_sheet_en.png", state(settings, .settings))
        }
        try L10n.withLocale("ko") {
            try write("06_z0_sys_ko_320.png", state(try PanelFixtures.processScreen(), .system, width: 320))
        }
    }
}

/// Serializes the tests that compare the shared `SwiftalMetalContext` against an idle baseline, so two 100-cycle
/// runs in parallel suites never hold each other's renderers alive.
@MainActor
enum SharedGPUBaseline {
    private static var held = false

    static func exclusive(_ body: () async throws -> Void) async throws {
        while held { try await Task.sleep(for: .milliseconds(10)) }
        held = true
        defer { held = false }
        try await body()
    }
}

// MARK: 7. Diegetic load while the hardware cutaway is hidden (A1)

extension StrataNavigationTests {
    private func deckState(_ screen: ScreenSnapshot, _ body: Body, width: CGFloat,
                           options: DisplayOptions = .init()) -> SwiftalPanelState {
        var s = state(screen, body, width: width)
        s.standalone = true
        s.theme = Theme(options: options)
        return s
    }

    /// `OVR 96`, `SYS 84` and `SYS 100` fit the narrowest `Z0` segment untruncated in EN and KO at 320 and 380 pt;
    /// off `Z0` the deck carries the load (crimson rim, corner embers, rim crackle, rail pulse, hot grid) with zero
    /// layout shift; Reduce Motion keeps only the static color and number, Increase Contrast only crisp borders.
    @Test(arguments: ["en", "ko"], [CGFloat(320), 380])
    func overloadReadoutFitsAndTheDeckCarriesTheLoadOffZ0(language: String, width: CGFloat) throws {
        try L10n.withLocale(language) {
            let label = "\(language) \(Int(width))"
            let measure = CoreTextMeasurer.shared
            for back in [false, true] {
                let layout = SwiftalMainPanelView.RailLayout(width: Float(width - 2 * S.panelInset), back: back)
                let segment = layout.segments[PanelStratum.system.index]
                for (load, score) in [(DeckLoad.overload, 84), (.cyberpsychosis, 96), (.cyberpsychosis, 100)] {
                    let tag = load.railTag(.system)
                    let readout = try #require(load.readout(score: score))
                    let badge = SwiftalMainPanelView.railBadgeWidth(readout, readout: true)
                    let tagFrame = SwiftalMainPanelView.RailLayout.tagRect(segment, trailing: badge)
                    #expect(tagFrame.x >= segment.x && tagFrame.maxX <= segment.maxX - 3 - badge + 0.01)
                    #expect(measure.measure(tag, font: SwiftalMainPanelView.railTagFont).width <= tagFrame.width,
                            "\(label) \(tag) \(readout)")
                    #expect(measure.measure(readout, font: SwiftalMainPanelView.railBadgeFont).width <= badge - 2,
                            "\(label) \(readout)")
                }
            }
            #expect(DeckLoad(score: 84, worst: .warning).readout(score: 84) == "84")
            #expect(DeckLoad(score: 96, worst: .none).railTag(.system) == "OVR")
            #expect(DeckLoad(score: 52, worst: .critical) == .overload && DeckLoad(score: 64, worst: .none) == .elevated)
            #expect(DeckLoad(score: 30, worst: .none).readout(score: 30) == nil)

            let cyber = try PanelFixtures.cyberpsychosisScreen()
            let data = PanelData(cyber)
            try #require(data.deckLoad == .cyberpsychosis && OverloadCascade(data.strain).stage == 4)
            let score = "\(data.strain.score)"
            let z0 = scene(deckState(cyber, .system, width: width))
            let z1 = scene(deckState(cyber, .processes, width: width))
            let cfg = scene(deckState(cyber, .settings, width: width))
            let crimson = SwiftalBezelFrame.criticalRim
            func sysRect(_ scene: RenderScene) throws -> Rect2D {
                try #require(scene.accessibilityNodes.first { $0.identifier == PanelStratum.system.focusID }).frame
            }
            func inside(_ r: Rect2D, _ box: Rect2D) -> Bool {
                r.x >= box.x - 0.5 && r.maxX <= box.maxX + 0.5 && r.y >= box.y - 0.5 && r.maxY <= box.maxY + 0.5
            }
            func pulses(_ scene: RenderScene) -> Int {
                scene.primitives.filter { $0.effect?.kind == .pulse && $0.fill == crimson.opacity(0.32) }.count
            }
            func cornerEmbers(_ scene: RenderScene) -> Int {
                scene.primitives.filter { $0.effect?.kind == .ember && $0.fill == crimson }.count
            }
            func rimArcs(_ scene: RenderScene) -> Int {
                scene.primitives.filter { $0.effect?.kind == .arc && $0.frame.maxY <= 8 }.count
            }
            func gridInk(_ scene: RenderScene) -> ColorRGBA? {
                scene.primitives.first { $0.effect?.kind == .grid }?.fill
            }
            for (name, scene) in [("Z0", z0), ("Z1", z1), ("CFG", cfg)] {
                // `OVR <score>`: both runs inside the `Z0` segment, untruncated, measured to fit their frames.
                let sys = try sysRect(scene)
                for text in ["OVR", score] {
                    let run = try #require(scene.textRuns.first { $0.text == text && inside($0.frame, sys) }, "\(label) \(name) \(text)")
                    #expect(measure.measure(run.text, font: run.font).width <= run.frame.width + 1, "\(label) \(name) \(text)")
                }
                #expect(!scene.textRuns.contains { $0.text.hasPrefix("SYS") && inside($0.frame, sys) }, "\(label) \(name)")
                // Crimson rim and the four corner L-bracket embers on every stratum (stage 4 cascade).
                #expect(scene.primitives.contains { $0.kind == .roundedRect && $0.borderColor == crimson
                    && $0.frame.width == Float(width) }, "\(label) \(name)")
                #expect(cornerEmbers(scene) == 4 && rimArcs(scene) == 3, "\(label) \(name)")
            }
            // The heartbeat pulse and the hot grid appear only while the cutaway is hidden.
            #expect(pulses(z0) == 0 && pulses(z1) == 1 && pulses(cfg) == 1, "\(label)")
            let cool = try #require(gridInk(z0)), hot = try #require(gridInk(z1))
            #expect(cool.r == Ink.cyan.rgba.r && cool.g == Ink.cyan.rgba.g && cool.b == Ink.cyan.rgba.b, "\(label)")
            let deep = DeckLoad.heatInk(1)
            #expect(hot.r == deep.r && hot.g == deep.g && hot.b == deep.b && hot.a > cool.a && hot.a < 0.1, "\(label)")
            #expect(gridInk(cfg)?.r == deep.r, "\(label)")

            // 0 pt layout shift: every rail target and every Z1 row keeps its frame between calm and overload.
            var calm = cyber
            calm.sample = try PanelFixtures.screen().sample
            let calmZ1 = scene(deckState(calm, .processes, width: width))
            // (The footer status text is sized to its own words, "Normal" vs "Overload", and is not compared.)
            let fixed: Set<String> = ["panel.header", "panel.settings", "panel.pin", "panel.close", "panel.githubStar", "panel.quit"]
            func frames(_ scene: RenderScene) -> [String: Rect2D] {
                Dictionary(scene.accessibilityNodes.compactMap { node in
                    node.identifier.flatMap { $0.hasPrefix("stratum.") || $0.hasPrefix("process.") || fixed.contains($0)
                        ? ($0, node.frame) : nil }
                }, uniquingKeysWith: { a, _ in a })
            }
            let calmFrames = frames(calmZ1), hotFrames = frames(z1)
            #expect(calmFrames.count > 10 && calmFrames == hotFrames,
                    "\(label) \(calmFrames.filter { hotFrames[$0.key] != $0.value }.keys.sorted())")

            // Reduce Motion: no sparks, bolts, pulse or vignette; the static crimson color and the number stay.
            let reduced = scene(deckState(cyber, .processes, width: width, options: .init(reduceMotion: true)))
            #expect(cornerEmbers(reduced) == 0 && rimArcs(reduced) == 0 && pulses(reduced) == 0, "\(label)")
            #expect(!reduced.primitives.contains { $0.effect?.kind == .arc }, "\(label)")
            #expect(reduced.primitives.contains { $0.borderColor == crimson }, "\(label)")
            #expect(reduced.textRuns.contains { $0.text == score } && gridInk(reduced)?.r == deep.r, "\(label)")
            let reducedCRT = CRTScreenEffect.panel(options: .init(reduceMotion: true), launching: false, overdrive: true,
                                                   strain: data.strain)
            #expect(reducedCRT.furyVignette == 0 && reducedCRT.blackwall == 0, "\(label)")

            // Increase Contrast: zero glow, vignette, embers or bolts; the readout badge has a crisp 2 pt border.
            let contrast = scene(deckState(cyber, .processes, width: width, options: .init(increaseContrast: true)))
            #expect(!contrast.primitives.contains { [.ember, .arc, .pulse, .grid, .shimmer].contains($0.effect?.kind) }, "\(label)")
            let sys = try sysRect(contrast)
            #expect(contrast.primitives.contains { $0.borderWidth == 2 && $0.fill == crimson && inside($0.frame, sys) }, "\(label)")
            #expect(contrast.textRuns.contains { $0.text == score && inside($0.frame, sys) }, "\(label)")
            let contrastCRT = CRTScreenEffect.panel(options: .init(increaseContrast: true), launching: false, overdrive: true,
                                                    strain: data.strain)
            #expect(contrastCRT.furyVignette == 0 && contrastCRT.blackwall == 0, "\(label)")
        }
    }
}
