import Swiftal

/// A Scotch yoke under the nameplate. The eccentric pin runs inside the
/// vertical slot. R(a) R(-2a) R(a) gives the rod a pure cosine translation
/// without advancing a simulator each frame.
struct HistoryPress: SwiftalView {
    let size: Size2D
    var torqueTeeth: Float = 0
    static let teeth = 22
    static let idlerTeeth = 10
    static let level = HistorySheet.stageTop + HistorySheet.stageHeight + HistorySheet.row/2
    static let input = HistoryGearTrain.Wheel(id:"his.case.pin.0.5",teeth:HistoryCase.toothCount,direction:1,
                                             center:.zero,phase:HistoryCase.pinion(at:level),parent:nil)
    static let idler = input.meshing("idler",teeth:idlerTeeth,along:0,prefix:"his.press.")
    static let fly = idler.meshing("fly",teeth:teeth,along:0,prefix:"his.press.")
    static let gains: [Float] = [1,-2,1]
    static let crank: Float = 6
    static let shaft = fly.center.x * HistoryCase.unit - HistorySheet.gutter/2

    private func bearing(_ index: Int, depth: Float = 0, rotZ: Float = 0) -> Transform3D {
        let x = Self.shaft + Float(index)*Self.crank/2
        return Transform3D(translation: SIMD3(0,0,depth),rotationEuler: SIMD3(0,0,rotZ),anchor: SIMD3(x/size.width,0.5,0),interactive: false)
    }

    var body: some SwiftalView {
        let w = size.width, h = size.height
        let flyAngle = torqueTeeth == 0 ? 0 : torqueTeeth * 2 * .pi / Float(Self.teeth)
        let idlerAngle = torqueTeeth == 0 ? 0 : -torqueTeeth * 2 * .pi / Float(Self.idlerTeeth)
        return ZStack(alignment: .topLeading) {
            ForEach([Self.idler, Self.fly],id: \.id) { wheel in
                let angle = wheel.id == Self.fly.id ? flyAngle : idlerAngle
                Scene3D(id:wheel.id,transform:Transform3D(translation:SIMD3(0,0,2),rotationEuler:SIMD3(0,0,angle))) { f in
                    let x = f.x + wheel.center.x * HistoryCase.unit - HistorySheet.gutter/2
                    return HistoryMechanism.spoked(wheel,center:Point2D(x:x,y:f.midY),unit:HistoryCase.unit)
                }.frame(width:w,height:h)
            }
            Surface3D(id:"his.press.0",transform:bearing(0,depth:3,rotZ:flyAngle)) {
                ZStack(alignment:.topLeading) {
                    Surface3D(id:"his.press.1",transform:bearing(1,rotZ:-2*flyAngle)) {
                        Surface3D(id:"his.press.2",transform:bearing(2,rotZ:flyAngle)) {
                            Canvas(size:size) { f,out in
                                let x = f.x+Self.shaft+Self.crank
                                let y = f.midY
                                out.roundedRect(Rect2D(x:x+2,y:y-2.4,width:40,height:4.8),fill:HistoryChassis.tarnish)
                                out.roundedRect(Rect2D(x:x+2,y:y-1.6,width:40,height:1.6),fill:HistoryMechanism.ivory)
                                out.roundedRect(Rect2D(x:x-3.5,y:y-10,width:7,height:20),
                                                fill:HistoryChassis.iron,cornerRadius:3,border:HistoryMechanism.brass,borderWidth:1.4)
                            }
                        }.frame(width:w,height:h)
                    }.frame(width:w,height:h)
                    Surface3D(id:"his.press.pin",transform:Transform3D(translation:SIMD3(0,0,3))) {
                        Canvas(size:size) { f,out in
                            HistoryChassis.journal(&out,Point2D(x:f.x+Self.shaft+Self.crank,y:f.midY),2.5)
                        }
                    }.frame(width:w,height:h)
                }.frame(width:w,height:h)
            }.frame(width:w,height:h)
            Surface3D(id:"his.press.sleeve",transform:Transform3D(translation:SIMD3(0,0,7))) {
                Canvas(size:size) { f,out in
                    for i in 0..<5 {
                        let x = f.x+36+Float(i)*3.6
                        let v: Float = i == 0 || i == 4 ? 7 : 5
                        out.roundedRect(Rect2D(x:x,y:f.midY-v,width:3.6,height:2*v),fill:HistoryChassis.copper)
                        out.roundedRect(Rect2D(x:x,y:f.midY-v+1,width:2.4,height:v*0.65),fill:HistoryMechanism.ivory)
                        out.roundedRect(Rect2D(x:x,y:f.midY+1,width:2.4,height:2),fill:HistoryMechanism.brass)
                    }
                }
            }.frame(width:w,height:h)
        }.frame(width:w,height:h)
    }
}
