import Swiftal
import Foundation
import AppKit
@_spi(Fixtures) @testable import CydeckCore
import Testing
@testable import CydeckMenu

struct ProcessModuleTests {
    @MainActor @Test func expandedTraceRowsExtendTheCRTPanelScrollRange() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let processes = (1...32).map { index in
            ProcessTree.FixtureProcess(pid: Int32(100 + index), ppid: 1, name: "node-\(index)",
                                       started: now.addingTimeInterval(-60), cpuPercent: Double(33 - index))
        }
        let tree = ProcessTree(fixture: processes, sessions: [], at: now)
        try #require(tree.unknown.count == processes.count)
        var screen = try PanelFixtures.processScreen()
        screen.tree = tree
        for width: CGFloat in [320, 380] {
            func height(expanded: Bool) -> Float {
                var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: width, height: 760),
                                              stratum: .processes)
                state.processState.tab = .trace
                state.processState.expanded = expanded ? ["unknown", "other"] : []
                let panel = SwiftalMainPanelView(state: state, streams: .init(screen))
                return SwiftalEngine(root: panel, viewport: .init(width: Float(width), height: 760)).buildSceneSync().scrollOverflow
            }
            #expect(height(expanded: true) > height(expanded: false) + 240)
        }
    }

    // MARK: SCAN rows

    @Test(KoreanUI()) func scanRowsCarryIdentityScalesAndTheCulprit() throws {
        let data = PanelData(try PanelFixtures.processScreen())
        #expect(data.strain.fault(.cpu) == .critical)
        let rows = data.processRows
        try #require(rows.count == 4)
        let top = rows[0]
        #expect(top.pid == 4821 && top.id == 4821 && top.startToken == "649996400")
        #expect(top.logicalCores == 12)
        #expect(top.cpuFraction.map { abs($0 - 132.5 / 1200) < 1e-9 } == true)
        #expect(top.memFraction.map { $0 > 0.03 && $0 < 0.04 } == true, "1.2 GB of 32 GiB")
        #expect(top.fault == .critical && top.isCulprit && top.faultText == "원인")
        for part in ["node", "PID 4821", "CPU 132.5%", "메모리 1.2 GB", "CPU 과부하 원인"] {
            #expect(top.accessibilityLabel.contains(part), "\(part) in \(top.accessibilityLabel)")
        }
        #expect(rows[1].fault == .warning && !rows[1].isCulprit && rows[1].accessibilityLabel.hasSuffix("경고"))
        #expect(rows[2].fault == .none && rows[2].startToken == nil && rows[2].faultText == nil)
        #expect(!rows[2].accessibilityLabel.contains("경고") && !rows[2].accessibilityLabel.contains("원인"))
    }

    @Test func scanRowsHaveNoCulpritWhileTheCPUSlotIsCalm() throws {
        let data = PanelData(try PanelFixtures.screen())
        try #require(!data.processRows.isEmpty)
        #expect(data.strain.fault(.cpu) == .none)
        #expect(data.processRows[0].fault == .warning, "132.5 % per core is past the busy line")
        #expect(data.processRows.allSatisfy { !$0.isCulprit })
    }

    // MARK: Labels

    @Test func bootLabelsAndInstrumentCacheCoverTheOrphanCard() throws {
        let labels = PanelData(try PanelFixtures.processScreen()).bootLabels
        #expect(labels.contains("// PROCESSES") && labels.contains("// ORPHANS"))
        #expect(!PanelData(try PanelFixtures.screen()).bootLabels.contains("// ORPHANS"))
        let orphans = InstrumentLayout.named("// ORPHANS", role: .instrument)
        #expect(orphans === InstrumentLayout.named("// ORPHANS", role: .instrument), "cache hit keeps .equatable() valid")
        #expect(orphans.title == "// ORPHANS" && orphans.width > 0)
        // Control: an uncached title builds a new layout each call, so the identity check above is not vacuous.
        #expect(InstrumentLayout.named("// UNCACHED", role: .instrument) !== InstrumentLayout.named("// UNCACHED", role: .instrument))
    }

    // MARK: Alert threshold

    @Test func thresholdStepperClampsEveryMetricAboveZero() {
        for metric in OriginMetric.allCases {
            let range = ThresholdStepper.range(metric)
            #expect(range.lowerBound > 0)
            #expect(ThresholdStepper.clamp(0, metric) == range.lowerBound)
            #expect(ThresholdStepper.clamp(-50, metric) == range.lowerBound)
            #expect(ThresholdStepper.clamp(.infinity, metric) == metric.defaultThreshold)
            #expect(ThresholdStepper.clamp(.nan, metric) == metric.defaultThreshold)
            #expect(ThresholdStepper.clamp(1e9, metric) == range.upperBound)
            #expect(ThresholdStepper.stepped(range.lowerBound, metric, by: -10) == range.lowerBound)
            #expect(ThresholdStepper.stepped(range.upperBound, metric, by: 1) == range.upperBound)
            #expect(range.contains(metric.defaultThreshold))
        }
        #expect(ThresholdStepper.stepped(85, .cpu, by: 1) == 90)
        #expect(ThresholdStepper.stepped(85, .cpu, by: -10) == 35)
        #expect(ThresholdStepper.stepped(1024, .memory, by: 1) == 1280)
        #expect(ThresholdStepper.readout(85) == "85")
    }

    @Test func storedNonPositiveThresholdsNoLongerTurnTheAlertOff() throws {
        let suite = "cydeck.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "originAlerts")
        defaults.set("memory", forKey: "originMetric")
        defaults.set(0.0, forKey: ThresholdStepper.key(.memory))
        let rule = try #require(OriginAlertRule.current(defaults))
        #expect(rule.metric == .memory && rule.threshold == 256 * 1_048_576)
        ThresholdStepper.normalize(.memory, defaults: defaults)
        #expect(defaults.double(forKey: ThresholdStepper.key(.memory)) == 256)
        defaults.set(false, forKey: "originAlerts")
        #expect(OriginAlertRule.current(defaults) == nil, "the toggle still turns alerts off")
    }

    // MARK: Orphans

    @Test(KoreanUI()) func terminationResultsKeepTheirRowWhenTheListReorders() throws {
        let screen = try PanelFixtures.processScreen()
        let report = try #require(screen.orphans)
        try #require(report.processes.count == 2 && screen.terminations.count == 2)
        let forward = OrphanDangerCard.partition(rows: report.processes, results: screen.terminations)
        let reversed = OrphanDangerCard.partition(rows: report.processes.reversed(), results: screen.terminations.reversed())
        #expect(forward.byRow.count == 1 && forward.unmatched.count == 1)
        #expect(forward.byRow == reversed.byRow)
        #expect(forward.byRow["7311/node"]?.isPending == true)
        #expect(forward.unmatched.map(\.key) == ["7002/python3"] && forward.unmatched[0].isError)
        let renamed = [AppModel.TerminationResult(pid: 7311, name: "python3", message: "종료됨", isError: false)]
        #expect(OrphanDangerCard.partition(rows: report.processes, results: renamed).byRow.isEmpty, "a reused pid with another name is not the row")
    }

    @Test(KoreanUI()) func dangerCardShowsOnlyForMatchedOrphansAndFocusStillRestores() throws {
        let screen = try PanelFixtures.processScreen()
        let report = try #require(screen.orphans)
        #expect(report.matched == 2)
        #expect(OrphanDangerCard.isDanger(report) && OrphanDangerCard.isShown(report, results: []))
        let empty = OrphanReport(observedAt: report.observedAt, coverageSince: report.coverageSince)
        #expect(empty.matched == 0 && empty.processes.isEmpty)
        #expect(!OrphanDangerCard.isDanger(empty) && !OrphanDangerCard.isShown(empty, results: []))
        #expect(OrphanDangerCard.isShown(empty, results: screen.terminations), "a result stays visible after its row is gone")
        #expect(!OrphanDangerCard.isShown(nil, results: screen.terminations))
        let row = report.processes[0]
        #expect(PanelFocus.restored(.orphan(row.pid, row.startToken), in: screen) == .orphan(row.pid, row.startToken))
        #expect(OrphanCoverage.tone(report)?.ink == .amber, "one coverage gap")
        #expect(OrphanCoverage.tone(OrphanReport(observedAt: report.observedAt, coverageSince: report.coverageSince)) == nil)
        #expect(OrphanCoverage.tone(OrphanReport(observedAt: report.observedAt, coverageSince: nil, reason: "format"))?.ink == .magenta)
        #expect(elapsedText(240) == "4분" && TerminationConsent.elapsed(240) == elapsedText(240))
    }

    // MARK: TRACE

    @Test func fixtureTreeHasTwoSessionsUnderOneHost() throws {
        let tree = try #require(try PanelFixtures.processScreen().tree)
        #expect(tree.nodes.count == 15)
        #expect(tree.sessions.map(\.agentPid) == [400, 500])
        #expect(tree.hosts[300] == [400, 500])
        #expect(tree.nodes[4821]?.owner == 400 && tree.nodes[4821]?.own.cpuPercent == 132.5)
        #expect(ProcessTreeRows.leaders(tree).cpu == 4821 && ProcessTreeRows.leaders(tree).memory == 4821)
    }

    @Test(KoreanUI()) func revealOpensThePathToAScanRow() throws {
        let tree = try #require(try PanelFixtures.processScreen().tree)
        func id(_ pid: Int32) -> String { try! #require(tree.nodes[pid]).identity }
        let node = try #require(ProcessTreeRows.reveal(4821, in: tree, metric: .cpu))
        #expect(node.expand == ["agents", id(400)] && node.select == id(4821))
        let grouped = try #require(ProcessTreeRows.reveal(5102, in: tree, metric: .cpu))
        #expect(grouped.expand == ["agents", id(500), id(5100), id(5100) + "/group/swift-frontend"] && grouped.select == id(5102))
        #expect(try #require(ProcessTreeRows.reveal(601, in: tree, metric: .cpu)).expand == ["unknown", id(600)])
        #expect(try #require(ProcessTreeRows.reveal(700, in: tree, metric: .cpu)).expand == ["unknown", "other"])
        #expect(ProcessTreeRows.reveal(88, in: tree, metric: .cpu) == nil, "WindowServer is not in the user's tree")
        #expect(originReasonText("walk_limit") == "상위 프로세스 추적 한도 도달" && originReasonText(nil) == "상위 프로세스를 확인할 수 없음")
    }
}

@MainActor
struct ProcessHarness {
    let host: SwiftalHostView
    let controller: SwiftalProcessController

    init(_ screen: ScreenSnapshot, width: CGFloat = 320, process: SwiftalProcessPanelState = .init(),
         actions: SwiftalPanelActions = .init(), defaults: UserDefaults? = nil,
         stratum: PanelStratum = .processes) async throws {
        let state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: width, height: 600),
                                      stratum: stratum, processState: process, pinnedPhase: 0)
        controller = SwiftalProcessController(process, defaults: defaults, changed: actions.onProcessChange)
        let root = SwiftalMainPanelView(state: state, actions: actions, streams: .init(screen), processes: controller)
        host = try root.makeHost(context: SwiftalMetalContext.shared())
        await host.engine.waitUntilIdle()
    }

    var value: SwiftalProcessPanelState { controller.state.peek() }

    func child(_ id: String) throws -> NSAccessibilityElement {
        let children = try #require(host.metalView.accessibilityChildren() as? [NSAccessibilityElement])
        return try #require(children.first { $0.accessibilityIdentifier() == id }, "missing \(id)")
    }

    func press(_ id: String) async throws {
        let element = try child(id)
        try #require(element.accessibilityPerformPress())
        await host.engine.waitUntilIdle()
    }

    func tap(_ id: String) async throws {
        let scene = try #require(host.engine.latestScene)
        let node = try #require(scene.accessibilityNodes.first { $0.identifier == id })
        // Scroll content is centered first; pinned stratum chrome (sort, tabs) never scrolls.
        if let region = scene.primaryScrollRegion {
            var group = UInt16(node.scrollGroup)
            let parents = Dictionary(scene.spatialLayers.map { ($0.groupId, $0.parentGroup) }, uniquingKeysWith: { a, _ in a })
            var inScroll = false
            for _ in 0..<16 {
                if group == region.groupId { inScroll = true; break }
                guard let parent = parents[group], parent != 0 else { break }
                group = parent
            }
            if inScroll {
                host.setScrollOffsetY(node.frame.midY - scene.scrollViewport.midY)
            }
        }
        let rect = host.engine.viewRect(for: node.frame, group: node.scrollGroup)
        let tap = try #require(host.metalView.onPointerTap)
        try #require(tap(Point2D(x: rect.midX, y: rect.midY)))
        await host.engine.waitUntilIdle()
    }

    func key(_ code: UInt16) async throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                                isARepeat: false, keyCode: code))
        host.metalView.keyDown(with: event)
        await host.engine.waitUntilIdle()
    }
}

extension ProcessModuleTests {
    @MainActor @Test(KoreanUI()) func swiftalScanTraceKeyboardMouseAndAX() async throws {
        var screen = try PanelFixtures.processScreen()
        let tree = try #require(screen.tree)
        let node = try #require(tree.nodes[5102])
        // The fixture's hand-written SCAN tokens and tree start dates use different epochs.
        screen.topProcesses[1].startToken = node.startToken
        let changes = Signal(SwiftalProcessPanelState())
        let harness = try await ProcessHarness(screen, actions: .init(onProcessChange: { changes.value = $0 }))
        let host = harness.host
        let sort = try harness.child("process.sort.cpu")
        #expect(sort.accessibilityRole() == .radioButton && sort.isAccessibilitySelected())
        host.setFocus(id: "process.sort.cpu")
        try await harness.key(48)
        #expect(host.focusedID == "process.sort.memory")
        try await harness.key(49)
        #expect(changes.value.metric == .memory)
        try await harness.press("process.sort.disk")
        #expect(harness.value.metric == .disk)
        try await harness.tap("process.sort.cpu")
        #expect(harness.value.metric == .cpu)
        #expect(try harness.child("process.tab.scan").isAccessibilitySelected())
        #expect(try harness.child("process.tab.orphan").accessibilityLabel()?.contains("2") == true)
        let id = "process.5102." + (node.startToken ?? "")
        let scan = try harness.child(id)
        #expect(scan.accessibilityRole() == .button)
        #expect(scan.accessibilityLabel() == PanelData(screen).processRows[1].accessibilityLabel)
        #expect(scan.accessibilityHelp() == L10n.text("scan.hint"))
        host.setFocus(id: id)
        try await harness.key(36)
        #expect(harness.value.tab == .trace && harness.value.selected == node.identity)
        let rowID = "process.tree." + node.identity
        let row = try harness.child(rowID)
        #expect(row.isAccessibilitySelected() && row.accessibilityRole() == .button)
        #expect(row.accessibilityLabel()?.contains("swift-frontend") == true)
        #expect(try harness.child("process.inspector").accessibilityLabel()?.contains("PID 5102") == true)
        await Task.yield()
        #expect(host.focusedID == rowID)
        try await harness.key(123)
        let group = try #require(tree.nodes[5100]).identity + "/group/swift-frontend"
        #expect(harness.value.selected == group)
        host.setFocus(id: "process.tree." + group)
        try await harness.key(123)
        #expect(!harness.value.expanded.contains(group))
        try await harness.key(124)
        #expect(harness.value.expanded.contains(group))
        try await harness.press(rowID)
        #expect(harness.value.selected == node.identity)
        host.setFocus(id: "process.tree." + group)
        try await harness.key(125)
        #expect(harness.value.selected == node.identity)
        host.setFocus(id: rowID)
        try await harness.key(126)
        #expect(harness.value.selected == group)
        let session = "session/" + (try #require(tree.nodes[401])).identity
        try await harness.press("process.filter." + session)
        #expect(harness.value.filter == session && harness.value.selected == nil)
        #expect(try harness.child("process.filter." + session).isAccessibilitySelected())
        try await harness.press("process.tab.scan")
        try await harness.tap(id)
        #expect(harness.value.selected == node.identity && changes.value.tab == .trace)
        try await harness.press("process.tab.scan")
        try await harness.press("process.4821.649996400")
        #expect(harness.value.selected == nil, "stale token must not select a reused PID")
    }

    @MainActor @Test func swiftalAlertControlsAndPersistedThreshold() async throws {
        let suite = "cydeck.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("trace", forKey: "processTab")
        defaults.set(true, forKey: "originAlerts")
        defaults.set(-10, forKey: ThresholdStepper.key(.memory))
        let screen = try PanelFixtures.processScreen()
        let harness = try await ProcessHarness(screen, defaults: defaults)
        let host = harness.host
        #expect(defaults.double(forKey: ThresholdStepper.key(.memory)) == 256)
        let slider = try harness.child("process.threshold")
        #expect(slider.accessibilityRole() == .slider)
        #expect(slider.accessibilityLabel() == L10n.text("alerts.threshold", "CPU"))
        #expect(slider.accessibilityValue() as? String == "85 " + L10n.text("unit.percent"))
        host.setFocus(id: "process.threshold")
        for (code, expected) in [(124, 90), (126, 95), (123, 90), (125, 85)] {
            try await harness.key(UInt16(code))
            #expect(harness.value.threshold == Double(expected))
        }
        #expect(slider.accessibilityPerformIncrement())
        #expect(harness.value.threshold == 90)
        #expect(slider.accessibilityPerformDecrement())
        #expect(harness.value.threshold == 85)
        await host.engine.waitUntilIdle()
        try await harness.tap("process.increase")
        #expect(OriginAlertRule.current(defaults)?.threshold == 90)
        try await harness.press("process.sort.memory")
        #expect(harness.value.threshold == 256)
        let memorySlider = try harness.child("process.threshold")
        #expect(memorySlider.accessibilityPerformIncrement())
        #expect(harness.value.threshold == 512)
        #expect(defaults.double(forKey: ThresholdStepper.key(.memory)) == 512)
        let updatedRule = try #require(OriginAlertRule.current(defaults))
        #expect(updatedRule.metric == .memory)
        #expect(updatedRule.threshold == 512 * 1_048_576)
        let toggle = try harness.child("process.alerts")
        #expect(toggle.accessibilityRole() == .checkBox && toggle.isAccessibilitySelected())
        host.setFocus(id: "process.alerts")
        try await harness.key(49)
        #expect(!harness.value.alerts && OriginAlertRule.current(defaults) == nil)
        let pinned = try await ProcessHarness(screen, process: .init(tab: .trace))
        try await pinned.tap("process.alerts")
        #expect(pinned.value.alerts)
    }

    @MainActor @Test func swiftalTreeExpansionAndGPUScroll() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let processes = (1...32).map { index in
            ProcessTree.FixtureProcess(pid: Int32(100 + index), ppid: 1, name: "node-very-long-name-\(index)",
                                       started: now - 60, cpuPercent: Double(33 - index))
        }
        var screen = try PanelFixtures.processScreen()
        screen.tree = ProcessTree(fixture: processes, sessions: [], at: now)
        for width: CGFloat in [320, 380] {
            let harness = try await ProcessHarness(screen, width: width, process: .init(tab: .trace, expanded: []))
            let host = harness.host
            let collapsed = host.scrollContentHeight
            let button = try harness.child("process.disclose.unknown")
            #expect(button.accessibilityRole() == .button)
            #expect(button.accessibilityLabel()?.contains(L10n.text("tree.expand")) == true)
            try await harness.press("process.disclose.unknown")
            #expect(host.scrollContentHeight > collapsed + 240)
            let scene = try #require(host.engine.latestScene)
            let rows = scene.accessibilityNodes.filter { $0.identifier?.hasPrefix("process.tree.1") == true }
            try #require(rows.count == 32)
            #expect(rows.allSatisfy { $0.frame.x >= 28 && $0.frame.maxX <= Float(width) - 28 && $0.frame.height >= 20 })
            #expect(scene.textRuns.filter { $0.text.contains("node-very-long-name") && $0.truncationMode == .middle }.count == 32)
            let passes = host.engine.layoutPassCount
            for row in rows {
                host.setScrollOffsetY(row.frame.midY - scene.scrollViewport.midY)
                #expect(row.visibleFrame(scrollOffsetY: host.scrollOffsetY).height > 0)
            }
            host.scrollBy(deltaY: host.scrollOverflow)
            #expect(host.scrollOffsetY == host.scrollOverflow)
            await host.engine.waitUntilIdle()
            #expect(host.engine.layoutPassCount == passes)
            try await harness.tap("process.disclose.unknown")
            #expect(host.scrollContentHeight == collapsed)
        }
    }
}
