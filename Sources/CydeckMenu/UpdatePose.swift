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

    // The rotating square spans its diagonal when viewed corner-on.
    // Match the prism, lattice and orbit to the projected size at release.
    // The side of the installation hit target is independent of depth.
    static let cubeRadius: Float = 0.257 * UpdateOffering.magnification(at: UpdateOffering.cube.z)
        / UpdateOffering.magnification(at: 77)
    var cubeDiameter: Float { (side / 3) * Self.cubeRadius * 2 * Float(2).squareRoot() }

    static func compact(xray: Bool, bounds: Rect2D, scale: Float = 1) -> Self {
        let x: Float = xray ? 47 : 27
        let y: Float = xray ? 35 : 18
        return Self(focus: Point2D(x: bounds.x + x * scale, y: bounds.y + y * scale),
                    spread: (xray ? 308 : 194) * scale, side: (xray ? 54 : 36) * scale, expansion: 0)
    }

    /// The whole viewport belongs to the effect once its device starts to dissolve.
    static func assembly(in bounds: Rect2D) -> Self {
        let spread = min(bounds.width * 1.34, bounds.height * 0.99)
        return Self(focus: .init(x: bounds.midX, y: bounds.midY), spread: spread,
                    side: min(80, max(46, spread * 0.16)))
    }

    static func hud(_ presentation: OverlayPresentation, bounds: Rect2D, options: DisplayOptions,
                    scale: Float = 1) -> Self {
        if options.gutterEffects && !options.reduceMotion {
            if presentation.historyBoard != nil { return assembly(in: bounds) }
            var pose = compact(xray: presentation.style == .xray, bounds: bounds, scale: scale)
            pose.focus.x = bounds.midX
            return pose
        }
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
                    side: ((geo.layout.onBoard ? 150 : geo.schematic.width) - 12) * UpdateEcho.package.width / 150)
    }

    func moved(x: Float, y: Float) -> Self {
        var pose = self
        pose.focus.x += x
        pose.focus.y += y
        return pose
    }

    func toward(_ end: Self, at t: Float) -> Self {
        if t <= 0 { return self }
        if t >= 1 || self == end { return end }
        func mix(_ a: Float, _ b: Float) -> Float { SwiftalSharedComponents.lerp(a, b, t) }
        // Keep the crown inside the expanding bezel at the top of the display.
        let bend: Float = focus.y < 90 || end.focus.y < 90 ? 1 : -1
        let lift = bend * sin(.pi * t) * min(20, abs(end.focus.y - focus.y) * 0.12)
        return Self(focus: Point2D(x: mix(focus.x, end.focus.x), y: mix(focus.y, end.focus.y) + lift),
                    spread: mix(spread, end.spread), side: mix(side, end.side),
                    expansion: mix(expansion, end.expansion))
    }
}

extension SwiftalPanelState {
    /// A stationary SYS view is drawn in its scroll space. During navigation
    /// express that same point in the parent viewport, including saved scroll.
    func updatePose(scroll: Float = 0) -> UpdatePose {
        let target: UpdatePose
        if holdsUpdate {
            target = .assembly(in: Rect2D(width: Float(size.width), height: Float(size.height)))
        } else if hasAnatomy {
            let width = isHistoryScreen ? historyWidth : contentWidth
            let top = isHistoryScreen ? HistorySheet.stageTop : MorphTargets.stageTop
            let geo = AnatomyStageGeometry(layout: anatomyLayout, width: width)
            target = UpdatePose.device(geo, blend: isHistoryScreen ? 0 : implantBlend)
                .moved(x: Float(S.panelInset) + contentWidth - width, y: top - scroll)
        } else {
            let w = Float(size.width), h = Float(size.height)
            target = UpdatePose(focus: Point2D(x: w / 2, y: h / 2), spread: min(w * 0.92, h * 0.6),
                                side: 50)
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
    static let shoulder = Point(-18, 44.5, 1.5)
    static let elbow = Point(-24, 75, 1.5)
    static let wrist = Point(-14.8, 68.5, 23)

    static let rightShoulder = shoulder * Point(-1, 1, 1)
    static let rightElbow = elbow * Point(-1, 1, 1)
    static let rightWrist = wrist * Point(-1, 1, 1)

    // Tilt the silhouette toward the cube without turning the shoulders.
    private static let headPivot = Point(0, 21, 2)
    private static let pitch = simd_quatf(angle: -0.43, axis: [1, 0, 0])

    static func bowed(_ point: Point) -> Point {
        headPivot + pitch.act(point - headPivot)
    }

    // X follows the metacarpals, Y crosses the palm, Z fans the fingers.
    private static func basis(_ axis: Point, down: Point) -> simd_quatf {
        let x = simd_normalize(axis)
        let z = simd_normalize(simd_cross(x, down))
        return simd_quatf(simd_float3x3(columns: (x, simd_cross(z, x), z)))
    }

    static let restingHand = basis([0.80, -0.33, 0.50], down: [0.15, 0.8, 0.68])
    private static let extendedHand = basis([1, -0.055, 0.025], down: [0.04, 0.8, 0.64])
    private let armRotation, forearmRotation, handRotation: simd_quatf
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

    func handNormal(_ normal: Point, wristWeight: Float) -> Point {
        simd_normalize(simd_mix(forearmRotation.act(normal), handRotation.act(normal), Point(repeating: wristWeight)))
    }

    func forearm(_ p: Point) -> Point { elbow + forearmRotation.act(p - Self.elbow) }
    func upperArm(_ p: Point) -> Point { shoulder + armRotation.act(p - Self.shoulder) }
    func body(_ p: Point) -> Point { shoulder + (p - Self.shoulder) }
}
