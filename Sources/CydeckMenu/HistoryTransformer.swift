import CydeckCore
import Foundation
import Swiftal
import simd

/// Synchronous render flags active while building Deus Ex sub-assemblies inside a
/// single parent perspective `Viewport3D` during the Main ↔ HUD Transformer sequence.
enum HistoryRenderMode {
    /// Suppresses nested `Viewport3D` wrappers so readouts and drum registers inherit
    /// the parent perspective 3D hinge matrices.
    @TaskLocal static var flat3D = false
    /// Extra Y-axis tumble factor applied to `HistoryFigureBank` brass decimal drums.
    @TaskLocal static var drumTumble: Float = 0
    /// Extra X-axis flip-settle lag applied to `HistoryCounter` split-flap digits (`0` at rest).
    @TaskLocal static var flapTumble: Float = 0
    /// Per-column vertical drop & spin deployment for the 3-column Difference Engine cage.
    @TaskLocal static var registerColumns: SIMD3<Float>? = nil
    /// Mirrors `Theme.Options.increaseContrast` so metallic flap/drum optics preserve legibility.
    @TaskLocal static var increaseContrast = false
}

/// Selectable Deus Ex Transformer v2 outer-shell opening style & clockwork cadence.
///
/// Follows Visual Language v2 (`docs/design/DEUS_EX_TRANSFORMER_VISUAL_LANGUAGE.md`):
/// - Strictly forbids non-physical shrinking (`scale < 1`), diagonal free-flight, mid-air alpha fade,
///   and temporary booms.
/// - Stage 1 opens the outer skin across the ENTIRE panel to expose the permanent internal clockwork
///   skeleton (leadscrews, 7-tier telescoping brass drawer rails, meshing spur gears, toothed rack).
/// - Stage 2 stacks every section strictly outside-in layer by layer at `1:1` rigid scale (`scale == .one`).
/// - Stage 3 slides the 3 compact folded cassettes into the rear board core vault and moves the carriage.
/// - Stage 4 seals the 9 board armor dies, 16 locking pins, and 4 corner cam-pawls.
struct HistoryTransformerVariant: Equatable, Hashable, Sendable {
    enum ShellOpenStyle: String, CaseIterable, Sendable {
        /// S1 (Recommended): Split sliding shutters + low-profile top louver tilt, giving an
        /// unobstructed window over the exposed brass leadscrews, 7-tier drawer rails, and gears.
        case splitShutter

        /// S2: Every outer skin plate swings open ~86° on its edge bronze knuckle-hinge pin like
        /// heavy armored watchmaker inspection hatches, creating sculptural overlapping 3D flaps.
        case hingedFlap
    }

    var shellStyle: ShellOpenStyle
    var expandDuration: Double
    var collapseDuration: Double

    init(shellStyle: ShellOpenStyle = .hingedFlap,
         expandDuration: Double = 2.20,
         collapseDuration: Double = 2.00) {
        self.shellStyle = shellStyle
        self.expandDuration = expandDuration
        self.collapseDuration = collapseDuration
    }

    static let active: HistoryTransformerVariant = {
        let env = ProcessInfo.processInfo.environment
        let style = env["CYDECK_HIS_SHELL_STYLE"].flatMap(ShellOpenStyle.init(rawValue:)) ?? .hingedFlap
        return HistoryTransformerVariant(shellStyle: style)
    }()
}

/// Reversible 4-stage mechanical Transformer v2 pose:
/// **Stage 1 (Outer Shell Open & Skeleton Reveal)** → **Stage 2 (Outside-In Layer-by-Layer Stacking)**
/// → **Stage 3 (1:1 Core Slot Ingestion & Carriage Shift)** → **Stage 4 (Board Armor Seal & HUD Lock)**.
///
/// Expansion (`0 → 1`) is the exact mechanical time-inverse of Collapse (`1 → 0`).
struct HistoryTransformerPose: Equatable, Sendable {
    let progress: Float
    let panelSize: Size2D
    let hudRect: Rect2D
    let boardDestination: Rect2D
    let hasAnatomy: Bool
    let isCollapsing: Bool
    let variant: HistoryTransformerVariant
    let works: HistoryWorksPlan

    init(progress: Float, panelSize: Size2D, hudRect: Rect2D, historyWidth: Float,
         hasAnatomy: Bool, isCollapsing: Bool = false,
         variant: HistoryTransformerVariant = .active,
         works: HistoryWorksPlan = .current) {
        self.progress = SwiftalSharedComponents.clamp01(progress)
        self.panelSize = panelSize
        self.hudRect = hudRect
        self.boardDestination = Rect2D(
            x: panelSize.width - Float(S.panelInset) - historyWidth,
            y: HistorySheet.stageTop,
            width: historyWidth,
            height: HistorySheet.stageHeight
        )
        self.hasAnatomy = hasAnatomy
        self.isCollapsing = isCollapsing
        self.variant = variant
        self.works = works
    }

    /// Unified collapse coordinate `c ∈ [0, 1]` (`0` = settled Main Panel, `1` = settled Compact HUD).
    var collapseTime: Float { 1 - progress }

    // MARK: - Precision Mechanical Curves

    static func window(_ t: Float, _ lo: Float, _ hi: Float) -> Float {
        guard hi > lo else { return t >= hi ? 1 : 0 }
        let u = min(1, max(0, (t - lo) / (hi - lo)))
        return u * u * (3 - 2 * u)
    }

    /// Mechanical detent curve: exact `0` at `0`, exact `1` at `1`, with a crisp catch snap.
    static func detent(_ u: Float) -> Float {
        let c = min(1, max(0, u))
        if c <= 0 { return 0 }
        if c >= 1 { return 1 }
        let base = c * c * (3 - 2 * c)
        let snap: Float = c > 0.68
            ? 0.032 * sin(c * .pi) * sin(((c - 0.68) / 0.32) * .pi)
            : 0
        return base + snap
    }

    static func plateauBell(_ t: Float, start: Float, peakLo: Float, peakHi: Float, end: Float) -> Float {
        guard t > start && t < end else { return 0 }
        if t < peakLo {
            return window(t, start, peakLo)
        } else if t <= peakHi {
            return 1
        } else {
            return detent(1 - (t - peakHi) / max(0.001, end - peakHi))
        }
    }

    // MARK: - Panel Layout Metrics

    var inset: Float { Float(S.panelInset) }
    var contentW: Float { panelSize.width - 2 * inset }
    var stripW: Float { HistorySheet.stripWidth(contentW) }
    var rackTargetX: Float { inset + stripW + HistorySheet.gutter * 0.5 }
    var pressTop: Float { HistorySheet.stageTop + HistorySheet.stageHeight }
    var engineTop: Float { pressTop + 2 * HistorySheet.row }
    var pageHeight: Float { max(618, panelSize.height - HistorySheet.head - 14) }
    var readingH: Float { HistorySheet.readingHeight(pageHeight) }

    /// Resting Y centers for the 7 readout rows of the Lower Difference Engine.
    static let rowFractions: [Float] = [0.092, 0.200, 0.338, 0.492, 0.655, 0.786, 0.908]

    func recordRowRestY(_ rowIndex: Int) -> Float {
        let frac = Self.rowFractions[min(max(0, rowIndex), Self.rowFractions.count - 1)]
        return engineTop + frac * readingH
    }

    var footerRestY: Float { engineTop + readingH + 16 }
    var spanRestY: Float { pressTop + HistorySheet.row * 1.5 }
    var pressRestY: Float { pressTop + HistorySheet.row * 0.5 }

    // MARK: - 4-Stage Master Phase Envelopes (Driven by `c = 1 - progress`)

    /// **Stage 1 (`c = 0.00 → 0.24`)**: Outer skin across the ENTIRE panel opens in place while
    /// all modules stay anchored, exposing the internal brass leadscrews, drawer rails, and gears.
    var shellOpen: Float {
        Self.detent(Self.window(collapseTime, 0.015, 0.24))
    }

    /// **Stage 2 Lower (`c = 0.22 → 0.66`)**: Cumulative bottom-to-top telescoping floor sweeping
    /// from the bottommost footer (`footerRestY`) up to the board bottom dock (`pressRestY`).
    /// Each row stays anchored until `lowerStackFloorY` physically reaches it, then rides upward
    /// nested behind the tier above it (`Δz = -2.4pt`).
    var lowerStackProgress: Float {
        Self.detent(Self.window(collapseTime, 0.22, 0.66))
    }

    var lowerStackFloorY: Float {
        SwiftalSharedComponents.lerp(footerRestY, pressRestY, lowerStackProgress)
    }

    /// **Stage 2 Upper (`c = 0.22 → 0.64`)**: Top-down crown stacking phases.
    /// 1. Outermost `titleWing` + `settingsDial` descend onto Mode Key row (`c = 0.22..0.38`).
    /// 2. Left & right mode keys slide inward on the upper counter-threaded leadscrew behind center key (`c = 0.34..0.50`).
    /// 3. Folded crown cassette descends onto the board top rim, picking up `stampWing` (`c = 0.48..0.64`).
    var upperTitleDrop: Float { Self.detent(Self.window(collapseTime, 0.22, 0.38)) }
    var upperKeyFold: Float { Self.detent(Self.window(collapseTime, 0.34, 0.50)) }
    var upperCrownDrop: Float { Self.detent(Self.window(collapseTime, 0.48, 0.64)) }

    var upperStackTopY: Float {
        let crownY = SwiftalSharedComponents.lerp(HistorySheet.head * 0.75, HistorySheet.stageTop, upperCrownDrop)
        let titleY = SwiftalSharedComponents.lerp(22, crownY, upperTitleDrop)
        return titleY
    }

    /// **Stage 2 Left (`c = 0.22 → 0.66`)**: Left 30-slat venetian blind compression → horizontal slide
    /// onto rack → vertical rack telescoping compression to board height.
    var leftBlindCompress: Float { Self.detent(Self.window(collapseTime, 0.22, 0.52)) }
    var leftStripSlideToRack: Float { Self.detent(Self.window(collapseTime, 0.46, 0.62)) }
    var leftRackCompress: Float { Self.detent(Self.window(collapseTime, 0.22, 0.62)) }

    /// **Stage 3 (`c = 0.64 → 0.82`)**: Compact 1:1 stacked cassettes slide straight into the rear
    /// board core vault slots (`z = -48..-54`) at full `scale == 1.0`, turning edge-on behind the
    /// solid central dies.
    var coreIngest: Float {
        Self.detent(Self.window(collapseTime, 0.64, 0.82))
    }

    /// True while outer modules are outside or entering the rear vault; once `c >= 0.84` the edge-on
    /// 1:1 cassettes are 100% enclosed behind the solid central socket/dies while the board seals.
    var outerCassettesMounted: Bool { collapseTime < 0.84 }

    /// **Stage 3b (`c = 0.66 → 0.90`)**: Board carriage glides cleanly between Main Panel position
    /// (`carriageTravel = 1`) and Compact HUD position (`carriageTravel = 0`).
    var carriageTravel: Float {
        1 - Self.detent(Self.window(collapseTime, 0.66, 0.90))
    }

    var boardFrame: Rect2D {
        SwiftalSharedComponents.lerpRect(hudRect, boardDestination, carriageTravel)
    }

    var boardCenter: SIMD2<Float> { SIMD2(boardFrame.midX, boardFrame.midY) }

    /// Live world-space coordinates of the 4 primary branch gear hubs (`0: NW, 1: NE, 2: SW, 3: SE`).
    func gearHub(_ branchIndex: Int?) -> SIMD2<Float> {
        guard let idx = branchIndex, idx >= 0, idx < works.branchIndices.count else {
            return boardCenter
        }
        let wheel = works.wheels[works.branchIndices[idx]]
        let unit = HistoryGearTrain.unit(in: Size2D(width: boardFrame.width, height: boardFrame.height)) * gearTrainScale
        return boardCenter + wheel.center * unit
    }

    var hubNW: SIMD2<Float> { gearHub(0) }
    var hubNE: SIMD2<Float> { gearHub(1) }
    var hubSW: SIMD2<Float> { gearHub(2) }
    var hubSE: SIMD2<Float> { gearHub(3) }

    // MARK: - Overdrive Torque, Multi-Deck Clutch, Board Armor & Corner Pawls

    /// Monotonic 3-phase tooth-pitch overdrive surge (14.0 teeth across the 2.0–2.2s clockwork cycle).
    /// Collapse (`progress: 1 → 0`) strictly reverses every meshed gear, rack pinion, and leadscrew.
    var torqueTeeth: Float {
        let kick = 1.6 * Self.window(progress, 0.01, 0.14)
        let cruise = 10.8 * Self.window(progress, 0.10, 0.88)
        let brake = 1.6 * Self.window(progress, 0.82, 0.99)
        return kick + cruise + brake
    }

    /// Multi-deck Z-axis clutch engagement (`0` at both endpoints).
    var clutchShift: Float {
        Self.plateauBell(collapseTime, start: 0.03, peakLo: 0.18, peakHi: 0.80, end: 0.95)
    }

    /// Gear train scales smoothly between compact HUD (`0.81`) and Main Panel (`1.00`) during carriage travel.
    var gearTrainScale: Float {
        let base = SwiftalSharedComponents.lerp(0.81, 1.0, carriageTravel)
        let flare: Float = (collapseTime <= 0.04 || collapseTime >= 0.94)
            ? 0 : 0.06 * sin(Self.window(collapseTime, 0.04, 0.94) * .pi)
        return base + flare
    }

    /// Bridged corner cam-locking pawls: unlock FIRST (`c = 0.00..0.10`) and clamp LAST (`c = 0.90..0.99`).
    var pawlOpen: Float {
        guard progress > 0.0005 && progress < 0.9995 else { return 0 }
        return Self.plateauBell(collapseTime, start: 0.00, peakLo: 0.10, peakHi: 0.90, end: 0.99)
    }

    var carriageTransform: Transform3D {
        let u = carriageTravel
        let arc: Float = (u <= 0 || u >= 1) ? 0 : sin(u * .pi)
        let dx = boardFrame.x - boardDestination.x
        let dy = boardFrame.y - boardDestination.y
        let bankSign: Float = (boardDestination.midX - hudRect.midX) >= 0 ? 1 : -1
        let zLift: Float = 18 * arc
        let rotX: Float = -0.07 * arc
        let rotY: Float = bankSign * 0.09 * arc
        let alpha: Float = hasAnatomy ? 1 : (1 - Self.window(progress, 0.22, 0.62))
        let scale: Float = hasAnatomy ? 1 : SwiftalSharedComponents.lerp(1, 0.68, Self.window(progress, 0.18, 0.65))
        return Transform3D(
            translation: SIMD3(dx, dy, zLift),
            rotationEuler: SIMD3(rotX, rotY, 0),
            scale: SIMD3(scale, scale, 1),
            anchor: SIMD3(boardDestination.midX / panelSize.width,
                          boardDestination.midY / panelSize.height, 0),
            opacity: alpha
        )
    }

    /// Stage 1 & 4 Board Armor Die articulation: opens WIDE in Stage 1 (`c = 0.01..0.20`),
    /// stays wide open through Stage 2–3 while cassettes stack & enter, then seals in 4 pairs (`c = 0.78..0.96`).
    private func armorStage(delay: Float) -> (lift: Float, swing: Float) {
        let c = collapseTime
        let s = 0.01 + delay * 0.45
        let e = min(0.97, 0.91 + delay * 0.70)
        let lift = Self.plateauBell(c, start: s, peakLo: s + 0.06, peakHi: e - 0.07, end: e)
        let swing = Self.plateauBell(c, start: s + 0.02, peakLo: s + 0.13, peakHi: 0.76 + delay * 0.35, end: e - 0.035)
        return (lift, swing)
    }

    func partTransform(_ part: HistoryPart, _ rect: Rect2D) -> Transform3D {
        guard progress > 0.0005 && progress < 0.9995 else { return .identity }
        let w = max(1, boardDestination.width), h = max(1, boardDestination.height)
        let sign: Float = rect.midX < w * 0.5 ? -1 : 1

        let anchor: SIMD3<Float>
        let offset: SIMD3<Float>
        let euler: SIMD3<Float>

        switch part {
        case .socket:
            let (_, open) = armorStage(delay: 0.03)
            anchor = SIMD3(rect.midX / w, rect.midY / h, 0)
            offset = SIMD3(0, 0, -16 * open)
            euler = .zero

        case .cluster(let i):
            let s: Float = i == 0 ? -1 : 1
            let (lift, swing) = armorStage(delay: Float(i) * 0.018)
            anchor = SIMD3((i == 0 ? rect.x : rect.maxX) / w, rect.y / h, 0)
            offset = SIMD3((i == 0 ? -10 : 5) * swing, -16 * swing, 6 * lift + 30 * swing)
            euler = SIMD3(-0.92 * swing, s * 0.28 * swing, s * 0.24 * swing)

        case .chip(.memory):
            let (lift, swing) = armorStage(delay: 0.022)
            anchor = SIMD3(rect.x / w, rect.midY / h, 0)
            offset = SIMD3(-11 * swing, -3 * swing, 7 * lift + 32 * swing)
            euler = SIMD3(0.16 * swing, 0.96 * swing, -0.08 * swing)

        case .chip(.disk):
            let (lift, swing) = armorStage(delay: 0.034)
            anchor = SIMD3(rect.maxX / w, rect.midY / h, 0)
            offset = SIMD3(4 * swing, -4 * swing, 7 * lift + 34 * swing)
            euler = SIMD3(-0.14 * swing, -0.96 * swing, 0.09 * swing)

        case .chip(.cpu):
            let (lift, swing) = armorStage(delay: 0.048)
            anchor = SIMD3(rect.midX / w, rect.y / h, 0)
            offset = SIMD3(-3 * swing, -18 * swing, 9 * lift + 44 * swing)
            euler = SIMD3(-0.90 * swing, 0.18 * swing, -0.06 * swing)

        case .chip(.gpu):
            let (lift, swing) = armorStage(delay: 0.060)
            anchor = SIMD3(rect.midX / w, rect.maxY / h, 0)
            offset = SIMD3(3 * swing, 18 * swing, 9 * lift + 40 * swing)
            euler = SIMD3(0.86 * swing, -0.20 * swing, 0.07 * swing)

        case .chip(.network):
            let (lift, swing) = armorStage(delay: 0.042)
            anchor = SIMD3(rect.x / w, rect.maxY / h, 0)
            offset = SIMD3(-8 * swing, 18 * swing, 6 * lift + 26 * swing)
            euler = SIMD3(0.86 * swing, 0.36 * swing, -0.16 * swing)

        case .chip(.battery):
            let (lift, swing) = armorStage(delay: 0.054)
            anchor = SIMD3(rect.maxX / w, rect.maxY / h, 0)
            offset = SIMD3(3 * swing, 18 * swing, 6 * lift + 28 * swing)
            euler = SIMD3(0.84 * swing, -0.36 * swing, 0.14 * swing)

        case .fan:
            let (lift, swing) = armorStage(delay: 0.030)
            anchor = SIMD3(rect.midX / w, rect.midY / h, 0)
            offset = SIMD3(0, -10 * swing, 10 * lift + 48 * swing)
            euler = SIMD3(-0.24 * swing, 0, 0.56 * swing)

        case .pin(let i):
            let pair = Float(i % 8) * 0.011 + (i >= 8 ? 0.018 : 0)
            let open = Self.plateauBell(collapseTime, start: 0.008 + pair * 0.65, peakLo: 0.10 + pair * 0.65,
                                        peakHi: 0.82 + pair * 0.45, end: 0.94 + pair * 0.45)
            anchor = SIMD3(rect.midX / w, rect.midY / h, 0)
            offset = SIMD3(sign * 11 * open, 0, 16 * open)
            euler = SIMD3(0, 0, sign * 1.24 * open)
        }

        return Transform3D(translation: offset, rotationEuler: euler, anchor: anchor)
    }

    // MARK: - Rack Spine, Left Strip Venetian Blind, Drums & Dial

    var spineReach: Float { 1 - leftRackCompress }

    /// Exposed vertical toothed rack X slides straight right into the board core during Stage 3.
    var rackCurrentX: Float {
        SwiftalSharedComponents.lerp(rackTargetX, boardCenter.x, coreIngest)
    }

    var spineTopY: Float {
        let boardTop = boardFrame.y + 14
        return SwiftalSharedComponents.lerp(22, boardTop, leftRackCompress)
    }

    var spineBottomY: Float {
        let boardBot = boardFrame.maxY - 14
        return SwiftalSharedComponents.lerp(panelSize.height - 19, boardBot, leftRackCompress)
    }

    var stripSlatProgress: Float { 1 - leftBlindCompress }
    var stripDialProgress: Float { 1 - Self.detent(Self.window(collapseTime, 0.24, 0.50)) }

    var drumTumble: Float {
        Self.detent(Self.window(collapseTime, 0.16, 0.56))
    }

    var registerColumns: SIMD3<Float> {
        SIMD3(
            1 - Self.detent(Self.window(collapseTime, 0.26, 0.44)),
            1 - Self.detent(Self.window(collapseTime, 0.30, 0.48)),
            1 - Self.detent(Self.window(collapseTime, 0.34, 0.52))
        )
    }

    var settingsDialAngle: Float {
        Self.detent(Self.window(collapseTime, 0.12, 0.44)) * 3.0 * .pi
    }

    // MARK: - Stage 1 Outer Shell Kinematics (`S1 splitShutter` vs `S2 hingedFlap`)

    /// Returns the Stage 1 outer-skin opening rotation `(rotX, rotY)` and Z-lift for a panel row/plate,
    /// leaving `scale == .one` and `opacity == 1.0` strictly intact.
    private func outerShellPose(stagger: Float, slideSign: Float, pitchSign: Float = -1)
    -> (dx: Float, dz: Float, rotX: Float, rotY: Float) {
        let open = Self.detent(Self.window(collapseTime, 0.01 + stagger, 0.19 + stagger))
        guard open > 0.0005 else { return (0, 0, 0, 0) }
        switch variant.shellStyle {
        case .splitShutter:
            // S1: Clean low-profile louver shutter tilt + controlled pocket shift exposing the brass
            // rails and leadscrews behind the outer skin.
            return (dx: slideSign * 7.0 * open, dz: 3.5 * open, rotX: pitchSign * 0.62 * open, rotY: slideSign * 0.14 * open)
        case .hingedFlap:
            // S2: Full ~86° armored inspection hatch flip on its edge bronze knuckle-hinge pin.
            return (dx: 0, dz: 6.5 * open, rotX: pitchSign * 1.48 * open, rotY: 0)
        }
    }

    /// Strict v2 invariant builder: EVERY rigid sub-assembly ALWAYS maintains `scale == .one`
    /// (`(1, 1, 1)`) and `opacity == 1.0` while outside/entering the vault (`outerCassettesMounted`).
    private func rigidTransform(
        translation: SIMD3<Float>,
        rotationEuler: SIMD3<Float>,
        anchor: SIMD3<Float>
    ) -> Transform3D {
        if collapseTime <= 0.0005 {
            return Transform3D(translation: .zero, rotationEuler: .zero, scale: .one, anchor: anchor, opacity: 1)
        }
        guard outerCassettesMounted else {
            return Transform3D(translation: translation, rotationEuler: rotationEuler, scale: .one, anchor: anchor, opacity: 0)
        }
        return Transform3D(translation: translation, rotationEuler: rotationEuler, scale: .one, anchor: anchor, opacity: 1)
    }

    // MARK: - Upper Crown Sub-Assemblies (Top-Down Outside-In Cascade)

    /// Mode Keys (`0: 내부 구조`, `1: 프로세스`, `2: 에이전트`):
    /// Stage 1 opens outer shell → Stage 2 folds outer keys horizontally along upper counter-threaded
    /// leadscrew behind center key (3 → 1 width, `scale == 1.0`) → descends to board top rim →
    /// Stage 3 slides straight vertically down into rear board vault (`z = -48`, edge-on `rotX`).
    func modeKeyTransform(index: Int) -> Transform3D {
        let keyW = contentW / 3
        let restCenterX = inset + (Float(index) + 0.5) * keyW
        let restY = HistorySheet.head * 0.75
        let hingeY = HistorySheet.head * 0.50 // top edge bronze hinge pin
        let anchor = SIMD3(restCenterX / panelSize.width, hingeY / panelSize.height, 0)

        let shell = outerShellPose(stagger: Float(index) * 0.008, slideSign: index == 0 ? 0.5 : (index == 2 ? -0.5 : 0))
        // Stage 2b: horizontal slide along upper counter-threaded leadscrew to center axis `boardDestination.midX`.
        let foldTargetX = boardDestination.midX
        let dxFold = (foldTargetX - restCenterX) * upperKeyFold
        // Stage 2c: vertical descent from crown row (`y = 69`) down to board top rim (`y = 114`).
        let dyCrown = (boardDestination.y - restY) * upperCrownDrop
        // Stage 3: vertical ingestion straight down into central board vault (`z = -48`).
        let dyIngest = (boardFrame.midY - boardDestination.y) * coreIngest
        let dxBoard = (boardFrame.midX - boardDestination.midX) * coreIngest

        let tierZ: Float = index == 1 ? 0 : (index == 0 ? -3.0 : -6.0)
        let zStack = tierZ * upperKeyFold
        let zIngest = SwiftalSharedComponents.lerp(shell.dz + zStack, -48 + tierZ * 0.5, coreIngest)
        let rotX = SwiftalSharedComponents.lerp(shell.rotX, 1.48, coreIngest)
        let rotY = shell.rotY * (1 - upperKeyFold)

        return rigidTransform(
            translation: SIMD3(dxFold + dxBoard + shell.dx * (1 - upperKeyFold), dyCrown + dyIngest, zIngest),
            rotationEuler: SIMD3(rotX, rotY, 0),
            anchor: anchor
        )
    }

    var tabsWingTransform: Transform3D { modeKeyTransform(index: 1) }

    /// Outermost Top Nameplate (`Mac mini` + coupler):
    /// Stage 1 opens outer shell → Stage 2a descends onto Mode Key row (`y = 22 → 69`) and folds
    /// edge-on along its vertical spine hinge (`rotY = 1.48`, `scale == 1.0`) → Stage 2c descends to
    /// board top → Stage 3 slides straight down into rear board vault (`z = -51`).
    var titleWingTransform: Transform3D {
        let restCenterX = inset + (contentW - 30) * 0.5
        let hingeY: Float = 6
        let anchor = SIMD3(restCenterX / panelSize.width, hingeY / panelSize.height, 0)

        let shell = outerShellPose(stagger: 0.005, slideSign: -0.4)
        let dxCenter = (boardDestination.midX - restCenterX) * upperKeyFold + (boardFrame.midX - boardDestination.midX) * coreIngest
        let dyDrop1 = (HistorySheet.head * 0.55 - hingeY) * upperTitleDrop
        let dyDrop2 = (boardDestination.y + 8 - HistorySheet.head * 0.55) * upperCrownDrop
        let dyIngest = (boardFrame.midY - (boardDestination.y + 8)) * coreIngest

        let z = SwiftalSharedComponents.lerp(shell.dz - 4.0 * upperTitleDrop, -51, coreIngest)
        let rotX = SwiftalSharedComponents.lerp(shell.rotX, 1.48, coreIngest)
        // Edge-on vertical hinge fold runs during `upperTitleDrop` BEFORE shifting onto `boardDestination.midX`,
        // keeping the 266pt rigid nameplate strictly inside panel bounds at `scale == 1.0`.
        let rotY = SwiftalSharedComponents.lerp(shell.rotY, 1.48, upperTitleDrop)

        return rigidTransform(
            translation: SIMD3(dxCenter + shell.dx * (1 - upperTitleDrop), dyDrop1 + dyDrop2 + dyIngest, z),
            rotationEuler: SIMD3(rotX, rotY, 0),
            anchor: anchor
        )
    }

    /// Outermost Top-Right Brass Settings Dial (`⚙`):
    /// Rides horizontally left along the upper leadscrew onto the crown axis, then drops with the crown stack.
    var settingsDialTransform: Transform3D {
        let restX = panelSize.width - inset - 15
        let restY: Float = 22
        let anchor = SIMD3(restX / panelSize.width, restY / panelSize.height, 0)

        let dxSlide = (boardDestination.midX - restX) * upperTitleDrop + (boardFrame.midX - boardDestination.midX) * coreIngest
        let dyDrop1 = (HistorySheet.head * 0.75 - restY) * upperTitleDrop
        let dyDrop2 = (boardDestination.y - HistorySheet.head * 0.75) * upperCrownDrop
        let dyIngest = (boardFrame.midY - boardDestination.y) * coreIngest
        let z = SwiftalSharedComponents.lerp(-2.5 * upperTitleDrop, -50, coreIngest)

        return rigidTransform(
            translation: SIMD3(dxSlide, dyDrop1 + dyDrop2 + dyIngest, z),
            rotationEuler: SIMD3(1.48 * coreIngest, 0, -1.6 * upperTitleDrop),
            anchor: anchor
        )
    }

    /// Live Stamp Bar right above the board top rim: opens shell in Stage 1, gets picked up by the
    /// descending crown stack at `boardTop`, then slides vertically into the rear board vault.
    var stampWingTransform: Transform3D {
        let restY = HistorySheet.stageTop - 10
        let anchor = SIMD3(boardDestination.midX / panelSize.width, HistorySheet.head / panelSize.height, 0)
        let shell = outerShellPose(stagger: 0.025, slideSign: 0.4)
        let dyDock = (boardDestination.y - restY) * upperCrownDrop
        let dyIngest = (boardFrame.midY - boardDestination.y) * coreIngest
        let dxBoard = (boardFrame.midX - boardDestination.midX) * coreIngest
        let z = SwiftalSharedComponents.lerp(shell.dz - 2.0 * upperCrownDrop, -47, coreIngest)
        let rotX = SwiftalSharedComponents.lerp(shell.rotX, 1.48, coreIngest)

        return rigidTransform(
            translation: SIMD3(dxBoard + shell.dx * (1 - upperCrownDrop), dyDock + dyIngest, z),
            rotationEuler: SIMD3(rotX, shell.rotY * (1 - upperCrownDrop), 0),
            anchor: anchor
        )
    }

    // MARK: - Left Recorder Strip (Outside-In Blind Compression → Rack Merge → Core Slide)

    var stripWingTransform: Transform3D {
        let stripRight = inset + stripW
        let anchor = SIMD3(stripRight / panelSize.width, boardDestination.midY / panelSize.height, 0)
        // Stage 1: subtle left shutter/flap opening around the right rack knuckle-hinge (`rotY < 0` pulls left edge into -Z!).
        let open = Self.detent(Self.window(collapseTime, 0.02, 0.24))
        let shellYaw: Float = variant.shellStyle == .hingedFlap ? (-1.38 * open) : (-0.42 * open)
        // Stage 2b: compressed strip bar slides horizontally RIGHT onto the vertical rack spine.
        let dxRack = (rackTargetX - stripRight + 4) * leftStripSlideToRack
        // Stage 3: slides horizontally RIGHT straight into the rear board vault (`z = -52`), folding edge-on.
        let dxIngest = (boardFrame.midX - rackTargetX) * coreIngest
        let dyIngest = (boardFrame.midY - boardDestination.midY) * coreIngest
        let z = SwiftalSharedComponents.lerp(-4.0 * leftStripSlideToRack, -52, coreIngest)
        let yaw = SwiftalSharedComponents.lerp(shellYaw, -1.48, coreIngest)

        return rigidTransform(
            translation: SIMD3(dxRack + dxIngest, dyIngest, z),
            rotationEuler: SIMD3(0, yaw, 0),
            anchor: anchor
        )
    }

    // MARK: - Lower Difference Engine (7-Tier Telescoping Drawer Cascade, Outside-In Bottom → Board)

    /// Helper computing cumulative catch-up telescoping motion for any lower tier with resting Y `restY`
    /// and stacking depth rank `rank` (`0` = top of lower stack at memory press, `9` = bottommost footer).
    private func lowerTelescopingTransform(
        restX: Float,
        restY: Float,
        hingeY: Float,
        rank: Int,
        stagger: Float,
        slideSign: Float,
        horizontalNestOffset: Float = 0,
        horizontalNestProgress: Float = 0
    ) -> Transform3D {
        let anchor = SIMD3(restX / panelSize.width, hingeY / panelSize.height, 0)
        let shell = outerShellPose(stagger: stagger, slideSign: slideSign, pitchSign: -1)

        // Cumulative catch-up: row stays completely anchored at `restY` until `lowerStackFloorY` reaches it!
        let stackedY = min(restY, lowerStackFloorY)
        let dyStack = stackedY - restY
        let caughtFrac = min(1, max(0, (restY - stackedY) / 28))

        // Stage 3: compact stacked lower cassette slides vertically UP into rear board vault (`z = -50`).
        let dyIngest = (boardFrame.midY - pressRestY) * coreIngest
        let dxBoard = (boardFrame.midX - boardDestination.midX) * coreIngest

        let dxNest = horizontalNestOffset * horizontalNestProgress
        // Once caught into the telescoping stack, flatten shutter lateral offset and step cleanly in -Z (`-2.4pt/tier`).
        let tierZ = -2.4 * Float(rank) * caughtFrac
        let z = SwiftalSharedComponents.lerp(shell.dz + tierZ, -50 - Float(rank) * 0.4, coreIngest)
        let rotX = SwiftalSharedComponents.lerp(shell.rotX, -1.48, coreIngest)
        let rotY = shell.rotY * (1 - caughtFrac)

        return rigidTransform(
            translation: SIMD3(dxNest + dxBoard + shell.dx * (1 - caughtFrac), dyStack + dyIngest, z),
            rotationEuler: SIMD3(rotX, rotY, 0),
            anchor: anchor
        )
    }

    /// `HistoryPress` Scotch yoke mechanism (rank 0 — top of the lower stack right below the board).
    var pressWingTransform: Transform3D {
        lowerTelescopingTransform(
            restX: boardDestination.x + 36, restY: pressRestY, hingeY: pressTop,
            rank: 0, stagger: 0.025, slideSign: -0.4
        )
    }

    /// `현재 메모리 · 여유 있음` nameplate (rank 0).
    var memoryPlateTransform: Transform3D {
        lowerTelescopingTransform(
            restX: boardDestination.x + boardDestination.width * 0.68, restY: pressRestY, hingeY: pressTop,
            rank: 0, stagger: 0.030, slideSign: 0.5
        )
    }

    /// Span Keys (`0: 15분`, `1: 60분`, `2: 현재 보기`, rank 1).
    func spanKeyTransform(index: Int) -> Transform3D {
        let xFrac: Float = index == 0 ? 0.16 : (index == 1 ? 0.50 : 0.84)
        let restX = boardDestination.x + boardDestination.width * xFrac
        let nestP = Self.detent(Self.window(collapseTime, 0.50, 0.64))
        let nestDX = index == 1 ? 0 : (boardDestination.midX - restX) * 0.55
        return lowerTelescopingTransform(
            restX: restX, restY: spanRestY, hingeY: pressTop + HistorySheet.row,
            rank: 1, stagger: 0.035 + Float(index) * 0.008,
            slideSign: index == 0 ? -0.6 : (index == 2 ? 0.6 : 0),
            horizontalNestOffset: nestDX, horizontalNestProgress: nestP
        )
    }

    var spanWingTransform: Transform3D { spanKeyTransform(index: 1) }

    /// Individual Readout Row (`0..<7`, ranks `2...8`):
    /// Row 6 is caught FIRST at the bottom and slides behind Row 5, then `{6+5}` behind Row 4, ...,
    /// all the way up behind Row 0 into a single nested brass drawer cassette!
    func recordRowTransform(rowIndex: Int, engineTop: Float, readingHeight: Float) -> (transform: Transform3D, flapLag: Float) {
        let restY = recordRowRestY(rowIndex)
        let hingeY = restY - 11
        let restX = boardDestination.x + boardDestination.width * 0.38
        let stagger: Float = 0.006 + Float(6 - rowIndex) * 0.004
        let xf = lowerTelescopingTransform(
            restX: restX, restY: restY, hingeY: hingeY,
            rank: rowIndex + 2, stagger: stagger,
            slideSign: rowIndex.isMultiple(of: 2) ? -0.7 : 0.7
        )
        let rowStackFrac = min(1, max(0, (restY - min(restY, lowerStackFloorY)) / 42))
        let flapLag = max(shellOpen * 0.35, rowStackFrac)
        return (xf, flapLag)
    }

    var engineWingTransform: Transform3D {
        recordRowTransform(rowIndex: 2, engineTop: engineTop, readingHeight: readingH).transform
    }

    /// 3-Column Brass Decimal Drum Cage:
    /// Stage 1 opens drum cover → Stage 2 slides horizontally LEFT along its revealed brass horizontal
    /// slide screw onto the stack centerline (`dx`), then rides straight UP with the telescoping drawer stack!
    func differenceCageTransform(engineTop: Float, readingHeight: Float) -> Transform3D {
        let restX = boardDestination.x + boardDestination.width * 0.78
        let restY = engineTop + readingHeight * 0.467
        let horizontalSlide = Self.detent(Self.window(collapseTime, 0.28, 0.46))
        let nestDX = boardDestination.midX - restX
        return lowerTelescopingTransform(
            restX: restX, restY: restY, hingeY: engineTop + readingHeight * 0.24,
            rank: 5, stagger: 0.04, slideSign: 0.7,
            horizontalNestOffset: nestDX, horizontalNestProgress: horizontalSlide
        )
    }

    /// Bottom Footer Lock Keys (`0: left peak`, `1: right critical`, rank 9 — VERY FIRST outer rim to fold up!).
    func footerKeyTransform(index: Int) -> Transform3D {
        let xFrac: Float = index == 0 ? 0.25 : 0.75
        let restX = boardDestination.x + boardDestination.width * xFrac
        let nestP = Self.detent(Self.window(collapseTime, 0.22, 0.34))
        let nestDX = (boardDestination.midX - restX) * 0.65
        return lowerTelescopingTransform(
            restX: restX, restY: footerRestY, hingeY: engineTop + readingH,
            rank: 9, stagger: 0.008 + Float(index) * 0.008,
            slideSign: index == 0 ? -0.6 : 0.6,
            horizontalNestOffset: nestDX, horizontalNestProgress: nestP
        )
    }

    var footerWingTransform: Transform3D { footerKeyTransform(index: 1) }

    /// Alternate stratum sheet (Processes / Agents / Settings / Memory): folds edge-on into board core at `scale == 1.0`.
    var activityWingTransform: Transform3D {
        let anchor = SIMD3(boardDestination.midX / panelSize.width, HistorySheet.head / panelSize.height, 0)
        let fold = Self.detent(Self.window(collapseTime, 0.14, 0.76))
        let dy = (boardFrame.midY - (HistorySheet.head + pageHeight * 0.5)) * coreIngest
        return rigidTransform(
            translation: SIMD3((boardFrame.midX - boardDestination.midX) * coreIngest, dy, -50 * coreIngest),
            rotationEuler: SIMD3(-1.48 * fold, 0, 0),
            anchor: anchor
        )
    }
}

/// Unified perspective 3D Transformer v2 view:
/// **Stage 1 (Full-Panel Outer Shell Open)** → **Stage 2 (Outside-In 1:1 Telescoping Stacking)**
/// → **Stage 3 (Core Vault Ingestion & Descent)** → **Stage 4 (Armor Seal & HUD Lock)**.
struct HistoryTransformerView: SwiftalView {
    let panel: SwiftalMainPanelView
    let hud: SwiftalOverlayState
    let pose: HistoryTransformerPose

    private var state: SwiftalPanelState { panel.state }

    var body: some SwiftalView {
        L10n.withLocale(state.language.rawValue) {
            HistoryRenderMode.$increaseContrast.withValue(state.theme.options.increaseContrast) {
                HistoryRenderMode.$flat3D.withValue(true) {
                    HistoryRenderMode.$drumTumble.withValue(pose.drumTumble) {
                        HistoryRenderMode.$registerColumns.withValue(pose.registerColumns) {
                            stage
                        }
                    }
                }
            }
        }
    }

    private func mountedPart<V: SwiftalView>(_ id: String, transform: Transform3D, top: Float, leading: Float,
                                             full: Size2D, content: V) -> AnySwiftalView {
        AnySwiftalView(
            Surface3D(id: id, transform: transform) {
                ZStack(alignment: .topLeading) {
                    content.padding(EdgeInsets(top: top, leading: leading))
                }.frame(width: full.width, height: full.height, alignment: .topLeading)
            }.frame(width: full.width, height: full.height, alignment: .topLeading)
        )
    }

    private var stage: AnySwiftalView {
        let full = pose.panelSize
        let camera = Camera3D.standard2D(viewport: full, fovDegrees: 32)
        let page = max(618, full.height - HistorySheet.head - 14)
        let readingH = HistorySheet.readingHeight(page)
        let plot = state.history.map { panel.makeHistoryPlot($0) }
        let board = boardCarriage()
        let inset = Float(S.panelInset)
        let keyW = state.contentWidth / 3
        let pressTop = HistorySheet.stageTop + HistorySheet.stageHeight
        let engineTop = pressTop + 2 * HistorySheet.row

        // Pre-build all dynamic sub-assemblies synchronously while task-locals are active.
        let modeViews: [AnySwiftalView] = (!state.showSettingsSheet && plot != nil && pose.outerCassettesMounted) ? (0..<3).map { idx in
            mountedPart("his.xf.mode.\(idx)", transform: pose.modeKeyTransform(index: idx),
                        top: HistorySheet.head / 2, leading: inset + Float(idx) * keyW, full: full,
                        content: panel.historyModeKeyPart(plot!, index: idx))
        } : []

        let spanViews: [AnySwiftalView]
        let rowViews: [AnySwiftalView]
        let footerViews: [AnySwiftalView]
        let cageView: AnySwiftalView?
        if !state.showSettingsSheet && state.memoryPanel == .closed && pose.outerCassettesMounted, let plot, !plot.isActivity {
            spanViews = (0..<3).map { idx in
                let key = panel.historySpanKeyPart(plot, index: idx)
                return mountedPart("his.xf.span.\(idx)", transform: pose.spanKeyTransform(index: idx),
                                   top: pressTop + HistorySheet.row, leading: pose.boardDestination.x + key.x,
                                   full: full, content: key.view)
            }
            rowViews = (0..<7).map { rowIdx in
                let rowMotion = pose.recordRowTransform(rowIndex: rowIdx, engineTop: engineTop, readingHeight: readingH)
                let content = HistoryRenderMode.$flapTumble.withValue(rowMotion.flapLag) {
                    panel.historyRecordRowPart(plot, rowIndex: rowIdx, height: readingH)
                }
                return mountedPart("his.xf.row.\(rowIdx)", transform: rowMotion.transform,
                                   top: engineTop, leading: pose.boardDestination.x, full: full, content: content)
            }
            cageView = panel.historyDifferenceCagePart(plot, height: readingH).map { cage in
                mountedPart("his.xf.cage",
                            transform: pose.differenceCageTransform(engineTop: engineTop, readingHeight: readingH),
                            top: engineTop, leading: pose.boardDestination.x, full: full, content: cage)
            }
            footerViews = (0..<2).map { idx in
                let key = panel.historyFooterKeyPart(plot, index: idx)
                return mountedPart("his.xf.footer.\(idx)", transform: pose.footerKeyTransform(index: idx),
                                   top: engineTop + readingH, leading: pose.boardDestination.x + key.x,
                                   full: full, content: key.view)
            }
        } else {
            spanViews = []
            rowViews = []
            footerViews = []
            cageView = nil
        }

        let stripView: AnySwiftalView? = (state.memoryPanel == .closed && plot != nil && pose.outerCassettesMounted) ? mountedPart(
            "his.xf.wing.strip", transform: pose.stripWingTransform,
            top: HistorySheet.head, leading: inset, full: full,
            content: panel.historyStripMechanicalPart(
                plot!, height: page,
                slatProgress: pose.stripSlatProgress,
                dialProgress: pose.stripDialProgress
            )
        ) : nil

        let nameplateView: AnySwiftalView?
        let dialView: AnySwiftalView?
        if !state.showSettingsSheet && pose.outerCassettesMounted {
            let nameplate = panel.historyNameplatePart
            nameplateView = mountedPart("his.xf.wing.title", transform: pose.titleWingTransform,
                                        top: 0, leading: inset, full: full, content: nameplate.view)
            dialView = mountedPart("his.xf.dial.settings", transform: pose.settingsDialTransform,
                                   top: 0, leading: inset + nameplate.width, full: full,
                                   content: panel.historySettingsDialPart(angle: pose.settingsDialAngle))
        } else {
            nameplateView = nil
            dialView = nil
        }

        let altSheetView: AnySwiftalView?
        let stampView: AnySwiftalView?
        let pressMechView: AnySwiftalView?
        let pressPlateView: AnySwiftalView?
        if !pose.outerCassettesMounted {
            altSheetView = nil; stampView = nil; pressMechView = nil; pressPlateView = nil
        } else if state.showSettingsSheet {
            altSheetView = mountedPart("his.xf.wing.settings", transform: pose.activityWingTransform,
                                       top: 0, leading: 0, full: full, content: panel.historySettingsWing)
            stampView = nil; pressMechView = nil; pressPlateView = nil
        } else if let plot, plot.isActivity {
            altSheetView = mountedPart("his.xf.wing.activity", transform: pose.activityWingTransform,
                                       top: HistorySheet.head, leading: pose.boardDestination.x, full: full,
                                       content: panel.historyActivityWing(plot, height: page))
            stampView = nil; pressMechView = nil; pressPlateView = nil
        } else if state.memoryPanel != .closed {
            altSheetView = mountedPart("his.xf.wing.memory", transform: pose.activityWingTransform,
                                       top: HistorySheet.head, leading: inset, full: full, content: panel.historyMemoryWing)
            stampView = nil; pressMechView = nil; pressPlateView = nil
        } else {
            altSheetView = nil
            stampView = mountedPart("his.xf.wing.stamp", transform: pose.stampWingTransform,
                                    top: HistorySheet.head, leading: pose.boardDestination.x, full: full,
                                    content: panel.historyStampWing)
            pressMechView = mountedPart("his.xf.press.mech", transform: pose.pressWingTransform,
                                        top: pressTop, leading: pose.boardDestination.x, full: full,
                                        content: panel.historyPressMechanismPart(torqueTeeth: pose.torqueTeeth))
            pressPlateView = mountedPart("his.xf.press.plate", transform: pose.memoryPlateTransform,
                                         top: pressTop, leading: pose.boardDestination.x, full: full,
                                         content: panel.historyMemoryPlatePart)
        }

        return AnySwiftalView(
            Viewport3D(id: "his.transform.stage", camera: camera, depthBuffer: .automatic) {
                ZStack(alignment: .topLeading) {
                    // 1. Permanent Internal Clockwork Skeleton revealed as the outer skin opens:
                    //    upper counter-threaded leadscrews, 7-tier telescoping brass drawer rails,
                    //    twin vertical lifting leadscrews, meshing inter-row spur gears, horizontal drum
                    //    slide screw, left toothed rack + 15 pinions, and S1 shutters / S2 hinge barrels.
                    HistoryRevealedChassis(pose: pose, reduced: state.theme.options.reduceMotion)

                    // 2. Left Recorder Strip (outside-in venetian blind compression → rack merge → core).
                    if let stripView { stripView }

                    // 3. Top Crown (outer skin open → top-down 3→1 leadscrew fold → core).
                    ForEach(modeViews.indices, id: \.self) { i in modeViews[i] }
                    if let nameplateView { nameplateView }
                    if let dialView { dialView }

                    // 4. Lower Difference Engine (outer skin open → 7-tier bottom-up telescoping drawer stack → core).
                    if let altSheetView { altSheetView }
                    if let stampView { stampView }
                    if let pressMechView { pressMechView }
                    if let pressPlateView { pressPlateView }
                    ForEach(spanViews.indices, id: \.self) { i in spanViews[i] }
                    ForEach(rowViews.indices, id: \.self) { i in rowViews[i] }
                    if let cageView { cageView }
                    ForEach(footerViews.indices, id: \.self) { i in footerViews[i] }

                    // 5. Hero Core: Board carriage with clutch-shifting overdrive gears, bridged corner pawls & armor bays.
                    board
                }.frame(width: full.width, height: full.height, alignment: .topLeading)
            }
            .frame(width: full.width, height: full.height, alignment: .topLeading)
            .inert(true)
        )
    }

    private func boardCarriage() -> some SwiftalView {
        let full = pose.panelSize
        let dest = pose.boardDestination
        let boardSize = Size2D(width: dest.width, height: dest.height)
        let layout = state.anatomyLayout
        let readings = state.readings
        let schematic = SwiftalMacSchematic(
            layout: layout, readings: readings, selection: state.selectedMetric,
            options: state.theme.options,
            phase: state.theme.options.reduceMotion ? SparkGeometry.restingPhase : hud.presentation.sparkPhase,
            fanRotors: state.fanRotors.isEmpty ? hud.fanRotors : state.fanRotors,
            proceduralSparks: !state.theme.options.reduceMotion,
            externalDevices: state.data.screen.externalDevices,
            ice: state.data.screen.iceShield
        )
        let trainScale = pose.gearTrainScale
        let trainTransform = Transform3D(
            scale: SIMD3(trainScale, trainScale, 1),
            anchor: SIMD3(0.5, 0.5, 0)
        )
        return Surface3D(id: "his.xf.carriage", transform: pose.carriageTransform) {
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    // Compact central octagonal gear-bed baffle (`z = -46`) behind the 36T drive gear:
                    // physically occludes the rear stowed slots (`z = -48..-54`) during Stage 3 ingestion.
                    if pose.coreIngest > 0.02 && pose.outerCassettesMounted {
                        Scene3D(id: "his.xf.vault.baffle", transform: Transform3D(translation: SIMD3(0, 0, -46))) { f in
                            var m = Mesh3D()
                            let r: Float = 46
                            let box = Rect2D(x: f.x + boardSize.width * 0.5 - r,
                                             y: f.y + boardSize.height * 0.5 - r,
                                             width: r * 2, height: r * 2)
                            m.block(box, cut: 18, bottom: -2.0, top: 0.5,
                                    face: HistoryChassis.shadow, wall: HistoryChassis.iron, rim: HistoryMechanism.bronze)
                            for i in m.vertices.indices { m.vertices[i].isUnlit = true }
                            return m
                        }.frame(width: boardSize.width, height: boardSize.height, alignment: .topLeading)
                    }
                    Surface3D(id: "his.xf.train.mount", transform: trainTransform) {
                        HistoryGearTrain(
                            size: boardSize, reduced: true, compact: false,
                            works: pose.works, idPrefix: "his.xf.gear.",
                            torqueTeeth: pose.torqueTeeth,
                            clutchShift: pose.clutchShift
                        )
                    }.frame(width: boardSize.width, height: boardSize.height, alignment: .topLeading)
                    HistoryParts(
                        scene: schematic, size: boardSize,
                        transformPose: { part, face in pose.partTransform(part, face) }
                    )
                    if pose.pawlOpen > 0.005 {
                        cornerCamPawls(boardSize: boardSize)
                    }
                }
                .frame(width: boardSize.width, height: boardSize.height, alignment: .topLeading)
                .padding(EdgeInsets(top: dest.y, leading: dest.x))
            }.frame(width: full.width, height: full.height, alignment: .topLeading)
        }.frame(width: full.width, height: full.height, alignment: .topLeading)
    }

    /// 4 bridged corner cam-pawls anchored via visible brass pivot struts to the board perimeter.
    private func cornerCamPawls(boardSize: Size2D) -> some SwiftalView {
        let w = boardSize.width, h = boardSize.height
        let open = pose.pawlOpen
        let corners: [(Int, Float, Float)] = [
            (0, 22, 22), (1, w - 22, 22), (2, 22, h - 22), (3, w - 22, h - 22)
        ]
        return ZStack(alignment: .topLeading) {
            ForEach(corners, id: \.0) { idx, px, py in
                let sx: Float = idx.isMultiple(of: 2) ? -1 : 1
                let sy: Float = idx < 2 ? -1 : 1
                let swing = sx * sy * 0.92 * open
                let shift = SIMD3(sx * 4 * open, sy * 3 * open, 10 * open)
                let t = Transform3D(
                    translation: shift,
                    rotationEuler: SIMD3(0, 0, swing),
                    anchor: SIMD3(px / w, py / h, 0),
                    opacity: min(1, open * 4)
                )
                Surface3D(id: "his.xf.pawl.\(idx)", transform: t) {
                    Scene3D(id: "his.xf.pawl.mesh.\(idx)") { f in
                        var m = Mesh3D()
                        let cx = f.x + px, cy = f.y + py
                        let strut = Rect2D(x: cx + (sx < 0 ? 0 : -14), y: cy + (sy < 0 ? 0 : -10), width: 14, height: 10)
                        m.block(strut, cut: 2.0, bottom: -4, top: 0.4,
                                face: HistoryChassis.patina, wall: HistoryChassis.iron, rim: HistoryMechanism.brass)
                        let jaw = Rect2D(x: cx - 7, y: cy - 4.5, width: 14, height: 9)
                        m.block(jaw, cut: 2.5, bottom: -1.5, top: 2.2,
                                face: HistoryMechanism.enamel, wall: HistoryChassis.iron, rim: HistoryMechanism.brass)
                        let tip = Rect2D(x: cx + (sx < 0 ? 1 : -8), y: cy - 2.4, width: 7, height: 4.8)
                        m.block(tip, cut: 1.2, bottom: 1.5, top: 3.4,
                                face: HistoryMechanism.brass, wall: HistoryMechanism.bronze, rim: HistoryMechanism.ivory)
                        let pin = Rect2D(x: cx - 2.2, y: cy - 2.2, width: 4.4, height: 4.4)
                        m.block(pin, cut: 1.2, bottom: 2.2, top: 4.2,
                                face: HistorySheet.cursor, wall: HistoryMechanism.bronze, rim: HistoryMechanism.ivory)
                        for i in m.vertices.indices { m.vertices[i].isUnlit = true }
                        return m
                    }.frame(width: w, height: h)
                }.frame(width: w, height: h)
            }
        }.frame(width: w, height: h)
    }
}

/// Permanent internal clockwork skeleton revealed directly behind the outer skin when Stage 1 opens:
/// - **Upper Crown Skeleton**: counter-threaded horizontal brass leadscrews, bevel gearbox & vertical guide rails.
/// - **Lower 7-Tier Telescoping Drawer Skeleton**: twin vertical helical lifting leadscrews,
///   7-tier telescoping brass drawer cross-rails, horizontal drum slide screw, and live meshing inter-row spur gears.
/// - **Outer Shell Hardware**: S1 twin beveled split-shutter cladding doors vs S2 bronze knuckle-hinge barrels.
/// - **Left Vertical Rack Spine**: toothed rack + 15 swing-deploying pinions + 3 strip knuckle-hinge barrels.
private struct HistoryRevealedChassis: SwiftalView {
    let pose: HistoryTransformerPose
    let reduced: Bool

    var body: some SwiftalView {
        let full = pose.panelSize
        let w = full.width, h = full.height
        let rackX = pose.rackCurrentX
        let axis = rackX - HistoryCase.radius
        let topY = pose.spineTopY
        let bottomY = pose.spineBottomY
        let lo = Int(ceil((topY - HistoryCase.firstTooth) / HistoryCase.pitch))
        let hi = Int(floor((bottomY - HistoryCase.firstTooth) / HistoryCase.pitch))
        let toothShift = (pose.torqueTeeth * HistoryCase.pitch).remainder(dividingBy: HistoryCase.pitch)
        let mounted = pose.outerCassettesMounted
        let shellReveal = pose.shellOpen

        let record = HistorySheet.readingTop + HistorySheet.head
        let height = HistorySheet.readingHeight(max(618, h - 102))
        let middle = HistorySheet.stageTop + HistorySheet.stageHeight / 2
        let boardUnit = HistoryGearTrain.unit(in: Size2D(width: w - pose.rackTargetX - 6 - pose.inset, height: HistorySheet.stageHeight))
        let span = boardUnit * HistoryGearTrain.bearingY
        let rawYs: [Float] = [67, 101, middle - span, middle, middle + span, HistoryPress.level, 403,
                              record + height * 0.092, record + height * 0.2, record + height * 0.338,
                              record + height * 0.492, record + height * 0.655, record + height * 0.786,
                              record + height * 0.908, record + height + 16].filter { $0 < h - 23 }
        let stations = pose.works.rackStations(ys: rawYs, exchange: false, auxiliary: false, width: w)

        // Meshing internal spur gears along the revealed twin vertical lifting leadscrews & upper crown.
        let lowerFloor = pose.lowerStackFloorY
        let leftScrewX = pose.boardDestination.x + 14
        let rightScrewX = pose.boardDestination.maxX - 14
        let internalGears: [(id: String, x: Float, y: Float, teeth: Int, dir: Float, palette: HistoryMetalPalette)] = [
            ("his.xf.sk.g0", pose.boardDestination.midX, HistorySheet.head * 0.75, 14, 1, .brass),
            ("his.xf.sk.g1", leftScrewX, pose.pressRestY, 12, -1, .copper),
            ("his.xf.sk.g2", rightScrewX, pose.pressRestY, 12, 1, .copper),
            ("his.xf.sk.g3", leftScrewX, pose.recordRowRestY(0), 13, 1, .brass),
            ("his.xf.sk.g4", rightScrewX, pose.recordRowRestY(1), 15, -1, .bluedSteel),
            ("his.xf.sk.g5", leftScrewX, pose.recordRowRestY(3), 14, -1, .copper),
            ("his.xf.sk.g6", rightScrewX, pose.recordRowRestY(4), 13, 1, .brass),
            ("his.xf.sk.g7", leftScrewX, pose.recordRowRestY(6), 12, 1, .pewterBronze),
        ].filter { gear in
            if gear.id == "his.xf.sk.g0" {
                return pose.upperCrownDrop < 0.85
            }
            return gear.y <= lowerFloor + 4 && pose.coreIngest < 0.45
        }

        return ZStack(alignment: .topLeading) {
            // 1. Left telescoping vertical rack guide rails, horizontal cross-bars & 3 strip knuckle-hinges.
            if mounted && (bottomY - topY) > 6 {
                Surface3D(id: "his.xf.spine.rails", transform: Transform3D(translation: SIMD3(0, 0, -48))) {
                    Canvas(size: full) { f, out in
                        func pt(_ x: Float, _ y: Float) -> Point2D { Point2D(x: f.x + x, y: f.y + y) }
                        HistoryChassis.rod(&out, pt(axis - 1, topY), pt(axis - 1, bottomY), gauge: 3.0)
                        HistoryChassis.rod(&out, pt(rackX + 3, topY), pt(rackX + 3, bottomY), gauge: 1.8)
                        HistoryChassis.journal(&out, pt(axis - 1, topY), 4.0)
                        HistoryChassis.journal(&out, pt(axis - 1, bottomY), 3.6)

                        let barLevels: [Float] = [22, 66, 101, 404, h - 32]
                        for y in barLevels where y >= topY && y <= bottomY {
                            let reach = HistoryTransformerPose.detent(
                                min(1, max(0, (min(y - topY, bottomY - y) + 12) / 68))
                            )
                            let left = SwiftalSharedComponents.lerp(axis, 23, reach * (1 - pose.leftStripSlideToRack))
                            let right = SwiftalSharedComponents.lerp(rackX, w - 32, reach * (1 - pose.coreIngest))
                            HistoryChassis.rod(&out, pt(left, y), pt(right, y), gauge: 2.5)
                            HistoryChassis.journal(&out, pt(right, y), 2.8)
                        }

                        let hingeYs: [Float] = [148, 372, 600]
                        for hy in hingeYs where hy >= topY + 10 && hy <= bottomY - 10 {
                            let hx = axis - 3.5
                            let barrel = Rect2D(x: f.x + hx - 3.6, y: f.y + hy - 7.5, width: 7.2, height: 15)
                            out.chamferRect(barrel, cut: 1.8, fill: HistoryChassis.iron)
                            out.chamferRect(barrel.expanded(-1.1), cut: 1.2, fill: HistoryMechanism.brass)
                            out.roundedRect(Rect2D(x: barrel.x + 1, y: f.y + hy - 1.5, width: barrel.width - 2, height: 3),
                                            fill: HistorySheet.cursor)
                        }
                    }
                }.frame(width: w, height: h)
            }

            // 2. Live toothed rack extending vertically inside `[topY, bottomY]`.
            if mounted && hi >= lo {
                Surface3D(id: "his.xf.spine.rack", transform: Transform3D(translation: SIMD3(0, -toothShift, -46))) {
                    Scene3D(id: "his.xf.spine.teeth") { f in
                        HistoryTooth.rack(x: f.x + axis,
                                          firstY: f.y + HistoryCase.firstTooth + Float(lo) * HistoryCase.pitch,
                                          count: max(0, hi - lo + 1), unit: HistoryCase.unit)
                    }.frame(width: w, height: h)
                }.frame(width: w, height: h)

                // 3. Hinged swing-deploying rack pinions folding neatly as the telescoping rack tips pass them.
                ForEach(stations, id: \.index) { station in
                    let clearance = min(station.y - topY, bottomY - station.y)
                    let deploy = HistoryTransformerPose.detent(min(1, max(0, (clearance - 2) / 34)))
                    if deploy > 0.01 {
                        let px = axis + HistoryCase.unit * Float(station.teeth)
                        let phase = HistoryCase.pinion(at: station.y, teeth: station.teeth)
                        let spin = pose.torqueTeeth * 2 * .pi / Float(station.teeth)
                        let swing = Transform3D(
                            translation: SIMD3(0, 0, -10 * (1 - deploy)),
                            rotationEuler: SIMD3(0, -1.46 * (1 - deploy), 0),
                            scale: .one,
                            anchor: SIMD3(axis / w, station.y / h, 0),
                            opacity: 1
                        )
                        let wheel = HistoryGearTrain.Wheel(
                            id: "his.xf.pin.\(station.index)", teeth: station.teeth, direction: 1,
                            center: .zero, phase: phase, parent: nil,
                            style: station.style, palette: station.palette
                        )
                        Surface3D(id: "his.xf.pin.hinge.\(station.index)", transform: swing) {
                            Scene3D(id: wheel.id, transform: Transform3D(translation: SIMD3(0, 0, -44), rotationEuler: SIMD3(0, 0, spin))) { frame in
                                HistoryMechanism.spoked(wheel, center: Point2D(x: frame.x + px, y: frame.y + station.y), unit: HistoryCase.unit)
                            }.frame(width: w, height: h)
                        }.frame(width: w, height: h)
                    }
                }
            }

            // 4. Revealed Permanent Internal Mechanism: upper counter-threaded leadscrews,
            //    lower 7-tier telescoping brass drawer rails, twin vertical lifting leadscrews,
            //    horizontal drum slide track, and S1 split-shutter cladding / S2 hinge barrels.
            if mounted && shellReveal > 0.01 && pose.coreIngest < 0.88 {
                Surface3D(id: "his.xf.skeleton", transform: Transform3D(translation: SIMD3(0, 0, -34))) {
                    Scene3D(id: "his.xf.skeleton.mesh") { f in
                        Self.skeletonMesh(offset: SIMD2(f.x, f.y), pose: pose)
                    }.frame(width: w, height: h)
                }.frame(width: w, height: h)

                // 5. Meshing internal spur gears rotating along the revealed twin vertical leadscrews.
                ForEach(internalGears, id: \.id) { gear in
                    let spin = gear.dir * pose.torqueTeeth * 2 * .pi / Float(gear.teeth)
                    let wheel = HistoryGearTrain.Wheel(
                        id: gear.id, teeth: gear.teeth, direction: gear.dir,
                        center: .zero, phase: 0, parent: nil,
                        style: .spoked(count: 5), palette: gear.palette
                    )
                    Scene3D(id: gear.id, transform: Transform3D(translation: SIMD3(0, 0, -30), rotationEuler: SIMD3(0, 0, spin))) { f in
                        HistoryMechanism.spoked(wheel, center: Point2D(x: f.x + gear.x, y: f.y + gear.y), unit: 0.72)
                    }.frame(width: w, height: h)
                }
            }
        }.frame(width: w, height: h)
    }

    private static func skeletonMesh(offset: SIMD2<Float>, pose: HistoryTransformerPose) -> Mesh3D {
        var mesh = Mesh3D()
        let dest = pose.boardDestination
        let leftX = dest.x + 14
        let rightX = dest.maxX - 14
        let midX = dest.midX
        let threadPhase = (pose.torqueTeeth * 3.2).truncatingRemainder(dividingBy: 9.0)
        let reveal = pose.shellOpen

        func addBar(_ a: SIMD2<Float>, _ b: SIMD2<Float>, halfWidth: Float, z: Float,
                    face: ColorRGBA, rim: ColorRGBA) {
            let d = b - a
            let len = simd_length(d)
            guard len > 2 else { return }
            let n = SIMD2(-d.y, d.x) / len * halfWidth
            mesh.facet(SIMD3(a - n + offset, z), SIMD3(b - n + offset, z),
                       SIMD3(b + n + offset, z), SIMD3(a + n + offset, z), face)
            let m = n * 0.36
            mesh.facet(SIMD3(a - m + offset, z + 1.1), SIMD3(b - m + offset, z + 1.1),
                       SIMD3(b + m + offset, z + 1.1), SIMD3(a + m + offset, z + 1.1), rim)
        }

        func addLeadscrew(from a: SIMD2<Float>, to b: SIMD2<Float>, radius: Float, z: Float, reverseThreads: Bool = false) {
            let d = b - a
            let len = simd_length(d)
            guard len > 10 else { return }
            let dir = d / len
            let perp = SIMD2(-dir.y, dir.x)
            // Outer iron guide sleeve + brass threaded shaft core.
            addBar(a, b, halfWidth: radius + 1.2, z: z - 0.6, face: HistoryChassis.iron, rim: HistoryMechanism.bronze)
            addBar(a, b, halfWidth: radius, z: z, face: HistoryMechanism.brass, rim: HistoryMechanism.ivory)
            // Rotating helical threads marching along the screw axis in sync with `torqueTeeth`.
            let pitch: Float = 9.0
            let shift = (reverseThreads ? -threadPhase : threadPhase)
            var s = ((shift.truncatingRemainder(dividingBy: pitch)) + pitch).truncatingRemainder(dividingBy: pitch)
            while s < len - 3 {
                let p = a + dir * s
                let t0 = p - perp * (radius + 0.8) - dir * 1.4
                let t1 = p + perp * (radius + 0.8) + dir * 1.4
                addBar(t0, t1, halfWidth: 0.9, z: z + 1.0, face: HistoryChassis.copper, rim: HistoryMechanism.ivory)
                s += pitch
            }
            // End-cap journal bearings.
            for end in [a, b] {
                let cap = Rect2D(x: end.x + offset.x - (radius + 2.2), y: end.y + offset.y - (radius + 2.2),
                                 width: (radius + 2.2) * 2, height: (radius + 2.2) * 2)
                mesh.block(cap, cut: 2.0, bottom: z - 1.5, top: z + 2.0,
                           face: HistoryMechanism.enamel, wall: HistoryChassis.iron, rim: HistoryMechanism.brass)
            }
        }

        func addHingeBarrel(x: Float, y: Float, width: Float, z: Float) {
            let box = Rect2D(x: x + offset.x - width * 0.5, y: y + offset.y - 2.6, width: width, height: 5.2)
            mesh.block(box, cut: 1.2, bottom: z - 1.2, top: z + 2.2,
                       face: HistoryMechanism.brass, wall: HistoryChassis.iron, rim: HistoryMechanism.ivory)
            let pin = Rect2D(x: x + offset.x - 2.0, y: y + offset.y - 1.6, width: 4.0, height: 3.2)
            mesh.block(pin, cut: 0.8, bottom: z + 1.8, top: z + 3.0,
                       face: HistorySheet.cursor, wall: HistoryMechanism.bronze, rim: HistoryMechanism.ivory)
        }

        func addSplitShutters(y: Float, halfSpan: Float, height: Float, open: Float, z: Float) {
            let leafW = max(14, halfSpan * (0.48 - 0.24 * open))
            let gap = halfSpan * (0.04 + 0.44 * open)
            let leftRect = Rect2D(x: midX + offset.x - gap - leafW, y: y + offset.y - height * 0.5,
                                  width: leafW, height: height)
            let rightRect = Rect2D(x: midX + offset.x + gap, y: y + offset.y - height * 0.5,
                                   width: leafW, height: height)
            for rect in [leftRect, rightRect] {
                mesh.block(rect, cut: 2.2, bottom: z - 1.0, top: z + 1.8,
                           face: HistoryMechanism.enamel, wall: HistoryChassis.iron, rim: HistoryMechanism.brass)
                let rivet = Rect2D(x: rect.midX - 1.8, y: rect.midY - 1.8, width: 3.6, height: 3.6)
                mesh.block(rivet, cut: 0.8, bottom: z + 1.5, top: z + 2.5,
                           face: HistoryChassis.copper, wall: HistoryMechanism.bronze, rim: HistoryMechanism.ivory)
            }
        }

        // A. UPPER CROWN REVEALED SKELETON: counter-threaded horizontal leadscrew + vertical guides.
        //    Retracts completely into the board top rim once `upperCrownDrop` reaches `1.0` (before carriage descent).
        let crownTop = pose.upperStackTopY
        let boardTop = dest.y + 4
        if pose.upperCrownDrop < 0.99 && crownTop < boardTop - 8 {
            addLeadscrew(from: SIMD2(leftX, boardTop), to: SIMD2(leftX, crownTop + 6), radius: 2.6, z: 0)
            addLeadscrew(from: SIMD2(rightX, boardTop), to: SIMD2(rightX, crownTop + 6), radius: 2.6, z: 0, reverseThreads: true)

            let modeY = SwiftalSharedComponents.lerp(HistorySheet.head * 0.75, boardTop, pose.upperCrownDrop)
            if modeY < boardTop - 4 {
                let leftBound = SwiftalSharedComponents.lerp(pose.inset + 14, midX - 48, pose.upperKeyFold)
                let rightBound = SwiftalSharedComponents.lerp(pose.panelSize.width - pose.inset - 14, midX + 48, pose.upperKeyFold)
                addLeadscrew(from: SIMD2(leftBound, modeY), to: SIMD2(midX, modeY), radius: 2.5, z: 1.5)
                addLeadscrew(from: SIMD2(midX, modeY), to: SIMD2(rightBound, modeY), radius: 2.5, z: 1.5, reverseThreads: true)
                if pose.variant.shellStyle == .splitShutter {
                    addSplitShutters(y: modeY, halfSpan: min(midX - leftBound, rightBound - midX) * 0.9, height: 14, open: reveal, z: 3.2)
                } else {
                    addHingeBarrel(x: (leftBound + midX) * 0.5, y: modeY - 14, width: 16, z: 3.2)
                    addHingeBarrel(x: midX, y: modeY - 14, width: 18, z: 3.2)
                    addHingeBarrel(x: (midX + rightBound) * 0.5, y: modeY - 14, width: 16, z: 3.2)
                }
            }
        }

        // B. LOWER 7-TIER TELESCOPING DRAWER SKELETON: twin vertical lifting leadscrews,
        //    tiered horizontal brass drawer cross-rails, and horizontal drum slide screw.
        let boardBot = dest.maxY - 4
        let floorY = pose.lowerStackFloorY
        if pose.lowerStackProgress < 0.99 && floorY > boardBot + 8 {
            // Twin vertical helical lifting leadscrews retracting upward seamlessly with `floorY`!
            addLeadscrew(from: SIMD2(leftX, boardBot), to: SIMD2(leftX, floorY), radius: 3.2, z: 0)
            addLeadscrew(from: SIMD2(rightX, boardBot), to: SIMD2(rightX, floorY), radius: 3.2, z: 0, reverseThreads: true)

            // Active horizontal telescoping drawer rails & outer-shell hardware (S1 shutters vs S2 hinge barrels).
            let tierYs: [Float] = [pose.pressRestY, pose.spanRestY] + (0..<7).map { pose.recordRowRestY($0) } + [pose.footerRestY]
            for (idx, restY) in tierYs.enumerated() {
                let curY = min(restY, floorY)
                let stacked = restY > floorY + 0.5
                guard !stacked || idx == tierYs.count - 1 else { continue }
                let railZ: Float = stacked ? 2.6 : 0.8
                addBar(SIMD2(leftX, curY), SIMD2(rightX, curY),
                       halfWidth: stacked ? 2.6 : 1.7, z: railZ,
                       face: stacked ? HistoryChassis.copper : HistoryMechanism.bronze,
                       rim: HistoryMechanism.brass)
                if pose.variant.shellStyle == .splitShutter && !stacked {
                    addSplitShutters(y: curY, halfSpan: dest.width * 0.42, height: 11, open: reveal, z: 3.0)
                } else if pose.variant.shellStyle == .hingedFlap && !stacked {
                    addHingeBarrel(x: leftX + 26, y: curY - 10, width: 14, z: 3.2)
                    addHingeBarrel(x: rightX - 26, y: curY - 10, width: 14, z: 3.2)
                }
            }

            // Horizontal brass slide screw guiding the 3-column Decimal Drum Cage into the stack centerline.
            let drumRestY = pose.engineTop + pose.readingH * 0.467
            let drumY = min(drumRestY, floorY)
            if drumY > boardBot + 10 {
                addLeadscrew(from: SIMD2(leftX + 8, drumY), to: SIMD2(rightX - 4, drumY), radius: 2.3, z: 2.2)
            }
        }

        for i in mesh.vertices.indices { mesh.vertices[i].isUnlit = true }
        return mesh
    }
}
