import Swiftal
import Foundation
import simd

/// Shafts occupy the inset outside the reading column. They never participate
/// in hit testing and use the same registration points on both sheets.
enum HistoryChassis {
    private static let steel = RGB(hex: 0x54706A).rgba
    private static let gold = RGB(hex: 0xBD8742).rgba
    private static let shade = RGB(hex: 0x6C4828).rgba
    private static let pale = RGB(hex: 0xF8DFA0).rgba
    private static let ink = HistorySheet.ink

    static func rod(_ out: inout PrimitiveEmitter, _ a: Point2D, _ b: Point2D, gauge: Float) {
        out.line(from: a, to: b, color: shade, width: gauge, glow: 0)
        out.line(from: a, to: b, color: gold, width: gauge * 0.69, glow: 0)
        out.line(from: a, to: b, color: pale, width: gauge * 0.27, glow: 0)
    }

    static func journal(_ out: inout PrimitiveEmitter, _ p: Point2D, _ r: Float) {
        func disk(_ f: Float) -> Rect2D {
            let d = f * r
            return Rect2D(x: p.x - d, y: p.y - d, width: d * 2, height: d * 2)
        }
        out.circle(disk(1), fill: ink)
        out.circle(disk(0.85), fill: gold)
        out.circle(disk(0.68), fill: pale)
        out.circle(disk(0.55), fill: shade)
        out.circle(disk(0.31), fill: steel)
        out.line(from: Point2D(x: p.x - r * 0.27, y: p.y + r * 0.27),
                 to: Point2D(x: p.x + r * 0.27, y: p.y - r * 0.27), color: pale, width: 1, glow: 0)
    }

    static func jewel(_ out: inout PrimitiveEmitter, _ p: Point2D, _ r: Float) {
        func disk(_ f: Float) -> Rect2D {
            let d = f * r
            return Rect2D(x: p.x - d, y: p.y - d, width: d * 2, height: d * 2)
        }
        out.circle(disk(1), fill: ink)
        out.circle(disk(0.84), fill: HistoryMechanism.brass)
        out.circle(disk(0.58), fill: HistorySheet.cursor)
        out.circle(disk(0.28), fill: HistoryMechanism.ivory)
    }

    static func dial(_ out: inout PrimitiveEmitter, center: Point2D, radius: Float, angle: Float) {
        let r = radius
        for i in 0..<12 {
            let t = angle + Float(i) * .pi / 6
            let a = Point2D(x: center.x + cos(t) * r * 0.65, y: center.y + sin(t) * r * 0.65)
            let b = Point2D(x: center.x + cos(t) * r, y: center.y + sin(t) * r)
            out.line(from: a, to: b, color: shade, width: 0.26 * r, glow: 0)
        }
        journal(&out, center, r * 0.83)
        out.circle(Rect2D(x: center.x - r * 0.32, y: center.y - r * 0.32, width: r * 0.64, height: r * 0.64), fill: HistorySheet.cursor)
        let dot = Point2D(x: center.x + r * 0.58 * cos(angle), y: center.y + r * 0.58 * sin(angle))
        out.circle(Rect2D(x: dot.x - 0.9, y: dot.y - 0.9, width: 1.8, height: 1.8), fill: ink)
    }

    /// Asymmetric guide linkages connecting the randomized outer wheel hubs to the
    /// update header and check strip.
    static func guides(_ out: inout PrimitiveEmitter, _ f: Rect2D, _ p: HistoryPlacement,
                       plan: HistoryWorksPlan = .current) {
        let u = p.radius / 37.6
        let c = Point2D(x: f.x + p.center.x, y: f.y + p.center.y)
        let travel = u * HistoryGearTrain.bearingY
        let asym = plan.guideAsymmetry
        for (rowIndex, sign) in [Float(-1), Float(1)].enumerated() {
            let stop = sign < 0 ? f.y + (p.hasRegister ? 200 : 108) : f.maxY - 161
            let y = c.y + sign * travel
            guard abs(stop - y) >= 36 else { continue }
            let end = stop - sign * 13
            let leftHalf = min(92, f.width * asym[rowIndex == 0 ? 0 : 1])
            let rightHalf = min(92, f.width * asym[rowIndex == 0 ? 1 : 0])
            let leftX = c.x - leftHalf
            let rightX = c.x + rightHalf
            rod(&out, Point2D(x: leftX, y: end), Point2D(x: rightX, y: end), gauge: 2.8)
            for (sideIdx, side) in [Float(-1), Float(1)].enumerated() {
                let x = side < 0 ? leftX : rightX
                let anchorWheel = plan.anchorWheel(side: side, row: sign)
                let axle = Point2D(x: c.x + u * anchorWheel.center.x, y: c.y + u * anchorWheel.center.y)
                let railY = y + (sideIdx == 0 ? asym[2] : asym[3]) * 0.6
                let a = Point2D(x: x, y: end)
                let b = Point2D(x: x, y: railY)
                let guide = Rect2D(x: x - 4.5, y: min(railY, end), width: 9, height: abs(railY - end))
                out.chamferRect(guide, cut: 2, fill: HistorySheet.rule.opacity(0.85))
                rod(&out, a, b, gauge: 4.5)
                let elbow = Point2D(x: axle.x, y: end - sign * (6 + abs(asym[sideIdx + 2])))
                out.line(from: a, to: elbow, color: steel, width: 3.6, glow: 0)
                rod(&out, elbow, axle, gauge: 3.4)
                jewel(&out, elbow, 4.2)
                journal(&out, a, 5.4)
                journal(&out, b, 4.4)
            }
        }
    }

    /// Asymmetric watchmaker bridges, diagonal truss struts, and worm bearings
    /// following the actual procedurally placed arbors instead of a boxy rectangle.
    static func transmission(_ out: inout PrimitiveEmitter, center c: Point2D, unit u: Float,
                             width: Float, extended: Bool, railScale: Float = 1,
                             plan: HistoryWorksPlan = .current) {
        let half = width / 2 - (extended ? 0 : 4)
        let span = u * HistoryGearTrain.bearingY
        func pt(_ p: SIMD2<Float>) -> Point2D {
            Point2D(x: c.x + u * p.x, y: c.y + u * p.y)
        }

        // Only when the carriage opens for update exchange do we project outer guide rails
        // asymmetrically from the actual anchor wheels, matching `HistoryCouplings`'s exact rail X.
        if extended {
            let invScale = 1 / max(0.01, railScale)
            for side: Float in [-1, 1] {
                let railXFromEdge = max(27, side < 0 ? plan.shuttleOffset.x : plan.shuttleOffset.y)
                let shaft = c.x + side * (half - (railXFromEdge - 21) * invScale)
                let topAnchor = pt(plan.anchorWheel(side: side, row: -1).center)
                let botAnchor = pt(plan.anchorWheel(side: side, row: 1).center)
                rod(&out, Point2D(x: shaft, y: c.y - span), Point2D(x: shaft, y: c.y + span), gauge: 2.8)
                rod(&out, Point2D(x: shaft, y: topAnchor.y), topAnchor, gauge: 2.6)
                rod(&out, Point2D(x: shaft, y: botAnchor.y), botAnchor, gauge: 2.6)
                for sy: Float in [-1, 1] {
                    let anchor = Point2D(x: shaft, y: c.y + sy * span)
                    journal(&out, anchor, 5.2)
                    let ribCount = side < 0 ? 6 : 8
                    for i in 0..<ribCount {
                        let yy = anchor.y - sy * (11 + Float(i) * 3.1)
                        out.roundedRect(Rect2D(x: shaft - 3.2, y: yy, width: 6.4, height: 1.7),
                                        fill: i % 2 == 0 ? steel : (side < 0 ? gold : copper))
                    }
                }
            }
        }

        // Draw procedural watchmaker bridges and diagonal truss struts connecting arbors.
        for bridge in plan.bridges {
            let a = pt(bridge.from), b = pt(bridge.to)
            let mid = Point2D(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
            switch bridge.style {
            case .strut:
                out.line(from: a, to: b, color: steel, width: u * (bridge.gauge + 1.8), glow: 0)
                rod(&out, a, b, gauge: u * bridge.gauge)
            case .chamferPlate:
                out.line(from: a, to: b, color: iron, width: u * (bridge.gauge + 4.4), glow: 0)
                out.line(from: a, to: b, color: patina, width: u * (bridge.gauge + 2.4), glow: 0)
                rod(&out, a, b, gauge: u * (bridge.gauge * 0.8))
                journal(&out, mid, max(2.2, u * 2.8))
            case .arcRail:
                // Bent dog-leg strut via an offset knee pivot to break straight-line grids.
                let dv = SIMD2(b.x - a.x, b.y - a.y)
                let len = max(1, simd_length(dv))
                let perp = SIMD2(-dv.y, dv.x) / len
                let knee = Point2D(x: mid.x + perp.x * (u * 10), y: mid.y + perp.y * (u * 10))
                out.line(from: a, to: knee, color: steel, width: u * 3.4, glow: 0)
                out.line(from: knee, to: b, color: steel, width: u * 3.4, glow: 0)
                rod(&out, a, knee, gauge: u * 1.9)
                rod(&out, knee, b, gauge: u * 1.9)
                journal(&out, knee, max(2.0, u * 2.5))
            case .jewelBridge:
                out.line(from: a, to: b, color: tarnish, width: u * (bridge.gauge + 3.4), glow: 0)
                rod(&out, a, b, gauge: u * (bridge.gauge * 1.05))
                jewel(&out, mid, max(2.6, u * 3.3))
            }
            if bridge.hasOilCup {
                let q = Point2D(x: a.x + (b.x - a.x) * 0.32, y: a.y + (b.y - a.y) * 0.32)
                journal(&out, q, max(1.8, u * 2.1))
            }
        }

        // End bearings & mounting struts linking each exposed board worm to the nearest wheel arbor.
        for aux in plan.auxiliaries {
            if case let .worm(start, length, vertical, _, _, _, _) = aux.kind {
                let end = start + (vertical ? SIMD2(0, length) : SIMD2(length, 0))
                let pA = pt(start), pB = pt(end)
                for endpoint in [start, end] {
                    if let nearest = plan.wheels.min(by: { simd_length($0.center - endpoint) < simd_length($1.center - endpoint) }) {
                        let anchor = pt(nearest.center)
                        let ep = pt(endpoint)
                        out.line(from: ep, to: anchor, color: steel, width: max(2.2, u * 2.8), glow: 0)
                        rod(&out, ep, anchor, gauge: max(1.4, u * 1.6))
                    }
                }
                rod(&out, pA, pB, gauge: max(2.0, u * 2.2))
                journal(&out, pA, max(2.8, u * 3.4))
                journal(&out, pB, max(2.8, u * 3.4))
            }
        }
    }
}

/// Asymmetric shuttles tracking the confirmed transfer on staggered guide rails.
struct HistoryCouplings: SwiftalView {
    let pose: HistoryPlacement
    let progress: Float
    var works: HistoryWorksPlan = .current

    var body: some SwiftalView {
        let size = pose.size
        let opacity: Float = pose.stage == .inherit ? 0 : 1
        let links = Transform3D(translation: SIMD3(0, 0, -55), opacity: opacity)
        let span = pose.radius / 37.6 * HistoryGearTrain.bearingY - 16
        return Surface3D(id: "his.update.links.mount", transform: links) {
            ZStack(alignment: .topLeading) {
                Canvas(size: size) { f, out in HistoryChassis.guides(&out, f, pose, plan: works) }
                ForEach(0..<2, id: \.self) { index in
                    let direction: Float = index == 0 ? 1 : -1
                    let travel = Transform3D(translation: SIMD3(0, direction * 2 * span * progress, 0))
                    let railInset = index == 0 ? works.shuttleOffset.x : works.shuttleOffset.y
                    let railX = index == 0 ? max(27, railInset) : size.width - max(27, railInset)
                    Surface3D(id: "his.update.shuttle.\(index).mount", transform: travel) {
                        Canvas(size: size) { frame, out in
                            let x = frame.x + railX
                            let y = frame.y + pose.center.y - direction * span
                            if index == 0 {
                                let body = Rect2D(x: x - 5, y: y - 7, width: 10, height: 14)
                                out.chamferRect(body, cut: 2, fill: HistoryMechanism.bronze)
                                for offset: Float in [-5, -3, 3, 5] {
                                    out.roundedRect(Rect2D(x: x - 4, y: y + offset - 0.6, width: 8, height: 1.2), fill: HistoryMechanism.ivory)
                                }
                                out.roundedRect(Rect2D(x: x - 4, y: y - 1.5, width: 8, height: 3), fill: HistorySheet.cursor)
                            } else {
                                let body = Rect2D(x: x - 5.5, y: y - 9, width: 11, height: 18)
                                out.chamferRect(body, cut: 3, fill: HistoryChassis.iron)
                                out.chamferRect(body.expanded(-1.4), cut: 2, fill: HistoryChassis.copper)
                                HistoryChassis.jewel(&out, Point2D(x: x, y: y), 3.4)
                            }
                        }
                    }.frame(width: size.width, height: size.height)
                }
            }.frame(width: size.width, height: size.height)
        }.frame(width: size.width, height: size.height)
    }
}
