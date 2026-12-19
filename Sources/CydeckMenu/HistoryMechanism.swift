import Foundation
import Swiftal
import simd

/// The cut edges are real facets. The two warm windows reflected in the
/// machined rings are baked into vertex colors for Swiftal 0.22.
enum HistoryMechanism {
    static let brass = RGB(hex: 0xD4A052).rgba
    static let bronze = RGB(hex: 0x805024).rgba
    static let ivory = RGB(hex: 0xFFE9AE).rgba
    static let enamel = RGB(hex: 0x102E30).rgba

    static func wheel(center: Point2D, radius: Float, teeth: Int) -> Mesh3D {
        var mesh = Mesh3D()
        let land = HistoryTooth.profile(teeth)
        let count = teeth * land.count
        for i in 0...count {
            let point = land[i % land.count]
            let angle = Float(i/land.count)*2*Float.pi/Float(teeth) + point.x
            let x = cos(angle), y = sin(angle)
            let relief = point.y/(Float(teeth)+HistoryTooth.tip)
            let shine = pow(abs(cos(angle - 0.47)), 7)
            let metal = RGB(hex: 0xA86A2A).toward(RGB(hex: 0xFFE6A5), by: Double(shine)).rgba
            let edge = RGB(hex: 0xFFE2A2).toward(RGB(hex: 0x966024), by: Double(shine)).rgba
            let base = UInt32(mesh.vertices.count)
            func vertex(_ ratio: Float, _ z: Float, _ color: ColorRGBA) {
                let p = SIMD3(center.x + x * radius * ratio, center.y + y * radius * ratio, z)
                var v = Vertex3D(position: p, normal: SIMD3(0,0,1), color: color)
                v.isUnlit = true
                mesh.vertices.append(v)
            }
            vertex(0.62, -4, bronze)
            vertex(0.62, 0, edge)
            vertex(0.67, 1, metal)
            vertex(0.70, 1, metal)
            vertex(0.73, 0, bronze)
            vertex(0.76, 1, edge)
            vertex(relief - 0.035, 1, metal)
            vertex(relief, 0, edge)
            vertex(relief, -5, bronze)
            if i > 0 {
                for j in UInt32(0)..<8 {
                    let b = base + j, a = b - 9
                    mesh.indices += [a, b, b + 1, a, b + 1, a + 1]
                }
            }
        }
        return mesh
    }

    static func cartridge(_ center: Point2D, _ r: Float) -> Mesh3D {
        var mesh = Mesh3D()
        let box = Rect2D(x: center.x - r, y: center.y - r, width: 2*r, height: 2*r)
        mesh.block(box, cut: r * 0.6, bottom: -11, top: -5, face: bronze, wall: enamel, rim: brass)
        let plate = Rect2D(x: box.x + 2, y: box.y + 2, width: box.width - 4, height: box.height - 4)
        mesh.block(plate, cut: r * 0.57, bottom: -5, top: -0.4, face: enamel, wall: bronze, rim: ivory)
        for i in mesh.vertices.indices { mesh.vertices[i].isUnlit = true }
        return mesh
    }
}
