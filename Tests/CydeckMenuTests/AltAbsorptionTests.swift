import AppKit
import Swiftal
import Testing
@testable import CydeckMenu

@MainActor
struct AltAbsorptionTests {
    private let start = 250.0

    private func pixels(_ image: CGImage) throws -> Data {
        let data = try #require(image.dataProvider?.data)
        return data as Data
    }

    @Test func bothPalmsScatterLightButTheFacialShellStaysCrimson() throws {
        let palm = SIMD3<Float>(0, 62, 31)
        let toward = SIMD3<Float>(0, -1, 0)
        let red = UpdateRelief.crimson
        let facing = UpdateRelief.reflectedColor(at: palm, normal: toward, wrist: 1, lightZ: 31)
        let grazing = UpdateRelief.reflectedColor(at: palm, normal: [0.96, -0.28, 0], wrist: 1, lightZ: 31)
        let far = UpdateRelief.reflectedColor(at: palm, normal: toward, wrist: 1, lightZ: 47)
        #expect(facing.r > 0.55 && facing.g > 0.80 && facing.b > 0.96 && facing.a == red.a)
        #expect(red.b < grazing.b && grazing.b < facing.b)
        #expect(red.b < far.b && far.b < grazing.b)
        #expect(UpdateRelief.reflectedColor(at: palm, normal: -toward, wrist: 1, lightZ: 31) == red)
        #expect(UpdateRelief.reflectedColor(at: palm, normal: toward, wrist: 0.35, lightZ: 31) == red)
        #expect(UpdateRelief.reflectedColor(at: palm, normal: toward, wrist: 1, lightZ: 80) == red)
        let pose = UpdatePose.assembly(in: .init(width: 380, height: 760))
        let view = UpdateArtwork(echo: try #require(UpdateEcho(.ready, reduceMotion: false)), pose: pose,
                                 size: .init(width: 380, height: 760), animated: true, pulse: start)
        let scene = SwiftalEngine(root: view, viewport: view.size).buildSceneSync()
        let mesh = try #require(scene.meshes3D.first { $0.id == UpdateRelief.meshID }?.mesh)
        // Every point in the authored facial shell, from forehead to chin,
        // opts out of the moving caustics as well as the baked rim.
        let model = try #require(UpdateModel.load())
        // The authored upper body comes first. The light field shares its
        // depth pass but does not receive the cube's prism pattern.
        let source = model.vertices.filter { $0.p.y <= 97 }
        let figure = mesh.vertices.prefix(source.count)
        let field = mesh.vertices.dropFirst(source.count)
        #expect(!field.isEmpty && field.allSatisfy { !$0.receivesPrismLight && $0.isUnlit && $0.color.w == 0 })
        let face = figure.filter { !$0.receivesPrismLight }
        #expect(face.count == model.vertices.filter { $0.part == .outline }.count)
        let unbacked = SIMD4(red.r, red.g, red.b, 0)
        #expect(!face.isEmpty && face.allSatisfy { $0.isUnlit && $0.color == unbacked })
        #expect(scene.particleAttraction?.prismTransition != nil)
        let reflections = figure.filter {
            $0.color.x != red.r || $0.color.y != red.g || $0.color.z != red.b
        }
        let arms = zip(source, figure).filter { $0.0.part == .hand }
        for side: Float in [-1, 1] {
            let hand = arms.filter { $0.0.p.x * side > 0 && $0.1.color.z > red.b }.map { $0.1 }
            #expect(hand.contains { $0.color.z > 0.86 && $0.color.y > 0.6 })
            #expect(hand.contains { $0.color.w > 0.8 })
            #expect(hand.allSatisfy { $0.position.x * side > 0 })
        }
        let rim = reflections.filter { $0.position.y < 0 && $0.color.x < red.r }
        let crest = reflections.filter { $0.position.y < -37 && $0.color.x == red.r }
        #expect(crest.contains { $0.color.z > 0.55 && $0.color.y > 0.39 })
        #expect(!rim.isEmpty && rim.allSatisfy { $0.receivesPrismLight })
        #expect(rim.allSatisfy { $0.position.y < -6 && $0.position.y > -36 })
        let cell = try #require(mesh.reliefInk?.unit)
        #expect(abs(cell - pose.spread * 0.875 / 604) < 0.001)
        #expect(scene.particleAttraction?.orbitLight?.prism != nil)
        #expect(scene.particleAttraction?.orbitLight?.emission == UpdateRelief.blue)
    }

    @Test(arguments: [false, true])
    func settledFigureMovesOnlyASmallMinorityOfMarks(compact: Bool) throws {
        let bounds = Rect2D(width: 320, height: compact ? 48 : 520)
        let pose = compact ? UpdatePose.compact(xray: false, bounds: bounds) : .assembly(in: bounds)
        let echo = try #require(UpdateEcho(.ready, reduceMotion: false))
        let artwork = UpdateArtwork(echo: echo, pose: pose, size: bounds.size, animated: true, pulse: start)
        let full = SwiftalEngine(root: artwork, viewport: bounds.size, scale: 2).buildSceneSync()
        var flow = try #require(full.particleAttraction)
        // Isolate the body without disabling the real post-pass lens or the blue light.
        flow.style.opacity = 0
        let body = UpdateRelief(echo: echo, pose: pose, size: bounds.size, animated: true, nativeScale: 1.38)
        let host = SwiftalEngine(root: body, viewport: bounds.size, scale: 2, clearColor: .clear)
        var scene = host.buildSceneSync()
        scene.particleAttraction = flow
        let renderer = try MetalBackgroundRenderer()
        func shot(_ elapsed: Double) throws -> Data {
            try pixels(renderer.renderOffscreen(scene: scene,
                animationClock: start + UpdateEcho.assemblyDuration + elapsed))
        }
        let initial = try shot(0)
        if compact {
            let hand = try #require(scene.meshes3D.first { $0.id == UpdateRelief.meshID }?.mesh)
            #expect(hand.reliefInk?.glyphSurfaceOpacity == 0.49)
            #expect(hand.vertices.contains { $0.color.w == 0 })
            #expect(hand.vertices.contains { $0.color.w > 0.8 })
            let thin = stride(from: 3, to: initial.count, by: 4).filter { (1..<128).contains(initial[$0]) }
            #expect(thin.count > 50)
        }
        let filled = stride(from: 3, to: initial.count, by: 4).filter { initial[$0] > 0 }.count
        #expect(filled > 100)
        for time in [0.25, 0.67, 1.75, 5.125] {
            let frame = try shot(time)
            var moved = 0, changed = 0
            for i in stride(from: 0, to: initial.count, by: 4) {
                if initial[i+3] != frame[i+3] { moved += 1 }
                if initial[i] != frame[i] || initial[i+1] != frame[i+1] || initial[i+2] != frame[i+2] {
                    changed += 1
                }
            }
            #expect(moved > 0 && moved < filled / 10)
            #expect(changed > 0 && changed < filled)
            if ProcessInfo.processInfo.environment["ALT_LIVE_CHECK"] != nil {
                print("ALT anchored compact=\(compact) time=\(time) pixels=\(filled) alpha=\(moved) color=\(changed)")
            }
        }
        #expect(host.layoutPassCount == 1)
    }

    @Test(arguments: [false, true])
    func heldMarksConvergeBeforeOneVerticalExposure(compact: Bool) throws {
        let bounds = Rect2D(width: 380, height: compact ? 48 : 760)
        var pose = compact ? UpdatePose.compact(xray: false, bounds: bounds) : .assembly(in: bounds)
        pose.focus.x = bounds.midX
        let echo = try #require(UpdateEcho(.ready, reduceMotion: false))
        let view = UpdateArtwork(echo: echo, pose: pose, size: bounds.size, animated: true, pulse: start)
        let host = SwiftalEngine(root: view, viewport: bounds.size, scale: 2, clearColor: .clear)
        let scene = host.buildSceneSync()
        let cluster = try #require(scene.particleAttraction?.convergence)
        let site = try #require(cluster.offsets.first)
        let cx = Int((pose.focus.x + site.x) * 2), cy = Int((pose.focus.y + site.y) * 2)
        let renderer = try MetalBackgroundRenderer()
        var baseline = scene
        baseline.particleAttraction?.convergence = nil
        func frame(_ scene: RenderScene, _ age: Double) throws -> CGImage {
            try renderer.renderOffscreen(scene: scene, animationClock: start + UpdateEcho.assemblyDuration + 3.6 + age)
        }
        for idle in [-0.1, 1.7, 8.0] {
            #expect(try pixels(frame(scene, idle)) == pixels(frame(baseline, idle)))
        }
        let moving = try frame(scene, 0.58), peak = try frame(scene, 1.32)
        let before = try pixels(frame(baseline, 0.58)), during = try pixels(moving)
        let flash = try pixels(peak), unlit = try pixels(frame(baseline, 1.32))
        var freed = 0, landed = 0, upper = 0, lower = 0
        let radius = Int(ceil(cluster.radius * 2))
        for y in 0..<peak.height {
            for x in (cx-radius)...(cx+radius) {
                let i = y * peak.bytesPerRow + x * 4
                if abs(y-cy) <= radius {
                    if before[i+3] > 224 && during[i+3] < 32 { freed += 1 }
                    if before[i+3] < 32 && during[i+3] > 120 { landed += 1 }
                }
                // Recover the beam over a translucent halo. For source-over,
                // the increase in alpha is beamAlpha * (1 - backgroundAlpha).
                let gap = 255 - Int(unlit[i+3])
                let added = Int(flash[i+3]) - Int(unlit[i+3])
                if abs(x-cx) <= 1 && gap >= 128 && added * 255 >= 30 * gap {
                    upper = max(upper, cy-y)
                    lower = max(lower, y-cy)
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["ALT_LIVE_CHECK"] {
            print("ALT convergence compact=\(compact) center=\(cx),\(cy) extent=\(cluster.length*2) measured=\(upper)+\(lower) donors=\(freed) arrivals=\(landed)")
            for (label,image) in [("swirl",moving),("peak",peak)] {
                let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(label)-\(compact).png"))
            }
        }
        if !compact {
            let center = cy * peak.bytesPerRow + cx * 4
            #expect(flash[center] > 230 && flash[center+1] > 230 && flash[center+2] > 230)
            for side in [-1,1] {
                var cyan = 0
                for x in 95...215 {
                    let i = center + side*x*4
                    if Int(flash[i]) > Int(unlit[i])+30 && flash[i] > flash[i+2] { cyan += 1 }
                }
                #expect(cyan > 25)
            }
        }
        #expect(freed >= 3 && landed >= 2)
        #expect(abs(upper-lower) <= 3)
        #expect(Float(upper+lower) > cluster.length * 1.55)
        #expect(Float(upper+lower) <= cluster.length * 2 + 2)
        #expect(host.layoutPassCount == 1)
    }

    @Test(arguments: [false, true])
    func afterglowChangesPigmentWithoutMovingMarksOrFillingGaps(compact: Bool) throws {
        let bounds = Rect2D(width: 380, height: compact ? 48 : 760)
        var pose = compact ? UpdatePose.compact(xray: false, bounds: bounds) : .assembly(in: bounds)
        pose.focus.x = bounds.midX
        let echo = try #require(UpdateEcho(.ready, reduceMotion: false))
        let view = UpdateArtwork(echo: echo, pose: pose, size: bounds.size, animated: true, pulse: start)
        let host = SwiftalEngine(root: view, viewport: bounds.size, scale: 2, clearColor: .clear)
        let scene = host.buildSceneSync()
        let glow = try #require(scene.particleAttraction?.afterglow)
        var plain = scene
        plain.particleAttraction?.afterglow = nil
        let renderer = try MetalBackgroundRenderer()
        func frame(_ s: RenderScene, _ t: Double) throws -> CGImage {
            try renderer.renderOffscreen(scene: s, animationClock: start + UpdateEcho.assemblyDuration + t)
        }
        for time in [-1.0, 0, 3.5, 4.92, 8, 16] {
            let lit = try pixels(frame(scene,time))
            let base = try pixels(frame(plain,time))
            #expect(lit.elementsEqual(base))
        }
        for (i,time) in [1.42, 11.4, 21.8, 37.6, 51.5, 62.7, 265.42].enumerated() {
            let image = try frame(scene,time)
            let on = try pixels(image)
            let off = try pixels(frame(plain,time))
            let site = glow.offsets[i == 6 ? 0 : i]
            var alphaChanges = 0, touched = 0, empty = 0, cool = 0, outside = 0
            for j in stride(from: 0, to: on.count, by: 4) {
                if on[j+3] != off[j+3] { alphaChanges += 1 }
                if on[j] == off[j] && on[j+1] == off[j+1] && on[j+2] == off[j+2] { continue }
                touched += 1
                if off[j+3] == 0 { empty += 1 }
                if Int(on[j]) > Int(off[j]) + 25 { cool += 1 }
                let x = Float(j % image.bytesPerRow / 4) * 0.5
                let y = Float(j / image.bytesPerRow) * 0.5
                if abs(x-pose.focus.x-site.x) > glow.length * 0.22 + 1 ||
                   abs(y-pose.focus.y-site.y) > glow.length * 0.5 + 1 { outside += 1 }
            }
            #expect(alphaChanges == 0 && empty == 0 && outside == 0)
            #expect(touched > (compact ? 0 : 100) && cool > 0)
            if let path = ProcessInfo.processInfo.environment["ALT_LIVE_CHECK"] {
                print("ALT afterglow compact=\(compact) t=\(time) touched=\(touched) cool=\(cool) alpha=\(alphaChanges) outside=\(outside)")
                if i < 3 {
                    let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("frost-\(compact)-\(i).png"))
                }
            }
        }
        #expect(host.layoutPassCount == 1)
    }

    @Test func noSourceColorSurvivesTheOrbitEvenBehindTheHands() throws {
        let size = Size2D(width: 320, height: 400)
        // Use the panel geometry. The study camera magnifies both the body
        // and the cube's orbit beyond the normal bounds of the window.
        let pose = UpdatePose(focus: .init(x: 160, y: 221), spread: 220, side: 48)
        let echo = try #require(UpdateEcho(.ready, reduceMotion: false))
        let artwork = UpdateArtwork(echo: echo, pose: pose, size: size, animated: true, pulse: start)
        let engine = SwiftalEngine(root: artwork, viewport: size, scale: 2, clearColor: .clear)
        let scene = engine.buildSceneSync()
        let renderer = try MetalBackgroundRenderer()
        let mesh = try #require(scene.meshes3D.first { $0.id == UpdateRelief.meshID })
        #expect(mesh.mesh.reliefInk?.glyphOverlay == true)
        #expect(mesh.mesh.reliefInk?.unit == 0.625)
        #expect(mesh.mesh.reliefInk?.glyphMotion == .tremor(activity: 0.14, intensity: 0.76))
        #expect(scene.particleAttraction?.foregroundMeshID == mesh.id)
        func render(_ color: ColorRGBA, _ time: Double) throws -> Data {
            var source = scene
            source.clearColor = color
            return try pixels(renderer.renderOffscreen(scene: source, animationClock: start + time))
        }
        let light = ColorRGBA(hex: 0xffffff), dark = ColorRGBA(hex: 0x061328)
        let original = try render(light, 0)
        let mid = try render(light, 5)
        let held = try render(light, 24)
        #expect(original != mid && mid != held)
        // After the background has detached, the moving fragments should
        // still carry their own source colors until they reach the orbit.
        let lightInFlight = try render(light, 4)
        let darkInFlight = try render(dark, 4)
        #expect(lightInFlight != darkInFlight)
        let lightAlpha = stride(from: 3, to: lightInFlight.count, by: 4).map { lightInFlight[$0] }
        let darkAlpha = stride(from: 3, to: darkInFlight.count, by: 4).map { darkInFlight[$0] }
        #expect(lightAlpha.elementsEqual(darkAlpha))
        #expect(try render(dark, 0) != original)
        // Verification holds the red relief and a split blue prism.
        // The core only turns white once the seal has opened.
        let core = try render(light, 6.4)
        #expect(try core == render(dark, 6.4))
        let width = Int(size.width * 2)
        let cx = Int(pose.focus.x * 2), cy = Int(pose.focus.y * 2)
        let limit = Int(4 * pose.cubeDiameter)
        let marks = stride(from: 0, to: core.count, by: 4).filter { core[$0+3] > 0 }
        let center = 4 * (cx + cy * width)
        #expect(core[center+3] < 180)
        #expect(marks.contains { k in abs(k / 4 / width - cy) > limit && core[k+2] > core[k] })
        #expect(marks.contains { k in abs(k / 4 % width - cx) < limit && core[k] > core[k+2] })
        let unlocked = try render(dark, 6.68)
        #expect(unlocked[center] > 220 && unlocked[center+2] > 220)
        let forming = try render(dark, 7.25)
        // A fully formed body should gain cold light inside both palms
        // without filling the transparent gaps to simulate a brighter pose.
        func reflected(_ data: Data) -> Int {
            marks.count { i in
                let x = abs(i / 4 % width - cx), y = i / 4 / width - cy
                return x > 26 && x < 114 && y > 22 && y < 105 && data[i] > 110 && data[i+1] > 60
            }
        }
        #expect(reflected(forming) > reflected(core))
        #expect(try forming == render(light, 7.25))
        #expect(try render(dark, 24) == held)
        #expect(try render(.clear, 24) == held)
        #expect(try render(.clear, 24.25) != held)
        // Separate the contour's faint tail from any surviving source.
        // The three full-light renders above must still match byte for byte.
        var withoutRim = scene
        disableEdgeLight(&withoutRim)
        let base = try pixels(renderer.renderOffscreen(scene: withoutRim, animationClock: start + 24))
        let area = width * Int(size.height * 2)
        try #require(base.count == held.count && held.count == area * 4)
        var clear = 0, clearWithRim = 0, opacity = 0
        for i in stride(from: 3, to: held.count, by: 4) {
            if base[i] == 0 { clear += 1 }
            if held[i] == 0 || (held[i] == 1 && base[i] == 0) { clearWithRim += 1 }
            opacity += Int(held[i])
        }
        #expect(clear > area * 9 / 10 && clear < area)
        // Allow a single 8-bit step only with the edge light on. Cap the
        // integrated opacity as well, so thickening the glow fails here.
        #expect(clearWithRim > area * 9 / 10)
        #expect(opacity > 0 && opacity < area * 255 / 20)
        #expect(engine.layoutPassCount == 1)
    }

    // The artwork's only circular shadows are the soft edge lights. Retain
    // primitive indices so both frames use identical transforms and clocks.
    private func disableEdgeLight(_ scene: inout RenderScene) {
        for i in scene.primitives.indices where scene.primitives[i].kind == .shadow {
            scene.primitives[i].opacity = 0
        }
    }

    @Test(arguments: [false, true])
    func edgeLightFallsOffOutsideTheCrownAndLeavesTheCenterClear(reduced: Bool) throws {
        let bounds = Rect2D(width: 380, height: 760)
        let pose = UpdatePose.assembly(in: bounds)
        let echo = try #require(UpdateEcho(.ready, reduceMotion: reduced))
        let view = UpdateArtwork(echo: echo, pose: pose, size: bounds.size, animated: true, pulse: start)
        var scene = SwiftalEngine(root: view, viewport: bounds.size, scale: 2, clearColor: .clear).buildSceneSync()
        let renderer = try MetalBackgroundRenderer()
        let image = try renderer.renderOffscreen(scene: scene, animationClock: start + 24)
        let lit = try pixels(image)
        disableEdgeLight(&scene)
        let unlit = try pixels(renderer.renderOffscreen(scene: scene, animationClock: start + 24))
        let scale: Float = reduced ? 1 / UpdateRelief.assemblyScale : 1
        func band(_ lo: Int, _ hi: Int, center: Int) -> Range<Int> {
            func map(_ x: Int) -> Int { center + Int((Float(x - center) * scale).rounded()) }
            return map(lo)..<map(hi)
        }
        // Each strip is outside the silhouette. Compare premultiplied red
        // against the identical pose with the two radial falloffs disabled.
        func redGain(_ y: Int) -> Double {
            let rows = band(y, y + 5, center: 760), cols = band(390, 450, center: 380)
            var gain = 0
            for row in rows {
                for col in cols {
                    let i = row * image.bytesPerRow + col * 4 + 2
                    gain += Int(lit[i]) - Int(unlit[i])
                }
            }
            return Double(gain) / Double(rows.count * cols.count)
        }
        let near = redGain(304), middle = redGain(290), far = redGain(276)
        #expect(near > 60 && near > middle && middle > far && far > 2)
        #expect(redGain(248) == 0)
        for (x, y) in [(410, 472), (356, 628), (356, 736)] {
            let cols = band(x, x + 48, center: 380)
            let rows = band(y, y + 48, center: 760)
            #expect(rows.allSatisfy { row in
                let offset = row * image.bytesPerRow
                let range = (offset + 4 * cols.lowerBound)..<(offset + 4 * cols.upperBound)
                return lit[range] == unlit[range]
            })
        }
        if ProcessInfo.processInfo.environment["ALT_LIVE_CHECK"] != nil {
            print("ALT edge reduced=\(reduced) near=\(near) middle=\(middle) far=\(far)")
        }
    }

    @Test(arguments: [false, true])
    func leftShoulderAndCrownStandOutAgainstTheOpenCenter(reduced: Bool) throws {
        let bounds = Rect2D(width: 380, height: 760)
        let pose = UpdatePose.assembly(in: bounds)
        let echo = try #require(UpdateEcho(.ready, reduceMotion: reduced))
        let view = UpdateArtwork(echo: echo, pose: pose, size: bounds.size, animated: true, pulse: start)
        var scene = SwiftalEngine(root: view, viewport: bounds.size, scale: 2, clearColor: .clear).buildSceneSync()
        // Measure glyphs under the original coverage rule. Keep mask semantics
        // active, excluding both surface and soft light from the count.
        let index = try #require(scene.meshes3D.firstIndex { $0.id == UpdateRelief.meshID })
        scene.meshes3D[index].mesh.reliefInk?.glyphSurfaceOpacity = 0
        disableEdgeLight(&scene)
        let renderer = try MetalBackgroundRenderer()
        let image = try renderer.renderOffscreen(scene: scene, animationClock: start + 24)
        let bytes = try pixels(image)
        // The same 80 px patches as the design reference at 2x. Reduce
        // Motion omits the assembly magnification around the cube.
        let scale: Float = reduced ? 1 / UpdateRelief.assemblyScale : 1
        let side = Int((80 * scale).rounded())
        func coverage(_ x: Float, _ y: Float) -> Double {
            let x0 = 380 + Int(((x - 380) * scale).rounded())
            let y0 = 760 + Int(((y - 760) * scale).rounded())
            var count = 0
            for row in y0..<(y0 + side) {
                for col in x0..<(x0 + side) where bytes[row * image.bytesPerRow + col * 4 + 3] >= 128 {
                    count += 1
                }
            }
            return Double(count) / Double(side * side)
        }
        let near = coverage(220, 620), far = coverage(460, 620), center = coverage(340, 620)
        // At the new tilt the center of the face projects to x = 434.
        let temple = coverage(290, 460), face = coverage(394, 460)
        try #require(center > 0 && face > 0)
        // Compare the bright shoulder to the center. The reference was
        // lit from the opposite side and sampled at these two scales.
        let previous = reduced ? 23.28 / 7.70 : 24.27 / 7.61
        let contrast = near / center
        #expect(near > 0.30 && near > 1.4 * far)
        #expect(abs(contrast / previous - 2) < 0.12)
        #expect(temple > 4 * face && face < 0.07)
        if ProcessInfo.processInfo.environment["ALT_LIVE_CHECK"] != nil {
            print("ALT rim reduced=\(reduced) left=\(near) right=\(far) center=\(center) contrast=\(contrast) temple=\(temple) face=\(face)")
        }
    }

    @Test(arguments: [false, true])
    func heldFigureConnectsToSpaceWithoutFillingTheVoid(reduced: Bool) throws {
        let bounds = Rect2D(width: 380, height: 760)
        let pose = UpdatePose.assembly(in: bounds)
        let echo = try #require(UpdateEcho(.ready, reduceMotion: reduced))
        let view = UpdateArtwork(echo: echo, pose: pose, size: bounds.size, animated: true, pulse: start)
        let host = SwiftalEngine(root: view, viewport: bounds.size, scale: 2, clearColor: .clear)
        let scene = host.buildSceneSync()
        let renderer = try MetalBackgroundRenderer()
        let unit = pose.spread / 150 * (reduced ? 1 : UpdateRelief.assemblyScale) * 2
        func sample(_ t: Double) throws -> Data {
            try pixels(renderer.renderOffscreen(scene: scene, animationClock: start + t))
        }
        let held = try sample(24)
        let later = try sample(26)
        var cool = 0, near = 0, crest = 0, changed = 0, occupied = 0, area = 0
        var leftGap = 0, rightGap = 0, gapSamples = 0
        // Read BGRA in sculpture coordinates around the emitter. Exclude the
        // cube, hands and any simulated light from the central glass.
        for y in 0..<1520 {
            let v = Float(y - 760) / unit
            for x in 0..<760 {
                let u = Float(x - 380) / unit
                let i = 4 * (y * 760 + x)
                // The open upper arms must leave negative space on both
                // sides of the rib cage, including the soft silhouette light.
                if v > 1 && v < 4.8 && abs(u) > 11.5 && abs(u) < 13.5 {
                    if u < 0 {
                        leftGap += Int(held[i+3])
                        gapSamples += 1
                    } else {
                        rightGap += Int(held[i+3])
                    }
                }
                // At elbow height the opened sleeves and their bloom
                // extend past the former 28-unit margin.
                let inner: Float = v > -4 && v < 28 ? 37 : 28
                if abs(u) > inner && abs(u) < 39 && v > -21 && v < 33 {
                    area += 1
                    if held[i+3] > 0 { occupied += 1 }
                    if held[i] > 35 && held[i] > held[i+2] && held[i+1] > held[i+2] { cool += 1 }
                    if held[i] != later[i] || held[i+3] != later[i+3] { changed += 1 }
                }
                if abs(u) < 16 && v > 23 && v < 31 && held[i] > 75 && held[i] > held[i+2] { near += 1 }
                if v < -37 && v > -48 && u > -10 && u < 6 &&
                    held[i+2] > 195 && held[i+1] > 85 && held[i] > 110 { crest += 1 }
            }
        }
        #expect(cool > 40 && near > 12)
        #expect(crest > 24)
        #expect(gapSamples > 0 && max(leftGap, rightGap) < gapSamples * 64)
        #expect(occupied < area / 7)
        #expect(reduced ? held == later : changed > 10)
        #expect(host.layoutPassCount == 1)
    }

    @Test func onlyExposedPlanesCanBridgeTheGlyphs() throws {
        let bounds = Rect2D(width: 380, height: 760)
        let pose = UpdatePose.assembly(in: bounds)
        let echo = try #require(UpdateEcho(.ready, reduceMotion: false))
        // Exclude the lens, additive glints and moving glass. Change a single
        // material parameter on the very same projected, depth-tested mesh.
        let relief = UpdateRelief(echo: echo, pose: pose, size: bounds.size,
                                  animated: false, nativeScale: UpdateRelief.assemblyScale)
        var scene = SwiftalEngine(root: relief, viewport: bounds.size, scale: 2, clearColor: .clear).buildSceneSync()
        let renderer = try MetalBackgroundRenderer()
        let index = try #require(scene.meshes3D.firstIndex { $0.id == UpdateRelief.meshID })
        let image = try renderer.renderOffscreen(scene: scene, animationClock: start)
        let exposed = try pixels(image)
        scene.meshes3D[index].mesh.reliefInk?.glyphSurfaceOpacity = 0
        let marks = try pixels(renderer.renderOffscreen(scene: scene, animationClock: start))
        var changedMarks = 0, solid = 0, maxAlpha: UInt8 = 0
        for i in stride(from: 3, to: marks.count, by: 4) where exposed[i] != marks[i] {
            if marks[i] != 0 { changedMarks += 1 }
            if exposed[i] >= 128 { solid += 1 }
            maxAlpha = max(maxAlpha, exposed[i])
        }
        #expect(changedMarks == 0)
        #expect(solid == 0)
        func lit(_ x: Int, _ y: Int) -> Int {
            var count = 0
            for row in y..<(y + 48) {
                for col in x..<(x + 48) {
                    let i = row * image.bytesPerRow + col * 4
                    if marks[i+3] == 0 && exposed[i+3] > 12 && exposed[i+2] > exposed[i] { count += 1 }
                }
            }
            return count
        }
        let patches = [lit(358, 342), lit(233, 626), lit(490, 642), lit(184, 716), lit(251, 867), lit(461, 873)]
        let face = lit(410, 472), sternum = lit(356, 628)
        // Sample both turns of the chest without the glass, bloom or
        // hand layer. The lit folds must not bridge the central shadow.
        #expect(lit(284, 773) > 100 && lit(428, 797) > 100)
        #expect(lit(356, 749) == 0)
        #expect(patches.allSatisfy { $0 > 100 })
        #expect(face == 0 && sternum == 0)
        if ProcessInfo.processInfo.environment["ALT_LIVE_CHECK"] != nil {
            print("ALT surface overlaps=\(solid) max=\(maxAlpha) crown/shoulders/arm/palms=\(patches) face=\(face) sternum=\(sternum)")
        }
    }

    @Test func rearLightStopsAtTheArmEvenBetweenLetters() throws {
        let bounds = Rect2D(width: 380, height: 760)
        let pose = UpdatePose.assembly(in: bounds)
        let echo = try #require(UpdateEcho(.ready, reduceMotion: false))
        let view = UpdateArtwork(echo: echo, pose: pose, size: bounds.size, animated: true, pulse: start)
        var scene = SwiftalEngine(root: view, viewport: bounds.size, scale: 2, clearColor: .clear).buildSceneSync()
        let renderer = try MetalBackgroundRenderer()
        let original = try pixels(renderer.renderOffscreen(scene: scene, animationClock: start + 24))
        let index = try #require(scene.meshes3D.firstIndex { $0.id == UpdateRelief.meshID })
        // Switch off the far sheets only. They must be visible beside the
        // arm but unable to light even the empty cells inside its silhouette.
        var mesh = scene.meshes3D[index].mesh
        for i in mesh.vertices.indices where mesh.vertices[i].position.z < -14 {
            mesh.vertices[i].emissive = 0
        }
        scene.meshes3D[index].mesh = mesh
        let dark = try pixels(renderer.renderOffscreen(scene: scene, animationClock: start + 24))
        func differences(_ columns: Range<Int>) -> Int {
            var count = 0
            for y in 740..<840 {
                for x in columns {
                    let i = (760 * y + x) * 4
                    if original[i] != dark[i] || original[i+3] != dark[i+3] { count += 1 }
                }
            }
            return count
        }
        #expect(differences(36..<113) > 35)
        #expect(differences(189..<207) == 0)
    }

    @Test(arguments: PanelAppearance.allCases)
    func realPanelAndHUDHoldOnlyTheCyberpunkForeground(_ appearance: PanelAppearance) throws {
        var screen = try PanelFixtures.screen()
        screen.panelAppearance = appearance
        let renderer = try MetalBackgroundRenderer()
        let notice = UpdateNotice(phase: .ready, release: nil, verifiedAt: start)
        let streams = SwiftalPanelChartStreams(screen)
        let size = Size2D(width: 380, height: 760)
        let state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: 380, height: 760),
                                      standalone: true, softwareUpdate: notice, language: .ko)
        let root = SwiftalMainPanelView(state: state, streams: streams)
        let panel = SwiftalEngine(root: root, viewport: size, scale: 2, clearColor: .clear)
        func check(_ host: SwiftalEngine, _ label: String) throws {
            let scene = host.buildSceneSync()
            if appearance == .his {
                #expect(scene.particleAttraction == nil)
                #expect(!scene.meshes3D.contains { $0.id == UpdateRelief.meshID })
                #expect(!scene.spatialLayers.contains { $0.id == "update.cube" })
                let button = try #require(scene.accessibilityNodes.first { $0.identifier == "update.install" })
                let frame = try renderer.renderOffscreen(scene: scene, streams: [streams.cpu, streams.gpu],
                                                          animationClock: start + 24)
                let bytes = try pixels(frame)
                let offset = 2 * Int(button.frame.midY) * frame.bytesPerRow + 2 * Int(button.frame.x + 8) * 4
                try #require(offset >= 0 && offset + 3 < bytes.count)
                #expect(bytes[offset + 3] > 240)
                return
            }
            let flow = try #require(scene.particleAttraction)
            #expect(flow.foregroundMeshID == UpdateRelief.meshID)
            #expect(flow.pulseStart == start && flow.strength == 1)
            #expect(flow.afterglow != nil)
            #expect(scene.hitRegions.count == 1)
            func shot(_ elapsed: Double) throws -> CGImage {
                try renderer.renderOffscreen(scene: scene, streams: [streams.cpu, streams.gpu],
                                             animationClock: start + elapsed)
            }
            let first = try shot(0), last = try shot(24)
            let held = try pixels(last)
            // Subpixel bloom is not a covered pixel. Bound the integrated
            // opacity and independently reject a veil over the whole window.
            var alpha = 0, clear = 0
            for i in stride(from: 3, to: held.count, by: 4) {
                alpha += Int(held[i])
                if held[i] == 0 { clear += 1 }
            }
            let area = last.width * last.height
            #expect(alpha > 25 * 255 && alpha < area * 255 / 6)
            #expect(clear > area * 7 / 10)
            #expect(try pixels(first) != held)
            #expect(host.layoutPassCount == 1)
            if let path = ProcessInfo.processInfo.environment["ALT_LIVE_CHECK"] {
                if label == "panel" {
                    var control = scene
                    let index = try #require(control.meshes3D.firstIndex { $0.id == UpdateRelief.meshID })
                    control.meshes3D[index].mesh.reliefInk?.glyphSurfaceOpacity = 0
                    let frame = try renderer.renderOffscreen(scene: control, streams: [streams.cpu, streams.gpu],
                                                             animationClock: start + 24)
                    let data = try #require(NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:]))
                    try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(appearance.rawValue)-panel-control.png"))
                }
                let moments: [(String, Double)] = [
                    ("initial", 0), ("infall", 2), ("orbit", 4), ("collapse", 5.6),
                    ("core", 6.33), ("focus", 6.67), ("launch", 6.83), ("emerge", 7),
                    ("form", 7.18), ("arrive", 7.39), ("settle", 7.62), ("wait", 8), ("held", 24)
                ]
                for (suffix, time) in moments {
                    let frame = try time == 0 ? first : time == 24 ? last : shot(time)
                    let data = try #require(NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:]))
                    let file = "\(appearance.rawValue)-\(label)-\(suffix).png"
                    try data.write(to: URL(fileURLWithPath: path).appendingPathComponent(file))
                }
            }
        }
        try check(panel, "panel")
        // Capture a continuous hold using the live view, without simulating
        // a click, installer, or burst. Downsample only when encoding video.
        if appearance == .cydeck, let path = ProcessInfo.processInfo.environment["ALT_AFTERGLOW_VIDEO"] {
            let scene = panel.buildSceneSync()
            let url = URL(fileURLWithPath: path)
            try Data().write(to: url)
            let recording = try FileHandle(forWritingTo: url)
            defer { try? recording.close() }
            for i in 0..<(15 * 48) {
                try autoreleasepool {
                    let time = start + UpdateEcho.assemblyDuration + Double(i) / 48
                    let frame = try renderer.renderOffscreen(scene: scene, streams: [streams.cpu, streams.gpu],
                                                             animationClock: time)
                    try #require(frame.width == 760 && frame.height == 1520 && frame.bytesPerRow == 3040)
                    try recording.write(contentsOf: pixels(frame))
                }
            }
        }
        try exerciseTransition(appearance: appearance, name: appearance.rawValue, renderer: renderer, streams: streams) { update, tap in
            var next = state
            next.softwareUpdate = update
            let view = SwiftalMainPanelView(state: next, actions: .init(onUpdate: tap), streams: streams)
            return SwiftalEngine(root: view, viewport: size, scale: 2, clearColor: .clear)
        }
        // A telemetry alert must not bring a dissolved HUD back into view.
        screen.sample?.disk?.availableBytes = 1
        for style in OverlayStyle.allCases {
            screen.overlayOptions.style = style
            let presentation = OverlayPresentation(screen: screen, agentActiveRecently: true,
                                                   options: .init(), panelWidth: 320)
            #expect(presentation.worstFault == .critical)
            let hud = SwiftalOverlayState(presentation: presentation, theme: Theme(), update: notice)
            try check(SwiftalEngine(root: SwiftalOverlayHUDView(state: hud), viewport: hud.viewport,
                                    scale: 2, clearColor: .clear), style.rawValue)
            if style == .strip {
                try exerciseTransition(appearance: appearance, name: appearance.rawValue + "-hud", renderer: renderer, streams: streams) { update, tap in
                    var next = hud
                    next.update = update
                    return SwiftalEngine(root: SwiftalOverlayHUDView(state: next, onUpdate: tap),
                                         viewport: hud.viewport, scale: 2, clearColor: .clear)
                }
            }
        }
    }

    // Exercise the real view roots, routing only the installer callback to a spy.
    private func exerciseTransition(appearance: PanelAppearance, name: String, renderer: MetalBackgroundRenderer, streams: SwiftalPanelChartStreams,
                                    make: (UpdateNotice, @escaping @Sendable (UpdateNotice) -> Void) -> SwiftalEngine) throws {
        let ready = UpdateNotice(phase: .ready, release: nil, verifiedAt: start)
        var forming = ready
        forming.assembling = true
        let taps = Signal<[UpdateNotice]>([])
        let onTap: @Sendable (UpdateNotice) -> Void = { taps.value.append($0) }
        if appearance == .his {
            // Stale transit metadata must not reintroduce Alt after a theme change.
            let leaving = UpdateNotice(phase: .installing, release: nil, transit: .departing(commit: start, release: nil))
            let landing = UpdateNotice(phase: .complete, release: nil, transit: .arriving(origin: .init(x: 80, y: 40), release: start))
            for notice in [forming, leaving, landing] {
                let scene = make(notice, onTap).buildSceneSync()
                #expect(scene.particleAttraction == nil)
                #expect(!scene.meshes3D.contains { $0.id == UpdateRelief.meshID })
                #expect(!scene.spatialLayers.contains { $0.id == "update.cube" })
                #expect(!scene.accessibilityNodes.contains { $0.identifier == "update.install" })
            }
            return
        }
        let early = make(forming, onTap)
        let initial = early.buildSceneSync()
        let flow = try #require(initial.particleAttraction)
        let point = flow.center
        #expect(flow.timing.absorption == UpdateEcho.assemblyDuration)
        #expect(initial.hitRegions.isEmpty && !early.handleTap(at: point))
        #expect(!initial.accessibilityNodes.contains { $0.identifier == "update.install" })
        #expect(taps.value.isEmpty)
        let active = make(ready, onTap)
        let orbit = active.buildSceneSync()
        #expect(active.handleTap(at: point))
        #expect(taps.value == [ready])
        // Hold long enough to see individual highlights rise and settle.
        let commit = start + UpdateEcho.assemblyDuration + 6.5
        let release = commit + 2.5
        var outgoing = ready
        outgoing.phase = .installing
        outgoing.transit = .departing(commit: commit, release: release)
        let leaving = make(outgoing, onTap).buildSceneSync()
        let arrived = UpdateNotice(phase: .complete, release: nil, transit: .arriving(origin: point, release: release))
        let incoming = make(arrived, onTap).buildSceneSync()
        #expect(leaving.hitRegions.isEmpty && incoming.hitRegions.isEmpty)
        #expect(leaving.particleAttraction?.center == point && incoming.particleAttraction?.center == point)
        #expect(leaving.particleAttraction?.afterglow == nil && incoming.particleAttraction?.afterglow == nil)
        func render(_ scene: RenderScene, _ time: Double) throws -> CGImage {
            try renderer.renderOffscreen(scene: scene, streams: [streams.cpu, streams.gpu], animationClock: time)
        }
        var destination = incoming
        destination.particleAttraction = nil
        let end = release + ParticleAttraction.burstDuration
        let landed = try render(incoming, end)
        #expect(try pixels(landed) == pixels(render(destination, end)))
        #expect(try pixels(render(incoming, release + 0.36)) != pixels(landed))
        #expect(try pixels(render(initial, start + UpdateEcho.assemblyDuration)) ==
                    pixels(render(orbit, start + UpdateEcho.assemblyDuration)))
        // Sample the actual GPU clock at 96 Hz. Playing these frames at 24 Hz
        // reveals formation and the later convergence without interpolation.
        for (key, offset) in [("ALT_FORMATION_VIDEO", -2.25), ("ALT_CONVERGENCE_VIDEO", 3.25)] {
            guard name == "cydeck", let path = ProcessInfo.processInfo.environment[key] else { continue }
            let url = URL(fileURLWithPath: path)
            try Data().write(to: url)
            let recording = try FileHandle(forWritingTo: url)
            defer { try? recording.close() }
            let assembled = start + UpdateEcho.assemblyDuration
            let begin = assembled + offset
            for i in 0..<240 {
                try autoreleasepool {
                    let time = begin + Double(i) / 96
                    let frame = try render(time < assembled ? initial : orbit, time)
                    try #require(frame.bytesPerRow == frame.width * 4)
                    try recording.write(contentsOf: pixels(frame))
                }
            }
        }
        guard let folder = ProcessInfo.processInfo.environment["ALT_ABSORPTION_VIDEO"] else { return }
        let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".bgra")
        try Data().write(to: url)
        let video = try FileHandle(forWritingTo: url)
        defer { try? video.close() }
        let w = landed.width, h = landed.height
        print("ALT live \(name) \(w)x\(h)")
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let overlap = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info))
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        // During handoff the new transparent window is on top of the outgoing
        // one until its first post-release presentation has been acknowledged.
        for index in 0..<(21 * 24) {
            try autoreleasepool {
                let time = start + Double(index) / 24
                let held = time < start + UpdateEcho.assemblyDuration ? initial : orbit
                let old = time < commit ? held : leaving
                if time >= release - 1.55 && time < release + 0.65 {
                    overlap.clear(rect)
                    overlap.draw(try render(old, time), in: rect)
                    overlap.draw(try render(incoming, time), in: rect)
                    try video.write(contentsOf: Data(bytes: try #require(overlap.data), count: w * h * 4))
                } else {
                    let frame = try render(time < release ? old : incoming, time)
                    try #require(frame.bytesPerRow == w * 4)
                    try video.write(contentsOf: pixels(frame))
                }
            }
        }
    }
}
