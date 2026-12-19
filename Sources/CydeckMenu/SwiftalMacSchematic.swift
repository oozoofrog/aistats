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
    /// Direction 3: one-shot EMP shockwave start (`GPUMotionClock`), stamped on escalation edges.
    var empEpoch: Double? = nil
    var strainTier: StrainTier = .nominal
    var strainScore: Int = 0
    /// CFG ICE Shield: scales the overload VFX (`.seal` draws none); fault colors and readings never change.
    var ice: ICEShieldLevel = .standard
    /// Slot selection pulse `0...1`; below 1 a crisp energy dot travels along the selected leader.
    var selectionPulse: Float = 1
    /// Main Panel 2.5D choreography. When set, die / I/O matrix / port alphas follow its phases and the
    /// panel draws the leaders and bus traces itself (internal leaders only at rest).
    var spatial: AnatomyChoreography? = nil

    var body: some SwiftalView {
        Canvas { frame, out in
            draw(&out, size: CGSize(width: CGFloat(frame.width), height: CGFloat(frame.height)))
        }
    }

    func draw(_ out: inout PrimitiveEmitter, size: CGSize, miniature: Bool = false) {
        let placement = miniature ? CGAffineTransform(translationX: 4, y: 5).scaledBy(x: 0.5, y: 0.5) : .identity
        let scale: Float = miniature ? 0.5 : 1
        draw(&out, size: size, placement: placement, scale: scale, leaderAlpha: miniature ? 0 : 1,
             miniature: miniature, miniatureFillAlpha: miniature ? 1 : 0)
    }

    /// Renders the schematic mapped smoothly into an arbitrary target rectangle during HUD ↔ Panel morphing.
    /// Dividing `rect.size` by `scale` preserves the exact resting HUD virtual coordinate system (`172×156 @ 0.5×`
    /// = `65 pt` board) at `t = 0` and lands bit-for-bit on the panel schematic (`1.0×`) at `t = 1`.
    func draw(_ out: inout PrimitiveEmitter, in rect: CGRect, scale: Float,
              leaderAlpha: Float, miniatureFillAlpha: Float) {
        let s = CGFloat(max(0.25, scale))
        let virtualSize = CGSize(width: rect.width / s, height: rect.height / s)
        let placement = CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: s, y: s)
        draw(&out, size: virtualSize, placement: placement, scale: scale, leaderAlpha: leaderAlpha,
             miniature: miniatureFillAlpha > 0.5, miniatureFillAlpha: miniatureFillAlpha)
    }

    private func draw(_ out: inout PrimitiveEmitter, size: CGSize, placement: CGAffineTransform,
                      scale: Float, leaderAlpha: Float, miniature: Bool, miniatureFillAlpha: Float) {
        let transform = layout.transform(in: size).concatenating(placement)
        let board = layout.board(in: size).applying(placement)
        chassis(&out, board: board, transform: transform, miniatureFillAlpha: miniatureFillAlpha, scale: scale)
        for (index, unit) in layout.fans.enumerated() {
            let rawFrame = unit.applying(transform)
            let frame = layout.onBoard ? rawFrame.insetBy(dx: 2, dy: 2) : rawFrame
            fanAssembly(&out, frame, index: index, scale: scale)
        }
        let dieAlpha = spatial?.dieAlpha ?? 1 - implantBlend
        if dieAlpha > 0.01 {
            packages(&out, transform: transform, miniature: miniature, scale: scale, alpha: dieAlpha)
        }
        let matrixAlpha = spatial?.matrixAlpha ?? implantBlend
        let portAlpha = spatial?.portAlpha ?? implantBlend
        if max(matrixAlpha, portAlpha) > 0.01 && !miniature {
            implantMatrix(&out, transform: transform, scale: scale, alpha: matrixAlpha, portAlpha: portAlpha)
        }
        if !layout.onBoard && leaderAlpha > 0.01 && (spatial == nil || implantBlend <= 0) {
            leaders(&out, size: size, placement: placement, alpha: leaderAlpha)
        }
        if let phase, !readings.faults.isEmpty, ice != .seal || options.increaseContrast,
           spatial != nil || implantBlend < 0.5 {
            faults(&out, phase: phase, size: size, placement: placement, miniature: miniature)
        }
        if spatial != nil || implantBlend < 0.5 { empShockwave(&out, transform: transform) }
    }

    // MARK: - Direction 3 cyberpsychosis VFX

    /// Per-die VFX tier: 1 = warning / elevated, 2 = critical / high strain, 3 = cyberpsychosis.
    func vfxTier(for fault: ComponentFault) -> Int {
        guard fault != .none else { return 0 }
        if fault == .critical || strainScore >= SystemStrain.overdriveScore {
            return strainTier == .cyberpsychosis ? 3 : 2
        }
        return 1
    }

    private var gpuVFX: Bool { proceduralSparks }
    private var kineticVFX: Bool { proceduralSparks && vfx.kinetic }
    /// Cascade stage × ICE Shield × accessibility for the measured faults.
    var vfx: OverloadVFX { OverloadVFX(OverloadCascade(faults: readings.faults), ice: ice, options: options) }

    private func socRect(_ transform: CGAffineTransform) -> CGRect? {
        guard let cpu = layout.components[.cpu]?.first, let gpu = layout.components[.gpu]?.first else { return nil }
        return cpu.union(gpu).applying(transform)
    }

    func empShockwave(_ out: inout PrimitiveEmitter, transform: CGAffineTransform) {
        guard let empEpoch, kineticVFX, let soc = socRect(transform) else { return }
        let reach = max(soc.width, soc.height) * 1.6
        let frame = CGRect(x: soc.midX - reach, y: soc.midY - reach, width: reach * 2, height: reach * 2)
        out.effect(GPUEffectDescriptor(kind: .shockwave, parameters: SIMD4(Float(reach) * 0.95, 2.6, 0, 0),
                                       speed: 1, startTime: empEpoch, duration: Float(Motion.empShockwave)),
                   in: Rect2D(frame), color: Ink.cyan.rgba,
                   secondary: Ink.fury.rgba, glow: 3.5, intensity: 1.25, staticUnderReduceMotion: false)
    }

    /// Padded perimeter `.ember` around a die. Additive and rendered entirely on the GPU. `gain` is the cascade
    /// stage × ICE Shield factor (`OverloadVFX`); Increase Contrast and `gain == 0` draw no ember at all.
    static func ember(_ out: inout PrimitiveEmitter, die: CGRect, tier: Int, seed: Int,
                      options: DisplayOptions, miniature: Bool = false, densityScale: Float = 1, glowScale: Float = 1) {
        guard !options.increaseContrast, densityScale > 0 else { return }
        let pad: (CGFloat, CGFloat) = tier >= 2 ? (16, 18) : (12, 14)
        let k: CGFloat = miniature ? 0.5 : 1
        let frame = die.insetBy(dx: -pad.0 * k, dy: -pad.1 * k)
        let params = SIMD4<Float>(Float(die.width / 2), Float(die.height / 2), 0, 0)
        let base: Float = tier >= 3 ? 1.45 : tier == 2 ? 1.25 : 1.0
        let intensity = min(1.99, max(0.55 * min(1, densityScale), base * densityScale))
        let glow: Float = (tier >= 2 ? 2.6 : 2.2) * glowScale
        out.effect(GPUEffectDescriptor(kind: .ember, parameters: params, speed: tier >= 2 ? 1.85 : 1.4,
                                       seed: UInt32(truncatingIfNeeded: seed)),
                   in: Rect2D(frame), color: Ink.amber.rgba, secondary: Ink.fury.rgba,
                   glow: glow, intensity: intensity, staticUnderReduceMotion: options.reduceMotion)
    }

    /// Forked plasma bolt between two viewport points. `.arc` parameters are relative to the emitter
    /// frame's center, so translating the frame keeps the bolt attached to its endpoints.
    static func arc(_ out: inout PrimitiveEmitter, from a: CGPoint, to b: CGPoint, tier: Int, seed: Int,
                    options: DisplayOptions, densityScale: Float = 1) {
        // Bolts are kinetic: none under Increase Contrast, Reduce Motion or a sealed ICE.
        guard !options.increaseContrast, !options.reduceMotion, densityScale > 0,
              hypot(b.x - a.x, b.y - a.y) > 2 else { return }
        let frame = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            .insetBy(dx: -8, dy: -8)
        let c = CGPoint(x: frame.midX, y: frame.midY)
        let params = SIMD4<Float>(Float(a.x - c.x), Float(a.y - c.y), Float(b.x - c.x), Float(b.y - c.y))
        let base: Float = tier >= 3 ? 1.55 : 1.3
        let intensity = min(1.99, max(0.75 * min(1, densityScale), base * densityScale))
        out.effect(GPUEffectDescriptor(kind: .arc, parameters: params, speed: 2.2, seed: UInt32(truncatingIfNeeded: seed)),
                   in: Rect2D(frame), color: Ink.cyan.rgba, secondary: Ink.fury.rgba,
                   glow: 2.8, intensity: intensity, staticUnderReduceMotion: options.reduceMotion)
    }

    private func gpuFaults(_ out: inout PrimitiveEmitter, size: CGSize, placement: CGAffineTransform, miniature: Bool) {
        let transform = layout.transform(in: size)
        let board = layout.board(in: size).applying(placement)
        // 4-stage cascade: the more devices fault at once, the hotter every die burns (never damped), scaled by
        // the ICE Shield. Stage 1 keeps the single faulted die local: embers + thermal glow, no bolts.
        let vfx = self.vfx
        let emberScale = vfx.stageGain * vfx.gain
        let arcScale = emberScale
        var faultedCenters: [MetricID: CGPoint] = [:]
        for id in MetricID.allCases {
            guard let fault = readings.faults[id], fault != .none, let bank = layout.components[id] else { continue }
            let tier = vfxTier(for: fault)
            for (index, unit) in bank.enumerated() {
                let die = unit.applying(transform).applying(placement)
                if index == 0 { faultedCenters[id] = CGPoint(x: die.midX, y: die.midY) }
                Self.ember(&out, die: die, tier: tier, seed: id.seed * 16 + index, options: options,
                           miniature: miniature, densityScale: emberScale, glowScale: vfx.gain)
                if options.increaseContrast {
                    // Crisp 2 pt outline instead of glow, jitter or bloom.
                    out.roundedRect(Rect2D(die.insetBy(dx: -2, dy: -2)), fill: .clear, cornerRadius: 1,
                                    border: (fault == .critical ? Ink.danger : Ink.text).rgba, borderWidth: 2)
                    continue
                }
                guard tier >= 2, !miniature, vfx.stage >= 2 else { continue }
                if kineticVFX {
                    out.effect(GPUEffectDescriptor(kind: .jitterOutline, parameters: SIMD4(0, 0.8, 0, 0), speed: 1,
                                                   seed: UInt32(truncatingIfNeeded: id.seed * 16 + index)),
                               in: Rect2D(die.insetBy(dx: -2, dy: -2)), color: Ink.cyan.rgba.opacity(0.6),
                               cornerRadius: 1, secondary: Ink.danger.rgba.opacity(0.6), glow: 0, intensity: 1,
                               staticUnderReduceMotion: false)
                }
                guard index == 0 else { continue }
                // Bolt 1: die edge toward its slot rim along the leader (INTERNAL only; in IMPLANTS keep bolts inside the chassis).
                if implantBlend < 0.5 {
                    let leader = layout.leader(id, in: size).map { $0.applying(placement) }
                    if let anchor = leader.last, let rim = leader.first {
                        let reach = CGPoint(x: anchor.x + (rim.x - anchor.x) * 0.55, y: anchor.y + (rim.y - anchor.y) * 0.55)
                        Self.arc(&out, from: anchor, to: reach, tier: tier, seed: id.seed * 31 + 1, options: options, densityScale: arcScale)
                    }
                }
                // Bolt 2: die edge toward the nearest outer chassis wall.
                let center = CGPoint(x: die.midX, y: die.midY)
                let walls = [(CGPoint(x: board.minX, y: center.y), center.x - board.minX),
                             (CGPoint(x: board.maxX, y: center.y), board.maxX - center.x),
                             (CGPoint(x: center.x, y: board.minY), center.y - board.minY),
                             (CGPoint(x: center.x, y: board.maxY), board.maxY - center.y)]
                if let wall = walls.min(by: { $0.1 < $1.1 })?.0 {
                    let edge = CGPoint(x: min(die.maxX, max(die.minX, wall.x)), y: min(die.maxY, max(die.minY, wall.y)))
                    Self.arc(&out, from: edge, to: wall, tier: tier, seed: id.seed * 31 + 2, options: options, densityScale: arcScale)
                }
            }
        }
        // Cascade bridges: one bolt for a dual cascade, a chain for systemic overload, the full network at meltdown.
        guard !miniature, vfx.bridgeArcs > 0 else { return }
        for (a, b) in vfx.cascade.bridges {
            if let p = faultedCenters[a], let q = faultedCenters[b] {
                let tier = max(vfxTier(for: readings.faults[a] ?? .none), vfxTier(for: readings.faults[b] ?? .none))
                Self.arc(&out, from: p, to: q, tier: tier, seed: a.seed * 97 + b.seed, options: options, densityScale: arcScale)
            }
        }
    }

    private func chassis(_ out: inout PrimitiveEmitter, board: CGRect, transform: CGAffineTransform,
                         miniatureFillAlpha: Float, scale: Float) {
        if let board = layout.historyBoard {
            clusterMeters(&out, board: board, transform: transform)
            return
        }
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
            let stressed = !readings.faults.isEmpty || strainScore >= SystemStrain.elevatedScore
            if kineticVFX && heat > 0.25 && stressed {
                let inset = -5 * CGFloat(scale)
                out.effect(GPUEffectDescriptor(kind: .pulse, speed: Float(1 / Motion.thermalBreath)),
                           in: Rect2D(socRect.insetBy(dx: inset, dy: inset)),
                           color: heatRGB.rgba.opacity(Float(0.10 + heat * 0.18)), cornerRadius: 3 * scale)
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

    func clusterMeters(_ out: inout PrimitiveEmitter, board: HistoryBoard, transform: CGAffineTransform, only: Int? = nil, traces: Bool = true) {
        guard let package = layout.components[.cpu]?.first else { return }
        let cpu = package.applying(transform)
        let meters = [("P", readings.pCorePercent), ("E", readings.eCorePercent)]
        for (index, pair) in zip(board.clusters, meters).enumerated() where only == nil || only == index {
            let (unit, meter) = pair
            guard let value = meter.1 else { continue }
            let r = unit.applying(transform).insetBy(dx: 1, dy: 3)
            // Two short runs from the live performance/efficiency meters terminate at the CPU socket.
            let sign: CGFloat = r.midX < cpu.midX ? 1 : -1
            let end = sign > 0 ? cpu.minX + 5 : cpu.maxX - 5
            for lane in [CGFloat(0), 4] where traces {
                let x = r.midX + sign * lane, y = r.maxY + 10 - lane
                out.trace([CGPoint(x: x, y: r.maxY + 1), CGPoint(x: x, y: y),
                           CGPoint(x: end + sign * lane, y: cpu.minY - 6 - lane),
                           CGPoint(x: end + sign * lane, y: cpu.minY)],
                          HistorySheet.teal.opacity(0.54), 1.2)
            }
            // The same printed meters remain legible over a transparent desktop.
            out.chamferRect(Rect2D(r.insetBy(dx: -1, dy: -1)), cut: 2, fill: HistorySheet.paper)
            let label = meter.0 + (r.width < 42 ? "" : " ") + Format.percent(value)
            out.fitted(label, Rect2D(r.minX, r.minY, r.width, r.height - 7),
                       FontSpec(size: r.width < 42 ? 9 : 12, weight: .bold, monospacedDigits: true),
                       HistorySheet.ink, alignment: .center)
            for i in 0..<8 {
                let pitch = r.width / 8
                let cell = Rect2D(r.minX + CGFloat(i) * pitch, r.maxY - 6, pitch - 1, 5)
                out.roundedRect(cell, fill: Double(i) * 12.5 < value ? HistorySheet.teal : HistorySheet.rule)
            }
        }
    }

    /// Keep all legends inside their package. Only metrics with an observed temperature get a second line.
    private func dieReading(_ out: inout PrimitiveEmitter, _ r: CGRect, _ id: MetricID, _ metric: MetricDisplay,
                            _ ink: ColorRGBA, _ fault: ComponentFault) {
        let tag: String
        let temperature: Double?
        switch id {
        case .cpu: (tag, temperature) = ("CPU", readings.cpuTempCelsius)
        case .gpu: (tag, temperature) = ("GPU", readings.gpuTempCelsius)
        case .memory: (tag, temperature) = ("MEM", nil)
        case .disk: (tag, temperature) = ("SSD", readings.ssdTempCelsius)
        case .network: (tag, temperature) = ("NET", nil)
        case .battery: (tag, temperature) = (readings.hasBattery ? "BAT" : "PWR", nil)
        }
        let title = tag + (fault == .none ? "" : "!")
        let value = metric.available ? (metric.compactReading ?? metric.reading) : "—"
        let temp = temperature.map { String(format: "%.0f°C", $0) }
        let accent = options.increaseContrast ? Ink.text.rgba : ink
        let detail = (options.increaseContrast ? Ink.text : Ink.muted).rgba
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ size: Float,
                  _ color: ColorRGBA, _ alignment: TextAlignment = .center) {
            var font = FontSpec(size: size, weight: .bold, monospacedDigits: true)
            // Leave room for the text renderer to round glyph advances at fractional package widths.
            let measured = CoreTextMeasurer.shared.measure(text, font: font).width
            if measured > Float(w) - 2 { font.size = max(8, floor(size * (Float(w) - 2) / measured)) }
            out.fitted(text, Rect2D(x, y, w, h), font, color, alignment: alignment)
        }
        if id == .memory || id == .disk {
            let mid = r.midY
            let shift: CGFloat = temp == nil ? 0 : 6
            line(title, r.minX + 3, mid - 16 - shift, r.width - 6, 13, 10, accent)
            let reading = id == .disk && r.width < 49 ? value.replacingOccurrences(of: " ", with: "") : value
            line(reading, r.minX + 3, mid - 3 - shift, r.width - 6, 19, id == .disk ? 12 : 15, Ink.text.rgba)
            if let temp { line(temp, r.minX + 2, mid + 10, r.width - 4, 12, 10, detail) }
            if id == .memory, let fraction = metric.fraction {
                for i in 0..<8 {
                    let pitch = (r.width - 8) / 8
                    out.roundedRect(Rect2D(r.minX + 4 + CGFloat(i) * pitch, r.maxY - 9, pitch - 1.5, 5),
                                    fill: Double(i) < fraction * 8 ? accent : Ink.track.rgba)
                }
            }
        } else {
            let w = min(id == .network ? 26 : 35, r.width * 0.39)
            line(title, r.minX + 4, r.midY - (temp == nil ? 7 : 12), w, 14, 11, accent)
            if let temp { line(temp, r.minX + 4, r.midY, w, 12, 10, detail) }
            line(value, r.minX + 5 + w, r.midY - 10, r.width - 10 - w, 20, id == .network ? 12 : 16,
                 Ink.text.rgba, .trailing)
        }
    }

    func packages(_ out: inout PrimitiveEmitter, transform: CGAffineTransform, miniature: Bool,
                  scale: Float, alpha: Float = 1, only: MetricID? = nil) {
        for id in MetricID.allCases where only == nil || only == id {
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
                if layout.onBoard {
                    let cap = active ? RGB(hex: 0x87361D).rgba : HistorySheet.ink
                    out.chamferRect(Rect2D(rect), cut: 3, fill: cap.opacity(0.94))
                    if active {
                        out.roundedRect(Rect2D(rect.midX - 9, rect.minY - 1, 18, 3), fill: RGB(hex: 0xFFA772).rgba)
                    }
                    dieReading(&out, rect, id, metric, HistorySheet.paper, fault)
                    continue
                }
                let dashed = !miniature && !metric.available
                let dieHeat = readings.componentHeat(id)
                let recessed = spatial != nil && implantBlend >= 0.5
                let fillStrength: Float = miniature ? (0.09 + level * 0.48)
                    : recessed ? (0.14 + level * 0.34) : (0.09 + level * 0.21)
                out.roundedRect(Rect2D(rect), fill: Ink.ground.rgba.opacity(alpha), cornerRadius: scale)
                out.roundedRect(Rect2D(rect), fill: ink.rgba.opacity(fillStrength * alpha),
                                cornerRadius: scale, border: outline.rgba.opacity(alpha),
                                borderWidth: dashed ? 0 : miniature ? 0.9 : thick ? 2 : 1,
                                glow: (busy || (recessed && (level > 0.35 || fault != .none))) && options.gutterEffects ? 4 * scale * alpha : 0)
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
                    if recessed && !miniature && metric.available && rect.width >= 10 && rect.height >= 10 {
                        let pad = CGFloat(1.5 * scale)
                        let trackW = max(2, rect.width - pad * 2)
                        let barH = CGFloat(1.5 * scale)
                        let barY = rect.maxY - pad - barH
                        out.roundedRect(Rect2D(rect.minX + pad, barY, trackW, barH),
                                        fill: Ink.track.rgba.opacity(0.75 * alpha))
                        out.roundedRect(Rect2D(rect.minX + pad, barY, max(1, trackW * CGFloat(level)), barH),
                                        fill: ink.rgba.opacity(0.95 * alpha))
                    }
                } else if !miniature {
                    out.roundedRect(Rect2D(rect.minX + 2, rect.minY + 2, max(1, rect.width - 4), 2),
                                    fill: ink.rgba.opacity(0.65 * alpha))
                }
            }
        }
    }

    /// Concept B Ripperdoc Bay I/O Matrix + glowing 5-port implant LED bar inside the same Mac chassis.
    private func implantMatrix(_ out: inout PrimitiveEmitter, transform: CGAffineTransform, scale: Float, alpha: Float,
                               portAlpha: Float) {
        if alpha > 0.01 { matrixBox(&out, transform: transform, scale: scale, alpha: alpha) }
        if portAlpha > 0.01 { portBar(&out, transform: transform, scale: scale, alpha: portAlpha) }
    }

    private func matrixBox(_ out: inout PrimitiveEmitter, transform: CGAffineTransform, scale: Float, alpha: Float) {
        let matrix = CGRect(x: 0.14, y: 0.52, width: 0.72, height: 0.24).applying(transform)
        out.roundedRect(Rect2D(matrix), fill: Ink.ground.rgba.opacity(0.92 * alpha), cornerRadius: 3 * scale,
                        border: Ink.yellow.rgba.opacity(0.85 * alpha), borderWidth: 1.2 * scale,
                        glow: options.gutterEffects ? 2.5 * scale * alpha : 0)
        let linked = externalDevices?.linkedCount ?? 0
        out.fitted("I / O MATRIX", Rect2D(matrix.minX + 3, matrix.minY + 3, max(8, matrix.width - 6), matrix.height * 0.48),
                   FontSpec(family: "Orbitron-Bold", size: 7.2), Ink.yellow.rgba.opacity(alpha), alignment: .center)
        out.fitted("\(linked) LINKED", Rect2D(matrix.minX + 3, matrix.minY + matrix.height * 0.48, max(8, matrix.width - 6), matrix.height * 0.46),
                   FontSpec(family: "JetBrainsMono-Bold", size: 7.2), Ink.cyan.rgba.opacity(alpha), alignment: .center)
    }

    /// Bottom I/O bar with one LED per implant slot (lit in the slot's ink while linked).
    private func portBar(_ out: inout PrimitiveEmitter, transform: CGAffineTransform, scale: Float, alpha: Float) {
        let bar = layout.portBarRect.applying(transform)
        out.roundedRect(Rect2D(bar), fill: Ink.ground.rgba.opacity(0.95 * alpha), cornerRadius: 3 * scale,
                        border: Ink.green.rgba.opacity(0.65 * alpha), borderWidth: 1 * scale)
        let dotR: CGFloat = max(2.2, min(3.4, bar.height * 0.26))
        for slot in MacAnatomyLayout.ledOrder {
            let ink = slot.ink
            let center = layout.ledCenter(slot).applying(transform)
            let cx = center.x
            let cy = center.y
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

    private func leaders(_ out: inout PrimitiveEmitter, size: CGSize, placement: CGAffineTransform = .identity,
                         alpha: Float = 1) {
        let blend = SwiftalSharedComponents.clamp01(implantBlend)
        let a = SwiftalSharedComponents.clamp01(alpha)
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
            let ink = (blend > 0.001
                ? SwiftalSharedComponents.lerpColor(internalColor, implantColor, blend)
                : internalColor).opacity(a)
            let isSelected = blend < 0.5 ? (selection == id) : (selectedImplant == implantSlot)
            out.trace(mapped, Ink.ground.rgba.opacity(a), 3)
            out.trace(mapped, ink, isSelected ? 2 : 1,
                      glow: isSelected && options.gutterEffects ? 2 * a : 0)
            if let end = mapped.last {
                out.circle(Rect2D(end.x - 2.5, end.y - 2.5, 5, 5), fill: Ink.ground.rgba.opacity(a))
                out.circle(Rect2D(end.x - 1.5, end.y - 1.5, 3, 3), fill: ink)
            }
            if isSelected, selectionPulse < 1, let dot = Self.point(along: mapped, at: CGFloat(max(0, selectionPulse))) {
                // Crisp energy pulse from the slot card toward the die; fades as it lands.
                let pulseAlpha = (1 - 0.6 * max(0, selectionPulse)) * a
                out.circle(Rect2D(dot.x - 2.2, dot.y - 2.2, 4.4, 4.4), fill: Ink.text.rgba.opacity(pulseAlpha))
                if options.gutterEffects {
                    out.roundedRect(Rect2D(dot.x - 3, dot.y - 3, 6, 6), fill: ink.opacity(0.35 * alpha),
                                    cornerRadius: 3, glow: 4 * alpha)
                }
            }
        }
    }

    /// Point at arc-length fraction `t` along a polyline.
    static func point(along points: [CGPoint], at t: CGFloat) -> CGPoint? {
        guard let first = points.first else { return nil }
        let lengths = zip(points, points.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
        let total = lengths.reduce(0, +)
        guard total > 0 else { return first }
        var remaining = min(1, max(0, t)) * total
        for ((a, b), length) in zip(zip(points, points.dropFirst()), lengths) {
            if remaining <= length, length > 0 {
                let u = remaining / length
                return CGPoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u)
            }
            remaining -= length
        }
        return points.last
    }

    func faults(_ out: inout PrimitiveEmitter, phase: Double, size: CGSize,
                        placement: CGAffineTransform, miniature: Bool) {
        if gpuVFX {
            gpuFaults(&out, size: size, placement: placement, miniature: miniature)
            criticalNodes(&out, phase: phase, size: size, placement: placement, miniature: miniature)
            return
        }
        // Pinned snapshots and the static fallback keep the deterministic CPU arcs.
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
                            procedural: false)
            }
        }
        criticalNodes(&out, phase: phase, size: size, placement: placement, miniature: miniature)
    }

    private func criticalNodes(_ out: inout PrimitiveEmitter, phase: Double, size: CGSize,
                               placement: CGAffineTransform, miniature: Bool) {
        for id in MetricID.allCases {
            guard let fault = readings.faults[id] else { continue }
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

    func fanAssembly(_ out: inout PrimitiveEmitter, _ frame: CGRect, index: Int, scale: Float) {
        fan(&out, frame, index: index, scale: scale)
        if layout.onBoard, readings.fans.indices.contains(index), min(frame.width, frame.height) >= 37 {
            let d = min(34, max(29, min(frame.width, frame.height) * 0.61))
            let hub = CGRect(x: frame.midX - d / 2, y: frame.midY - d / 2, width: d, height: d)
            out.circle(Rect2D(hub), fill: Ink.ground.rgba)
            out.circle(Rect2D(hub), fill: HistorySheet.rule, ringWidth: 1)
            out.fitted(String(readings.fans[index].rpm), Rect2D(hub.minX, hub.midY - 11, d, 13),
                       FontSpec(size: d < 34 ? 10 : 11, weight: .bold, monospacedDigits: true), Ink.text.rgba, alignment: .center)
            out.fitted("RPM", Rect2D(hub.minX, hub.midY + 1, d, 10),
                       FontSpec(size: 8, weight: .bold), HistorySheet.paper, alignment: .center)
        }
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
        let count = layout.onBoard ? 9 : 19
        for i in 0..<count {
            let angle = CGFloat(i) * 2 * .pi / CGFloat(count) + spin
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: box.midX + r * (x * cos(angle) - y * sin(angle)),
                        y: box.midY + r * (x * sin(angle) + y * cos(angle)))
            }
            if layout.onBoard {
                out.trace([point(0.38, 0), point(0.66, 0.08), point(0.77, 0.32)], color, Float(r * 0.15))
            } else {
                out.trace([point(0.28, 0), point(0.595, 0.105), point(0.74, 0.42)], color, 1.3 * scale)
            }
        }
    }

    static func sparks(_ out: inout PrimitiveEmitter, _ rect: CGRect, _ fault: ComponentFault,
                       _ phase: Double, _ seed: Int, _ transform: CGAffineTransform, options: DisplayOptions,
                       procedural: Bool = false) {
        if procedural && !options.reduceMotion {
            // Blazing Direction 3 path: perimeter embers, plus a forked bolt across critical zones.
            let zone = rect.applying(transform)
            let tier = fault == .critical ? 2 : 1
            let params = SIMD4<Float>(Float(zone.width / 2), Float(zone.height / 2), 0, 0)
            let frame = Rect2D(zone.insetBy(dx: -3, dy: -4))
            if options.increaseContrast {
                out.effect(GPUEffectDescriptor(kind: .ember, parameters: params, speed: 1.4, seed: UInt32(seed)),
                           in: frame, color: Ink.text.rgba, secondary: Ink.text.rgba, glow: 0, intensity: 1,
                           staticUnderReduceMotion: false)
                return
            }
            out.effect(GPUEffectDescriptor(kind: .ember, parameters: params, speed: tier == 2 ? 1.85 : 1.4,
                                           seed: UInt32(seed)),
                       in: frame, color: Ink.amber.rgba, secondary: Ink.fury.rgba,
                       glow: tier == 2 ? 4.0 : 3.0, intensity: tier == 2 ? 1.5 : 1.1, staticUnderReduceMotion: false)
            if tier == 2 && zone.width > 8 {
                arc(&out, from: CGPoint(x: zone.minX + 1, y: zone.midY), to: CGPoint(x: zone.maxX - 1, y: zone.midY),
                    tier: 2, seed: seed &+ 5, options: options)
            }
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
