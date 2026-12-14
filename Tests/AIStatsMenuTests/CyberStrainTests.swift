import class Swiftal.SwiftalEngine
import struct Swiftal.Size2D
import struct Swiftal.GPURotor
import AppKit
import StatsCore
import SwiftUI
import Testing
@testable import AIStatsMenu

struct CyberStrainTests {
    private static let gib: UInt64 = 1024 * 1024 * 1024

    // MARK: Strain model

    @Test(KoreanUI()) func normalTelemetryHasNoFaultsAndAMeasuredScore() throws {
        let screen = try PanelFixtures.screen()
        let sample = try #require(screen.sample)
        let strain = SystemStrain(sample)
        let mean = (sample.cpu.usagePercent + (sample.gpu?.usagePercent ?? 0) + sample.memory.usedPercent) / 3
        #expect(strain.load == Int(mean.rounded()))
        #expect(strain.score == 44)
        #expect(strain.tier == .nominal)
        #expect(strain.faults.isEmpty && strain.causes.isEmpty)
        #expect(strain.helpText.contains("이상 부품 없음"))
        let data = PanelData(screen)
        #expect(data.strain == strain)
        for id in MetricID.allCases { #expect(data.fault(id) == .none) }
    }

    // MARK: Process heat

    @Test func processHeatUsesTheCPUSlotScaleAndGuardsUnknownScales() {
        let fraction = ProcessHeat.cpuFraction(132.5, logicalCores: 12)
        #expect(fraction != nil)
        #expect(fraction.map { abs($0 - 132.5 / 1200) < 1e-9 } == true, "≈ 0.110 of a 12-core machine")
        #expect(ProcessHeat.cpuFraction(132.5, logicalCores: 0) == nil)
        #expect(ProcessHeat.cpuFraction(.nan, logicalCores: 12) == nil)
        #expect(ProcessHeat.cpuFraction(5000, logicalCores: 12) == 1)
        #expect(ProcessHeat.memFraction(Self.gib, total: 4 * Self.gib) == 0.25)
        #expect(ProcessHeat.memFraction(Self.gib, total: 0) == nil)
    }

    @Test func processFaultWarnsAtTheBusyAndOneGiBBoundaries() {
        let calm = SystemStrain(nil)
        #expect(calm.faults.isEmpty)
        #expect(ProcessHeat.fault(cpuPercent: 84.9, memoryBytes: Self.gib - 1, strain: calm, rank: 0) == .none)
        #expect(ProcessHeat.fault(cpuPercent: SystemStrain.busyPercent, memoryBytes: 0, strain: calm, rank: 0) == .warning)
        #expect(ProcessHeat.fault(cpuPercent: 1, memoryBytes: Self.gib, strain: calm, rank: 3) == .warning)
        #expect(ProcessHeat.fault(cpuPercent: nil, memoryBytes: nil, strain: calm, rank: 0) == .none)
    }

    @Test(KoreanUI()) func onlyTheTopRowOfACriticalSlotIsTheCulprit() throws {
        let strain = PanelData(try PanelFixtures.cyberpsychosisScreen()).strain
        #expect(strain.fault(.cpu) == .critical && strain.fault(.memory) == .critical)
        #expect(ProcessHeat.fault(cpuPercent: 3, memoryBytes: 0, strain: strain, rank: 0) == .critical)
        #expect(ProcessHeat.fault(cpuPercent: 132.5, memoryBytes: 0, strain: strain, rank: 1) == .warning, "rank 1 is hot but not the culprit")
        #expect(ProcessHeat.fault(cpuPercent: 0, memoryBytes: 0, strain: strain, rank: 0) == .none, "an idle row is never the culprit")
        #expect(ProcessHeat.fault(cpuPercent: 1, memoryBytes: Self.gib, strain: strain, cpuRank: 2, memoryRank: 0) == .critical)
        let warm = PanelData(try PanelFixtures.screen(warning: true)).strain
        #expect(warm.fault(.cpu) == .warning)
        #expect(ProcessHeat.fault(cpuPercent: 3, memoryBytes: 0, strain: warm, cpuRank: 0) == .none, "a warning slot names no culprit")
        #expect(ProcessHeat.ink(.critical) == .danger && ProcessHeat.ink(.warning) == .amber && ProcessHeat.ink(.none) == .yellow)
        #expect(ProcessHeat.tagText(.critical) == "원인" && ProcessHeat.tagText(.none) == nil)
    }

    @Test func heatBarLightsTheLeadingSlotsAndKeepsANonzeroReadingVisible() {
        #expect(HeatBar.fill(0.5, slot: 3, of: 8) == 1)
        #expect(HeatBar.fill(0.5, slot: 4, of: 8) == 0)
        #expect(HeatBar.fill(0.01, slot: 0, of: 8) == 0.25)
        #expect(HeatBar.fill(0, slot: 0, of: 8) == 0)
        #expect(HeatBar.fill(2, slot: 7, of: 8) == 1)
        #expect(HeatBar.fill(.nan, slot: 0, of: 8) == 0)
    }

    @Test(KoreanUI()) func cyberpsychosisFixtureFaultsEveryStressedComponent() throws {
        let data = PanelData(try PanelFixtures.cyberpsychosisScreen())
        let strain = data.strain
        #expect(!strain.faults.isEmpty)
        #expect(data.fault(.memory) == .critical)
        #expect(data.fault(.cpu) == .critical) // CPU 92 % is a warning; critical thermal raises it.
        #expect(data.fault(.gpu) == .warning)
        #expect(data.fault(.disk) == .critical)
        #expect(data.fault(.network) == .none && data.fault(.battery) == .none)
        #expect(strain.load == 91) // (92 + 88 + 94) / 3
        #expect(strain.score == 91)
        #expect(strain.tier == .cyberpsychosis)
        let first = try #require(strain.causes.first)
        #expect(first.fault == .critical)
        #expect(strain.causes.map(\.fault) == strain.causes.map(\.fault).sorted(by: >))
        let texts = strain.causes.map(\.text)
        #expect(texts.contains("메모리 압박 심각"))
        #expect(texts.contains("CPU 사용률 92%") && texts.contains("GPU 사용률 88%"))
        #expect(texts.contains("발열 위험 · 성능 제한") && texts.contains("디스크 여유 4.0 GB"))
        #expect(strain.helpText.contains("과부하 구역") && strain.helpText.contains("메모리 압박 심각"))
        #expect(strain.accessibilityLabel.hasPrefix("시스템 부하 게이지, 91, 과부하 구역"))
        #expect(strain.accessibilityLabel.contains("원인: "))
    }

    @Test func faultFloorKeepsTheGaugeBandConsistentWithFaults() throws {
        // Warning fixture: low utilization, but critical memory pressure and 4.7 GiB free.
        let strain = PanelData(try PanelFixtures.screen(warning: true)).strain
        #expect(strain.load == 44)
        #expect(strain.fault(.memory) == .critical)
        #expect(strain.score == SystemStrain.overdriveScore)
        #expect(strain.tier == .cyberpsychosis)

        var screen = try PanelFixtures.screen()
        screen.sample?.memory.pressure = "warning"
        let elevated = SystemStrain(screen.sample)
        #expect(elevated.fault(.memory) == .warning)
        #expect(elevated.score == SystemStrain.elevatedScore && elevated.tier == .elevated)
    }

    @Test func thresholdsFollowMeasuredReadingsOnly() throws {
        var screen = try PanelFixtures.screen()
        func fault(_ id: MetricID) -> ComponentFault { SystemStrain(screen.sample).fault(id) }
        screen.sample?.cpu.usagePercent = 84.9
        #expect(fault(.cpu) == .none)
        screen.sample?.cpu.usagePercent = 85
        #expect(fault(.cpu) == .warning)
        screen.sample?.cpu.usagePercent = 95
        #expect(fault(.cpu) == .critical)
        screen.sample?.unavailable = ["cpu"]
        #expect(fault(.cpu) == .none)
        screen.sample?.unavailable = nil

        screen.sample?.gpu?.usagePercent = 85
        #expect(fault(.gpu) == .warning)
        screen.sample?.gpu?.usagePercent = 96
        #expect(fault(.gpu) == .critical)
        screen.sample?.unavailable = ["gpu"]
        #expect(fault(.gpu) == .none)
        screen.sample?.unavailable = nil

        screen.sample?.thermalState = "serious"
        screen.sample?.cpu.usagePercent = 10
        #expect(fault(.cpu) == .warning)
        screen.sample?.thermalState = "nominal"

        screen.sample?.memory.pressure = "critical"
        #expect(fault(.memory) == .critical)
        screen.sample?.unavailable = ["memoryPressure"]
        #expect(fault(.memory) == .none)
        screen.sample?.unavailable = nil
        screen.sample?.memory.pressure = "normal"

        screen.sample?.disk?.availableBytes = 10 * Self.gib
        #expect(fault(.disk) == .none)
        screen.sample?.disk?.availableBytes = 10 * Self.gib - 1
        #expect(fault(.disk) == .warning)
        screen.sample?.disk?.availableBytes = 5 * Self.gib
        #expect(fault(.disk) == .warning)
        screen.sample?.disk?.availableBytes = 5 * Self.gib - 1
        #expect(fault(.disk) == .critical)
        screen.sample?.disk?.totalBytes = 0
        #expect(fault(.disk) == .none)

        let empty = SystemStrain(nil)
        #expect(empty.score == 0 && empty.load == nil && empty.tier == .nominal && empty.faults.isEmpty)
    }

    @Test func tiersAndSegmentsMatchTheGaugeBands() {
        #expect(StrainTier(score: 59) == .nominal)
        #expect(StrainTier(score: 60) == .elevated)
        #expect(StrainTier(score: 79) == .elevated)
        #expect(StrainTier(score: 80) == .cyberpsychosis)
        #expect(StrainTier.cyberpsychosis.tag == "OVR" && StrainTier.nominal.tag == "PSY")
        #expect(StrainTier.cyberpsychosis.symbol == "bolt.trianglebadge.exclamationmark.fill")
        #expect(StrainTier.elevated.symbol == "bolt.fill")
        #expect(CyberpsychosisGauge.segmentCount == 20)
        #expect(CyberpsychosisGauge.overdriveSegment * 5 == SystemStrain.overdriveScore)
        let lit = [0, 1, 59, 60, 79, 80, 91, 100].map(CyberpsychosisGauge.litSegments)
        #expect(lit == [0, 1, 12, 13, 16, 17, 19, 20])
        #expect(MacAnatomyLayout.columns(for: 348) == (26, 95))
        #expect(MacAnatomyLayout.columns(for: 288) == (22, 79))
    }

    // MARK: Spark geometry

    @Test func sparkGeometryIsDeterministicAndBounded() {
        let rect = CGRect(x: 40, y: 60, width: 12, height: 30)
        #expect(SparkGeometry(rect: rect, fault: .none, phase: 0.5, seed: 3) == SparkGeometry(rect: .zero, fault: .critical, phase: 0, seed: 0))
        #expect(SparkGeometry(rect: rect, fault: .none, phase: 0.5, seed: 3).arcs.isEmpty)
        for fault in [ComponentFault.warning, .critical] {
            let range = fault == .critical ? 3...4 : 1...2
            let bounds = rect.insetBy(dx: -SparkGeometry.maxReach(fault), dy: -SparkGeometry.maxReach(fault))
            var shapes = Set<Int>()
            for step in 0..<SparkGeometry.steps {
                let phase = (Double(step) + 0.5) / Double(SparkGeometry.steps)
                let sparks = SparkGeometry(rect: rect, fault: fault, phase: phase, seed: 21)
                #expect(sparks == SparkGeometry(rect: rect, fault: fault, phase: phase, seed: 21))
                #expect(range.contains(sparks.arcs.count))
                #expect(sparks.dashes.count == (fault == .critical ? 7 : 3))
                for arc in sparks.arcs {
                    #expect(arc.count >= 4 && arc.count <= 6)
                    for point in arc { #expect(bounds.contains(point)) }
                }
                for dash in sparks.dashes {
                    #expect(dash.length >= 1.5 - 1e-9 && dash.length <= 2.5 + 1e-9)
                    #expect(bounds.contains(dash.from) && bounds.contains(dash.to))
                }
                shapes.insert(sparks.arcs.flatMap { $0 }.map { Int($0.x * 10) ^ Int($0.y * 10) }.reduce(0, &+))
            }
            #expect(shapes.count > SparkGeometry.steps / 2)
        }
        #expect(SparkGeometry.step(SparkGeometry.restingPhase) == 6)
        #expect(SparkGeometry.step(1.0) == 0)
    }

    @Test func kinkBreaksTheLongestLeaderSegment() throws {
        let leader = [CGPoint(x: 0, y: 30), CGPoint(x: 5, y: 30), CGPoint(x: 5, y: 60), CGPoint(x: 20, y: 75), CGPoint(x: 60, y: 75)]
        let kink = try #require(SparkGeometry.kink(leader))
        #expect(kink.points.count == leader.count + 4)
        #expect(kink.node == CGPoint(x: 40, y: 75))
        #expect(kink.points.first == leader.first && kink.points.last == leader.last)
        #expect(kink.points.contains { abs($0.y - 75) > 2 })
        #expect(SparkGeometry.kink([CGPoint(x: 0, y: 0), CGPoint(x: 6, y: 0)]) == nil)
        #expect(SparkGeometry.node(at: .zero, phase: 0.37, seed: 1).count == 4)
    }

    // MARK: Motion gating

    @Test func sparkEffectTiming() {
        #expect(EffectID.spark.period == Motion.spark && Motion.spark == 1.2)
        #expect(EffectID.spark.fps(quiet: false) == 60)
        #expect(EffectID.spark.fps(quiet: true) == 45)
        #expect(EffectID.spark.traceName == "spark")
    }

    @MainActor @Test func sparkLoopRunsOnlyForFaultsAndStopsWhenReducedOrClosed() throws {
        var time = 10.0
        let motion = HostMotion(host: "spark", clock: AnimationClock(time: { time }))
        let token = Exposure()
        let normal = PanelData(try PanelFixtures.screen())
        let critical = PanelData(try PanelFixtures.cyberpsychosisScreen())
        #expect(normal.strain.faults.isEmpty && normal.strain.tier != .cyberpsychosis)
        #expect(!critical.strain.faults.isEmpty)

        motion.expose(token, data: normal)
        let idle = try #require(motion.cells[.spark])
        #expect(idle.frame == .none && idle.loopSeed == nil)
        idle.recordDraw(idle.frame)
        time += 1
        motion.tick(time)
        #expect(idle.frame == .none)

        motion.update(PanelData(try PanelFixtures.cyberpsychosisScreen()))
        let cell = try #require(motion.cells[.spark])
        #expect(cell.loopSeed != nil && cell.frame == .phase(0))
        cell.recordDraw(cell.frame)
        #expect(motion.nextDeadline(at: time) != nil)
        time += 0.3
        motion.tick(time)
        let phase = try #require(cell.frame.phase)
        #expect(abs(phase - 0.3 / Motion.spark) < 1e-9)

        motion.update(normal)
        #expect(cell.frame == .none && cell.loopSeed == nil)
        motion.update(critical)
        #expect(cell.loopSeed != nil)

        motion.settings(DisplayOptions(reduceMotion: true))
        #expect(cell.frame == .none)
        #expect(motion.nextDeadline(at: time) == nil)
        time += 1
        motion.tick(time)
        #expect(cell.frame == .none)
        motion.settings(DisplayOptions())
        #expect(cell.loopSeed != nil)

        token.invalidate()
        motion.pause(closing: true)
        #expect(motion.cells.isEmpty)
        #expect(motion.nextDeadline(at: time + 5) == nil)
    }

    // MARK: Rendered pixels

    private struct Stage: View {
        let data: PanelData
        var options = DisplayOptions()
        var phase = SparkGeometry.restingPhase
        @FocusState var focus: PanelFocus?
        var body: some View {
            MacAnatomyView(data: data, selection: .constant(.cpu), focus: $focus, staticSparkPhase: phase)
                .frame(width: 348)
                .environment(\.panelTheme, Theme(options: options))
        }
    }

    private struct Bitmap {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        @MainActor init(_ view: some View) throws {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            width = image.width
            height = image.height
            let (w, h) = (image.width, image.height)
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            try pixels.withUnsafeMutableBytes { buffer in
                let context = try #require(CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                                      bytesPerRow: w * 4, space: space,
                                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            bytes = pixels
        }

        /// Pixel at top-left-origin coordinates.
        func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = (y * width + x) * 4
            return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
        }

        func count(in rect: CGRect, where match: ((Int, Int, Int)) -> Bool) -> Int {
            let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            var total = 0
            for y in Int(r.minY)..<Int(r.maxY) {
                for x in Int(r.minX)..<Int(r.maxX) where match(rgb(x, y)) { total += 1 }
            }
            return total
        }

        func differences(from other: Bitmap, in rect: CGRect) -> Int {
            let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            var total = 0
            for y in Int(r.minY)..<Int(r.maxY) {
                for x in Int(r.minX)..<Int(r.maxX) {
                    let a = rgb(x, y), b = other.rgb(x, y)
                    if abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2) > 60 { total += 1 }
                }
            }
            return total
        }
    }

    private static func isDanger(_ p: (Int, Int, Int)) -> Bool {
        // Ink.danger is #FF858A.
        p.0 >= 200 && (85...180).contains(p.1) && (90...185).contains(p.2) && p.0 - p.1 >= 60
    }

    @MainActor @Test func criticalMemoryRendersSparksAndRedOverdrivePixels() throws {
        let normal = PanelData(try PanelFixtures.screen())
        let critical = PanelData(try PanelFixtures.cyberpsychosisScreen())
        #expect(normal.fault(.memory) == .none && normal.strain.tier == .nominal)
        #expect(critical.fault(.memory) == .critical && critical.strain.tier == .cyberpsychosis)

        let calm = try Bitmap(Stage(data: normal))
        let stressed = try Bitmap(Stage(data: critical))
        let shifted = try Bitmap(Stage(data: critical, phase: 0.81))
        #expect(calm.width == 348 && calm.height == 196 && stressed.width == 348 && stressed.height == 196)

        // Gauge column: the overdrive zone lights red only under strain.
        let columns = MacAnatomyLayout.columns(for: 348)
        let gauge = CGRect(x: 0, y: 0, width: columns.gauge, height: 196)
        let calmRed = calm.count(in: gauge, where: Self.isDanger)
        let stressedRed = stressed.count(in: gauge, where: Self.isDanger)
        #expect(calm.count(in: gauge) { $0.0 + $0.1 + $0.2 > 120 } > 200, "Gauge must render in the calm state")
        #expect(stressedRed > calmRed + 400, "red overdrive pixels: calm \(calmRed), stressed \(stressedRed)")

        // MEM bank on the schematic, padded by the spark reach.
        let canvasX = columns.gauge + MacAnatomyLayout.gaugeGap + columns.column
        let canvas = CGSize(width: 348 - canvasX - columns.column, height: 196)
        let layout = MacAnatomyLayout(.macMini)
        let reach = SparkGeometry.maxReach(.critical)
        let bank = try #require(layout.components[.memory]).map {
            $0.applying(layout.transform(in: canvas)).offsetBy(dx: canvasX, dy: 0).insetBy(dx: -reach, dy: -reach)
        }
        #expect(!bank.isEmpty)
        var changed = 0, phaseChanged = 0, calmMemRed = 0, stressedMemRed = 0
        for region in bank {
            changed += stressed.differences(from: calm, in: region)
            phaseChanged += stressed.differences(from: shifted, in: region)
            calmMemRed += calm.count(in: region, where: Self.isDanger)
            stressedMemRed += stressed.count(in: region, where: Self.isDanger)
        }
        #expect(changed > 1_500, "MEM region changed pixels: \(changed)")
        // Only the arcs depend on the phase, so a different phase must move pixels around the MEM bank.
        #expect(phaseChanged > 800, "MEM spark pixels moved by phase: \(phaseChanged)")
        #expect(stressedMemRed > calmMemRed + 120, "MEM red pixels: calm \(calmMemRed), stressed \(stressedMemRed)")
    }

    @MainActor @Test func reduceMotionStillDrawsStaticFaultArcs() throws {
        _ = PanelFonts.shared
        let critical = PanelData(try PanelFixtures.cyberpsychosisScreen())
        let reduced = DisplayOptions(reduceMotion: true)
        let calm = try Bitmap(Stage(data: PanelData(try PanelFixtures.screen()), options: reduced))
        let still = try Bitmap(Stage(data: critical, options: reduced))
        let again = try Bitmap(Stage(data: critical, options: reduced))
        let columns = MacAnatomyLayout.columns(for: 348)
        let canvasX = CGFloat(columns.gauge + MacAnatomyLayout.gaugeGap + columns.column)
        let center = CGRect(x: canvasX, y: 0, width: 348 - canvasX - columns.column, height: 196)
        #expect(still.differences(from: again, in: CGRect(x: 0, y: 0, width: 348, height: 196)) == 0)
        #expect(still.differences(from: calm, in: center) > 300)
        #expect(still.count(in: CGRect(x: 0, y: 0, width: columns.gauge, height: 196), where: Self.isDanger) > 150)
    }
}

extension CyberStrainTests {
    @Test func swiftalGaugeTracksOverdriveThresholdAndAccessibleCauses() throws {
        let scores = [0, 1, 16, 17, 64, 65, 79, 80, 89, 90, 100]
        #expect(scores.map(SwiftalMacAnatomySection.litSegments) == [0, 1, 1, 2, 4, 5, 5, 6, 6, 7, 7])
        for locale in ["ko", "en"] {
            let state = try L10n.withLocale(locale) {
                SwiftalPanelState(data: PanelData(try PanelFixtures.cyberpsychosisScreen()),
                                  size: CGSize(width: 320, height: 760))
            }
            let strain = state.data.strain
            let root = SwiftalMainPanelView(state: state, streams: .init(state.data.screen))
            let scene = SwiftalEngine(root: root, viewport: Size2D(width: 320, height: 760)).buildSceneSync()
            let gauge = try #require(scene.accessibilityNodes.first { $0.identifier == "strain.gauge" })
            #expect(gauge.label == L10n.withLocale(locale) { strain.accessibilityLabel })
            #expect(gauge.help == L10n.withLocale(locale) { strain.helpText })
            #expect(gauge.role == .staticText && gauge.scrollGroup == 1)
            #expect(scene.textRuns.contains { $0.text == "OVR" })
            #expect(scene.primitives.contains { $0.effect?.kind == .sparks && $0.frame.midX == gauge.frame.midX })
            let memory = try #require(scene.accessibilityNodes.first { $0.identifier == "metric.memory" })
            #expect(strain.causes(for: .memory).allSatisfy { memory.label?.contains($0.text) == true })
        }
    }

    @Test func swiftalPanelSeparatesFanRPMFromHeatAndRespectsDisplayOptions() throws {
        let sample = try PanelFixtures.cyberpsychosisScreen()
        let viewport = Size2D(width: 380, height: 760)
        let streams = SwiftalPanelChartStreams(sample)
        func panel(_ rpm: Double, _ temp: Double, options: DisplayOptions = .init()) -> SwiftalEngine {
            var screen = sample
            screen.sample?.sensors?.fans[0].rpm = rpm
            screen.sample?.sensors?.cpuTempCelsius = temp
            screen.sample?.sensors?.gpuTempCelsius = temp
            screen.sample?.thermalState = "nominal"
            let state = SwiftalPanelState(data: PanelData(screen), theme: Theme(options: options),
                                          size: CGSize(width: 380, height: 760), fanRotors: [GPURotor(rate: 1)])
            return SwiftalEngine(root: SwiftalMainPanelView(state: state, streams: streams), viewport: viewport)
        }
        let cool = panel(0, 40).buildSceneSync()
        let hot = panel(0, 96).buildSceneSync()
        #expect(!hot.primitives.contains { $0.motion.isAnimated })
        #expect(hot.primitives.map(\.glowRadius).max()! > cool.primitives.map(\.glowRadius).max()!)
        let spinning = panel(2400, 40).buildSceneSync()
        let warmer = panel(2400, 80).buildSceneSync()
        let rates = spinning.primitives.filter { $0.motion.isAnimated }.map(\.motion.rate)
        #expect(rates.count == 38)
        #expect(rates == warmer.primitives.filter { $0.motion.isAnimated }.map(\.motion.rate))
        let reduced = panel(2400, 96, options: .init(reduceMotion: true)).buildSceneSync()
        #expect(!reduced.primitives.contains { $0.motion.isAnimated || ($0.effect?.speed ?? 0) != 0 })
        #expect(reduced.primitives.contains { $0.effect?.kind == .stripes })
        let contrast = panel(2400, 96, options: .init(increaseContrast: true)).buildSceneSync()
        #expect(!contrast.primitives.contains { $0.effect?.kind == .grid || $0.effect?.kind == .shimmer })
        #expect(contrast.primitives.contains { $0.kind == .sparklineSlot && $0.borderWidth == 2 })
    }
}
