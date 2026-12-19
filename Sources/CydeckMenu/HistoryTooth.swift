import Foundation
import Swiftal

/// Section in half-module units. Both flanks use the same base circle.
/// s/d = π/(2z) + inv(α₀) − inv(α), with per-flank pitch clearance.
/// https://www.tec-science.com/mechanical-power-transmission/involute-gear/calculation-of-involute-gears/
enum HistoryTooth {
    static let pressure: Float = 25 * .pi / 180
    static let tip: Float = 1.60
    static let root: Float = 2.00
    static let clearance: Float = 0.035

    static func profile(_ n: Int) -> [SIMD2<Float>] {
        let r = Float(n)
        let base = r*cos(pressure)
        let first = max(base,r-root)
        let top = r+tip
        let pitchHalf = (.pi/2-clearance)/r
        func flank(_ radius: Float) -> SIMD2<Float> {
            let angle = acos(min(1,base/radius))
            let half = pitchHalf + (tan(pressure)-pressure) - (tan(angle)-angle)
            return SIMD2(half,radius)
        }
        var side = [SIMD2(flank(first).x,r-root)]
        if first > r-root { side.append(flank(first)) }
        side.append(flank((first+r)/2))
        side.append(SIMD2(pitchHalf,r))
        side.append(flank((r+top)/2))
        side.append(flank(top))
        return [SIMD2(-Float.pi/r,r-root)] + side.map { SIMD2(-$0.x,$0.y) } + side.reversed()
    }

    static func rack(x: Float, firstY: Float, count: Int, unit: Float) -> Mesh3D {
        var mesh = Mesh3D()
        for i in 0..<count {
            let y = firstY+Float(i)*unit*2*Float.pi
            let index = UInt32(mesh.vertices.count)
            for distance in [-root,tip] {
                let half = unit*(.pi/2-clearance-distance*tan(pressure))
                for edge in [-half,half] {
                    let p = SIMD3(x+distance*unit,y+edge,Float(0))
                    var vertex = Vertex3D(position:p,normal:SIMD3(0,0,1),
                                          color:distance > 0 ? HistoryMechanism.ivory : HistoryMechanism.bronze)
                    vertex.isUnlit = true
                    mesh.vertices.append(vertex)
                }
            }
            mesh.indices += [index,index+2,index+3,index,index+3,index+1]
        }
        return mesh
    }
}
