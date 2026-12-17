import Foundation
import Swiftal
import simd

/// All dimensions are in points. The origin of a pose is the floating
/// package, so changing stance never displaces the target relative to it.
struct UpdatePose: Equatable, Sendable, Codable {
    var focus: Point2D
    var spread: Float
    var side: Float
    var expansion: Float = 1
    var turn: Float = 0

    // The rotating square spans its diagonal when viewed corner-on.
    static let cubeRadius: Float = 0.257
    var cubeDiameter: Float { (side / 3) * Self.cubeRadius * 2 * Float(2).squareRoot() }

    static func compact(xray: Bool, bounds: Rect2D, scale: Float = 1) -> Self {
        let x: Float = xray ? 47 : 27
        let y: Float = xray ? 35 : 18
        return Self(focus: Point2D(x: bounds.x + x * scale, y: bounds.y + y * scale),
                    spread: (xray ? 308 : 194) * scale, side: (xray ? 54 : 36) * scale, expansion: 0)
    }

    static func hud(_ presentation: OverlayPresentation, bounds: Rect2D, scale: Float = 1) -> Self {
        guard let board = presentation.historyBoard else {
            return compact(xray: presentation.style == .xray, bounds: bounds, scale: scale)
        }
        let layout = MacAnatomyLayout(presentation.formFactor, historyBoard: board)
        let geo = AnatomyStageGeometry(layout: layout, width: bounds.width)
        return device(geo, blend: 0).moved(x: bounds.x, y: bounds.y)
    }

    static func device(_ geo: AnatomyStageGeometry, blend: Float) -> Self {
        let recess = AnatomyChoreography(blend).recess
        let y = geo.pivot.y - SwiftalSharedComponents.lerp(24, 3, recess)
        return Self(focus: Point2D(x: geo.schematic.midX, y: y),
                    spread: min(geo.size.width * 0.82, 220 + 42 * recess),
                    side: ((geo.layout.onBoard ? 150 : geo.schematic.width) - 12) * UpdateEcho.package.width / 150,
                    turn: -0.19 * (1 - recess))
    }

    func moved(x: Float, y: Float) -> Self {
        var pose = self
        pose.focus.x += x
        pose.focus.y += y
        return pose
    }

    func toward(_ end: Self, at t: Float) -> Self {
        if t <= 0 { return self }
        if t >= 1 { return end }
        func mix(_ a: Float, _ b: Float) -> Float { SwiftalSharedComponents.lerp(a, b, t) }
        // Keep the crown inside the expanding bezel at the top of the display.
        let bend: Float = focus.y < 90 || end.focus.y < 90 ? 1 : -1
        let lift = bend * sin(.pi * t) * min(20, abs(end.focus.y - focus.y) * 0.12)
        return Self(focus: Point2D(x: mix(focus.x, end.focus.x), y: mix(focus.y, end.focus.y) + lift),
                    spread: mix(spread, end.spread), side: mix(side, end.side),
                    expansion: mix(expansion, end.expansion), turn: mix(turn, end.turn))
    }
}

extension SwiftalPanelState {
    /// A stationary SYS view is drawn in its scroll space. During navigation
    /// express that same point in the parent viewport, including saved scroll.
    func updatePose(scroll: Float = 0) -> UpdatePose {
        let target: UpdatePose
        if hasAnatomy {
            let width = isHistoryScreen ? historyWidth : contentWidth
            let top = isHistoryScreen ? HistorySheet.stageTop : MorphTargets.stageTop
            let geo = AnatomyStageGeometry(layout: anatomyLayout, width: width)
            target = UpdatePose.device(geo, blend: isHistoryScreen ? 0 : implantBlend)
                .moved(x: Float(S.panelInset) + contentWidth - width, y: top - scroll)
        } else {
            let w = Float(size.width), h = Float(size.height)
            let turn: Float = showSettingsSheet ? 0.14 : stratum == .agents ? -0.32 : 0.32
            target = UpdatePose(focus: Point2D(x: w / 2, y: h / 2), spread: min(w * 0.92, h * 0.6),
                                side: 50, turn: turn)
        }
        guard let from = transitions.updateFrom else { return target }
        let t = showSettingsSheet ? transitions.settingsReveal : transitions.stratumReveal
        return from.toward(target, at: t)
    }
}

/// Bind-space rotations, solved from the supporting hand back to the torso.
/// Skin spans each joint, including when a flight reverses mid-gesture.
struct UpdateRig {
    typealias Point = SIMD3<Float>
    static let shoulder = Point(-18.5, 46.7, 1.5)
    static let elbow = Point(-24, 82, 6)
    static let wrist = Point(-11.3, 70.4, 21)

    static let rightShoulder = Point(16.5, 42.3, -1.5)
    static let rightElbow = Point(24, 79, 6)
    static let rightWrist = Point(11.3, 69.1, 21)

    // X follows the metacarpals, Y crosses the palm, Z fans the fingers.
    private static func basis(_ axis: Point, down: Point) -> simd_quatf {
        let x = simd_normalize(axis)
        let z = simd_normalize(simd_cross(x, down))
        return simd_quatf(simd_float3x3(columns: (x, simd_cross(z, x), z)))
    }

    static let restingHand = basis([0.49, -0.39, 0.79], down: [0.19, 0.93, 0.3])
    private static let extendedHand = basis([1, 0.03, 0.08], down: [-0.05, 0.88, 0.46])
    private let armRotation, forearmRotation, handRotation, torsoRotation: simd_quatf
    private let wrist, elbow, shoulder: Point

    init(_ pose: UpdatePose) {
        let fold = 1 - pose.expansion
        let neutral = simd_quatf(angle: 0, axis: [0, 1, 0])
        let arm = Self.elbow - Self.shoulder
        let forearm = Self.wrist - Self.elbow
        func swing(_ bone: Point, to direction: Point) -> simd_quatf {
            simd_slerp(neutral, simd_quatf(from: simd_normalize(bone), to: simd_normalize(direction)), fold)
        }
        armRotation = swing(arm, to: [28, 19, 1])
        forearmRotation = swing(forearm, to: [20, -4, 3])
        handRotation = simd_slerp(Self.restingHand, Self.extendedHand, fold) * Self.restingHand.inverse
        torsoRotation = simd_quatf(angle: -1.26 * fold + pose.turn, axis: [0, 1, 0])
        wrist = Self.wrist + (Point(-6.6, 64.1, 21) - Self.wrist) * fold
        elbow = wrist - forearmRotation.act(forearm)
        shoulder = elbow - armRotation.act(arm)
    }

    func skin(_ p: Point, wristWeight: Float) -> Point {
        let bend = SwiftalSharedComponents.smoothstep(0, 4.8, simd_distance(p, Self.elbow))
        let arm = simd_mix(upperArm(p), forearm(p), Point(repeating: bend))
        let palm = wrist + handRotation.act(p - Self.wrist)
        return simd_mix(arm, palm, Point(repeating: wristWeight))
    }

    func forearm(_ p: Point) -> Point { elbow + forearmRotation.act(p - Self.elbow) }
    func upperArm(_ p: Point) -> Point { shoulder + armRotation.act(p - Self.shoulder) }
    func body(_ p: Point) -> Point { shoulder + torsoRotation.act(p - Self.shoulder) }
}

extension UpdateRig {
    /// Solve the two bones from a shoulder to a palm reaching toward the viewer.
    /// The elbow pole points down and slightly out on each side.
    struct OfferingArm {
        let shoulder, elbow, wrist: Point
        private let joint, pivot: Point
        private let upper, lower, palm: simd_quatf

        init(left: Bool) {
            let side: Float = left ? -1 : 1
            let base = left ? UpdateRig.shoulder : UpdateRig.rightShoulder
            joint = left ? UpdateRig.elbow : UpdateRig.rightElbow
            pivot = left ? UpdateRig.wrist : UpdateRig.rightWrist
            shoulder = [side * 18, 44.5, 4]
            wrist = [side * 9.6, left ? 68.6 : 68.2, left ? 50 : 48]
            let span = wrist - shoulder
            let axis = simd_normalize(span)
            let pole = Point(side * 0.35, 1, 0)
            let down = simd_normalize(pole - axis * simd_dot(axis, pole))
            let a = simd_distance_squared(base, joint), b = simd_distance_squared(joint, pivot)
            let along = (a - b + simd_length_squared(span)) / (2 * simd_length(span))
            elbow = shoulder + axis * along + down * sqrt(max(0, a - along * along))
            upper = simd_quatf(from: simd_normalize(joint - base), to: simd_normalize(elbow - shoulder))
            lower = simd_quatf(from: simd_normalize(pivot - joint), to: simd_normalize(wrist - elbow))
            let rest = Point(-side * 0.49, -0.39, 0.79)
            let extended = Point(-side * 0.44, -0.18, 0.88)
            palm = simd_quatf(from: simd_normalize(rest), to: simd_normalize(extended))
        }

        func skin(_ p: Point, upperArm: Bool, wristWeight: Float) -> Point {
            if upperArm { return elbow + upper.act(p - joint) }
            let forearm = elbow + lower.act(p - joint)
            let hand = wrist + palm.act(p - pivot)
            return simd_mix(forearm, hand, Point(repeating: wristWeight))
        }
    }
}
