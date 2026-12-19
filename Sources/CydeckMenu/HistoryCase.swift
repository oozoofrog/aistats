import Foundation
import Swiftal
import simd

/// Exposed vertical rack spine between the recorder and arithmetic unit.
/// Stations vary procedurally in pinion tooth count, wheel architecture,
/// metallic finish, meshed secondary gears, and mini Scotch-yoke pushrods,
/// all sharing the exact same rack pitch and drive clock.
struct HistoryCase: SwiftalView {
    let size: Size2D
    let reduced: Bool
    var exchange = false
    var auxiliary = false
    var works: HistoryWorksPlan = .current

    static let unit: Float = 0.52
    static let pitch: Float = 2 * .pi * unit
    static let toothCount = 10
    static let radius = unit * Float(toothCount)
    static let firstTooth: Float = 63

    static func pinion(at y: Float, teeth: Int = toothCount) -> Float {
        let r = unit * Float(teeth)
        return .pi / Float(teeth) + (y - firstTooth).remainder(dividingBy: pitch) / r
    }

    /// Encode non-default tooth count cleanly in the ID so `HistoryDrive` stays stateless.
    static func pinionID(index: Int, teeth: Int) -> String {
        teeth == toothCount ? "his.case.pin.0.\(index)" : "his.case.pin.0.\(index).t\(teeth)"
    }

    var body: some SwiftalView {
        let w = size.width, h = size.height
        let x = auxiliary ? Float(S.panelInset) - 8 : Float(S.panelInset) + HistorySheet.stripWidth(w - 2 * Float(S.panelInset)) + HistorySheet.gutter / 2
        let axis = x - Self.radius
        let unit = HistoryGearTrain.unit(in: Size2D(width: w - x - 6 - Float(S.panelInset), height: HistorySheet.stageHeight))
        let middle = HistorySheet.stageTop + HistorySheet.stageHeight / 2
        let span = unit * HistoryGearTrain.bearingY
        let record = HistorySheet.readingTop + HistorySheet.head
        let height = HistorySheet.readingHeight(max(618, h - 102))
        let start: Float = exchange ? 109 : 22
        let bottom = exchange ? h - 161 : h - 19
        let lo = Int(ceil((start - Self.firstTooth) / Self.pitch))
        let hi = Int(floor((bottom - Self.firstTooth) / Self.pitch))
        let rawStations: [Float] = exchange
            ? [123, 195, h - 179]
            : [67, 101, middle - span, middle, middle + span, HistoryPress.level, 403, record + height * 0.092, record + height * 0.2,
               record + height * 0.338, record + height * 0.492, record + height * 0.655, record + height * 0.786, record + height * 0.908,
               record + height + 16].filter { $0 < bottom - 4 }
        let stations = works.rackStations(ys: rawStations, exchange: exchange, auxiliary: auxiliary, width: w)
        return Surface3D(id: reduced ? "his.case.still" : "his.case.live",
                         transform: Transform3D(translation: SIMD3(0, 0, exchange ? -86 : 0), interactive: false)) {
            ZStack(alignment: .topLeading) {
                Canvas(size: size) { f, out in
                    func point(_ dx: Float, _ y: Float) -> Point2D { .init(x: f.x + dx, y: f.y + y) }
                    HistoryChassis.rod(&out, point(axis - 1, start), point(axis - 1, bottom), gauge: 3)
                    HistoryChassis.rod(&out, point(x + 3, start), point(x + 3, bottom), gauge: 1.8)
                    if !exchange {
                        HistoryChassis.rod(&out, point(axis - 1, 22), point(w - 29, 22), gauge: 3)
                        if !auxiliary {
                            for y: Float in [66, 101, 404, h - 32] {
                                HistoryChassis.rod(&out, point(23, y), point(w - 32, y), gauge: 2.6)
                            }
                        }
                    }
                    HistoryChassis.journal(&out, point(axis - 1, start), 4)
                    for station in stations {
                        let px = axis + Self.unit * Float(station.teeth)
                        let p = point(px, station.y)
                        switch station.attachment {
                        case let .rod(length, angle):
                            let end = point(px + cos(angle) * length, station.y + sin(angle) * length)
                            HistoryChassis.rod(&out, p, end, gauge: 2.8)
                            HistoryChassis.journal(&out, end, 2.8)
                        case let .bracket(length, hasJewel):
                            let end = point(px + length, station.y)
                            let plate = Rect2D(x: p.x, y: p.y - 2.6, width: length, height: 5.2)
                            out.chamferRect(plate, cut: 1.5, fill: HistoryChassis.iron)
                            HistoryChassis.rod(&out, p, end, gauge: 2.2)
                            if hasJewel {
                                HistoryChassis.jewel(&out, end, 3.2)
                            } else {
                                HistoryChassis.journal(&out, end, 2.8)
                            }
                        case let .idler(_, idlerTeeth, angle, _, _):
                            let dist = Self.unit * Float(station.teeth + idlerTeeth)
                            let end = point(px + cos(angle) * dist, station.y + sin(angle) * dist)
                            out.line(from: p, to: end, color: HistoryChassis.patina, width: 3.4, glow: 0)
                            HistoryChassis.rod(&out, p, end, gauge: 2.0)
                            HistoryChassis.journal(&out, end, 2.8)
                        case let .yoke(_, angle, crank, rodLength, palette):
                            let dir = SIMD2(cos(angle), sin(angle))
                            let perp = SIMD2(-dir.y, dir.x)
                            let sleeveCenter = SIMD2(p.x, p.y) + dir * (crank + rodLength * 0.58)
                            for k in -1...1 {
                                let c = sleeveCenter + dir * (Float(k) * 2.4)
                                let hHalf: Float = k == 0 ? 4.2 : 3.1
                                let a = c - perp * hHalf, b = c + perp * hHalf
                                out.line(from: Point2D(x: a.x, y: a.y), to: Point2D(x: b.x, y: b.y),
                                         color: palette.dark.rgba, width: 2.2, glow: 0)
                                out.line(from: Point2D(x: a.x, y: a.y), to: Point2D(x: b.x, y: b.y),
                                         color: palette.bright.rgba, width: 0.9, glow: 0)
                            }
                        }
                    }
                }.frame(width: w, height: h)
                Surface3D(id: "his.rack.0", transform: .identity) {
                    Scene3D(id: "his.rack.teeth") { f in
                        HistoryTooth.rack(x: f.x + axis, firstY: f.y + Self.firstTooth + Float(lo) * Self.pitch,
                                          count: max(0, hi - lo + 1), unit: Self.unit)
                    }.frame(width: w, height: h)
                }.frame(width: w, height: h)
                ForEach(stations, id: \.index) { station in
                    stationView(station, axis: axis)
                }
            }.frame(width: w, height: h)
        }.frame(width: w, height: h)
    }

    private func stationView(_ station: HistoryRackStation, axis: Float) -> AnySwiftalView {
        let w = size.width, h = size.height
        let px = axis + Self.unit * Float(station.teeth)
        let phase = Self.pinion(at: station.y, teeth: station.teeth)
        let pinID = Self.pinionID(index: station.index, teeth: station.teeth)
        let wheel = HistoryGearTrain.Wheel(
            id: pinID, teeth: station.teeth, direction: 1, center: .zero, phase: phase,
            parent: nil, style: station.style, palette: station.palette
        )
        let primary = Scene3D(id: wheel.id, transform: Transform3D(translation: SIMD3(0, 0, 2))) { frame in
            HistoryMechanism.spoked(wheel, center: Point2D(x: frame.x + px, y: frame.y + station.y), unit: Self.unit)
        }.frame(width: w, height: h)

        switch station.attachment {
        case .rod, .bracket:
            return AnySwiftalView(primary)

        case let .idler(baseID, idlerTeeth, angle, style, palette):
            let secondary = wheel.meshing(
                "\(station.index).t\(idlerTeeth)", teeth: idlerTeeth, along: angle,
                prefix: "his.case.aux.", style: style, palette: palette
            )
            let sx = px + secondary.center.x * Self.unit
            let sy = station.y + secondary.center.y * Self.unit
            let _ = baseID
            let pair = ZStack(alignment: .topLeading) {
                primary
                Scene3D(id: secondary.id, transform: Transform3D(translation: SIMD3(0, 0, 1.5))) { frame in
                    HistoryMechanism.spoked(secondary, center: Point2D(x: frame.x + sx, y: frame.y + sy), unit: Self.unit)
                }.frame(width: w, height: h)
            }.frame(width: w, height: h)
            return AnySwiftalView(pair)

        case let .yoke(_, angle, crank, rodLength, palette):
            let dir = SIMD2(cos(angle), sin(angle))
            let perp = SIMD2(-dir.y, dir.x)
            let p0 = SIMD2(px, station.y)
            let p1 = p0 + dir * (crank * 0.5)
            let p2 = p0 + dir * crank
            let prefix = "his.case.yoke.\(station.index).t\(station.teeth)."
            func anchor(_ p: SIMD2<Float>, depth: Float = 0) -> Transform3D {
                Transform3D(translation: SIMD3(0, 0, depth), anchor: SIMD3(p.x / w, p.y / h, 0), interactive: false)
            }
            let assembly = ZStack(alignment: .topLeading) {
                primary
                Surface3D(id: prefix + "0", transform: anchor(p0, depth: -1)) {
                    ZStack(alignment: .topLeading) {
                        Surface3D(id: prefix + "1", transform: anchor(p1)) {
                            Surface3D(id: prefix + "2", transform: anchor(p2)) {
                                Canvas(size: size) { f, out in
                                    let base = p2 + SIMD2(f.x, f.y)
                                    let tip = base + dir * rodLength
                                    out.line(from: Point2D(x: base.x, y: base.y), to: Point2D(x: tip.x, y: tip.y),
                                             color: palette.dark.rgba, width: 2.8, glow: 0)
                                    out.line(from: Point2D(x: base.x, y: base.y), to: Point2D(x: tip.x, y: tip.y),
                                             color: HistoryMechanism.ivory, width: 1.1, glow: 0)
                                    let sA = base - perp * (crank + 1.8), sB = base + perp * (crank + 1.8)
                                    out.line(from: Point2D(x: sA.x, y: sA.y), to: Point2D(x: sB.x, y: sB.y),
                                             color: HistoryChassis.iron, width: 3.6, glow: 0)
                                    out.line(from: Point2D(x: sA.x, y: sA.y), to: Point2D(x: sB.x, y: sB.y),
                                             color: palette.bright.rgba, width: 1.4, glow: 0)
                                }
                            }.frame(width: w, height: h)
                        }.frame(width: w, height: h)
                        Surface3D(id: prefix + "pin", transform: Transform3D(translation: SIMD3(0, 0, 2), interactive: false)) {
                            Canvas(size: size) { f, out in
                                HistoryChassis.journal(&out, Point2D(x: f.x + p2.x, y: f.y + p2.y), 1.8)
                            }
                        }.frame(width: w, height: h)
                    }.frame(width: w, height: h)
                }.frame(width: w, height: h)
            }.frame(width: w, height: h)
            return AnySwiftalView(assembly)
        }
    }
}

extension HistoryChassis {
    static let iron = RGB(hex: 0x182427).rgba
    static let patina = RGB(hex: 0x314440).rgba
    static let copper = RGB(hex: 0x975634).rgba
    static let tarnish = RGB(hex: 0x4B321E).rgba
    static let shadow = RGB(hex: 0x0E1718).rgba
    static let vellum = RGB(hex: 0xE4D0A9).rgba

    static func key(_ out: inout PrimitiveEmitter, _ f: Rect2D, depressed: Bool) {
        let b = f.expanded(-1)
        out.chamferRect(b, cut: 4, fill: tarnish)
        out.chamferRect(b.expanded(-1), cut: 3.5, fill: depressed ? copper : HistoryMechanism.brass)
        out.chamferRect(b.expanded(-2.3), cut: 3, fill: depressed ? iron : vellum)
        out.line(from: Point2D(x: b.x + 5, y: b.y + 2), to: Point2D(x: b.maxX - 5, y: b.y + 2),
                 color: depressed ? shadow : HistoryMechanism.ivory, width: 0.8, glow: 0)
    }
}
