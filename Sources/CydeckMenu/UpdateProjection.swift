import Foundation
import Swiftal

extension UpdateEcho {
    // Fixed samples keep the same particles throughout a download. The GPU
    // supplies motion between progress events, including in a scrolled panel.
    private static let samples: [SIMD4<Float>] = {
        var seed: UInt32 = 329
        func next() -> Float {
            seed = 1664525 &* seed &+ 1013904223
            return Float(seed >> 8) / 16777216
        }
        return (0..<1024).map { _ in SIMD4(next(), next(), next(), next()) }
    }()

    private static let scarlet = ColorRGBA(hex: 0xff154d)
    private static let plasma = ColorRGBA(hex: 0x4ceafa)

    /// Draw in device coordinates. The caller's frame reserves only the
    /// interaction space. No masks, controls or new clipping at the board edge.
    func project(_ out: inout PrimitiveEmitter, pose: UpdatePose, animated: Bool) {
        let rig = UpdateRig(pose)
        let focus = pose.focus, width = pose.spread
        let opening = SwiftalSharedComponents.smoothstep(0.16, 0.9, pose.expansion)
        let s = width / 150
        let panel = width > 200
        let alpha = (leaving ? density * 0.5 : density) * opening
        let moving = animated && !reduceMotion
        let rate = moving ? GPUMotionClock.quantize(rate: 0.15) : 0
        func point(_ x: Float, _ y: Float) -> Point2D {
            Point2D(x: focus.x + x * s, y: focus.y + y * s)
        }
        func haze(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ color: ColorRGBA, _ blur: Float) {
            let origin = point(x - w / 2, y - h / 2)
            out.shadow(Rect2D(x: origin.x, y: origin.y, width: w * s, height: h * s),
                       cornerRadius: min(w, h) * s / 2, color: color, radius: blur * s, offsetY: 0)
        }
        // The sink retains bright pixels. Shade the circuitry directly beneath
        // the projection so it cannot survive alongside the waiting figure.
        if ready && moving && opening > 0 {
            haze(0, 1, 51, 101, Ink.ground.rgba.opacity(opening), 2)
        }
        if opening < 1 {
            if ready && moving {
                haze(-8, 8, 43, 31, Ink.ground.rgba.opacity(1 - opening), 1.5)
            }
            haze(0, 4, 34, 25, Ink.ground.rgba.opacity(0.94 * (1 - opening)), 3)
            // Keep the X-Ray circuitry from showing through the open palm.
            haze(-10, 15, 43, 12, Ink.ground.rgba.opacity(1 - opening), 2)
        }
        let top = point(-75, -Self.package.midY)
        let rect = Rect2D(x: top.x, y: top.y, width: width, height: s * 100)
        guard opening > 0 else {
            draw(&out, in: rect, animated: animated, pose: pose, rig: rig)
            return
        }
        let torso = rig.body([0, 52, 0])
        // Keep the silhouette legible without painting over the whole device.
        if panel {
            haze(torso.x, torso.y - 47, 60, 73, Ink.ground.rgba.opacity(0.88 * min(1, alpha + 0.24 * opening)), 8)
        }
        haze(torso.x - 7, torso.y - 87, 13, 22, Self.scarlet.opacity(alpha * 0.43), 6)
        haze(torso.x - 16, torso.y - 61, 10, 13, Self.scarlet.opacity(alpha * 0.32), 5)
        haze(torso.x + 16, torso.y - 60, 9, 6, Self.scarlet.opacity(alpha * 0.25), 4)
        if packageVisible {
            haze(0, 2, 12, 13, Self.plasma.opacity((ready ? 0.27 : 0.13) * opening), 6)
        }

        // The hips and legs dissolve into the data below the circuit board.
        // Only the brighter edge of each cross-section catches the red light.
        if panel {
            for q in Self.samples.prefix(550) {
                let t = q.y * q.y
                let y = 7 + t * 169
                let side: Float = q.x < 0.5 ? -1 : 1
                let hip = 14 + 4 * cos((y - 61) / 11)
                let thigh = max(0, 7 - (y - 67) * 0.075)
                let leg = 9 + thigh + (side > 0 ? 4 : -2) * sin(y / 20)
                let edge = y < 67 ? hip : leg
                let x = side * (edge - 8 * q.z * q.z) + 3 * sin(y / 25)
                let legPoint = rig.body([x, y + 52, 0])
                let p = point(legPoint.x, legPoint.y - 52)
                let light = (1 - t) * (0.16 + 0.60 * q.w) * alpha
                let ink = q.z < 0.78 ? Self.scarlet : Self.plasma
                let drift = moving ? s * (0.28 + 2.6 * t) : 0
                out.rotating(about: p, rate: rate, phase: q.z) { pen in
                    let a = Point2D(x: p.x + drift, y: p.y)
                    pen.line(from: a, to: Point2D(x: a.x, y: a.y + 0.1), color: ink.opacity(light),
                             width: 0.52 + q.x * 0.8, glow: q.w > 0.87 ? 1.2 : 0)
                }
            }
        }

        // Vertical light leaks, brightest by the temples, taper into long
        // discontinuous wisps. Leave the face and the package open.
        for q in Self.samples.suffix(panel ? 160 : 64) {
            let u = 2 * q.x - 1
            let x = (u < 0 ? -1 : 1) * (10 + 56 * u * u)
            let y = -53 + q.y * (panel ? 148 : 96)
            let length = (1 + 30 * q.z * q.z) * (panel ? 1 : 0.4)
            let intensity = alpha * (0.06 + 0.25 * q.w) * (1 - abs(u) * 0.7)
            let ink = q.w < 0.52 ? Self.plasma : Self.scarlet
            out.line(from: point(x, y), to: point(x, y + length), color: ink.opacity(intensity),
                     width: 0.45, glow: q.w > 0.94 ? 1.3 : 0)
        }
        draw(&out, in: rect, animated: animated, pose: pose, rig: rig)

        // Broken, tilted orbits dissolve into thin bands of cyan interference.
        // Their near sides pass in front of the arms and across adjacent cards.
        for q in Self.samples.prefix(panel ? 740 : 310) {
            let band = floor(q.z * 5)
            let angle = q.x * 2 * Float.pi
            let radius = (29 + band * 14 + 5 * q.y) * (panel ? 1.15 : 0.87)
            let x = radius * cos(angle)
            let depth = sin(angle)
            let y = 24 + 5.2 * band + depth * radius * 0.10 - x * 0.037 + 6 * q.w * q.w
            let p = point(x, y)
            let fade = (1 - 0.44 * abs(cos(angle))) * (depth > 0 ? 0.85 : 0.4)
            let light = alpha * fade * (0.28 + 0.68 * q.y)
            let ink = q.w > 0.93 ? Self.scarlet : Self.plasma
            let drift = moving ? (0.15 + q.w * 1.28) * s : 0
            out.rotating(about: p, rate: rate, phase: q.x) { pen in
                let a = Point2D(x: p.x + drift, y: p.y)
                pen.line(from: a, to: Point2D(x: a.x, y: a.y + 0.1), color: ink.opacity(light),
                         width: 0.45 + 0.78 * q.y, glow: q.y > 0.90 ? 1 : 0)
            }
        }
    }

    /// Feed the final composite back into the same point that owns the
    /// package. Swiftal resolves its live scroll and projection on the GPU clock.
    func attract(_ out: inout PrimitiveEmitter, pose: UpdatePose, pulse: Double? = nil, gain: Float = 1) {
        guard !reduceMotion, !leaving, density > 0.26 else { return }
        let strength: Float = ready ? 1 : 0.12 * SwiftalSharedComponents.smoothstep(0.26, 0.96, density)
        // In the HUD keep a tight sink around the package. A narrow strip
        // follows the arm separately so neither the rim nor the gauges stick.
        let radius = pose.spread * SwiftalSharedComponents.lerp(0.03, 0.12, pose.expansion)
        var flow = ParticleAttraction(center: pose.focus, protectedRadius: radius, strength: strength * gain,
                                      pulseStart: ready ? pulse : nil)
        // The palm and full panel share the same plane through a morph.
        flow.vortex = .init(inclination: 1.04, roll: -0.24, turns: 1.36)
        if ready {
            flow.focalDiameter = pose.cubeDiameter
            if case .departing(let commit, let release) = transit {
                flow.playback = .orbit(commit: commit, release: release)
            } else {
                flow.playback = .orbit(commit: nil, release: nil)
            }
        }
        if pose.expansion < 1 {
            flow.protectedSegment = SIMD4(-0.155, 0.12, 0.034, 0.073) * (pose.spread * (1 - pose.expansion))
        }
        out.attractParticles(flow)
    }
}
