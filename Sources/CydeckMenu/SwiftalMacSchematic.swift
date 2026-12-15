import Foundation
import CydeckCore
import Swiftal

extension Theme.Ink {
    var rgba: ColorRGBA { ColorRGBA(hex: rawValue) }
}

extension RGB {
    var rgba: ColorRGBA { ColorRGBA(r: Float(red), g: Float(green), b: Float(blue)) }
}

extension Rect2D {
    init(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        self.init(x: Float(x), y: Float(y), width: Float(w), height: Float(h))
    }

    init(_ r: CGRect) { self.init(r.minX, r.minY, r.width, r.height) }
}

extension PrimitiveEmitter {
    mutating func trace(_ points: [CGPoint], _ color: ColorRGBA, _ width: Float, glow: Float = 0) {
        for (a, b) in zip(points, points.dropFirst()) {
            line(from: Point2D(x: Float(a.x), y: Float(a.y)), to: Point2D(x: Float(b.x), y: Float(b.y)),
                 color: color, width: width, glow: glow)
        }
    }

    mutating func label(_ string: String, _ box: Rect2D, _ font: FontSpec, _ color: ColorRGBA) {
        text(string, frame: box, font: font, color: color, alignment: .center)
    }
}

/// Normalized chassis coordinates are shared with the slot leaders and pointer hit testing.
struct SwiftalMacSchematic: SwiftalView, Equatable {
    let layout: MacAnatomyLayout
    let readings: CutawayReadings
    let selection: MetricID?
    let options: DisplayOptions
    let phase: Double?
    var fanRotors: [GPURotor] = []
    var proceduralSparks = false
    var omitFanBlades: Bool = false
    var implantBlend: Float = 0
    var selectedImplant: ImplantSlotID? = nil
    var externalDevices: ExternalDeviceReport? = nil

    var body: some SwiftalView {
        Canvas { frame, out in
            draw(&out, size: CGSize(width: CGFloat(frame.width), height: CGFloat(frame.height)))
        }
    }

    func draw(_ out: inout PrimitiveEmitter, size: CGSize, miniature: Bool = false) {
        let placement = miniature ? CGAffineTransform(translationX: 4, y: 5).scaledBy(x: 0.5, y: 0.5) : .identity
        let scale: Float = miniature ? 0.5 : 1
        draw(&out, size: size, placement: placement, scale: scale, showLeaders: !miniature,
             miniature: miniature, miniatureFillAlpha: miniature ? 1 : 0)
    }

    /// Renders the schematic mapped smoothly into an arbitrary target rectangle during HUD ↔ Panel morphing.
    func draw(_ out: inout PrimitiveEmitter, in rect: CGRect, scale: Float,
              showLeaders: Bool, miniatureFillAlpha: Float) {
        let placement = CGAffineTransform(translationX: rect.minX, y: rect.minY)
        draw(&out, size: rect.size, placement: placement, scale: scale, showLeaders: showLeaders,
             miniature: miniatureFillAlpha > 0.5, miniatureFillAlpha: miniatureFillAlpha)
    }

    private func draw(_ out: inout PrimitiveEmitter, size: CGSize, placement: CGAffineTransform,
                      scale: Float, showLeaders: Bool, miniature: Bool, miniatureFillAlpha: Float) {
        let transform = layout.transform(in: size).concatenating(placement)
        let board = layout.board(in: size).applying(placement)
        chassis(&out, board: board, transform: transform, miniatureFillAlpha: miniatureFillAlpha, scale: scale)
        for (index, unit) in layout.fans.enumerated() {
            fan(&out, unit.applying(transform), index: index, scale: scale)
        }
        if implantBlend < 0.99 {
            packages(&out, transform: transform, miniature: miniature, scale: scale, alpha: 1 - implantBlend)
        }
        if implantBlend > 0.01 && !miniature {
            implantMatrix(&out, transform: transform, scale: scale, alpha: implantBlend)
        }
        if showLeaders { leaders(&out, size: size, placement: placement) }
        if let phase, !readings.faults.isEmpty, implantBlend < 0.5 {
            faults(&out, phase: phase, size: size, placement: placement, miniature: miniature)
        }
    }

    private func chassis(_ out: inout PrimitiveEmitter, board: CGRect, transform: CGAffineTransform,
                         miniatureFillAlpha: Float, scale: Float) {
        let miniature = miniatureFillAlpha > 0.5
        let edge = (options.increaseContrast ? Ink.text : Ink.blue).rgba
        let radius: Float = [.macMini, .macStudio].contains(layout.factor) ? Float(board.width * 0.15) : 4 * scale
        let fillAlpha: Float = options.gutterEffects ? (1 - 0.48 * max(0, min(1, miniatureFillAlpha))) : 1
        out.roundedRect(Rect2D(board), fill: Ink.surface.rgba.opacity(fillAlpha),
                        cornerRadius: radius, border: edge, borderWidth: (options.increaseContrast ? 2 : 1) * scale)
        out.roundedRect(Rect2D(board.insetBy(dx: 3 * CGFloat(scale), dy: 3 * CGFloat(scale))), fill: .clear,
                        cornerRadius: radius - 2 * scale, border: edge.opacity(0.52), borderWidth: 0.8 * scale)
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Rect2D {
            Rect2D(CGRect(x: x, y: y, width: w, height: h).applying(transform))
        }
        for i in 0..<5 {
            let d = CGFloat(i) * 0.025
            let path = [CGPoint(x: 0.09 + d, y: 0.17), CGPoint(x: 0.09 + d, y: 0.38 - d),
                        CGPoint(x: 0.42 + d, y: 0.71 - d), CGPoint(x: 0.88, y: 0.71 - d)]
            out.trace(path.map { $0.applying(transform) }, edge.opacity(0.55), 0.7 * scale)
            out.roundedRect(box(0.78, 0.09 + d, 0.09, 0.01), fill: edge.opacity(0.55))
        }
        switch layout.factor {
        case .macBookAir, .macBookPro:
            out.roundedRect(box(0.15, -0.04, 0.7, 0.04), fill: edge)
            if layout.factor == .macBookAir {
                out.roundedRect(box(0.18, 0.06, 0.75, 0.30), fill: Ink.track.rgba)
            } else {
                out.roundedRect(box(0.13, 0.07, 0.74, 0.18), fill: .clear, cornerRadius: 5 * scale,
                                border: Ink.amber.rgba, borderWidth: 2 * scale)
            }
        case .iMac:
            out.roundedRect(box(0.04, 0.04, 0.92, 0.49), fill: .ground, border: edge, borderWidth: scale)
            out.roundedRect(box(0.4, 1, 0.2, 0.12), fill: .clear, border: edge, borderWidth: scale)
            out.roundedRect(box(0.32, 1.12, 0.36, 0.02), fill: edge)
        case .macPro:
            for i in 0..<5 {
                out.roundedRect(box(0.43, 0.56 + CGFloat(i) * 0.045, 0.42, 0.02), fill: .clear,
                                border: edge.opacity(0.52), borderWidth: scale)
            }
            for x: CGFloat in [0.09, 0.76] {
                out.roundedRect(box(x, -0.05, 0.15, 0.05), fill: .clear, border: edge, borderWidth: 2 * scale)
                out.roundedRect(box(x, 1, 0.15, 0.04), fill: edge)
            }
        default: break
        }
        let heat = readings.thermalHeat
        let heatRGB = CutawayReadings.thermalColor(for: heat)
        if let cpu = layout.components[.cpu]?.first, let gpu = layout.components[.gpu]?.first {
            let socRect = cpu.union(gpu).applying(transform)
            if heat > 0.12 && !options.increaseContrast {
                let inset = -3.2 * CGFloat(scale)
                let haloAlpha = Float(0.06 + heat * (miniature ? 0.24 : 0.18))
                let haloGlow = options.gutterEffects ? Float(2.5 + heat * 9.5) * scale : 0
                out.roundedRect(Rect2D(socRect.insetBy(dx: inset, dy: inset)),
                                fill: heatRGB.rgba.opacity(haloAlpha),
                                cornerRadius: 3 * scale,
                                border: heatRGB.rgba.opacity(Float(0.24 + heat * 0.56)),
                                borderWidth: (0.7 + Float(heat) * 0.8) * scale,
                                glow: haloGlow)
            }
            if !miniature {
                let socBorder = options.increaseContrast
                    ? Ink.text.rgba.opacity(0.8)
                    : Ink.text.rgb.toward(heatRGB, by: heat).rgba.opacity(Float(0.8 + heat * 0.2))
                out.roundedRect(Rect2D(socRect.insetBy(dx: -1.5, dy: -1.5)), fill: .clear,
                                border: socBorder, borderWidth: 0.6 + Float(heat) * 0.6,
                                glow: options.gutterEffects && !options.increaseContrast && heat > 0.2 ? Float(heat * 4.5) : 0)
            }
        }
        if !miniature {
            for x: CGFloat in [0.08, 0.92] {
                for y: CGFloat in [0.08, 0.92] {
                    let center = CGPoint(x: x, y: y).applying(transform)
                    out.circle(Rect2D(center.x - 1.5, center.y - 1.5, 3, 3), fill: edge.opacity(0.52), ringWidth: 0.65)
                }
            }
        }
        if readings.swapActive, let m = layout.components[.memory]?.first?.applying(transform),
           let d = layout.components[.disk]?.first?.applying(transform) {
            let gap = 4 * CGFloat(scale)
            let y = d.minY > m.maxY ? max(m.maxY + gap * 0.75, d.minY - gap) : min(m.minY, d.minY) - gap
            let bend = CGPoint(x: m.midX, y: y)
            let glow: Float = options.gutterEffects ? 2 : 0
            out.trace([CGPoint(x: m.midX, y: m.midY), bend], .magenta, 2 * scale, glow: glow)
            out.trace([bend, CGPoint(x: d.midX, y: y), CGPoint(x: d.midX, y: d.midY)], .amber, 2 * scale, glow: glow)
        }
    }

    private func packages(_ out: inout PrimitiveEmitter, transform: CGAffineTransform, miniature: Bool, scale: Float, alpha: Float = 1) {
        for id in MetricID.allCases {
            guard let bank = layout.components[id], let metric = readings.components[id] else { continue }
            let fault = readings.faults[id] ?? .none
            let ink = id.ink(metric, fault)
            for (index, unit) in bank.enumerated() {
                let rect = unit.applying(transform)
                let level = Float(min(1, max(0, metric.fraction ?? 0)))
                let active = id == selection && implantBlend < 0.5
                let busy = active || (miniature && level > 0) || (id == .disk && readings.diskThroughputActive)
                let outline = options.increaseContrast && metric.available && fault != .critical ? Ink.text : ink
                let thick = active || options.increaseContrast || fault == .critical
                let dashed = !miniature && !metric.available
                let dieHeat = readings.componentHeat(id)
                out.roundedRect(Rect2D(rect), fill: Ink.ground.rgba.opacity(alpha), cornerRadius: scale)
                out.roundedRect(Rect2D(rect), fill: ink.rgba.opacity((0.09 + level * (miniature ? 0.48 : 0.21)) * alpha),
                                cornerRadius: scale, border: outline.rgba.opacity(alpha),
                                borderWidth: dashed ? 0 : miniature ? 0.9 : thick ? 2 : 1,
                                glow: busy && options.gutterEffects ? 4 * scale * alpha : 0)
                if dieHeat > 0.2 && !options.increaseContrast && metric.available {
                    let thermalRGB = CutawayReadings.thermalColor(for: dieHeat)
                    out.roundedRect(Rect2D(rect.insetBy(dx: 0.5 * CGFloat(scale), dy: 0.5 * CGFloat(scale))),
                                    fill: thermalRGB.rgba.opacity(Float(0.06 + dieHeat * 0.16)),
                                    cornerRadius: scale,
                                    border: thermalRGB.rgba.opacity(Float(0.25 + dieHeat * 0.5)),
                                    borderWidth: 0.7 * scale,
                                    glow: options.gutterEffects ? Float(dieHeat * 5) * scale : 0)
                }
                if dashed {
                    for x in stride(from: rect.minX, to: rect.maxX, by: 4) {
                        for y in [rect.minY, rect.maxY] {
                            out.trace([CGPoint(x: x, y: y), CGPoint(x: min(x + 2, rect.maxX), y: y)], ink.rgba, 1)
                        }
                    }
                    for y in stride(from: rect.minY, to: rect.maxY, by: 4) {
                        for x in [rect.minX, rect.maxX] {
                            out.trace([CGPoint(x: x, y: y), CGPoint(x: x, y: min(y + 2, rect.maxY))], ink.rgba, 1)
                        }
                    }
                }
                if active {
                    for x: CGFloat in [-1, 1] {
                        for y: CGFloat in [-1, 1] {
                            let p = CGPoint(x: rect.midX + x * (rect.width / 2 + 2),
                                            y: rect.midY + y * (rect.height / 2 + 2))
                            out.trace([CGPoint(x: p.x - x * 3, y: p.y), p, CGPoint(x: p.x, y: p.y - y * 3)],
                                      Ink.text.rgba, 1.3)
                        }
                    }
                }
                if index == 0 {
                    stencil(&out, rect, id, ink.rgba.opacity(alpha), miniature: miniature)
                } else if !miniature {
                    out.roundedRect(Rect2D(rect.minX + 2, rect.minY + 2, max(1, rect.width - 4), 2),
                                    fill: ink.rgba.opacity(0.65 * alpha))
                }
            }
        }
    }

    /// Concept B Ripperdoc Bay I/O Matrix + glowing 5-port implant LED bar inside the same Mac chassis.
    private func implantMatrix(_ out: inout PrimitiveEmitter, transform: CGAffineTransform, scale: Float, alpha: Float) {
        let matrix = CGRect(x: 0.14, y: 0.52, width: 0.72, height: 0.24).applying(transform)
        out.roundedRect(Rect2D(matrix), fill: Ink.ground.rgba.opacity(0.92 * alpha), cornerRadius: 3 * scale,
                        border: Ink.yellow.rgba.opacity(0.85 * alpha), borderWidth: 1.2 * scale,
                        glow: options.gutterEffects ? 2.5 * scale * alpha : 0)
        let linked = externalDevices?.linkedCount ?? 0
        out.fitted("I / O MATRIX", Rect2D(matrix.minX + 3, matrix.minY + 3, max(8, matrix.width - 6), matrix.height * 0.48),
                   FontSpec(family: "Orbitron-Bold", size: 7.2), Ink.yellow.rgba.opacity(alpha), alignment: .center)
        out.fitted("\(linked) LINKED", Rect2D(matrix.minX + 3, matrix.minY + matrix.height * 0.48, max(8, matrix.width - 6), matrix.height * 0.46),
                   FontSpec(family: "JetBrainsMono-Bold", size: 7.2), Ink.cyan.rgba.opacity(alpha), alignment: .center)

        let bar = layout.portBarRect.applying(transform)
        out.roundedRect(Rect2D(bar), fill: Ink.ground.rgba.opacity(0.95 * alpha), cornerRadius: 3 * scale,
                        border: Ink.green.rgba.opacity(0.65 * alpha), borderWidth: 1 * scale)
        let slotColors: [(ImplantSlotID, Ink)] = [
            (.dock, .magenta), (.optics, .cyan), (.storage, .yellow), (.link, .green), (.audio, .blue)
        ]
        let dotR: CGFloat = max(2.2, min(3.4, bar.height * 0.26))
        for (i, (slot, ink)) in slotColors.enumerated() {
            let t = (CGFloat(i) + 0.5) / CGFloat(slotColors.count)
            let cx = bar.minX + t * bar.width
            let cy = bar.midY
            let active = externalDevices?.slot(slot).connected ?? false
            let color = active ? ink.rgba.opacity(alpha) : Ink.track.rgba.opacity(alpha)
            if active && options.gutterEffects {
                let haloR = dotR * 1.8
                out.circle(Rect2D(cx - haloR, cy - haloR, haloR * 2, haloR * 2),
                           fill: ink.rgba.opacity(0.28 * alpha))
            }
            out.circle(Rect2D(cx - dotR, cy - dotR, dotR * 2, dotR * 2), fill: color)
        }
    }

    private func leaders(_ out: inout PrimitiveEmitter, size: CGSize, placement: CGAffineTransform = .identity) {
        let blend = SwiftalSharedComponents.clamp01(implantBlend)
        for id in MetricID.left + MetricID.right {
            guard let metric = readings.components[id] else { continue }
            let implantSlot = ImplantSlotID.forMetric(id)
            var points = blend > 0.001
                ? layout.blendedLeader(metric: id, implant: implantSlot, in: size, blend: blend)
                : layout.leader(id, in: size)
            let fault = readings.faults[id] ?? .none
            if blend < 0.5, fault == .critical, let kink = SparkGeometry.kink(points) { points = kink.points }
            let mapped = points.map { $0.applying(placement) }
            let internalColor = id.ink(metric, fault).rgba
            let implantConnected = externalDevices?.slot(implantSlot).connected ?? false
            let implantColor = (implantConnected ? implantSlot.ink : .track).rgba
            let ink = blend > 0.001
                ? SwiftalSharedComponents.lerpColor(internalColor, implantColor, blend)
                : internalColor
            let isSelected = blend < 0.5 ? (selection == id) : (selectedImplant == implantSlot)
            out.trace(mapped, Ink.ground.rgba, 3)
            out.trace(mapped, ink, isSelected ? 2 : 1,
                      glow: isSelected && options.gutterEffects ? 2 : 0)
            if let end = mapped.last {
                out.circle(Rect2D(end.x - 2.5, end.y - 2.5, 5, 5), fill: Ink.ground.rgba)
                out.circle(Rect2D(end.x - 1.5, end.y - 1.5, 3, 3), fill: ink)
            }
        }
    }

    private func faults(_ out: inout PrimitiveEmitter, phase: Double, size: CGSize,
                        placement: CGAffineTransform, miniature: Bool) {
        let transform = layout.transform(in: size)
        for id in MetricID.allCases {
            guard let fault = readings.faults[id], let bank = layout.components[id] else { continue }
            for (index, unit) in bank.enumerated() {
                let rect = unit.applying(transform)
                if !miniature && !options.reduceMotion && !options.increaseContrast {
                    let dx = FX.chromaticOffset * ((SparkGeometry.step(phase) + index).isMultiple(of: 2) ? 1 : -1)
                    let placed = rect.applying(placement)
                    for (offset, ink) in [(dx, Ink.cyan), (-dx, Ink.danger)] {
                        out.roundedRect(Rect2D(placed.offsetBy(dx: offset, dy: 0)), fill: .clear,
                                        cornerRadius: 1, border: ink.rgba.opacity(0.6), borderWidth: 0.8)
                    }
                }
                Self.sparks(&out, rect, fault, phase, id.seed * 16 + index, placement, options: options,
                            procedural: proceduralSparks)
            }
            if !miniature, fault == .critical, let node = SparkGeometry.kink(layout.leader(id, in: size))?.node {
                let placedNode = node.applying(placement)
                for ray in SparkGeometry.node(at: node, phase: phase, seed: id.seed) {
                    out.trace([ray.from.applying(placement), ray.to.applying(placement)], Ink.text.rgba, 1,
                              glow: options.gutterEffects ? 2 : 0)
                }
                out.circle(Rect2D(placedNode.x - 1.6, placedNode.y - 1.6, 3.2, 3.2), fill: Ink.text.rgba)
            }
        }
    }

    private func stencil(_ out: inout PrimitiveEmitter, _ r: CGRect, _ id: MetricID, _ color: ColorRGBA, miniature: Bool) {
        func tag(_ name: String, _ box: CGRect, dark: Bool = false) {
            // Tall memory, storage and battery packages have room for a vertical legend.
            if !miniature, name.count > 1, box.height > box.width * 1.6 {
                let pitch = min(8, (box.height - 3) / CGFloat(name.count))
                let top = box.midY - pitch * CGFloat(name.count) / 2
                for (i, letter) in name.enumerated() {
                    tag(String(letter), CGRect(x: box.minX, y: top + pitch * CGFloat(i), width: box.width, height: pitch), dark: dark)
                }
                return
            }
            let available = Float(box.width) - (miniature ? 1 : 3)
            let size = min(miniature ? 4 : 7, Float(box.height - 0.6), available / (Float(name.count) * 0.6))
            guard size >= 2 else { return }
            out.label(name, Rect2D(box), FontSpec(family: "JetBrainsMono-Bold", size: size), dark ? .ground : .white)
        }
        switch id {
        case .cpu:
            guard let perf = readings.pCorePercent, let efficiency = readings.eCorePercent else { tag("CPU", r); return }
            let split = r.divided(atDistance: r.width * 0.58, from: .minXEdge)
            for (die, value, name, ink) in [(split.slice, perf, "P", color), (split.remainder, efficiency, "E", .cyan)] {
                out.roundedRect(Rect2D(die.insetBy(dx: 0.7, dy: 0.7)), fill: ink.opacity(0.2 + Float(value) * 0.0065))
                tag(name, die, dark: value >= 60 && options.gutterEffects)
            }
        case .gpu:
            let split = r.divided(atDistance: r.width * 0.36, from: .maxXEdge)
            tag("GPU", split.remainder)
            let ane = split.slice.insetBy(dx: 1, dy: 1)
            out.circle(Rect2D(ane), fill: readings.aneActive ? .magenta : Ink.track.rgba)
            if readings.aneActive { out.circle(Rect2D(ane), fill: .white, ringWidth: 0.6) }
        case .network:
            let horizontal = r.width > r.height
            let count = min(6, max(1, Int(max(r.width, r.height) / (miniature ? 2.5 : 5))))
            for i in 0..<count {
                let t = (CGFloat(i) + 0.5) / CGFloat(count)
                let x = horizontal ? r.minX + t * r.width : r.midX
                let y = horizontal ? r.midY : r.minY + t * r.height
                let radius: CGFloat = miniature ? 0.8 : 1.6
                out.circle(Rect2D(x - radius, y - radius, radius * 2, radius * 2), fill: i < readings.activePorts ? color : Ink.track.rgba)
            }
        case .memory: tag("MEM", r)
        case .disk: tag("SSD", r)
        case .battery: tag(readings.hasBattery ? "BAT" : "PWR", r)
        }
    }

    static func fanBladeColor(readings: CutawayReadings, fanIndex: Int) -> RGB {
        let speed = readings.fanReading(at: fanIndex)?.fraction ?? (readings.fanFraction ?? 0)
        let heatRGB = CutawayReadings.thermalColor(for: readings.thermalHeat)
        return Ink.muted.rgb.toward(heatRGB, by: 0.35 + speed * 0.65)
    }

    private func fan(_ out: inout PrimitiveEmitter, _ box: CGRect, index: Int, scale: Float) {
        let speed = readings.fanReading(at: index)?.fraction ?? (readings.fanFraction ?? 0)
        let heat = readings.thermalHeat
        let heatRGB = CutawayReadings.thermalColor(for: heat)
        let color = Self.fanBladeColor(readings: readings, fanIndex: index).rgba
        let r = min(box.width, box.height) / 2
        func ring(_ f: CGFloat) -> Rect2D { Rect2D(box.midX - f*r, box.midY - f*r, 2*f*r, 2*f*r) }
        out.circle(ring(1), fill: .ground)
        if heat > 0.22 && !options.increaseContrast {
            out.roundedRect(ring(1),
                            fill: heatRGB.rgba.opacity(Float(0.04 + heat * 0.14)),
                            cornerRadius: Float(r),
                            border: heatRGB.rgba.opacity(Float(0.32 + heat * 0.58)),
                            borderWidth: (1 + Float(speed) * 1.5) * scale,
                            glow: options.gutterEffects ? Float(heat * 6.5) * scale : 0)
        } else {
            out.circle(ring(1), fill: color, ringWidth: (1 + Float(speed) * 1.5) * scale)
        }
        out.circle(ring(0.82), fill: color.opacity(0.6), ringWidth: scale)
        let hubColor = options.increaseContrast ? Ink.cyan.rgba : Ink.cyan.rgb.toward(heatRGB, by: heat * 0.85).rgba
        out.circle(ring(0.22), fill: hubColor, ringWidth: scale)
        guard !omitFanBlades else { return }
        let rotor: GPURotor? = index < fanRotors.count ? fanRotors[index] : fanRotors.first
        if let rotor {
            let center = Point2D(x: Float(box.midX), y: Float(box.midY))
            out.rotating(about: center, rotor: rotor) { out in
                drawBlades(&out, box: box, r: r, color: color, spin: 0, scale: scale)
            }
        } else {
            drawBlades(&out, box: box, r: r, color: color, spin: CGFloat(readings.bladeStep) * .pi / 60, scale: scale)
        }
    }

    private func drawBlades(_ out: inout PrimitiveEmitter, box: CGRect, r: CGFloat,
                            color: ColorRGBA, spin: CGFloat, scale: Float) {
        for i in 0..<19 {
            let angle = CGFloat(i) * 2 * .pi / 19 + spin
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: box.midX + r * (x * cos(angle) - y * sin(angle)),
                        y: box.midY + r * (x * sin(angle) + y * cos(angle)))
            }
            out.trace([point(0.28, 0), point(0.595, 0.105), point(0.74, 0.42)], color, 1.3 * scale)
        }
    }

    static func sparks(_ out: inout PrimitiveEmitter, _ rect: CGRect, _ fault: ComponentFault,
                       _ phase: Double, _ seed: Int, _ transform: CGAffineTransform, options: DisplayOptions,
                       procedural: Bool = false) {
        if procedural && !options.reduceMotion {
            let ink: Ink = options.increaseContrast ? .text : fault == .warning ? .amber : .danger
            let bounds = rect.applying(transform).insetBy(dx: -3, dy: -4)
            out.effect(GPUEffectDescriptor(kind: .sparks, speed: Float(1 / Motion.spark), seed: UInt32(seed)),
                       in: Rect2D(bounds), color: ink.rgba)
            return
        }
        let bolt = SparkGeometry(rect: rect, fault: fault, phase: phase, seed: seed)
        let full = transform.isIdentity
        for (index, arc) in bolt.arcs.enumerated() {
            let path = arc.map { $0.applying(transform) }
            if options.increaseContrast {
                out.trace(path, Ink.text.rgba, 1.5)
                continue
            }
            let ink: Ink = fault == .warning ? .amber : full ? [Ink.cyan, .danger, .text][index % 3] : .danger
            out.trace(path, ink.rgba, full ? Float(FX.sparkStroke) : 1.5,
                      glow: options.gutterEffects ? (full ? Float(FX.sparkGlowRadius) : 1.5) : 0)
            out.trace(path, .white, full ? Float(FX.sparkCore) : 0.5)
        }
        for (i, dash) in bolt.dashes.enumerated() {
            let ink: Ink = options.increaseContrast ? .text : fault == .warning ? .yellow : [Ink.text, .danger, .cyan][i % 3]
            out.trace([dash.from.applying(transform), dash.to.applying(transform)], ink.rgba, full ? Float(FX.sparkDash) : 0.9)
        }
    }
}
