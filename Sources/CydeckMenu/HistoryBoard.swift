import CydeckCore
import Foundation
import Swiftal
import simd

/// HIS uses the same modular board on every Mac. Only measured sensors affect the layout.
struct HistoryBoard: Equatable, Sendable, Codable {
    static let meshID = "history.board"
    static let viewportID = "history.isometric"
    let fanCount: Int
    let hasClusters: Bool

    init(_ sample: Snapshot?) {
        fanCount = sample?.sensors?.fans.count ?? 0
        hasClusters = sample?.isAvailable("cpu") == true && sample?.cpu.pCorePercent != nil
            && sample?.cpu.eCorePercent != nil && fanCount <= 2
    }

    static func bounds(in size: CGSize) -> CGRect {
        CGRect(origin: .zero, size: size).insetBy(dx: 11, dy: 11)
    }

    static func pulledPose(from rest: Transform3D, toward pointer: Point2D, in frame: Rect2D) -> Transform3D {
        let offset = SIMD2(pointer.x - frame.midX, pointer.y - frame.midY)
        let distance = simd_length(offset)
        let radius = min(frame.width, frame.height) / 2
        guard distance > 0, radius > 0 else { return rest }

        // A quarter sine reaches 35° with zero slope at the edge of the inscribed circle.
        let progress = min(distance / radius, 1)
        let angle = (35 * Float.pi / 180) * sin(progress * Float.pi / 2)
        // Aim one surface normal so diagonals have the same tilt as the axes.
        // Swiftal applies pitch before yaw, with positive screen Y pointing down.
        let direction = offset / distance
        let normal = direction * sin(angle)
        var pose = rest
        pose.rotationEuler = SIMD3(-asin(normal.y), atan2(normal.x, cos(angle)), 0)

        // Keep stretching beyond the tilt limit, with progressively more resistance.
        let pull = 10 * distance / (radius + distance)
        pose.translation += SIMD3(direction * pull, 0)
        return pose
    }

    var packages: [MetricID: [CGRect]] {
        let top: CGFloat = fanCount > 0 ? 0.37 : hasClusters ? 0.26 : 0.07
        let bottom: CGFloat = 0.735
        let height = (bottom - top - 0.05) / 2
        return [
            .cpu: [CGRect(x: 0.295, y: top, width: 0.41, height: height)],
            .gpu: [CGRect(x: 0.295, y: bottom - height, width: 0.41, height: height)],
            .memory: [CGRect(x: 0.035, y: top, width: 0.21, height: bottom - top)],
            .disk: [CGRect(x: 0.755, y: top, width: 0.21, height: bottom - top)],
            .network: [CGRect(x: 0.055, y: 0.79, width: 0.42, height: 0.16)],
            .battery: [CGRect(x: 0.525, y: 0.79, width: 0.42, height: 0.16)]
        ]
    }

    var rotors: [CGRect] {
        guard fanCount > 0 else { return [] }
        let pitch = min(0.27, 0.925 / CGFloat(fanCount))
        return (0..<fanCount).map { index in
            let center = 0.5 + (CGFloat(index) - CGFloat(fanCount - 1) / 2) * pitch
            return CGRect(x: center - pitch * 0.455, y: 0.026, width: pitch * 0.91, height: 0.293)
        }
    }

    var clusters: [CGRect] {
        guard hasClusters else { return [] }
        let w: CGFloat = fanCount == 0 ? 0.38 : fanCount == 1 ? 0.265 : 0.19
        let x: CGFloat = fanCount == 0 ? 0.07 : fanCount == 1 ? 0.04 : 0.025
        let y: CGFloat = fanCount == 0 ? 0.052 : 0.09
        return [x, 1 - x - w].map { CGRect(x: $0, y: y, width: w, height: 0.16) }
    }
}

extension Rect2D {
    func expanded(_ d: Float) -> Rect2D {
        Rect2D(x: x - d, y: y - d, width: width + 2 * d, height: height + 2 * d)
    }

    func corners(_ cut: Float, z: Float) -> [SIMD3<Float>] {
        let c = min(cut, min(width, height) * 0.45)
        return [SIMD3(x + c, y, z), SIMD3(maxX - c, y, z), SIMD3(maxX, y + c, z),
                SIMD3(maxX, maxY - c, z), SIMD3(maxX - c, maxY, z), SIMD3(x + c, maxY, z),
                SIMD3(x, maxY - c, z), SIMD3(x, y + c, z)]
    }
}

extension Mesh3D {
    /// Hard edges use per-face normals so each bevel catches the directional light separately.
    mutating func block(_ rect: Rect2D, cut: Float, bottom: Float, top: Float,
                        face: ColorRGBA, wall: ColorRGBA, rim: ColorRGBA) {
        let bevel: Float = 1.6
        let cap = rect.expanded(-bevel).corners(cut - 0.8, z: top)
        let shoulder = rect.corners(cut, z: top - bevel)
        let foot = rect.corners(cut, z: bottom)
        let first = UInt32(vertices.count)
        for point in cap {
            vertices.append(Vertex3D(position: point, normal: SIMD3(0, 0, 1), color: face, emissive: 0.75))
        }
        for i in 1...6 { indices += [first, first + UInt32(i), first + UInt32(i + 1)] }
        for i in 0..<8 {
            let j = (i + 1) % 8
            facet(foot[i], foot[j], shoulder[j], shoulder[i], wall)
            facet(shoulder[i], shoulder[j], cap[j], cap[i], rim)
        }
    }

    mutating func facet(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ color: ColorRGBA) {
        let normal = simd_normalize(simd_cross(b - a, d - a))
        let i = UInt32(vertices.count)
        for p in [a, b, c, d] { vertices.append(Vertex3D(position: p, normal: normal, color: color)) }
        indices += [i, i + 1, i + 2, i, i + 2, i + 3]
    }
}


/// A single projection for the panel, the travelling device and the transparent HUD.
/// Only the expanded panel adds hit targets, in the same plane as the live readings.
struct HistoryDeviceSurface: SwiftalView {
    let scene: SwiftalMacSchematic
    let geometry: AnatomyStageGeometry
    var targets: AnySwiftalView? = nil
    var lift: Float = 0

    var body: some SwiftalView {
        let geo = geometry
        let distance = PanelSpatial.distance(panelHeight: Float(S.panelHeight))
        let camera = geo.stageCamera(distance: distance)
        var transform = geo.coreTransform(AnatomyChoreography(0), distance: distance)
        transform.translation.y -= lift
        let size = geo.size
        return Viewport3D(id: HistoryBoard.viewportID, camera: camera, depthBuffer: .automatic) {
            Surface3D(id: PanelSpatial.coreLayer, transform: transform) {
                ZStack(alignment: .topLeading) {
                    HistoryGearTrain(size: size, reduced: scene.options.reduceMotion, compact: targets == nil)
                    HistoryParts(scene: scene, size: size)
                    Canvas(size: size) { f, out in
                        var local = PrimitiveEmitter(bounds: Rect2D(width: size.width, height: size.height))
                        if let phase = scene.phase, !scene.readings.faults.isEmpty,
                           scene.ice != .seal || scene.options.increaseContrast {
                            scene.faults(&local, phase: phase, size: geo.schematicSize, placement: .identity, miniature: false)
                        }
                        scene.empShockwave(&local, transform: scene.layout.transform(in: geo.schematicSize))
                        out.emitTranslated(local, dx: f.x, dy: f.y)
                    }
                    if let targets { targets }
                }.frame(width: size.width, height: size.height)
            }
        }.frame(width: size.width, height: size.height)
    }
}
