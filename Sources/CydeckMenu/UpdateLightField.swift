import Swiftal
import simd

/// Points are in the relief's coordinate system, with the emitter at zero.
/// The glyph material cuts the ribbons into the same marks as the sculpture.
/// Only the glints, which sit in front of the surface, need a separate band.
struct UpdateLightField {
    typealias Point = SIMD3<Float>
    private struct Glint {
        let point: SIMD2<Float>
        let color: ColorRGBA
        let diameter, phase, rate: Float
        let travel: SIMD2<Float>
        let bloom: Float
    }
    private var glints: [Glint] = []
    private var seed: UInt32 = 0x1a2bc9

    /// The ridges run across the planes lit by the upper-left source.
    /// Cool shadow openings and the facial shell contribute no scattering.
    static func tint(_ vertex: inout Vertex3D, hair: Bool) {
        let p = vertex.position
        guard p.y < -5 else { return }
        let x = p.x
        let d: SIMD2<Float>
        if hair {
            let arc = p.y + 44 - 0.065*x*x
            d = [(x+2)/9, arc/4.0]
        } else if x < 0 {
            let u = x + 14
            d = [u/8, (p.y + 11.1 + 0.52*u - 0.045*u*u)/5.8]
        } else {
            d = [(x-15)/6, (p.y + 10.9 - 0.36*(x-15))/3.9]
        }
        let weight = 1 - SwiftalSharedComponents.smoothstep(0.04, 1.25, simd_length_squared(d))
        let hot = weight * (0.72 + 0.28 * abs(vertex.normal.y))
        vertex.emissive = min(1, vertex.emissive + hot * (hair ? 0.30 : x < 0 ? 0.70 : 0.65))
        vertex.color.w = max(vertex.color.w, hot)
        vertex.color.y += hot*hot * 0.49
        vertex.color.z += hot * 0.53
    }

    private struct Halo {
        let point: SIMD2<Float>
        let intensity: Float
        var radius: Float = 2.42
    }
    private var halos: [Halo] = []
    private let rim: [Halo]

    // Find the outer illuminated silhouette after projection. The nearest
    // gaps in the face and chest must not become additional light sources.
    private static func contour(_ mesh: Mesh3D, compact: Bool) -> [Halo] {
        var left = [Int: Halo](), right = [Int: Halo](), top = [Int: Halo]()
        let spacing: Float = 0.92
        for v in mesh.vertices where v.color.w > 0.015 && v.normal.z > 0 {
            let p = SIMD2(v.position.x, v.position.y)
            let x = Int(floor(p.x / spacing)), y = Int(floor(p.y / spacing))
            let light = Halo(point: p, intensity: sqrt(v.emissive) * (0.72 + 0.28 * v.color.w))
            if p.x < (left[y]?.point.x ?? .infinity) { left[y] = light }
            if p.x > (right[y]?.point.x ?? -.infinity) { right[y] = light }
            if p.y < (top[x]?.point.y ?? .infinity) { top[x] = light }
        }
        var edge = [Halo]()
        var used = Set<SIMD2<Int>>()
        for band in [top, left, right] {
            for key in band.keys.sorted() {
                guard var h = band[key] else { continue }
                let p = h.point
                let cell = SIMD2(Int(floor(p.x / spacing)), Int(floor(p.y / spacing)))
                guard used.insert(cell).inserted else { continue }
                if compact {
                    h = Halo(point: p, intensity: h.intensity * 0.61, radius: 2.25)
                } else {
                    // Limit the footprint to the distance from the open
                    // shadow between the temples and the collar.
                    let delta = simd_abs(p - SIMD2<Float>(3.5, -22)) - SIMD2<Float>(7, 13.5)
                    let clearance = simd_length(simd_max(delta, .zero))
                    guard clearance > 1, abs(p.x) > 6 || p.y < -35 else { continue }
                    h.radius = min(4.25 + 1.55 * h.intensity, clearance - 0.3)
                }
                edge.append(h)
            }
        }
        return edge
    }

    // Sample the exposed crests once, before adding the background ribbons.
    // One source per cell keeps dense hair tessellation from dominating.
    private mutating func collectLight(_ mesh: Mesh3D) {
        var bins: [SIMD2<Int>: Int] = [:]
        for v in mesh.vertices where v.color.w > 0.60 && v.normal.z > 0.04 {
            let p = SIMD2(v.position.x, v.position.y)
            if p.y > -40 && p.y < -5 && abs(p.x-3.5) < 10 { continue }
            if p.y > 4 && abs(p.x) < 4 { continue }
            let cell = SIMD2(Int(floor(p.x/1.55)), Int(floor(p.y/1.55)))
            let h = Halo(point: p, intensity: v.color.w * v.emissive)
            if let i = bins[cell] {
                if halos[i].intensity < h.intensity { halos[i] = h }
            } else {
                bins[cell] = halos.count
                halos.append(h)
            }
        }
    }

    private mutating func sample() -> Float {
        seed = seed &* 1664525 &+ 1013904223
        return Float(seed >> 8) / 16777216
    }

    init(addingTo mesh: inout Mesh3D, fingertips: [Point], compact: Bool = false) {
        rim = Self.contour(mesh, compact: compact)
        guard !compact else { return }
        // The far sheet passes behind the arms. The nearest broken rows
        // follow the last visible flakes at the waist, in front of the body.
        collectLight(mesh)
        background(&mesh)
        locks(&mesh)
        inlays(at: fingertips)
    }

    private mutating func background(_ mesh: inout Mesh3D) {
        // Bend the rows where the projected trunk meets z=0. Sample both
        // ends on the same sheet, easing to flat outside the waist.
        func wake(_ x: Float) -> Float {
            let r = abs(x - 1.5)
            let envelope = 1 - SwiftalSharedComponents.smoothstep(7, 21, r)
            return envelope * (1.35 * cos(r * 0.31) + 0.24 * sin(x * 0.55))
        }
        for _ in 0..<165 {
            let side: Float = sample() < 0.55 ? -1 : 1
            let x = side * (17 + sample() * 22)
            let y = -25 + sample() * 46
            let length = 3 + 20 * sample()
            let color: UInt32 = sample() < 0.7 ? 0x195470 : 0x328aab
            ribbon(&mesh, [x, y, -18], [x, y+length, -18], width: 0.12 + 0.6 * sample(),
                   tint: color, density: 0.06 + sample() * 0.22)
        }
        for layer in 0..<3 {
            let front = layer == 2
            let z: Float = layer == 1 ? -16 : 0
            let bend: Float = [1, 0.62, 0.24][layer]
            let height: Float = [8.8, 19.4, 27.8][layer]
            for _ in 0..<(front ? 142 : 72) {
                let x = sample() * 76 - 38
                let offset = height + (sample() - 0.5) * (sample() * 7 + 0.5)
                let y = offset + bend * wake(x)
                let tip = min(x + 1 + sample() * 9, 39)
                let tint: UInt32 = front ? 0x439ab6 : 0x256687
                ribbon(&mesh, [x, y, z], [tip, offset + bend * wake(tip), z], width: 0.1 + sample() * 0.28,
                       tint: tint, density: 0.11 + 0.47 * sample())
                if front || abs(x) > 29 {
                    spark(x, y, color: 0x87c8da, diameter: 0.66, rate: 0.13, travel: [0.4, 0])
                }
            }
        }
    }

    private mutating func locks(_ mesh: inout Mesh3D) {
        // The long lock drops behind the left arm, then turns back toward
        // the viewer. Two displaced tips catch different halves of the light.
        for i in 0..<7 {
            let f = Float(i) / 6
            let a = Point(-10, -21, -3)
            let b = Point(-20 - f*4, -11, -6)
            let c = Point(-17 - f*7, 2, -11)
            let d = Point(-29 - f*3, 8+f*6, 0)
            let e = Point(-23, 19+f*2, -4)
            let tone: UInt32 = i == 5 ? 0x438cae : (i == 1 ? 0xff4875 : 0xb61448)
            curl(&mesh, a, b, c, d, tint: tone, width: i == 1 ? 0.35 : 0.15)
            curl(&mesh, d, d+(d-c)*0.78, [-31, 27, 6], e, tint: tone, width: 0.15)
        }
        for i in 0..<4 {
            let x = Float(i)*1.6
            curl(&mesh, [14, -9, -8], [35+x, -10, -5], [19+x, 18, -6], [33, 17+x, 0],
                 tint: i == 1 ? 0xd82554 : 0x946086, width: 0.16)
        }

        // A high part, a falling lock and a few lifted fibres. Leave the
        // face, including its darkest side, completely free of reflections.
        // The crest peaks at Z 7.04 in the projected pose. Keep the
        // highlights just against it, safely behind the advancing wrists.
        let crest: Float = 7.2
        let firstLock = mesh.vertices.count
        for i in 0..<9 {
            let f = Float(i) / 8
            let end = Point(-10 - 2.8*f, -28 + 3*f, crest)
            let tone: UInt32 = i % 3 == 1 ? 0xff88ad : 0xf72c65
            curl(&mesh, [5, -40, crest], [1, -47+5*f, crest], [-10-4*f, -41+6*f, crest], end,
                 tint: tone, width: 0.20 + 0.17 * sample())
            curl(&mesh, end, [-11, -23, crest], [-17, -19+f*7, -4], [-17, -9, -7],
                 tint: tone, width: 0.19)
        }
        // Pad the stationary field before assigning the accent vertices.
        mesh.approachOffsets.append(contentsOf: repeatElement(ApproachOffsets(primary: .zero),
                                                              count: firstLock - mesh.approachOffsets.count))
        for vertex in mesh.vertices[firstLock...] {
            let p = vertex.position
            let weight = SwiftalSharedComponents.smoothstep(10, 26, -p.y)
            let start = p + (UpdateOffering.drawnBack(p) - p) * weight
            mesh.approachOffsets.append(UpdateRelief.crownApproach(from: start, to: p, weight: weight))
        }
        for _ in 0..<36 {
            let x = sample()*14 - 9
            let y = -41 - sample()*sample()*14
            ribbon(&mesh, [x, -39, -7], [x+1.6*sample(), y, -7], width: 0.08 + sample()*0.25,
                   tint: 0xc22c5b, density: 0.12 * sample())
        }
        // Narrow red traces recede into the plane behind the bent arm.
        // They share the depth of the field so they cannot tint the hand.
        for side: Float in [-1, 1] {
            for i in 0..<8 {
                let f = Float(i) / 8
                let x = side * (8 + f * 4)
                let y = 9 + 1.3 * f
                curl(&mesh, [x, y, -0.4], [x + side*6, y + 1, -4],
                     [x + side*7, y + 8, -7], [x + side*(12 + f*3), y + 8, -12],
                     tint: i == 1 ? 0xbc1746 : 0x781334, width: 0.09)
            }
        }
    }

    private mutating func inlays(at fingertips: [Point]) {
        // Gleams follow the thumbs and index fingers beneath the cube.
        for p in fingertips {
            for i in 0..<7 {
                spark(p.x+sample()-0.5, p.y+sample()*0.5, color: i == 0 ? 0xeaffff : 0x99c2ff,
                      diameter: 0.56 + sample()*0.46, rate: 0.36, travel: [0, 0.08], bloom: i == 0 ? 0.9 : 0)
            }
        }
        crystal(at: [-31, 6], rate: 1/18, phase: 0.18)
        crystal(at: [29, 18], rate: 1/23, phase: 0.77)
        // Bright knots mark the part and the two distinct shoulder planes.
        knot(at: [-2.8, -43.0], tangent: [0.81, -0.59], extent: 4.7, rate: 0.16)
        knot(at: [-14, -11.1], tangent: [0.89, -0.46], extent: 4.7, rate: 0.112)
        knot(at: [15.7, -10.7], tangent: [0.94, 0.34], extent: 2.7, rate: 0.087)
        // A narrow double image along the outside of the lock. Its red
        // and blue points stay anchored and fade at slightly different times.
        for i in 0..<95 {
            let t = sample()
            let x = -8.3 - 5.6 * t - 2.3 * sin(3.14*t)
            let y = -39 + 21 * t
            let phase = 0.38*t + 0.07*sample()
            spark(x, y, color: 0xf93667, diameter: 0.69, rate: 1/38, travel: .zero, phase: phase)
            if i.isMultiple(of: 3) {
                spark(x-0.26, y, color: 0x468cbd, diameter: 0.48, rate: 1/38,
                      travel: .zero, phase: phase + 0.045)
            }
        }
    }

    private func ribbon(_ mesh: inout Mesh3D, _ a: Point, _ b: Point,
                        width: Float, tint: UInt32, density: Float) {
        let delta = b - a
        let normal = Point(-delta.y, delta.x, 0)
        let edge = normal * (0.5 * width / max(0.001, simd_length(normal)))
        let start = UInt32(mesh.vertices.count)
        for p in [a-edge, a+edge, b-edge, b+edge] {
            var vertex = Vertex3D(position: p, normal: [0, 0, 1], color: ColorRGBA(hex: tint),
                                  emissive: max(0.001, density))
            vertex.color.w = 0
            vertex.isUnlit = true
            vertex.receivesPrismLight = false
            mesh.vertices.append(vertex)
        }
        mesh.indices.append(contentsOf: [start, start+1, start+2, start+2, start+1, start+3])
    }

    private mutating func curl(_ mesh: inout Mesh3D, _ a: Point, _ b: Point, _ c: Point, _ d: Point,
                               tint: UInt32, width: Float) {
        var previous = a
        for i in 1...32 {
            let t = Float(i) / 32, s = 1 - t
            let point = (a * (s*s*s) + b * (3*t*s*s)) + (c * (3*t*t*s) + d * (t*t*t))
            if sample() > 0.14 {
                ribbon(&mesh, previous, point, width: width, tint: tint, density: 0.36 + 0.56 * sample())
            }
            previous = point
        }
    }

    private mutating func spark(_ x: Float, _ y: Float, color: UInt32, diameter: Float,
                                rate: Float, travel: SIMD2<Float>, phase: Float? = nil, bloom: Float = 0) {
        let alpha = 0.38 + sample()*0.58
        let offset = phase ?? sample()
        glints.append(Glint(point: [x, y], color: ColorRGBA(hex: color, alpha: alpha),
                             diameter: diameter, phase: offset, rate: rate, travel: travel, bloom: bloom))
    }

    // The points coincide with a small lattice once per cycle. Their
    // individual travel vectors break it apart as they leave the midpoint.
    private mutating func crystal(at p: SIMD2<Float>, rate: Float, phase: Float) {
        for y in -3...3 {
            let radius = 3 - abs(y)
            for x in -radius...radius {
                let ray = SIMD2<Float>(sample()-0.5, sample()-0.5)
                spark(p.x + Float(x)*0.54, p.y + Float(y)*0.52, color: 0x97dfff,
                      diameter: 0.74, rate: rate, travel: ray*10, phase: phase)
            }
        }
    }

    private mutating func knot(at center: SIMD2<Float>, tangent: SIMD2<Float>, extent: Float, rate: Float) {
        let across = SIMD2(-tangent.y, tangent.x)
        for i in 0..<(center.y < -30 ? 145 : 52) {
            let t = (sample() - sample()) * extent
            let p = center + tangent*t + across*((sample() - sample()) * 1.3)
            spark(p.x, p.y, color: i % 5 == 0 ? 0xffd5de : 0xff6199,
                  diameter: 0.48 + sample()*0.54, rate: rate, travel: .zero, bloom: i % 11 == 0 ? 1.7 : 0)
        }
    }

    func draw(_ out: inout PrimitiveEmitter, center: Point2D, scale: Float, moving: Bool) {
        // Two concentric, soft radial falloffs. Both reach zero at their
        // stated radius, keeping long tails away from the face and glass.
        for h in rim {
            let dot = Rect2D(x: center.x + h.point.x * scale - 0.25,
                             y: center.y + h.point.y * scale - 0.25, width: 0.5, height: 0.5)
            let strength = h.intensity
            let radius = scale * h.radius
            out.shadow(dot, shape: .circle, color: ColorRGBA(hex: 0xff063d, alpha: 0.29 * strength),
                       radius: radius, offsetY: 0)
            out.shadow(dot, shape: .circle, color: ColorRGBA(hex: 0xff3962, alpha: 0.46 * strength),
                       radius: radius * 0.48, offsetY: 0)
        }
        for h in halos {
            let p = Point2D(x: center.x + h.point.x*scale, y: center.y + h.point.y*scale)
            let tint = ColorRGBA(hex: 0xff134b, alpha: 0.24 * h.intensity)
            out.line(from: p, to: p, color: tint, width: 0.35, glow: scale * h.radius)
        }
        // Fixed pin lights belong to the released pose. During travel the
        // cyan reflection is carried only by the moving vertices.
        for g in glints {
            let p = Point2D(x: center.x + g.point.x * scale, y: center.y + g.point.y * scale)
            if g.bloom > 0 {
                out.line(from: p, to: p, color: g.color.opacity(0.32), width: 0.48,
                         glow: g.bloom * min(1, scale / 4))
            }
            out.flowPoint(at: p, travel: g.travel * scale, rate: moving ? g.rate : 0, phase: g.phase,
                          color: g.color, diameter: g.diameter * min(1, max(0.64, scale/4)))
        }
    }
}
