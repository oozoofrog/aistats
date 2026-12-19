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
    static let languages = L10n.Language.allCases

    private func tableURL(_ language: String) throws -> URL {
        let bundle = try #require(PanelFonts.shared.bundle)
        let resources = try #require(bundle.resourceURL)
        // SwiftPM may lowercase region suffixes of processed `.lproj` directories.
        let url = [language, language.lowercased()].map { resources.appendingPathComponent("\($0).lproj/Localizable.strings") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        return try #require(url, "\(language).lproj is not bundled")
    }

    private func table(_ language: String) throws -> [String: String] {
        let data = try Data(contentsOf: tableURL(language))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try #require(plist as? [String: String])
    }

    private func expectEnglish(_ text: String) {
        #expect(!text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }, "Unexpected Hangul in \(text)")
    }

    static func formats(_ value: String) -> [String] {
        value.matches(of: #/%(?:%|@|(?:\d+\$)?(?:\.\d+)?[lduf]+)/#).map { String($0.output) }
    }

    @Test func bundledTranslationsMatch() throws {
        let en = try table("en")
        #expect(en.count == 419)
        #expect(en["update.cubeHint"] != nil)
        en.values.forEach(expectEnglish)
        for language in Self.languages {
            let values = try table(language.rawValue)
            // A duplicated key would silently collapse in the dictionary; count the raw entries too.
            let raw = try String(contentsOf: tableURL(language.rawValue), encoding: .utf8)
            #expect(raw.split(separator: "\n").filter { $0.hasPrefix("\"") }.count == en.count, "\(language)")
            #expect(Set(values.keys) == Set(en.keys), "\(language)")
            for (key, value) in en {
                let localized = try #require(values[key], "\(language) is missing \(key)")
                #expect(!localized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(language) \(key)")
                #expect(Self.formats(value) == Self.formats(localized), "\(language) \(key)")
                #expect(L10n.withLocale(language.rawValue) { L10n.text(key) } == localized, "\(language) \(key)")
            }
        }
    }

    /// The app declares every bundled table, so macOS offers each language to the menu-bar app.
    @Test func infoPlistDeclaresEveryLanguage() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Info.plist")
        let plist = try #require(NSDictionary(contentsOf: url))
        #expect(plist["CFBundleLocalizations"] as? [String] == Self.languages.map(\.rawValue))
    }

    @Test(arguments: [
        ("en-US", .en), ("en-GB", .en), ("ko-KR", .ko), ("ja-JP", .ja), ("ja", .ja),
        ("zh-Hans-CN", .zhHans), ("zh-CN", .zhHans), ("zh-SG", .zhHans), ("zh-Hans", .zhHans), ("zh", .zhHans),
        ("zh-Hans-HK", .zhHans), ("zh-Hant-TW", .zhHant), ("zh-TW", .zhHant), ("zh_TW", .zhHant), ("zh-HK", .zhHant),
        ("zh-MO", .zhHant), ("zh-Hant", .zhHant), ("zh-Hant-CN", .zhHant), ("de-DE", .de), ("de-AT", .de), ("de-CH", .de),
        ("fr-FR", .fr), ("fr-CA", .fr), ("es-MX", .es), ("es-ES", .es), ("es-419", .es), ("pl-PL", .pl), ("pl", .pl),
        ("pt-BR", .ptBR), ("pt-PT", .ptBR), ("pt", .ptBR), ("it-IT", .it), ("it-CH", .it), ("nl-NL", .en), ("sv", .en), ("", .en),
    ] as [(String, L10n.Language)])
    func regionalIdentifiersResolve(identifier: String, expected: L10n.Language) {
        #expect(L10n.Language(identifier) == expected)
        #expect(L10n.withLocale(identifier) { L10n.language } == expected)
    }

    /// Background work re-enters `L10n.withLocale(language.rawValue)`, so every raw value must map back to itself.
    @Test func rawValuesRoundTrip() {
        for language in Self.languages {
            #expect(L10n.Language(language.rawValue) == language)
            #expect(L10n.Language(rawValue: language.rawValue) == language)
            #expect(L10n.withLocale(language.rawValue) { L10n.locale } == language.locale)
        }
        #expect(Set(Self.languages.map(\.locale.identifier)).count == Self.languages.count)
    }

    /// Strings left identical to English are limited to universal tokens plus each language's true cognates,
    /// and non-Latin tables only keep Latin words from the universal technical vocabulary.
    @Test(arguments: L10n.Language.allCases.filter { $0 != .en })
    func noLeftoverEnglish(language: L10n.Language) throws {
        let en = try table("en"), ko = try table("ko"), values = try table(language.rawValue)
        let universal = Set(en.keys.filter { en[$0] == ko[$0] })
        let identical = Set(en.keys.filter { en[$0] == values[$0] }).subtracting(universal)
        let unexpected = identical.subtracting(Self.cognates[language, default: []]).sorted()
        #expect(unexpected.isEmpty, "\(language) keeps English: \(unexpected.map { "\($0)=\(en[$0] ?? "")" })")
        guard [.ko, .ja, .zhHans, .zhHant].contains(language) else { return }
        for (key, value) in values {
            let words = Set(value.matches(of: #/[A-Za-z]{3,}/#).map { String($0.output) })
            let stray = words.subtracting(Self.universalWords).sorted()
            #expect(stray.isEmpty, "\(language) \(key): \(stray)")
        }
    }

    static let universalWords: Set<String> = [
        "Cydeck", "cydeck", "macOS", "CPU", "GPU", "MEM", "RAM", "DRAM", "SSD", "PID", "HUD", "CRT", "ICE", "Ray", "MCP", "CLI", "API",
        "GitHub", "Claude", "Desktop", "launchd", "SIGTERM", "SIGKILL", "TCC", "SCAN", "TRACE", "PROC", "AGT", "SYS",
        "Tab", "Shift", "Mac", "MiB", "GiB", "proc", "pid", "rusage", "phys", "footprint", "Applications", "backups", "DISK", "NET", "TOP",
    ]

    /// Keys whose value is spelled the same as English in a language's own vocabulary: code names and SI symbols
    /// shared by every Latin-script table, plus true cognates (de „Panel“, fr « Total », es „Audio“, it „Backup“…).
    static let cognates: [L10n.Language: Set<String>] = {
        let symbols: Set = ["orphan.badge", "process.traceShort", "inspector.trace", "time.seconds", "lock.auto"]
        return [
            .de: symbols.union(["agent.name", "fault.normal", "ice.standard", "implant.audio", "implant.bus", "implant.optics",
                                "lock.panel", "memory.swap", "section.system", "stratum.system", "style.minimal", "tree.filter"]),
            .fr: symbols.union(["agent.name", "anatomy.implants", "fault.normal", "ice.standard", "implant.audio", "implant.bus",
                                "memory.swap", "metric.total", "section.agents", "stratum.agents", "style.minimal",
                                "tree.total", "tree.totalValue"]),
            .es: symbols.union(["fault.normal", "implant.audio", "implant.bus", "lock.panel", "metric.total", "time.days",
                                "tree.total", "tree.totalValue", "unit.mib"]),
            .pl: symbols.union(["agent.name", "ice.standard", "lock.panel", "section.system", "stratum.system", "time.days"]),
            .ptBR: symbols.union(["fault.normal", "memory.swap", "metric.total", "time.days", "tree.total", "tree.totalValue",
                                  "unit.mib"]),
            .it: symbols.union(["agent.backup", "ice.standard", "implant.audio", "implant.bus", "memory.swap", "orphan.cpu"]),
        ]
    }()

    @Test func languageSelectionIsScoped() {
        let initial = L10n.language
        L10n.withLocale("ko-KR") {
            #expect(ProcessTab.scan.title == "SCAN 상위")
            #expect(L10n.withLocale("nl-NL") { ProcessTab.scan.title } == "SCAN TOP")
            #expect(L10n.withLocale("ja-JP") { L10n.language } == .ja)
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
    @Test(arguments: L10n.Language.allCases, [CGFloat(320), 380])
    func expandedControlsFitInPanel(language: L10n.Language, width: CGFloat) throws {
        try L10n.withLocale(language.rawValue) {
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
            #expect(sheet.textRuns.contains { $0.text == L10n.text("style.minimal") })
            for (scene, nodes) in all {
                for node in nodes {
                    #expect(node.frame.x >= 0 && node.frame.maxX <= Float(width))
                    let run = try #require(scene.textRuns.first { $0.frame.midY == node.frame.midY && $0.frame.x >= node.frame.x
                        && $0.frame.maxX <= node.frame.maxX })
                    let measured = CoreTextMeasurer.shared.measure(run.text, font: run.font)
                    #expect(measured.width <= run.frame.width + 1, "\(language) \(run.text) at \(width)")
                }
            }
        }
    }

    /// Single-line runs built from this language's table: the literal text around each format specifier.
    /// Fixture data (`fixture.*`, process names, paths) is free to tail-truncate.
    private func localizedFragments(_ language: L10n.Language) throws -> [String] {
        let separators = CharacterSet.whitespaces.union(.punctuationCharacters).union(.symbols)
        return try table(language.rawValue).filter { !$0.key.hasPrefix("fixture.") }.values.flatMap { value in
            value.split(separator: #/%(?:%|@|(?:\d+\$)?(?:\.\d+)?[lduf]+)/#).map {
                $0.trimmingCharacters(in: separators)
            }
        }.filter { $0.count >= 2 }
    }

    /// Every stratum (`Z0` internal and the IMPLANTS aperture with its CORE return reticle, `Z1` on each tab,
    /// `Z2 AGT`), the CFG sheet and both HUD styles stay inside the panel, and no localized single-line run
    /// needs more width than its frame at its rendered (possibly fitted) size.
    @MainActor @Test(arguments: L10n.Language.allCases, [CGFloat(320), 380])
    func panelAndHUDFit(language: L10n.Language, width: CGFloat) throws {
        let fragments = try localizedFragments(language)
        let en = try table("en"), values = try table(language.rawValue)
        // English text that this language translates must never reach a render (e.g. a canvas drawn outside the locale scope).
        let leaks = language == .en ? [] : Set(en.filter { $0.value.count >= 4 && !$0.key.hasPrefix("fixture.") }.values)
            .subtracting(values.values)
        try L10n.withLocale(language.rawValue) {
            func check(_ runs: [TextRun], within bounds: Float, _ context: String) {
                for run in runs {
                    #expect(run.frame.x >= 0 && run.frame.maxX <= bounds, "\(language) \(context): \(run.text) at \(width)")
                    #expect(!leaks.contains(run.text), "\(language) \(context): untranslated \"\(run.text)\"")
                    let localized = fragments.compactMap { run.text.range(of: $0) }
                    guard !localized.isEmpty else { continue }
                    if run.lineLimit == 1 {
                        // Data after the localized text (device names, paths) may tail-truncate; the localized text may not.
                        let end = localized.map(\.upperBound).max()!
                        let measured = CoreTextMeasurer.shared.measure(String(run.text[..<end]), font: run.font).width
                        #expect(measured <= run.frame.width + 1,
                                "\(language) \(context): \"\(run.text)\" needs \(measured) of \(run.frame.width) at \(width)")
                    } else if let limit = run.lineLimit {
                        let lines = CoreTextMeasurer.shared.measure(run.text, font: run.font, maxWidth: run.frame.width,
                                                                    lineLimit: nil, truncationMode: .tail)
                        let allowed = CoreTextMeasurer.shared.measure(run.text, font: run.font, maxWidth: run.frame.width,
                                                                      lineLimit: limit, truncationMode: .tail)
                        #expect(lines.height <= allowed.height + 1, "\(language) \(context): \"\(run.text)\" wraps past \(limit) lines at \(width)")
                    }
                }
            }
            var screen = try PanelFixtures.screen()
            screen.sample?.battery = nil
            var process = try PanelFixtures.processScreen()
            process.menuBarOptions.metrics = MenuBarMetric.allCases
            process.overlayOptions.isEnabled = true
            process.launchAtLogin.offerSettings = true
            var bodies: [(String, SwiftalPanelState)] = []
            for mode in [AnatomyMode.internal, .implants] {
                bodies.append(("Z0 \(mode)", SwiftalPanelState(data: PanelData(screen), size: CGSize(width: width, height: S.panelHeight),
                                                               anatomyMode: mode, implantBlend: mode == .implants ? 1 : 0,
                                                               stratum: .system, pinnedPhase: 0)))
            }
            for tab in ProcessTab.allCases {
                var state = SwiftalPanelState(data: PanelData(process), size: CGSize(width: width, height: S.panelHeight),
                                              stratum: .processes, pinnedPhase: 0)
                state.processState.tab = tab
                if tab == .trace { state.processState.reveal(4821, token: process.tree?.nodes[4821]?.startToken, in: process.tree) }
                bodies.append(("Z1 \(tab)", state))
            }
            bodies.append(("Z2", SwiftalPanelState(data: PanelData(process), size: CGSize(width: width, height: S.panelHeight),
                                                   stratum: .agents, pinnedPhase: 0)))
            bodies.append(("CFG", SwiftalPanelState(data: PanelData(process), size: CGSize(width: width, height: S.panelHeight),
                                                    stratum: .system, showSettingsSheet: true, pinnedPhase: 0)))
            for (context, state) in bodies {
                let root = SwiftalMainPanelView(state: state, streams: .init(state.data.screen))
                let scene = SwiftalEngine(root: root, viewport: .init(width: Float(width), height: Float(S.panelHeight))).buildSceneSync()
                check(scene.textRuns, within: Float(width), context)
                if context == "Z0 implants" {
                    #expect(scene.textRuns.contains { $0.text == L10n.text("anatomy.coreReturn") }, "\(language) CORE reticle")
                }
            }
            for style in OverlayStyle.allCases {
                screen.overlayOptions.style = style
                let presentation = OverlayPresentation(screen: screen, agentActiveRecently: true, options: .init())
                let state = SwiftalOverlayState(presentation: presentation, theme: Theme(), availableWidth: width)
                let scene = SwiftalEngine(root: SwiftalOverlayHUDView(state: state), viewport: state.viewport).buildSceneSync()
                check(scene.textRuns, within: state.viewport.width, "HUD \(style)")
                #expect(scene.textRuns.allSatisfy { $0.frame.y >= 0 && $0.frame.maxY <= state.viewport.height }, "\(language) HUD \(style)")
            }
        }
    }
}
