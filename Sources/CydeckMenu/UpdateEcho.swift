import Foundation
import Swiftal

/// A sparse three-dimensional echo. No skin, facial features or portrait texture.
/// Geometry is sampled once. Progress brings points into register; the GPU
/// drifts them around their own anchors between changes of update state.
struct UpdateEcho {
    let density: Float
    let ready: Bool
    let leaving: Bool
    let reduceMotion: Bool

    init?(_ phase: UpdatePhase, reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        ready = phase == .ready
        leaving = phase == .installing
        switch phase {
        case .available, .offline: density = 0.26
        case .downloading(let percent): density = 0.26 + 0.56 * Float(min(100, max(0, percent))) / 100
        case .verifying: density = 0.9
        case .ready: density = 1
        case .installing: density = 0.45
        default: return nil
        }
    }

    private struct Grain {
        var anchor: SIMD2<Float>
        var parallax: SIMD2<Float>
        var size, light, drift, phase, rate: Float
        var cyan: Bool
    }

    private static let cloud: [Grain] = {
        var seed: UInt32 = 207
        func random() -> Float {
            seed = 1664525 &* seed &+ 1013904223
            return Float(seed >> 8) / 16777216
        }
        var grains: [Grain] = []
        func scatter(_ x: Float, _ y: Float, _ z: Float, _ light: Float, head: Bool = false) {
            let echo = random() < (x < 50 ? 0.18 : 0.09)
            let level = light * (0.44 + random() * 0.8)
            let noise = random()
            let haze = 0.62 + noise * noise * noise * 5.4
            let dx = (random() - 0.5) * haze - (echo ? 6.4 : 0)
            let dy = (random() - 0.5) * haze - (echo ? 3.2 : 0)
            let point = SIMD2(x + dx, y + dy)
            let tilt: SIMD2<Float> = head ? SIMD2(z * 0.24, -z * 0.29 - (x - 50) * 0.16) : .zero
            grains.append(Grain(anchor: point, parallax: tilt, size: 0.38 + 0.68 * random(),
                                light: min(1, level), drift: 0.2 + noise * noise * 1.65,
                                phase: random(), rate: GPUMotionClock.quantize(rate: (random() < 0.5 ? -1 : 1) * (0.13 + Double(random()) * 0.24)),
                                cyan: echo))
        }
        // Broken arcs along the crown and temple. Leave most of the face empty.
        for _ in 0..<540 {
            let a = random() * 2 * Float.pi
            let b = acos(1 - 2 * random())
            let x = cos(a) * sin(b), z = sin(a) * sin(b), y = cos(b)
            let rim = abs(x)
            let light = max(-y, rim - max(0, x) * 0.33)
            if light < 0.54 && random() > 0.07 { continue }
            scatter(50 + 13 * x * (1 - max(y, 0) * 0.3), 25 + 18.5 * y, 13 * z, light, head: true)
        }
        for _ in 0..<115 {
            let p = random()
            scatter(38 + 3 * p + 1.6 * sin(6 * p) + 2 * random(), 20 + 35 * p, 3, 0.83, head: true)
        }
        // A narrow neck, shoulder ridges and fragments of two arms.
        for _ in 0..<450 {
            let side: Float = random() < 0.5 ? -1 : 1
            let p = random(), d = random()
            let width = 7 + 24 * pow(p, 0.73)
            let y = 39 + 16 * sqrt(p) + 4 * pow(p, 6)
            scatter(50 + side * width, y + d * d * 8, 7 * d, 1 - 0.68 * d)
        }
        for _ in 0..<250 {
            let side: Float = random() < 0.5 ? -1 : 1
            let p = random(), outer = random() > 0.43
            let x = outer ? 30 + 5 * p : 21 - 6 * p
            scatter(50 + side * x, 57 + p * 38, 0, (1 - p) * 0.84)
        }
        // Fragments below the collar fade out before they form a solid surface.
        for _ in 0..<165 {
            let u = 2 * random() - 1, d = random()
            scatter(50 + 22 * u, 54 + 28 * d - 4 * abs(u), 0, (1 - d) * 0.68)
        }
        return grains
    }()

    func draw(_ out: inout PrimitiveEmitter, in rect: Rect2D, animated: Bool) {
        let scale = rect.width / 100
        let moving = animated && !reduceMotion
        let turn = reduceMotion ? 0.74 : density
        let red = ColorRGBA(hex: 0xff174d)
        let ice = ColorRGBA(hex: 0x56def9)
        let lift = leaving ? 1 - density : 0
        func point(_ x: Float, _ y: Float) -> Point2D {
            Point2D(x: rect.x + scale * x, y: rect.y + scale * y)
        }
        // Fine vertical trails vanish into the surrounding darkness.
        for i in 0..<18 {
            let x = Float((i * 17) % 35) + 32
            let y = Float((i * 29) % 27) + 9
            let color = i % 5 == 0 ? ice : red
            out.line(from: point(x, y), to: point(x, 76 + Float(i % 6) * 3),
                     color: color.opacity(0.085 * density), width: 0.36 * scale, glow: 0)
        }
        for g in Self.cloud {
            let spread = reduceMotion ? 0 : (1 - density) * (g.phase - 0.5)
            let loc = g.anchor + g.parallax * turn
            let x = loc.x + spread * 5 * g.drift
            let y = loc.y + spread * 14 - lift * 22 * g.drift
            guard y > 2, y < 98 else { continue }
            let anchor = point(x, y)
            let offset = moving ? g.drift * (1.44 - 0.68 * density) : 0
            let a = point(x + offset, y), b = point(x + offset, y + 0.12)
            let ink = g.cyan ? ice : g.light > 0.94 ? Ink.danger.rgba : red
            let opacity = density * g.light * (g.cyan ? 0.76 : 1)
            out.rotating(about: anchor, rate: moving ? g.rate : 0,
                         phase: moving ? g.phase : 0) { emitter in
                emitter.line(from: a, to: b, color: ink.opacity(opacity),
                             width: max(0.49, scale * g.size), glow: 0)
            }
        }
        if ready {
            // A single cluster of light leads up to the install control.
            for i in 0..<4 {
                let x = 54 + Float(i) * 1.25, y = 25 - Float(i) * 0.56
                out.line(from: point(x, y), to: point(x + 0.12, y), color: ice.opacity(0.83),
                         width: scale * (i == 2 ? 1.7 : 0.95), glow: scale * 1.4)
            }
        }
    }
}
