import CoreGraphics
import CydeckCore
import Foundation
import os
import Swiftal
import simd

/// The Main Panel uses recessed planes. Only the HIS internal board also has solid geometry.
///
/// Every recessed plane is placed with a rest-pose compensation (`plane(...)`): at zero head shift it
/// projects exactly onto its flat layout scaled by `k` about its pivot, so only the hover parallax and
/// `depthBrightness` reveal its depth. Focal UI stays on `z == 0` and never moves under parallax.
enum PanelSpatial {
    static let viewportID = "panel.spatial"
    static let stageViewportID = "anatomy.stage"
    static let gridLayer = "panel.grid"
    static let coreLayer = "anatomy.core"
    static let processLayer = "process.content"
    /// The rising stratum body (or CFG sheet) during a `Z0 ↔ Z1 ↔ Z2` switch.
    static let stratumLayer = "panel.stratum"
    /// Viewports whose camera follows the pointer.
    static let parallaxViewports = [viewportID, stageViewportID]
    static let cameraIDs = parallaxViewports + [HistoryBoard.viewportID]

    static let fovDegrees: Float = 45
    /// Head shift at the panel edge. With a 760 pt panel this moves `z = -86` by ~2.7 pt.
    static let maxParallax: Float = 32
    static let gridZ: Float = -36
    static let gridBrightness: Float = 0.78
    static let coreZ: (internal: Float, implants: Float) = (-12, -86)
    static let coreBrightness: (internal: Float, implants: Float) = (1, 0.64)
    static let coreScale: (internal: Float, implants: Float) = (1, 0.94)
    static let processZ: Float = -22
    static let processBrightness: Float = 0.55

    /// Eye distance of the panel camera (`Camera3D.standard2D` at 45°).
    static func distance(panelHeight: Float) -> Float {
        max(1, panelHeight) * 0.5 / tan(fovDegrees * .pi / 360)
    }

    static func panelCamera(_ size: Size2D) -> Camera3D {
        .standard2D(viewport: size, fovDegrees: fovDegrees)
    }

    /// Camera of a nested viewport that shares the panel's eye distance, so equal depths shift equally.
    /// Its `z == 0` plane still maps 1:1 onto the nested frame.
    static func nestedCamera(_ size: Size2D, distance: Float) -> Camera3D {
        let w = max(size.width, 1), h = max(size.height, 1)
        let fov = 2 * atan(h * 0.5 / distance) * 180 / .pi
        return Camera3D(position: SIMD3(w * 0.5, h * 0.5, distance), target: SIMD3(w * 0.5, h * 0.5, 0),
                        up: SIMD3(0, -1, 0), fovDegrees: fov, near: distance * 0.05, far: distance * 20)
    }

    /// Placement of a plane at depth `z` (< 0 recedes) whose zero-parallax projection is its flat layout
    /// scaled by `k` about `pivot`. `pivot` and `center` (the camera axis) are viewport-local points; `anchor`
    /// must put the surface's pivot at `pivot`.
    static func plane(z: Float, scale k: Float = 1, pivot: SIMD2<Float>, center: SIMD2<Float>, distance d: Float,
                      anchor: SIMD2<Float> = SIMD2(0.5, 0.5), brightness: Float = 1, opacity: Float = 1) -> Transform3D {
        let g = d / max(1e-3, d - z)
        let s = k / g
        let t = (pivot - center) * (1 / g - 1)
        return Transform3D(translation: SIMD3(t.x, t.y, z), scale: SIMD3(s, s, 1),
                           anchor: SIMD3(anchor.x, anchor.y, 0), opacity: opacity, depthBrightness: brightness)
    }

    /// Screen shift of a point at depth `z` for a head shift of `offset` pt (focal plane: 0).
    static func parallaxShift(z: Float, offset: Float, distance d: Float) -> Float {
        offset * -z / (d - z)
    }

    /// Head shift for a pointer at `point` (top-left origin) over a panel of `size`: ±`maxParallax` at the edges.
    static func parallaxOffset(pointer point: CGPoint, in size: CGSize) -> SIMD2<Float> {
        guard size.width > 0, size.height > 0 else { return .zero }
        let nx = Float((point.x - size.width / 2) / (size.width / 2))
        let ny = Float((point.y - size.height / 2) / (size.height / 2))
        return SIMD2(max(-1, min(1, nx)), max(-1, min(1, ny))) * maxParallax
    }

    /// Grid stratum: a full-panel plane behind the focal UI.
    static func gridTransform(_ size: Size2D) -> Transform3D {
        let center = SIMD2(size.width, size.height) * 0.5
        return plane(z: gridZ, pivot: center, center: center, distance: distance(panelHeight: size.height),
                     brightness: gridBrightness)
    }

    /// Process tab body elevating from `z = -22` to the focal plane as `reveal` goes `0 → 1` (identity at 1).
    /// `panelHeight` is the live panel height: the camera distance follows `S.fit` on small displays.
    static func processTransform(reveal: Float, panelHeight: Float = Float(S.panelHeight)) -> Transform3D {
        rising(reveal: reveal, panelHeight: panelHeight, shrink: 0.04)
    }

    /// Incoming stratum (or the CFG sheet) rising from `z = -22` (`depthBrightness 0.55 → 1`, opacity `0 → 1`).
    /// Identity at `reveal == 1`, so a settled stratum is flat.
    static func stratumTransform(reveal: Float, panelHeight: Float) -> Transform3D {
        rising(reveal: reveal, panelHeight: panelHeight, shrink: 0.03)
    }

    /// Keeps the projected size at `k` (no extra perspective shrink): the content converges toward the camera axis
    /// as it rises, then lands exactly on its flat layout.
    private static func rising(reveal: Float, panelHeight: Float, shrink: Float) -> Transform3D {
        let r = SwiftalSharedComponents.clamp01(reveal)
        guard r < 1 else { return .identity }
        let z = processZ * (1 - r)
        let d = distance(panelHeight: panelHeight)
        let k = 1 - shrink * (1 - r)
        return Transform3D(translation: SIMD3(0, 0, z), scale: SIMD3(k * (d - z) / d, k * (d - z) / d, 1),
                           opacity: SwiftalSharedComponents.smoothstep(0, 0.7, r),
                           depthBrightness: SwiftalSharedComponents.lerp(processBrightness, 1, r))
    }

    /// The anatomy core plane flattened onto its zero-parallax projection (scale `k` about the chassis pivot).
    /// Used while `Z0` itself rides the rising stratum plane: a nested `Viewport3D` re-projects from its flat frame
    /// and would detach the cutaway from its cards, whereas a nested `Surface3D` composes with the parent plane.
    static func flatCore(_ geo: AnatomyStageGeometry, _ phases: AnatomyChoreography) -> Transform3D {
        let k = phases.coreScale
        return geo.devicePose(Transform3D(scale: SIMD3(k, k, 1), anchor: SIMD3(geo.anchor.x, geo.anchor.y, 0),
                                          depthBrightness: phases.coreBrightness))
    }
}

/// Phases of the `INTERNAL ↔ IMPLANTS` choreography as pure functions of the eased `implantBlend`.
/// Returning to `INTERNAL` plays the same curve backwards.
struct AnatomyChoreography: Equatable, Sendable {
    let t: Float

    init(_ blend: Float) { t = SwiftalSharedComponents.clamp01(blend) }

    private func step(_ a: Float, _ b: Float) -> Float { SwiftalSharedComponents.smoothstep(a, b, t) }

    var isSettled: Bool { t <= 0 || t >= 1 }

    // Phase 1 · target-core card folding `t ∈ [0, 0.45]`.
    static let foldEnd: Float = 0.45
    /// INTERNAL card text, value and bar opacity (gone before the frame gets narrow).
    var internalContent: Float { 1 - step(0, 0.22) }
    /// Fold progress `0...1` (card on its slot → card seated on its die).
    var fold: Float { SwiftalSharedComponents.clamp01(t / Self.foldEnd) }
    /// Card surface fill fades so the die shows through as the card seats.
    var cardFill: Float { 1 - step(0.28, 0.44) }
    /// Card chamfer frame dissolves into the die once seated.
    var cardFrame: Float { 1 - step(0.45, 0.52) }
    /// Seat-lock outline envelope over `t ∈ [0.34, 0.50]` (0 outside).
    var seatLock: Float {
        guard t > 0.34, t < 0.50 else { return 0 }
        return sin((t - 0.34) / 0.16 * .pi)
    }
    var seatLockProgress: Float { SwiftalSharedComponents.clamp01((t - 0.34) / 0.16) }

    // Phase 2 · core recession `t ∈ [0.06, 0.84]`.
    var recess: Float { step(0.06, 0.84) }
    var coreZ: Float { SwiftalSharedComponents.lerp(PanelSpatial.coreZ.internal, PanelSpatial.coreZ.implants, recess) }
    var coreScale: Float {
        SwiftalSharedComponents.lerp(PanelSpatial.coreScale.internal, PanelSpatial.coreScale.implants, recess)
    }
    var coreBrightness: Float {
        SwiftalSharedComponents.lerp(PanelSpatial.coreBrightness.internal, PanelSpatial.coreBrightness.implants, recess)
    }
    /// Aperture brackets and reticle.
    var aperture: Float { step(0.55, 0.95) }
    /// Internal dies (packages) stay live inside the recessed core; the port LED bar anchors the bus without
    /// covering the silicon with an opaque I/O matrix box.
    var dieAlpha: Float { 1 }
    var matrixAlpha: Float { 0 }
    var portAlpha: Float { step(0.30, 0.56) }

    // Phase 3 · bus extension and implant expansion `t ∈ [0.36, 1]`.
    var bus: Float { step(0.36, 0.80) }
    /// Implant card frames grow from the outer rails; strictly after every internal card has seated.
    var implantExpand: Float { step(0.56, 0.92) }
    var implantContent: Float { step(0.84, 1.0) }
    var rails: Float { step(0.46, 0.60) * (1 - step(0.92, 1.0)) }

    // Inspector: height glides while texts crossfade in disjoint windows (never both visible).
    var inspectorHeight: Float { step(0.25, 0.75) }
    var inspectorInternal: Float { 1 - step(0.08, 0.40) }
    var inspectorImplant: Float { step(0.60, 0.92) }
    var inspectorBorder: Float { step(0.35, 0.65) }

    /// Cubic in-out.
    static func ease(_ x: Float) -> Float {
        let u = SwiftalSharedComponents.clamp01(x)
        return u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2
    }
}

/// Exact stage-local geometry of the anatomy stage (gauge, two slot columns and the Mac cutaway).
/// Stage-local points are also the world points of the nested `anatomy.stage` viewport.
struct AnatomyStageGeometry: Equatable, Sendable {
    let layout: MacAnatomyLayout
    let stage: CydeckStageLayout

    /// Glide of each card's seat onto its die, planned once per layout so no two cards ever overlap.
    private(set) var glides: [MetricID: Glide] = [:]

    enum Glide: CaseIterable, Sendable { case direct, horizontalFirst, verticalFirst }

    init(layout: MacAnatomyLayout, width: Float) {
        self.layout = layout
        stage = CydeckStageLayout.resolve(stage: .panelInternal, width: CGFloat(width), onBoard: layout.onBoard)
        guard !layout.onBoard else { return }
        let key = "\(layout.factor.rawValue)@\(width)"
        if let cached = Self.glideCache.withLock({ $0[key] }) {
            glides = cached
        } else {
            let plan = planGlides()
            Self.glideCache.withLock { $0[key] = plan }
            glides = plan
        }
    }

    /// Plans keyed by form factor and stage width (a handful of entries per process).
    private static let glideCache = OSAllocatedUnfairLock<[String: [MetricID: Glide]]>(initialState: [:])

    var size: Size2D { Size2D(width: stage.contentWidth, height: stage.stageHeight) }
    var schematic: Rect2D { stage.schematicRect }
    var schematicSize: CGSize { CGSize(width: CGFloat(schematic.width), height: CGFloat(schematic.height)) }

    private func toStage(_ r: CGRect) -> Rect2D {
        Rect2D(x: schematic.x + Float(r.minX), y: schematic.y + Float(r.minY), width: Float(r.width), height: Float(r.height))
    }

    private func toStage(_ p: CGPoint) -> SIMD2<Float> {
        SIMD2(schematic.x + Float(p.x), schematic.y + Float(p.y))
    }

    var board: Rect2D { toStage(layout.board(in: schematicSize)) }
    /// Scale pivot of the core plane: the chassis center.
    var pivot: SIMD2<Float> { SIMD2(board.x + board.width / 2, board.y + board.height / 2) }
    var center: SIMD2<Float> { SIMD2(size.width, size.height) * 0.5 }
    var anchor: SIMD2<Float> { SIMD2(pivot.x / max(1, size.width), pivot.y / max(1, size.height)) }

    func slot(_ id: MetricID) -> Rect2D { stage.slotRects[id] ?? .zero }

    /// Target die of each INTERNAL card (flat, core-plane coordinates): the callout package, or the whole
    /// battery bank.
    func die(_ id: MetricID) -> Rect2D {
        let transform = layout.transform(in: schematicSize)
        guard let bank = layout.components[id], let first = bank.first else { return .zero }
        let unit = id == .battery ? bank.dropFirst().reduce(first) { $0.union($1) } : first
        return toStage(unit.applying(transform))
    }

    // MARK: Core plane projection (zero parallax)

    func project(_ p: SIMD2<Float>, k: Float) -> SIMD2<Float> { pivot + k * (p - pivot) }
    func unproject(_ p: SIMD2<Float>, k: Float) -> SIMD2<Float> { pivot + (p - pivot) / max(1e-3, k) }

    func project(_ r: Rect2D, k: Float) -> Rect2D {
        let o = project(SIMD2(r.x, r.y), k: k)
        return Rect2D(x: o.x, y: o.y, width: r.width * k, height: r.height * k)
    }

    func unproject(_ r: Rect2D, k: Float) -> Rect2D {
        let o = unproject(SIMD2(r.x, r.y), k: k)
        let s = 1 / max(1e-3, k)
        return Rect2D(x: o.x, y: o.y, width: r.width * s, height: r.height * s)
    }

    func stageCamera(distance: Float) -> Camera3D {
        var camera = PanelSpatial.nestedCamera(size, distance: distance)
        // Parallel edges keep near and far labels the same size. This projection also
        // keeps the whole board in front of the panel's perspective grid.
        camera.orthographic = layout.onBoard
        return camera
    }

    func coreTransform(_ phases: AnatomyChoreography, distance: Float) -> Transform3D {
        if layout.onBoard { return PanelSpatial.flatCore(self, phases) }
        return PanelSpatial.plane(z: phases.coreZ, scale: phases.coreScale, pivot: pivot, center: center,
                                  distance: distance, anchor: anchor, brightness: phases.coreBrightness)
    }

    /// A shallow three-quarter view confined to the HIS cutaway. The gauge stays upright.
    fileprivate func devicePose(_ plane: Transform3D) -> Transform3D {
        guard layout.onBoard else { return plane }
        var pose = plane
        pose.rotationEuler = SIMD3(0.48, -0.42, -0.105)
        pose.scale *= SIMD3(1, 0.97, 1)
        return pose
    }

    // MARK: Phase 1 · target-core card folding

    /// Folding card rect in core-plane coordinates. It starts exactly on its focal slot (unprojected through
    /// the current plane scale), first folds in place down to a die-sized seat inside its own slot (slots are
    /// disjoint, so no two cards can touch), then that seat glides straight onto its die. All six seats share
    /// one eased parameter, which keeps their straight paths apart.
    func foldRect(_ id: MetricID, _ phases: AnatomyChoreography) -> Rect2D {
        let start = unproject(slot(id), k: phases.coreScale)
        let end = die(id)
        let seat = Self.seat(end, in: start)
        let u = phases.fold
        let split = Self.foldSplit
        if u <= split {
            return SwiftalSharedComponents.lerpRect(start, seat, AnatomyChoreography.ease(u / split))
        }
        let e = AnatomyChoreography.ease((u - split) / (1 - split))
        return Self.glide(seat, end, e, glides[id] ?? .direct)
    }

    /// Seat → die translation: straight, or an orthogonal L (one axis, then the other).
    static func glide(_ seat: Rect2D, _ die: Rect2D, _ e: Float, _ path: Glide) -> Rect2D {
        let c = SwiftalSharedComponents.clamp01
        let (ex, ey): (Float, Float) = switch path {
        case .direct: (e, e)
        case .horizontalFirst: (c(2 * e), c(2 * e - 1))
        case .verticalFirst: (c(2 * e - 1), c(2 * e))
        }
        let l = SwiftalSharedComponents.lerp
        return Rect2D(x: l(seat.x, die.x, ex), y: l(seat.y, die.y, ey),
                      width: l(seat.width, die.width, e), height: l(seat.height, die.height, e))
    }

    /// Plans every card's glide together: of the 3^6 combinations, the one with no overlapping pair across
    /// the whole glide and the most straight paths wins (the in-place collapse cannot collide: slots are
    /// disjoint). Pairwise hits are tabulated once, so the search is a few hundred integer sums.
    private func planGlides() -> [MetricID: Glide] {
        let times = stride(from: AnatomyChoreography.foldEnd * Self.foldSplit, through: AnatomyChoreography.foldEnd,
                           by: 0.005).map { AnatomyChoreography(Float($0)) }
        let ids = (MetricID.left + MetricID.right).filter { die($0).width > 0 }
        let paths = Glide.allCases
        let tracks: [[[Rect2D]]] = ids.map { id in
            paths.map { path in
                times.map { p in
                    let e = AnatomyChoreography.ease((p.fold - Self.foldSplit) / (1 - Self.foldSplit))
                    return Self.glide(Self.seat(die(id), in: unproject(slot(id), k: p.coreScale)), die(id), e, path)
                }
            }
        }
        func hits(_ a: [Rect2D], _ b: [Rect2D]) -> Int {
            zip(a, b).filter { a, b in a.x + 0.5 < b.maxX && b.x + 0.5 < a.maxX && a.y + 0.5 < b.maxY && b.y + 0.5 < a.maxY }.count
        }
        var pair = [[Int]](repeating: [Int](repeating: 0, count: ids.count * paths.count), count: ids.count * paths.count)
        for i in ids.indices {
            for j in ids.indices where j > i {
                for pi in paths.indices {
                    for pj in paths.indices {
                        pair[i * paths.count + pi][j * paths.count + pj] = hits(tracks[i][pi], tracks[j][pj])
                    }
                }
            }
        }
        var best: (cost: Int, choice: [Int]) = (.max, [Int](repeating: 0, count: ids.count))
        var choice = [Int](repeating: 0, count: ids.count)
        func search(_ i: Int, _ overlap: Int) {
            guard overlap * 100 < best.cost else { return }
            guard i < ids.count else {
                let cost = overlap * 100 + choice.filter { $0 != 0 }.count
                if cost < best.cost { best = (cost, choice) }
                return
            }
            for pi in paths.indices {
                choice[i] = pi
                let added = (0..<i).reduce(0) { $0 + pair[$1 * paths.count + choice[$1]][i * paths.count + pi] }
                search(i + 1, overlap + added)
            }
        }
        search(0, 0)
        return Dictionary(uniqueKeysWithValues: zip(ids, best.choice.map { paths[$0] }))
    }

    /// Fraction of the fold spent collapsing in place before the seat travels.
    static let foldSplit: Float = 0.42

    /// `die`-sized rect clamped inside `slot`, as close to the die as the slot allows.
    static func seat(_ die: Rect2D, in slot: Rect2D) -> Rect2D {
        let w = min(die.width, slot.width), h = min(die.height, slot.height)
        let x = min(max(die.x, slot.x), slot.maxX - w)
        let y = min(max(die.y, slot.y), slot.maxY - h)
        return Rect2D(x: x, y: y, width: w, height: h)
    }

    // MARK: Phase 2 · aperture

    /// Focal aperture frame around the recessed chassis (zero-parallax projection, outset 2.5 pt).
    func aperture(k: Float) -> Rect2D {
        let r = project(board, k: k)
        return Rect2D(x: r.x - 2.5, y: r.y - 2.5, width: r.width + 5, height: r.height + 5)
    }

    // MARK: Phase 3 · bus traces (focal plane)

    /// I/O port LED of an implant slot (core-plane coordinates).
    func led(_ slot: ImplantSlotID) -> SIMD2<Float> {
        toStage(layout.ledCenter(slot).applying(layout.transform(in: schematicSize)))
    }

    var ledRadius: Float {
        let bar = layout.portBarRect.applying(layout.transform(in: schematicSize))
        return Float(max(2.2, min(3.4, bar.height * 0.26)))
    }

    /// Lowest y coordinate reached by the nested bottom bus lanes at core scale `k`.
    func busBottom(k: Float) -> Float {
        let bar = layout.portBarRect.applying(layout.transform(in: schematicSize))
        let barBottom = project(SIMD2(0, schematic.y + Float(bar.maxY)), k: k).y
        return min(size.height - 3, barBottom + 4 + 3.5 * 2)
    }

    /// Orthogonal bus route from an implant slot's inner edge to its port LED (focal, projected at `k`),
    /// with every bend cut at 45°. Each side uses nested lanes so the three traces never cross.
    func busRoute(_ slot: ImplantSlotID, k: Float) -> [SIMD2<Float>] {
        let left = ImplantSlotID.left.contains(slot)
        let rows = left ? ImplantSlotID.left : ImplantSlotID.right
        let row = rows.firstIndex(of: slot) ?? 0
        let metric = slot.slotContainer
        let card = self.slot(metric)
        let sign: Float = left ? 1 : -1
        let edge = left ? card.maxX : card.x
        let start = SIMD2(edge, card.y + card.height / 2)
        let laneOffsets: [Float] = [7, 4.75, 2.5]
        let laneX = edge + sign * laneOffsets[min(row, 2)]
        let bar = layout.portBarRect.applying(layout.transform(in: schematicSize))
        let barBottom = project(SIMD2(0, schematic.y + Float(bar.maxY)), k: k).y
        let busY = min(size.height - 3, barBottom + 4 + 3.5 * Float(row))
        let ledPoint = project(led(slot), k: k)
        let ledBottom = ledPoint.y + ledRadius * k + 0.5
        let points = [start, SIMD2(laneX, start.y), SIMD2(laneX, busY), SIMD2(ledPoint.x, busY),
                      SIMD2(ledPoint.x, ledBottom)]
        return Self.chamfered(points, cut: 2.5)
    }

    // MARK: Polyline helpers

    /// Orthogonal polyline with every bend cut at 45°.
    static func chamfered(_ points: [SIMD2<Float>], cut: Float) -> [SIMD2<Float>] {
        guard points.count > 2 else { return points }
        var out = [points[0]]
        for i in 1..<(points.count - 1) {
            let a = points[i - 1], v = points[i], b = points[i + 1]
            let la = simd_length(a - v), lb = simd_length(b - v)
            guard la > 0.01, lb > 0.01 else { out.append(v); continue }
            let da = (a - v) / la, db = (b - v) / lb
            if abs(simd_dot(da, db)) > 0.99 { out.append(v); continue }
            // One cut length on both legs keeps the bevel at exactly 45°.
            let c = min(cut, la / 2, lb / 2)
            out.append(v + da * c)
            out.append(v + db * c)
        }
        out.append(points[points.count - 1])
        return out
    }

    static func length(_ points: [SIMD2<Float>]) -> Float {
        zip(points, points.dropFirst()).reduce(0) { $0 + simd_length($1.1 - $1.0) }
    }

    /// Sub-polyline between arc-length fractions `from` and `to`.
    static func trimmed(_ points: [SIMD2<Float>], from: Float, to: Float) -> [SIMD2<Float>] {
        let total = length(points)
        let a = SwiftalSharedComponents.clamp01(from) * total, b = SwiftalSharedComponents.clamp01(to) * total
        guard total > 0, b > a else { return [] }
        var out = [SIMD2<Float>]()
        var walked: Float = 0
        for (p, q) in zip(points, points.dropFirst()) {
            let len = simd_length(q - p)
            let s0 = walked, s1 = walked + len
            walked = s1
            guard len > 0, s1 >= a, s0 <= b else { continue }
            let u0 = max(0, (a - s0) / len), u1 = min(1, (b - s0) / len)
            if out.isEmpty { out.append(p + (q - p) * u0) }
            out.append(p + (q - p) * u1)
        }
        return out
    }
}

extension MacAnatomyLayout {
    /// Port LEDs left → right. Each side's top slot takes its outermost LED, so nested bus lanes never cross.
    static let ledOrder: [ImplantSlotID] = [.dock, .optics, .audio, .uplink, .link, .storage]

    /// Normalized chassis center of an implant slot's port LED on the bottom I/O bar.
    func ledCenter(_ slot: ImplantSlotID) -> CGPoint {
        let bar = portBarRect
        let index = CGFloat(Self.ledOrder.firstIndex(of: slot) ?? 0)
        return CGPoint(x: bar.minX + (index + 0.5) / CGFloat(Self.ledOrder.count) * bar.width, y: bar.midY)
    }
}
