import Foundation
import simd
import Swiftal

/// The GPU runs freely up to the last milestone confirmed by the updater.
/// Rebase at the visible frame when the network resumes. Wall time spent
/// stopped cannot make a skipped milestone flash past in a single frame.
struct UpdateMotion: Equatable, Codable, Sendable {
    var origin: Double
    var limit: Double

    static func limit(for phase: UpdatePhase) -> Double {
        switch phase {
        case .checking: return 0.0625
        case .available, .offline: return 0.10
        case .downloading(let percent):
            let p = Double(min(100, max(0, percent)))
            return p < 50 ? 0.10 + 0.0068 * p : 0.46 + 0.0064 * (p - 50)
        case .verifying: return 0.80
        default: return 1
        }
    }

    mutating func advance(to phase: UpdatePhase, at now: Double) {
        let elapsed = min(limit * UpdateEcho.assemblyDuration, max(0, now - origin))
        if phase == .offline {
            limit = elapsed / UpdateEcho.assemblyDuration
        } else {
            let next = Self.limit(for: phase)
            guard next > limit else { return }
            origin = max(origin, now - limit * UpdateEcho.assemblyDuration)
            limit = next
        }
    }

    func restored(at time: Double) -> Self {
        Self(origin: min(time, origin), limit: min(1, max(0, limit)))
    }
}

extension UpdateNotice {
    var isGathering: Bool { signalAt != nil && phase.isPreparing }

    var assemblyStart: Double? {
        motion?.origin ?? verifiedAt.map { UpdateEcho.assemblyStart(signalAt: signalAt, verifiedAt: $0) }
    }

    /// The update owns input even if accessibility settings disable the dissolve.
    var ownsInput: Bool {
        signalPhase != nil || transit != nil || phase == .installing || phase == .restarting
    }

    func holdsScreen(_ options: DisplayOptions) -> Bool {
        (isGathering || phase == .ready || transit != nil) && options.gutterEffects && !options.reduceMotion
    }

    // Retry, installation and error messages keep their own status or action.
    var signalPhase: UpdatePhase? {
        switch phase {
        case .checking where isGathering: phase
        case .available, .downloading, .offline, .verifying, .ready: phase
        case .installing, .restarting: transit == nil ? nil : phase
        default: nil
        }
    }

    /// Preparing surfaces draw the relief through UpdateIntake without an install node.
    var artworkPhase: UpdatePhase? {
        if case .departing = transit { return phase }
        return phase == .ready ? .ready : nil
    }

    var canInstall: Bool { phase == .ready && !assembling && transit == nil }

    var spokenStatus: String {
        var parts = [phase.title, versionLine]
        if detail != versionLine { parts.append(detail) }
        if let waitedSeconds { parts.append("\(waitedSeconds)s+") }
        if release != nil && phase == .verifying { parts.append(downloadSize) }
        return parts.joined(separator: " · ")
    }
}

/// Front-facing particle projection with a swept fringe and sidelight.
/// Geometry is sampled once. Progress brings points into register; the GPU
/// drifts them around their own anchors between changes of update state.
struct UpdateEcho {
    static let assemblyDuration = 8.0
    static let sealTime = assemblyDuration * UpdateMotion.limit(for: .verifying)

    static func assemblyStart(signalAt: Double?, verifiedAt: Double) -> Double {
        guard let signalAt else { return verifiedAt }
        return min(verifiedAt, max(signalAt, verifiedAt - sealTime))
    }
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
        packageVisible = phase == .ready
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

    private typealias Part = UpdateModel.Part
    private typealias Point = SIMD3<Float>

    private struct Grain {
        let p, normal: Point
        let part: Part
        let left: Bool
        let wristWeight: Float
        let ink: ColorRGBA
        let strand: SIMD2<Float>
        let size, light, phase, drift: Float
    }

    // The GLB contains the entire sculpture and a stable set of triangle
    // coordinates. Release the mesh once the CPU-side grain table is ready.
    private static let cloud: [Grain] = {
        guard let model = UpdateModel.load() else { return [] }
        var seed: UInt32 = 207
        func random() -> Float {
            seed = 1664525 &* seed &+ 1013904223
            return Float(seed >> 8) / 16777216
        }
        let crimson = ColorRGBA(hex: 0xf01127), shadow = ColorRGBA(hex: 0x990b21)
        return model.anchors.compactMap { anchor in
            let v = model.surface(at: anchor)
            let p = v.p, n = v.normal
            let key = UpdateModel.diffuse(at: p, normal: n)
            var light: Float
            var drift: Float = 0.08 + 0.14 * random()
            var phase = random()
            var strand = SIMD2<Float>.zero
            var size: Float = 0.28 + random() * 0.45
            switch v.part {
            case .outline:
                let k = 260 / (260 - p.z)
                let x = p.x * k, y = (p.y - 52) * k + 52
                if y > 32 || (y > 27.5 && abs(x) > 3.2) {
                    // Let the jaw turn into shadow with the planes of the cheek.
                    let cheek = SwiftalSharedComponents.smoothstep(0.08, 0.65, n.x)
                    light = 0.035 + 0.44 * cheek + 0.30 * key
                } else if abs(x) > 5.95 || y < 18 {
                    light = 0.15 + 0.47 * key
                } else if y < 22.5 {
                    light = min(0.21, 0.12 + key * 0.32)
                } else if x > 0.14 && x < 1.8 && y < 28 {
                    light = min(0.20, 0.105 + 0.30 * key) * sin(.pi * (y - 22) / 6)
                } else if abs(x) > 2.15 && y > 24.75 && y < 29.2 {
                    light = (0.065 + 0.43 * key) * sin(.pi * (y - 24.75) / 4.45)
                } else { return nil }
                drift = 0.034
                size *= 0.88
            case .hair:
                let t = SwiftalSharedComponents.smoothstep(12, 96, p.y)
                let side = SwiftalSharedComponents.smoothstep(-23, 24, p.x)
                let tint: Float = v.finish == UpdateModel.highlight ? 0.76 : 0.38
                light = (tint + 0.35 * key) * (0.59 + 0.41 * side) * (1 - 0.80 * t)
                let tangent = model.strandDirection(at: anchor)
                strand = tangent * (0.35 + 0.76 * random())
                size *= 0.61
                phase = 0.01 * p.y + 0.006 * p.x
                drift = 0.08 + 1.55 * t
                if v.finish == UpdateModel.curl {
                    strand = tangent * 1.36
                    light = (0.20 + 0.34 * key) * (0.59 + 0.41 * side)
                    size *= 0.72
                    drift = 0
                }
            case .hand:
                let palm = v.wristWeight
                light = 0.085 + 0.68 * key + 0.42 * palm
                size *= 0.66
                drift *= 0.37
            case .upperArm, .body:
                let clearance = SwiftalSharedComponents.smoothstep(4, 12, hypot(p.x, p.y - 52))
                // Sparse anchors can leave gaps in front of a rear-facing
                // triangle. Prevent light from shining through the fabric.
                let facing = SwiftalSharedComponents.smoothstep(-0.08, 0.10, n.z)
                // Retain sparse marks in the penumbra after the dissolve
                // removes the dark backing behind the foreground.
                let signal = 0.42 * sqrt(key) + 0.45 * key
                light = signal * facing * (v.part == .body ? clearance : 1)
                size *= 0.52 + 0.17 * key
                drift *= 0.30
            }
            let intensity = min(1, light * (0.54 + 0.62 * random()))
            guard intensity > 0.008 else { return nil }
            let color = SwiftalSharedComponents.lerpColor(shadow, crimson, min(1, 0.20 + 1.2 * key))
            return Grain(p: p, normal: n, part: v.part, left: p.x < 0, wristWeight: v.wristWeight,
                         ink: color, strand: strand,
                         size: size, light: intensity * v.fabricTransmission, phase: phase, drift: drift)
        }
    }()

    private static func elbow(_ side: Float) -> Point {
        side < 0 ? UpdateRig.elbow : UpdateRig.rightElbow
    }

    func draw(_ out: inout PrimitiveEmitter, in rect: Rect2D, pose: UpdatePose, rig: UpdateRig) {
        let scale = rect.width / 150
        let reveal = SwiftalSharedComponents.smoothstep(0.05, 0.76, pose.expansion)
        let reach: Float = packageVisible ? 1 : (reduceMotion || leaving) ? 0 :
            SwiftalSharedComponents.smoothstep(0.76, 0.92, density)
        let angle = (1 - reach) * 1.39 * reveal
        let cosine = cos(angle), sine = sin(angle)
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
            let x = p.x * perspective + spread * 9 * g.drift
            let y = (p.y - 52) * perspective + 52 + spread * 14 - (leaving ? 13 * g.drift : 0)
            let bottom: Float = pose.spread > 200 && reveal > 0 ? 187 : 99
            guard y > 1, y < bottom else { continue }
            let edge = 1 - SwiftalSharedComponents.smoothstep(80, bottom, y)
            let anchor = Point2D(x: rect.midX + scale * x, y: rect.y + scale * y)
            var color = g.ink
            if arm && packageVisible {
                let n = supporting ? rig.handNormal(g.normal, wristWeight: g.wristWeight) : g.normal
                color = UpdateRelief.reflectedColor(at: p, normal: n, wrist: g.wristWeight,
                                                    lightZ: 25 + 6 * pose.expansion, base: g.ink)
            }
            let opacity = min(1, density * 1.25 * g.light) * edge * (supporting ? 1 : reveal)
            let size = max(arm ? 0.46 : 0.6, scale * g.size * perspective * (arm ? 0.81 : 1))
            let span = g.strand * (scale * perspective * 0.5)
            let start = Point2D(x: anchor.x - span.x, y: anchor.y - span.y)
            let end = Point2D(x: anchor.x + span.x, y: anchor.y + span.y)
            out.line(from: start, to: end, color: color.opacity(opacity), width: size, glow: 0)
        }
    }

}

/// One projection and one package for the compact HUD, flight and panel.
struct UpdateArtwork: SwiftalView {
    let echo: UpdateEcho
    let pose: UpdatePose
    let size: Size2D
    let animated: Bool
    var gain: Float = 1
    var pulse: Double? = nil

    var intake: UpdateNotice? = nil
    var readout: Rect2D? = nil

    // HIS meshes write depth before Swiftal paints any translucent layers.
    // Keep the whole overlay closer than even the near edge of the tilted board.
    static func foregroundCamera(_ size: Size2D) -> Camera3D {
        var camera = Camera3D.standard2D(viewport: size)
        camera.orthographic = true
        camera.near = camera.distance * 0.9
        return camera
    }

    var body: some SwiftalView {
        ZStack(alignment: .topLeading) {
            UpdateRelief(echo: echo, pose: pose, size: size, animated: animated,
                         nativeScale: animated && !echo.reduceMotion && gain > 0 ? UpdateRelief.assemblyScale : 1)
            foreground
        }.frame(width: size.width, height: size.height)
    }

    private var foreground: some SwiftalView {
        Viewport3D(id: "update.foreground", camera: Self.foregroundCamera(size), depthBuffer: .off) {
            Surface3D(id: "update.artwork") {
                ZStack(alignment: .topLeading) {
                    Canvas(size: size) { f, out in
                        let local = pose.moved(x: f.x, y: f.y)
                        // Screen-space accents belong to the fully exposed pose.
                        // They must not reveal the rear planes ahead of the mesh.
                        if echo.ready && intake == nil && echo.transit == nil {
                            let moving = animated && !echo.reduceMotion
                            UpdateRelief.glints(&out, pose: local, moving: moving, magnified: moving && gain > 0)
                        }
                        if animated && gain > 0 {
                            echo.attract(&out, pose: local, size: size, pulse: pulse, gain: gain, intake: intake, readout: readout)
                        }
                    }
                    if echo.packageVisible && intake == nil {
                        UpdateCube(ready: echo.ready, animated: animated && !echo.reduceMotion, side: pose.side,
                                   projected: animated && !echo.reduceMotion && gain > 0 && echo.ready)
                            .padding(EdgeInsets(top: pose.focus.y - pose.side / 2, leading: pose.focus.x - pose.side / 2))
                    }
                }.frame(width: size.width, height: size.height)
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
    var assembling = false
    var versionLine: String?
    var status: UpdateNotice? = nil

    var body: some SwiftalView {
        let (action, hint) = L10n.withLocale(language.rawValue) {
            (L10n.text("update.installAction"), L10n.text("update.cubeHint"))
        }
        let slot = UpdateIntake.readout(size)
        let showStatus: Bool
        if case .departing(_, nil) = echo.transit { showStatus = status != nil }
        else { showStatus = false }
        return ZStack(alignment: .topLeading) {
            if showStatus, let status {
                UpdateStatus(notice: status, width: slot.width, language: language, perform: {})
                    .padding(EdgeInsets(top: slot.y, leading: slot.x))
            }
            UpdateArtwork(echo: echo, pose: pose, size: size, animated: animated,
                          gain: options.gutterEffects ? 1 : 0, pulse: pulse,
                          readout: showStatus ? slot : nil)
            if echo.packageVisible {
                let hit = Canvas { _, _ in }.frame(width: pose.side, height: pose.side)
                let inset = EdgeInsets(top: pose.focus.y - pose.side / 2, leading: pose.focus.x - pose.side / 2)
                if echo.ready && !moving && !assembling && echo.transit == nil {
                    hit.focusable(id: "update.install", action: install)
                        .cursor(.pointingHand)
                        .accessibility(identifier: "update.install", label: action,
                                       help: versionLine.map { $0 + " · " + hint } ?? hint, role: .button)
                        .padding(inset)
                }
            }
        }.frame(width: size.width, height: size.height)
    }
}

struct UpdateCube: SwiftalView {
    static let axis = SIMD3<Float>(0.34, 0.62, 0.78)
    static let rate = 0.20
    static let tilt = simd_quatf(angle: 0.42, axis: [1,0,0]) * simd_quatf(angle: -0.55, axis: [0,1,0])

    static func prism(_ pose: UpdatePose) -> ParticleAttraction.OrbitLight.Prism {
        let r = pose.side / 3 * UpdatePose.cubeRadius
        return .init(side: 2*r, axis: axis, orientation: tilt.vector, rate: rate, focalDistance: 9*r,
                     liftAbove: pose.expansion == 1 ? pose.spread / 150 * UpdateRelief.assemblyScale * 37 : nil)
    }

    let ready: Bool
    let animated: Bool
    let side: Float
    var projected = false

    var body: some SwiftalView {
        ZStack {
            if ready {
                Surface3D(id: "update.glow", transform: Transform3D(opacity: 0, interactive: false)) {
                    Canvas { f, out in
                        guard !projected else { return }
                        // A static edge preserves the affordance with Reduce Motion.
                        let d = side * 0.48
                        let ring = Rect2D(x: f.midX - d / 2, y: f.midY - d / 2, width: d, height: d)
                        out.circle(ring, fill: Ink.yellow.rgba, ringWidth: 1.25)
                        out.line(from: .init(x: f.midX, y: f.midY - 0.1), to: .init(x: f.midX, y: f.midY + 0.1),
                                 color: Ink.cyan.rgba.opacity(0.45), width: d * 0.23, glow: d * 0.43)
                        if animated {
                            out.effect(GPUEffectDescriptor(kind: .pulse, speed: 0.85),
                                       in: ring, color: Ink.cyan.rgba.opacity(0.20), cornerRadius: d / 2)
                        }
                    }.frame(width: side, height: side)
                }
            }
            Surface3D(id: "update.cube") {
                Canvas { frame, out in if !projected { draw(&out, in: frame) } }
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
        let divisions = min(14, max(6, Int(scale * 0.50)))
        let dot = max(side < 30 ? 0.64 : 0.78, scale * 0.037)
        // A narrow white core and a separate low-opacity envelope keep the
        // rear edges legible through the front face at an oblique angle.
        if ready {
            // A separate axis for the inner lattice preserves a rigid shell.
            // Its center remains visible even with motion and post effects off.
            out.spinningPoint(.zero, about: center, axis: Self.axis, rate: animated ? Self.rate : 0,
                              focalDistance: 9*r, color: ColorRGBA(hex: 0xf3ffff),
                              diameter: r * 0.32, glow: r * 0.46)
            Self.forEachPoint(divisions: 6) { p, _ in
                out.spinningPoint(p * (r * 0.54), about: center, axis: [-0.68, 0.43, 0.28],
                                  rate: animated ? -0.32 : 0, focalDistance: 9*r,
                                  color: ColorRGBA(hex: 0x22baff).opacity(0.59),
                                  diameter: dot * 0.48, glow: dot * 0.44)
            }
            Self.forEachPoint(divisions: divisions) { p, _ in
                out.spinningPoint(p * r, about: center, axis: Self.axis, rate: animated ? Self.rate : 0,
                                  focalDistance: 9 * r, color: UpdateRelief.blue.opacity(0.115),
                                  diameter: dot * 1.32, glow: dot * 2.0)
            }
        }
        Self.forEachPoint(divisions: divisions) { p, edge in
            let tone: UInt32 = edge == nil ? 0xf5ffff : edge == 1 ? 0x66bfff : 0xc5f9ff
            out.spinningPoint(p * r, about: center, axis: Self.axis, rate: animated ? Self.rate : 0,
                              focalDistance: 9 * r, color: ColorRGBA(hex: tone).opacity(ready ? 1 : 0.64),
                              diameter: dot * (edge == nil ? 1.62 : 0.96), glow: dot * (ready ? 0.66 : 0.32))
        }
    }

    static func forEachPoint(divisions: Int, emit: (SIMD3<Float>, Int?) -> Void) {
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
    // Send slanting fans out from the device, then finish the frame and
    // footer. On a shallow HUD the fans travel along the strip instead.
    static func writingLight(in viewport: Size2D) -> RasterRayField {
        let hud = viewport.width > viewport.height
        let interval = Float(ParticleAttraction.burstDuration)
        var light = RasterRayField(tilePixels: 4, firstArrival: 0.18 / interval,
                                   lastArrival: 2.62 / interval, flightDuration: 0.18 / interval,
                                   spread: hud ? 0.26 : 0.22, intensity: hud ? 0.94 : 0.76,
                                   tail: hud ? 0.90 : 0.76, seed: 0xCE11)
        light.front = hud ? [0.40, 0.65, 0.35, 0.60] : [0.26, 0.12, 0.86, 0.58]
        light.edges = hud ? [0, 6, 8, 10] : [1, 4, 7, 10]
        return light
    }

    static func arrival(at point: Point2D, viewport: Size2D, release: Double,
                        hudPose: UpdatePose? = nil) -> ParticleAttraction {
        var burst = ParticleAttraction(center: point, protectedRadius: 1, strength: 1, pulseStart: release)
        burst.playback = .burst
        let bounds = Rect2D(width: viewport.width, height: viewport.height)
        let pose = hudPose ?? UpdatePose.assembly(in: bounds)
        burst.prismTransition = UpdateRelief.transition(pose)
        burst.prismTransition?.rayField = writingLight(in: viewport)
        burst.orbitLight = .init(ambient: UpdateRelief.crimson, emission: UpdateRelief.blue)
        burst.orbitLight?.prism = UpdateCube.prism(pose)
        burst.timing.launch = 1.55
        return burst
    }
}
