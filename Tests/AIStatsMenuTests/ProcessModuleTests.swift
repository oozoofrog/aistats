import Foundation
import SwiftUI
@_spi(Fixtures) @testable import StatsCore
import Testing
@testable import AIStatsMenu

struct ProcessModuleTests {
    @MainActor @Test func expandedTraceRowsExtendTheCRTPanelScrollRange() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let processes = (1...32).map { index in
            ProcessTree.FixtureProcess(pid: Int32(100 + index), ppid: 1, name: "node-\(index)",
                                       started: now.addingTimeInterval(-60), cpuPercent: Double(33 - index))
        }
        let tree = ProcessTree(fixture: processes, sessions: [], at: now)
        try #require(tree.unknown.count == processes.count)
        for width: CGFloat in [264, 324] {
            func height(fixture: Bool) -> CGFloat {
                NSHostingView(rootView: ProcessTreeView(tree: tree, metric: .cpu, narrow: width < 300)
                    .environment(\.panelCRTActive, true)
                    .environment(\.fixtureRender, fixture)
                    .frame(width: width).fixedSize(horizontal: false, vertical: true)).fittingSize.height
            }
            #expect(height(fixture: false) > height(fixture: true) + 240)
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
        let suite = "aistats.tests.\(UUID().uuidString)"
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
        #expect(ProcessTreeView.leaders(tree).cpu == 4821 && ProcessTreeView.leaders(tree).memory == 4821)
    }

    @Test(KoreanUI()) func revealOpensThePathToAScanRow() throws {
        let tree = try #require(try PanelFixtures.processScreen().tree)
        func id(_ pid: Int32) -> String { try! #require(tree.nodes[pid]).identity }
        let node = try #require(ProcessTreeView.reveal(4821, in: tree, metric: .cpu))
        #expect(node.expand == ["agents", id(400)] && node.select == id(4821))
        let grouped = try #require(ProcessTreeView.reveal(5102, in: tree, metric: .cpu))
        #expect(grouped.expand == ["agents", id(500), id(5100), id(5100) + "/group/swift-frontend"] && grouped.select == id(5102))
        #expect(try #require(ProcessTreeView.reveal(601, in: tree, metric: .cpu)).expand == ["unknown", id(600)])
        #expect(try #require(ProcessTreeView.reveal(700, in: tree, metric: .cpu)).expand == ["unknown", "other"])
        #expect(ProcessTreeView.reveal(88, in: tree, metric: .cpu) == nil, "WindowServer is not in the user's tree")
        #expect(originReasonText("walk_limit") == "상위 프로세스 추적 한도 도달" && originReasonText(nil) == "상위 프로세스를 확인할 수 없음")
    }
}
