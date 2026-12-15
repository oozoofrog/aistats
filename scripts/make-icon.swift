// Draws the Cydeck Cyberdeck-style app icon and writes AppIcon.iconset + AppIcon.png.
// Usage: swift scripts/make-icon.swift <output-dir>
// Aesthetic: armored chamfered cyberdeck chassis, Cyberpunk yellow tactical tab,
// recessed phosphor-cyan X-Ray CRT viewport with turbine rotor & sparkline, and vertical strain gauge.
import AppKit

let canvas: CGFloat = 1024
let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func gradient(_ stops: [(CGFloat, UInt32, CGFloat)]) -> CGGradient {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let colors = stops.map { color($0.1, $0.2) } as CFArray
    let locs = stops.map { $0.0 }
    return CGGradient(colorsSpace: cs, colors: colors, locations: locs)!
}

func chamferRect(_ r: CGRect, tl: CGFloat = 0, tr: CGFloat = 0, br: CGFloat = 0, bl: CGFloat = 0) -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: r.minX + bl, y: r.minY))
    p.addLine(to: CGPoint(x: r.maxX - br, y: r.minY))
    if br > 0 { p.addLine(to: CGPoint(x: r.maxX, y: r.minY + br)) }
    p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - tr))
    if tr > 0 { p.addLine(to: CGPoint(x: r.maxX - tr, y: r.maxY)) }
    p.addLine(to: CGPoint(x: r.minX + tl, y: r.maxY))
    if tl > 0 { p.addLine(to: CGPoint(x: r.minX, y: r.maxY - tl)) }
    p.addLine(to: CGPoint(x: r.minX, y: r.minY + bl))
    p.closeSubpath()
    return p
}

func drawIcon(in ctx: CGContext) {
    // 1. Standard macOS squircle tile (824x824 centered on 1024x1024, continuous-style corner radius 185).
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // Outer elevation shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0x000000, 0.48))
    ctx.addPath(tilePath)
    ctx.setFillColor(color(0x070812))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle tile
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    // Deep midnight obsidian background gradient
    let bg = gradient([
        (0.0, 0x161D3D, 1.0),
        (0.48, 0x0C1024, 1.0),
        (1.0, 0x060710, 1.0),
    ])
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Subtle atmospheric cyan & magenta ambient backlights
    let cyanHalo = gradient([(0.0, 0x35F6FF, 0.22), (0.6, 0x35F6FF, 0.04), (1.0, 0x35F6FF, 0.0)])
    ctx.drawRadialGradient(cyanHalo, startCenter: CGPoint(x: 410, y: 545), startRadius: 20,
                           endCenter: CGPoint(x: 410, y: 545), endRadius: 430, options: [])
    let magentaHalo = gradient([(0.0, 0xFF63BF, 0.16), (0.65, 0xFF63BF, 0.02), (1.0, 0xFF63BF, 0.0)])
    ctx.drawRadialGradient(magentaHalo, startCenter: CGPoint(x: 730, y: 270), startRadius: 10,
                           endCenter: CGPoint(x: 730, y: 270), endRadius: 300, options: [])

    // Subtle background PCB traces radiating from the deck to the edges
    ctx.saveGState()
    ctx.setStrokeColor(color(0x35F6FF, 0.11))
    ctx.setLineWidth(5)
    ctx.setLineCap(.square)
    for y in [340.0, 410.0, 520.0, 590.0, 660.0] {
        // Left bus traces
        ctx.move(to: CGPoint(x: 100, y: y))
        ctx.addLine(to: CGPoint(x: 168, y: y))
        // Right bus traces
        ctx.move(to: CGPoint(x: 856, y: y))
        ctx.addLine(to: CGPoint(x: 924, y: y))
    }
    for x in [290.0, 380.0, 512.0, 644.0, 734.0] {
        // Bottom bus traces
        ctx.move(to: CGPoint(x: x, y: 100))
        ctx.addLine(to: CGPoint(x: x, y: 196))
        // Top bus traces
        ctx.move(to: CGPoint(x: x, y: 828))
        ctx.addLine(to: CGPoint(x: x, y: 924))
    }
    ctx.strokePath()
    ctx.restoreGState()

    // 2. Protruding metallic I/O pins on left & right flanks of the cyberdeck
    ctx.saveGState()
    let pinGrad = gradient([(0.0, 0x7A89B8, 1.0), (0.5, 0x3D476E, 1.0), (1.0, 0x202642, 1.0)])
    for y in stride(from: 330.0, through: 650.0, by: 64.0) {
        for x in [156.0, 838.0] {
            let pin = CGRect(x: x, y: y, width: 30, height: 22)
            let pPath = CGPath(roundedRect: pin, cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.saveGState()
            ctx.addPath(pPath); ctx.clip()
            ctx.drawLinearGradient(pinGrad, start: CGPoint(x: pin.minX, y: pin.maxY), end: CGPoint(x: pin.minX, y: pin.minY), options: [])
            ctx.restoreGState()
        }
    }
    ctx.restoreGState()

    // 3. Main Armored Cyberdeck Chassis (chamfered top-right & bottom-left)
    let deck = CGRect(x: 178, y: 196, width: 668, height: 616)
    let deckPath = chamferRect(deck, tl: 24, tr: 78, br: 24, bl: 78)

    // Chassis drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 32, color: color(0x000000, 0.72))
    ctx.addPath(deckPath)
    ctx.setFillColor(color(0x121833))
    ctx.fillPath()
    ctx.restoreGState()

    // Chassis metallic body fill
    ctx.saveGState()
    ctx.addPath(deckPath)
    ctx.clip()
    let chassisGrad = gradient([
        (0.0, 0x242E58, 1.0),
        (0.28, 0x171E3E, 1.0),
        (0.85, 0x10152D, 1.0),
        (1.0, 0x0B0F22, 1.0),
    ])
    ctx.drawLinearGradient(chassisGrad, start: CGPoint(x: deck.minX, y: deck.maxY), end: CGPoint(x: deck.maxX, y: deck.minY), options: [])

    // Subtle machined diagonal armor seam lines
    ctx.setStrokeColor(color(0xFFFFFF, 0.05))
    ctx.setLineWidth(3)
    ctx.move(to: CGPoint(x: deck.minX, y: 318))
    ctx.addLine(to: CGPoint(x: deck.maxX, y: 318))
    ctx.strokePath()

    // Top-left Cyberpunk Yellow tactical armor header strip (#FCEE09)
    let tab = CGRect(x: 178, y: 742, width: 410, height: 70)
    let tabPath = chamferRect(tab, tl: 24, tr: 0, br: 42, bl: 0)
    ctx.saveGState()
    ctx.addPath(tabPath)
    ctx.clip()
    let yellowGrad = gradient([(0.0, 0xFFF34A, 1.0), (0.65, 0xFCEE09, 1.0), (1.0, 0xD9C400, 1.0)])
    ctx.drawLinearGradient(yellowGrad, start: CGPoint(x: tab.minX, y: tab.maxY), end: CGPoint(x: tab.minX, y: tab.minY), options: [])
    // Three dark cybernetic grip notches carved into the yellow tab
    ctx.setFillColor(color(0x090A15, 0.92))
    for i in 0..<3 {
        let nx = 216.0 + CGFloat(i) * 32.0
        let notch = CGMutablePath()
        notch.move(to: CGPoint(x: nx, y: 760))
        notch.addLine(to: CGPoint(x: nx + 16, y: 760))
        notch.addLine(to: CGPoint(x: nx + 28, y: 794))
        notch.addLine(to: CGPoint(x: nx + 12, y: 794))
        notch.closeSubpath()
        ctx.addPath(notch)
        ctx.fillPath()
    }
    // Small solid tactical indicator pill on yellow bar
    let pill = CGPath(roundedRect: CGRect(x: 332, y: 768, width: 176, height: 18), cornerWidth: 9, cornerHeight: 9, transform: nil)
    ctx.addPath(pill)
    ctx.setFillColor(color(0x090A15, 0.88))
    ctx.fillPath()
    ctx.restoreGState()

    // Top-right status LEDs beside the yellow bar
    let ledSpecs: [(CGFloat, UInt32)] = [(620, 0x35F6FF), (660, 0x39FFAA), (700, 0xFF63BF)]
    for (lx, hex) in ledSpecs {
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 14, color: color(hex, 0.85))
        ctx.setFillColor(color(hex, 1.0))
        ctx.fillEllipse(in: CGRect(x: lx, y: 767, width: 20, height: 20))
        ctx.restoreGState()
    }

    // 4. Recessed X-Ray CRT Viewport (left/center bay)
    let screen = CGRect(x: 220, y: 344, width: 454, height: 368)
    let screenPath = chamferRect(screen, tl: 16, tr: 36, br: 16, bl: 36)

    // Bezel glow outline
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 18, color: color(0x35F6FF, 0.42))
    ctx.addPath(screenPath)
    ctx.setFillColor(color(0x050814))
    ctx.fillPath()
    ctx.restoreGState()

    // Screen interior
    ctx.saveGState()
    ctx.addPath(screenPath)
    ctx.clip()

    let screenBG = gradient([(0.0, 0x0A152E, 1.0), (0.55, 0x060C1C, 1.0), (1.0, 0x040712, 1.0)])
    ctx.drawLinearGradient(screenBG, start: CGPoint(x: screen.midX, y: screen.maxY), end: CGPoint(x: screen.midX, y: screen.minY), options: [])

    // Subtle X-Ray coordinate grid inside CRT
    ctx.setStrokeColor(color(0x35F6FF, 0.08))
    ctx.setLineWidth(2)
    for gx in stride(from: screen.minX + 38, to: screen.maxX, by: 48) {
        ctx.move(to: CGPoint(x: gx, y: screen.minY)); ctx.addLine(to: CGPoint(x: gx, y: screen.maxY))
    }
    for gy in stride(from: screen.minY + 36, to: screen.maxY, by: 48) {
        ctx.move(to: CGPoint(x: screen.minX, y: gy)); ctx.addLine(to: CGPoint(x: screen.maxX, y: gy))
    }
    ctx.strokePath()

    // 4A. Luminous Cyan Cybernetic Cooling Rotor (signature Cydeck X-Ray element)
    let rotorCenter = CGPoint(x: screen.minX + 186, y: screen.minY + 226)
    let outerR: CGFloat = 110
    let hubR: CGFloat = 32

    // Soft phosphor glow behind rotor
    let rotorGlow = gradient([(0.0, 0x35F6FF, 0.34), (0.55, 0x35F6FF, 0.10), (1.0, 0x35F6FF, 0.0)])
    ctx.drawRadialGradient(rotorGlow, startCenter: rotorCenter, startRadius: 10,
                           endCenter: rotorCenter, endRadius: outerR + 48, options: [])

    // Outer dashed technical shroud ring
    ctx.saveGState()
    ctx.setStrokeColor(color(0x35F6FF, 0.45))
    ctx.setLineWidth(6)
    ctx.addEllipse(in: CGRect(x: rotorCenter.x - outerR - 14, y: rotorCenter.y - outerR - 14,
                              width: (outerR + 14) * 2, height: (outerR + 14) * 2))
    ctx.strokePath()

    // Outer accent arc in yellow & magenta (telemetry quadrants)
    ctx.setLineWidth(8)
    ctx.setLineCap(.butt)
    ctx.setStrokeColor(color(0xFCEE09, 0.92))
    ctx.addArc(center: rotorCenter, radius: outerR + 14, startAngle: 0.35, endAngle: 1.45, clockwise: false)
    ctx.strokePath()
    ctx.setStrokeColor(color(0xFF63BF, 0.92))
    ctx.addArc(center: rotorCenter, radius: outerR + 14, startAngle: -1.15, endAngle: -0.25, clockwise: false)
    ctx.strokePath()
    ctx.restoreGState()

    // 9 curved turbine blades with cyan glow
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 14, color: color(0x35F6FF, 0.85))
    let bladeCount = 9
    for i in 0..<bladeCount {
        let baseAngle = CGFloat(i) * (2 * .pi / CGFloat(bladeCount)) + 0.18
        let a1 = baseAngle
        let a2 = baseAngle + 0.34
        let aTip = baseAngle + 0.56
        let p = CGMutablePath()
        let innerStart = CGPoint(x: rotorCenter.x + cos(a1) * (hubR + 4), y: rotorCenter.y + sin(a1) * (hubR + 4))
        let midCtrl = CGPoint(x: rotorCenter.x + cos(a2) * (outerR * 0.72), y: rotorCenter.y + sin(a2) * (outerR * 0.72))
        let tip = CGPoint(x: rotorCenter.x + cos(aTip) * (outerR - 6), y: rotorCenter.y + sin(aTip) * (outerR - 6))
        let backTip = CGPoint(x: rotorCenter.x + cos(aTip - 0.24) * (outerR - 14), y: rotorCenter.y + sin(aTip - 0.24) * (outerR - 14))
        let innerEnd = CGPoint(x: rotorCenter.x + cos(a1 - 0.22) * (hubR + 4), y: rotorCenter.y + sin(a1 - 0.22) * (hubR + 4))
        p.move(to: innerStart)
        p.addQuadCurve(to: tip, control: midCtrl)
        p.addLine(to: backTip)
        p.addQuadCurve(to: innerEnd, control: CGPoint(x: rotorCenter.x + cos(a2 - 0.22) * (outerR * 0.62),
                                                      y: rotorCenter.y + sin(a2 - 0.22) * (outerR * 0.62)))
        p.closeSubpath()
        ctx.addPath(p)
        ctx.setFillColor(color(0x35F6FF, 0.92))
        ctx.fillPath()
    }
    ctx.restoreGState()

    // Rotor core hub (dark anodized center + glowing yellow/cyan core)
    ctx.setFillColor(color(0x0B1126))
    ctx.fillEllipse(in: CGRect(x: rotorCenter.x - hubR, y: rotorCenter.y - hubR, width: hubR * 2, height: hubR * 2))
    ctx.setStrokeColor(color(0x35F6FF, 0.95))
    ctx.setLineWidth(6)
    ctx.strokeEllipse(in: CGRect(x: rotorCenter.x - hubR, y: rotorCenter.y - hubR, width: hubR * 2, height: hubR * 2))
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 12, color: color(0xFCEE09, 0.95))
    ctx.setFillColor(color(0xFCEE09))
    ctx.fillEllipse(in: CGRect(x: rotorCenter.x - 13, y: rotorCenter.y - 13, width: 26, height: 26))
    ctx.restoreGState()

    // 4B. Right-side X-Ray silicon die / chip telemetry block inside CRT
    let die = CGRect(x: screen.minX + 346, y: screen.minY + 150, width: 84, height: 146)
    let diePath = chamferRect(die, tl: 8, tr: 16, br: 8, bl: 16)
    ctx.addPath(diePath)
    ctx.setFillColor(color(0x111E3F, 0.92))
    ctx.fillPath()
    ctx.addPath(diePath)
    ctx.setStrokeColor(color(0x35F6FF, 0.68))
    ctx.setLineWidth(4)
    ctx.strokePath()
    // P-Core / E-Core glowing micro-cells inside the silicon die
    let coreColors: [UInt32] = [0x35F6FF, 0x35F6FF, 0x39FFAA, 0xFCEE09, 0xFF63BF, 0x35F6FF]
    for row in 0..<3 {
        for col in 0..<2 {
            let cx = die.minX + 14 + CGFloat(col) * 32
            let cy = die.maxY - 40 - CGFloat(row) * 38
            let hex = coreColors[row * 2 + col]
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 8, color: color(hex, 0.75))
            ctx.setFillColor(color(hex, 0.95))
            ctx.fill(CGRect(x: cx, y: cy, width: 22, height: 24))
            ctx.restoreGState()
        }
    }

    // 4C. Live Telemetry Sparkline sweeping across bottom of CRT
    let wavePoints: [CGPoint] = [
        CGPoint(x: screen.minX + 18, y: screen.minY + 52),
        CGPoint(x: screen.minX + 86, y: screen.minY + 52),
        CGPoint(x: screen.minX + 124, y: screen.minY + 84),
        CGPoint(x: screen.minX + 162, y: screen.minY + 42),
        CGPoint(x: screen.minX + 210, y: screen.minY + 72),
        CGPoint(x: screen.minX + 258, y: screen.minY + 50),
        CGPoint(x: screen.minX + 306, y: screen.minY + 114),
        CGPoint(x: screen.minX + 344, y: screen.minY + 34),
        CGPoint(x: screen.minX + 382, y: screen.minY + 78),
        CGPoint(x: screen.maxX - 18, y: screen.minY + 58),
    ]
    // Subtle translucent area fill under waveform
    let fillPath = CGMutablePath()
    fillPath.move(to: CGPoint(x: wavePoints.first!.x, y: screen.minY))
    for pt in wavePoints { fillPath.addLine(to: pt) }
    fillPath.addLine(to: CGPoint(x: wavePoints.last!.x, y: screen.minY))
    fillPath.closeSubpath()
    ctx.saveGState()
    ctx.addPath(fillPath); ctx.clip()
    let waveAreaGrad = gradient([(0.0, 0x39FFAA, 0.30), (1.0, 0x39FFAA, 0.0)])
    ctx.drawLinearGradient(waveAreaGrad, start: CGPoint(x: screen.midX, y: screen.minY + 115),
                           end: CGPoint(x: screen.midX, y: screen.minY), options: [])
    ctx.restoreGState()

    // Bright glowing sparkline stroke
    let wavePath = CGMutablePath()
    wavePath.move(to: wavePoints[0])
    for pt in wavePoints.dropFirst() { wavePath.addLine(to: pt) }
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 16, color: color(0x39FFAA, 0.95))
    ctx.addPath(wavePath)
    ctx.setStrokeColor(color(0x39FFAA, 1.0))
    ctx.setLineWidth(10)
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.strokePath()
    ctx.restoreGState()

    // Hot magenta overload spike dot at waveform peak
    let peak = wavePoints[6]
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 16, color: color(0xFF63BF, 1.0))
    ctx.setFillColor(color(0xFF63BF))
    ctx.fillEllipse(in: CGRect(x: peak.x - 10, y: peak.y - 10, width: 20, height: 20))
    ctx.restoreGState()

    // Subtle CRT horizontal phosphor scanlines
    ctx.setFillColor(color(0x000000, 0.16))
    for sy in stride(from: screen.minY, to: screen.maxY, by: 10) {
        ctx.fill(CGRect(x: screen.minX, y: sy, width: screen.width, height: 3))
    }

    // Subtle diagonal glass specular reflection
    let sheen = CGMutablePath()
    sheen.move(to: CGPoint(x: screen.minX, y: screen.maxY))
    sheen.addLine(to: CGPoint(x: screen.minX + 260, y: screen.maxY))
    sheen.addLine(to: CGPoint(x: screen.minX + 120, y: screen.minY))
    sheen.addLine(to: CGPoint(x: screen.minX, y: screen.minY))
    sheen.closeSubpath()
    ctx.addPath(sheen)
    ctx.setFillColor(color(0xFFFFFF, 0.045))
    ctx.fillPath()
    ctx.restoreGState()

    // Crisp CRT viewport border frame
    ctx.addPath(screenPath)
    ctx.setStrokeColor(color(0x35F6FF, 0.78))
    ctx.setLineWidth(6)
    ctx.strokePath()

    // 5. Right-Side Vertical Segmented Cyber-Strain Gauge
    let gaugeFrame = CGRect(x: 706, y: 344, width: 96, height: 368)
    let gaugePath = chamferRect(gaugeFrame, tl: 12, tr: 22, br: 12, bl: 12)
    ctx.addPath(gaugePath)
    ctx.setFillColor(color(0x070B1A, 0.95))
    ctx.fillPath()
    ctx.addPath(gaugePath)
    ctx.setStrokeColor(color(0x353761, 1.0))
    ctx.setLineWidth(5)
    ctx.strokePath()

    let segCount = 8
    let segGap: CGFloat = 10
    let segPad: CGFloat = 16
    let segHeight = (gaugeFrame.height - segPad * 2 - segGap * CGFloat(segCount - 1)) / CGFloat(segCount)
    let segColors: [UInt32] = [0x39FFAA, 0x39FFAA, 0x35F6FF, 0x35F6FF, 0x35F6FF, 0xFCEE09, 0xFFB000, 0xFF63BF]
    for i in 0..<segCount {
        let sy = gaugeFrame.minY + segPad + CGFloat(i) * (segHeight + segGap)
        let segRect = CGRect(x: gaugeFrame.minX + 14, y: sy, width: gaugeFrame.width - 28, height: segHeight)
        let segPath = CGPath(roundedRect: segRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
        let lit = i < 7 // 7 of 8 segments lit for vivid high-energy readout
        let hex = segColors[i]
        ctx.saveGState()
        if lit {
            ctx.setShadow(offset: .zero, blur: 12, color: color(hex, 0.75))
            ctx.addPath(segPath)
            ctx.setFillColor(color(hex, 0.96))
            ctx.fillPath()
        } else {
            ctx.addPath(segPath)
            ctx.setFillColor(color(hex, 0.16))
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    // 6. Bottom Cyberdeck Tactile Keycaps / Console Strip
    let keyDefs: [(CGFloat, CGFloat, UInt32)] = [
        (256, 152, 0x35F6FF),
        (428, 152, 0x39FFAA),
        (600, 202, 0xFCEE09),
    ]
    for (kx, kw, accent) in keyDefs {
        let keyRect = CGRect(x: kx, y: 230, width: kw, height: 64)
        let keyPath = chamferRect(keyRect, tl: 8, tr: 8, br: 12, bl: 12)
        ctx.saveGState()
        ctx.addPath(keyPath); ctx.clip()
        let kGrad = gradient([(0.0, 0x26315E, 1.0), (1.0, 0x131936, 1.0)])
        ctx.drawLinearGradient(kGrad, start: CGPoint(x: keyRect.midX, y: keyRect.maxY),
                               end: CGPoint(x: keyRect.midX, y: keyRect.minY), options: [])
        ctx.restoreGState()
        ctx.addPath(keyPath)
        ctx.setStrokeColor(color(0x465288, 0.75))
        ctx.setLineWidth(3)
        ctx.strokePath()
        // Glowing tactile slit bar on each deck key
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 10, color: color(accent, 0.85))
        let slit = CGPath(roundedRect: CGRect(x: kx + 22, y: 256, width: kw - 44, height: 12), cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.addPath(slit)
        ctx.setFillColor(color(accent, 0.95))
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.restoreGState() // end chassis clip

    // Crisp outer rim stroke on the armored cyberdeck chassis
    ctx.addPath(deckPath)
    ctx.setStrokeColor(color(0x5264A8, 0.65))
    ctx.setLineWidth(5)
    ctx.strokePath()

    // Outer squircle top specular bevel
    ctx.addPath(tilePath)
    ctx.setStrokeColor(color(0x35F6FF, 0.22))
    ctx.setLineWidth(6)
    ctx.strokePath()

    ctx.restoreGState() // end squircle clip
}

func png(size: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.interpolationQuality = .high
    cg.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    drawIcon(in: cg)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let iconset = outDir.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try png(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try png(size: 1024).write(to: outDir.appendingPathComponent("AppIcon.png"))
print(iconset.path)
