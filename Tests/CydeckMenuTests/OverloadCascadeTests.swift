import AppKit
import CydeckCore
import Swiftal
import Testing
@testable import CydeckMenu

// 4-stage multi-device cascade (`CPU · GPU · MEM · DISK · NET`) and the CFG `ICE Shield`.
extension CyberStrainTests {
    private static let cascadeCanvas = CGSize(width: 140, height: 196)

    /// `count` devices critical, in cascade device order.
    private static func faults(_ count: Int, _ fault: ComponentFault = .critical) -> [MetricID: ComponentFault] {
        Dictionary(uniqueKeysWithValues: OverloadCascade.devices.prefix(count).map { ($0, fault) })
    }

    private static func schematic(_ screen: ScreenSnapshot, faults: [MetricID: ComponentFault]? = nil,
                                  ice: ICEShieldLevel, options: DisplayOptions = .init(),
                                  empEpoch: Double? = nil) -> [RenderPrimitive] {
        let data = PanelData(screen)
        var readings = CutawayReadings(screen, strain: data.strain, options: options, metrics: data.metrics)
        if let faults { readings.faults = faults }
        let scene = SwiftalMacSchematic(layout: MacAnatomyLayout(screen.hardware.formFactor), readings: readings,
                                        selection: .cpu, options: options, phase: SparkGeometry.restingPhase,
                                        proceduralSparks: true, empEpoch: empEpoch,
                                        strainTier: data.strain.tier, strainScore: data.strain.score, ice: ice)
        var out = PrimitiveEmitter(bounds: Rect2D(CGRect(origin: .zero, size: cascadeCanvas)))
        scene.draw(&out, size: cascadeCanvas)
        return out.primitives
    }

    private static func count(_ primitives: [RenderPrimitive], _ kinds: Set<GPUProceduralEffect>) -> Int {
        primitives.filter { $0.effect.map { kinds.contains($0.kind) } ?? false }.count
    }

    @MainActor @Test func iceShieldPersistsRoundTripsAndDefaultsToStandard() throws {
        let suite = "ice." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        #expect(ICEShieldLevel.load(from: defaults) == .standard)
        let model = AppModel(directory: directory, defaults: defaults)
        #expect(model.iceShield == .standard && model.screen.iceShield == .standard)
        for level in ICEShieldLevel.allCases {
            model.setICEShield(level)
            #expect(model.iceShield == level && defaults.string(forKey: ICEShieldLevel.defaultsKey) == level.rawValue)
            #expect(AppModel(directory: directory, defaults: defaults).iceShield == level)
        }
        defaults.set("bogus", forKey: ICEShieldLevel.defaultsKey)
        #expect(ICEShieldLevel.load(from: defaults) == .standard)
        #expect(ICEShieldLevel.allCases.map(\.multiplier) == [0, 0.5, 1, 1.65])
        #expect(L10n.withLocale("en") { ICEShieldLevel.allCases.map(\.title) } == ["SEAL", "DAMP", "STD", "RAW"])
        #expect(L10n.withLocale("ko") { ICEShieldLevel.allCases.map(\.title) } == ["차단", "완충", "표준", "직결"])
        #expect(L10n.withLocale("en") { L10n.text("settings.ice") } == "ICE Shield")
        #expect(L10n.withLocale("ko") { L10n.text("settings.ice") } == "ICE 완충")
    }

    @Test func cascadeEscalatesMonotonicallyAcrossFourStagesScaledByICE() throws {
        // Stage = simultaneously faulted internal devices, capped at 4; battery never counts.
        #expect(OverloadCascade(faults: [.battery: .critical]).stage == 0)
        #expect(OverloadCascade(faults: [.cpu: .warning, .battery: .critical]).stage == 1)
        let expected: [(bridges: Int, embers: Int, rim: Int, fury: Float, blackwall: Float, impact: Bool)] = [
            (0, 0, 0, 0, 0, false),         // 0 · calm
            (0, 0, 0, 0, 0, false),         // 1 · localized fault (die-only embers + glow)
            (1, 4, 0, 0, 0, false),         // 2 · dual cascade: bridge + bezel corner embers
            (2, 4, 2, 0.55, 0, false),      // 3 · systemic overload: chained bridges, fury, rim crackle
            (6, 4, 3, 0.95, 0.85, true),    // 4 · total meltdown: full network, Blackwall, impact
            (10, 4, 3, 0.95, 0.85, true),   // 5 devices: still stage 4, every pair bridged
        ]
        for (n, row) in expected.enumerated() {
            let vfx = OverloadVFX(OverloadCascade(faults: Self.faults(n)), ice: .standard, options: .init())
            #expect(vfx.stage == min(4, n))
            #expect(vfx.bridgeArcs == row.bridges && vfx.cornerEmbers == row.embers && vfx.rimArcs == row.rim, "n=\(n)")
            #expect(vfx.fury == row.fury && vfx.blackwall == row.blackwall && vfx.impact == row.impact, "n=\(n)")
        }
        // Monotonic in the stage for every ICE level, and in the ICE level for every stage.
        for ice in ICEShieldLevel.allCases {
            let ladder = (0...5).map { OverloadVFX(OverloadCascade(faults: Self.faults($0)), ice: ice, options: .init()) }
            for (a, b) in zip(ladder, ladder.dropFirst()) {
                #expect(b.bridgeArcs >= a.bridgeArcs && b.cornerEmbers >= a.cornerEmbers && b.rimArcs >= a.rimArcs, "\(ice)")
                #expect(b.fury >= a.fury && b.blackwall >= a.blackwall && b.intensity(1) >= a.intensity(1), "\(ice)")
            }
        }
        for n in 1...5 {
            let levels = ICEShieldLevel.allCases.map { OverloadVFX(OverloadCascade(faults: Self.faults(n)), ice: $0, options: .init()) }
            for (a, b) in zip(levels, levels.dropFirst()) {
                #expect(b.fury >= a.fury && b.blackwall >= a.blackwall && b.intensity(1) > a.intensity(1), "n=\(n)")
            }
        }
        let meltdown = OverloadCascade(faults: Self.faults(4))
        func vfx(_ ice: ICEShieldLevel, _ options: DisplayOptions = .init()) -> OverloadVFX { OverloadVFX(meltdown, ice: ice, options: options) }
        #expect(vfx(.damp).fury == 0.475 && vfx(.damp).blackwall == 0.425 && vfx(.raw).fury == 1 && vfx(.raw).blackwall == 1)
        #expect(vfx(.raw).intensity(1.3) > vfx(.standard).intensity(1.3) && vfx(.raw).intensity(1.3) < 2)
        // Critical severity raises the gain inside a stage, never the stage.
        let warned = OverloadVFX(OverloadCascade(faults: Self.faults(3, .warning)), ice: .standard, options: .init())
        let critical = OverloadVFX(OverloadCascade(faults: Self.faults(3)), ice: .standard, options: .init())
        #expect(warned.stage == critical.stage && critical.intensity(1) > warned.intensity(1))
        // Accessibility always wins over the ICE Shield.
        for options in [DisplayOptions(reduceMotion: true), DisplayOptions(increaseContrast: true)] {
            let gated = vfx(.raw, options)
            #expect(gated.cornerEmbers == 0 && gated.rimArcs == 0 && gated.bridgeArcs == 0, "\(options)")
            #expect(gated.fury == 0 && gated.blackwall == 0 && !gated.impact, "\(options)")
        }
        #expect(OverloadVFX.gridHeat(stage: 2, load: .normal) == 0.5 && OverloadVFX.gridHeat(stage: 3, load: .normal) == 0.85)
        #expect(DeckLoad.heatInk(0.5) == Ink.amber.rgba && DeckLoad.heatInk(1) == DeckLoad.deepCrimson)
        #expect(OverloadVFX.gridHeat(stage: 0, load: .cyberpsychosis) == 1 && OverloadVFX.gridHeat(stage: 0, load: .normal) == 0)
    }

    @Test func schematicCascadeBridgesDiesAndScalesWithTheICEShield() throws {
        let screen = try PanelFixtures.cyberpsychosisScreen()
        let layout = MacAnatomyLayout(screen.hardware.formFactor)
        let transform = layout.transform(in: Self.cascadeCanvas)
        func center(_ id: MetricID) throws -> CGPoint {
            let die = try #require(layout.components[id]?.first).applying(transform)
            return CGPoint(x: die.midX, y: die.midY)
        }
        func bridgeFrame(_ a: MetricID, _ b: MetricID) throws -> Rect2D {
            let p = try center(a), q = try center(b)
            return Rect2D(CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
                .insetBy(dx: -8, dy: -8))
        }
        var previousArcs = -1
        var previousEmber: Float = 0
        for n in 1...5 {
            let faults = Self.faults(n)
            let primitives = Self.schematic(screen, faults: faults, ice: .standard)
            let arcs = primitives.filter { $0.effect?.kind == .arc }
            let embers = primitives.filter { $0.effect?.kind == .ember }
            let cascade = OverloadCascade(faults: faults)
            if n == 1 {
                // Localized fault: embers on that one die only, no bolt anywhere.
                let dies = try #require(layout.components[.cpu]).count
                #expect(arcs.isEmpty && embers.count == dies)
            }
            for (a, b) in cascade.bridges where layout.components[a] != nil && layout.components[b] != nil {
                let frame = try bridgeFrame(a, b)
                #expect(arcs.contains { $0.frame == frame }, "n=\(n) \(a)-\(b)")
            }
            #expect(arcs.count > previousArcs, "n=\(n): more bolts at every stage")
            let hottest = embers.compactMap { $0.effect?.intensity }.max() ?? 0
            #expect(hottest >= previousEmber, "n=\(n): dies burn hotter, never damped")
            previousArcs = arcs.count
            previousEmber = hottest
        }
        // ICE scales die embers and bolts; `.seal` draws none (and no EMP ring).
        let levels = ICEShieldLevel.allCases.map { Self.schematic(screen, faults: Self.faults(4), ice: $0, empEpoch: 7) }
        #expect(Self.count(levels[0], [.ember, .arc, .shockwave, .jitterOutline, .sparks]) == 0)
        let hottest = levels.map { $0.compactMap { $0.effect?.kind == .ember ? $0.effect?.intensity : nil }.max() ?? 0 }
        let glow = levels.map { $0.compactMap { $0.effect?.kind == .ember ? $0.effect?.glow : nil }.max() ?? 0 }
        #expect(hottest[1] < hottest[2] && hottest[2] < hottest[3] && hottest[3] < 2)
        #expect(glow[1] < glow[2] && glow[2] < glow[3])
        #expect(Self.count(levels[1], [.arc]) == Self.count(levels[2], [.arc]), "ICE scales brilliance, not structure")
        // Reduce Motion: no bolts; Increase Contrast: no embers or bolts, crisp 2 pt die outlines only.
        let reduced = Self.schematic(screen, faults: Self.faults(4), ice: .raw, options: .init(reduceMotion: true))
        #expect(Self.count(reduced, [.arc, .shockwave, .jitterOutline]) == 0)
        let contrast = Self.schematic(screen, faults: Self.faults(4), ice: .raw, options: .init(increaseContrast: true))
        #expect(Self.count(contrast, [.ember, .arc, .shockwave, .jitterOutline]) == 0)
        #expect(contrast.contains { $0.borderWidth == 2 && $0.effect == nil })
    }

    @MainActor @Test(arguments: [CGFloat(320), 380])
    func sealDrawsNoOverloadVFXAndKeepsEveryReadingTruthful(width: CGFloat) throws {
        var screen = try PanelFixtures.cyberpsychosisScreen()
        let data = PanelData(screen)
        try #require(OverloadCascade(data.strain).stage == 4)
        let tear = SIMD4<Float>(0.4, 0.2, 0.7, 0.45)
        let sealedCRT = CRTScreenEffect.panel(options: .init(), launching: false, overdrive: true, strain: data.strain,
                                              tearRect: tear, ice: .seal)
        #expect(sealedCRT.furyVignette == 0 && sealedCRT.blackwall == 0 && sealedCRT.glitchIntensity == 0)
        let rawCRT = CRTScreenEffect.panel(options: .init(), launching: false, overdrive: true, strain: data.strain,
                                           tearRect: tear, ice: .raw)
        let dampCRT = CRTScreenEffect.panel(options: .init(), launching: false, overdrive: true, strain: data.strain,
                                            tearRect: tear, ice: .damp)
        #expect(dampCRT.furyVignette < 0.95 && rawCRT.furyVignette >= 0.95 && rawCRT.furyVignette <= 1)

        func scene(_ ice: ICEShieldLevel, _ stratum: PanelStratum) -> RenderScene {
            screen.iceShield = ice
            let state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: width, height: 760),
                                          stratum: stratum, pinnedPhase: 0.37, standalone: true)
            return SwiftalEngine(root: SwiftalMainPanelView(state: state, streams: .init(screen)),
                                 viewport: Size2D(width: Float(width), height: 760)).buildSceneSync()
        }
        for stratum in [PanelStratum.system, .processes] {
            let sealed = scene(.seal, stratum), standard = scene(.standard, stratum)
            #expect(Self.count(sealed.primitives, [.ember, .arc, .shockwave, .jitterOutline, .sparks]) == 0, "\(stratum)")
            #expect(Self.count(standard.primitives, [.ember, .arc]) > 0, "\(stratum)")
            // Every number, label and its color (fault inks, PSY, `OVR <score>`, the cause line) is identical.
            func runs(_ scene: RenderScene) -> [String] { scene.textRuns.map { "\($0.text)|\($0.color)|\($0.frame)" } }
            #expect(runs(sealed) == runs(standard), "\(stratum)")
            #expect(sealed.primitives.contains { $0.borderColor == SwiftalBezelFrame.criticalRim }, "\(stratum)")
            #expect(sealed.textRuns.contains { $0.text == "\(data.strain.score)" }, "\(stratum)")
            #expect(!sealed.primitives.contains { $0.effect?.kind == .pulse && $0.fill == SwiftalBezelFrame.criticalRim.opacity(0.32) })
        }
    }

    @MainActor @Test(arguments: ["en", "ko"], [CGFloat(320), 380])
    func iceShieldRowFitsTheCFGSheet(language: String, width: CGFloat) throws {
        try L10n.withLocale(language) {
            var screen = try PanelFixtures.screen()
            screen.iceShield = .damp
            let chosen = Signal<ICEShieldLevel?>(nil)
            let state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: width, height: 760),
                                          showSettingsSheet: true, pinnedPhase: 0)
            let engine = SwiftalEngine(root: SwiftalMainPanelView(state: state, actions: .init(setICEShield: { chosen.value = $0 }),
                                                                  streams: .init(screen)),
                                       viewport: Size2D(width: Float(width), height: 760))
            let scene = engine.buildSceneSync()
            let label = "\(language) \(Int(width))"
            #expect(scene.accessibilityNodes.contains { $0.identifier == "settings.ice" && $0.label == L10n.text("settings.ice") })
            for level in ICEShieldLevel.allCases {
                let node = try #require(scene.accessibilityNodes.first { $0.identifier == "cydeck.ice." + level.rawValue }, "\(label)")
                #expect(node.label == L10n.text("settings.ice") + ", " + level.title, "\(label)")
                #expect(node.isSelected == (level == .damp), "\(label) \(level)")
                #expect(node.frame.x >= 0 && node.frame.maxX <= Float(width), "\(label) \(level)")
                let run = try #require(scene.textRuns.first { $0.text == level.title && $0.frame.x >= node.frame.x
                    && $0.frame.maxX <= node.frame.maxX }, "\(label) \(level)")
                #expect(CoreTextMeasurer.shared.measure(run.text, font: run.font).width <= run.frame.width + 0.5, "\(label) \(level)")
            }
            let heading = try #require(scene.textRuns.first { $0.text == L10n.text("settings.ice") })
            #expect(CoreTextMeasurer.shared.measure(heading.text, font: heading.font).width <= heading.frame.width + 0.5)
            let raw = try #require(scene.accessibilityNodes.first { $0.identifier == "cydeck.ice.raw" })
            if raw.frame.maxY <= scene.scrollViewport.maxY {
                #expect(engine.handleTap(at: Point2D(x: raw.frame.midX, y: raw.frame.midY)))
                #expect(chosen.value == .raw, "\(label)")
            }
        }
    }
}
