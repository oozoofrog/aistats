import Foundation
import Swiftal
import simd
import Testing
@testable import CydeckMenu

struct OfferingTests {
    typealias Pose = UpdateOffering

    // A sphere projects to the circle of tangent rays. Its nearest point
    // is on the optical axis, so it cannot also be a full radius off-axis.
    // Work in the hand's pre-lens coordinates. The prism pulses by up to
    // 10.5% relative to the anchored figure, on top of the hover allowance.
    private func hoverRadius(_ pose: UpdatePose) -> Float {
        let prism = UpdateCube.prism(pose)
        let r = prism.side * sqrt(Float(3)) / 2
        let ratio = r / prism.focalDistance
        return 1.3 * 1.105 * r / sqrt(1 - ratio * ratio)
    }

    @Test func releasedPoseLooksPastTheCubeAndOpensBothArms() {
        let degrees: Float = 180 / .pi
        // Use the authored facial basis, including the bow baked into Alt.glb.
        let face = simd_quatf(angle: 0.105, axis: [0,1,0]) * simd_quatf(angle: -0.43, axis: [1,0,0])
        func axis(_ n: Pose.Point) -> Pose.Point {
            Pose.pose(Pose.neck, normal: face.act(n), part: .outline).1
        }
        let forward = axis([0,0,1]), up = axis([0,-1,0])
        let down = asin(forward.y) * degrees
        let roll = atan2(up.x, -up.y) * degrees
        #expect(abs(down - 12) < 1 && abs(roll - 6) < 1)
        #expect(abs(atan2(forward.x, forward.z) * degrees + 2) < 1)

        let left = Pose.left, right = Pose.right
        let across = Pose.project(right.shoulder) - Pose.project(left.shoulder)
        let slope = atan2(across.y, across.x) * degrees
        #expect(abs(slope - 6) < 1 && right.shoulder.z > left.shoulder.z)
        #expect(Pose.project(left.elbow).y < Pose.project(right.elbow).y)
        #expect(Pose.project(left.wrist).y < Pose.project(left.elbow).y)
        #expect(Pose.project(left.wrist).y < Pose.project(right.wrist).y)
        for (arm, spread, bend) in [(left, Float(-24), Float(123)), (right, 23, 112)] {
            let upper = Pose.project(arm.elbow) - Pose.project(arm.shoulder)
            let angle = atan2(upper.x, upper.y) * degrees
            let a = simd_normalize(arm.shoulder - arm.elbow)
            let b = simd_normalize(arm.wrist - arm.elbow)
            let interior = acos(simd_dot(a, b)) * degrees
            #expect(abs(angle - spread) < 1)
            #expect(abs(interior - bend) < 1)
        }
    }

    @Test func bothHandsPresentTheCubeWithoutCrossingOrStretching() throws {
        let lens = Pose.project(Pose.cube)
        #expect(lens.x == 0 && lens.y == 0)
        for arm in [Pose.left, Pose.right] {
            #expect(abs(simd_distance(arm.shoulder, arm.elbow)
                        - simd_distance(UpdateRig.shoulder, UpdateRig.elbow)) < 0.01)
            #expect(abs(simd_distance(arm.elbow, arm.wrist)
                        - simd_distance(UpdateRig.elbow, UpdateRig.wrist)) < 0.01)
            #expect(arm.shoulder.z > Pose.plane && arm.shoulder.y < Pose.cube.y)
            #expect(arm.elbow.z > arm.shoulder.z && arm.wrist.z > arm.elbow.z)
            #expect(arm.wrist.y > Pose.cube.y && arm.wrist.z < Pose.cube.z)
        }
        let spine = simd_normalize(Pose.body(Pose.neck - [0,0,2]) - Pose.waist)
        #expect(abs(asin(spine.z) * 180 / .pi - 39) < 0.1)
        let model = try #require(UpdateModel.load())
        let posed = model.vertices.map { Pose.pose($0.p, normal: $0.normal, part: $0.part).0 }
        let waist = posed.indices.filter { model.vertices[$0].part == .body && (67...69).contains(model.vertices[$0].p.y) }
        let face = posed.indices.filter { model.vertices[$0].part == .outline }
        #expect(!waist.isEmpty && waist.allSatisfy { posed[$0].z < Pose.plane })
        #expect(!face.isEmpty && face.allSatisfy { posed[$0].z > Pose.plane && posed[$0].y < Pose.cube.y })
        let tips = posed.indices.filter { model.vertices[$0].fingertip > 0 }
        for side: Float in [-1, 1] {
            let digits = tips.filter { model.vertices[$0].p.x * side > 0 }
            #expect(digits.count == 5)
            #expect(digits.allSatisfy { posed[$0].x * side > 1 })
            let ordered = digits.sorted { model.vertices[$0].fingertip < model.vertices[$1].fingertip }
            let heights = ordered.map { Pose.project(posed[$0]).y }
            #expect(zip(heights, heights.dropFirst()).allSatisfy { $0 < $1 })
        }
        #expect(tips.allSatisfy { posed[$0].y > Pose.cube.y })
        let nearestHand = try #require(posed.indices.lazy.filter { model.vertices[$0].part == .hand }
            .map { posed[$0].z }.max())
        let hud = UpdatePose.compact(xray: false, bounds: Rect2D(width: 320, height: 48))
        let panel = UpdatePose.assembly(in: Rect2D(width: 380, height: 760))
        // Even at rest under Reduce Motion (no assembly zoom), the back
        // vertex of the rotating, hovered cube clears the entire hand mesh.
        for pose in [hud, hud.toward(panel, at: 0.5), panel] {
            let bodyScale = pose.spread / 150 * UpdateRelief.figureScale(expansion: pose.expansion)
            let radius = UpdateCube.prism(pose).side / 2
            let halfSide = radius / (bodyScale * Pose.magnification(at: Pose.cube.z))
            let rear = Pose.cube.z - 1.3 * sqrt(Float(3)) * halfSide
            #expect(rear > nearestHand)
            #expect(Pose.cube.z - sqrt(Float(3)) * halfSide - nearestHand > halfSide)
        }
        // The projected envelope must clear all ten fingertips.
        for width: Float in [320, 380] {
            let pose = UpdatePose.assembly(in: Rect2D(width: width, height: 760))
            let hover = hoverRadius(pose)
            let scale = pose.spread / 150 * UpdateRelief.assemblyScale
            #expect(tips.allSatisfy { Pose.project(posed[$0]).y * scale > hover })
        }
    }

    @MainActor @Test func bothPalmsStayOpenThroughTheHUDTransition() throws {
        let model = try #require(UpdateModel.load())
        let echo = try #require(UpdateEcho(.ready, reduceMotion: false))
        let bounds = Rect2D(width: 380, height: 760)
        let hud = UpdatePose.compact(xray: false, bounds: Rect2D(width: 380, height: 48))
        let panel = UpdatePose.assembly(in: bounds)
        var previousSpan: Float = 0
        for t: Float in [0, 0.5, 1] {
            let pose = hud.toward(panel, at: t)
            let view = UpdateRelief(echo: echo, pose: pose, size: bounds.size, animated: false)
            let scene = SwiftalEngine(root: view, viewport: bounds.size).buildSceneSync()
            let mesh = try #require(scene.meshes3D.first { $0.id == UpdateRelief.meshID }?.mesh)
            let source = model.vertices.filter { $0.p.y <= 97 && (t > 0 || $0.part == .hand) }
            let tips = zip(source, mesh.vertices).filter { $0.0.fingertip > 0 }
            let hover = hoverRadius(pose)
            for side: Float in [-1, 1] {
                let digits = tips.filter { $0.0.p.x * side > 0 }.map { $0.1 }
                #expect(digits.count == 5)
                #expect(digits.allSatisfy { v in
                    let p = SIMD2(v.position.x, v.position.y) * (pose.spread / 150)
                    return v.emissive > 0 && p.x * side > 0 && p.y > 0 && simd_length(p) > hover
                })
            }
            let span = tips.reduce(Float(0)) { $0 + abs($1.1.position.x) }
            #expect(span > previousSpan)
            previousSpan = span
        }
    }

    @Test func bendingLeavesNoStretchedSeamAtTheCuffOrShoulder() throws {
        let model = try #require(UpdateModel.load())
        let posed = model.vertices.map { Pose.pose($0.p, normal: $0.normal, part: $0.part).0 }
        var stretch: Float = 0
        for t in stride(from: 0, to: model.indices.count, by: 3) {
            for k in 0...2 {
                let i = Int(model.indices[t+k]), j = Int(model.indices[t+(k+1)%3])
                let a = model.vertices[i], b = model.vertices[j]
                guard a.part != .hair && a.part != .outline && a.p.y > 38 && a.p.y < 87 else { continue }
                let rest = simd_distance(a.p, b.p)
                guard rest > 0.001 else { continue }
                stretch = max(stretch, simd_distance(posed[i], posed[j]) / rest)
            }
        }
        if ProcessInfo.processInfo.environment["ALT_LIVE_CHECK"] != nil {
            print("ALT joint max=\(stretch)")
        }
        #expect(stretch >= 1 && stretch < 2)
    }

    @Test func raisedArmsKeepTheDeltoidsOverTheHumeri() throws {
        let model = try #require(UpdateModel.load())
        let posed = model.vertices.map { Pose.pose($0.p, normal: $0.normal, part: $0.part) }
        let seam = model.vertices.map { v in
            (v.part == .body || v.part == .upperArm) && v.finish == 0
                && abs(v.p.x) > 10 && (34...68).contains(v.p.y)
        }
        // The renderer uses Y-down coordinates. Check the actual triangle
        // winding against the transported normals on both sides of the fold.
        var inverted = 0, triangles = 0
        for k in stride(from: 0, to: model.indices.count, by: 3) {
            let i = Int(model.indices[k]), j = Int(model.indices[k+1]), l = Int(model.indices[k+2])
            guard seam[i] && seam[j] && seam[l] else { continue }
            let a = model.vertices[i], b = model.vertices[j], c = model.vertices[l]
            let rest = simd_cross(c.p - a.p, b.p - a.p)
            let raised = simd_cross(posed[l].0 - posed[i].0, posed[j].0 - posed[i].0)
            if simd_dot(rest, a.normal + b.normal + c.normal) <= 0 ||
                simd_dot(raised, posed[i].1 + posed[j].1 + posed[l].1) <= 0 { inverted += 1 }
            triangles += 1
        }
        #expect(triangles > 0 && inverted == 0)

        for arm in [Pose.left, Pose.right] {
            let axis = simd_normalize(arm.elbow - arm.shoulder)
            let front = simd_normalize(simd_cross(SIMD3<Float>(1, 0, 0), axis))
            let sign: Float = arm.shoulder.x < 0 ? -1 : 1
            let lateral = sign * simd_cross(axis, front)
            // Sample in centimetres along the bone, before camera projection.
            // A pinched sleeve can pass the edge-length test yet leave the
            // whole anterior surface behind the humerus when the arm reaches.
            let sleeve = model.vertices.indices.filter {
                model.vertices[$0].part == .upperArm && sign * model.vertices[$0].p.x > 0
            }.map { posed[$0].0 - arm.shoulder }
            func section(_ depth: Float) throws -> (front: Float, outside: Float) {
                let band = sleeve.filter { abs(simd_dot($0, axis) - depth) < 1.2 }
                let forward = try #require(band.map { simd_dot($0, front) }.max())
                let rear = try #require(band.map { simd_dot($0, front) }.min())
                let outside = try #require(band.map { simd_dot($0, lateral) }.max())
                #expect(forward > 0 && rear < 0)
                return (forward, outside)
            }
            let cap = try section(6), upper = try section(12), shaft = try section(18)
            #expect(cap.front > 0.7 * shaft.front)
            #expect(cap.outside > upper.outside && upper.outside > shaft.outside)
        }
    }
}
