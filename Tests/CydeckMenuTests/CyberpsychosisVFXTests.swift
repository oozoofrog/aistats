import AppKit
import CydeckCore
import Swiftal
import Testing
@testable import CydeckMenu

// Direction 3: 3-tier Cyberpsychosis VFX primitives, accessibility gates and numeric safety.
extension CyberStrainTests {
    private static let canvas = CGSize(width: 140, height: 196)

    private static func schematic(_ data: PanelData, options: DisplayOptions = .init(), procedural: Bool = true,
                                  tier: StrainTier? = nil, score: Int? = nil,
                                  empEpoch: Double? = nil) -> [RenderPrimitive] {
        let readings = CutawayReadings(data.screen, strain: data.strain, options: options, metrics: data.metrics)
        let scene = SwiftalMacSchematic(layout: MacAnatomyLayout(data.screen.hardware.formFactor), readings: readings,
                                        selection: .cpu, options: options, phase: SparkGeometry.restingPhase,
                                        proceduralSparks: procedural, empEpoch: empEpoch,
                                        strainTier: tier ?? data.strain.tier, strainScore: score ?? data.strain.score)
        var out = PrimitiveEmitter(bounds: Rect2D(CGRect(origin: .zero, size: canvas)))
        scene.draw(&out, size: canvas)
        return out.primitives
    }

    private static func effects(_ primitives: [RenderPrimitive], _ kind: GPUProceduralEffect) -> [RenderPrimitive] {
        primitives.filter { $0.effect?.kind == kind }
    }

    private static func warningData() throws -> PanelData {
        var screen = try PanelFixtures.screen()
        screen.sample?.memory.pressure = "warning"
        screen.sample?.sensors?.cpuTempCelsius = 97
        return PanelData(screen)
    }

    @Test func tier1WarningEmitsPaddedPerimeterEmberAndBreathingThermalPulse() throws {
        let data = try Self.warningData()
        #expect(data.fault(.memory) == .warning && data.strain.tier == .elevated)
        let primitives = Self.schematic(data)
        let layout = MacAnatomyLayout(data.screen.hardware.formFactor)
        let transform = layout.transform(in: Self.canvas)
        let dies = try #require(layout.components[.memory]).map { $0.applying(transform) }
        let embers = Self.effects(primitives, .ember)
        #expect(embers.count == dies.count)
        for die in dies {
            let padded = Rect2D(die.insetBy(dx: -12, dy: -14))
            let ember = try #require(embers.first { $0.frame == padded })
            let fx = try #require(ember.effect)
            #expect(fx.parameters == SIMD4(Float(die.width / 2), Float(die.height / 2), 0, 0))
            #expect(fx.glow == 2.2 && fx.intensity == 1.0 && fx.speed == 1.4)
            #expect(ember.fill == Ink.amber.rgba && fx.secondaryColor == Ink.fury.rgba && !fx.staticUnderReduceMotion)
        }
        #expect(Self.effects(primitives, .sparks).isEmpty, "weak centered sparks are replaced")
        #expect(Self.effects(primitives, .arc).isEmpty && Self.effects(primitives, .jitterOutline).isEmpty)
        let readings = CutawayReadings(data.screen, strain: data.strain, options: .init(), metrics: data.metrics)
        try #require(readings.thermalHeat > 0.25)
        #expect(Self.effects(primitives, .pulse).count == 1, "breathing thermal pulse over the SoC halo")
        #expect(Self.effects(Self.schematic(data, options: .init(increaseContrast: true)), .pulse).isEmpty)
    }

    @Test func tier2CriticalEmitsBlazingEmberForkedArcsAndGPUJitter() throws {
        let data = PanelData(try PanelFixtures.cyberpsychosisScreen())
        let primitives = Self.schematic(data, tier: .elevated, score: 82)
        let critical = MetricID.allCases.filter { data.fault($0) == .critical }
        #expect(!critical.isEmpty)
        let blazing = Self.effects(primitives, .ember).filter { ($0.effect?.glow ?? 0) == 2.6 }
        #expect(blazing.allSatisfy { ($0.effect?.intensity ?? 0) >= 0.55 && $0.effect?.speed == 1.85 })
        #expect(!blazing.isEmpty)
        let arcs = Self.effects(primitives, .arc)
        #expect(arcs.count >= 2 * critical.count, "die → slot rim and die → chassis bolts")
        for arc in arcs {
            let fx = try #require(arc.effect)
            #expect(arc.fill == Ink.cyan.rgba && fx.secondaryColor == Ink.fury.rgba)
            #expect(fx.glow == 2.8 && fx.intensity >= 0.75 && fx.speed == 2.2)
            // Endpoints are relative to the frame center and stay inside the padded frame.
            #expect(abs(fx.parameters.x) <= arc.frame.width / 2 && abs(fx.parameters.w) <= arc.frame.height / 2)
        }
        #expect(!Self.effects(primitives, .jitterOutline).isEmpty, "GPU chromatic outline replaces the CPU phase flip")
        // The CPU per-frame chromatic flip is gone from the live path.
        #expect(!primitives.contains { $0.kind == .roundedRect && $0.effect == nil && $0.borderColor == Ink.cyan.rgba.opacity(0.6) })
        // Pinned snapshots keep the deterministic CPU fallback and emit no additive VFX.
        #expect(!Self.schematic(data, procedural: false).contains { $0.effect?.kind.isAdditiveVFX == true })
    }

    @Test func tier3IntensifiesBridgesDiesAndFiresOneShotEMPShockwave() throws {
        let data = PanelData(try PanelFixtures.cyberpsychosisScreen())
        #expect(data.strain.tier == .cyberpsychosis)
        let primitives = Self.schematic(data, empEpoch: 42.5)
        let tier2 = Self.schematic(data, tier: .elevated, score: 82)
        let tier2EmberMax = Self.effects(tier2, .ember).compactMap { $0.effect?.intensity }.max()
        let tier3EmberMax = Self.effects(primitives, .ember).compactMap { $0.effect?.intensity }.max()
        #expect(try #require(tier3EmberMax) > #require(tier2EmberMax))
        let tier2ArcMax = Self.effects(tier2, .arc).compactMap { $0.effect?.intensity }.max()
        let tier3ArcMax = Self.effects(primitives, .arc).compactMap { $0.effect?.intensity }.max()
        #expect(try #require(tier3ArcMax) > #require(tier2ArcMax))
        // MEM and SSD are both faulted in the fixture: a bridge bolt joins them.
        let layout = MacAnatomyLayout(data.screen.hardware.formFactor)
        let transform = layout.transform(in: Self.canvas)
        let mem = try #require(layout.components[.memory]?.first).applying(transform)
        let ssd = try #require(layout.components[.disk]?.first).applying(transform)
        let bridge = CGRect(x: min(mem.midX, ssd.midX), y: min(mem.midY, ssd.midY),
                            width: abs(mem.midX - ssd.midX), height: abs(mem.midY - ssd.midY)).insetBy(dx: -8, dy: -8)
        #expect(Self.effects(primitives, .arc).contains { $0.frame == Rect2D(bridge) })
        let wave = try #require(Self.effects(primitives, .shockwave).first)
        let fx = try #require(wave.effect)
        #expect(fx.startTime == 42.5 && fx.duration == 0.6 && fx.glow == 3.5 && fx.intensity == 1.25)
        #expect(wave.fill == Ink.cyan.rgba && fx.secondaryColor == Ink.fury.rgba)
        #expect(Self.effects(Self.schematic(data), .shockwave).isEmpty, "no epoch, no ring")
    }

    @Test func reduceMotionFreezesEmberAndArcAndDropsShockwaveJitter() throws {
        let data = PanelData(try PanelFixtures.cyberpsychosisScreen())
        let reduced = Self.schematic(data, options: .init(reduceMotion: true), empEpoch: 3)
        #expect(!Self.effects(reduced, .ember).isEmpty)
        #expect(Self.effects(reduced, .ember).allSatisfy { $0.effect?.staticUnderReduceMotion == true })
        #expect(Self.effects(reduced, .arc).allSatisfy { $0.effect?.staticUnderReduceMotion == true })
        #expect(Self.effects(reduced, .shockwave).isEmpty && Self.effects(reduced, .jitterOutline).isEmpty)
        #expect(Self.effects(reduced, .pulse).isEmpty)
        // The live panel itself switches to static CPU arcs under Reduce Motion.
        let state = SwiftalPanelState(data: data, theme: Theme(options: .init(reduceMotion: true)),
                                      size: CGSize(width: 380, height: 760))
        #expect(!state.animated)
        let scene = SwiftalEngine(root: SwiftalMainPanelView(state: state, streams: .init(data.screen)),
                                  viewport: Size2D(width: 380, height: 760)).buildSceneSync()
        #expect(!scene.primitives.contains { $0.effect?.kind.isAdditiveVFX == true })
    }

    @Test func increaseContrastUsesCrispTwoPointOutlinesWithoutGlow() throws {
        let data = PanelData(try PanelFixtures.cyberpsychosisScreen())
        let contrast = Self.schematic(data, options: .init(increaseContrast: true), empEpoch: 3)
        #expect(Self.effects(contrast, .arc).isEmpty && Self.effects(contrast, .shockwave).isEmpty)
        #expect(Self.effects(contrast, .jitterOutline).isEmpty)
        #expect(Self.effects(contrast, .ember).allSatisfy { $0.effect?.glow == 0 && $0.fill == Ink.text.rgba })
        let layout = MacAnatomyLayout(data.screen.hardware.formFactor)
        let transform = layout.transform(in: Self.canvas)
        for id in MetricID.allCases where data.fault(id) == .critical {
            let die = try #require(layout.components[id]?.first).applying(transform)
            #expect(contrast.contains { $0.frame == Rect2D(die.insetBy(dx: -2, dy: -2)) && $0.borderWidth == 2
                && $0.borderColor == Ink.danger.rgba })
        }
        // Kiroshi ghosts become a crisp 2 pt danger outline on critical slots.
        var out = PrimitiveEmitter(bounds: Rect2D(x: 0, y: 0, width: 120, height: 60))
        let frame = Rect2D(x: 0, y: 0, width: 120, height: 60)
        let metric = try #require(data.display(.memory))
        SwiftalMetricCell.drawExpanded(&out, frame: frame, id: .memory, metric: metric, label: data.label(.memory),
                                       fault: .critical, active: false, focused: false, theme: Theme(),
                                       options: .init(increaseContrast: true), detail: Ink.text.rgba)
        #expect(!out.primitives.contains { $0.borderColor == Ink.magenta.rgba.opacity(0.35) })
        #expect(out.primitives.contains { $0.kind == .chamferRect && $0.frame == frame && $0.borderWidth == 2
            && $0.borderColor == Ink.danger.rgba })
    }

    @Test func kiroshiGhostBracketsOnlyOverloadedSlots() throws {
        let data = PanelData(try PanelFixtures.cyberpsychosisScreen())
        let frame = Rect2D(x: 10, y: 20, width: 120, height: 60)
        let metric = try #require(data.display(.memory))
        func draw(_ fault: ComponentFault) -> [RenderPrimitive] {
            var out = PrimitiveEmitter(bounds: frame)
            SwiftalMetricCell.drawExpanded(&out, frame: frame, id: .memory, metric: metric, label: data.label(.memory),
                                           fault: fault, active: false, focused: false, theme: Theme(),
                                           options: .init(), detail: Ink.text.rgba)
            return out.primitives
        }
        let ghost = Rect2D(x: 12.5, y: 18.5, width: 120, height: 60)
        #expect(draw(.critical).contains { $0.frame == ghost && $0.borderColor == Ink.magenta.rgba.opacity(0.35) })
        #expect(!draw(.warning).contains { $0.frame == ghost })
        #expect(!draw(.none).contains { $0.frame == ghost })
    }

    @Test func gaugeAndHUDUseTheBlazingPathOnlyWhenProcedural() throws {
        let strain = PanelData(try PanelFixtures.cyberpsychosisScreen()).strain
        let frame = Rect2D(x: 0, y: 0, width: 26, height: 196)
        var live = PrimitiveEmitter(bounds: frame)
        SwiftalStrainGauge.drawExpanded(&live, frame: frame, strain: strain, theme: Theme(), options: .init(),
                                        animated: true, pinnedPhase: nil)
        #expect(live.primitives.contains { $0.effect?.kind == .ember })
        #expect(live.primitives.contains { $0.effect?.kind == .arc })
        for options in [DisplayOptions(reduceMotion: true), DisplayOptions(increaseContrast: true)] {
            var out = PrimitiveEmitter(bounds: frame)
            SwiftalStrainGauge.drawExpanded(&out, frame: frame, strain: strain, theme: Theme(options: options),
                                            options: options, animated: !options.reduceMotion, pinnedPhase: nil)
            #expect(!out.primitives.contains { $0.effect?.kind == .arc })
            #expect(!out.primitives.contains { ($0.effect?.glow ?? 0) > 0 })
        }
        // Smoothed level fills part of a segment while the gauge damps toward the live reading.
        var damped = PrimitiveEmitter(bounds: frame)
        SwiftalStrainGauge.drawExpanded(&damped, frame: frame, strain: strain, theme: Theme(), options: .init(),
                                        animated: true, pinnedPhase: nil, level: 2.5)
        let bars = SwiftalStrainGauge.expandedBarRects(in: frame)
        #expect(damped.primitives.contains { $0.frame.x == bars[2].x && abs($0.frame.height - bars[2].height / 2) < 0.01 })
        #expect(damped.textRuns.contains { $0.text == String(strain.score) }, "the numeric score stays live")
    }

    @Test func tierScrambleTouchesDecorativeLettersButNeverDigits() throws {
        let tag = "// SYSTEM  "
        let early = SwiftalMainPanelView.scrambledTag(tag, progress: 0)
        #expect(early != tag && early.hasPrefix("// ") && early.hasSuffix("  ") && early.count == tag.count)
        #expect(SwiftalMainPanelView.scrambledTag(tag, progress: 1) == tag)
        #expect(SwiftalMainPanelView.scrambledTag("PSY 91", progress: 0).hasSuffix(" 91"))
        let data = PanelData(try PanelFixtures.cyberpsychosisScreen())
        var state = SwiftalPanelState(data: data, size: CGSize(width: 380, height: 760))
        state.transitions.tierScramble = 0.1
        state.transitions.empEpoch = GPUMotionClock.now()
        let scene = SwiftalEngine(root: SwiftalMainPanelView(state: state, streams: .init(data.screen)),
                                  viewport: Size2D(width: 380, height: 760)).buildSceneSync()
        // Every slot and inspector numeric readout is emitted verbatim.
        for id in MetricID.allCases {
            guard let metric = data.display(id) else { continue }
            let reading = metric.compactReading ?? metric.reading
            #expect(scene.textRuns.contains { $0.text.hasSuffix(reading) }, "\(id) reading intact")
        }
        #expect(scene.textRuns.contains { $0.text == String(data.strain.score) })
        #expect(scene.primitives.contains { $0.effect?.kind == .shockwave })
    }
}

// Localized CRT post-processing, tear bounds and the WCAG 2.3.1 impact budget.
extension CRTTransitionTests {
    @Test func impactIsAQuarterSecondPhosphorFlash() {
        let impact = CRTMath.transition(.impact)
        #expect(impact.kind == .impact && impact.timeline.duration == 0.25)
        #expect(CRTMath.impactDuration == 0.25)
    }

    @Test func impactLimiterAllowsAtMostOneFlashPerTwoSeconds() {
        var limiter = CRTImpactLimiter()
        let admitted = [
            limiter.admit(escalating: false, at: 10),
            limiter.admit(escalating: true, at: 10),
            limiter.admit(escalating: true, at: 11.99),
            limiter.admit(escalating: true, at: 12.0),
            limiter.admit(escalating: true, at: .nan),
        ]
        #expect(admitted == [false, true, false, true, false])
        #expect(limiter.lastFire == 12)
        // Flashes over any 10 s window stay at or below 0.5 Hz.
        var burst = CRTImpactLimiter()
        let fired = stride(from: 0.0, to: 10.0, by: 0.1).filter { burst.admit(escalating: true, at: $0) }
        #expect(fired.count == 5)
        #expect(zip(fired, fired.dropFirst()).allSatisfy { $1 - $0 >= 2.0 - 1e-9 })
        // Only escalation edges into critical / cyberpsychosis count.
        let edge = CRTImpactLimiter.isEscalation
        #expect(edge((.warning, .elevated), (.critical, .cyberpsychosis)))
        #expect(edge((.none, .elevated), (.none, .cyberpsychosis)))
        #expect(!edge((.critical, .cyberpsychosis), (.critical, .cyberpsychosis)))
        #expect(!edge((.none, .nominal), (.warning, .elevated)))
    }

    @Test func strainBandsDriveFuryBlackwallAndAConfinedTear() throws {
        let tear = SIMD4<Float>(0.4, 0.2, 0.7, 0.45)
        let critical = PanelData(try PanelFixtures.cyberpsychosisScreen()).strain
        let tier3 = CRTScreenEffect.panel(options: .init(), launching: false, overdrive: true, strain: critical,
                                          tearRect: tear, sandevistan: 3)
        #expect(tier3.furyVignette == 0.95 && tier3.blackwall == 0.85 && tier3.glitchIntensity == 0.45)
        #expect(tier3.tearRect == tear && tier3.sandevistan == 0.85 && tier3.clockDriven && !tier3.reduceMotion)
        #expect(tier3.strain == 0.91 && tier3.chromaticAberration == 0.0022, "no full-screen chromatic split")

        var elevated = try PanelFixtures.screen()
        elevated.sample?.cpu.usagePercent = 80
        elevated.sample?.gpu?.usagePercent = 80
        elevated.sample?.memory.usedBytes = 24_000_000_000
        let tier2Strain = PanelData(elevated).strain
        try #require((70..<80).contains(tier2Strain.score) && tier2Strain.faults.isEmpty)
        let tier2 = CRTScreenEffect.panel(options: .init(), launching: false, overdrive: false, strain: tier2Strain,
                                          tearRect: tear)
        // The multi-device cascade, not the score band, drives the edge vignette: a 70-79 score with no faulted
        // device (stage 0) keeps the schematic tear but draws no fury and no Blackwall.
        #expect(OverloadCascade(tier2Strain).stage == 0)
        #expect(tier2.furyVignette == 0 && tier2.blackwall == 0 && tier2.glitchIntensity == 0.28)
        #expect(tier2.tearRect == tear && tier2.clockDriven)

        // Without a schematic tear rect the strain never glitches the screen.
        let untorn = CRTScreenEffect.panel(options: .init(), launching: false, overdrive: true, strain: critical)
        #expect(untorn.glitchIntensity == 0 && untorn.tearRect == .zero && untorn.furyVignette == 0.95)

        let reduced = CRTScreenEffect.panel(options: .init(reduceMotion: true), launching: true, overdrive: true,
                                            strain: critical, tearRect: tear, sandevistan: 0.8)
        #expect(reduced.reduceMotion && !reduced.clockDriven && reduced.glitchIntensity == 0)
        #expect(reduced.sandevistan == 0 && reduced.blackwall == 0 && reduced.furyVignette <= 0.35)

        let contrast = CRTScreenEffect.panel(options: .init(increaseContrast: true), launching: false, overdrive: true,
                                             strain: critical, tearRect: tear, sandevistan: 0.8)
        #expect(contrast.furyVignette == 0 && contrast.blackwall == 0 && contrast.sandevistan == 0)
        #expect(contrast.glitchIntensity == 0 && contrast.bloom == 0 && contrast.vignette == 0 && !contrast.clockDriven)

        let calm = CRTScreenEffect.panel(options: .init(), launching: false, overdrive: false,
                                         strain: PanelData(try PanelFixtures.screen()).strain, tearRect: tear)
        #expect(calm.furyVignette == 0 && calm.glitchIntensity == 0 && !calm.clockDriven)
        let overlay = CRTScreenEffect.overlay(options: .init(), launching: false, overdrive: true, strain: critical,
                                              tearRect: tear)
        #expect(overlay.curvature == 0 && overlay.furyVignette == 0.95 && overlay.tearRect == tear)
    }

    @MainActor @Test(arguments: [CGFloat(320), 380]) func panelTearRectBoundsOnlyTheSchematic(width: CGFloat) throws {
        _ = PanelFonts.shared
        let data = PanelData(try PanelFixtures.cyberpsychosisScreen())
        let size = CGSize(width: width, height: 760)
        let state = SwiftalPanelState(data: data, size: size)
        let scene = SwiftalEngine(root: SwiftalMainPanelView(state: state, streams: .init(data.screen)),
                                  viewport: Size2D(width: Float(width), height: 760)).buildSceneSync()
        let uv = PanelHost.schematicTearRect(scene: scene, size: size, scrollOffset: 0)
        #expect(uv.x > 0 && uv.y > 0 && uv.z < 1 && uv.w < 1 && uv.z > uv.x && uv.w > uv.y)
        let tear = CGRect(x: CGFloat(uv.x) * width, y: CGFloat(uv.y) * 760,
                          width: CGFloat(uv.z - uv.x) * width, height: CGFloat(uv.w - uv.y) * 760)
        // No slot, gauge, inspector or numeric glyph run sits under the tear.
        for node in scene.accessibilityNodes where node.identifier.map({ $0.hasPrefix("metric.") || $0 == "strain.gauge" }) == true {
            let frame = CGRect(x: CGFloat(node.frame.x), y: CGFloat(node.frame.y),
                               width: CGFloat(node.frame.width), height: CGFloat(node.frame.height))
            #expect(!frame.intersects(tear), "\(node.identifier ?? "") overlaps the tear")
        }
        for run in scene.textRuns where run.text.contains(where: \.isNumber) {
            let frame = CGRect(x: CGFloat(run.frame.x), y: CGFloat(run.frame.y),
                               width: CGFloat(run.frame.width), height: CGFloat(run.frame.height))
            #expect(!frame.insetBy(dx: 0.5, dy: 0.5).intersects(tear), "digits '\(run.text)' under the tear")
        }
        // Scrolled out of view: no tear at all instead of a global glitch.
        #expect(PanelHost.schematicTearRect(scene: scene, size: size, scrollOffset: 2_000) == .zero)
        #expect(PanelHost.schematicTearRect(scene: nil, size: size, scrollOffset: 0) == .zero)
        let hud = DeckHost.schematicTearRect(viewport: CGSize(width: 300, height: 92))
        #expect(hud.x > 0 && hud.z * 300 < 90, "HUD tear stays left of the PSY gauge")
        #expect(DeckHost.schematicTearRect(viewport: CGSize(width: 300, height: 48)) == .zero)
    }
}
