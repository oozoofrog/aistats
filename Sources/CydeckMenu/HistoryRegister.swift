import Foundation
import Swiftal

/// One vertical shaft per decimal place. The rightmost shaft contains units.
/// Carry passes from the two operands to the result, never to the installer.
struct HistoryRegister {
    struct Column: Equatable {
        let received, left, total: Int?
        let carry: Bool
    }
    let columns: [Column]
    let received, total: Int64?

    init(total limit: Int64?, received offset: Int64?) {
        let size = limit.flatMap { (1...999_999_999).contains($0) ? $0 : nil }
        let bytes = size.flatMap { end in offset.flatMap { (0...end).contains($0) ? $0 : nil } }
        total = size
        received = bytes
        var place: Int64 = 1
        var carry = 0
        var rows: [Column] = []
        for _ in 0..<9 {
            defer { place *= 10 }
            guard let size, let bytes else {
                rows.append(Column(received: nil, left: nil, total: size.map { Int($0 / place % 10) }, carry: false))
                continue
            }
            let a = Int(bytes / place % 10), b = Int((size - bytes) / place % 10)
            let result = a + b + carry
            carry = result / 10
            rows.append(Column(received: a, left: b, total: result % 10, carry: carry == 1))
        }
        columns = rows.reversed()
    }

    init(_ notice: UpdateNotice) {
        let count: Int64?
        switch notice.phase {
        case .verifying, .ready, .installing, .restarting, .complete: count = notice.release?.bytes
        default: count = notice.receivedBytes
        }
        self.init(total: notice.release?.bytes, received: count)
    }
}

/// Brass figure wheels inside an iron cage (`DEUS_EX_NUMERIC_VISUAL_LANGUAGE.md` v1.0).
///
/// Each 10-sided brass/ivory cylinder turns on its own Y axis with directional curved-cylinder
/// metal lighting (`isUnlit = false` on metal faces, `isUnlit = true` on dark engraved ink),
/// Geneva detent snap-back wrappers (`his.regkick.*` / `his.regdetent.*`), top brass detent
/// pawls (`his.regpawl.*`), and rocking red carry levers (`his.regcarry.*`).
struct HistoryFigureBank: SwiftalView {
    let size: Size2D
    private let scope: String
    private let digits: [[Int?]]
    private let rowValues: [Int64?]
    private let carry: [Bool]
    private let labels: [String]
    private let summary: String
    private let flat3D: Bool
    private let increaseContrast: Bool
    private let drumTumble: Float
    private let columnDeploy: SIMD3<Float>?

    init(notice: UpdateNotice, size: Size2D, language: L10n.Language) {
        self.size = size
        self.scope = "update"
        self.flat3D = HistoryRenderMode.flat3D
        self.increaseContrast = HistoryRenderMode.increaseContrast
        self.drumTumble = HistoryRenderMode.drumTumble
        self.columnDeploy = nil
        let ledger = HistoryRegister(notice)
        digits = ledger.columns.map { [$0.received, $0.left, $0.total] }
        let rem = ledger.total.flatMap { t in ledger.received.map { t - $0 } }
        rowValues = [ledger.received, rem, ledger.total]
        carry = ledger.columns.map(\.carry)
        labels = L10n.withLocale(language.rawValue) {
            ["update.received", "update.remaining", "tree.total"].map { L10n.text($0) }
        }
        let spoken = [ledger.received, rem, ledger.total]
        summary = zip(labels, spoken).map { label, value in
            label + " " + (value.map { String($0) + " B" } ?? "—")
        }.joined(separator: ", ")
        for r in 0..<3 {
            _ = HistoryNumericMemory.resolveRegisterRow(scope: scope, row: r, newValue: rowValues[r], columnCount: digits.count)
        }
    }

    /// A first difference of adjacent peaks in whole percentage points.
    /// Never bridge a sampling gap or subtract incompatible units.
    init?(plot: HistoryPlot, language: L10n.Language) {
        switch plot.primary {
        case .cpu, .gpu, .memory, .battery: break
        default: return nil
        }
        let display = plot.display, i = display.index
        guard i > 0, let a = plot.primary.reading(display.window.bins[i - 1])?.peak,
              let b = plot.primary.reading(display.bin)?.peak,
              (0...100).contains(a), (0...100).contains(b) else { return nil }
        let prior = Int(a.rounded(.toNearestOrEven)), current = Int(b.rounded(.toNearestOrEven))
        let delta = current - prior
        size = Size2D(width: 98, height: 80)
        scope = "diff"
        flat3D = HistoryRenderMode.flat3D
        increaseContrast = HistoryRenderMode.increaseContrast
        drumTumble = HistoryRenderMode.drumTumble
        columnDeploy = HistoryRenderMode.registerColumns
        digits = [100, 10, 1].map { unit in [prior, abs(delta), current].map { $0 / unit % 10 } }
        rowValues = [Int64(prior), Int64(abs(delta)), Int64(current)]
        carry = [false, false, false]
        labels = ["t−1", delta < 0 ? "Δ−" : delta > 0 ? "Δ+" : "Δ", "t"]
        summary = L10n.withLocale(language.rawValue) {
            L10n.text("history.difference", prior, current, delta)
        }
        for r in 0..<3 {
            _ = HistoryNumericMemory.resolveRegisterRow(scope: scope, row: r, newValue: rowValues[r], columnCount: digits.count)
        }
    }

    var body: some SwiftalView {
        let small = digits.count == 3
        let inset: Float = small ? 0 : 18
        let axis: Float = small ? 29 : 72
        let pitch = (size.width - axis - inset - 8) / Float(digits.count)
        let y: Float = small ? 40 : 160
        let h: Float = 18
        let contrast = increaseContrast
        // Every shaft reuses the same two lit metallic engraved solids and blank barrel.
        let radius = (pitch - 4) * 0.5
        let face = Self.drum(.zero, r: radius, marked: true, sum: false, contrast: contrast)
        let sum = Self.drum(.zero, r: radius, marked: true, sum: true, contrast: contrast)
        let blank = Self.drum(.zero, r: radius, marked: false, sum: false, contrast: contrast)
        let bedZ: Float = flat3D ? -(radius * 2 + 1.5) : -36
        let drumZ: Float = flat3D ? -(radius + 0.6) : -19
        let rulerZ: Float = flat3D ? 0.5 : 3
        return ZStack(alignment: .topLeading) {
            Surface3D(id: "his.register.bed", transform: Transform3D(translation: SIMD3(0, 0, bedZ))) {
                Canvas(size: size) { f, out in
                    let left = f.x + inset, right = f.maxX - inset, cy = f.y + y
                    let brass = HistoryMechanism.brass, iron = HistorySheet.ink
                    let box = Rect2D(x: left, y: cy - 40, width: right - left, height: 80)
                    out.chamferRect(box, cut: 4, fill: iron)
                    for dy: Float in [-37, -32, 32, 37] {
                        out.roundedRect(Rect2D(x: left + 2, y: cy + dy, width: box.width - 4, height: 1), fill: brass)
                    }
                    for j in 0..<3 {
                        let rect = Rect2D(x: left + 4, y: cy + Float(j - 1) * h - 8, width: axis - inset - 7, height: 16)
                        out.sheetText(labels[j], rect, FontSpec(size: 10, weight: .bold), HistoryMechanism.ivory, alignment: .center)
                    }
                    for i in 0...digits.count {
                        let x = f.x + axis + Float(i) * pitch
                        let col = Rect2D(x: x - 1.5, y: cy - 31, width: 3, height: 62)
                        out.roundedRect(col, fill: HistorySheet.detail)
                        out.roundedRect(Rect2D(x: x - 0.8, y: col.y, width: 0.8, height: col.height), fill: brass)
                        for dy: Float in [-34, 34] {
                            let dot = Rect2D(x: x - 1.8, y: cy + dy - 1.8, width: 3.6, height: 3.6)
                            out.circle(dot, fill: HistoryMechanism.ivory)
                        }
                    }
                }
            }.frame(width: size.width, height: size.height)

            ForEach(0..<digits.count, id: \.self) { index in
                let x = axis + (Float(index) + 0.5) * pitch
                let colU: Float = (small && columnDeploy != nil) ? columnDeploy![index] : 1
                let colDrop = (1 - colU) * -22
                let colDepth = (1 - colU) * -14
                ForEach(0..<3, id: \.self) { row in
                    let digit = digits[index][row]
                    let colSpin = (1 - colU) * (1.8 + Float(row) * 0.45) * .pi
                    let tumble = drumTumble == 0 ? 0 : drumTumble * (1.4 + Float(index) * 0.55 + Float(row) * 0.28) * .pi
                    let theta = -Float(digit ?? 0) * .pi / 5 - tumble - colSpin
                    let rowY = y + Float(row - 1) * h + colDrop
                    let position = SIMD3(x, rowY, drumZ + colDepth)
                    let drumAnchor = SIMD3(x / max(1, size.width), rowY / max(1, size.height), drumZ + colDepth)
                    let transform = Transform3D(translation: position, rotationEuler: SIMD3(0, theta, 0), opacity: min(1, colU * 6))
                    // Outer Geneva detent overshoot + snap-back wrappers (`his.regkick.*` + `his.regdetent.*`).
                    Surface3D(id: "his.regkick.\(row).\(index)", transform: Transform3D(anchor: drumAnchor)) {
                        Surface3D(id: "his.regdetent.\(row).\(index)", transform: Transform3D(anchor: drumAnchor)) {
                            Scene3D(id: "his.figure.\(row).\(index)", transform: transform) { f in
                                var mesh = digit == nil ? blank : row == 2 ? sum : face
                                if f.x != 0 || f.y != 0 {
                                    let shift = SIMD3(f.x, f.y, Float(0))
                                    for i in mesh.vertices.indices { mesh.vertices[i].position += shift }
                                }
                                return mesh
                            }.frame(width: size.width, height: size.height)
                        }.frame(width: size.width, height: size.height)
                    }.frame(width: size.width, height: size.height)
                }

                // Top brass detent pawl per column (`~14°` kick lift & snap into tooth notch on drum settle).
                let pawlPos = Point2D(x: x, y: y - 33)
                let pawlAnchor = SIMD3(pawlPos.x / max(1, size.width), pawlPos.y / max(1, size.height), 0)
                Surface3D(id: "his.regpawlup.\(index)", transform: Transform3D(anchor: pawlAnchor)) {
                    Scene3D(id: "his.regpawl.\(index)", transform: Transform3D(translation: SIMD3(0, 0, rulerZ + 0.8))) { f in
                        Self.detentPawlMesh(at: Point2D(x: f.x + pawlPos.x, y: f.y + pawlPos.y))
                    }.frame(width: size.width, height: size.height)
                }.frame(width: size.width, height: size.height)

                // Inter-column rocking red carry lever (`~18°` rock & return at exact 75% Geneva carry strike).
                if index > 0 {
                    let carryPos = Point2D(x: x - pitch * 0.5, y: y + 9)
                    let carryAnchor = SIMD3(carryPos.x / max(1, size.width), carryPos.y / max(1, size.height), 0)
                    let activeCarry = carry.indices.contains(index) && carry[index]
                    Surface3D(id: "his.regcarryup.\(index)", transform: Transform3D(anchor: carryAnchor)) {
                        Scene3D(id: "his.regcarry.\(index)", transform: Transform3D(translation: SIMD3(0, 0, rulerZ + 1.0))) { f in
                            Self.carryLeverMesh(at: Point2D(x: f.x + carryPos.x, y: f.y + carryPos.y), active: activeCarry)
                        }.frame(width: size.width, height: size.height)
                    }.frame(width: size.width, height: size.height)
                }
            }

            Surface3D(id: "his.register.rulers", transform: Transform3D(translation: SIMD3(0, 0, rulerZ))) {
                Canvas(size: size) { f, out in
                    let vignetteAlpha: Float = contrast ? 0.22 : 0.44
                    for i in carry.indices {
                        let x = f.x + axis + (Float(i) + 0.5) * pitch
                        let r = (pitch - 4) * 0.5
                        for side: Float in [-1, 1] {
                            for band in 0..<4 {
                                let dx = r * (0.36 + Float(band) * 0.16)
                                let w = r * 0.16 + 0.15
                                for row in -1...1 {
                                    let rect = Rect2D(x: x + side * dx - (side < 0 ? w : 0),
                                                      y: f.y + y + Float(row) * h - 8, width: w, height: 16)
                                    out.roundedRect(rect, fill: HistoryMechanism.bronze.opacity(0.92 + Float(band) * 0.025))
                                }
                            }
                        }
                        // Top & bottom recessed slit depth shadows framing the bright center reading aperture.
                        for row in -1...1 {
                            let rowCenter = f.y + y + Float(row) * h
                            out.roundedRect(Rect2D(x: x - r * 0.42, y: rowCenter - 8, width: r * 0.84, height: 2.2),
                                            fill: ColorRGBA(r: 0.02, g: 0.015, b: 0.01, a: vignetteAlpha))
                            out.roundedRect(Rect2D(x: x - r * 0.42, y: rowCenter + 5.8, width: r * 0.84, height: 2.2),
                                            fill: ColorRGBA(r: 0.02, g: 0.015, b: 0.01, a: vignetteAlpha))
                        }
                        if carry[i] {
                            let q = Rect2D(x: x - pitch / 2 - 2, y: f.y + y + 6, width: 4, height: 6)
                            out.roundedRect(q, fill: HistorySheet.cursor)
                            out.roundedRect(Rect2D(x: q.x, y: q.y, width: q.width, height: 1.5), fill: HistoryMechanism.ivory)
                        }
                    }
                }
            }.frame(width: size.width, height: size.height)
        }.frame(width: size.width, height: size.height)
        .accessibility(identifier: small ? "history.difference" : "update.bytes", label: summary, role: .staticText)
    }

    // A single-line engraved numeral, in a 4 × 8 grid. Triangles
    // keep the marks visible at grazing angles under orthographic projection.
    static let marks: [[Int]] = [
        [10,30,41,47,38,18,7,1,10], [2,20,28,8,48], [1,10,30,41,43,5,8,48],
        [0,30,41,43,24,34,45,47,38,8], [37,30,5,45], [40,0,4,34,45,47,38,8],
        [40,20,2,7,18,38,47,45,34,4], [0,40,18], [14,3,1,10,30,41,43,34,14,5,7,18,38,47,45,34],
        [4,34,43,41,30,10,1,3,14,34,43,46,28,8]
    ]

    /// 10-sided brass/ivory cylinder drum with real outward normals (`isUnlit = false`, warm emissive)
    /// so the reading slit face catches metallic sheen while curved edges darken naturally.
    /// Engraved dark numerals stay `isUnlit = true` for crisp legibility at all angles.
    static func drum(_ center: Point2D, r: Float, marked: Bool, sum: Bool, contrast: Bool = false) -> Mesh3D {
        var mesh = Mesh3D()
        let face = sum ? HistoryMechanism.ivory : RGB(hex: 0xE5B45F).rgba
        let metalEmissive: Float = contrast ? 0.56 : 0.24
        func point(_ t: Float, _ x: Float, _ y: Float, _ z: Float, _ ink: ColorRGBA, unlit: Bool, emissive: Float) {
            let p = SIMD3(center.x + sin(t) * z + cos(t) * x, center.y + y, cos(t) * z - sin(t) * x)
            var v = Vertex3D(position: p, normal: SIMD3(sin(t), 0, cos(t)), color: ink, emissive: emissive)
            v.isUnlit = unlit
            mesh.vertices.append(v)
        }
        func quad() {
            let i = UInt32(mesh.vertices.count - 4)
            mesh.indices += [i, i + 1, i + 2, i, i + 2, i + 3]
        }
        let span = r * tan(Float.pi / 10)
        for digit in 0..<10 {
            let t = Float(digit) * .pi / 5
            for (lo, hi, color) in [(Float(-8), Float(-6.7), HistoryMechanism.ivory),
                                    (-6.7, 6.6, face),
                                    (6.6, 8, HistoryMechanism.bronze)] {
                point(t, -span, lo, r, color, unlit: false, emissive: metalEmissive)
                point(t,  span, lo, r, color, unlit: false, emissive: metalEmissive)
                point(t,  span, hi, r, color, unlit: false, emissive: metalEmissive)
                point(t, -span, hi, r, color, unlit: false, emissive: metalEmissive)
                quad()
            }
            let mark = marked ? marks[digit] : [4, 44]
            func xy(_ k: Int) -> SIMD2<Float> { SIMD2(Float(k / 10 - 2) * min(1.07, r * 0.125), Float(k % 10 - 4) * 1.17) }
            for (u, v) in zip(mark, mark.dropFirst()) {
                let a = xy(u), b = xy(v)
                let d = (b - a) / hypot(b.x - a.x, b.y - a.y)
                let n = SIMD2(-d.y, d.x) * 0.69
                for p in [a - n - d * 0.36, b - n + d * 0.36, b + n + d * 0.36, a + n - d * 0.36] {
                    point(t, p.x, p.y, r + 0.14, HistorySheet.ink, unlit: true, emissive: 0)
                }
                quad()
            }
        }
        return mesh
    }

    private static func detentPawlMesh(at p: Point2D) -> Mesh3D {
        var mesh = Mesh3D()
        let arm = Rect2D(x: p.x - 3.2, y: p.y - 1.4, width: 6.4, height: 2.8)
        mesh.block(arm, cut: 0.7, bottom: -0.4, top: 0.9,
                   face: HistoryMechanism.brass, wall: HistoryChassis.iron, rim: HistoryMechanism.ivory)
        let tooth = Rect2D(x: p.x - 1.1, y: p.y + 0.9, width: 2.2, height: 2.1)
        mesh.block(tooth, cut: 0.4, bottom: 0.0, top: 1.0,
                   face: HistoryChassis.copper, wall: HistoryMechanism.bronze, rim: HistoryMechanism.ivory)
        let pin = Rect2D(x: p.x - 0.9, y: p.y - 0.9, width: 1.8, height: 1.8)
        mesh.block(pin, cut: 0.4, bottom: 0.7, top: 1.4,
                   face: HistorySheet.cursor, wall: HistoryMechanism.bronze, rim: HistoryMechanism.ivory)
        return mesh
    }

    private static func carryLeverMesh(at p: Point2D, active: Bool) -> Mesh3D {
        var mesh = Mesh3D()
        let bodyColor = HistorySheet.cursor
        let rimColor = active ? HistoryMechanism.ivory : HistoryMechanism.brass
        let arm = Rect2D(x: p.x - 2.0, y: p.y - 3.6, width: 4.0, height: 7.2)
        mesh.block(arm, cut: 0.9, bottom: -0.4, top: 0.9,
                   face: bodyColor, wall: HistoryChassis.iron, rim: rimColor)
        let cap = Rect2D(x: p.x - 1.6, y: p.y - 3.4, width: 3.2, height: 1.6)
        mesh.block(cap, cut: 0.4, bottom: 0.5, top: 1.2,
                   face: HistoryMechanism.ivory,
                   wall: HistoryMechanism.bronze, rim: HistoryMechanism.ivory)
        return mesh
    }
}
