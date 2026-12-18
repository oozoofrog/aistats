import simd

/// The viewer looks straight at the cube. Y increases downwards, Z toward
/// the viewer. Keep attachment points in this space until the last projection.
struct UpdateOffering {
    typealias Point = SIMD3<Float>
    static let plane: Float = 21
    static let cube = Point(0, 61.5, 87)
    static let eye = Point(0, cube.y, 170)
    static func magnification(at z: Float) -> Float { 145 / max(1, eye.z - z) }
    static let waist = Point(0, 82, 0)
    static let neck = Point(0, 31, 2)
    static let lean: Float = 39 * .pi / 180
    private static let turn: Float = 11 * .pi / 180
    private static let trunk = simd_quatf(angle: 5.8 * .pi / 180, axis: [0,0,1])
        * simd_quatf(angle: -lean, axis: [1,0,0])
        * simd_quatf(angle: -turn, axis: [0,1,0])
    // Undo the GLB's bow and counterturn before aiming past the cube.
    private static let bindHead = simd_quatf(angle: 0.105, axis: [0,1,0])
        * simd_quatf(angle: -0.43, axis: [1,0,0])
    private static let gaze = simd_quatf(angle: -2 * .pi / 180, axis: [0,1,0])
        * simd_quatf(angle: -12 * .pi / 180, axis: [1,0,0])
        * simd_quatf(angle: 6 * .pi / 180, axis: [0,0,1])
    private static let lift = trunk.inverse * gaze * bindHead.inverse

    // The raised sternum turns with the clavicles, tapering to zero at the
    // neck and lower ribs. The waist-to-neck inclination stays independent.
    private static let leftSocket = Point(-15.5, 53.5, 23.3)
    private static let rightSocket = Point(18.1, 57.2, 25.6)
    // Keep the spine and both shoulder sockets together behind the wrists.
    // Only the initial pose uses this offset. The last pose is unchanged.
    private static let setback = Point(0, 4.0, -5.5)
    private static let collar = (leftSocket + rightSocket) / 2
    private static let bindCollar = Point(-0.9, 45.6, 1)
    private static let chest: simd_quatf = {
        let across = simd_normalize(rightSocket - leftSocket)
        let bind = simd_normalize(Point(34.6, -3.88, 5.22))
        return simd_quatf(angle: 5 * .pi / 180, axis: across)
            * simd_quatf(from: trunk.act(bind), to: across) * trunk
    }()

    static func body(_ p: Point) -> Point { waist + trunk.act(p - waist) }
    private static let depthScale: Float = 0.30
    static func project(_ p: Point) -> Point {
        let scale = magnification(at: p.z)
        // Preserve true near/far order inside the existing orthographic host.
        return [p.x * scale, (p.y - cube.y) * scale, (p.z - plane) * depthScale]
    }

    // Accents are authored in projected units. Move them with the same
    // shoulder translation, including the change in perspective.
    static func drawnBack(_ p: Point) -> Point {
        let z = plane + p.z / depthScale
        let scale = magnification(at: z)
        return project(Point(p.x / scale, cube.y + p.y / scale, z) + setback)
    }

    struct Arm {
        let shoulder, elbow, wrist: Point
        private let joint, pivot: Point
        private let upper, lower, palm: simd_quatf
        private let bisector, handAxis: Point

        fileprivate init(side: Float, reaching: Bool = false) {
            let base = side > 0 ? UpdateRig.rightShoulder : UpdateRig.shoulder
            joint = side > 0 ? UpdateRig.rightElbow : UpdateRig.elbow
            pivot = side > 0 ? UpdateRig.rightWrist : UpdateRig.wrist
            shoulder = (side > 0 ? rightSocket : leftSocket) + (reaching ? setback : .zero)
            // Once released, the wrists no longer track the cube in depth.
            let released = Point(side * 15.1, 72.5 + side, 68.5)
            // Draw the elbows back before the palms advance together. Solve
            // each elbow from the same two bone lengths as the final pose.
            wrist = reaching ? released + Point(side * 6.0, 5.0, -12) : released
            let a = simd_distance(base, joint), b = simd_distance(joint, pivot)
            let span = wrist - shoulder
            let axis = simd_normalize(span)
            let pole = Point(side * 0.55, 1, 0)
            let bend = simd_normalize(pole - axis * simd_dot(axis, pole))
            let along = (a*a - b*b + simd_length_squared(span)) / (2 * simd_length(span))
            elbow = shoulder + axis * along + bend * sqrt(max(0, a*a - along*along))
            upper = simd_quatf(from: simd_normalize(joint - base), to: simd_normalize(elbow - shoulder))
            lower = simd_quatf(from: simd_normalize(pivot - joint), to: simd_normalize(wrist - elbow))
            bisector = simd_normalize(simd_normalize(joint - base) + simd_normalize(pivot - joint))
            let rest = Point(-side*0.8, -0.33, 0.5)
            handAxis = simd_normalize(simd_normalize(pivot - joint) + simd_normalize(rest))
            let direction = simd_normalize(reaching ? Point(-side * 0.66, -0.115, 0.76)
                                                     : Point(-side * 0.75, -0.065, 0.66))
            // Roll the thumbs toward the cube, keeping the fingers open.
            palm = simd_quatf(angle: -side * 0.48, axis: direction)
                * simd_quatf(from: simd_normalize(rest), to: direction)
        }

        func move(_ p: Point, _ n: Point) -> (Point, Point) {
            let t = SwiftalSharedComponents.smoothstep(-4.5, 4.5, simd_dot(p - joint, bisector))
            let rotation = simd_slerp(upper, lower, t)
            let forearm = elbow + rotation.act(p - joint)
            // The source weights describe the cuff, with a discontinuity
            // between fabric and skin. Bend both around one wrist plane.
            let w = SwiftalSharedComponents.smoothstep(-4, 4, simd_dot(p - pivot, handAxis))
            guard t == 1, w > 0 else { return (forearm, rotation.act(n)) }
            let bend = simd_slerp(lower, palm, w)
            let delta = p - pivot
            // Flexion is authored at bone centres. Reapplying a lateral
            // weight here would stretch neighbouring finger cross sections.
            return (wrist + bend.act(delta), bend.act(n))
        }
    }

    static let left = Arm(side: -1)
    static let right = Arm(side: 1)

    private static let drawnLeft = Arm(side: -1, reaching: true)
    private static let drawnRight = Arm(side: 1, reaching: true)

    // Bend in the palm frame, before skinning. Smooth the knuckle and PIP
    // hinges across the pads. The shorter outer fingers curl further.
    static func foldedFingers(_ p: Point) -> Point {
        let mirror = Point(p.x > 0 ? -1 : 1, 1, 1)
        let basis = UpdateRig.restingHand
        var q = basis.inverse.act(p * mirror - UpdateRig.wrist)
        let smooth = SwiftalSharedComponents.smoothstep
        let outer = 1 - smooth(-3.7, 1.6, q.z)
        let thumb = smooth(3.0, 4.1, q.z) * (1 - smooth(9, 11, q.x))
        let knuckle = 8.7 - 0.95 * outer
        guard q.x > knuckle - 0.9 else { return p }
        let pip = knuckle + 3.0 - 0.9 * outer
        func flex(_ pivot: Float, _ radians: Float) {
            let angle = -radians * smooth(pivot-0.9, pivot+0.9, q.x) * (1-thumb)
            let joint = Point(pivot, 0, q.z)
            q = joint + simd_quatf(angle: angle, axis: [0,0,1]).act(q-joint)
        }
        flex(pip, 0.25 + 0.15 * outer)
        flex(knuckle, 0.16 + 0.08 * outer)
        return (UpdateRig.wrist + basis.act(q)) * mirror
    }

    static func pose(_ p: Point, normal n: Point, part: UpdateModel.Part,
                     reaching: Bool = false) -> (Point, Point) {
        let arm = reaching ? (p.x > 0 ? drawnRight : drawnLeft) : (p.x > 0 ? right : left)
        let smooth = SwiftalSharedComponents.smoothstep
        if part == .hand {
            return arm.move(p, n)
        }
        let offset: Point = reaching ? setback : .zero
        if part == .upperArm || (part == .body && p.y < 67) {
            let weight = smooth(31, 43, p.y) * (1 - smooth(46, 65, p.y))
            let chestPoint = collar + chest.act(p - bindCollar)
            let head = simd_slerp(simd_quatf(angle: 0, axis: [1,0,0]), lift, 1 - smooth(28, 42, p.y))
            let start = offset + simd_mix(body(neck + head.act(p - neck)), chestPoint, Point(repeating: weight))
            let base = simd_slerp(trunk * head, chest, weight).act(n)
            if abs(p.x) <= 8 || p.y <= 35 { return (start, base) }
            // The GLB carries the collar counterturn across the upper
            // sleeve. Undo it on the humeral side before rotating the arm.
            let turn = smooth(30, 42, p.y) * (1 - smooth(44, 64, p.y))
            let x = (p.x + 0.92 * turn) / (1 - 0.045 * turn)
            let bind = Point(x, p.y - (1.22 - 0.108 * x) * turn, p.z - (0.145 * x - 0.48) * turn)
            let (target, normal) = arm.move(bind, n)
            // Let the chest carry the anterior axillary fold. Share the
            // motion at the welded pit before separating sleeve and flank.
            let front = smooth(3, 10, bind.z) * smooth(45, 56, bind.y)
            let socket = smooth(35, 52, bind.y) * smooth(9 + 4 * front, 21.5, abs(x))
            let amount = part == .upperArm ? socket + (1 - socket) * smooth(53.5, 68, p.y)
                                           : socket * (1 - smooth(53.5, 66.5, p.y))
            // Restore volume lost by blending two different rotations
            // only over the lateral deltoid, clear of the axillary folds.
            let wrap = amount * (1 - amount) * smooth(12, 19, abs(x)) * (1 - smooth(45, 54, bind.y))
            let delta = start + (target - start) * amount - arm.shoulder
            let cap = arm.shoulder + delta * (1 + 0.37 * wrap)
            return (cap, simd_normalize(base + (normal - base) * amount))
        }
        let t = part == .outline ? 1 : 1 - smooth(28, 42, p.y)
        let lift = simd_slerp(simd_quatf(angle: 0, axis: [1,0,0]), Self.lift, t)
        var point = body(neck + lift.act(p - neck))
        if part == .hair {
            point.z -= 6 * smooth(25, 55, p.y)
            point.x -= 2 * smooth(24, 47, p.y)
        }
        return (point + offset, trunk.act(lift.act(n)))
    }
}
