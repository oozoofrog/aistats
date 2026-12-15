import AppKit
import Testing
import Swiftal
@testable import CydeckMenu

struct KoreanUI: TestTrait, TestScoping {
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        try await L10n.withLocale("ko", function)
    }
}

struct LocalizationTests {
    private func table(_ language: String) throws -> [String: String] {
        let bundle = try #require(PanelFonts.shared.bundle)
        let resources = try #require(bundle.resourceURL)
        let data = try Data(contentsOf: resources.appendingPathComponent("\(language).lproj/Localizable.strings"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try #require(plist as? [String: String])
    }

    private func expectEnglish(_ text: String) {
        #expect(!text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }, "Unexpected Hangul in \(text)")
    }

    @Test func bundledTranslationsMatch() throws {
        let en = try table("en")
        let ko = try table("ko")
        #expect(!en.isEmpty)
        #expect(en.keys == ko.keys)
        func formats(_ value: String) -> [String] {
            value.matches(of: #/%(?:%|@|(?:\d+\$)?(?:\.\d+)?[lduf]+)/#).map { String($0.output) }
        }
        for (key, value) in en {
            let korean = try #require(ko[key])
            expectEnglish(value)
            #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(key)")
            #expect(!korean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(key)")
            #expect(formats(value) == formats(korean), "\(key)")
            #expect(L10n.withLocale("en") { L10n.text(key) } == value)
            #expect(L10n.withLocale("ko") { L10n.text(key) } == korean)
        }
    }

    @Test func languageSelectionIsScoped() {
        let initial = L10n.language
        L10n.withLocale("ko-KR") {
            #expect(ProcessTab.scan.title == "SCAN 상위")
            #expect(L10n.withLocale("fr-CA") { ProcessTab.scan.title } == "SCAN TOP")
            #expect(ProcessTab.scan.title == "SCAN 상위")
        }
        #expect(L10n.language == initial)
    }

    @Test func englishPresentations() throws {
        try L10n.withLocale("en") {
            #expect(ProcessTab.allCases.map(\.title) == ["SCAN TOP", "TRACE ORIGIN", "ORPHAN"])
            for screen in try [PanelFixtures.screen(), PanelFixtures.processScreen(), PanelFixtures.cyberpsychosisScreen()] {
                let panel = PanelData(screen)
                let hud = OverlayPresentation(screen: screen, agentActiveRecently: true, options: .init())
                let status = StatusPresentation(sample: screen.sample, options: .init(metrics: MenuBarMetric.allCases),
                    glyphs: .init(activity: true, warning: true), agentCount: screen.agents.count)
                var labels = [panel.strain.helpText, panel.strain.accessibilityLabel, hud.telemetry, L10n.text("hud.help"),
                              status.title, status.tooltip, status.accessibilityLabel]
                labels += panel.warnings.map(\.text) + panel.processRows.map(\.accessibilityLabel)
                labels += panel.processRows.compactMap(\.faultText) + hud.cells.map(\.spoken)
                labels += screen.terminations.map(\.message)
                if let report = screen.orphans { labels.append(OrphanCoverage.text(report)) }
                for id in MetricID.allCases {
                    labels.append(panel.label(id).name)
                    labels += panel.inspectorLines(id)
                    for metric in [panel.display(id), hud.cutaway.components[id]].compactMap({ $0 }) {
                        labels += [metric.reading, metric.detail, metric.compactReading ?? ""]
                    }
                }
                labels.forEach(expectEnglish)
                #expect(panel.label(.cpu).name == "Processor")
                #expect(panel.inspectorLines(.cpu).joined().contains("P-cores"))
                #expect(status.tooltip.contains("Load"))
            }
        }
    }

    @MainActor @Test(arguments: [CGFloat(380), 320])
    func englishPanelAndHUD(width: CGFloat) throws {
        try L10n.withLocale("en") {
            var screen = try PanelFixtures.screen()
            screen.sample?.battery = nil
            // Every body the panel can mount: the three strata (Z1 with its process fixtures) and the CFG sheet.
            var process = try PanelFixtures.processScreen()
            process.menuBarOptions.metrics = MenuBarMetric.allCases
            process.overlayOptions.isEnabled = true
            let bodies: [(PanelStratum, Bool)] = PanelStratum.allCases.map { ($0, false) } + [(.system, true)]
            for (stratum, sheet) in bodies {
                var state = SwiftalPanelState(data: PanelData(stratum == .system && !sheet ? screen : process),
                                              size: CGSize(width: width, height: S.panelHeight),
                                              stratum: stratum, showSettingsSheet: sheet, pinnedPhase: 0)
                state.processState.tab = .trace
                state.processState.reveal(4821, token: process.tree?.nodes[4821]?.startToken, in: process.tree)
                let root = SwiftalMainPanelView(state: state, streams: .init(state.data.screen))
                let result = try SwiftalSnapshot.render(root: root, viewport: .init(width: Float(width), height: Float(S.panelHeight)))
                let image = result.image
                for run in result.scene.textRuns {
                    expectEnglish(run.text)
                    #expect(run.frame.x >= 0 && run.frame.maxX <= Float(width), "\(run.text) in \(stratum) sheet \(sheet)")
                }
                #expect(image.width == Int(width * 2))
                #expect(image.height == Int(S.panelHeight * 2))
            }

            for style in OverlayStyle.allCases {
                screen.overlayOptions.style = style
                let presentation = OverlayPresentation(screen: screen, agentActiveRecently: true, options: .init())
                let state = SwiftalOverlayState(presentation: presentation, theme: Theme(), availableWidth: width)
                let viewport = state.viewport
                let result = try SwiftalSnapshot.render(root: SwiftalOverlayHUDView(state: state), viewport: viewport)
                #expect(result.image.width == Int(width * 2))
                let runs = result.scene.textRuns
                // Always-draggable HUD: no Lock button and no grip dots.
                #expect(!runs.contains { $0.text == "Lock" || $0.text.contains("⠿") })
                let button = try #require(result.scene.accessibilityNodes.first { $0.identifier == "cydeck.overlay" })
                #expect(button.role == .button && button.help == L10n.text("hud.help"))
                for run in runs {
                    expectEnglish(run.text)
                    #expect(run.frame.x >= 0 && run.frame.maxX <= viewport.width, "\(run.text)")
                    #expect(run.frame.y >= 0 && run.frame.maxY <= viewport.height, "\(run.text)")
                }
            }
        }
    }
}

extension LocalizationTests {
    @Test(arguments: ["ko", "en"], [CGFloat(320), 380])
    func expandedControlsFitInPanel(language: String, width: CGFloat) throws {
        try L10n.withLocale(language) {
            var screen = try PanelFixtures.screen()
            screen.menuBarOptions.metrics = MenuBarMetric.allCases
            screen.overlayOptions.isEnabled = true
            screen.launchAtLogin.offerSettings = true
            // Settings controls live on the CFG sheet and agent actions on `Z2 AGT`; each is checked where it mounts.
            func scene(_ stratum: PanelStratum, sheet: Bool) -> RenderScene {
                let state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: width, height: 760),
                                              stratum: stratum, showSettingsSheet: sheet, pinnedPhase: 0)
                let root = SwiftalMainPanelView(state: state, streams: .init(screen))
                return SwiftalEngine(root: root, viewport: .init(width: Float(width), height: 760)).buildSceneSync()
            }
            let sheet = scene(.system, sheet: true), agents = scene(.agents, sheet: false)
            let all = [(sheet, "cydeck."), (agents, "agent.action.")].map { scene, prefix in
                (scene, scene.accessibilityNodes.filter { $0.focusID?.hasPrefix(prefix) == true })
            }
            let nodes = all.flatMap(\.1)
            #expect(nodes.contains { $0.label == L10n.text("settings.login") })
            #expect(nodes.contains { $0.label == L10n.text("login.settings") })
            #expect(nodes.contains { $0.label == L10n.text("settings.hud") })
            #expect(!nodes.contains { $0.focusID == "cydeck.overlayMove" })
            #expect(sheet.textRuns.contains { $0.text == (language == "ko" ? "미니멀" : "Minimal") })
            for (scene, nodes) in all {
                for node in nodes {
                    #expect(node.frame.x >= 0 && node.frame.maxX <= Float(width))
                    let run = try #require(scene.textRuns.first { $0.frame.midY == node.frame.midY && $0.frame.x >= node.frame.x
                        && $0.frame.maxX <= node.frame.maxX })
                    let measured = CoreTextMeasurer.shared.measure(run.text, font: run.font)
                    #expect(measured.width <= run.frame.width + 1, "\(run.text) at \(width)")
                }
            }
        }
    }
}
