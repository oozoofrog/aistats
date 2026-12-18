import AppKit
import Swiftal
import Testing

@testable import CydeckMenu

/// Preview timing only. The app receives these phases from its updater.
private struct Moment {
    static let fps = 24
    static let count = 216
    let frame: Int
    var phase: UpdatePhase {
        switch frame {
        case ..<30: .available
        case 30..<114: .downloading((frame - 30) * 100 / 84)
        case 114..<156: .verifying
        default: .ready
        }
    }
}

struct AltFlowStudyTests {
    private let size = Size2D(width: 320, height: 400)
    private let pose = UpdatePose(focus: .init(x: 160, y: 221), spread: 604, side: 153)

    @MainActor private func scene(
        frame: Int, pattern: ReliefInk.Pattern, reduced: Bool = false,
        compact: Bool = false
    ) throws -> RenderScene {
        let echo = try #require(UpdateEcho(Moment(frame: frame).phase, reduceMotion: reduced))
        let viewport = compact ? Size2D(width: 320, height: 48) : size
        let layout =
            compact ? UpdatePose.compact(xray: false, bounds: .init(origin: .zero, size: viewport)) : pose
        let view = UpdateArtwork(
            echo: echo, pose: layout, size: viewport, animated: true, gain: 0)
        let engine = SwiftalEngine(
            root: view, viewport: viewport, scale: 2,
            clearColor: .clear)
        // The historical direction comparison is a test fixture only.
        var scene = engine.buildSceneSync()
        let layer = try #require(scene.meshes3D.firstIndex { $0.id == UpdateRelief.meshID })
        scene.meshes3D[layer].mesh.reliefInk?.glyphMotion = .stream
        scene.meshes3D[layer].mesh.reliefInk?.pattern = pattern
        let cube = scene.spatialLayers.first { $0.id == "update.cube" }
        try #require((cube != nil) == echo.packageVisible)
        if let cube {
            #expect(abs(cube.frame.midX - layout.focus.x) < 0.1)
            #expect(abs(cube.frame.midY - layout.focus.y) < 0.1)
        }
        return scene
    }

    @MainActor @Test func inkUsesTheSculptureAndRespectsReduceMotion() throws {
        let full = try scene(frame: 90, pattern: .counterflow)
        let mesh = try #require(full.meshes3D.first { $0.id == "update.figure" }?.mesh)
        let model = try #require(UpdateModel.load())
        #expect(!mesh.indices.isEmpty && mesh.indices.count < model.indices.count)
        #expect(mesh.vertices.count < model.vertices.count)
        #expect(mesh.vertices.allSatisfy { $0.position.y <= 45 })
        #expect(mesh.vertices.contains { $0.color.w == 0 })
        #expect(mesh.vertices.contains { $0.color.w > 0 && $0.color.w < 1 })
        #expect(mesh.reliefInk?.particlesOnly == true)
        #expect(mesh.reliefInk?.glyphOverlay == true)
        #expect(mesh.vertices.allSatisfy { $0.isUnlit && $0.emissive > 0 })
        #expect(mesh.reliefInk?.animated == true)
        #expect(mesh.reliefInk?.pattern == .counterflow)
        let hud = try scene(frame: 156, pattern: .ascending, reduced: true, compact: true)
        let hand = try #require(hud.meshes3D.first { $0.id == "update.figure" }?.mesh)
        #expect(!hand.indices.isEmpty && hand.indices.count < mesh.indices.count)
        #expect(hand.indices.allSatisfy { $0 < hand.vertices.count })
        #expect(hand.reliefInk?.animated == false)
    }

    @MainActor @Test func transparentInkLeavesRealGapsAndDisappearsBelowTheWaist() throws {
        let renderer = try MetalBackgroundRenderer()
        let w = 640
        let h = 800
        let bitmap = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = try #require(
            CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap))
        ctx.setBlendMode(.copy)
        let pixels = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        func coverage(_ x: Range<Int>, _ y: Range<Int>) -> Double {
            var lit = 0
            for row in y {
                for col in x where pixels[4 * (w * row + col) + 3] != 0 { lit += 1 }
            }
            return Double(lit) / Double(x.count * y.count)
        }
        for pattern in ReliefInk.Pattern.allCases {
            let frame = try scene(frame: 90, pattern: pattern)
            // Hold the pose, pattern, clock and mesh fixed. Compare against
            // full-sized cells to catch a size change that merely aliases.
            var large = frame
            let index = try #require(large.meshes3D.firstIndex { $0.id == UpdateRelief.meshID })
            large.meshes3D[index].mesh.reliefInk?.unit *= 2
            let original = try renderer.renderOffscreen(scene: large, animationClock: 3.75)
            ctx.draw(original, in: CGRect(x: 0, y: 0, width: w, height: h))
            let coarseFace = coverage(290..<350, 190..<230)
            let coarseTorso = coverage(270..<370, 390..<480)
            let image = try renderer.renderOffscreen(scene: frame, animationClock: 3.75)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            let face = coverage(290..<350, 190..<230)
            let torso = coverage(270..<370, 390..<480)
            let waist = coverage(270..<370, 610..<662)
            // Only the strokes count as occupied, not the glyph's whole rectangle.
            let lit = coverage(435..<485, 335..<445)
            #expect(face > 1.5 * coarseFace && face < 0.32, "Face \(coarseFace) → \(face)")
            #expect(torso > 1.5 * coarseTorso && torso < 0.23, "Torso \(coarseTorso) → \(torso)")
            if ProcessInfo.processInfo.environment["ALT_LIVE_CHECK"] != nil {
                print("ALT density \(pattern) face \(coarseFace) → \(face) torso \(coarseTorso) → \(torso)")
            }
            #expect(lit > 1.5 * torso)
            let rgba = UnsafeRawPointer(pixels).assumingMemoryBound(to: UInt32.self)
            #expect((0..<(w*h)).allSatisfy { rgba[$0] == 0 || rgba[$0] == 0xff412bff })
            #expect(waist > 0 && waist < torso / 2)
            #expect(coverage(0..<w, 735..<h) == 0)
            #expect(coverage(0..<30, 0..<h) == 0)
        }
    }

    @Test func installationWaitsForTheVerifiedPackage() throws {
        for frame in [0, 30, 82, 113, 114, 155, 156, 215] {
            let echo = try #require(UpdateEcho(Moment(frame: frame).phase, reduceMotion: false))
            #expect(echo.packageVisible == (frame >= 156))
            #expect(echo.ready == (frame >= 156))
        }
    }

    @MainActor @Test func renderParticleStudies() throws {
        guard let path = ProcessInfo.processInfo.environment["ALT_FLOW_STUDIES"] else { return }
        let folder = URL(fileURLWithPath: path)
        let renderer = try MetalBackgroundRenderer()
        let w = Int(size.width) * 2
        let h = Int(size.height) * 2
        let bitmap = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = try #require(
            CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap))
        let bytes = try #require(ctx.data)
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setBlendMode(.copy)
        let variants: [(ReliefInk.Pattern, Bool)] =
            ReliefInk.Pattern.allCases.map { ($0, false) } + [(.counterflow, true)]
        for (pattern, isolated) in variants {
            let scenes = try [0, 114, 156].map { try scene(frame: $0, pattern: pattern) }
            let layer = try #require(scenes[0].meshes3D.firstIndex { $0.id == "update.figure" })
            let name = isolated ? "particles" : String(describing: pattern)
            let url = folder.appendingPathComponent(name + ".rgba")
            try Data().write(to: url)
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            for frame in 0..<Moment.count {
                let phase = Moment(frame: frame).phase
                let echo = try #require(UpdateEcho(phase, reduceMotion: false))
                try autoreleasepool {
                    var scene = scenes[isolated ? 0 : echo.ready ? 2 : echo.packageVisible ? 1 : 0]
                    scene.meshes3D[layer].mesh.reliefInk?.amount = isolated ? 1 : echo.density
                    let t = Double(frame) / Double(Moment.fps)
                    let image = try renderer.renderOffscreen(scene: scene, animationClock: t)
                    try #require(image.width == w && image.height == h)
                    ctx.draw(image, in: rect)
                    try file.write(contentsOf: Data(bytesNoCopy: bytes, count: w * h * 4, deallocator: .none))
                }
            }
            print("ALT study \(name) · \(Moment.count) frames")
        }
    }
}
