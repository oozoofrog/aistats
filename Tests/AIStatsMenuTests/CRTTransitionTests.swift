import AppKit
import SwiftUI
import class Swiftal.SwiftalHostView
import struct Swiftal.CRTScreenEffect
import Testing
@testable import AIStatsMenu

struct CRTTransitionTests {
    @Test func overlayGlitchUsesGPUClockAndHonorsReduceMotion() {
        let launch = CRTScreenEffect.overlay(options: .init(), launching: true, overdrive: false)
        #expect(launch.clockDriven && launch.glitchIntensity == 1)
        let steady = CRTScreenEffect.overlay(options: .init(), launching: false, overdrive: true)
        #expect(steady.clockDriven && steady.glitchIntensity == 0.22)
        let reduced = CRTScreenEffect.overlay(options: .init(reduceMotion: true), launching: true, overdrive: true)
        #expect(!reduced.clockDriven && reduced.glitchIntensity == 0)
        let duration = CRTMath.transition(.powerOn).timeline.duration + CRTMath.transition(.glitch).timeline.duration
        #expect(duration == Float(CRTMath.launchDuration))
        #expect(CRTMath.transition(.powerOff).timeline.duration == Float(CRTMath.turnOffDuration))
    }

    @Test func launchLosesSyncThreeTimesThenSettles() {
        let curve = CRTMath.launchGlitch(progress:)
        #expect(curve(0) == 1)
        #expect(curve(1.0 / 3) > curve(1.0 / 6))
        #expect(curve(2.0 / 3) > curve(0.5))
        #expect(curve(1.0 / 3) > curve(2.0 / 3))
        #expect(curve(0.99) < 0.001)
        #expect(curve(1) == 0 && curve(2) == 0)
    }

    @MainActor @Test func burstStopsOnDisableCloseAndReduceMotion() {
        let driver = CRTScreenDriver()
        driver.configure(enabled: true, options: .init(), overdrive: true, launch: true)
        #expect(driver.isLaunching && driver.effect.glitchIntensity > 0.9)
        driver.configure(enabled: true, options: .init(reduceMotion: true), overdrive: true, launch: true)
        #expect(!driver.isLaunching && driver.effect.glitchIntensity == 0)
        #expect(driver.effect.enabled)
        driver.configure(enabled: true, options: .init(), overdrive: true)
        #expect(!driver.isLaunching && driver.effect.glitchIntensity == 0.22)
        driver.stop()
        #expect(!driver.isLaunching && driver.effect.glitchIntensity == 0)
        driver.configure(enabled: true, options: .init(), overdrive: false, launch: true)
        driver.configure(enabled: false, options: .init(), overdrive: true, launch: true)
        #expect(!driver.isLaunching && !driver.effect.enabled)
    }

    @MainActor @Test func panelBurstCompositesBothWidgetsOnceAndRestoresLiveHosts() async throws {
        let driver = CRTScreenDriver()
        let data = PanelData(try PanelFixtures.screen())
        let exposure = Exposure()
        let motion = HostMotion(host: "shader-test", clock: AnimationClock(time: { 0 }))
        motion.expose(exposure, data: data)
        defer {
            exposure.invalidate()
            motion.pause(closing: true)
        }
        let content = PanelContent(data: data, theme: Theme(), size: CGSize(width: S.panelWidth, height: S.panelHeight),
            decoration: DecorationContext(host: motion.host, exposure: exposure),
            cells: motion.cells, perform: { _, _ in }, refreshRegistrations: {}, confirm: { _ in })
        let container = NSHostingView(rootView: HostShell(crt: CRTController(), size: content.size,
                                                         panel: content, screenDriver: driver))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: content.size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = container
        func hostCount(_ view: NSView) -> Int {
            if view is SwiftalHostView { return 1 }
            return view.subviews.reduce(0) { $0 + hostCount($1) }
        }
        container.layoutSubtreeIfNeeded()
        #expect(hostCount(container) == 2)
        driver.configure(enabled: true, options: .init(), overdrive: false, launch: true)
        container.layoutSubtreeIfNeeded()
        #expect(hostCount(container) == 0)
        let deadline = ContinuousClock.now + .seconds(3)
        while driver.isLaunching && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!driver.isLaunching)
        #expect(driver.effect.enabled && driver.effect.glitchIntensity == 0)
        #expect(driver.effect.curvature == 0.028)
        #expect(content.scroll.overflow > 0)
        driver.configure(enabled: true, options: .init(increaseContrast: true), overdrive: false)
        #expect(driver.effect.curvature == 0.014
            && driver.effect.scanlineIntensity == CRTScreenEffect.cyberpunkCRT(highContrast: true).scanlineIntensity)
        driver.configure(enabled: false, options: .init(), overdrive: false)
        container.layoutSubtreeIfNeeded()
        #expect(hostCount(container) == 2)
    }

    @MainActor @Test func fullPanelShaderChangesHeaderBodyAndFooter() throws {
        try #require(CRTPanelShader.library != nil)
        let data = PanelData(try PanelFixtures.screen())
        let exposure = Exposure()
        let motion = HostMotion(host: "shader-test", clock: AnimationClock(time: { 0 }))
        motion.expose(exposure, data: data)
        defer {
            exposure.invalidate()
            motion.pause(closing: true)
        }
        let content = PanelContent(data: data, theme: Theme(), size: CGSize(width: S.panelWidth, height: S.panelHeight),
            decoration: DecorationContext(host: motion.host, exposure: exposure, usesCanvas: true),
            cells: motion.cells, perform: { _, _ in }, refreshRegistrations: {}, confirm: { _ in })
        func render(_ effect: CRTScreenEffect) throws -> NSBitmapImageRep {
            let renderer = ImageRenderer(content: CRTStageView(frame: .identity, screenEffect: effect) {
                PanelView(content: content, fixtureScrollOffset: 0)
            })
            renderer.scale = 2
            return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        }
        let plain = try render(.off)
        let steady = try render(.screen(glitch: 0, time: 0, options: .init()))
        let burst = try render(.screen(glitch: CRTMath.launchGlitch(progress: 1.0 / 3),
                                       time: Float(CRTMath.launchDuration / 3), options: .init()))
        for image in [plain, steady, burst] {
            var yellow = 0
            for x in stride(from: 60, to: 400, by: 4) {
                let pixel = try #require(image.colorAt(x: x, y: 60))
                if pixel.redComponent > 0.5 && pixel.greenComponent > 0.5 && pixel.blueComponent < 0.3 {
                    yellow += 1
                }
            }
            #expect(yellow > 20)
        }
        for rows in [32..<100, 200..<590, 620..<880, 895..<990, 1070..<1300, 1420..<1500] {
            var scanned = 0
            var torn = 0
            for y in stride(from: rows.lowerBound, to: rows.upperBound, by: 3) {
                for x in stride(from: 50, to: 710, by: 7) {
                    let original = try #require(plain.colorAt(x: x, y: y))
                    guard original.redComponent > 0.6 || original.greenComponent > 0.6 else { continue }
                    let crt = try #require(steady.colorAt(x: x, y: y))
                    let glitch = try #require(burst.colorAt(x: x, y: y))
                    if abs(original.greenComponent - crt.greenComponent) > 0.04 { scanned += 1 }
                    if abs(crt.redComponent - glitch.redComponent) > 0.15 { torn += 1 }
                }
            }
            #expect(scanned > 10, "Missing CRT in rows \(rows)")
            #expect(torn > 10, "Missing glitch in rows \(rows)")
        }
    }

    @Test func ignitionAndRasterExpansion() {
        check(.turningOn(progress: 0), x: 0.12, y: 0.012, content: 0, flash: 0.2,
              width: 0.04, beam: 0.85, dot: 1, lines: 0)
        check(.turningOn(progress: 0.14), x: 0.56, y: 0.012, content: 0.175, flash: 0.325,
              width: 0.52, beam: 0.925, dot: 0.5, lines: 0.175)
        check(.turningOn(progress: 0.28), x: 1, y: 0.012, content: 0.35, flash: 0.45,
              width: 1, beam: 0.9, dot: 0, lines: 0.35)
        check(.turningOn(progress: 0.55), x: 1, y: 0.8765, content: 0.675, flash: 0.265,
              width: 1, beam: 0.45, dot: 0, lines: 0.235)
        check(.turningOn(progress: 0.82), x: 1, y: 1, content: 1, flash: 0.08,
              width: 1, beam: 0, dot: 0, lines: 0.12)
        check(.turningOn(progress: 0.88), x: 1, y: 1, content: 1, flash: 0.08 * 2 / 3,
              width: 1, beam: 0, dot: 0, lines: 0.08)
        #expect(CRTMath.frame(for: .turningOn(progress: 1)) == .identity)
        #expect(CRTMath.frame(for: .on).isIdentity)
        #expect(!CRTMath.frame(for: .turningOn(progress: 0.99)).isIdentity)
    }

    @Test func collapsePinchAndAfterglow() {
        #expect(CRTMath.frame(for: .turningOff(progress: 0)) == .identity)
        check(.turningOff(progress: 0.14), x: 1, y: 0.840542293013, content: 0.86, flash: 0.14,
              width: 1, beam: 14.0 / 55, dot: 2.8 / 55, lines: 4.48 / 55)
        check(.turningOff(progress: 0.275), x: 1, y: 0.506, content: 0.725, flash: 0.275,
              width: 1, beam: 0.5, dot: 0.1, lines: 0.16)
        check(.turningOff(progress: 0.28), x: 1, y: 0.492528757325, content: 0.72, flash: 0.28,
              width: 1, beam: 28.0 / 55, dot: 5.6 / 55, lines: 8.96 / 55)
        check(.turningOff(progress: 0.55), x: 1, y: 0.012, content: 0.45, flash: 0.55,
              width: 1, beam: 1, dot: 0.2, lines: 0.32)
        check(.turningOff(progress: 0.715), x: 0.515, y: 0.012, content: 0.225, flash: 0.4,
              width: 0.52, beam: 0.6, dot: 0.6, lines: 0.16)
        check(.turningOff(progress: 0.88), x: 0.03, y: 0.012, content: 0, flash: 0.25,
              width: 0.04, beam: 0, dot: 1, lines: 0)
        check(.turningOff(progress: 0.94), x: 0.03, y: 0.012, content: 0, flash: 0.125,
              width: 0.04, beam: 0, dot: 0.5, lines: 0)
        #expect(CRTMath.frame(for: .turningOff(progress: 1)) == .dark)
        #expect(CRTMath.frame(for: .off) == .dark)
        #expect(!CRTFrame.dark.isIdentity)
    }

    private func check(_ phase: CRTPhase, x: Double, y: Double, content: Double, flash: Double,
                       width: Double, beam: Double, dot: Double, lines: Double,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let frame = CRTMath.frame(for: phase)
        let actual = [frame.scaleX, frame.scaleY, frame.contentOpacity, frame.flashOpacity,
                      frame.beamWidthFraction, frame.beamOpacity, frame.dotOpacity, frame.scanlineOpacity]
        let expected = [x, y, content, flash, width, beam, dot, lines]
        for (value, target) in zip(actual, expected) {
            #expect(abs(value - target) < 1e-10, "Expected \(target) at \(phase)", sourceLocation: sourceLocation)
        }
    }

    @Test func boundedCurvesAndClampedEndpoints() {
        for i in 0...100 {
            let p = Double(i) / 100
            for phase in [CRTPhase.turningOn(progress: p), .turningOff(progress: p)] {
                let frame = CRTMath.frame(for: phase)
                #expect((0.02...1).contains(frame.scaleX))
                #expect((0.008...1).contains(frame.scaleY))
                #expect((2...6).contains(frame.beamHeight))
                for value in [frame.contentOpacity, frame.flashOpacity, frame.beamWidthFraction,
                              frame.beamOpacity, frame.dotOpacity, frame.scanlineOpacity] {
                    #expect((0...1).contains(value))
                }
            }
        }
        #expect(CRTMath.frame(for: .turningOn(progress: -1)) == CRTMath.frame(for: .turningOn(progress: 0)))
        #expect(CRTMath.frame(for: .turningOn(progress: 2)) == .identity)
        #expect(CRTMath.frame(for: .turningOff(progress: -1)) == .identity)
        #expect(CRTMath.frame(for: .turningOff(progress: 2)) == .dark)
    }

    @Test func reducedFramesOnlyChangeOpacity() {
        func verify(_ phase: CRTPhase, opacity: Double) {
            let frame = CRTMath.frame(for: phase, reduceMotion: true)
            #expect(frame.scaleX == 1)
            #expect(frame.scaleY == 1)
            #expect(frame.contentOpacity == opacity)
            #expect(frame.flashOpacity == 0)
            #expect(frame.beamOpacity == 0)
            #expect(frame.dotOpacity == 0)
            #expect(frame.scanlineOpacity == 0)
        }
        verify(.off, opacity: 0)
        verify(.on, opacity: 1)
        for p in [-1.0, 0, 0.14, 0.28, 0.55, 0.88, 1, 2] {
            let opacity = min(1, max(0, p))
            verify(.turningOn(progress: p), opacity: opacity)
            verify(.turningOff(progress: p), opacity: 1 - opacity)
        }
    }

    @Test @MainActor func duplicateClosesKeepOriginalDeadlineAndDrainOnce() {
        #expect(CRTMath.fps == 120)
        #expect(Motion.oneShotFPS == 120)
        #expect(CRTMath.turnOffDuration == 0.22)
        #expect(CRTMath.turnOnDuration == 0.28)
        var now = 100.0
        let controller = CRTController(now: { now }, automaticallySchedules: false)
        #expect(controller.phase == .on)
        #expect(controller.frame.isIdentity)
        var calls: [Int] = []
        controller.playTurnOff {
            #expect(controller.phase == .off)
            calls.append(1)
        }
        #expect(controller.isClosing)
        #expect(controller.phase == .turningOff(progress: 0))
        now += 0.11
        controller.tick(now)
        let halfway = controller.phase
        guard case .turningOff(let progress) = halfway else {
            Issue.record("Close settled before its deadline")
            return
        }
        #expect(abs(progress - 0.5) < 1e-10)
        controller.playTurnOff { calls.append(2) }
        #expect(controller.phase == halfway)
        controller.tick(100.21999)
        #expect(calls.isEmpty)
        controller.tick(100.22)
        #expect(calls == [1, 2])
        #expect(!controller.isClosing)
        #expect(controller.frame == .dark)
        controller.tick(101)
        controller.playTurnOff { calls.append(3) }
        #expect(calls == [1, 2, 3])
    }

    @Test @MainActor func reopeningDropsEveryStaleClose() {
        var now = 0.0
        let controller = CRTController(now: { now })
        var calls = 0
        controller.playTurnOff { calls += 1 }
        controller.playTurnOff { calls += 1 }
        now = 0.11
        controller.tick(now)
        #expect(controller.phase == .turningOff(progress: 0.5))
        controller.playTurnOn()
        #expect(controller.phase == .turningOn(progress: 0))
        #expect(!controller.isClosing)
        controller.tick(0.25)
        #expect(controller.phase == .turningOn(progress: 0.5))
        controller.tick(now + 0.28)
        #expect(controller.phase == .on)
        #expect(calls == 0)
        controller.playTurnOff { calls += 1 }
        controller.tick(2)
        controller.tick(3)
        #expect(calls == 1)
    }

    @Test @MainActor func reducedMotionSettlesBothDirectionsSynchronously() {
        let controller = CRTController(now: { 0 })
        var calls = 0
        controller.playTurnOn()
        controller.tick(0.14)
        #expect(controller.phase == .turningOn(progress: 0.5))
        controller.reduceMotion = true
        #expect(controller.phase == .on)
        controller.playTurnOff { calls += 1 }
        #expect(controller.phase == .off)
        #expect(calls == 1)
        controller.playTurnOn()
        #expect(controller.phase == .on)
        controller.reduceMotion = false
        controller.playTurnOff { calls += 1 }
        controller.tick(0.1)
        controller.playTurnOff { calls += 1 }
        #expect(controller.isClosing)
        #expect(calls == 1)
        controller.reduceMotion = true
        #expect(controller.phase == .off)
        #expect(calls == 3)
        controller.tick(1)
        #expect(calls == 3)
    }

    @Test @MainActor func snapsIsolateReentrantCompletions() {
        let controller = CRTController(now: { 0 })
        var calls: [Int] = []
        controller.playTurnOff { calls.append(0) }
        controller.snapOpen()
        #expect(controller.phase == .on)
        controller.playTurnOff {
            calls.append(1)
            controller.playTurnOn()
            controller.playTurnOff { calls.append(3) }
        }
        controller.playTurnOff { calls.append(2) }
        controller.snapClosed()
        #expect(calls == [1, 2])
        #expect(controller.isClosing)
        controller.snapClosed()
        controller.snapClosed()
        #expect(controller.phase == .off)
        #expect(calls == [1, 2, 3])
    }

    @Test @MainActor func controllerStageRendersIsolatedDotBeforeGoingDark() throws {
        let controller = CRTController(now: { 0 })
        func sample(_ x: Int) throws -> NSColor {
            let stage = CRTStage(controller: controller) {
                Ink.yellow.color.frame(width: 100, height: 80)
            }
            let image = try #require(ImageRenderer(content: stage).cgImage)
            let pixels = NSBitmapImageRep(cgImage: image)
            return try #require(pixels.colorAt(x: x, y: 40)?.usingColorSpace(.sRGB))
        }
        let open = try sample(50)
        #expect(open.redComponent > 0.9)
        #expect(open.blueComponent < 0.1)
        controller.playTurnOff {}
        controller.tick(0.88 * CRTMath.turnOffDuration)
        let center = try sample(50)
        let side = try sample(20)
        #expect(center.blueComponent > 0.9)
        #expect(side.blueComponent < 0.15)
        controller.tick(CRTMath.turnOffDuration)
        let dark = try sample(50)
        #expect(dark == side)
    }

    @Test @MainActor func staticFramesRenderBeamAndTransformedContent() throws {
        for phase in [CRTPhase.turningOn(progress: 0.4), .turningOff(progress: 0.6)] {
            let stage = CRTStageView(frame: CRTMath.frame(for: phase)) {
                Ink.magenta.color.frame(width: 160, height: 120)
            }
            let image = try #require(ImageRenderer(content: stage).cgImage)
            #expect(image.width == 160)
            #expect(image.height == 120)
            let pixels = NSBitmapImageRep(cgImage: image)
            func sample(_ x: Int, _ y: Int) throws -> NSColor {
                try #require(pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            }
            let housing = try sample(4, 4)
            let beam = try sample(50, 60)
            let raster = try sample(4, 44)
            #expect(housing.alphaComponent > 0.99)
            #expect(housing.blueComponent < 0.15)
            #expect(beam.greenComponent > 0.6)
            #expect(beam.blueComponent > 0.7)
            if case .turningOn = phase {
                #expect(raster.redComponent > raster.greenComponent + 0.15)
            } else {
                #expect(raster == housing)
            }
        }
    }
}
