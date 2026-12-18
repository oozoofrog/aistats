import Foundation
import Swiftal
import simd
import Testing
@testable import CydeckMenu

struct OfferingReachTests {
    @Test func bothArmsAdvanceTogetherAndFingersOpenAfterContact() throws {
        let pose = UpdatePose.assembly(in: .init(width: 380, height: 760))
        let transition = UpdateRelief.transition(pose, entering: true)
        let window = try #require(transition.approachWindow)
        let crossing = try #require(transition.depthCrossing)
        #expect(!transition.contactWake)
        #expect(Float(UpdateMotion.limit(for: .downloading(49))) < crossing.x)
        #expect(crossing.x < Float(UpdateMotion.limit(for: .downloading(50))))
        #expect(crossing.y <= window.w && crossing.z < 0 && crossing.w > 0)
        let seconds = Double(window.w - window.x) * UpdateEcho.assemblyDuration
        #expect((2.7...3.3).contains(seconds))
        #expect(window.x < window.z && window.z < window.y && window.y < window.w)
        #expect(window.w <= Float(UpdateMotion.limit(for: .verifying)))
        let model = try #require(UpdateModel.load())
        for side: Float in [-1, 1] {
            let wrist = side < 0 ? UpdateRig.wrist : UpdateRig.rightWrist
            let end = UpdateOffering.pose(wrist, normal: .zero, part: .hand).0
            let start = UpdateOffering.pose(wrist, normal: .zero, part: .hand, reaching: true).0
            #expect(start.z < end.z && start.y > end.y && abs(start.x) > abs(end.x))
            #expect(UpdateOffering.foldedFingers(wrist) == wrist)
            let digits = model.vertices.filter { $0.fingertip > 0 && $0.p.x * side > 0 }
            #expect(digits.count == 5)
            var pad = SIMD2<Float>.zero
            var lastY = -Float.infinity
            for v in digits.sorted(by: { $0.fingertip < $1.fingertip }) {
                let final = UpdateRelief.offeringVertex(v).position
                let delta = UpdateRelief.approach(v, final: final)
                let original = final + delta.primary + delta.secondary
                #expect(original.z < final.z && original.x * side > 0 && original.y > 0)
                #expect(original.y > lastY)
                lastY = original.y
                if v.fingertip <= 2 { pad += SIMD2(original.x, original.y) * 0.5 }
                // The thumb remains open while the four long fingers unfurl.
                if v.fingertip == 1 {
                    #expect(simd_length(delta.secondary) < 0.5)
                } else {
                    #expect(delta.secondary.y < -1)
                }
            }
            let c = transition.contacts
            let contact = side < 0 ? SIMD2(c.x, c.y) : SIMD2(c.z, c.w)
            #expect(simd_distance(contact, pad * (transition.extent / 150)) < 0.001)
        }
    }

    @MainActor @Test func onlyTheHandsBreakThroughBeforeTheCrown() throws {
        let size = Size2D(width: 380, height: 760)
        let pose = UpdatePose.assembly(in: .init(width: size.width, height: size.height))
        let start = 50.0
        let intake = UpdateNotice(phase: .verifying, release: nil, signalAt: start)
        let stage = UpdateIntake(notice: intake, pose: pose, size: size, inFlight: true)
        let scene = SwiftalEngine(root: stage, viewport: size, scale: 2, clearColor: .clear).buildSceneSync()
        let renderer = try MetalBackgroundRenderer()
        let unit = pose.spread * UpdateRelief.assemblyScale / 150
        // Sample the actual transfer layer. Accents drawn at the depth of
        // the fingers would leak isolated red arcs above the projected face.
        func marks(_ seconds: Double) throws -> (crown: Int, left: Int, right: Int) {
            let image = try renderer.renderOffscreen(scene: scene, animationClock: start + seconds)
            let pixels = try #require(image.dataProvider?.data) as Data
            var crown = 0, left = 0, right = 0
            for y in 0..<image.height {
                let height = (Float(y) / 2 - pose.focus.y) / unit
                if height > -22 && height < 5 { continue }
                for x in 0..<image.width {
                    let i = y * image.bytesPerRow + 4*x
                    guard Int(pixels[i+2]) > Int(pixels[i])+40 else { continue }
                    if height <= -22 { crown += 1 }
                    else if x < image.width/2 { left += 1 }
                    else { right += 1 }
                }
            }
            return (crown, left, right)
        }
        let first = try marks(4.55)
        #expect(first.left > 50 && first.right > 50)
        #expect(first.crown == 0)
        let held = try marks(UpdateEcho.sealTime)
        #expect(held.crown > 100)
    }

    @MainActor @Test func metalShowsTheNearestSurfacesFirstAndLeavesNoDetachedTrace() throws {
        let renderer = try MetalBackgroundRenderer()
        let origin = 50.0
        let release = origin + 15
        let echo = try #require(UpdateEcho(.ready, reduceMotion: false))
        let returning = try #require(UpdateEcho(.restarting, reduceMotion: false,
                                               transit: .departing(commit: origin+12, release: release)))
        for compact in [false, true] {
            let bounds = compact ? Rect2D(width: 292, height: 48) : Rect2D(width: 320, height: 640)
            var pose = compact ? UpdatePose.compact(xray: false, bounds: bounds) : .assembly(in: bounds)
            pose.focus.x = bounds.midX
            func scene(_ echo: UpdateEcho) -> RenderScene {
                let root = UpdateArtwork(echo: echo, pose: pose, size: bounds.size, animated: true, pulse: origin)
                return SwiftalEngine(root: root, viewport: bounds.size, scale: 2, clearColor: .clear).buildSceneSync()
            }
            func frame(_ source: RenderScene, _ time: Double) throws -> Data {
                let image = try renderer.renderOffscreen(scene: source, animationClock: time)
                return try #require(image.dataProvider?.data) as Data
            }
            let current = scene(echo)
            let id = try #require(current.meshes3D.firstIndex { $0.id == UpdateRelief.meshID })
            let offsets = current.meshes3D[id].mesh.approachOffsets
            #expect(!offsets.isEmpty)
            var still = current
            still.meshes3D[id].mesh.approachOffsets = offsets.map { .init(primary: .zero, secondary: $0.secondary) }
            #expect(try frame(current, origin+4.6) != frame(still, origin+4.6))
            var open = current
            open.meshes3D[id].mesh.approachOffsets = offsets.map { .init(primary: $0.primary) }
            #expect(try frame(current, origin+4.9) != frame(open, origin+4.9))
            #expect(try frame(current, origin+UpdateEcho.sealTime) == frame(open, origin+UpdateEcho.sealTime))
            var legacy = current
            legacy.particleAttraction?.prismTransition?.approachWindow = nil
            legacy.particleAttraction?.prismTransition?.depthCrossing = nil
            #expect(try frame(current, origin+9) == frame(legacy, origin+9))
            let away = scene(returning)
            let transition = try #require(away.particleAttraction?.prismTransition)
            let crossing = try #require(transition.depthCrossing)
            #expect(!transition.contactWake)
            #expect(abs(crossing.w * 150 / transition.extent - 13.7) < 0.001)

            // Subtract a simultaneous cube-only frame. Near release both
            // hands must still interrupt the background, with no red marks
            // baked into the plane when we remove the depth-tested mesh.
            var empty = away
            empty.meshes3D.removeAll { $0.id == UpdateRelief.meshID }
            let late = release - 0.25
            let pixels = try frame(away, late)
            let glass = try frame(empty, late)
            let width = Int(bounds.width) * 2
            var hands = [0, 0]
            var detached = 0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                if Int(glass[i+2]) > Int(glass[i]) + 10 { detached += 1 }
                if Int(pixels[i+2]) > Int(glass[i+2]) + 20 {
                    hands[(i/4) % width < width/2 ? 0 : 1] += 1
                }
            }
            #expect(detached == 0)
            #expect(hands.allSatisfy { $0 > 0 })
            var wake = empty
            wake.particleAttraction?.prismTransition?.depthCrossing = nil
            wake.particleAttraction?.prismTransition?.contactWake = true
            #expect(try frame(wake, late) != glass)
            #expect(try frame(away, release).allSatisfy { $0 == 0 })
        }
    }
}
