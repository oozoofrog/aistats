import Foundation
import Swiftal

/// Exposed inline mechanical coupling between two bearings on a readout row.
/// Procedurally selects among helical leadscrews, horizontal reciprocating
/// pistons, fluted bevel torsion bars, and twin-rail vernier shuttles — all
/// driven on the GPU by `HistoryDrive`.
struct HistorySpindle: SwiftalView {
    let id: String
    let a: Point2D
    let length: Float
    let size: Size2D
    let kind: HistoryCouplerKind

    init(id: String, a: Point2D, length: Float, size: Size2D,
         kind: HistoryCouplerKind = .helicalScrew(pitch: 5, leftHanded: false, palette: .copper)) {
        self.id = id
        self.a = a
        self.length = length
        self.size = size
        self.kind = kind
    }

    var body: some SwiftalView {
        let w = size.width, h = size.height
        let pulseAnchor = SIMD3((a.x + length * 0.5) / max(1, w), a.y / max(1, h), 0)
        return Surface3D(id: "his.spindlepulse.\(id)",
                         transform: Transform3D(anchor: pulseAnchor, interactive: false)) {
            couplerBody
        }.frame(width: w, height: h)
    }

    private var couplerBody: AnySwiftalView {
        let w = size.width, h = size.height
        switch kind {
        case let .helicalScrew(pitch, leftHanded, palette):
            let turns = max(2, Int(length / max(3.5, pitch)))
            return AnySwiftalView(
                Scene3D(id: id, transform: Transform3D(translation: SIMD3(0, 0, 3))) { f in
                    HistoryMechanism.helicalWorm(
                        origin: Point2D(x: f.x + a.x, y: f.y + a.y),
                        length: length, vertical: false, turns: turns,
                        radius: 2.0, palette: palette, leftHanded: leftHanded
                    )
                }.frame(width: w, height: h)
            )

        case let .bevelTorsion(collarFraction, teeth, palette):
            let meshID = "his.coupler.torsion.\(id).t\(teeth)"
            return AnySwiftalView(
                Scene3D(id: meshID, transform: Transform3D(translation: SIMD3(0, 0, 3))) { f in
                    var mesh = Mesh3D()
                    let ox = f.x + a.x, oy = f.y + a.y
                    func vertex(_ dx: Float, _ theta: Float, _ r: Float, _ color: ColorRGBA) {
                        let normal = SIMD3<Float>(0, cos(theta), sin(theta))
                        let p = SIMD3(ox + dx, oy, 0) + normal * r
                        var v = Vertex3D(position: p, normal: normal, color: color)
                        v.isUnlit = true
                        mesh.vertices.append(v)
                    }
                    func strip(_ index: Int) {
                        guard index > 0 else { return }
                        let i = UInt32(mesh.vertices.count - 4)
                        mesh.indices += [i, i + 2, i + 3, i, i + 3, i + 1]
                    }
                    // Fluted torsion shaft spanning the full gap.
                    for i in 0...12 {
                        let t = Float(i) * .pi / 6
                        let r: Float = i.isMultiple(of: 2) ? 2.1 : 1.55
                        let color = i % 4 == 0 ? palette.bright.rgba : palette.dark.rgba
                        vertex(0, t, r, color)
                        vertex(length, t, r, color)
                        strip(i)
                    }
                    // Raised beveled toothed collar spinning at `collarFraction` along the bar.
                    let cx = length * collarFraction
                    let collarW: Float = min(7.5, length * 0.24)
                    for i in 0...16 {
                        let t = Float(i) * .pi / 8
                        let toothR: Float = i.isMultiple(of: 2) ? 4.1 : 3.0
                        let color = i.isMultiple(of: 2) ? HistoryMechanism.ivory : palette.mid.rgba
                        vertex(cx - collarW * 0.5, t, toothR, color)
                        vertex(cx + collarW * 0.5, t, toothR, palette.dark.rgba)
                        strip(i)
                    }
                    return mesh
                }.frame(width: w, height: h)
            )

        case let .reciprocatingPiston(stroke, teeth, direction, palette):
            let dirTag = direction >= 0 ? "p" : "n"
            let prefix = "his.coupler.piston.\(id).t\(teeth).d\(dirTag)."
            let x0 = a.x + stroke + 3
            let x1 = x0 + stroke * 0.5
            let x2 = x0 + stroke
            func anchor(_ x: Float, depth: Float = 0) -> Transform3D {
                Transform3D(translation: SIMD3(0, 0, depth), anchor: SIMD3(x / w, a.y / h, 0), interactive: false)
            }
            let glandX = a.x + length * 0.54
            let rodLen = max(8, length - stroke * 2 - 7)
            return AnySwiftalView(
                ZStack(alignment: .topLeading) {
                    Canvas(size: size) { f, out in
                        let y = f.y + a.y
                        HistoryChassis.rod(&out, Point2D(x: f.x + a.x, y: y), Point2D(x: f.x + x0, y: y), gauge: 3.0)
                        HistoryChassis.journal(&out, Point2D(x: f.x + x0, y: y), 2.5)
                    }.frame(width: w, height: h)
                    Surface3D(id: prefix + "0", transform: anchor(x0, depth: 2)) {
                        ZStack(alignment: .topLeading) {
                            Surface3D(id: prefix + "1", transform: anchor(x1)) {
                                Surface3D(id: prefix + "2", transform: anchor(x2)) {
                                    Canvas(size: size) { f, out in
                                        let rx = f.x + x2, ry = f.y + a.y
                                        out.roundedRect(Rect2D(x: rx, y: ry - 1.9, width: rodLen, height: 3.8), fill: palette.dark.rgba)
                                        out.roundedRect(Rect2D(x: rx, y: ry - 1.2, width: rodLen, height: 1.5), fill: HistoryMechanism.ivory)
                                        out.roundedRect(Rect2D(x: rx - 2.2, y: ry - 4.2, width: 4.4, height: 8.4),
                                                        fill: HistoryChassis.iron, cornerRadius: 1.4,
                                                        border: palette.bright.rgba, borderWidth: 1.0)
                                    }
                                }.frame(width: w, height: h)
                            }.frame(width: w, height: h)
                            Surface3D(id: prefix + "pin", transform: Transform3D(translation: SIMD3(0, 0, 2), interactive: false)) {
                                Canvas(size: size) { f, out in
                                    let ry = f.y + a.y
                                    out.line(from: Point2D(x: f.x + x0, y: ry), to: Point2D(x: f.x + x2, y: ry),
                                             color: palette.mid.rgba, width: 1.8, glow: 0)
                                    HistoryChassis.journal(&out, Point2D(x: f.x + x2, y: ry), 1.8)
                                }
                            }.frame(width: w, height: h)
                        }.frame(width: w, height: h)
                    }.frame(width: w, height: h)
                    Surface3D(id: prefix + "gland", transform: Transform3D(translation: SIMD3(0, 0, 5), interactive: false)) {
                        Canvas(size: size) { f, out in
                            for k in -2...2 {
                                let gx = f.x + glandX + Float(k) * 2.5
                                let hh: Float = abs(k) == 2 ? 4.4 : 3.4
                                out.roundedRect(Rect2D(x: gx - 1.1, y: f.y + a.y - hh, width: 2.2, height: hh * 2),
                                                fill: k == 0 ? HistorySheet.cursor : palette.dark.rgba)
                                out.roundedRect(Rect2D(x: gx - 0.8, y: f.y + a.y - hh + 0.8, width: 1.6, height: hh * 0.7),
                                                fill: palette.bright.rgba)
                            }
                        }
                    }.frame(width: w, height: h)
                }.frame(width: w, height: h)
            )

        case let .twinShuttle(stroke, teeth, direction, palette):
            let dirTag = direction >= 0 ? "p" : "n"
            let prefix = "his.coupler.shuttle.\(id).t\(teeth).d\(dirTag)."
            let midX = a.x + length * 0.5
            let x0 = midX
            let x1 = midX + stroke * 0.5
            let x2 = midX + stroke
            func anchor(_ x: Float, depth: Float = 0) -> Transform3D {
                Transform3D(translation: SIMD3(0, 0, depth), anchor: SIMD3(x / w, a.y / h, 0), interactive: false)
            }
            return AnySwiftalView(
                ZStack(alignment: .topLeading) {
                    Canvas(size: size) { f, out in
                        for dy: Float in [-2.4, 2.4] {
                            let y = f.y + a.y + dy
                            out.line(from: Point2D(x: f.x + a.x, y: y), to: Point2D(x: f.x + a.x + length, y: y),
                                     color: palette.dark.rgba, width: 1.6, glow: 0)
                            out.line(from: Point2D(x: f.x + a.x, y: y - 0.4), to: Point2D(x: f.x + a.x + length, y: y - 0.4),
                                     color: palette.bright.rgba, width: 0.6, glow: 0)
                        }
                    }.frame(width: w, height: h)
                    Surface3D(id: prefix + "0", transform: anchor(x0, depth: 3)) {
                        Surface3D(id: prefix + "1", transform: anchor(x1)) {
                            Surface3D(id: prefix + "2", transform: anchor(x2)) {
                                Canvas(size: size) { f, out in
                                    let bx = f.x + x2, by = f.y + a.y
                                    let block = Rect2D(x: bx - 4.5, y: by - 4.2, width: 9.0, height: 8.4)
                                    out.chamferRect(block, cut: 1.6, fill: HistoryChassis.iron)
                                    out.chamferRect(block.expanded(-1.1), cut: 1.2, fill: palette.mid.rgba)
                                    out.roundedRect(Rect2D(x: bx - 1.1, y: by - 3.0, width: 2.2, height: 6.0), fill: HistorySheet.cursor)
                                }
                            }.frame(width: w, height: h)
                        }.frame(width: w, height: h)
                    }.frame(width: w, height: h)
                }.frame(width: w, height: h)
            )
        }
    }
}
