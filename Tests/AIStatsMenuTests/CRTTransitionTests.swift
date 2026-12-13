import AppKit
import SwiftUI
import Testing
@testable import AIStatsMenu

struct CRTTransitionTests {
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
        #expect(CRTMath.fps == 60)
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
