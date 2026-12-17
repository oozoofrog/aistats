import Foundation
import simd
import Swiftal

extension UpdateNotice {
    /// The update owns input even if accessibility settings disable the dissolve.
    var ownsInput: Bool {
        signalPhase != nil || transit != nil || phase == .installing || phase == .restarting
    }

    func holdsScreen(_ options: DisplayOptions) -> Bool {
        (phase == .ready || transit != nil) && options.gutterEffects && !options.reduceMotion
    }

    // Retry, installation and error messages keep their own status or action.
    var signalPhase: UpdatePhase? {
        switch phase {
        case .available, .downloading, .offline, .verifying, .ready: phase
        case .installing, .restarting: transit == nil ? nil : phase
        default: nil
        }
    }

    var spokenStatus: String {
        var parts = [phase.title, versionLine]
        if detail != versionLine { parts.append(detail) }
        if release != nil && phase == .verifying { parts.append(downloadSize) }
        return parts.joined(separator: " · ")
    }
}

/// A three-dimensional particle projection with a swept, side-lit profile.
/// Geometry is sampled once. Progress brings points into register; the GPU
/// drifts them around their own anchors between changes of update state.
struct UpdateEcho {
    let density: Float
    let packageVisible: Bool
    let ready: Bool
    let leaving: Bool
    let reduceMotion: Bool
    let transit: UpdateTransit?

    init?(_ phase: UpdatePhase, reduceMotion: Bool, transit: UpdateTransit? = nil) {
        self.transit = transit
        self.reduceMotion = reduceMotion
        if case .departing = transit {
            packageVisible = true
            ready = true
            leaving = false
            density = 1
            return
        }
        packageVisible = phase == .downloading(100) || phase == .verifying || phase == .ready
        ready = phase == .ready
        leaving = phase == .installing
        switch phase {
        case .available, .offline: density = 0.26
        case .downloading(let percent): density = 0.26 + 0.66 * Float(min(100, max(0, percent))) / 100
        case .verifying: density = 0.96
        case .ready: density = 1
        case .installing: density = 0.45
        default: return nil
        }
    }

    // Coordinates are in a 150 × 100 stage. The cube owns the same fixed
    // target as the hands rise, regardless of the projected figure's scale.
    static let package = Rect2D(x: 49, y: 26, width: 52, height: 52)

    private enum Part { case body, hair, face, upperArm, hand }
    private typealias Point = SIMD3<Float>

    private struct Grain {
        let p: Point
        let part: Part
        let left: Bool
        let wristWeight, reflection: Float
        let ink: ColorRGBA
        let size, light, phase, drift, rate: Float
    }

    /// Sample the curved surfaces once. Positive depth faces the viewer.
    /// The light grazes the left temple, the near shoulder and the fingers.
    private static let cloud: [Grain] = {
        var seed: UInt32 = 207
        func random() -> Float {
            seed = 1664525 &* seed &+ 1013904223
            return Float(seed >> 8) / 16777216
        }
        let crimson = ColorRGBA(hex: 0xff0c44), rose = ColorRGBA(hex: 0xff6986)
        let ice = ColorRGBA(hex: 0x6deafc)
        var grains: [Grain] = []
        func grain(_ p: Point, _ part: Part, _ brightness: Float, _ phase: Float, _ drift: Float,
                   left: Bool? = nil, wristWeight: Float = 0, reflection: Float = 0) {
            let hot = random() * brightness
            let cool = part != .face && random() < 0.032
            let ink = cool ? ice : hot > 0.81 ? rose : crimson
            let size = 0.26 + random() * 0.47
            let light = min(1, brightness * (0.43 + 0.72 * random()))
            let speed: Double = part == .hair ? 0.15 : 0.14 + Double(random()) * 0.22
            var position = p
            if part == .face {
                // Tilt the head down toward the floating package.
                let jaw = SwiftalSharedComponents.smoothstep(22, 33, p.y)
                position.x -= (p.y - 14) * 0.17 + 0.9 * jaw
                position.y += (p.x - 3) * 0.19 - jaw
            }
            grains.append(Grain(p: position, part: part, left: left ?? (p.x < 0),
                                wristWeight: wristWeight, reflection: reflection, ink: ink, size: size, light: light,
                                phase: phase, drift: drift, rate: GPUMotionClock.quantize(rate: speed)))
        }
        // A tapered tube around a cubic centreline. Sampling the rim more
        // densely keeps the silhouette readable even at HUD scale.
        func stroke(_ part: Part, _ a: Point, _ b: Point, _ c: Point, _ d: Point,
                    _ r0: Float, _ r1: Float, _ count: Int, _ exposure: Float) {
            let wave = random() * 0.63
            for i in 0..<count {
                let t = (Float(i) + random()) / Float(count)
                let u = 1 - t
                let center = (a * (u*u*u) + b * (3*u*u*t)) + (c * (3*u*t*t) + d * (t*t*t))
                let tangent = (b-a) * (u*u) + (c-b) * (2*u*t) + (d-c) * (t*t)
                let normal = Point(-tangent.y, tangent.x, 0) / max(0.001, hypot(tangent.x, tangent.y))
                let angle = random() * 2 * Float.pi
                let radius = (r0 * u + r1 * t) * (0.74 + random() * 0.45)
                let facing = cos(angle)
                var position = center + normal * (radius * facing)
                position.z += radius * sin(angle)
                let highlight = 0.45 + 0.49 * abs(facing) - 0.18 * facing * normal.y
                let hair = part == .hair
                let fade = hair ? 1 - 0.89 * t * t : 1
                let phase = hair ? wave + t * 0.35 : random()
                let drift = hair ? 0.14 + 2.4 * t * t : 0.12 + random() * 0.52
                grain(position, part, exposure * highlight * fade, phase, drift)
            }
        }

        // Swept hair, parting above the far brow. The ends share a travelling
        // phase within a lock and break away from the shoulder at different depths.
        for i in 0..<13 {
            let t = Float(i) / 12
            stroke(.hair, [5, 7 + 3*t, 3], [-16 - 5*t, -1 + 4*t, -3], [-5 + 5*t, 34, -5],
                   [-22 - 19*t, 45 + 18*t, -11], 1.65, 0.38, 75, 1.25 - 0.5*t)
        }
        for i in 0..<8 {
            let t = Float(i) / 7
            stroke(.hair, [3, 7, 1], [18 - 4*t, 8 + t, -3], [6, 28, -7],
                   [3 + 13*t, 42 + 14*t, -12], 1, 0.27, 48, 0.56)
        }
        // A three-quarter profile, with the far cheek in shadow. Leave most
        // of the face unlit. The bridge and the jaw define its orientation.
        stroke(.face, [5, 8, 4], [11, 10, 7], [11, 15, 8], [10, 19, 9], 1.4, 0.48, 56, 0.82)
        stroke(.face, [10, 19, 9], [10, 21, 10], [11, 22, 11], [12, 24, 11], 0.54, 0.2, 20, 0.68)
        stroke(.face, [12, 24, 11], [11, 25, 10], [9, 25, 11], [9, 26, 10], 0.21, 0.35, 10, 0.62)
        stroke(.face, [6.5, 27, 10], [8, 26.7, 10], [8, 27, 11], [10, 27, 11], 0.15, 0.21, 12, 0.68)
        stroke(.face, [9, 28, 10], [8, 31, 8], [8, 33, 7], [5, 33, 6], 0.38, 0.67, 21, 0.76)
        stroke(.face, [5, 33, 6], [2, 33, 8], [-5, 27, 4], [-7, 21, 2], 0.38, 0.9, 40, 0.60)
        stroke(.face, [-6, 24, 4], [-3, 23, 7], [1, 21, 10], [4, 23, 10], 2.5, 0.3, 66, 0.51)
        stroke(.face, [-3, 18, 8], [0, 16, 10], [3, 17, 11], [5, 18, 11], 0.54, 0.22, 20, 0.34)
        // Neck, clavicles and the foreshortened ribcage twist toward the light.
        stroke(.body, [-6, 24, 0], [-5, 39, 0], [-8, 40, 1], [-17, 46, 1], 1.4, 0.94, 70, 0.71)
        stroke(.body, [1.6, 32, 3], [1, 42, 7], [6, 39, 6], [14, 42, 1], 0.62, 1.15, 66, 0.78)
        stroke(.body, [-16, 46, 2], [-11, 43, 9], [-6, 43, 10], [-1, 44, 10], 1.3, 0.3, 46, 0.64)
        stroke(.body, [6, 42, 7], [11, 41, 6], [13, 41, 5], [16, 43, 3], 0.2, 0.91, 35, 0.6)
        for side: Float in [-1, 1] {
            let n: Float = side < 0 ? 1 : -1
            let shoulder = side < 0 ? UpdateRig.shoulder : UpdateRig.rightShoulder
            let elbow = Self.elbow(side)
            stroke(.body, shoulder, [side*21, 53, 3], [side*13, 64, 4],
                   [side*13, 80, 3], 2.45, 1.8, 113, 0.56)
            stroke(.upperArm, shoulder, [side*25 - 1, 45 + 2.5*n, 3], [side*22, 65, 4],
                   elbow, 3.26, 2.48, 193, 0.68 - 0.09*n)
            stroke(.upperArm, shoulder, [side*22 - 1, 43 + 2*n, 5], [side*24, 46 + 2*n, 4],
                   [side*24, 58, 4], 0.8, 0.5, 66, 0.62)
            // One continuous skin from elbow through wrist to the knuckles.
            // Reserve the original side explicitly, even if a finger crosses X=0.
            let wrist = side < 0 ? UpdateRig.wrist : UpdateRig.rightWrist
            let hand = UpdateRig.restingHand
            func mirror(_ p: Point) -> Point { Point(-side * p.x, p.y, p.z) }
            func skin(_ p: Point, _ length: Float, _ brightness: Float) {
                let weight = SwiftalSharedComponents.smoothstep(-5, 4.5, length)
                let reflection = SwiftalSharedComponents.smoothstep(-12, 16, length) * (0.47 + 0.53 * brightness)
                grain(p, .hand, brightness, random(), 0.1 + 0.23 * random(), left: side < 0,
                      wristWeight: weight, reflection: reflection)
            }
            let forward = mirror(hand.act([1,0,0]))
            let control = wrist - forward * 6
            let start = elbow + Point(-side * 4, -0.5, 6)
            for i in 0..<476 {
                let t = (Float(i) + random()) / 476
                let length = t * 28 - 21
                let a = random() * 2 * Float.pi
                let c = cos(a), s = sin(a)
                let center: Point
                let radius: Float
                let depth: Float
                if length < 0 {
                    let q = length / 21 + 1, u = 1 - q
                    center = (elbow * (u*u*u) + start * (3*u*u*q)) + (control * (3*u*q*q) + wrist * (q*q*q))
                    let taper = SwiftalSharedComponents.smoothstep(0.18, 1, q)
                    radius = 2.55 + 0.45 * sin(.pi * q) - 0.72 * taper
                    depth = 2.42 - 0.96 * taper
                } else {
                    let flare = SwiftalSharedComponents.smoothstep(0, 5.4, length)
                    center = wrist + mirror(hand.act([length, 0.45 * flare, 0]))
                    radius = 1.83 + 1.73 * flare
                    depth = 1.46 + 0.26 * sin(.pi * length / 7) - 0.61 * flare
                }
                let profile = Point(0, depth * s, radius * c)
                let p = center + mirror(hand.act(profile)) * (0.83 + 0.22 * random())
                let rim = 0.53 + abs(s) * 0.30 - s * 0.13
                skin(p, length, rim * (0.61 + 0.33 * t))
            }
            // The thenar pad overlaps the palm. Each digit branches out of
            // the same curved knuckle line and curls towards the package.
            func digit(_ a: Point, _ b: Point, _ c: Point, _ d: Point, base: Float, count: Int) {
                for i in 0..<count {
                    let t = (Float(i) + random()) / Float(count), u = 1 - t
                    let center = (a * (u*u*u) + b * (3*u*u*t)) + (c * (3*u*t*t) + d * (t*t*t))
                    let axis = simd_normalize((b-a) * (u*u) + (c-b) * (2*u*t) + (d-c) * (t*t))
                    let edge = simd_normalize(simd_cross(axis, Point(0,0,1)))
                    let phi = random() * 2 * Float.pi
                    let normal = edge * cos(phi) + simd_cross(edge, axis) * sin(phi)
                    let tip = sqrt(max(0, 1 - pow(max(0,(t - 0.87) / 0.13),2)))
                    let thickness = (base * u + 0.54 * t) * tip
                    let p = wrist + mirror(hand.act(center + normal * thickness))
                    skin(p, center.x, 0.60 + 0.24 * t - 0.19 * normal.y)
                }
            }
            digit([1.0, 0.1, 1.2], [2.5, -0.1, 3.8], [3.6, -3.0, 4.2],
                  [5.7, -3.5, 4.0], base: 1.45, count: 87)
            for (i, reach) in [12.6, 13.5, 12.8, 11.5].enumerated() {
                let z = (1.5 - Float(i)) * 1.82
                let curve = Float(i) * 0.34
                digit([5.5, 0.32, z], [8.6, 0.8 - curve, z * 1.02],
                      [Float(reach) - 1.6, -0.8 - curve, z * 1.19],
                      [Float(reach), -3.1 - curve, z * 1.43], base: 0.94, count: 52)
            }
        }
        // Sparse light over the curved front plane joins the rim to the
        // shoulders. Leave a clear pocket for the package at the sternum.
        for _ in 0..<360 {
            let t = random()
            let y = 42 + 38 * t
            let a = (random() - 0.5) * .pi
            let x = (17 - 4 * t) * sin(a)
            if hypot(x, y - 52) < 10 { continue }
            let light = (0.18 + 0.32 * abs(sin(a))) * (1 - t * 0.66)
            grain([x, y, 9 * cos(a)], .body, light, random(), 0.41)
        }
        // A few brighter locks spill forward over the near shoulder.
        for i in 0..<7 {
            let t = Float(i) / 6
            stroke(.hair, [5, 8 + 4*t, 6], [-13 + 6*t, 14, 11], [-6 - 14*t, 41, 8],
                   [-24 + 19*t, 65 + 5*t, 7], 0.52 + 0.54*t, 0.13, 67, 1.04 - 0.34*t)
        }
        return grains
    }()

    private static func elbow(_ side: Float) -> Point {
        side < 0 ? UpdateRig.elbow : UpdateRig.rightElbow
    }

    func draw(_ out: inout PrimitiveEmitter, in rect: Rect2D, animated: Bool, pose: UpdatePose, rig: UpdateRig) {
        let scale = rect.width / 150
        let reveal = SwiftalSharedComponents.smoothstep(0.05, 0.76, pose.expansion)
        let moving = animated && !reduceMotion
        let reach: Float = packageVisible ? 1 : (reduceMotion || leaving) ? 0 :
            SwiftalSharedComponents.smoothstep(0.76, 0.92, density)
        let angle = (1 - reach) * 1.39 * reveal
        let cosine = cos(angle), sine = sin(angle)
        let yaw: Float = reduceMotion ? 0 : (1 - reach) * density * 0.14 * reveal
        let cyan = ColorRGBA(hex: 0x8df5ff)
        for g in Self.cloud {
            let arm = g.part == .hand
            let supporting = g.left && arm
            if !supporting && reveal == 0 { continue }
            var p = g.p
            switch g.part {
            case .hand where supporting: p = rig.skin(p, wristWeight: g.wristWeight)
            case .upperArm where g.left: p = rig.upperArm(p)
            default: p = rig.body(p)
            }
            if arm && reach < 1 {
                let side: Float = supporting ? -1 : 1
                let elbow = supporting ? rig.forearm(UpdateRig.elbow) : rig.body(Self.elbow(1))
                let d = p - elbow
                p.x = elbow.x + d.x * cosine + d.y * side * sine
                p.y = elbow.y + d.y * cosine - d.x * side * sine
                p.z = elbow.z + d.z * (1 - reveal * (1 - reach))
            }
            let perspective = 260 / (260 - p.z)
            let spread = reduceMotion ? 0 : (1 - density) * (g.phase - 0.5)
            let x = (p.x - yaw * p.z) * perspective + spread * 9 * g.drift
            let y = (p.y - 52) * perspective + 52 + spread * 14 - (leaving ? 13 * g.drift : 0)
            guard y > 1, y < 99 else { continue }
            let edge = min(1, (99 - y) / 10)
            let anchor = Point2D(x: rect.midX + scale * x, y: rect.y + scale * y)
            let reflection = packageVisible ? g.reflection * (ready ? 0.84 : 0.48) : 0
            let color = SwiftalSharedComponents.lerpColor(g.ink, cyan, reflection)
            let opacity = min(1, density * 1.25 * g.light) * edge * (supporting ? 1 : reveal)
            let drift = moving ? scale * g.drift * (1.7 - density) : 0
            let size = max(arm ? 0.46 : 0.6, scale * g.size * perspective * (arm ? 0.81 : 1))
            out.rotating(about: anchor, rate: moving ? g.rate : 0, phase: g.phase) { pen in
                let a = Point2D(x: anchor.x + drift, y: anchor.y)
                let glow = g.part != .face && g.light > 0.92 ? size * 0.72 : 0
                pen.line(from: a, to: Point2D(x: a.x, y: a.y + 0.09), color: color.opacity(opacity),
                         width: size, glow: glow)
            }
        }
    }

}

/// One projection and one package for the compact HUD, flight, alert and panel.
struct UpdateArtwork: SwiftalView {
    let echo: UpdateEcho
    let pose: UpdatePose
    let size: Size2D
    let animated: Bool
    var gain: Float = 1
    var pulse: Double? = nil

    var body: some SwiftalView {
        ZStack(alignment: .topLeading) {
            Canvas(size: size) { f, out in
                let local = pose.moved(x: f.x, y: f.y)
                if animated && gain > 0 {
                    echo.attract(&out, pose: local, pulse: pulse, gain: gain)
                }
                echo.project(&out, pose: local, animated: animated)
            }
            if echo.packageVisible {
                UpdateCube(ready: echo.ready, animated: animated && !echo.reduceMotion, side: pose.side)
                    .padding(EdgeInsets(top: pose.focus.y - pose.side / 2, leading: pose.focus.x - pose.side / 2))
            }
        }.frame(width: size.width, height: size.height)
    }
}

/// Only a settled, verified package can receive an install action.
struct UpdateSignal: SwiftalView {
    let echo: UpdateEcho
    let pose: UpdatePose
    let size: Size2D
    let options: DisplayOptions
    let animated: Bool
    let install: @Sendable () -> Void
    var language = L10n.language
    var pulse: Double? = nil
    var moving = false
    var versionLine: String?
    var gain: Float = 1

    var body: some SwiftalView {
        let (action, hint) = L10n.withLocale(language.rawValue) {
            (L10n.text("update.installAction"), L10n.text("update.cubeHint"))
        }
        return ZStack(alignment: .topLeading) {
            UpdateArtwork(echo: echo, pose: pose, size: size, animated: animated,
                          gain: options.gutterEffects ? gain : 0, pulse: pulse)
            if echo.packageVisible {
                let hit = Canvas { _, _ in }.frame(width: pose.side, height: pose.side)
                let inset = EdgeInsets(top: pose.focus.y - pose.side / 2, leading: pose.focus.x - pose.side / 2)
                if echo.ready && !moving && echo.transit == nil {
                    hit.focusable(id: "update.install", action: install)
                        .cursor(.pointingHand)
                        .accessibility(identifier: "update.install", label: action,
                                       help: versionLine.map { $0 + " · " + hint } ?? hint, role: .button)
                        .proximityFocus(id: "update.install", ink: Ink.yellow.rgba, cut: 4, options: options)
                        .padding(inset)
                }
            }
        }.frame(width: size.width, height: size.height)
    }
}

private struct UpdateCube: SwiftalView {
    let ready: Bool
    let animated: Bool
    let side: Float

    var body: some SwiftalView {
        ZStack {
            Surface3D(id: "update.cube") {
                Canvas { frame, out in draw(&out, in: frame) }
                    .frame(width: side, height: side)
            }
            if ready {
                Canvas { f, out in
                    let pad = side * 0.18
                    for dx: Float in [-1, 1] {
                        for dy: Float in [-1, 1] {
                            let x = f.midX + dx * pad, y = f.midY + dy * pad
                            let d = max(side < 30 ? 0.75 : 1.15, side * 0.013)
                            out.circle(Rect2D(x: x - d / 2, y: y - d / 2, width: d, height: d), fill: Ink.yellow.rgba)
                        }
                    }
                }.frame(width: side, height: side)
            }
        }.frame(width: side, height: side)
    }

    // Eight corners, then the interior points on each of the twelve edges.
    // The tilted axis carries the front, top and side faces through the light.
    private func draw(_ out: inout PrimitiveEmitter, in f: Rect2D) {
        let scale = side / 3
        let r = scale * UpdatePose.cubeRadius
        let center = Point2D(x: f.midX, y: f.midY)
        let axis = SIMD3<Float>(0.34, 0.62, 0.78)
        let divisions = min(7, max(4, Int(scale / 4)))
        let dot = max(side < 30 ? 0.55 : 0.81, scale * 0.030)
        Self.forEachPoint(divisions: divisions) { p, edge in
            let tone: UInt32 = edge == nil ? 0xe5ffff : edge == 1 ? 0x54baff : 0x6af5ff
            out.spinningPoint(p * r, about: center, axis: axis, rate: animated ? 0.20 : 0,
                              focalDistance: 9 * r, color: ColorRGBA(hex: tone).opacity(ready ? 1 : 0.64),
                              diameter: dot * (edge == nil ? 1.58 : 1.05), glow: dot * (ready ? 0.65 : 0.32))
        }
    }

    static func forEachPoint(divisions: Int, emit: (SIMD3<Float>, Int?) -> Void) {
        let tilt = simd_quatf(angle: 0.42, axis: [1,0,0]) * simd_quatf(angle: -0.55, axis: [0,1,0])
        for index in 0..<8 {
            let v = SIMD3<Float>(index & 1 == 0 ? -1 : 1, index & 2 == 0 ? -1 : 1, index & 4 == 0 ? -1 : 1)
            emit(tilt.act(v), nil)
            for edge in 0..<3 where index & (1 << edge) == 0 {
                for step in 1..<divisions {
                    var p = v
                    p[edge] += 2 * Float(step) / Float(divisions)
                    emit(tilt.act(p), edge)
                }
            }
        }
    }
}

extension UpdateEcho {
    // The receiving process already has the full next frame. Render the same
    // figure in the particle pass so its ink cannot land on the new controls.
    private static let offering: ParticleAttraction.BurstSource = {
        let left = UpdateRig.OfferingArm(left: true), right = UpdateRig.OfferingArm(left: false)
        let focus = Point(0, 52, 0)
        let face = simd_quatf(angle: -0.66, axis: [0, 1, 0])
        let ice = ColorRGBA(hex: 0xa1f6ff)
        let body = cloud.map { g -> ParticleAttraction.BurstPoint in
            let limb = g.left ? left : right
            var p = g.p
            switch g.part {
            case .upperArm, .hand:
                p = limb.skin(p, upperArm: g.part == .upperArm, wristWeight: g.wristWeight)
            case .face:
                let pivot = Point(0, 22, 0)
                p = pivot + face.act(p - pivot) + [0, -1.6, 3]
            case .body, .hair:
                let near = SwiftalSharedComponents.smoothstep(5, 18, abs(p.x))
                let turn = near * (1 - SwiftalSharedComponents.smoothstep(0, 22, abs(p.y - 45)))
                p += (limb.shoulder - (g.left ? UpdateRig.shoulder : UpdateRig.rightShoulder)) * turn
                if g.part == .hair { p.x -= (g.phase - 0.38) * g.drift * 3 }
            }
            let tint = SwiftalSharedComponents.lerpColor(g.ink, ice, min(1, g.reflection * 1.14))
            return .init(from: (g.p - focus) * 0.88, to: p - focus, diameter: g.size * 1.4,
                         color: tint.opacity(min(1, 1.38 * g.light)))
        }
        var cube = [ParticleAttraction.BurstPoint]()
        UpdateCube.forEachPoint(divisions: 16) { v, edge in
            let tint = edge == nil ? ColorRGBA(hex: 0xeaffff) : ColorRGBA(hex: 0x46dbff)
            cube.append(.init(from: v * 4.3, to: v * 9.6, diameter: edge == nil ? 1.14 : 0.62, color: tint))
        }
        return .init(emitters: cube, surrounding: body)
    }()

    static func arrival(at point: Point2D, viewport: Size2D, release: Double) -> ParticleAttraction {
        var burst = ParticleAttraction(center: point, protectedRadius: 1, strength: 1, pulseStart: release)
        burst.playback = .burst
        let scale = min(viewport.width / 100, max(1.8, (point.y - 5) / 53), 3.65)
        burst.burstSource = offering.scaled(by: scale)
        return burst
    }
}
