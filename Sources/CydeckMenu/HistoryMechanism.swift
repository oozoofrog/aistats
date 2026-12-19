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

    static func cartridge(_ center: Point2D, _ r: Float, contrast: Bool = false) -> Mesh3D {
        var mesh = Mesh3D()
        let box = Rect2D(x: center.x - r, y: center.y - r, width: 2*r, height: 2*r)
        mesh.block(box, cut: r * 0.6, bottom: -11, top: -5, face: bronze, wall: enamel, rim: brass)
        let plate = Rect2D(x: box.x + 2, y: box.y + 2, width: box.width - 4, height: box.height - 4)
        mesh.block(plate, cut: r * 0.57, bottom: -5, top: -0.4, face: enamel, wall: bronze, rim: ivory)
        // Four corner verification bolt notches (`45° / 135° / 225° / 315°`) where the 4 linkage pawls seat.
        let notchR = r * 0.86
        let notchSize = max(3.2, r * 0.16)
        for sx: Float in [-1, 1] {
            for sy: Float in [-1, 1] {
                let nx = center.x + sx * notchR * 0.707
                let ny = center.y + sy * notchR * 0.707
                let nbox = Rect2D(x: nx - notchSize * 0.5, y: ny - notchSize * 0.5, width: notchSize, height: notchSize)
                mesh.block(nbox, cut: notchSize * 0.25, bottom: -6, top: -1.2,
                           face: brass, wall: bronze, rim: ivory)
            }
        }
        // Real directional Metal lighting on the beveled cartridge solid (`Increase Contrast` raises emissive floor).
        let metalEmissive: Float = contrast ? 0.56 : 0.24
        for i in mesh.vertices.indices {
            mesh.vertices[i].isUnlit = false
            mesh.vertices[i].emissive = metalEmissive
        }
        return mesh
    }

    /// Four bronze Z-lift lead-screw guide posts and central collar mounted under the cartridge.
    static func liftPosts(_ center: Point2D, radius r: Float, contrast: Bool = false) -> Mesh3D {
        var mesh = Mesh3D()
        let metalEmissive: Float = contrast ? 0.56 : 0.22
        let postR = r * 0.42
        let pw = max(2.2, r * 0.09)
        for angle: Float in [0, .pi * 0.5, .pi, .pi * 1.5] {
            let px = center.x + cos(angle) * postR
            let py = center.y + sin(angle) * postR
            let rect = Rect2D(x: px - pw * 0.5, y: py - pw * 0.5, width: pw, height: pw)
            mesh.block(rect, cut: pw * 0.25, bottom: -26, top: -10,
                       face: brass, wall: bronze, rim: ivory)
        }
        for i in mesh.vertices.indices {
            mesh.vertices[i].isUnlit = false
            mesh.vertices[i].emissive = metalEmissive
        }
        return mesh
    }

    /// Emergency brake ratchet pawl + ruby pivot mounted at the 2-o'clock rim of the central 36T gear.
    static func brakePawl(at pivot: Point2D, radius r: Float, engaged: Bool, contrast: Bool = false) -> Mesh3D {
        var mesh = Mesh3D()
        let armLen = max(14, r * 0.48)
        let armW = max(4.2, r * 0.13)
        let arm = Rect2D(x: pivot.x - armLen * 0.82, y: pivot.y - armW * 0.5, width: armLen, height: armW)
        mesh.block(arm, cut: 1.0, bottom: -1.5, top: 2.2,
                   face: engaged ? HistorySheet.cursor : brass,
                   wall: HistoryChassis.iron,
                   rim: ivory)
        let tooth = Rect2D(x: pivot.x - armLen * 0.94, y: pivot.y - armW * 0.35, width: armW * 1.1, height: armW * 1.15)
        mesh.block(tooth, cut: 0.7, bottom: -1.0, top: 2.8,
                   face: HistorySheet.cursor, wall: bronze, rim: ivory)
        let hub = Rect2D(x: pivot.x - 2.6, y: pivot.y - 2.6, width: 5.2, height: 5.2)
        mesh.block(hub, cut: 1.2, bottom: 0, top: 3.4,
                   face: engaged ? ivory : HistoryChassis.copper, wall: bronze, rim: ivory)
        let metalEmissive: Float = contrast ? 0.56 : 0.24
        for i in mesh.vertices.indices {
            mesh.vertices[i].isUnlit = false
            mesh.vertices[i].emissive = metalEmissive
        }
        return mesh
    }

    /// Machined quadrant brass guide rails + parking dock stops behind the 9 chip dies during Update Service Bay.
    static func serviceBayRails(center: Point2D, boardSize: Size2D, radius r: Float, compact: Bool, contrast: Bool = false) -> Mesh3D {
        var mesh = Mesh3D()
        let w = boardSize.width, h = boardSize.height
        let halfW = w * 0.5 - (compact ? 10 : 14)
        let halfH = h * 0.5 - (compact ? 10 : 14)
        let railThick: Float = compact ? 3.0 : 3.8
        let collar = Rect2D(x: center.x - r * 1.08, y: center.y - r * 1.08, width: r * 2.16, height: r * 2.16)
        mesh.block(collar, cut: r * 0.36, bottom: -22, top: -18,
                   face: HistoryChassis.iron, wall: bronze, rim: brass)
        // Four orthogonal quadrant slide rails (top, bottom, left, right).
        let rails: [Rect2D] = [
            Rect2D(x: center.x - railThick * 0.5, y: center.y - halfH, width: railThick, height: max(8, halfH - r * 0.92)),
            Rect2D(x: center.x - railThick * 0.5, y: center.y + r * 0.92, width: railThick, height: max(8, halfH - r * 0.92)),
            Rect2D(x: center.x - halfW, y: center.y - railThick * 0.5, width: max(8, halfW - r * 0.92), height: railThick),
            Rect2D(x: center.x + r * 0.92, y: center.y - railThick * 0.5, width: max(8, halfW - r * 0.92), height: railThick),
        ]
        for rail in rails {
            mesh.block(rail, cut: 0.8, bottom: -19, top: -15.5, face: bronze, wall: HistoryChassis.iron, rim: brass)
        }
        // End-stop brass dock buffers at each quadrant rail terminus.
        let stops: [Point2D] = [
            Point2D(x: center.x, y: center.y - halfH),
            Point2D(x: center.x, y: center.y + halfH),
            Point2D(x: center.x - halfW, y: center.y),
            Point2D(x: center.x + halfW, y: center.y),
        ]
        for s in stops {
            let stopRect = Rect2D(x: s.x - 4.2, y: s.y - 4.2, width: 8.4, height: 8.4)
            mesh.block(stopRect, cut: 1.5, bottom: -18, top: -13.5, face: brass, wall: bronze, rim: ivory)
        }
        let metalEmissive: Float = contrast ? 0.52 : 0.22
        for i in mesh.vertices.indices {
            mesh.vertices[i].isUnlit = false
            mesh.vertices[i].emissive = metalEmissive
        }
        return mesh
    }
}
