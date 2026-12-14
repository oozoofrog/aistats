import SwiftUI
import Testing
import enum Swiftal.SwiftalSnapshot
@testable import AIStatsMenu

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
                var labels = [panel.strain.helpText, panel.strain.accessibilityLabel, hud.telemetry, hud.lockTitle,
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

    @available(macOS 15, *)
    private struct CheckTruncation: TextRenderer {
        func draw(layout: Text.Layout, in context: inout GraphicsContext) {
            #expect(!layout.isTruncated)
            for line in layout { context.draw(line) }
        }
    }

    @MainActor @Test(arguments: [CGFloat(380), 320])
    func englishPanelAndHUD(width: CGFloat) throws {
        try L10n.withLocale("en") {
            var screen = try PanelFixtures.screen()
            screen.sample?.battery = nil
            let data = PanelData(screen)
            let exposure = Exposure()
            let host = HostMotion(host: "fixture", clock: AnimationClock(time: { 0 }))
            host.expose(exposure, data: data)
            defer {
                exposure.invalidate()
                host.pause(closing: true)
            }
            let content = PanelContent(data: data, theme: Theme(), size: CGSize(width: width, height: S.panelHeight),
                decoration: DecorationContext(host: "fixture", exposure: exposure, usesCanvas: true), cells: host.cells,
                perform: { _, _ in }, refreshRegistrations: {}, confirm: { _ in })
            let panel = PanelView(content: content, fixtureScrollOffset: 0, processPin: .init(tab: .scan))
                .environment(\.locale, L10n.locale)
            let renderer = ImageRenderer(content: Group {
                if #available(macOS 15, *) { panel.textRenderer(CheckTruncation()) }
                else { panel }
            })
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.width == Int(width * 2))
            #expect(image.height == Int(S.panelHeight * 2))

            for style in OverlayStyle.allCases {
                screen.overlayOptions.style = style
                let presentation = OverlayPresentation(screen: screen, agentActiveRecently: true, options: .init())
                let state = SwiftalOverlayState(presentation: presentation, theme: Theme(), unlocked: true, availableWidth: width)
                let viewport = state.viewport
                let result = try SwiftalSnapshot.render(root: SwiftalOverlayHUDView(state: state), viewport: viewport)
                #expect(result.image.width == Int(width * 2))
                let runs = result.scene.textRuns
                let lock = try #require(runs.first { $0.text == "Lock" })
                #expect(lock.frame.width <= 40 && lock.frame.height <= 26)
                for run in runs {
                    expectEnglish(run.text)
                    #expect(run.frame.x >= 0 && run.frame.maxX <= viewport.width, "\(run.text)")
                    #expect(run.frame.y >= 0 && run.frame.maxY <= viewport.height, "\(run.text)")
                }
            }
        }
    }
}
