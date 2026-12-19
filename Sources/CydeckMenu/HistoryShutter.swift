import Foundation
import Swiftal

/// Unequal leaves share a seven-sided cam. Each pivots on a tangent
/// to the socket rim. Leaf widths and finishes are procedurally seeded.
struct HistoryShutter: SwiftalView {
    let pose: HistoryPlacement
    var works: HistoryWorksPlan = .current
    static var seams: [Float] { HistoryWorksPlan.current.shutterSeams }

    var body: some SwiftalView {
        let size = pose.size
        let c = pose.center
        let spin = pose.stroke(0.34, 1) * 0.51 + pose.emergence * 0.86
        let ring = Transform3D(translation: SIMD3(0, 0, -8), rotationEuler: SIMD3(0, 0, spin),
                               scale: .one,
                               anchor: SIMD3(c.x / size.width, c.y / size.height, 0),
                               opacity: pose.stage == .inherit ? 0 : 1)
        return Surface3D(id: "his.update.cam.mount", transform: ring) {
            ZStack(alignment: .topLeading) {
                ForEach(0..<7, id: \.self) { i in
                    leaf(i)
                }
            }.frame(width: size.width, height: size.height)
        }.frame(width: size.width, height: size.height)
    }

    private func leaf(_ i: Int) -> some SwiftalView {
        let size = pose.size
        let c = pose.center
        let start = works.shutterSeams[i], end = works.shutterSeams[i + 1]
        let palette = works.shutterPalettes[i]
        let azimuth = Transform3D(rotationEuler: SIMD3(0, 0, (start + end) / 2),
                                  anchor: SIMD3(c.x / size.width, c.y / size.height, 0))
        let lag = Float(i) * 0.052
        let opening = pose.stage == .lock
            ? max(0, min(1, (0.36 - lag * 0.5)))
            : min(1, max(0, (pose.emergence - lag) / 0.62))
        let angle = pose.stage == .lock ? opening : max(1 - pose.stroke(0.26 + lag, 0.66 + lag), opening)
        let pivot = Transform3D(rotationEuler: SIMD3(0, -1.52 * angle, 0),
                                anchor: SIMD3((c.x + pose.radius) / size.width, c.y / size.height, 0))
        return Surface3D(id: "his.cam.seat.\(i)", transform: azimuth) {
            Surface3D(id: "his.update.leaf.\(i).mount", transform: pivot) {
                Scene3D(id: "his.cam.leaf.\(i)") { frame in
                    Self.vane(center: SIMD2(c.x + frame.x, c.y + frame.y), radius: pose.radius,
                              halfSpan: (end - start) * 0.5, palette: palette, ribbed: i % 3 == 1)
                }.frame(width: size.width, height: size.height)
            }.frame(width: size.width, height: size.height)
        }.frame(width: size.width, height: size.height)
    }

    private static func vane(center: SIMD2<Float>, radius: Float, halfSpan: Float,
                             palette: HistoryMetalPalette, ribbed: Bool) -> Mesh3D {
        typealias M = HistoryMechanism
        var mesh = Mesh3D()
        let face = palette == .brass || palette == .copper ? palette.mid.rgba : palette.dark.rgba
        func point(_ r: Float, _ t: Float, _ z: Float) -> SIMD3<Float> {
            let angle = (halfSpan - 0.012) * t + 0.51 * (1 - r)
            return SIMD3(center + SIMD2(cos(angle), sin(angle)) * (radius * r), z)
        }
        func strip(_ a: Float, _ b: Float, _ lo: Float, _ hi: Float, _ z: Float, _ color: ColorRGBA) {
            for j in 0..<6 {
                let u = lo + (hi - lo) * Float(j) / 6, v = lo + (hi - lo) * Float(j + 1) / 6
                mesh.facet(point(a, u, z), point(b, u, z), point(b, v, z), point(a, v, z), color)
            }
        }
        let rings: [Float] = [0.14, 0.22, 0.33, 0.53, 0.72, 0.79, 0.85, 0.95, 1.0]
        for (a, b) in zip(rings, rings.dropFirst()) {
            strip(a, b, -1, 1, 0, face)
            strip(a, b, -1, -0.90, 0.3, palette.bright.rgba)
            mesh.facet(point(a, -1, -3), point(b, -1, -3), point(b, -1, 0), point(a, -1, 0), M.bronze)
        }
        strip(0.14, 0.22, -0.88, 1, 0.3, M.bronze)
        strip(0.72, 0.79, -0.88, 1, 0.3, palette.dark.rgba)
        strip(0.79, 0.82, -0.88, 1, 0.3, M.ivory)
        if ribbed {
            strip(0.42, 0.47, -0.78, 0.82, 0.35, palette.bright.rgba)
        }
        strip(0.85, 0.95, -0.24, 0.24, 0.4, HistorySheet.cursor)
        return mesh
    }
}
