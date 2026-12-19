import Foundation
import Swiftal

/// Fixed lettering and decimal separators share a plate with independently indexed
/// true 3-layer split-flap counters (`DEUS_EX_NUMERIC_VISUAL_LANGUAGE.md` v1.0).
///
/// Assign places from the right so a new leading digit does not inherit the ones wheel's angle.
/// Every digit slot comprises:
/// - **Static Base Plate** (`his.fbase.*`): upper half showing `newDigit`, lower half showing `newDigit`,
///   and a riveted bronze center hinge seam (`y = 0`).
/// - **Previous Bottom Overlay** (`his.fbot.*`): holds `oldDigit`'s lower half until the falling leaf lands.
/// - **Dynamic Falling Shadow** (`his.fshd.*`): grows downward from the center hinge as the leaf sweeps overhead.
/// - **Double-Sided Falling Leaf(s)** (`his.fleaf.*` burst intermediates + final `his.flap.*`):
///   front face carries `oldDigit`'s upper half (`0° → -90°`), back face carries `newDigit`'s lower half
///   (`-90° → -180°`), catching directional Metal specular highlights via rigid normals (`isUnlit = false`).
/// - **Side Brass Detent Pawl** (`his.fpawl.*`): lifts `~14°` on release and snaps back into the notch on landing.
struct HistoryCounter: SwiftalView {
    let id: String
    let size: Size2D
    let plate: PrimitiveEmitter
    let wheels: [Digit]
    let spindles: [HistorySpindle]
    let pawls: [PawlAnchor]
    let increaseContrast: Bool

    struct PawlAnchor: Identifiable {
        let id: String
        let row: Int
        let position: Point2D
    }

    struct Digit {
        let id: String
        let counterID: String
        let row: Int
        let place: Int
        let center: Point2D
        let width, height: Float
        let oldNumber: Int
        let number: Int
        let magnitude: Int
        let isTransfer: Bool
        let tumble: Float

        var isFlipping: Bool { oldNumber != number }

        var burstPairs: [(front: Int, back: Int)] {
            guard isFlipping else { return [] }
            let profile = HistoryNumericPhysics.profile(magnitude: magnitude, isTransfer: isTransfer)
            return HistoryNumericPhysics.burstSequence(from: oldNumber, to: number, count: profile.burstLeaves)
        }

        /// Encodes `number` as `-Float(number) * .pi / 5` (matching existing horological detent
        /// convention); `buildFallingLeaf` pre-rotates its local vertices by `+number * π/5 + π`
        /// so at rest the leaf lands flat at exact `180°` showing `newDigit`'s lower half!
        /// Keep `translation.z == 0` here — Z-layer placement lives on the outer `his.fdrop.*`
        /// wrapper so rotating by `+π` at `t = 0` never flips `+z` into `-z` behind `fbase`!
        var settledLeafPose: Transform3D {
            Transform3D(
                translation: .zero,
                rotationEuler: SIMD3(-Float(number) * .pi / 5 - tumble, 0, 0),
                scale: .one
            )
        }

        /// Base plate Z-plane (`0.12`, cleanly in front of `z = 0.0` background Canvas) leaving generous
        /// non-interpenetrating clearance for `fbot (0.24)`, `fshd (0.34)`, `his.flap (0.48)`,
        /// `fleaf.1 (0.62)`, `fleaf.0 (0.76)`, and `fpawl (0.90)`.
        var basePose: Transform3D {
            Transform3D(translation: SIMD3(0, 0, 0.12), rotationEuler: SIMD3(-tumble * 0.25, 0, 0), scale: .one)
        }
    }

    init(id: String, size: Size2D, exposed: Bool = false, draw: (inout PrimitiveEmitter) -> Void) {
        self.id = id
        self.size = size
        self.increaseContrast = HistoryRenderMode.increaseContrast
        let bounds = Rect2D(width: size.width, height: size.height)
        var ink = PrimitiveEmitter(bounds: bounds)
        draw(&ink)
        var face = PrimitiveEmitter(bounds: bounds)
        // Each engraving sits on a short axle reaching back to the rack.
        // Draw axles first so no shaft can cross a switch or a label.
        var rods: [HistorySpindle] = []
        func seat(_ run: TextRun) -> Rect2D {
            let measured = CoreTextMeasurer.shared.measure(run.text, font: run.font).width
            let allowance = Float(run.text.filter(\.isNumber).count) * run.font.size * 0.09
            let span = min(run.frame.width, measured + 5 + allowance)
            let h = min(run.frame.height, run.font.size * 1.38)
            let start = run.alignment == .leading ? run.frame.x :
                (run.alignment == .center ? run.frame.midX - span / 2 : run.frame.maxX - span)
            return Rect2D(x: start, y: run.frame.midY - h / 2, width: span, height: h)
        }
        let seats = ink.textRuns.map(seat)
        if exposed {
            let rows = Dictionary(grouping: seats, by: { $0.midY })
            for (index, y) in rows.keys.sorted().enumerated() {
                guard let row = rows[y], let first = row.min(by: { $0.x < $1.x }),
                      let last = row.max(by: { $0.maxX < $1.maxX }) else { continue }
                let update = id == "update"
                let start: Float = update ? 21 : 0
                let end = min(size.width - (update ? 21 : 3), last.maxX + 9)
                HistoryChassis.rod(&face, Point2D(x: start, y: y), Point2D(x: end, y: y), gauge: 3)
                if end > 7 { HistoryChassis.journal(&face, Point2D(x: end, y: y), 2.8) }
                if id == "strip" || id == "trace" { continue }
                let left = first.maxX + 3
                let right: Float
                if id == "record" && first.width < size.width * 0.57 && y > size.height * 0.30 && y < size.height * 0.60 {
                    right = size.width - 98
                } else if row.count == 2 {
                    right = last.x - 3
                } else if id == "name" {
                    right = size.width - 4
                } else { continue }
                guard right - left >= 14 else { continue }
                for x in [left, right] {
                    HistoryChassis.journal(&face, Point2D(x: x, y: y), 3.6)
                }
                let span = right - left
                let couplerKind = HistoryWorksPlan.current.couplerKind(readoutID: id, rowIndex: index, span: span)
                rods.append(HistorySpindle(id: "his.spindle.\(id).\(index)", a: Point2D(x: left, y: y),
                                           length: span, size: size, kind: couplerKind))
            }
        }
        spindles = rods
        for p in ink.primitives { face.emit(p) }
        var digits: [Digit] = []
        var rowPawls: [Int: Point2D] = [:]
        let isTransfer = id == "update"
        for (row, original) in ink.textRuns.enumerated() {
            var run = original
            if exposed && !(id == "update" && run.frame.height == 24) {
                face.chamferRect(seats[row], cut: 2, fill: HistoryChassis.iron)
                run.color = run.color == HistorySheet.cursor ? RGB(hex: 0xFF9561).rgba :
                    run.color == HistorySheet.teal ? RGB(hex: 0x94E0BF).rgba : HistoryMechanism.ivory
            }
            let characters = Array(run.text)
            guard id != "name", characters.contains(where: { $0.isASCII && $0.isNumber }),
                  !run.text.contains("···"), run.text != "SHA-256" else { face.emit(run); continue }
            let rowNumericValue = HistoryNumericMemory.parsedIntegerValue(from: run.text)
            let height = min(run.font.size * 1.09, run.frame.height)
            let widths = characters.map { ch in
                ch.isNumber ? run.font.size * 0.68 : CoreTextMeasurer.shared.measure(String(ch), font: run.font).width
            }
            let natural = widths.reduce(0, +)
            let factor = min(1, run.frame.width / max(1, natural))
            let used = natural * factor
            let extra = run.frame.width - used
            var x = run.frame.x + (run.alignment == .leading ? 0 : run.alignment == .center ? extra / 2 : extra)
            var index = 0
            while index < characters.count {
                let start = index
                let ch = characters[index]
                if ch.isASCII, let number = ch.wholeNumberValue {
                    let advance = widths[index] * factor
                    let place = characters.count - index - 1
                    let key = "his.flap.\(id).\(row).\(place)"
                    let center = Point2D(x: x + advance / 2, y: run.frame.midY)
                    let flapLag = HistoryRenderMode.flapTumble
                    let tumble = flapLag == 0 ? 0 : flapLag * (0.95 + Float(place % 4) * 0.34)
                    let resolved = HistoryNumericMemory.resolveFlap(
                        id: key, newDigit: number, rowValue: rowNumericValue, isTransfer: isTransfer
                    )
                    digits.append(Digit(
                        id: key, counterID: id, row: row, place: place,
                        center: center, width: advance, height: height,
                        oldNumber: resolved.oldDigit, number: number,
                        magnitude: resolved.magnitude, isTransfer: isTransfer,
                        tumble: tumble
                    ))
                    face.roundedRect(Rect2D(x: x, y: center.y - height * 0.54, width: advance, height: height * 1.08),
                                     fill: HistoryChassis.shadow)
                    if exposed {
                        let candidate = Point2D(x: min(size.width - 4, x + advance + 2.5), y: center.y)
                        if let existing = rowPawls[row] {
                            if candidate.x > existing.x { rowPawls[row] = candidate }
                        } else {
                            rowPawls[row] = candidate
                        }
                    }
                    x += advance
                    index += 1
                } else {
                    let left = x
                    repeat {
                        x += widths[index] * factor
                        index += 1
                    } while index < characters.count && !(characters[index].isASCII && characters[index].isNumber)
                    let text = String(characters[start..<index])
                    var font = run.font
                    font.size *= factor
                    while font.size > 5 && CoreTextMeasurer.shared.measure(text, font: font).width > x - left { font.size -= 0.25 }
                    let box = Rect2D(x: left, y: run.frame.y, width: x - left, height: run.frame.height)
                    face.fitted(text, box, font, run.color, alignment: .center)
                }
            }
        }
        plate = face
        wheels = digits
        pawls = rowPawls.keys.sorted().map { row in
            PawlAnchor(id: "his.fpawl.\(id).\(row)", row: row, position: rowPawls[row]!)
        }
    }

    var body: some SwiftalView {
        let w = size.width, h = size.height
        let contrast = increaseContrast
        return ZStack(alignment: .topLeading) {
            Canvas(size: size) { f, out in out.emitTranslated(plate, dx: f.x, dy: f.y) }
            ForEach(spindles, id: \.id) { $0 }
            ForEach(wheels, id: \.id) { digit in
                digitAssembly(digit, contrast: contrast)
            }
            ForEach(pawls, id: \.id) { pawl in
                let anchor = SIMD3(pawl.position.x / max(1, w), pawl.position.y / max(1, h), 0)
                Surface3D(id: "his.fpawlup.\(id).\(pawl.row)", transform: Transform3D(anchor: anchor)) {
                    Scene3D(id: pawl.id, transform: Transform3D(translation: SIMD3(0, 0, 0.90))) { f in
                        Self.buildDetentPawl(at: Point2D(x: f.x + pawl.position.x, y: f.y + pawl.position.y))
                    }.frame(width: w, height: h)
                }.frame(width: w, height: h)
            }
        }.frame(width: w, height: h)
    }

    /// Renders the complete true 3-layer split-flap assembly for one digit slot:
    /// 1. Static base plate (`his.fbase.*`) showing `newDigit` upper + lower halves & center hinge seam.
    /// 2. Previous bottom overlay (`his.fbot.*`) holding `oldDigit`'s lower half until landing.
    /// 3. Dynamic falling drop shadow (`his.fshdin.*` / `his.fshd.*`) growing from the hinge over the lower half.
    /// 4. Double-sided falling split-flap leaves (`burstPairs`, final leaf carries `digit.id = "his.flap.*"`),
    ///    each wrapped in 2 ballistic GPU layers (`his.fdrop.*` linear + `his.faccel.*` easeOut) + inner recoil!
    private func digitAssembly(_ digit: Digit, contrast: Bool) -> AnySwiftalView {
        let w = size.width, h = size.height
        let anchor = SIMD3(digit.center.x / max(1, w), digit.center.y / max(1, h), 0)
        let burst = digit.burstPairs
        let finalFront = burst.last?.front ?? digit.oldNumber
        let finalBack = digit.number
        let extraLeaves = burst.count > 1 ? Array(burst.dropLast().enumerated()) : []

        return AnySwiftalView(
            ZStack(alignment: .topLeading) {
                // 1. Static base plate (upper = newDigit, lower = newDigit, riveted bronze center hinge seam).
                Scene3D(id: "his.fbase.\(digit.counterID).\(digit.row).\(digit.place)", transform: digit.basePose) { f in
                    Self.buildStaticBase(
                        digit: digit.number,
                        center: Point2D(x: f.x + digit.center.x, y: f.y + digit.center.y),
                        width: digit.width, height: digit.height, contrast: contrast
                    )
                }.frame(width: w, height: h)

                // 2. Old lower half overlay (`opacity = 0` at rest; held opaque `1` by `HistoryDrive` until leaf lands).
                if digit.isFlipping {
                    Scene3D(id: "his.fbot.\(digit.counterID).\(digit.row).\(digit.place)",
                            transform: Transform3D(translation: SIMD3(0, 0, 0.24), opacity: 0)) { f in
                        Self.buildHalfPlate(
                            digit: digit.oldNumber, upper: false,
                            center: Point2D(x: f.x + digit.center.x, y: f.y + digit.center.y),
                            width: digit.width, height: digit.height, contrast: contrast
                        )
                    }.frame(width: w, height: h)

                    // 3. Dynamic falling shadow quad anchored at the center hinge (`y = center.y`).
                    Surface3D(id: "his.fshdin.\(digit.counterID).\(digit.row).\(digit.place)",
                              transform: Transform3D(anchor: anchor, opacity: 1)) {
                        Scene3D(id: "his.fshd.\(digit.counterID).\(digit.row).\(digit.place)",
                                transform: Transform3D(translation: SIMD3(0, 0, 0.34), opacity: 0)) { f in
                            Self.buildDropShadow(
                                center: Point2D(x: f.x + digit.center.x, y: f.y + digit.center.y),
                                width: digit.width, height: digit.height
                            )
                        }.frame(width: w, height: h)
                    }.frame(width: w, height: h)
                }

                // 4a. Intermediate burst leaves (`2-leaf` medium / `3-leaf` surge cascades).
                //     Z-layer translation lives on the outer `his.fdrop.*` wrapper (applied AFTER rotation
                //     in `Transform3D.modelMatrix`), so leaves keep exact front-to-back depth from `0°` to `-180°`:
                //     `fleaf.0 (0.76)` > `fleaf.1 (0.62)` > `his.flap (0.48)` > `fshd (0.34)` > `fbot (0.24)` > `fbase (0.12)`.
                ForEach(extraLeaves, id: \.offset) { idx, pair in
                    let leafID = "his.fleaf.\(idx).\(digit.counterID).\(digit.row).\(digit.place)"
                    let zLayer = 0.48 + Float(extraLeaves.count - idx) * 0.14
                    Surface3D(id: "his.fdrop.\(leafID)", transform: Transform3D(translation: SIMD3(0, 0, zLayer), anchor: anchor)) {
                        Surface3D(id: "his.faccel.\(leafID)", transform: Transform3D(anchor: anchor)) {
                            Scene3D(id: leafID, transform: Transform3D(
                                translation: .zero,
                                rotationEuler: SIMD3(-Float.pi, 0, 0),
                                opacity: 0
                            )) { f in
                                Self.buildFallingLeaf(
                                    frontDigit: pair.front, backDigit: pair.back,
                                    center: Point2D(x: f.x + digit.center.x, y: f.y + digit.center.y),
                                    width: digit.width, height: digit.height, contrast: contrast
                                )
                            }.frame(width: w, height: h)
                        }.frame(width: w, height: h)
                    }.frame(width: w, height: h)
                }

                // 4b. Final landing leaf (carries stable ID `"his.flap.\(id).\(row).\(place)"`).
                //     Pre-rotated by `+number * π/5 + π` around its hinge so `settledLeafPose (-number * π/5)`
                //     lands flat at `180°` showing `newDigit`'s bottom half while preserving exact digit angle encoding.
                Surface3D(id: "his.fdrop.\(digit.id)", transform: Transform3D(translation: SIMD3(0, 0, 0.48), anchor: anchor)) {
                    Surface3D(id: "his.faccel.\(digit.id)", transform: Transform3D(anchor: anchor)) {
                        Scene3D(id: digit.id, transform: digit.settledLeafPose) { f in
                            Self.buildFallingLeaf(
                                frontDigit: finalFront, backDigit: finalBack,
                                center: Point2D(x: f.x + digit.center.x, y: f.y + digit.center.y),
                                width: digit.width, height: digit.height, contrast: contrast,
                                preRotateX: Float(digit.number) * .pi / 5 + .pi
                            )
                        }.frame(width: w, height: h)
                    }.frame(width: w, height: h)
                }.frame(width: w, height: h)
            }.frame(width: w, height: h)
        )
    }

    // MARK: - Split-Flap 3D Geometry Builders (Rigid Normals for Real Metal Shading)

    private static let seamGap: Float = 0.020

    private static func emitQuad(
        into mesh: inout Mesh3D,
        points: [SIMD3<Float>],
        normal: SIMD3<Float>,
        color: ColorRGBA,
        emissive: Float = 0,
        unlit: Bool = false
    ) {
        let base = UInt32(mesh.vertices.count)
        for p in points {
            var v = Vertex3D(position: p, normal: normal, color: color, emissive: emissive)
            v.isUnlit = unlit
            mesh.vertices.append(v)
        }
        mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
    }

    /// Clips a normalized numeral segment `(a, b)` cleanly to the upper (`y <= -seamGap`) or
    /// lower (`y >= +seamGap`) split-flap half.
    private static func clipSegment(_ a: SIMD2<Float>, _ b: SIMD2<Float>, upper: Bool) -> (SIMD2<Float>, SIMD2<Float>)? {
        let bound: Float = upper ? -seamGap : seamGap
        let inA = upper ? (a.y <= bound) : (a.y >= bound)
        let inB = upper ? (b.y <= bound) : (b.y >= bound)
        if !inA && !inB { return nil }
        if inA && inB { return (a, b) }
        let dy = b.y - a.y
        guard abs(dy) > 1e-5 else { return nil }
        let t = (bound - a.y) / dy
        let hit = a + (b - a) * t
        return inA ? (a, hit) : (hit, b)
    }

    /// Appends one brushed-metal split-flap half (`upper` or `lower`) with directional lighting
    /// (`isUnlit = false`, warm emissive preservation) and crisp engraved dark numerals (`isUnlit = true`).
    /// When `mirrorForBackFace == true`, vertices are reflected in Y (`y' = -y`) and face `-Z` so
    /// rotating the leaf `-π` around X lands the bottom half right-side-up facing `+Z`!
    private static func appendHalfFace(
        into mesh: inout Mesh3D,
        digit: Int,
        upper: Bool,
        center: Point2D,
        width: Float,
        height: Float,
        zOffset: Float,
        mirrorForBackFace: Bool,
        contrast: Bool
    ) {
        let emissive: Float = contrast ? 0.56 : 0.24
        let faceNormal = SIMD3<Float>(0, 0, mirrorForBackFace ? -1 : 1)
        let strokeZ = zOffset + (mirrorForBackFace ? -0.012 : 0.012)

        func world(_ lx: Float, _ ly: Float, _ lz: Float) -> SIMD3<Float> {
            let yMapped = mirrorForBackFace ? -ly : ly
            return SIMD3(center.x + lx * width, center.y + yMapped * height, lz)
        }

        // 5-band metallic lamination clipped strictly to upper (`-0.50..-seamGap`) or lower (`+seamGap..+0.50`).
        let bands: [(Float, Float, ColorRGBA)] = [
            (-0.50, -0.42, HistoryMechanism.bronze),
            (-0.42, -0.34, HistoryMechanism.brass),
            (-0.34,  0.32, HistoryMechanism.ivory),
            ( 0.32,  0.41, HistoryChassis.vellum),
            ( 0.41,  0.50, HistoryChassis.copper),
        ]
        let loClip: Float = upper ? -0.50 : seamGap
        let hiClip: Float = upper ? -seamGap : 0.50
        for (a, b, tone) in bands {
            let y0 = max(a, loClip), y1 = min(b, hiClip)
            guard y1 > y0 + 0.002 else { continue }
            emitQuad(
                into: &mesh,
                points: [world(-0.45, y0, zOffset), world(0.45, y0, zOffset),
                         world(0.45, y1, zOffset), world(-0.45, y1, zOffset)],
                normal: faceNormal, color: tone, emissive: emissive, unlit: false
            )
        }

        // Engraved single-line vector numeral clipped cleanly at the horizontal split seam.
        let path = HistoryFigureBank.marks[min(max(0, digit), 9)]
        func xy(_ code: Int) -> SIMD2<Float> {
            SIMD2(Float(code / 10 - 2) * 0.115, Float(code % 10 - 4) * 0.071)
        }
        for (u, v) in zip(path, path.dropFirst()) {
            guard let (a, b) = clipSegment(xy(u), xy(v), upper: upper) else { continue }
            let d = b - a
            let len = hypot(d.x, d.y)
            guard len > 1e-4 else { continue }
            let normal = SIMD2(-d.y, d.x) / len
            let n = normal * SIMD2(0.081, 0.049)
            let cap = (d / len) * 0.024
            let p0 = a - n - cap, p1 = b - n + cap, p2 = b + n + cap, p3 = a + n - cap
            emitQuad(
                into: &mesh,
                points: [world(p0.x, p0.y, strokeZ), world(p1.x, p1.y, strokeZ),
                         world(p2.x, p2.y, strokeZ), world(p3.x, p3.y, strokeZ)],
                normal: faceNormal, color: HistoryChassis.shadow, emissive: 0, unlit: true
            )
        }
    }

    static func buildStaticBase(digit: Int, center: Point2D, width: Float, height: Float, contrast: Bool) -> Mesh3D {
        var mesh = Mesh3D()
        appendHalfFace(into: &mesh, digit: digit, upper: true, center: center, width: width, height: height,
                       zOffset: 0, mirrorForBackFace: false, contrast: contrast)
        appendHalfFace(into: &mesh, digit: digit, upper: false, center: center, width: width, height: height,
                       zOffset: 0, mirrorForBackFace: false, contrast: contrast)
        // Dark horizontal center hinge groove + twin left/right brass hinge knuckles.
        let grooveZ: Float = 0.024
        emitQuad(
            into: &mesh,
            points: [
                SIMD3(center.x - 0.45 * width, center.y - seamGap * height, grooveZ),
                SIMD3(center.x + 0.45 * width, center.y - seamGap * height, grooveZ),
                SIMD3(center.x + 0.45 * width, center.y + seamGap * height, grooveZ),
                SIMD3(center.x - 0.45 * width, center.y + seamGap * height, grooveZ),
            ],
            normal: SIMD3(0, 0, 1), color: HistoryChassis.iron, emissive: 0, unlit: true
        )
        for sx: Float in [-1, 1] {
            let kx = center.x + sx * 0.42 * width
            let kw = max(1.2, 0.09 * width)
            let kh = max(1.6, 0.09 * height)
            emitQuad(
                into: &mesh,
                points: [
                    SIMD3(kx - kw * 0.5, center.y - kh * 0.5, grooveZ + 0.012),
                    SIMD3(kx + kw * 0.5, center.y - kh * 0.5, grooveZ + 0.012),
                    SIMD3(kx + kw * 0.5, center.y + kh * 0.5, grooveZ + 0.012),
                    SIMD3(kx - kw * 0.5, center.y + kh * 0.5, grooveZ + 0.012),
                ],
                normal: SIMD3(0, 0, 1), color: HistoryMechanism.brass, emissive: 0.2, unlit: false
            )
        }
        return mesh
    }

    static func buildHalfPlate(digit: Int, upper: Bool, center: Point2D, width: Float, height: Float, contrast: Bool) -> Mesh3D {
        var mesh = Mesh3D()
        appendHalfFace(into: &mesh, digit: digit, upper: upper, center: center, width: width, height: height,
                       zOffset: 0, mirrorForBackFace: false, contrast: contrast)
        return mesh
    }

    /// True double-sided falling split-flap leaf pivoting at `y = center.y`:
    /// - Front face (`+z`, visible `0° → -90°`): `frontDigit`'s UPPER half.
    /// - Back face (`-z`, visible `-90° → -180°`): `backDigit`'s LOWER half (reflected so `-π` lands right-side-up!).
    /// Optional `preRotateX` pre-indexes vertices & normals rigidly around the hinge `(center.x, center.y, 0)`.
    /// Appends two unindexed symmetric sentinel vertices so `Mesh3DInstance.modelMatrix` (which pivots around
    /// `mesh.bounds` center for `anchor = (0.5, 0.5, 0)`) ALWAYS pivots at exact `(center.x, center.y, 0)`!
    static func buildFallingLeaf(frontDigit: Int, backDigit: Int, center: Point2D,
                                 width: Float, height: Float, contrast: Bool,
                                 preRotateX: Float = 0) -> Mesh3D {
        var mesh = Mesh3D()
        let halfThickness: Float = 0.035
        appendHalfFace(into: &mesh, digit: frontDigit, upper: true, center: center, width: width, height: height,
                       zOffset: halfThickness, mirrorForBackFace: false, contrast: contrast)
        appendHalfFace(into: &mesh, digit: backDigit, upper: false, center: center, width: width, height: height,
                       zOffset: -halfThickness, mirrorForBackFace: true, contrast: contrast)
        if preRotateX != 0 {
            let c = cos(preRotateX), s = sin(preRotateX)
            for i in mesh.vertices.indices {
                let p = mesh.vertices[i].position
                let dy = p.y - center.y
                let dz = p.z
                mesh.vertices[i].position = SIMD3(p.x, center.y + dy * c - dz * s, dy * s + dz * c)
                let n = mesh.vertices[i].normal
                mesh.vertices[i].normal = SIMD3(n.x, n.y * c - n.z * s, n.y * s + n.z * c)
            }
        }
        let r = max(0.50 * height, 0.45 * width) + halfThickness + 0.05
        var loSentinel = Vertex3D(position: SIMD3(center.x - r, center.y - r, -r), normal: SIMD3(0, 0, 1), color: .clear)
        var hiSentinel = Vertex3D(position: SIMD3(center.x + r, center.y + r, r), normal: SIMD3(0, 0, 1), color: .clear)
        loSentinel.isUnlit = true
        hiSentinel.isUnlit = true
        mesh.vertices.append(loSentinel)
        mesh.vertices.append(hiSentinel)
        return mesh
    }

    /// Dynamic drop shadow quad cast over the lower half-plate as the leaf falls past `20° → 160°`.
    static func buildDropShadow(center: Point2D, width: Float, height: Float) -> Mesh3D {
        var mesh = Mesh3D()
        let x0 = center.x - 0.45 * width, x1 = center.x + 0.45 * width
        let y0 = center.y + seamGap * height, y1 = center.y + 0.50 * height
        emitQuad(
            into: &mesh,
            points: [SIMD3(x0, y0, 0), SIMD3(x1, y0, 0), SIMD3(x1, y1, 0), SIMD3(x0, y1, 0)],
            normal: SIMD3(0, 0, 1), color: ColorRGBA(r: 0.03, g: 0.02, b: 0.01, a: 1),
            emissive: 0, unlit: true
        )
        return mesh
    }

    /// Small brass detent pawl + ruby pivot mounted at the side of an exposed counter bank.
    static func buildDetentPawl(at p: Point2D) -> Mesh3D {
        var mesh = Mesh3D()
        let body = Rect2D(x: p.x - 1.4, y: p.y - 3.6, width: 3.2, height: 6.4)
        mesh.block(body, cut: 0.9, bottom: -0.4, top: 0.9,
                   face: HistoryMechanism.brass, wall: HistoryChassis.iron, rim: HistoryMechanism.ivory)
        let tip = Rect2D(x: p.x - 2.6, y: p.y - 1.2, width: 2.0, height: 2.4)
        mesh.block(tip, cut: 0.5, bottom: 0.1, top: 1.1,
                   face: HistoryChassis.copper, wall: HistoryMechanism.bronze, rim: HistoryMechanism.ivory)
        let pin = Rect2D(x: p.x - 0.9, y: p.y - 0.9, width: 1.8, height: 1.8)
        mesh.block(pin, cut: 0.4, bottom: 0.7, top: 1.4,
                   face: HistorySheet.cursor, wall: HistoryMechanism.bronze, rim: HistoryMechanism.ivory)
        return mesh
    }
}

/// Each readout has an independent, orthographic depth range for its leaves.
struct HistoryReadout: SwiftalView {
    let id: String
    let counter: HistoryCounter
    let flat3D: Bool

    init(_ id: String, _ width: Float, _ height: Float, draw: (Rect2D, inout PrimitiveEmitter) -> Void) {
        self.id = id
        self.flat3D = HistoryRenderMode.flat3D
        let size = Size2D(width: width, height: height)
        counter = HistoryCounter(id: id, size: size, exposed: !id.hasPrefix("history.section.")) { ink in draw(ink.bounds, &ink) }
    }

    var body: some SwiftalView {
        let size = counter.size
        if flat3D || (counter.wheels.isEmpty && counter.spindles.isEmpty && counter.pawls.isEmpty) {
            return AnySwiftalView(counter)
        }
        var camera = Camera3D.standard2D(viewport: size)
        camera.orthographic = true
        return AnySwiftalView(Viewport3D(id: "his.window." + id, camera: camera, depthBuffer: .automatic) {
            counter
        }.frame(width: size.width, height: size.height))
    }
}
