import Foundation
import Swiftal
import simd

extension UpdateModel.Vertex {
    /// Shared by the neutral inspection views and the anchored glyph material.
    func matteVertex(at position: SIMD3<Float>, normal: SIMD3<Float>) -> Vertex3D {
        let irradiance = UpdateModel.diffuse(at: p, normal: self.normal)
        let albedo = SIMD3<Float>(Float(color.x), Float(color.y), Float(color.z)) / 255
        let base = pow(albedo, SIMD3<Float>(repeating: 1 / 2.2))
        let red = SIMD3<Float>(1.0, 0.115, 0.145) * irradiance
        let lit = (base * (0.36 + red) + red * 0.16) * fabricTransmission
        var vertex = Vertex3D(
            position: position, normal: normal,
            color: ColorRGBA(r: lit.x, g: lit.y, b: lit.z))
        vertex.isUnlit = true
        return vertex
    }

    /// The backlight changes only the chance of a mark. Gaps have no surface color.
    func inkVertex(at position: SIMD3<Float>) -> Vertex3D {
        // The upper-left rim catches the crest and near shoulder. The
        // facing planes stay open, even where their projected outline bends.
        let left = 1 - SwiftalSharedComponents.smoothstep(-14, 8, position.x)
        let grazing = 1 - min(1, abs(normal.z))
        let key = max(0, -0.79 * normal.x - 0.61 * normal.y)
        let value: Float
        switch part {
        case .hair:
            let crest = 1 - SwiftalSharedComponents.smoothstep(7, 24, p.y)
            let tips = 1 - SwiftalSharedComponents.smoothstep(23, 63, p.y)
            let strand: Float = finish == UpdateModel.highlight ? 0.42 : finish == UpdateModel.curl ? 0.30 : 0.08
            let sweep = 0.065 + 0.95 * left + 0.75 * crest
            value = 0.021 + sweep * (0.19 + 0.81 * tips) * (strand + 0.81 * key + 0.31 * grazing + 0.23 * crest)
        case .outline:
            // Keep only a suggestion of the brow and bridge inside the
            // shadow. The cheek turning away from the lens takes the light.
            let n = simd_quatf(angle: 0.43, axis: [1, 0, 0]).act(normal)
            let cheek = SwiftalSharedComponents.smoothstep(2.8, 7.4, -p.x)
            let lifted = max(0, -0.55 * n.x - 0.84 * n.y)
            value = 0.039 + 0.16 * lifted + cheek * (0.20 + 0.52 * key + 0.33 * grazing) + 0.13 * grazing
        case .hand:
            let bounce = UpdateModel.diffuse(at: p, normal: normal)
            let relief = max(0, normal.x * 0.79 - normal.y * 0.53)
            value = 0.27 + 0.41 * wristWeight + 0.5 * bounce + 0.40 * relief
        case .body, .upperArm:
            let shoulder = SwiftalSharedComponents.smoothstep(3, 14, abs(position.x))
            let top = max(0, -normal.y)
            let rim = (0.16 + 0.84 * left) * (0.86 * key + 0.54 * grazing)
            let collar = top * (0.32 + 0.60 * shoulder)
            let mantle = 1 - SwiftalSharedComponents.smoothstep(42, 54, p.y)
            let spill = part == .body ? 0.32 + 0.68 * mantle : 1
            let light = (0.285 + 0.92 * shoulder) * (rim + collar)
            value = 0.048 + light * spill * (1 + 0.40 * mantle * left)
        }
        var vertex = Vertex3D(position: position, normal: normal,
                              color: ColorRGBA(hex: 0xff2b41), emissive: min(1, value))
        vertex.isUnlit = true
        return vertex
    }
}

/// The full and compact poses share one depth-resolved, screen-space glyph material.
struct UpdateRelief: SwiftalView {
    let echo: UpdateEcho
    let pose: UpdatePose
    let size: Size2D
    let animated: Bool
    var nativeScale: Float = 1

    static let assemblyScale: Float = 1.38
    static let meshID = "update.figure"
    static let crimson = ColorRGBA(hex: 0xff2b41)
    static let blue = ColorRGBA(hex: 0x1c90ff)
    private static let keyDirection = SIMD3<Float>(-0.77, -0.60, -0.21)
    private static let collarLight = simd_normalize(SIMD3<Float>(0.03, -0.58, 0.81))

    // Signed normal change per centimetre across the original, welded
    // triangles. Convex bends catch light. Folds between them do not.
    // Computed only when building the static full figure.
    private static func clothCurvature(_ model: UpdateModel) -> [Float] {
        var sum = [Float](repeating: 0, count: model.vertices.count)
        var squaredLengths = sum
        for start in stride(from: 0, to: model.indices.count, by: 3) {
            for offset in 0..<3 {
                let i = Int(model.indices[start + offset])
                let a = model.vertices[i]
                guard a.part == .body, (40...74).contains(a.p.y), a.p.z > 2 else { continue }
                let j = Int(model.indices[start + (offset + 1) % 3])
                let b = model.vertices[j]
                let edge = b.p - a.p
                sum[i] += simd_dot(b.normal - a.normal, edge)
                squaredLengths[i] += simd_length_squared(edge)
            }
        }
        for i in sum.indices where squaredLengths[i] > 0.0001 {
            sum[i] /= squaredLengths[i]
        }
        return sum
    }

    private static func handExposure(key: Float, rim: Float, normal: SIMD3<Float>, wrist: Float) -> Float {
        let facing = 0.15 * max(0, -normal.y) + 0.16 * wrist
        return 0.47 * key + 0.33 * rim + facing
    }

    /// The forearm shares the hand mesh. Select the palm and phalanges with the
    /// rig weight, then test incidence in posed 3D, before flattening the relief.
    static func reflectedColor(at p: SIMD3<Float>, normal: SIMD3<Float>, wrist: Float,
                               lightZ: Float, lightY: Float = 52, base: ColorRGBA = crimson) -> ColorRGBA {
        let mask = SwiftalSharedComponents.smoothstep(0.52, 0.92, wrist)
        guard mask > 0 else { return base }
        let light = ParticleAttraction.OrbitLight(ambient: base, emission: blue)
        // Bound the tint even directly under the emitter. Fingers keep their
        // red pigment and the same coverage as the rest of the figure.
        let reflected = light.diffuseColor(at: p, normal: normal, source: [0, lightY, lightZ],
                                           radius: 32, strength: 0.68, mask: mask)
        guard reflected != base else { return base }
        // Spread blue through the illuminated half of each finger. Keep the
        // violet transition broader than the white-cyan glints at the tips.
        let scatter = SwiftalSharedComponents.smoothstep(0.27, 0.585, reflected.b)
        let violet = SwiftalSharedComponents.smoothstep(0.23, 0.51, reflected.b)
        return ColorRGBA(r: reflected.r * (1 - 0.16 * scatter), g: min(1, reflected.g + 0.60 * scatter),
                         b: min(1, reflected.b + 0.45 * violet), a: base.a)
    }

    private static let source = UpdateModel.load()
    // GLB tags 1 and 2 mark the thumb and index. The first pressure lies
    // between those two folded pads. On withdrawal the thumb crosses last.
    private static let contacts: (enter: SIMD4<Float>, leave: SIMD4<Float>) = {
        var enter = SIMD4<Float>.zero, leave = SIMD4<Float>.zero
        guard let source else { return (enter, leave) }
        for v in source.vertices where v.part == .hand && (v.fingertip == 1 || v.fingertip == 2) {
            let end = UpdateOffering.project(UpdateOffering.pose(v.p, normal: v.normal, part: v.part).0)
            let delta = approach(v, final: end)
            let start = end + delta.primary + delta.secondary
            let i = v.p.x < 0 ? 0 : 2
            enter[i] += start.x * 0.5
            enter[i+1] += start.y * 0.5
            if v.fingertip == 1 {
                leave[i] = end.x
                leave[i+1] = end.y
            }
        }
        return (enter, leave)
    }()

    private static let crossingBack: Float = -4.5

    static func transition(_ pose: UpdatePose, entering: Bool = false) -> ParticleAttraction.PrismTransition {
        let extent = pose.spread * assemblyScale * figureScale(expansion: pose.expansion)
        let contact = entering ? contacts.enter : contacts.leave
        var transition = ParticleAttraction.PrismTransition(
            extent: extent, contacts: contact * (extent / 150), focusLayerID: "update.cube")
        // Reach together from first contact, then let the fingertips relax
        // through the last fraction before verification can hold the clock.
        transition.approachWindow = [0.45, 0.765, 0.545, Float(UpdateMotion.limit(for: .verifying))]
        // The fingers lead at +13.7 relief units. The palms follow, then
        // the upper arms, collar and face. Preserve that order in both hosts.
        let unit = extent / 150
        transition.depthCrossing = [0.446, 0.789, crossingBack * unit, 13.7 * unit]
        return transition
    }

    private static let plate = ReliefProjection3D(planeZ: 28, focalLength: 352, transitionDepth: 46)

    private struct Geometry {
        let mesh: Mesh3D
        let pivot: SIMD3<Float>
        let depth: ClosedRange<Float>
        let visibleY: ClosedRange<Float>
        let light: UpdateLightField?

        init(expansion: Float, lit: Bool = true) {
            var surface = UpdateRelief.build(expansion: expansion, lit: lit)
            var low = Float.infinity, high = -Float.infinity
            for v in surface.vertices where v.emissive > 0.008 {
                low = min(low, v.position.y)
                high = max(high, v.position.y)
            }
            visibleY = low < high ? low...high : 0...0
            // Keep the exposure length tied to the sculpture. The surrounding
            // light shares its depth pass, assembly clock and transform.
            if lit, expansion == 1, !surface.isEmpty, let model = UpdateRelief.source {
                let tips = model.vertices.compactMap { v -> SIMD3<Float>? in
                    guard v.part == .hand, v.fingertip == 1 || v.fingertip == 2 else { return nil }
                    return UpdateOffering.project(UpdateOffering.pose(v.p, normal: v.normal, part: v.part).0)
                }
                light = UpdateLightField(addingTo: &surface, fingertips: tips)
            } else if lit, expansion == 0, !surface.isEmpty {
                light = UpdateLightField(addingTo: &surface, fingertips: [], compact: true)
            } else {
                light = nil
            }
            mesh = surface
            let bounds = mesh.bounds
            pivot = (bounds.min + bounds.max) * 0.5
            depth = bounds.min.z...bounds.max.z
        }
    }

    // Store only CPU geometry for each endpoint, never offscreen images.
    private static let hands = Geometry(expansion: 0)
    private static let figure = Geometry(expansion: 1)
    private static let study = Geometry(expansion: 1, lit: false)

    static func glints(_ out: inout PrimitiveEmitter, pose: UpdatePose, moving: Bool, magnified: Bool) {
        guard pose.expansion == 0 || pose.expansion == 1 else { return }
        let scale = pose.spread / 150 * (magnified ? assemblyScale : 1)
        let light = pose.expansion == 0 ? hands.light : figure.light
        light?.draw(&out, center: pose.focus, scale: scale, moving: moving)
    }

    // Use the projected, visible part of the sculpture. In the narrow HUD
    // only the pair of hands is in frame, so their height sets the limit.
    static func configureHold(_ flow: inout ParticleAttraction, pose: UpdatePose, size: Size2D) {
        guard pose.expansion == 0 || pose.expansion == 1 else { return }
        let compact = pose.expansion == 0
        let y = (compact ? hands : figure).visibleY
        let scale = pose.spread / 150 * assemblyScale
        let top = max(-pose.focus.y, y.lowerBound * scale)
        let bottom = min(size.height - pose.focus.y, y.upperBound * scale)
        let height = bottom - top
        guard height > 0 else { return }
        let sites: [SIMD2<Float>]
        let highlights: [SIMD2<Float>]
        if compact {
            sites = [-4, 8, -7, 11, -10, 6].map { SIMD2(Float($0) * scale, top + height * 0.52) }
            // Follow the outer palm pads, clear of the enlarged glass.
            let pads: [SIMD2<Float>] = [[-14,9], [13,11], [-15,7], [15,11], [-13,9], [12,12]]
            highlights = pads.map { $0 * scale }
        } else {
            sites = [.zero]
            // Keep light on occupied planes of the sculpture. Stay clear of
            // the moving glass, face and dissolving waist.
            let planes: [SIMD2<Float>] = [[16,-11], [-14,-14], [24,7], [-18,-10], [12,-21], [-12,-26]]
            highlights = planes.map { $0 * scale }
        }
        flow.convergence = .init(offsets: sites, radius: height * (compact ? 0.25 : 0.094), length: height / 2)
        flow.afterglow = .init(offsets: highlights, length: height / 2)
    }

    var body: some SwiftalView {
        let scale = pose.spread / 150 * nativeScale
        let origin = SIMD3<Float>(pose.focus.x, pose.focus.y, 0)
        let geometry: Geometry
        switch pose.expansion {
        case 0: geometry = Self.hands
        case 1: geometry = echo.ready ? Self.figure : Self.study
        default: geometry = Geometry(expansion: pose.expansion)
        }
        // Swiftal scales about the mesh bounds. Keep the cube at the pose focus.
        let placement = Transform3D(
            translation: origin + geometry.pivot * (scale - 1),
            scale: .init(repeating: scale), interactive: false)
        var camera = Camera3D.standard2D(viewport: size, fovDegrees: 12)
        camera.orthographic = true
        // Restrict the depth buffer to this sculpture. The standard 2D
        // camera spans 20 eye distances and can merge adjacent hair layers.
        camera.near = max(0.1, camera.distance - geometry.depth.upperBound * scale - 1)
        camera.far = camera.distance - geometry.depth.lowerBound * scale + 1
        return Viewport3D(id: "update.relief", camera: camera, depthBuffer: .enabled) {
            Scene3D(id: Self.meshID, transform: placement) { _ in
                var mesh = geometry.mesh
                // Without the assembly zoom, packed marks can close the
                // gaps across the chest. Leave the compact hands unchanged.
                let still = echo.reduceMotion && echo.ready && pose.expansion == 1
                mesh.reliefInk = .anchoredGlyphs(
                    center: [pose.focus.x, pose.focus.y],
                    unit: max(1.25, pose.spread * (1.75 / 604)) * 0.5,
                    amount: still ? 0.96 : echo.density,
                    animated: animated && !echo.reduceMotion)
                if echo.ready {
                    mesh.reliefInk?.glyphSurfaceOpacity = 0.49
                }
                mesh.reliefInk?.glyphMotion = .tremor(activity: 0.14, intensity: 0.76)
                return mesh
            }
        }.frame(width: size.width, height: size.height)
    }

    // Emissive is glyph density. Alpha independently describes the light
    // caught between marks, so the void never gets a dark backing.
    static func offeringVertex(_ v: UpdateModel.Vertex, curvature: Float = 0) -> Vertex3D {
        let smooth = SwiftalSharedComponents.smoothstep
        let (world, normal) = UpdateOffering.pose(v.p, normal: v.normal, part: v.part)
        let p = UpdateOffering.project(world)
        var vertex = Vertex3D(position: p, normal: normal, color: crimson)
        vertex.isUnlit = true
        let key = max(0, simd_dot(normal, keyDirection))
        let rim = 1 - min(1, abs(simd_dot(normal, simd_normalize(UpdateOffering.eye - world))))
        let left = 1 - smooth(-15, 7, p.x)
        let height = v.p.y
        let falloff = 1 - smooth(62, 86, height + 2 * sin(v.p.x * 0.77) + sin(world.z * 0.8))
        var exposure: Float = 0
        var fade: Float = 1
        switch v.part {
        case .outline:
            vertex.receivesPrismLight = false
            vertex.emissive = min(0.36, 0.026 + rim*rim*0.31 + key*0.14)
        case .hair:
            let crest = 1 - smooth(12, 26, height)
            let edge = (0.28 + 0.72*left) * (0.12 + 0.68*key + 0.38*rim)
            let weight = (0.075 + 0.925 * (1 - smooth(23, 59, height)))
            exposure = (edge + crest*0.42) * weight
            vertex.emissive = 0.032 + exposure
            fade = falloff * falloff
        case .body, .upperArm:
            let shoulder = smooth(5, 15, abs(p.x))
            let keySide = (0.28 + 0.72*left) * (0.69*key + 0.48*rim)
            exposure = (keySide + 0.31 * max(0,-normal.y)) * shoulder
            if v.part == .body {
                fade = falloff * falloff
                exposure *= 1 - smooth(44, 63, height)
                // The upper plane runs out to the axilla. Let light narrow
                // where the cloth turns underneath, leaving the arm gaps open.
                let front = smooth(3, 9, v.p.z)
                let bridge = smooth(1.8, 5.6, abs(v.p.x))
                let upper = smooth(44, 52, height) * (1 - smooth(58, 70, height))
                let facing = max(0, simd_dot(normal, Self.collarLight))
                let underarm = smooth(8, 11.9, abs(p.x)) * smooth(47, 53, height)
                exposure *= 1 - 0.95 * underarm
                let outward = max(0, v.normal.x * (v.p.x < 0 ? -1 : 1))
                let volume = front * bridge * upper * (1 - underarm)
                exposure += volume * (0.56 * facing * facing + 0.26 * outward)
                let crest = smooth(0.045, 0.19, curvature)
                exposure += volume * crest * (0.16 + 0.64 * rim) * smooth(0, 0.62, facing + 0.45 * outward)
            } else {
                // Keep the thin grazing light connected down the returning
                // edge of the sleeve, leaving the forward-facing plane open.
                exposure += 0.21 * rim * rim * smooth(47, 63, height)
            }
            // The raised deltoid presents more lit area. Ease the key over
            // the shoulder cap and return to full strength at its insertion.
            exposure *= 1 - 0.46 * smooth(7, 13, abs(v.p.x)) * (1 - smooth(47, 61, height))
            vertex.emissive = 0.109 + exposure
        case .hand:
            vertex.color = reflectedColor(at: world, normal: normal, wrist: v.wristWeight,
                lightZ: UpdateOffering.cube.z, lightY: UpdateOffering.cube.y).simd
            exposure = handExposure(key: key, rim: rim, normal: normal, wrist: v.wristWeight)
            vertex.emissive = 0.112 + exposure
        }
        vertex.emissive = min(1, vertex.emissive) * fade
        vertex.color.w = smooth(0.205, 0.56, exposure) * fade
        if v.part != .outline && v.part != .hand {
            UpdateLightField.tint(&vertex, hair: v.part == .hair)
            let under = smooth(20, 28, height) * (1 - smooth(38, 43, height))
            let edge = under * smooth(0.08, 0.64, normal.y) * (1 - smooth(9, 19, abs(p.x))) * smooth(-36, -28, p.y) * (1 - smooth(-15, -6, p.y))
            vertex.color.x -= 0.54 * edge
            vertex.color.y += 0.56 * edge
            vertex.color.z += 0.62 * edge
        }
        return vertex
    }

    private static func included(_ v: UpdateModel.Vertex, compact: Bool) -> Bool {
        v.p.y <= 97 && (!compact || v.part == .hand)
    }

    // Neutral inspection uses the authored coordinates without the offering pose.
    private static func studyVertex(_ v: UpdateModel.Vertex) -> Vertex3D {
        let p = v.p
        let projected = plate.project(p - [0, 52, 0])
        let relief = SIMD3<Float>(projected.position.x, projected.position.y, p.z * 0.59)
        var vertex = v.inkVertex(at: relief)
        if v.part != .hand {
            let offset = 3 * sin(p.x * 0.69) + 2 * sin(p.x * 1.41 + p.z * 0.32)
            let fade = SwiftalSharedComponents.smoothstep(62, 86, p.y + offset)
            let end = SwiftalSharedComponents.smoothstep(80, 87, p.y)
            vertex.color.w = (1 - fade) * (1 - fade) * (1 - end)
            vertex.receivesPrismLight = v.part != .outline
        }
        return vertex
    }

    static func figureScale(expansion: Float) -> Float {
        SwiftalSharedComponents.lerp(0.72, 1, expansion)
    }

    // Keep the leaning crown behind the shoulders until the fingers open.
    // Only the depth changes on the second track, preserving the gaze.
    static func crownApproach(from start: SIMD3<Float>, to end: SIMD3<Float>, weight: Float) -> ApproachOffsets {
        let lag = 0.82 * max(0, start.z - crossingBack) * weight
        return .init(primary: start - end, secondary: [0, 0, -lag])
    }

    // Both endpoints are projected through the app camera, including the
    // shorter apparent length of the fingers while the wrists are further away.
    static func approach(_ v: UpdateModel.Vertex, final: SIMD3<Float>) -> ApproachOffsets {
        func atStart(_ p: SIMD3<Float>) -> SIMD3<Float> {
            UpdateOffering.project(UpdateOffering.pose(p, normal: v.normal, part: v.part, reaching: true).0)
        }
        let open = atStart(v.p)
        if v.part == .body || v.part == .hair || v.part == .outline {
            let crown = 1 - SwiftalSharedComponents.smoothstep(28, 42, v.p.y)
            return crownApproach(from: open, to: final, weight: crown)
        }
        guard v.part == .hand && v.wristWeight > 0 else { return .init(primary: open - final) }
        let folded = UpdateOffering.foldedFingers(v.p)
        let curled = folded == v.p ? open : atStart(folded)
        return .init(primary: open - final, secondary: curled - open)
    }

    private static func build(expansion: Float, lit: Bool) -> Mesh3D {
        guard let model = source else { return .empty }
        let compact = expansion == 0
        // In flight the mesh starts with the same body vertices, in the same
        // order, as the full pose. Reuse their skinning and lighting.
        let flight = lit && !compact && expansion < 1 ? figure.mesh : nil
        let curvature = lit && expansion == 1 ? clothCurvature(model) : nil
        let scale = figureScale(expansion: expansion)
        var mesh = Mesh3D()
        if lit { mesh.approachOffsets.reserveCapacity(compact ? model.vertices.count / 5 : model.vertices.count) }
        var remap = [UInt32](repeating: .max, count: model.vertices.count)
        for (index, v) in model.vertices.enumerated() {
            guard included(v, compact: compact) else { continue }
            remap[index] = UInt32(mesh.vertices.count)
            guard lit else {
                mesh.vertices.append(studyVertex(v))
                continue
            }
            var vertex = flight?.vertices[mesh.vertices.count] ?? offeringVertex(v, curvature: curvature?[index] ?? 0)
            let delta = flight?.approachOffsets[mesh.vertices.count] ?? approach(v, final: vertex.position)
            mesh.approachOffsets.append(.init(primary: delta.primary * scale, secondary: delta.secondary * scale))
            if expansion < 1 {
                // Keep the fingers together through the flight. Fade from
                // the wrists into the sleeves before showing the torso.
                let palm = v.part == .hand ? SwiftalSharedComponents.smoothstep(0, 0.45, v.wristWeight) : 0
                let visibility = SwiftalSharedComponents.lerp(palm, 1, expansion)
                vertex.position *= scale
                vertex.emissive *= visibility
                vertex.color.w *= visibility
            }
            mesh.vertices.append(vertex)
        }
        for i in stride(from: 0, to: model.indices.count, by: 3) {
            let a = remap[Int(model.indices[i])]
            let b = remap[Int(model.indices[i + 1])]
            let c = remap[Int(model.indices[i + 2])]
            if max(a, b, c) != .max { mesh.indices.append(contentsOf: [a, b, c]) }
        }
        return mesh
    }
}
