import Foundation
import simd

/// The bundled GLB is also the source for inspection renders. Only the fixed
/// single-mesh layout produced by scripts/build-alt-model.py is accepted.
struct UpdateModel: Sendable {
    enum Part: UInt8, Sendable { case body, hair, outline, upperArm, hand }

    // Finish indices authored alongside the GLB material palette.
    static let highlight: UInt8 = 5
    static let piping: UInt8 = 6
    static let curl: UInt8 = 8

    struct Vertex: Sendable {
        let p, normal: SIMD3<Float>
        let color: SIMD4<UInt8>
        let part: Part
        let wristWeight: Float
        let fingertip, finish: UInt8

        // The dark fabric recedes below the hands. Keep the bare palms,
        // face and hair independent of the falloff along the suit.
        var fabricTransmission: Float {
            switch part {
            case .body, .upperArm, .hand:
                let depth = SwiftalSharedComponents.smoothstep(40, 107, p.y)
                let cloth = 0.90 - 0.45 * depth
                return cloth + (1 - cloth) * wristWeight
            case .hair, .outline: return 1
            }
        }
    }

    // Model space is Y-down and +Z faces the viewer. Only planes turned
    // toward the rear-right source receive direct light. The soft shadow
    // on the front is diffuse spill from the same side.
    static let lightDirection = simd_normalize(SIMD3<Float>(0.74, -0.31, -0.60))

    static func diffuse(at p: SIMD3<Float>, normal n: SIMD3<Float>) -> Float {
        let incidence = simd_dot(n, lightDirection)
        let side = SwiftalSharedComponents.smoothstep(-20, 19, p.x)
        let direct = max(0, incidence)
        let spill = 0.018 + side * (0.08 + 0.42 * max(0, n.x))
        return min(1, spill + direct * (0.32 + 0.68 * side))
    }

    let vertices: [Vertex]
    let indices: [UInt32]

    /// Each grain is bound to one triangle, so pose changes and the
    /// receiving process can reuse the exact same points on the sculpture.
    struct Anchor: Sendable {
        let triangle: Int
        let u, v: Float
    }

    let anchors: [Anchor]

    /// The longest projected edge follows each narrow ribbon. Short
    /// highlights break up the locks without a second strand simulation.
    func strandDirection(at anchor: Anchor) -> SIMD2<Float> {
        let i = anchor.triangle * 3
        let a = vertices[Int(indices[i])].p
        let b = vertices[Int(indices[i + 1])].p
        let c = vertices[Int(indices[i + 2])].p
        var d = b-a
        if simd_length_squared(c-a) > simd_length_squared(d) { d = c-a }
        if simd_length_squared(c-b) > simd_length_squared(d) { d = c-b }
        return SIMD2(d.x, d.y) / max(0.001, simd_length(d))
    }

    func surface(at anchor: Anchor) -> Vertex {
        let i = anchor.triangle * 3
        let a = vertices[Int(indices[i])]
        let b = vertices[Int(indices[i + 1])]
        let c = vertices[Int(indices[i + 2])]
        let u = anchor.u, v = anchor.v, w = 1 - u - v
        let position = a.p*w + b.p*u + c.p*v
        let normal = a.normal*w + b.normal*u + c.normal*v
        let weight = a.wristWeight*w + b.wristWeight*u + c.wristWeight*v
        return Vertex(p: position, normal: normal, color: a.color, part: a.part,
                      wristWeight: weight, fingertip: 0, finish: a.finish)
    }

    static var url: URL? { Bundle.module.url(forResource: "Alt", withExtension: "glb") }

    static func load() -> Self? {
        guard let url, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return Self(data: data)
    }

    private struct Header: Decodable {
        struct Asset: Decodable { let generator: String }
        struct View: Decodable { let byteOffset, byteLength: Int }
        struct Extras: Decodable { let cydeckSamples: Int }
        let extras: Extras
        let asset: Asset
        let bufferViews: [View]
    }

    init?(data: Data) {
        guard data.count >= 28 else { return nil }
        func word(_ offset: Int) -> Int {
            Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian })
        }
        let json = word(12)
        guard word(0) == 0x46546c67, word(4) == 2, word(8) == data.count,
              word(16) == 0x4e4f534a, json <= data.count - 28,
              word(20 + json) == data.count - 28 - json, word(24 + json) == 0x004e4942,
              let header = try? JSONDecoder().decode(Header.self, from: data.dropFirst(20).prefix(json)),
              header.asset.generator == "Cydeck Alt 1", header.bufferViews.count == 6,
              header.extras.cydeckSamples == 5 else { return nil }
        let views = header.bufferViews
        let start = 28 + json
        let n = views[0].byteLength / 12
        guard n > 0, n <= 1_000_000,
              views[5].byteLength > 0, views[5].byteLength % 8 == 0, views[4].byteLength > 0, views[4].byteLength % 12 == 0,
              views.prefix(4).map(\.byteLength) == [12*n, 12*n, 4*n, 4*n],
              views.allSatisfy({ $0.byteOffset >= 0 && $0.byteLength <= data.count - start - $0.byteOffset })
        else { return nil }
        let decoded: [Vertex]? = data.withUnsafeBytes { bytes in
            func vector(_ k: Int, _ i: Int) -> SIMD3<Float> {
                let offset = start + views[k].byteOffset + i * 12
                let xy = bytes.loadUnaligned(fromByteOffset: offset, as: SIMD2<Float>.self)
                return SIMD3(xy, bytes.loadUnaligned(fromByteOffset: offset + 8, as: Float.self))
            }
            func rgba(_ k: Int, _ i: Int) -> SIMD4<UInt8> {
                bytes.loadUnaligned(fromByteOffset: start + views[k].byteOffset + 4*i, as: SIMD4<UInt8>.self)
            }
            var result = [Vertex]()
            result.reserveCapacity(n)
            for i in 0..<n {
                let pose = rgba(3, i)
                let p = vector(0, i) * [100, -100, 100] + [0, 186.3, 0]
                let normal = vector(1, i) * [1, -1, 1]
                guard let part = Part(rawValue: pose.x), simd_length_squared(p) < 256*256,
                      simd_length_squared(normal) < 1.01 else { return nil }
                result.append(Vertex(p: p, normal: normal, color: rgba(2, i), part: part,
                                     wristWeight: Float(pose.y) / 255, fingertip: pose.z, finish: pose.w))
            }
            return result
        }
        guard let decoded else { return nil }
        let indices = data.withUnsafeBytes { bytes in
            (0..<views[4].byteLength / 4).map { i in
                bytes.loadUnaligned(fromByteOffset: start + views[4].byteOffset + 4*i, as: UInt32.self)
            }
        }
        guard indices.allSatisfy({ $0 < n }) else { return nil }
        let anchors: [Anchor] = data.withUnsafeBytes { bytes in
            let first = start + views[5].byteOffset
            return stride(from: first, to: first + views[5].byteLength, by: 8).map { offset in
                let triangle = bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                let uv = bytes.loadUnaligned(fromByteOffset: offset + 4, as: SIMD2<UInt16>.self)
                return Anchor(triangle: Int(triangle), u: Float(uv.x) / 65535, v: Float(uv.y) / 65535)
            }
        }
        guard anchors.allSatisfy({ $0.triangle < indices.count / 3 && $0.u + $0.v <= 1 }) else { return nil }
        self.anchors = anchors
        vertices = decoded
        self.indices = indices
    }
}
