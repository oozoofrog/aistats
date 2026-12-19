import Foundation
import Swiftal
import simd

/// All pitch radii are in units of half a module. A seeded procedural planner
/// builds an asymmetric branching gear train plus non-gear kinematic mechanisms
/// (micro-pistons, planetary carriers, balance rings, and helical worms) that
/// all stay locked to the same shared tooth clock.
struct HistoryGearTrain: SwiftalView {
    struct Wheel: Sendable {
        let id: String
        let teeth: Int
        let direction: Float
        let center: SIMD2<Float>
        let phase: Float
        let parent: String?
        let style: HistoryWheelStyle
        let palette: HistoryMetalPalette?
        let zOffset: Float

        init(id: String, teeth: Int, direction: Float, center: SIMD2<Float>, phase: Float,
             parent: String?, style: HistoryWheelStyle = .spoked(count: 6),
             palette: HistoryMetalPalette? = nil, zOffset: Float = 0) {
            self.id = id
            self.teeth = teeth
            self.direction = direction
            self.center = center
            self.phase = phase
            self.parent = parent
            self.style = style
            self.palette = palette
            self.zOffset = zOffset
        }

        func meshing(_ name: String, teeth n: Int, along angle: Float, prefix: String = "his.train.",
                     style: HistoryWheelStyle = .spoked(count: 6),
                     palette: HistoryMetalPalette? = nil, zOffset: Float = 0) -> Self {
            let axis = SIMD2(cos(angle), sin(angle))
            // A crest on the driver meets a valley on its neighbour.
            let contact = (angle - phase) * Float(teeth)
            let offset = (Float.pi - contact).remainder(dividingBy: 2 * .pi)
            return Self(id: prefix + name, teeth: n, direction: -direction,
                        center: center + axis * Float(teeth + n),
                        phase: angle + .pi - offset / Float(n), parent: id,
                        style: style, palette: palette, zOffset: zOffset)
        }
    }

    static var plan: HistoryWorksPlan { HistoryWorksPlan.current }
    static var wheels: [Wheel] { plan.wheels }
    static var auxiliaries: [HistoryBoardMechanism] { plan.auxiliaries }
    static var bridges: [HistoryBridgeStrut] { plan.bridges }

    static let bearingY: Float = 94

    static func branch(_ index: Int) -> Wheel {
        let p = plan
        return p.wheels[p.branchIndices[index]]
    }

    static func anchorWheel(side: Float, row: Float) -> Wheel {
        plan.anchorWheel(side: side, row: row)
    }

    static func outputX(side: Float, row: Float) -> Float {
        anchorWheel(side: side, row: row).center.x
    }

    static func unit(in board: Size2D) -> Float {
        min(board.width / 170, board.height / (2 * (bearingY + 16)))
    }

    let size: Size2D
    var railSpan: Float? = nil
    var railScale: Float = 1
    var reduced: Bool = false
    var compact = false
    var works: HistoryWorksPlan = .current
    var idPrefix: String = ""
    var torqueTeeth: Float = 0
    var clutchShift: Float = 0

    private func scoped(_ id: String) -> String {
        idPrefix.isEmpty ? id : idPrefix + id
    }

    var body: some SwiftalView {
        let unit = Self.unit(in: size) * (compact ? 0.81 : 1)
        let c = Point2D(x: size.width / 2, y: size.height / 2)
        let plate = Transform3D(translation: SIMD3(0, 0, -43))
        return ZStack(alignment: .topLeading) {
            Surface3D(id: scoped(reduced ? "his.train.still" : "his.train.shafts"), transform: Transform3D(translation: SIMD3(0, 0, -52))) {
                Canvas(size: size) { frame, out in
                    HistoryChassis.transmission(
                        &out, center: Point2D(x: c.x + frame.x, y: c.y + frame.y), unit: unit,
                        width: railSpan ?? (compact ? size.width * 0.77 : size.width),
                        extended: railSpan != nil, railScale: railScale, plan: works
                    )
                }
            }.frame(width: size.width, height: size.height)
            ForEach(works.wheels, id: \.id) { wheel in
                let angle = torqueTeeth == 0 ? 0 : wheel.direction * torqueTeeth * 2 * .pi / Float(wheel.teeth)
                // Multi-deck horological clutch engagement: outer wheels step axially in Z during transform.
                let radialTier = min(1, simd_length(wheel.center) / 88)
                let zClutch = clutchShift * (wheel.parent == nil ? 6 : (8 + 16 * radialTier))
                let transform = Transform3D(translation: SIMD3(0, 0, -43 + wheel.zOffset + zClutch),
                                            rotationEuler: SIMD3(0, 0, angle))
                Scene3D(id: scoped(wheel.id), transform: transform) { f in
                    let p = Point2D(x: f.x + c.x + unit * wheel.center.x, y: f.y + c.y + unit * wheel.center.y)
                    return HistoryMechanism.spoked(wheel, center: p, unit: unit)
                }.frame(width: size.width, height: size.height)
            }
            ForEach(works.auxiliaries, id: \.id) { aux in
                auxiliaryView(aux, center: c, unit: unit, plate: plate)
            }
        }.frame(width: size.width, height: size.height)
    }

    private func auxiliaryView(_ aux: HistoryBoardMechanism, center c: Point2D, unit: Float, plate: Transform3D) -> AnySwiftalView {
        let w = size.width, h = size.height
        switch aux.kind {
        case let .piston(_, hostTeeth, direction, origin, angle, crank, rodLength, palette):
            let p0 = SIMD2(c.x + unit * origin.x, c.y + unit * origin.y)
            let dir = SIMD2(cos(angle), sin(angle))
            let perp = SIMD2(-dir.y, dir.x)
            let cr = crank * unit
            let rod = rodLength * unit
            let surge = torqueTeeth == 0 ? 0 : direction * torqueTeeth * 2 * .pi / Float(hostTeeth)
            func anchor(_ p: SIMD2<Float>, depth: Float = 0, rotZ: Float = 0) -> Transform3D {
                Transform3D(translation: SIMD3(0, 0, depth), rotationEuler: SIMD3(0, 0, rotZ),
                            anchor: SIMD3(p.x / w, p.y / h, 0), interactive: false)
            }
            let p1 = p0 + dir * (cr * 0.5)
            let p2 = p0 + dir * cr
            let guideMid = p0 + dir * (cr + rod * 0.52)
            let view = ZStack(alignment: .topLeading) {
                Surface3D(id: scoped(aux.id + ".0"), transform: anchor(p0, depth: -39, rotZ: surge)) {
                    ZStack(alignment: .topLeading) {
                        Surface3D(id: scoped(aux.id + ".1"), transform: anchor(p1, rotZ: -2 * surge)) {
                            Surface3D(id: scoped(aux.id + ".2"), transform: anchor(p2, rotZ: surge)) {
                                Canvas(size: size) { f, out in
                                    let base = p2 + SIMD2(f.x, f.y)
                                    let tip = base + dir * rod
                                    let a = Point2D(x: base.x, y: base.y)
                                    let b = Point2D(x: tip.x, y: tip.y)
                                    out.line(from: a, to: b, color: palette.dark.rgba, width: max(3, 3.6 * unit), glow: 0)
                                    out.line(from: a, to: b, color: palette.bright.rgba, width: max(1.3, 1.4 * unit), glow: 0)
                                    // Slotted Scotch yoke crosshead perpendicular to the rod axis.
                                    let slotHalf = cr + 2.4 * unit
                                    let sA = base - perp * slotHalf
                                    let sB = base + perp * slotHalf
                                    out.line(from: Point2D(x: sA.x, y: sA.y), to: Point2D(x: sB.x, y: sB.y),
                                             color: HistoryChassis.iron, width: max(4.2, 4.8 * unit), glow: 0)
                                    out.line(from: Point2D(x: sA.x, y: sA.y), to: Point2D(x: sB.x, y: sB.y),
                                             color: palette.mid.rgba, width: max(2.2, 2.5 * unit), glow: 0)
                                    out.line(from: Point2D(x: sA.x, y: sA.y), to: Point2D(x: sB.x, y: sB.y),
                                             color: HistoryChassis.shadow, width: max(1.1, 1.3 * unit), glow: 0)
                                    HistoryChassis.journal(&out, b, max(2.0, 2.2 * unit))
                                }
                            }.frame(width: w, height: h)
                        }.frame(width: w, height: h)
                        Surface3D(id: scoped(aux.id + ".pin"), transform: Transform3D(translation: SIMD3(0, 0, 2), interactive: false)) {
                            Canvas(size: size) { f, out in
                                let crankStart = p0 + SIMD2(f.x, f.y)
                                let crankEnd = p2 + SIMD2(f.x, f.y)
                                out.line(from: Point2D(x: crankStart.x, y: crankStart.y),
                                         to: Point2D(x: crankEnd.x, y: crankEnd.y),
                                         color: palette.mid.rgba, width: max(2.0, 2.2 * unit), glow: 0)
                                HistoryChassis.journal(&out, Point2D(x: crankEnd.x, y: crankEnd.y), max(2.1, 2.3 * unit))
                            }
                        }.frame(width: w, height: h)
                    }.frame(width: w, height: h)
                }.frame(width: w, height: h)
                // Stationary ribbed bronze gland sleeve guiding the reciprocating piston rod.
                Surface3D(id: scoped(aux.id + ".sleeve"), transform: Transform3D(translation: SIMD3(0, 0, -35), interactive: false)) {
                    Canvas(size: size) { f, out in
                        let mid = guideMid + SIMD2(f.x, f.y)
                        for i in -2...2 {
                            let center = mid + dir * (Float(i) * 2.6 * unit)
                            let ribHalf = (abs(i) == 2 ? 4.4 : 3.2) * unit
                            let pA = center - perp * ribHalf
                            let pB = center + perp * ribHalf
                            out.line(from: Point2D(x: pA.x, y: pA.y), to: Point2D(x: pB.x, y: pB.y),
                                     color: i == 0 ? HistorySheet.cursor : palette.dark.rgba, width: max(2.0, 2.2 * unit), glow: 0)
                            out.line(from: Point2D(x: pA.x, y: pA.y), to: Point2D(x: pB.x, y: pB.y),
                                     color: palette.bright.rgba, width: max(0.8, 0.9 * unit), glow: 0)
                        }
                    }
                }.frame(width: w, height: h)
            }.frame(width: w, height: h)
            return AnySwiftalView(view)

        case let .planetary(_, hostTeeth, direction, origin, orbitRadius, arms, satTeeth, palette):
            let p0 = SIMD2(c.x + unit * origin.x, c.y + unit * origin.y)
            let orbit = orbitRadius * unit
            let carrierAngle = torqueTeeth == 0 ? 0 : direction * torqueTeeth * 2 * .pi / Float(hostTeeth)
            let satAngle = torqueTeeth == 0 ? 0 : -direction * 2 * torqueTeeth * 2 * .pi / Float(satTeeth)
            let carrierTransform = Transform3D(
                translation: SIMD3(0, 0, -38),
                rotationEuler: SIMD3(0, 0, carrierAngle),
                anchor: SIMD3(p0.x / w, p0.y / h, 0), interactive: false
            )
            let satUnit = unit * 0.55
            let view = Surface3D(id: scoped(aux.id + ".carrier"), transform: carrierTransform) {
                ZStack(alignment: .topLeading) {
                    Canvas(size: size) { f, out in
                        let hub = Point2D(x: f.x + p0.x, y: f.y + p0.y)
                        for k in 0..<arms {
                            let theta = Float(k) * 2 * .pi / Float(arms)
                            let tip = Point2D(x: hub.x + cos(theta) * orbit, y: hub.y + sin(theta) * orbit)
                            HistoryChassis.rod(&out, hub, tip, gauge: max(2.2, 2.5 * unit))
                            HistoryChassis.journal(&out, tip, max(2.0, 2.1 * unit))
                        }
                        HistoryChassis.journal(&out, hub, max(2.6, 2.9 * unit))
                    }.frame(width: w, height: h)
                    ForEach(0..<arms, id: \.self) { k in
                        let theta = Float(k) * 2 * .pi / Float(arms)
                        Scene3D(id: scoped("\(aux.id).sat.\(k)"), transform: Transform3D(translation: SIMD3(0, 0, 2), rotationEuler: SIMD3(0, 0, satAngle))) { f in
                            let sc = Point2D(x: f.x + p0.x + cos(theta) * orbit,
                                             y: f.y + p0.y + sin(theta) * orbit)
                            let sat = Wheel(
                                id: scoped("\(aux.id).sat.\(k)"), teeth: satTeeth, direction: -1, center: .zero,
                                phase: theta, parent: nil,
                                style: k.isMultiple(of: 2) ? .drilledDisc(holes: 5) : .curvedSpokes(count: 3),
                                palette: palette
                            )
                            return HistoryMechanism.spoked(sat, center: sc, unit: satUnit)
                        }.frame(width: w, height: h)
                    }
                }.frame(width: w, height: h)
            }.frame(width: w, height: h)
            return AnySwiftalView(view)

        case let .balanceRing(_, hostTeeth, direction, origin, radius, screws, palette):
            let p0 = SIMD2(c.x + unit * origin.x, c.y + unit * origin.y)
            let spin = torqueTeeth == 0 ? 0 : -direction * torqueTeeth * 2 * .pi / Float(hostTeeth)
            let view = Scene3D(id: scoped(aux.id), transform: Transform3D(translation: SIMD3(0, 0, -37), rotationEuler: SIMD3(0, 0, spin))) { f in
                HistoryMechanism.balanceWheel(
                    center: Point2D(x: f.x + p0.x, y: f.y + p0.y),
                    radius: radius * unit, screws: screws, palette: palette
                )
            }.frame(width: w, height: h)
            return AnySwiftalView(view)

        case let .worm(start, length, vertical, turns, teeth, direction, palette):
            let p0 = Point2D(x: c.x + unit * start.x, y: c.y + unit * start.y)
            let span = length * unit
            let spin = torqueTeeth == 0 ? 0 : direction * torqueTeeth * 2 * .pi / Float(teeth)
            let euler = vertical ? SIMD3<Float>(0, spin, 0) : SIMD3<Float>(spin, 0, 0)
            let view = Scene3D(id: scoped(aux.id), transform: Transform3D(translation: SIMD3(0, 0, -45), rotationEuler: euler)) { f in
                HistoryMechanism.helicalWorm(
                    origin: Point2D(x: f.x + p0.x, y: f.y + p0.y),
                    length: span, vertical: vertical, turns: turns,
                    radius: max(1.9, 2.2 * unit), palette: palette
                )
            }.frame(width: w, height: h)
            return AnySwiftalView(view)
        }
    }
}

extension HistoryMechanism {
    /// Involute gear wheel with seven distinct machined interior architectures and
    /// five metallic finishes. Phase is baked into the teeth; the GPU adds rotation only.
    static func spoked(_ wheel: HistoryGearTrain.Wheel, center: Point2D, unit: Float) -> Mesh3D {
        var mesh = Mesh3D()
        let n = wheel.teeth
        let r = Float(n) * unit
        let hub = r * 0.29
        let palette = wheel.palette ?? (wheel.direction > 0 ? .brass : .verdigris)
        let dark = palette.dark
        let mid = palette.mid
        let bright = palette.bright

        func point(_ a: Float, _ radius: Float, _ z: Float, _ color: ColorRGBA) {
            let p = SIMD3(center.x + radius * cos(a), center.y + radius * sin(a), z)
            var v = Vertex3D(position: p, normal: SIMD3(0, 0, 1), color: color)
            v.isUnlit = true
            mesh.vertices.append(v)
        }
        func pointXY(_ dx: Float, _ dy: Float, _ z: Float, _ color: ColorRGBA) {
            let p = SIMD3(center.x + dx, center.y + dy, z)
            var v = Vertex3D(position: p, normal: SIMD3(0, 0, 1), color: color)
            v.isUnlit = true
            mesh.vertices.append(v)
        }
        func join(_ count: Int) {
            let b = UInt32(mesh.vertices.count - count)
            for j in 0..<(count - 1) {
                let a = b - UInt32(count) + UInt32(j), c = b + UInt32(j)
                mesh.indices += [a, c, c + 1, a, c + 1, a + 1]
            }
        }
        func quad(_ pts: [(Float, Float, Float, ColorRGBA)]) {
            let base = UInt32(mesh.vertices.count)
            for (dx, dy, z, col) in pts { pointXY(dx, dy, z, col) }
            mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }

        // 1. Exact involute outer tooth rim (shared by every wheel style).
        let land = HistoryTooth.profile(n)
        let inner = min(r * 0.77, r - 3.6 * unit)
        for i in 0...(n * land.count) {
            let k = i % land.count
            let a = wheel.phase + Float(i / land.count) * 2 * .pi / Float(n) + land[k].x
            let light = Double(pow(abs(cos(a + 0.78)), 4))
            let face = mid.toward(bright, by: 0.74 * light).rgba
            let edge = unit * land[k].y
            point(a, inner, -2, dark.rgba)
            point(a, inner, 0, bright.rgba)
            point(a, inner + 0.65 * unit, 0, dark.rgba)
            point(a, inner + 1.1 * unit, 0, face)
            point(a, edge - 0.65 * unit, 0, face)
            point(a, edge, 0, bright.rgba)
            point(a, edge, -2, dark.rgba)
            if i > 0 { join(7) }
        }

        // 2. Interior mechanism architecture according to `wheel.style`.
        switch wheel.style {
        case .spoked(let count):
            let arms = max(3, min(7, count))
            let halfHub: Float = arms >= 6 ? 0.24 : 0.30
            let halfRim: Float = arms >= 6 ? 0.085 : 0.11
            for i in 0..<arms {
                let a = wheel.phase + Float(i) * 2 * .pi / Float(arms)
                let length = inner + 0.8 * unit
                for s: Float in [-1, 1] {
                    point(a + s * halfHub, hub * 0.82, 0, bright.rgba)
                    point(a + s * halfRim, length, 0, mid.rgba)
                }
                join(2)
            }

        case .curvedSpokes(let count):
            let arms = max(3, min(5, count))
            let segments = 6
            let sweep: Float = 0.56 * (wheel.direction >= 0 ? 1 : -1)
            for i in 0..<arms {
                let baseAngle = wheel.phase + Float(i) * 2 * .pi / Float(arms)
                for s in 0...segments {
                    let t = Float(s) / Float(segments)
                    let rad = hub * 0.84 + (inner + 0.8 * unit - hub * 0.84) * t
                    let curve = baseAngle + sweep * sin(t * .pi * 0.85)
                    let w = (0.21 * (1 - t) + 0.07 * t) * (hub / max(1, rad) * 1.45 + 0.45)
                    let col = s % 2 == 0 ? bright.rgba : mid.rgba
                    point(curve - w, rad, 0.2, col)
                    point(curve + w, rad, 0.2, dark.rgba)
                    if s > 0 { join(2) }
                }
            }

        case .drilledDisc(let holes):
            // Machined solid web with carved recessed circular bores & beveled trim rings.
            let steps = 36
            for i in 0...steps {
                let a = wheel.phase + Float(i) * 2 * .pi / Float(steps)
                let light = Double(pow(abs(cos(a - 0.55)), 3))
                let webColor = dark.toward(mid, by: 0.45 + 0.45 * light).rgba
                let ringColor = mid.toward(bright, by: 0.5 * light).rgba
                point(a, hub * 0.92, -0.3, dark.rgba)
                point(a, (hub + inner) * 0.5, -0.2, webColor)
                point(a, inner - 0.6 * unit, -0.2, ringColor)
                point(a, inner + 0.4 * unit, 0, bright.rgba)
                if i > 0 { join(4) }
            }
            let boreCount = max(4, min(7, holes))
            let boreOrbit = (hub + inner) * 0.51
            let boreR = min((inner - hub) * 0.34, boreOrbit * sin(.pi / Float(boreCount)) * 0.62)
            if boreR > 1.2 {
                for k in 0..<boreCount {
                    let theta = wheel.phase + Float(k) * 2 * .pi / Float(boreCount)
                    let bx = boreOrbit * cos(theta), by = boreOrbit * sin(theta)
                    let segs = 12
                    for s in 0...segs {
                        let phi = Float(s) * 2 * .pi / Float(segs)
                        let cx = bx + cos(phi) * boreR
                        let cy = by + sin(phi) * boreR
                        let ox = bx + cos(phi) * (boreR + max(0.8, 0.7 * unit))
                        let oy = by + sin(phi) * (boreR + max(0.8, 0.7 * unit))
                        pointXY(bx, by, 0.2, HistoryChassis.shadow)
                        pointXY(cx, cy, 0.2, HistoryChassis.iron)
                        pointXY(ox, oy, 0.4, bright.rgba)
                        if s > 0 { join(3) }
                    }
                }
            }

        case .compoundPinion(let innerTeeth):
            // 4 rear struts + coaxial raised inner pinion gear in contrasting metal.
            for i in 0..<4 {
                let a = wheel.phase + Float(i) * .pi / 2
                for s: Float in [-1, 1] {
                    point(a + s * 0.24, hub * 0.85, -0.4, dark.rgba)
                    point(a + s * 0.10, inner + 0.6 * unit, -0.4, mid.rgba)
                }
                join(2)
            }
            let innerR = min(inner * 0.72, max(hub * 1.45, r * 0.52))
            let subCount = max(8, min(16, innerTeeth))
            let subSteps = subCount * 4
            let accentDark = palette == .brass ? HistoryChassis.copper : HistoryMechanism.bronze
            let accentBright = palette == .brass ? HistoryMechanism.ivory : HistoryMechanism.brass
            for i in 0...subSteps {
                let phase = i % 4
                let a = wheel.phase + Float(i) * 2 * .pi / Float(subSteps)
                let tipR = (phase == 1 || phase == 2) ? innerR : innerR * 0.82
                point(a, hub * 0.92, 1.0, accentDark)
                point(a, tipR * 0.88, 1.3, accentBright)
                point(a, tipR, 1.1, HistoryMechanism.ivory)
                point(a, tipR, 0.3, accentDark)
                if i > 0 { join(4) }
            }

        case .ratchetCore(let ratchetTeeth):
            // 3 wide carrier arms + asymmetric sawtooth ratchet wheel recessed inside the rim.
            for i in 0..<3 {
                let a = wheel.phase + Float(i) * 2 * .pi / 3
                for s: Float in [-1, 1] {
                    point(a + s * 0.28, hub * 0.85, -0.4, dark.rgba)
                    point(a + s * 0.11, inner + 0.6 * unit, -0.4, mid.rgba)
                }
                join(2)
            }
            let rtCount = max(8, min(18, ratchetTeeth))
            let outerRatchet = min(inner * 0.84, r * 0.64)
            let rootRatchet = outerRatchet * 0.74
            for i in 0..<rtCount {
                let a0 = wheel.phase + Float(i) * 2 * .pi / Float(rtCount)
                let aMid = a0 + 1.55 * .pi / Float(rtCount)
                let a1 = a0 + 2 * .pi / Float(rtCount)
                // Asymmetric raked sawtooth flank.
                point(a0, hub * 0.9, 0.5, HistoryChassis.iron)
                point(a0, rootRatchet, 0.6, dark.rgba)
                point(aMid, outerRatchet, 0.8, palette.accent)
                point(a1, rootRatchet, 0.6, bright.rgba)
                let b = UInt32(mesh.vertices.count - 4)
                mesh.indices += [b, b + 1, b + 2, b, b + 2, b + 3]
            }

        case .genevaHub(let slots):
            // 4 subtle rear webs + raised Maltese / Geneva cross star cam + drive pin.
            let kSlots = max(4, min(5, slots))
            for i in 0..<kSlots {
                let a = wheel.phase + Float(i) * 2 * .pi / Float(kSlots)
                for s: Float in [-1, 1] {
                    point(a + s * 0.22, hub * 0.85, -0.5, dark.rgba)
                    point(a + s * 0.08, inner + 0.6 * unit, -0.5, mid.rgba)
                }
                join(2)
            }
            let starR = min(inner * 0.86, r * 0.68)
            let valleyR = max(hub * 1.05, starR * 0.44)
            let totalSteps = kSlots * 8
            for i in 0...totalSteps {
                let local = i % 8
                let a = wheel.phase + Float(i) * 2 * .pi / Float(totalSteps)
                let rad: Float
                switch local {
                case 0, 7: rad = valleyR
                case 1, 6: rad = starR * 0.88
                case 2, 5: rad = starR
                default: rad = starR * 0.94
                }
                let col = (local == 2 || local == 5) ? HistoryMechanism.ivory : palette.bright.rgba
                point(a, hub * 0.85, 0.8, HistoryChassis.iron)
                point(a, rad * 0.84, 1.0, mid.rgba)
                point(a, rad, 1.1, col)
                if i > 0 { join(3) }
            }
            // Eccentric drive pin seated on petal 0.
            let pinR = starR * 0.68
            let px = cos(wheel.phase) * pinR, py = sin(wheel.phase) * pinR
            let pr = max(1.4, 1.6 * unit)
            quad([
                (px - pr, py - pr, 1.6, HistorySheet.cursor),
                (px + pr, py - pr, 1.6, HistoryMechanism.ivory),
                (px + pr, py + pr, 1.6, HistorySheet.cursor),
                (px - pr, py + pr, 1.6, HistoryMechanism.bronze)
            ])

        case .camLobe(let eccentricity):
            // 3 spokes + eccentric snail/heart cam lobe visibly sweeping off-center.
            for i in 0..<3 {
                let a = wheel.phase + Float(i) * 2 * .pi / 3
                for s: Float in [-1, 1] {
                    point(a + s * 0.25, hub * 0.85, -0.4, dark.rgba)
                    point(a + s * 0.09, inner + 0.6 * unit, -0.4, mid.rgba)
                }
                join(2)
            }
            let segs = 28
            let minR = hub * 1.15
            let maxR = min(inner * 0.88, minR + (inner - minR) * min(0.95, 0.55 + eccentricity))
            for i in 0...segs {
                let t = Float(i) / Float(segs)
                let a = wheel.phase + t * 2 * .pi
                // Spiral snail profile with sharp return step at t == 0 / 1.
                let lobeR = minR + (maxR - minR) * (0.15 + 0.85 * pow(t, 0.72))
                let col = i % 4 == 0 ? HistoryMechanism.ivory : HistoryChassis.copper
                point(a, hub * 0.88, 0.7, HistoryChassis.iron)
                point(a, lobeR * 0.88, 0.9, col)
                point(a, lobeR, 1.1, HistoryMechanism.ivory)
                if i > 0 { join(3) }
            }
        }

        // 3. Central arbor hub with jeweled center cap.
        let hubAccent = palette == .bluedSteel ? HistorySheet.cursor : HistorySheet.cursor
        for i in 0...24 {
            let a = Float(i) * 2 * .pi / 24
            point(a, 0, 1.4, hubAccent)
            point(a, hub * 0.41, 1.4, HistorySheet.ink)
            point(a, hub * 0.54, 1.4, ivory)
            point(a, hub * 0.92, 1.3, palette.bright.rgba)
            point(a, hub, 0.2, bronze)
            if i > 0 { join(5) }
        }

        // Swiftal pivots a mesh at its bounds center. Keep exact symmetric bounds
        // regardless of odd teeth, odd spokes, or eccentric cams.
        let limit = r + HistoryTooth.tip * unit
        for sign: Float in [-1, 1] {
            let corner = SIMD3(center.x + sign * limit, center.y + sign * limit, Float(0))
            mesh.vertices.append(Vertex3D(position: corner, normal: SIMD3(0, 0, 1), color: .clear))
        }
        return mesh
    }

    /// Horological balance wheel with weighted rim timing screws and coiled hairspring.
    static func balanceWheel(center: Point2D, radius: Float, screws: Int, palette: HistoryMetalPalette) -> Mesh3D {
        var mesh = Mesh3D()
        func add(_ x: Float, _ y: Float, _ z: Float, _ color: ColorRGBA) {
            var v = Vertex3D(position: SIMD3(center.x + x, center.y + y, z),
                             normal: SIMD3(0, 0, 1), color: color)
            v.isUnlit = true
            mesh.vertices.append(v)
        }
        func join(_ count: Int) {
            let b = UInt32(mesh.vertices.count - count)
            for j in 0..<(count - 1) {
                let a = b - UInt32(count) + UInt32(j), c = b + UInt32(j)
                mesh.indices += [a, c, c + 1, a, c + 1, a + 1]
            }
        }
        let rimOuter = radius
        let rimInner = radius * 0.80
        let segs = 36
        for i in 0...segs {
            let a = Float(i) * 2 * .pi / Float(segs)
            let c = cos(a), s = sin(a)
            add(c * rimInner, s * rimInner, 0.4, palette.dark.rgba)
            add(c * ((rimInner + rimOuter) * 0.5), s * ((rimInner + rimOuter) * 0.5), 0.7, palette.bright.rgba)
            add(c * rimOuter, s * rimOuter, 0.5, HistoryMechanism.ivory)
            if i > 0 { join(3) }
        }
        // Two counterbalanced bridge arms across diameter.
        for side: Float in [-1, 1] {
            let a = side > 0 ? Float(0) : .pi
            for s: Float in [-1, 1] {
                let w = s * 0.14
                add(cos(a + w) * radius * 0.16, sin(a + w) * radius * 0.16, 0.5, palette.mid.rgba)
                add(cos(a + w * 0.6) * rimInner, sin(a + w * 0.6) * rimInner, 0.5, palette.bright.rgba)
            }
            join(2)
        }
        // Coiled blued-steel hairspring spiral around the arbor.
        let spiralSteps = 32
        let springColor = RGB(hex: 0x7EB8D8).rgba
        for i in 0...spiralSteps {
            let t = Float(i) / Float(spiralSteps)
            let a = t * 4.5 * .pi
            let sr = radius * (0.18 + 0.46 * t)
            let thick = max(0.7, radius * 0.045)
            add(cos(a) * (sr - thick), sin(a) * (sr - thick), 0.9, springColor)
            add(cos(a) * (sr + thick), sin(a) * (sr + thick), 0.9, HistoryMechanism.ivory)
            if i > 0 { join(2) }
        }
        // Rim timing screws protruding radially.
        let count = max(4, screws)
        for i in 0..<count {
            let a = Float(i) * 2 * .pi / Float(count)
            let c = cos(a), s = sin(a)
            let px = -s, py = c
            let w = max(1.0, radius * 0.075)
            let h = max(2.2, radius * 0.17)
            let base = UInt32(mesh.vertices.count)
            add(c * rimOuter - px * w, s * rimOuter - py * w, 0.8, HistoryMechanism.bronze)
            add(c * (rimOuter + h) - px * w, s * (rimOuter + h) - py * w, 1.0, HistoryMechanism.ivory)
            add(c * (rimOuter + h) + px * w, s * (rimOuter + h) + py * w, 1.0, HistoryMechanism.brass)
            add(c * rimOuter + px * w, s * rimOuter + py * w, 0.8, HistoryMechanism.bronze)
            mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        let limit = rimOuter + max(2.6, radius * 0.20)
        for sign: Float in [-1, 1] {
            mesh.vertices.append(Vertex3D(position: SIMD3(center.x + sign * limit, center.y + sign * limit, 0),
                                          normal: SIMD3(0, 0, 1), color: .clear))
        }
        return mesh
    }

    /// 3D helical worm / leadscrew oriented either horizontally (X rotation) or vertically (Y rotation).
    static func helicalWorm(origin: Point2D, length: Float, vertical: Bool, turns: Int,
                            radius: Float, palette: HistoryMetalPalette, leftHanded: Bool = false) -> Mesh3D {
        var mesh = Mesh3D()
        let sign: Float = leftHanded ? -1 : 1
        func vertex(_ d: Float, _ theta: Float, _ r: Float, _ color: ColorRGBA) {
            let p: SIMD3<Float>
            let normal: SIMD3<Float>
            if vertical {
                normal = SIMD3(cos(theta), 0, sin(theta))
                p = SIMD3(origin.x, origin.y + d, 0) + normal * r
            } else {
                normal = SIMD3(0, cos(theta), sin(theta))
                p = SIMD3(origin.x + d, origin.y, 0) + normal * r
            }
            var v = Vertex3D(position: p, normal: normal, color: color)
            v.isUnlit = true
            mesh.vertices.append(v)
        }
        func strip(_ index: Int) {
            guard index > 0 else { return }
            let i = UInt32(mesh.vertices.count - 4)
            mesh.indices += [i, i + 2, i + 3, i, i + 3, i + 1]
        }
        for i in 0...12 {
            let t = Float(i) * .pi / 6
            let color = i % 6 < 2 ? palette.mid.rgba : palette.dark.rgba
            vertex(0, t, radius, color)
            vertex(length, t, radius, color)
            strip(i)
        }
        let threadWidth = min(1.8, max(1.1, length / Float(max(2, turns) * 3)))
        let steps = max(2, turns) * 10
        for i in 0...steps {
            let t = sign * Float(i) * .pi / 5
            let d = (length - threadWidth) * Float(i) / Float(steps)
            vertex(d, t, radius * 1.24, palette.bright.rgba)
            vertex(d + threadWidth, t, radius * 1.24, HistoryMechanism.bronze)
            strip(i)
        }
        return mesh
    }
}
