import Foundation
import Swiftal

/// The drive axle, elbow and pawl each have their own local pivot. The
/// second link stays attached during a pause or reversal of the first.
struct HistoryLinkage: SwiftalView {
    let pose: HistoryPlacement
    let notice: UpdateNotice
    let index: Int

    private var prefix: String { "his.update.link.\(index)." }
    private var x: Float { index.isMultiple(of: 2) ? -1 : 1 }
    private var y: Float { index < 2 ? -1 : 1 }

    private struct Throw {
        let reach, start, folded, working, closed, stowed, deployed: Float
    }

    // Measured in driver radii, normalized transfer travel and radians.
    private static let throwsByBranch = [
        Throw(reach: 2.43, start: 0,    folded: 1.28,  working: 0.09,  closed: 0.95,  stowed: 2.49, deployed: -0.12),
        Throw(reach: 2.19, start: 0.42, folded: -0.84, working: 0.54,  closed: -0.52, stowed: 1.48, deployed: -0.91),
        Throw(reach: 2.09, start: 0.22, folded: 1.66,  working: -0.21, closed: 0.66,  stowed: 2.83, deployed: 0.77),
        Throw(reach: 2.41, start: 0.32, folded: -1.12, working: 0.46,  closed: -0.19, stowed: 1.64, deployed: -0.39)
    ]

    private var seated: Bool {
        switch pose.stage {
        case .ready, .lock: return true
        case .inspect:
            guard let check = notice.inspection,
                  let active = UpdateInstaller.Check.allCases.firstIndex(of: check) else { return false }
            return index < active
        default: return false
        }
    }

    private func pivot(_ p: SIMD2<Float>) -> SIMD3<Float> {
        SIMD3(p.x/pose.size.width, p.y/pose.size.height, 0)
    }

    var body: some SwiftalView {
        let size = pose.size
        let c = SIMD2(pose.center.x, pose.center.y)
        let r = pose.radius
        let side = SIMD2(x,y)
        let pinion = HistoryGearTrain.branch(index).center
        let hub = c + pinion * (r/37.6)
        // Shaft, fork, crank and counterweight have different throws.
        let arm = Self.throwsByBranch[index]
        let reach = min(arm.reach * r, size.width / 2 - (pose.compact ? 22 : 46))
        let elbow = SIMD2(c.x+x*reach, hub.y)
        let folded = pose.stage == .inherit
        let closing = pose.stage == .lock
        let extensionAmount = pose.stroke(arm.start,arm.start+0.53)
        let turn = x*y
        let swing = arm.folded*(1-extensionAmount) + arm.working*extensionAmount
        let shoulder = Transform3D(
            translation: SIMD3(0, 0, folded ? -44 : -25),
            rotationEuler: SIMD3(0, 0, turn * (closing ? arm.closed : swing)),
            scale: .one,
            anchor: pivot(hub),
            opacity: folded ? 0 : 1
        )
        let unfold = pose.stroke(arm.start + 0.23, min(1, arm.start + 0.73))
        let roll = arm.stowed * (1 - unfold) + arm.deployed * unfold
        let wrist = Transform3D(
            rotationEuler: SIMD3(0, 0, turn * (closing ? arm.stowed * 0.74 : roll)),
            scale: .one,
            anchor: pivot(elbow)
        )
        let key = c + pinion * (r / hypot(pinion.x, pinion.y))
        let stroke: Float = closing ? -0.16 : seated ? 0 : 0.37
        let travel = side * (stroke * r)
        let pawlZ: Float = folded ? -44 : (pose.emergence > 0 ? (seated ? 34 : 12) : -32)
        let latch = Transform3D(
            translation: SIMD3(travel.x, travel.y, pawlZ),
            rotationEuler: SIMD3(0, seated ? 0 : x * 1.38, seated ? 0 : turn * 0.61),
            scale: .one,
            anchor: pivot(key),
            opacity: folded ? 0 : 1
        )
        return ZStack(alignment: .topLeading) {
            Surface3D(id: prefix+"axle.mount", transform: shoulder) {
                ZStack(alignment: .topLeading) {
                    Scene3D(id: prefix+"beam") { f in
                        var link = HistoryMetalwork(origin: hub+SIMD2(f.x,f.y), side: side, unit: r)
                        link.beam(length: abs(elbow.x-hub.x)/r, style: HistoryWorksPlan.current.linkageBeams[index])
                        return link.mesh
                    }.frame(width: size.width,height: size.height)
                    Surface3D(id: prefix+"wrist.mount", transform: wrist) {
                        Scene3D(id: prefix+"forearm") { f in
                            var link = HistoryMetalwork(origin: elbow+SIMD2(f.x,f.y), side: side, unit: r)
                            link.forearm(HistoryWorksPlan.current.linkageForearms[index])
                            return link.mesh
                        }.frame(width: size.width,height: size.height)
                    }.frame(width: size.width,height: size.height)
                }.frame(width: size.width,height: size.height)
            }.frame(width: size.width,height: size.height)
            Surface3D(id: "his.pawlrecoil.\(index)", transform: Transform3D(anchor: pivot(key))) {
                Surface3D(id: prefix+"pawl.mount", transform: latch) {
                    Scene3D(id: prefix+"jaw") { f in
                        var link = HistoryMetalwork(origin: key+SIMD2(f.x,f.y), side: side, unit: r)
                        link.pawl()
                        return link.mesh
                    }.frame(width: size.width,height: size.height)
                }.frame(width: size.width,height: size.height)
            }.frame(width: size.width,height: size.height)
        }.frame(width: size.width,height: size.height)
    }
}

/// The beveled blocks and exposed walls share the driver’s radius as their unit.
private struct HistoryMetalwork {
    let origin, side: SIMD2<Float>
    let unit: Float
    var mesh = Mesh3D()
    private typealias M = HistoryMechanism

    private mutating func plate(_ x: Float, _ y: Float, _ w: Float, _ h: Float,
                                _ z: Float, _ top: ColorRGBA, cut: Float = 0.09) {
        let p = origin + side * SIMD2(x,y)*unit
        let width = w*unit, height = h*unit
        let box = Rect2D(x: p.x-width/2, y: p.y-height/2, width: width, height: height)
        if min(width,height) < 5 {
            mesh.append(.extrudedDie(rect: box, baseZ: z-2, height: 2, topColor: top, sideColor: M.bronze))
        } else {
            mesh.block(box, cut: min(cut*unit, min(width,height)*0.45), bottom: z-5, top: z,
                       face: top, wall: M.bronze, rim: M.ivory)
        }
    }

    private mutating func bearing(_ x: Float, _ y: Float, _ z: Float) {
        plate(x,y,0.36,0.36,z,M.brass,cut: 0.12)
        plate(x,y,0.23,0.23,z+2,M.enamel)
        plate(x,y,0.095,0.095,z+3,HistorySheet.cursor)
    }

    mutating func beam(length: Float, style: HistoryBeamStyle = .ribbedChannel) {
        let mid = length / 2
        switch style {
        case .ribbedChannel:
            plate(mid, 0, length, 0.29, 0, M.enamel)
            for s: Float in [-1, 1] {
                plate(mid, s * 0.11, length, 0.052, 2, M.brass)
            }
            plate(mid, 0, length * 0.48, 0.21, 3, M.bronze)
            for i in -2...2 { plate(mid + Float(i) * 0.085, 0, 0.035, 0.16, 4, M.ivory) }
        case .trussCutout:
            for s: Float in [-1, 1] {
                plate(mid, s * 0.10, length, 0.075, 1, M.brass)
            }
            let struts = max(3, Int(length * 2.2))
            for i in 0..<struts {
                let x = length * (Float(i) + 0.5) / Float(struts)
                plate(x, 0, 0.075, 0.24, 2, i.isMultiple(of: 2) ? M.enamel : HistoryChassis.copper)
            }
            plate(mid, 0, 0.22, 0.22, 4, M.ivory, cut: 0.08)
        case .twinRails:
            plate(mid, 0, length * 0.92, 0.12, 0, HistoryChassis.iron)
            for s: Float in [-1, 1] {
                plate(mid, s * 0.12, length, 0.06, 2, HistoryChassis.copper)
                plate(mid, s * 0.12, length * 0.72, 0.025, 3, M.ivory)
            }
            for frac: Float in [0.28, 0.72] {
                plate(length * frac, 0, 0.14, 0.28, 3, M.brass)
            }
        case .rivetedGirder:
            plate(mid, 0, length, 0.31, 0, HistoryChassis.patina)
            plate(mid, 0, length * 0.88, 0.17, 2, M.enamel)
            let rivets = max(3, Int(length * 2.5))
            for i in 0..<rivets {
                let x = length * (0.14 + 0.72 * Float(i) / Float(max(1, rivets - 1)))
                plate(x, 0, 0.065, 0.065, 4, i.isMultiple(of: 2) ? M.ivory : HistorySheet.cursor)
            }
        }
        bearing(0, 0, 4)
    }

    mutating func forearm(_ index: Int) {
        switch index {
        case 0:
            plate(0,0.66,0.26,1.44,1,M.brass)
            plate(0,0.58,0.14,1.04,3,M.enamel)
            for i in 0..<7 { plate(0,0.29+Float(i)*0.083,0.18,0.034,5,M.ivory) }
            bearing(0,1.25,4)
        case 1:
            plate(0,0.16,0.47,0.36,1,M.bronze)
            for t: Float in [-0.15,0.15] {
                plate(t,0.49,0.12,0.65,3,M.brass)
                plate(t,0.78,0.16,0.12,5,M.enamel)
            }
        case 2:
            plate(0,0.45,0.25,1.05,1,M.brass)
            plate(-0.16,0.92,0.57,0.23,3,M.enamel)
            bearing(-0.39,0.92,5)
        default:
            plate(0,0.49,0.35,1.12,1,M.brass)
            plate(-0.07,0.81,0.55,0.62,3,M.enamel)
            for i in 0..<3 { plate(-0.07,0.69+Float(i)*0.11,0.37,0.06,5,M.brass) }
        }
        bearing(0,0,7)
    }

    mutating func pawl() {
        plate(0,0,0.47,0.47,0,M.enamel,cut: 0.16)
        plate(0.035,0.035,0.32,0.32,2,M.brass,cut: 0.11)
        plate(0,0,0.16,0.16,4,M.bronze)
        plate(0,0,0.08,0.08,5,M.ivory)
    }
}
