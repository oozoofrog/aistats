import Foundation
import Swiftal
import Testing
import simd
@testable import CydeckMenu

struct UpdateModelTests {
    @Test func modelIsCompleteAndRejectsTruncation() throws {
        let url = try #require(UpdateModel.url)
        let data = try Data(contentsOf: url)
        let model = try #require(UpdateModel(data: data))
        #expect(UpdateModel(data: data.prefix(27)) == nil)
        #expect(UpdateModel(data: data.dropLast()) == nil)
        let v = model.vertices
        #expect(v.contains { $0.part == .hair && $0.p.y < 9 })
        #expect(v.contains { $0.part == .hair && $0.p.y > 94 })
        #expect(v.contains { $0.part == .outline && $0.p.z > 12 })
        #expect(v.contains { $0.part == .body && (110...130).contains($0.p.y) })
        for side: Float in [-1, 1] {
            #expect(v.contains { $0.p.x * side > 0 && $0.p.y > 185 && $0.p.z > 10 })
        }
    }

    @MainActor @Test func bothReturningCurlsSurviveTheReadyDissolve() throws {
        let model = try #require(UpdateModel.load())
        let echo = try #require(UpdateEcho(.ready, reduceMotion: false))
        let size = Size2D(width: 320, height: 380)
        let pose = UpdatePose(focus: .init(x: 160, y: 180), spread: 220, side: 48)
        let view = UpdateArtwork(echo: echo, pose: pose, size: size, animated: true)
        let scene = SwiftalEngine(root: view, viewport: size).buildSceneSync()
        let flow = try #require(scene.particleAttraction)
        var outer = SIMD2<Float>.zero
        for anchor in model.anchors {
            let vertex = model.surface(at: anchor)
            guard vertex.finish == UpdateModel.curl else { continue }
            let p = vertex.p
            let distance = abs(p.x) * 260 / (260 - p.z) * pose.spread / 150
            let side = p.x < 0 ? 0 : 1
            outer[side] = max(outer[side], distance)
        }
        #expect(outer.min() > pose.spread * 0.20)
        #expect(outer.max() < flow.protectedRadius * 0.94)
    }

    @Test func suitPreservesPairedVolumesOverTheRibCage() throws {
        let model = try #require(UpdateModel.load())
        let cloth = model.vertices.filter { $0.part == .body && $0.finish == 0 && $0.p.z > 0 }
        func depth(_ side: Float, _ xs: ClosedRange<Float>, _ ys: ClosedRange<Float>) throws -> Float {
            try #require(cloth.lazy.filter { xs.contains(side * $0.p.x) && ys.contains($0.p.y) }
                .map { $0.p.z }.max())
        }
        let sternum = try depth(1, -1.8...1.8, 54...59)
        for side: Float in [-1, 1] {
            let crest = try depth(side, 5...10, 54...59)
            let rib = try depth(side, 5...10, 63...67)
            let flank = try depth(side, 11...14, 54...59)
            // A single pointed vertex can pass the depth test. Check
            // that both sides stay broad before turning into the flank.
            let medial = try depth(side, 2...4.5, 54...59)
            let lateral = try depth(side, 10...11, 54...59)
            #expect(crest > sternum + 0.8)
            #expect(crest > rib + 1.5)
            #expect(crest > flank)
            #expect(crest - min(medial, lateral) < 1.2)
        }
    }

    @Test func upperFrontHasNoRaisedLinesOrLightTraces() throws {
        let model = try #require(UpdateModel.load())
        let bands = model.vertices.filter { $0.finish == UpdateModel.piping && $0.p.y < 67 }
        #expect(!bands.isEmpty)
        #expect(bands.allSatisfy { $0.p.z < 0 })
        #expect(model.anchors.allSatisfy { anchor in
            let vertex = model.surface(at: anchor)
            return vertex.finish != UpdateModel.piping
        })
    }

    @Test func keyLightReachesTheBackAndLeavesTheFrontInShadow() {
        let shoulder = SIMD3<Float>(14, 44, 2)
        let back = UpdateModel.diffuse(at: shoulder, normal: [0, 0, -1])
        let front = UpdateModel.diffuse(at: shoulder, normal: [0, 0, 1])
        let outer = UpdateModel.diffuse(at: shoulder, normal: [1, 0, 0])
        #expect(back > 4 * front)
        #expect(outer > front)
        #expect(front < 0.12)
    }

    @Test func redLightFallsAcrossTheFabricFromTheRight() throws {
        let bounds = Rect2D(width: 150, height: 100)
        let pose = UpdatePose(focus: .init(x: 75, y: 52), spread: 150, side: 34)
        let echo = try #require(UpdateEcho(.ready, reduceMotion: true))
        var out = PrimitiveEmitter(bounds: bounds)
        echo.draw(&out, in: bounds, pose: pose, rig: UpdateRig(pose))
        // Matching patches of the torso, away from the cube, hair and hands.
        func energy(_ x: Float) -> Float {
            out.primitives.filter { abs($0.param0 - x) < 3 && abs($0.param1 - 83) < 5 }
                .reduce(0) { $0 + $1.fill.r * $1.fill.a }
        }
        let left = energy(68), right = energy(82)
        #expect(left > 0)
        #expect(right > 2 * left)
    }

    @Test func projectedGrainsStayFixedWithOrWithoutReducedMotion() throws {
        let bounds = Rect2D(width: 150, height: 100)
        let pose = UpdatePose(focus: .init(x: 75, y: 52), spread: 150, side: 34)
        for reduced in [false, true] {
            let echo = try #require(UpdateEcho(.ready, reduceMotion: reduced))
            var out = PrimitiveEmitter(bounds: bounds)
            echo.draw(&out, in: bounds, pose: pose, rig: UpdateRig(pose))
            #expect(!out.primitives.contains { $0.isFlowPoint || $0.motion.isAnimated })
            let cloth = out.primitives.filter { abs($0.param0 - 75) < 9 && (77...88).contains($0.param1) }
            #expect(cloth.count > 100)
            #expect(cloth.allSatisfy { $0.glowRadius == 0 })
        }
    }

    @Test func allSurfaceAnchorsAreBoundToFiniteGeometry() throws {
        let model = try #require(UpdateModel.load())
        var segments = Set<UpdateModel.Part>()
        var tips = Set<UInt8>()
        for anchor in model.anchors {
            let vertex = model.surface(at: anchor)
            guard simd_length_squared(vertex.p).isFinite, simd_length_squared(vertex.normal).isFinite,
                  (0...1.00001).contains(vertex.wristWeight) else {
                Issue.record("Invalid surface sample on triangle \(anchor.triangle)")
                return
            }
            segments.insert(vertex.part)
            if vertex.part == .hand && vertex.wristWeight > 0.99 {
                tips.insert(vertex.p.x < 0 ? 1 : 2)
            }
        }
        #expect(segments == [.body, .outline, .hair, .upperArm, .hand])
        #expect(tips == [1, 2])
    }
}
