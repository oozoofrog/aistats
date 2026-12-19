import Foundation
import Swiftal

/// Fixed lettering and decimal separators share a plate with independently
/// indexed wheels. Assign places from the right so a new leading digit does
/// not inherit the ones wheel's angle.
struct HistoryCounter: SwiftalView {
    let size: Size2D
    let plate: PrimitiveEmitter
    let wheels: [Digit]
    let spindles: [HistorySpindle]

    struct Digit {
        let id: String
        let center: Point2D
        let width, height: Float
        let number: Int
        let tumble: Float
        var pose: Transform3D {
            Transform3D(translation: SIMD3(0,0,0.45),
                        rotationEuler: SIMD3(-Float(number) * .pi/5 - tumble,0,0),
                        scale: SIMD3(width,height,height))
        }
    }

    init(id: String, size: Size2D, exposed: Bool = false, draw: (inout PrimitiveEmitter) -> Void) {
        self.size = size
        let bounds = Rect2D(width:size.width,height:size.height)
        var ink = PrimitiveEmitter(bounds:bounds)
        draw(&ink)
        var face = PrimitiveEmitter(bounds:bounds)
        // Each engraving sits on a short axle reaching back to the rack.
        // Draw axles first so no shaft can cross a switch or a label.
        var rods: [HistorySpindle] = []
        func seat(_ run: TextRun) -> Rect2D {
            let measured = CoreTextMeasurer.shared.measure(run.text,font:run.font).width
            let allowance = Float(run.text.filter(\.isNumber).count)*run.font.size*0.09
            let span = min(run.frame.width,measured + 5 + allowance)
            let h = min(run.frame.height,run.font.size*1.38)
            let start = run.alignment == .leading ? run.frame.x :
                (run.alignment == .center ? run.frame.midX-span/2 : run.frame.maxX-span)
            return Rect2D(x:start,y:run.frame.midY-h/2,width:span,height:h)
        }
        let seats = ink.textRuns.map(seat)
        if exposed {
            let rows = Dictionary(grouping:seats,by:{ $0.midY })
            for (index,y) in rows.keys.sorted().enumerated() {
                guard let row = rows[y], let first = row.min(by:{ $0.x < $1.x }),
                      let last = row.max(by:{ $0.maxX < $1.maxX }) else { continue }
                let update = id == "update"
                let start: Float = update ? 21 : 0
                let end = min(size.width-(update ? 21 : 3),last.maxX+9)
                HistoryChassis.rod(&face,Point2D(x:start,y:y),Point2D(x:end,y:y),gauge:3)
                if end > 7 { HistoryChassis.journal(&face,Point2D(x:end,y:y),2.8) }
                if id == "strip" || id == "trace" { continue }
                let left = first.maxX+3
                let right: Float
                if id == "record" && first.width < size.width*0.57 && y > size.height*0.30 && y < size.height*0.60 {
                    right = size.width-98
                } else if row.count == 2 {
                    right = last.x-3
                } else if id == "name" {
                    right = size.width-4
                } else { continue }
                guard right-left >= 14 else { continue }
                for x in [left,right] {
                    HistoryChassis.journal(&face,Point2D(x:x,y:y),3.6)
                }
                let span = right-left
                let couplerKind = HistoryWorksPlan.current.couplerKind(readoutID: id, rowIndex: index, span: span)
                rods.append(HistorySpindle(id:"his.spindle.\(id).\(index)",a:Point2D(x:left,y:y),
                                           length:span,size:size,kind:couplerKind))
            }
        }
        spindles = rods
        for p in ink.primitives { face.emit(p) }
        var digits: [Digit] = []
        for (row,original) in ink.textRuns.enumerated() {
            var run = original
            if exposed && !(id == "update" && run.frame.height == 24) {
                face.chamferRect(seats[row],cut:2,fill:HistoryChassis.iron)
                run.color = run.color == HistorySheet.cursor ? RGB(hex:0xFF9561).rgba :
                    run.color == HistorySheet.teal ? RGB(hex:0x94E0BF).rgba : HistoryMechanism.ivory
            }
            let characters = Array(run.text)
            guard id != "name", characters.contains(where: { $0.isASCII && $0.isNumber }),
                  !run.text.contains("···"), run.text != "SHA-256" else { face.emit(run); continue }
            let height = min(run.font.size*1.09,run.frame.height)
            let widths = characters.map { ch in
                ch.isNumber ? run.font.size*0.68 : CoreTextMeasurer.shared.measure(String(ch),font:run.font).width
            }
            let natural = widths.reduce(0,+)
            let factor = min(1,run.frame.width/max(1,natural))
            let used = natural*factor
            let extra = run.frame.width-used
            var x = run.frame.x + (run.alignment == .leading ? 0 : run.alignment == .center ? extra/2 : extra)
            var index = 0
            while index < characters.count {
                let start = index
                let ch = characters[index]
                if ch.isASCII, let number = ch.wholeNumberValue {
                    let advance = widths[index]*factor
                    let place = characters.count-index-1
                    let key = "his.flap.\(id).\(row).\(place)"
                    let center = Point2D(x: x+advance/2,y: run.frame.midY)
                    let flapLag = HistoryRenderMode.flapTumble
                    let tumble = flapLag == 0 ? 0 : flapLag * (0.95 + Float(place % 4) * 0.34)
                    digits.append(Digit(id:key,center:center,width:advance,height:height,number:number,tumble:tumble))
                    face.roundedRect(Rect2D(x:x,y:center.y-height*0.54,width:advance,height:height*1.08),
                                     fill:HistoryChassis.shadow)
                    x += advance
                    index += 1
                } else {
                    let left = x
                    repeat {
                        x += widths[index]*factor
                        index += 1
                    } while index < characters.count && !(characters[index].isASCII && characters[index].isNumber)
                    let text = String(characters[start..<index])
                    var font = run.font
                    font.size *= factor
                    while font.size > 5 && CoreTextMeasurer.shared.measure(text,font:font).width > x-left { font.size -= 0.25 }
                    let box = Rect2D(x:left,y:run.frame.y,width:x-left,height:run.frame.height)
                    face.fitted(text,box,font,run.color,alignment:.center)
                }
            }
        }
        plate = face
        wheels = digits
    }

    var body: some SwiftalView {
        ZStack(alignment:.topLeading) {
            Canvas(size:size) { f,out in out.emitTranslated(plate,dx:f.x,dy:f.y) }
            ForEach(spindles,id:\.id) { $0 }
            ForEach(wheels,id:\.id) { digit in
                Scene3D(id:digit.id,transform:digit.pose) { f in
                    // Position the axle in viewport coordinates. The leaf is
                    // scaled around the mesh bounds, never around the panel.
                    var mesh = Self.flaps[digit.number]
                    let shift = SIMD3(f.x+digit.center.x,f.y+digit.center.y,Float(0))
                    for i in mesh.vertices.indices { mesh.vertices[i].position += shift }
                    return mesh
                }.frame(width:size.width,height:size.height)
            }
        }.frame(width:size.width,height:size.height)
    }

    private static let flaps = (0..<10).map { build($0) }

    // Each plate is pre-indexed about its own axle. A change of value
    // turns the exposed leaf without drawing unused faces through the dies.
    private static func build(_ digit: Int) -> Mesh3D {
        var m = Mesh3D()
        let t = Float(digit) * .pi/5
        func quad(_ points: [SIMD2<Float>], _ depth: Float, _ color: ColorRGBA) {
            let base = UInt32(m.vertices.count)
            for p in points {
                let pos = SIMD3(p.x, cos(t)*p.y-sin(t)*depth, sin(t)*p.y+cos(t)*depth)
                var v = Vertex3D(position:pos,normal:SIMD3(0,-sin(t),cos(t)),color:color)
                v.isUnlit = true
                m.vertices.append(v)
            }
            m.indices += [base,base+1,base+2,base,base+2,base+3]
        }
        let stops: [Float] = [-0.50,-0.42,-0.34,0.32,0.41,0.50]
        let tones = [HistoryMechanism.bronze,HistoryMechanism.brass,HistoryMechanism.ivory,
                     HistoryChassis.vellum,HistoryChassis.copper]
        for (i,ink) in tones.enumerated() {
            let a = stops[i], b = stops[i+1]
            quad([[-0.45,a],[0.45,a],[0.45,b],[-0.45,b]],0,ink)
        }
        let path = HistoryFigureBank.marks[digit]
        func xy(_ code: Int) -> SIMD2<Float> {
            SIMD2(Float(code/10-2)*0.115,Float(code%10-4)*0.071)
        }
        for (u,v) in zip(path,path.dropFirst()) {
            let a = xy(u), b = xy(v), d = b-a
            let normal = SIMD2(-d.y,d.x)/hypot(d.x,d.y)
            let n = normal * SIMD2(0.081,0.049)
            let cap = d/hypot(d.x,d.y)*0.028
            quad([a-n-cap,b-n+cap,b+n+cap,a+n-cap],0.009,HistoryChassis.shadow)
        }
        return m
    }
}

/// Each readout has an independent, orthographic depth range for its leaves.
struct HistoryReadout: SwiftalView {
    let id: String
    let counter: HistoryCounter
    let flat3D: Bool

    init(_ id: String, _ width: Float, _ height: Float, draw: (Rect2D, inout PrimitiveEmitter) -> Void) {
        self.id = id
        self.flat3D = HistoryRenderMode.flat3D
        let size = Size2D(width:width,height:height)
        counter = HistoryCounter(id:id,size:size,exposed: !id.hasPrefix("history.section.")) { ink in draw(ink.bounds,&ink) }
    }

    var body: some SwiftalView {
        let size = counter.size
        if flat3D || (counter.wheels.isEmpty && counter.spindles.isEmpty) { return AnySwiftalView(counter) }
        var camera = Camera3D.standard2D(viewport:size)
        camera.orthographic = true
        return AnySwiftalView(Viewport3D(id:"his.window."+id,camera:camera,depthBuffer:.automatic) {
            counter
        }.frame(width:size.width,height:size.height))
    }
}
