import Foundation
import CydeckCore
import Swiftal

/// Shared rendering primitives for components that exist in both the compact Overlay HUD
/// (`expansion = 0`) and the expanded Main Panel (`expansion = 1`).
/// Using one implementation guarantees zero visual pop at both endpoints of a seamless layout morph.
enum SwiftalSharedComponents {
    /// Only controls above painted content need the filtered backdrop. The outer bezel
    /// keeps its explicit optics so it can interpolate continuously through the morph.
    static func glassControl(_ out: inout PrimitiveEmitter, frame: Rect2D, fill: ColorRGBA,
                             radius: Float, specular: Float, tint: Float, group: UInt32 = 0,
                             border: ColorRGBA = .clear, width: Float = 0, glow: Float = 0, opacity: Float = 1) {
        var glass = RenderPrimitive(frame: frame, kind: .glassPanel, fill: fill,
                                    borderColor: border, borderWidth: width, cornerRadius: radius,
                                    glowRadius: glow, opacity: opacity, param0: specular, param1: tint)
        glass.glassGroup = group
        glass.glassProfile = .macOSRegular
        glass.glassAppearance = .dark
        out.emit(glass)
    }

    static func clamp01(_ v: Float) -> Float { max(0, min(1, v)) }
    /// Exact at both endpoints so settled transitions match the static frame bit-for-bit.
    static func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a * (1 - t) + b * t }
    static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let u = clamp01((x - edge0) / max(1e-5, edge1 - edge0))
        return u * u * (3 - 2 * u)
    }
    static func lerpRect(_ a: Rect2D, _ b: Rect2D, _ t: Float) -> Rect2D {
        Rect2D(x: lerp(a.x, b.x, t), y: lerp(a.y, b.y, t),
               width: lerp(a.width, b.width, t), height: lerp(a.height, b.height, t))
    }
    static func lerpColor(_ a: ColorRGBA, _ b: ColorRGBA, _ t: Float) -> ColorRGBA {
        ColorRGBA(r: lerp(a.r, b.r, t), g: lerp(a.g, b.g, t), b: lerp(a.b, b.b, t), a: lerp(a.a, b.a, t))
    }
}

/// Unified 7-segment system strain gauge shared by Overlay HUD (`expansion = 0`) and Main Panel (`expansion = 1`).
enum SwiftalStrainGauge {
    static func litSegments(_ score: Int) -> Int {
        score >= 90 ? 7 : score >= SystemStrain.overdriveScore ? 6 : (max(0, score) * 5 + 79) / 80
    }

    /// Compact HUD segment geometry inside `origin` (`x = xray ? 90 : 17`, `y = xray ? 26 : 24`).
    static func compactBarRects(originX x: CGFloat, originY y: CGFloat) -> [Rect2D] {
        (0..<7).map { i in
            let top = y + CGFloat(13 - i * 5 + (i > 4 ? 1 : 0))
            return Rect2D(x + 3, top, 9, 3)
        }
    }

    static func expandedBarRects(in frame: Rect2D) -> [Rect2D] {
        let pitch = (frame.height - 44) / 7
        return (0..<7).map { i in
            Rect2D(x: frame.x + 5, y: frame.y + 22 + Float(6 - i) * pitch,
                   width: frame.width - 10, height: max(2, pitch - 3))
        }
    }

    static func drawCompact(_ out: inout PrimitiveEmitter, strain: SystemStrain, originX x: CGFloat, originY y: CGFloat) {
        let gauge: Ink = strain.tier == .cyberpsychosis ? .danger : strain.tier == .elevated ? .amber : .cyan
        let lit = litSegments(strain.score)
        let bars = compactBarRects(originX: x, originY: y)
        for i in 0..<7 {
            out.roundedRect(bars[i], fill: (i < lit ? gauge : Ink.track).rgba)
        }
        out.trace([CGPoint(x: x + 2, y: y - 15.5), CGPoint(x: x + 0.5, y: y - 15.5),
                   CGPoint(x: x + 0.5, y: y - 6.5), CGPoint(x: x + 2, y: y - 6.5)], gauge.rgba, 1)
    }

    /// `level` is the smoothed lit-segment level `0...7` while the gauge damps toward a new reading;
    /// `nil` draws the live `litSegments(strain.score)`. The numeric score label always shows the live value.
    static func drawExpanded(_ out: inout PrimitiveEmitter, frame f: Rect2D, strain: SystemStrain,
                             theme: Theme, options: DisplayOptions, animated: Bool, pinnedPhase: Double?,
                             level: Float? = nil, tagScramble: Float = 1) {
        let ink = strain.tier.ink.rgba
        let overdrive = strain.tier == .cyberpsychosis
        out.chamferRect(f, cut: 5, fill: Ink.surface.rgba, border: ink, borderWidth: Float(theme.boundary),
                        glow: overdrive && options.gutterEffects ? Float(FX.overdriveGlowRadius) : 0)
        out.label(SwiftalMainPanelView.scrambledTag(strain.tier.tag, progress: tagScramble),
                  Rect2D(x: f.x, y: f.y + 5, width: f.width, height: 14),
                  FontSpec(size: 8, weight: .bold, monospaced: true), ink)
        let bars = expandedBarRects(in: f)
        let lit = litSegments(strain.score)
        let smooth = level.map { max(0, min(7, $0)) }
        for i in 0..<7 {
            let color: Ink = i >= 5 ? .danger : i == 4 ? .yellow : .cyan
            if let smooth {
                // Damped fill: track, then the lit part rising from the segment's bottom edge.
                let amount = SwiftalSharedComponents.clamp01(smooth - Float(i))
                out.roundedRect(bars[i], fill: Ink.track.rgba,
                                border: i >= 5 ? Ink.danger.rgba : .clear, borderWidth: i >= 5 ? 1 : 0)
                if amount > 0.001 {
                    var part = bars[i]
                    part.y += part.height * (1 - amount)
                    part.height *= amount
                    out.roundedRect(part, fill: color.rgba,
                                    glow: amount > 0.5 && i >= 5 && options.gutterEffects ? 3 * amount : 0)
                }
                continue
            }
            let isLit = i < lit
            out.roundedRect(bars[i], fill: isLit ? color.rgba : Ink.track.rgba,
                            border: i >= 5 ? Ink.danger.rgba : .clear, borderWidth: i >= 5 ? 1 : 0,
                            glow: isLit && i >= 5 && options.gutterEffects ? 3 : 0)
        }
        if overdrive {
            let pitch = (f.height - 44) / 7
            let zone = CGRect(x: CGFloat(f.x + 5), y: CGFloat(f.y + 22),
                              width: CGFloat(f.width - 10), height: CGFloat(2 * pitch - 3))
            SwiftalMacSchematic.sparks(&out, zone, .critical, pinnedPhase ?? SparkGeometry.restingPhase,
                                       77, .identity, options: options, procedural: animated)
        }
        out.label(String(strain.score), Rect2D(x: f.x, y: f.maxY - 20, width: f.width, height: 16), .caption, ink)
    }

    /// Interpolates seamlessly between `drawCompact` (`t = 0`) and `drawExpanded` (`t = 1`).
    static func drawInterpolated(_ out: inout PrimitiveEmitter,
                                 compactOriginX ox: CGFloat, compactOriginY oy: CGFloat,
                                 compactBounds: Rect2D, expandedFrame f: Rect2D,
                                 strain: SystemStrain, theme: Theme, options: DisplayOptions,
                                 t: Float, startScale: Float = 1, bezel: Rect2D? = nil) {
        let ink = strain.tier.ink.rgba
        let cardAlpha = SwiftalSharedComponents.smoothstep(0.16, 0.74, t)
        // Slide LEFT across the cleared top highway first, then drop down the far-left rail (avoids the board).
        let tx = SwiftalSharedComponents.smoothstep(0.0, 0.50, t)
        let ty = SwiftalSharedComponents.smoothstep(0.24, 0.88, t)
        let sizeT = SwiftalSharedComponents.smoothstep(0.18, 0.86, t)
        let rawX = SwiftalSharedComponents.lerp(compactBounds.x, f.x, tx)
        let rawY = SwiftalSharedComponents.lerp(compactBounds.y, f.y, ty)
        let w = SwiftalSharedComponents.lerp(compactBounds.width, f.width, sizeT)
        let h = SwiftalSharedComponents.lerp(compactBounds.height, f.height, sizeT)
        var x = rawX, y = rawY
        if let bezel, bezel.width > w + 16, bezel.height > h + 16 {
            x = min(bezel.maxX - 8 - w, max(bezel.x + 8, x))
            y = min(bezel.maxY - 8 - h, max(bezel.y + 8, y))
        }
        let clampDX = x - rawX, clampDY = y - rawY
        let frame = Rect2D(x: x, y: y, width: w, height: h)
        if cardAlpha > 0.01 {
            out.chamferRect(frame, cut: 5, fill: Ink.surface.rgba.opacity(cardAlpha),
                            border: ink.opacity(cardAlpha), borderWidth: Float(theme.boundary))
        }
        // Keep the compact `[` bracket riding with `frame` instead of staying behind at `(ox, oy)`.
        let bracketAlpha = 1 - SwiftalSharedComponents.smoothstep(0, 0.28, t)
        let hudInk: Ink = strain.tier == .cyberpsychosis ? .danger : strain.tier == .elevated ? .amber : .cyan
        let s = CGFloat(SwiftalSharedComponents.lerp(startScale, 1, SwiftalSharedComponents.smoothstep(0, 0.35, t)))
        if bracketAlpha > 0.01 {
            let bx = CGFloat(frame.x)
            let by = CGFloat(frame.y) + 0.5 * s
            out.trace([CGPoint(x: bx + 2 * s, y: by), CGPoint(x: bx + 0.5 * s, y: by),
                       CGPoint(x: bx + 0.5 * s, y: by + 9 * s), CGPoint(x: bx + 2 * s, y: by + 9 * s)],
                      hudInk.rgba.opacity(bracketAlpha), 1)
        }
        let rawStartBars = compactBarRects(originX: ox, originY: oy)
        let startBars: [Rect2D]
        if abs(startScale - 1) > 0.001 {
            startBars = rawStartBars.map { r in
                Rect2D(x: Float(ox) + (r.x - Float(ox)) * startScale,
                       y: Float(oy) + (r.y - Float(oy)) * startScale,
                       width: r.width * startScale, height: r.height * startScale)
            }
        } else {
            startBars = rawStartBars
        }
        let endBars = expandedBarRects(in: f)
        let lit = litSegments(strain.score)
        for i in 0..<7 {
            let sBar = startBars[i], eBar = endBars[i]
            let bar = Rect2D(x: SwiftalSharedComponents.lerp(sBar.x, eBar.x, tx) + clampDX,
                             y: SwiftalSharedComponents.lerp(sBar.y, eBar.y, ty) + clampDY,
                             width: SwiftalSharedComponents.lerp(sBar.width, eBar.width, sizeT),
                             height: SwiftalSharedComponents.lerp(sBar.height, eBar.height, sizeT))
            let isLit = i < lit
            let expandedColor: Ink = i >= 5 ? .danger : i == 4 ? .yellow : .cyan
            let color = isLit ? SwiftalSharedComponents.lerpColor(hudInk.rgba, expandedColor.rgba, t) : Ink.track.rgba
            let dangerBorder = i >= 5 && cardAlpha > 0.05
            out.roundedRect(bar, fill: color,
                            border: dangerBorder ? Ink.danger.rgba.opacity(cardAlpha) : .clear,
                            borderWidth: dangerBorder ? cardAlpha : 0,
                            glow: isLit && i >= 5 && options.gutterEffects ? 3 * cardAlpha : 0)
        }
        let labelAlpha = SwiftalSharedComponents.smoothstep(0.38, 0.85, t)
        if labelAlpha > 0.01 {
            out.label(strain.tier.tag, Rect2D(x: frame.x, y: frame.y + 5, width: frame.width, height: 14),
                      FontSpec(size: 8, weight: .bold, monospaced: true), ink.opacity(labelAlpha))
            out.label(String(strain.score), Rect2D(x: frame.x, y: frame.maxY - 20, width: frame.width, height: 16),
                      .caption, ink.opacity(labelAlpha))
        }
    }
}

/// Unified metric readout cell shared by Overlay HUD (`expansion = 0`) and Main Panel slots (`expansion = 1`).
enum SwiftalMetricCell {
    static func drawCompact(_ out: inout PrimitiveEmitter, cell: StatusMetricCell,
                            left: CGFloat, centerY y: CGFloat, width w: CGFloat,
                            xray: Bool, cellCount: Int, showUpload: Bool) {
        let ink: Ink = cell.fault == .critical ? .danger : cell.fault == .warning ? .amber : .cyan
        let upload = cell.metric == .network && showUpload
        let value = cell.metric == .network && cell.available
            ? (upload ? "↑" + (cell.secondaryText ?? "") : "↓" + cell.valueText)
            : cell.available ? cell.compactPixelValue : "—"
        let segments = upload ? cell.secondarySegments : cell.segments
        out.label(cell.metric.tag + (cell.fault == .none ? "" : "!"), Rect2D(left, y - 18, w, 11),
                  FontSpec(family: "Orbitron-Bold", size: 9, tracking: 0.7), ink.rgba)
        let size: Float = xray && cellCount == 5 ? 12 : 14
        let fit = Float(w - 2) / (0.6 * Float(max(1, value.count)))
        out.label(value, Rect2D(left, y - 6, w, 19), FontSpec(family: "JetBrainsMono-Bold", size: min(size, fit)),
                  cell.fault == .none ? Ink.text.rgba : ink.rgba)
        let bar = min(xray ? 34 : 40, w - 2)
        let pitch = (bar + 2) / 5
        for i in 0..<5 {
            let slot = Rect2D(left + (w - bar) / 2 + CGFloat(i) * pitch, y + 14, pitch - 2, 3)
            out.roundedRect(slot, fill: (i < (segments ?? 0) ? ink : Ink.track).rgba)
        }
    }

    static func drawExpanded(_ out: inout PrimitiveEmitter, frame f: Rect2D, id: MetricID,
                             metric: MetricDisplay, label: (tag: String, name: String),
                             fault: ComponentFault, active: Bool, focused: Bool,
                             theme: Theme, options: DisplayOptions, detail: ColorRGBA, alpha: Float = 1,
                             fill fillOverride: Float? = nil) {
        let ink = id.ink(metric, fault).rgba.opacity(alpha)
        let inset: Float = f.width < 90 ? 4 : 7
        let x = f.x + inset, w = f.width - 2 * inset
        let border = (active && options.increaseContrast ? Ink.focus.rgba : id.ink(metric, fault).rgba)
        out.chamferRect(f, cut: Float(S.smallChamfer), fill: Ink.surface.rgba.opacity(alpha),
                        border: border.opacity(alpha * (active || fault != .none || options.increaseContrast ? 1 : 0.55)),
                        borderWidth: active ? 2 : Float(theme.boundary))
        if fault == .critical {
            kiroshiGhost(&out, frame: f, options: options, alpha: alpha)
        }
        if focused {
            out.chamferRect(Rect2D(x: f.x - 2, y: f.y - 2, width: f.width + 4, height: f.height + 4),
                            cut: 8, fill: .clear, border: Ink.focus.rgba.opacity(alpha), borderWidth: 2)
        }
        let symbol = !metric.available ? "⊟ " : fault == .critical ? "ϟ " : fault == .warning ? "⚠ " : ""
        let reading = symbol + (metric.compactReading ?? metric.reading)
        let tag = (active ? "▸" : "") + label.tag
        let tagWidth = CoreTextMeasurer.shared.measure(tag, font: .caption).width + 3
        out.text(tag, frame: Rect2D(x: x, y: f.y + 6, width: tagWidth, height: 15), font: .caption, color: ink)
        out.fitted(label.name, Rect2D(x: x + tagWidth, y: f.y + 6, width: w - tagWidth, height: 15),
                   FontSpec(size: f.width < 90 ? 9 : 10), detail.opacity(alpha), alignment: .trailing)
        out.fitted(reading, Rect2D(x: x, y: f.y + 22, width: w, height: 22),
                   FontSpec(family: "JetBrainsMono-Bold", size: id == .network || !metric.available ? 12 : 16,
                            monospaced: true), ink)
        let bar = Rect2D(x: x, y: f.maxY - 10, width: w, height: 3)
        out.roundedRect(bar, fill: Ink.track.rgba.opacity(alpha))
        if let fraction = metric.fraction {
            var filled = bar
            filled.width *= SwiftalSharedComponents.clamp01(fillOverride ?? Float(MotionMath.clamp(fraction)))
            if filled.width > 0 { out.roundedRect(filled, fill: ink) }
        } else if metric.available {
            for i in 0..<3 {
                out.roundedRect(Rect2D(x: x + Float(i * 7), y: bar.y, width: 5, height: 3), fill: ink)
            }
        }
    }

    static let kiroshiOffset = (dx: Float(2.5), dy: Float(-1.5))

    /// Tier 2 Kiroshi optics ghost: a magenta chamfer bracket offset `+2.5, -1.5 pt` behind an overloaded
    /// slot. Outline only, so the slot digits are never duplicated or sheared. Off under Increase Contrast,
    /// where the slot keeps its crisp 2 pt outline instead.
    static func kiroshiGhost(_ out: inout PrimitiveEmitter, frame f: Rect2D, options: DisplayOptions, alpha: Float = 1) {
        if options.increaseContrast {
            out.chamferRect(f, cut: Float(S.smallChamfer), fill: .clear,
                            border: Ink.danger.rgba.opacity(alpha), borderWidth: 2)
            return
        }
        let ghost = Rect2D(x: f.x + kiroshiOffset.dx, y: f.y + kiroshiOffset.dy, width: f.width, height: f.height)
        out.chamferRect(ghost, cut: Float(S.smallChamfer), fill: .clear,
                        border: Ink.magenta.rgba.opacity(0.35 * alpha), borderWidth: 1)
    }

    /// Interpolates seamlessly between `drawCompact` (`t = 0`) and `drawExpanded` (`t = 1`) along an explicit
    /// non-colliding `rect`, using smooth dual-alpha crossfades instead of hard alignment/font switches.
    static func drawInterpolated(_ out: inout PrimitiveEmitter,
                                 rect: Rect2D,
                                 compactWidth cw: CGFloat,
                                 xray: Bool, cellCount: Int, showUpload: Bool, hudCell: StatusMetricCell,
                                 expandedFrame target: Rect2D, id: MetricID, metric: MetricDisplay,
                                 label: (tag: String, name: String), fault: ComponentFault,
                                 active: Bool, theme: Theme, options: DisplayOptions, detail: ColorRGBA,
                                 t: Float, startScale: Float = 1) {
        let cardAlpha = SwiftalSharedComponents.smoothstep(0.18, 0.72, t)
        let hudInk: Ink = hudCell.fault == .critical ? .danger : hudCell.fault == .warning ? .amber : .cyan
        let panelInk = id.ink(metric, fault).rgba
        let ink = SwiftalSharedComponents.lerpColor(hudInk.rgba, panelInk, t)

        if cardAlpha > 0.01 {
            let border = (active && options.increaseContrast ? Ink.focus.rgba : panelInk)
            out.chamferRect(rect, cut: Float(S.smallChamfer),
                            fill: Ink.surface.rgba.opacity(cardAlpha),
                            border: border.opacity(cardAlpha * (active || fault != .none || options.increaseContrast ? 1 : 0.55)),
                            borderWidth: active ? 2 : Float(theme.boundary))
        }

        // Overlapping crossfade keeps digits legible across every mid-flight frame (no dim trough).
        let compactAlpha = 1 - SwiftalSharedComponents.smoothstep(0.30, 0.58, t)
        let expandedAlpha = SwiftalSharedComponents.smoothstep(0.22, 0.52, t)
        let s = SwiftalSharedComponents.lerp(startScale, 1, SwiftalSharedComponents.smoothstep(0, 0.35, t))

        // 1. Compact HUD layer (centered tag, readout, and 5-segment bar — pixel-exact at t = 0).
        if compactAlpha > 0.01 {
            let cy = rect.y + rect.height * (18.0 / 38.0)
            let tagBox = Rect2D(x: rect.x, y: cy - 18 * s, width: rect.width, height: 11 * s)
            out.text(hudCell.metric.tag + (hudCell.fault == .none ? "" : "!"), frame: tagBox,
                     font: FontSpec(family: "Orbitron-Bold", size: 9 * s, tracking: 0.7 * s),
                     color: hudInk.rgba.opacity(compactAlpha), alignment: .center)
            let upload = hudCell.metric == .network && showUpload
            let compactValue = hudCell.metric == .network && hudCell.available
                ? (upload ? "↑" + (hudCell.secondaryText ?? "") : "↓" + hudCell.valueText)
                : hudCell.available ? hudCell.compactPixelValue : "—"
            let compactFontSize: Float = (xray && cellCount == 5 ? 12 : 14) * s
            let compactFit = Float(cw - 2) / (0.6 * Float(max(1, compactValue.count)))
            let valueSize = min(compactFontSize, compactFit)
            let valueBox = Rect2D(x: rect.x, y: cy - 6 * s, width: rect.width, height: 19 * s)
            let compactColor = (hudCell.fault == .none ? Ink.text.rgba : hudInk.rgba).opacity(compactAlpha)
            out.fitted(compactValue, valueBox,
                       FontSpec(family: "JetBrainsMono-Bold", size: valueSize, monospaced: true),
                       compactColor, alignment: .center)
            let barW = min((xray ? 34 : 40) * s, rect.width - 2)
            let barBox = Rect2D(x: rect.x + (rect.width - barW) * 0.5, y: cy + 14 * s, width: barW, height: 3 * s)
            let segments = upload ? hudCell.secondarySegments : hudCell.segments
            let pitch = (barBox.width + 2 * s) / 5
            for i in 0..<5 {
                let seg = Rect2D(x: barBox.x + Float(i) * pitch, y: barBox.y,
                                 width: max(1, pitch - 2 * s), height: barBox.height)
                out.roundedRect(seg, fill: (i < (segments ?? 0) ? hudInk.rgba : Ink.track.rgba).opacity(compactAlpha))
            }
        }

        // 2. Expanded Panel slot layer (leading tag, localized name, readout, continuous heat bar — pixel-exact at t = 1).
        if expandedAlpha > 0.01 {
            let endInset: Float = target.width < 90 ? 4 : 7
            let w = max(12, rect.width - 2 * endInset)
            let symbol = !metric.available ? "⊟ " : fault == .critical ? "ϟ " : fault == .warning ? "⚠ " : ""
            let expandedTag = (active ? "▸" : "") + label.tag
            let expandedTagWidth = CoreTextMeasurer.shared.measure(expandedTag, font: .caption).width + 3
            let tagEndBox = Rect2D(x: rect.x + endInset, y: rect.y + 6, width: min(w, expandedTagWidth), height: 15)
            out.text(expandedTag, frame: tagEndBox, font: .caption, color: ink.opacity(expandedAlpha), alignment: .leading)
            if w > expandedTagWidth + 10 {
                out.fitted(label.name,
                           Rect2D(x: rect.x + endInset + expandedTagWidth, y: rect.y + 6,
                                  width: max(8, w - expandedTagWidth), height: 15),
                           FontSpec(size: rect.width < 90 ? 9 : 10), detail.opacity(expandedAlpha), alignment: .trailing)
            }
            let expandedValue = symbol + (metric.compactReading ?? metric.reading)
            let endSize: Float = id == .network || !metric.available ? 12 : 16
            let valueBox = Rect2D(x: rect.x + endInset, y: rect.y + 22, width: w, height: 22)
            out.fitted(expandedValue, valueBox,
                       FontSpec(family: "JetBrainsMono-Bold", size: endSize, monospaced: true),
                       panelInk.opacity(expandedAlpha), alignment: .leading)
            let barBox = Rect2D(x: rect.x + endInset, y: max(valueBox.maxY + 2, rect.maxY - 10), width: w, height: 3)
            out.roundedRect(barBox, fill: Ink.track.rgba.opacity(expandedAlpha))
            if let fraction = metric.fraction {
                var filled = barBox
                filled.width *= Float(MotionMath.clamp(fraction))
                if filled.width > 0 { out.roundedRect(filled, fill: panelInk.opacity(expandedAlpha)) }
            } else if metric.available {
                for i in 0..<3 {
                    out.roundedRect(Rect2D(x: barBox.x + Float(i * 7), y: barBox.y, width: 5, height: 3),
                                    fill: panelInk.opacity(expandedAlpha))
                }
            }
        }
    }
}

// MARK: - Concept B Ripperdoc Bay Shared Implant Primitives & Responsive Stage Layout

extension ImplantSlotID {
    var ink: Theme.Ink {
        switch self {
        case .dock: return .magenta
        case .optics: return .cyan
        case .audio: return .blue
        case .storage: return .yellow
        case .link, .uplink: return .green
        }
    }

    var tag: String {
        switch self {
        case .dock: return "TB5 DOCK"
        case .optics: return "OPTICS"
        case .audio: return "AUDIO"
        case .storage: return "STORAGE"
        case .link: return "LINK"
        case .uplink: return "UPLINK"
        }
    }

    var localizedName: String {
        L10n.text("implant." + rawValue)
    }

    /// The internal metric slot whose card container this implant reuses in Concept B (0 pt layout shift).
    /// Layout only: an implant and the metric sharing its container are unrelated (a dock is not a CPU), so no
    /// causal jump, culprit or inspector line may ever be derived from this mapping.
    var slotContainer: MetricID {
        switch self {
        case .dock: return .cpu
        case .optics: return .gpu
        case .audio: return .network
        case .storage: return .memory
        case .link: return .disk
        case .uplink: return .battery
        }
    }

    /// Compatibility alias of `slotContainer` (layout container, not a semantic pairing).
    var pairedMetric: MetricID { slotContainer }

    /// The implant whose card shares `id`'s slot container (layout only, see `slotContainer`).
    static func forMetric(_ id: MetricID) -> ImplantSlotID {
        switch id {
        case .cpu: return .dock
        case .gpu: return .optics
        case .network: return .audio
        case .memory: return .storage
        case .disk: return .link
        case .battery: return .uplink
        }
    }
}

/// Shared Ripperdoc Bay implant slot renderer occupying the exact 60pt chamfered slot container as `SwiftalMetricCell`.
enum SwiftalImplantCell {
    static func drawExpanded(_ out: inout PrimitiveEmitter, frame f: Rect2D, summary: ImplantSlotSummary,
                             active: Bool, focused: Bool, theme: Theme, options: DisplayOptions,
                             detail: ColorRGBA, alpha: Float = 1) {
        guard alpha > 0.01 else { return }
        let slot = summary.slot
        let baseInk = summary.connected ? slot.ink : .muted
        let ink = baseInk.rgba.opacity(alpha)
        let inset: Float = f.width < 90 ? 4 : 7
        let x = f.x + inset, w = f.width - 2 * inset
        let borderColor = (active && options.increaseContrast ? Ink.focus.rgba : baseInk.rgba)
        let borderOpacity = active || options.increaseContrast ? 1.0 : (summary.connected ? 0.62 : 0.35)
        out.chamferRect(f, cut: Float(S.smallChamfer), fill: Ink.surface.rgba.opacity(alpha),
                        border: borderColor.opacity(alpha * Float(borderOpacity)),
                        borderWidth: active ? 2 : Float(theme.boundary))
        if focused {
            out.chamferRect(Rect2D(x: f.x - 2, y: f.y - 2, width: f.width + 4, height: f.height + 4),
                            cut: 8, fill: .clear, border: Ink.focus.rgba.opacity(alpha), borderWidth: 2)
        }
        let badge = summary.badge ?? L10n.text("implant.vacantBadge")
        let badgeFont = FontSpec(size: f.width < 90 ? 7.5 : 8.5, monospaced: true)
        let badgeW = min(w * 0.40, CoreTextMeasurer.shared.measure(badge, font: badgeFont).width + 1)
        let tag = (active ? "▸" : "") + slot.tag
        let tagAvail = max(12, w - badgeW - 2)
        var tagFont = FontSpec(family: "Orbitron-Bold", size: f.width < 90 ? 7.5 : 8.5)
        let tagMeasured = CoreTextMeasurer.shared.measure(tag, font: tagFont).width
        if tagMeasured > tagAvail {
            tagFont.size = max(6.2, tagFont.size * tagAvail / tagMeasured)
        }
        out.emit(TextRun(text: tag, frame: Rect2D(x: x, y: f.y + 6, width: tagAvail, height: 14),
                         font: tagFont, color: ink, alignment: .leading, lineLimit: 1))
        out.fitted(badge, Rect2D(x: x + w - badgeW, y: f.y + 6, width: badgeW, height: 14),
                   badgeFont, detail.opacity(alpha), alignment: .trailing)

        let title = summary.connected ? (summary.primaryName ?? slot.localizedName) : L10n.text("implant.vacant")
        let titleColor = (summary.connected ? Ink.text.rgba : detail).opacity(alpha)
        out.fitted(title, Rect2D(x: x, y: f.y + 23, width: w, height: 20),
                   FontSpec(family: "JetBrainsMono-Bold", size: f.width < 90 ? 10 : 11, monospaced: true), titleColor)

        let bar = Rect2D(x: x, y: f.maxY - 10, width: w, height: 3)
        out.roundedRect(bar, fill: Ink.track.rgba.opacity(alpha))
        if summary.connected {
            var filled = bar
            filled.width *= Float(MotionMath.clamp(summary.fillFraction))
            if filled.width > 0 { out.roundedRect(filled, fill: ink) }
        }
    }

    /// Seamlessly crossfades ONE shared 60pt slot container between `SwiftalMetricCell` (`blend = 0`)
    /// and `SwiftalImplantCell` (`blend = 1`) with zero layout shift.
    static func drawBlended(_ out: inout PrimitiveEmitter, frame f: Rect2D,
                            id: MetricID, metric: MetricDisplay, label: (tag: String, name: String),
                            fault: ComponentFault, metricActive: Bool,
                            implant: ImplantSlotSummary, implantActive: Bool,
                            focused: Bool, theme: Theme, options: DisplayOptions,
                            detail: ColorRGBA, blend: Float, fill: Float? = nil) {
        let t = SwiftalSharedComponents.clamp01(blend)
        if t <= 0.001 {
            SwiftalMetricCell.drawExpanded(&out, frame: f, id: id, metric: metric, label: label,
                                           fault: fault, active: metricActive, focused: focused,
                                           theme: theme, options: options, detail: detail, fill: fill)
            return
        }
        if t >= 0.999 {
            drawExpanded(&out, frame: f, summary: implant, active: implantActive, focused: focused,
                         theme: theme, options: options, detail: detail)
            return
        }
        let intAlpha = 1 - SwiftalSharedComponents.smoothstep(0.08, 0.72, t)
        let impAlpha = SwiftalSharedComponents.smoothstep(0.28, 0.92, t)
        let intBorder = id.ink(metric, fault).rgba
        let impBorder = (implant.connected ? implant.slot.ink : .muted).rgba
        let border = SwiftalSharedComponents.lerpColor(intBorder, impBorder, t)
        let active = t < 0.5 ? metricActive : implantActive
        out.chamferRect(f, cut: Float(S.smallChamfer), fill: Ink.surface.rgba,
                        border: border.opacity(active || options.increaseContrast ? 1 : 0.58),
                        borderWidth: active ? 2 : Float(theme.boundary))
        if intAlpha > 0.01 {
            SwiftalMetricCell.drawExpanded(&out, frame: f, id: id, metric: metric, label: label,
                                           fault: fault, active: metricActive, focused: false,
                                           theme: theme, options: options, detail: detail, alpha: intAlpha, fill: fill)
        }
        if impAlpha > 0.01 {
            drawExpanded(&out, frame: f, summary: implant, active: implantActive, focused: false,
                         theme: theme, options: options, detail: detail, alpha: impAlpha)
        }
    }
}

/// Unified responsive stage geometry across S0 Minimal, S1 X-Ray HUD, S2 Internal Panel, and S3 Implants Bay.
enum CydeckStage: Int, Equatable, Sendable, CaseIterable {
    case minimal = 0
    case xray = 1
    case panelInternal = 2
    case panelImplants = 3
}

struct CydeckStageLayout: Equatable, Sendable {
    let stage: CydeckStage
    let contentWidth: Float
    let gaugeWidth: Float
    let slotColumnWidth: Float
    let centerWidth: Float
    let stageHeight: Float
    let slotRects: [MetricID: Rect2D]
    let schematicRect: Rect2D
    let gaugeRect: Rect2D

    static func resolve(stage: CydeckStage, width: CGFloat) -> CydeckStageLayout {
        let contentW = max(240, width)
        let cols = MacAnatomyLayout.columns(for: contentW)
        let gaugeW = Float(cols.gauge)
        let colW = Float(cols.column)
        let gap = Float(MacAnatomyLayout.gaugeGap)
        let centerW = max(56, Float(contentW) - gaugeW - gap - 2 * colW)
        let stageH = Float(MacAnatomyLayout.stageHeight)
        let slotH = Float(MacAnatomyLayout.slotHeight)
        let slotGap = Float(MacAnatomyLayout.gap)
        let leftX = gaugeW + gap
        let centerX = leftX + colW
        let rightX = centerX + centerW

        var rects: [MetricID: Rect2D] = [:]
        for (idx, id) in MetricID.left.enumerated() {
            rects[id] = Rect2D(x: leftX, y: Float(idx) * (slotH + slotGap), width: colW, height: slotH)
        }
        for (idx, id) in MetricID.right.enumerated() {
            rects[id] = Rect2D(x: rightX, y: Float(idx) * (slotH + slotGap), width: colW, height: slotH)
        }
        return CydeckStageLayout(
            stage: stage,
            contentWidth: Float(contentW),
            gaugeWidth: gaugeW,
            slotColumnWidth: colW,
            centerWidth: centerW,
            stageHeight: stageH,
            slotRects: rects,
            schematicRect: Rect2D(x: centerX, y: 0, width: centerW, height: stageH),
            gaugeRect: Rect2D(x: 0, y: 0, width: gaugeW, height: stageH)
        )
    }
}

/// The one bezel of the single deck view: fill, rim, corner radius and four interior corner L-brackets. The deck
/// interpolates `hud(...)` (`expansion = 0`) into `panel(...)` (`expansion = 1`), so both ends land on exactly the
/// resting bezel of the compact HUD and of the Main Panel.
enum SwiftalBezelFrame {
    struct Style: Equatable, Sendable {
        var rect: Rect2D
        var cornerRadius: Float
        var fill: ColorRGBA
        var rim: ColorRGBA
        var borderWidth: Float
        var bracketInset: Float
        var bracketArm: Float
        var bracketWidth: Float
        /// Swiftal `.glassPanel` diagonal specular highlight intensity (`0` under Increase Contrast / Reduce Transparency).
        var specular: Float = 0
        /// Swiftal `.glassPanel` tint opacity multiplier (`param1`, `0...1`).
        var fillOpacity: Float = 1
        /// Swiftal 0.9.0 Liquid Glass backdrop blur radius in points (`param2`, `0` when disabled).
        var blurRadius: Float = 0
        /// Swiftal 0.9.0 Liquid Glass edge refraction displacement in points (`param3`, `0` when disabled).
        var refraction: Float = 0
    }

    static let hudBracket = (inset: Float(7.5), arm: Float(5))
    static let panelBracket = (inset: Float(9), arm: Float(7))
    static let criticalRim = ColorRGBA(r: 1, g: 0.19, b: 0.32)

    /// Fault / strain-reactive rim shared by both surfaces.
    static func rimColor(worstFault: ComponentFault, agentActive: Bool = false, options: DisplayOptions) -> ColorRGBA {
        rimColor(load: DeckLoad(score: 0, worst: worstFault), agentActive: agentActive, options: options)
    }

    /// Semantic load rim: calm cyan (35 %), amber when elevated, crimson `#FF3052` from overload up. Increase
    /// Contrast and Reduce Transparency keep the crisp focus rim.
    static func rimColor(load: DeckLoad, agentActive: Bool = false, options: DisplayOptions) -> ColorRGBA {
        if options.increaseContrast || !options.gutterEffects { return Ink.focus.rgba }
        return load == .normal ? Ink.cyan.rgba.opacity(agentActive ? 1 : 0.35) : load.ink
    }

    /// Resting compact HUD bezel (`expansion = 0`, Swiftal 0.9.0 Liquid Glass with backdrop blur, refraction & pointer glint).
    static func hud(rect: Rect2D, presentation p: OverlayPresentation, theme: Theme) -> Style {
        let options = theme.options
        let glass = options.gutterEffects && !options.increaseContrast
        return Style(rect: rect, cornerRadius: Float(p.style.cornerRadius),
                     fill: options.gutterEffects ? p.tint.rgba : Ink.ground.rgba,
                     rim: rimColor(load: DeckLoad(p.strain), agentActive: p.agentActive, options: options),
                     borderWidth: Float(theme.boundary), bracketInset: hudBracket.inset,
                     bracketArm: hudBracket.arm, bracketWidth: 1,
                     specular: glass ? 0.88 : 0,
                     fillOpacity: options.gutterEffects ? 0.90 : 1,
                     blurRadius: glass ? 8 : 0,
                     refraction: glass ? 5 : 0)
    }

    /// Resting Main Panel bezel (`expansion = 1`, Swiftal 0.9.0 obsidian Liquid Glass surface).
    static func panel(rect: Rect2D, strain: SystemStrain, theme: Theme, alerts: ComponentFault = .none) -> Style {
        let options = theme.options
        let glass = options.gutterEffects && !options.increaseContrast
        return Style(rect: rect, cornerRadius: Float(CydeckDeckPanel.cornerRadius), fill: Ink.ground.rgba,
                     rim: rimColor(load: DeckLoad(strain, alerts: alerts), options: options),
                     borderWidth: Float(theme.boundary), bracketInset: panelBracket.inset, bracketArm: panelBracket.arm,
                     bracketWidth: 1,
                     specular: glass ? 0.34 : 0,
                     fillOpacity: options.gutterEffects ? 0.96 : 1,
                     blurRadius: glass ? 6 : 0,
                     refraction: glass ? 3 : 0)
    }

    static func interpolated(_ a: Style, _ b: Style, _ t: Float) -> Style {
        let t = SwiftalSharedComponents.clamp01(t)
        let l = SwiftalSharedComponents.lerp
        return Style(rect: SwiftalSharedComponents.lerpRect(a.rect, b.rect, t),
                     cornerRadius: l(a.cornerRadius, b.cornerRadius, t),
                     fill: SwiftalSharedComponents.lerpColor(a.fill, b.fill, t),
                     rim: SwiftalSharedComponents.lerpColor(a.rim, b.rim, t),
                     borderWidth: l(a.borderWidth, b.borderWidth, t), bracketInset: l(a.bracketInset, b.bracketInset, t),
                     bracketArm: l(a.bracketArm, b.bracketArm, t), bracketWidth: l(a.bracketWidth, b.bracketWidth, t),
                     specular: l(a.specular, b.specular, t), fillOpacity: l(a.fillOpacity, b.fillOpacity, t),
                     blurRadius: l(a.blurRadius, b.blurRadius, t), refraction: l(a.refraction, b.refraction, t))
    }

    /// Swiftal 0.9.0 Liquid Glass fill + backdrop blur + edge refraction + pointer specular highlight.
    static func drawFill(_ out: inout PrimitiveEmitter, _ style: Style) {
        out.emit(RenderPrimitive(frame: style.rect, kind: .glassPanel, fill: style.fill,
                                 cornerRadius: style.cornerRadius,
                                 param0: style.specular, param1: style.fillOpacity,
                                 param2: style.blurRadius, param3: style.refraction))
    }

    /// Flat veil drawn above fading panel chrome during a flight (no duplicate specular highlight).
    static func drawVeil(_ out: inout PrimitiveEmitter, _ style: Style, opacity: Float) {
        out.emit(RenderPrimitive(frame: style.rect, kind: .roundedRect, fill: style.fill.opacity(opacity),
                                 cornerRadius: style.cornerRadius))
    }

    /// Rim and the four interior corner L-brackets.
    static func drawRim(_ out: inout PrimitiveEmitter, _ style: Style) {
        let r = style.rect
        out.emit(RenderPrimitive(frame: r, kind: .roundedRect, fill: .clear, borderColor: style.rim,
                                 borderWidth: style.borderWidth, cornerRadius: style.cornerRadius))
        drawBrackets(&out, style)
    }

    static func drawBrackets(_ out: inout PrimitiveEmitter, _ style: Style) {
        let r = style.rect, i = style.bracketInset, arm = style.bracketArm
        for dx: Float in [-1, 1] {
            for dy: Float in [-1, 1] {
                let x = dx > 0 ? r.x + i : r.maxX - i
                let y = dy > 0 ? r.y + i : r.maxY - i
                out.trace([CGPoint(x: CGFloat(x + dx * arm), y: CGFloat(y)), CGPoint(x: CGFloat(x), y: CGFloat(y)),
                           CGPoint(x: CGFloat(x), y: CGFloat(y + dy * arm))], style.rim, style.bracketWidth)
            }
        }
    }

    /// Multi-device cascade on the outer bezel: `.ember` sparks anchored to the four corner L-brackets from a dual
    /// cascade up, and forked `.arc` crackle along the top rim from systemic overload up. GPU-only, additive, outside
    /// every text frame; nothing at all under Reduce Motion, Increase Contrast or a sealed ICE (`vfx.kinetic`).
    static func drawOverload(_ out: inout PrimitiveEmitter, _ style: Style, vfx: OverloadVFX, pinnedPhase: Double? = nil) {
        // Pinned snapshots freeze every bolt and ember at the pinned phase.
        func live(_ speed: Float) -> Float { pinnedPhase == nil ? speed : 0 }
        let phase = Float(pinnedPhase ?? 0)
        let r = style.rect, inset = style.bracketInset
        if vfx.cornerEmbers > 0 {
            let half = min(14, r.height * 0.28)
            let corners = [(r.x + inset, r.y + inset), (r.maxX - inset, r.y + inset),
                           (r.x + inset, r.maxY - inset), (r.maxX - inset, r.maxY - inset)]
            for (index, corner) in corners.prefix(vfx.cornerEmbers).enumerated() {
                out.effect(GPUEffectDescriptor(kind: .ember, parameters: SIMD4(1.5, 1.5, 0, 0),
                                               speed: live(1.6 + 0.1 * Float(vfx.stage)), phase: phase,
                                               seed: UInt32(211 + index)),
                           in: Rect2D(x: corner.0 - half, y: corner.1 - half, width: half * 2, height: half * 2),
                           color: criticalRim, secondary: Ink.fury.rgba, glow: 2.2 * vfx.gain,
                           intensity: vfx.intensity(1.1), staticUnderReduceMotion: false)
            }
        }
        guard vfx.rimArcs > 0 else { return }
        let span = min(96, r.width * 0.24)
        let y = r.y + 1.5
        let starts = [r.x + inset + style.bracketArm + 4, r.maxX - inset - style.bracketArm - 4 - span,
                      r.x + (r.width - span) / 2]
        for (index, start) in starts.prefix(vfx.rimArcs).enumerated() {
            let frame = Rect2D(x: start - 8, y: y - 6, width: span + 16, height: 12)
            out.effect(GPUEffectDescriptor(kind: .arc, parameters: SIMD4(-span / 2, -0.5, span / 2, 0.5),
                                           speed: live(2.2), phase: phase, seed: UInt32(307 + index)),
                       in: frame, color: Ink.cyan.rgba, secondary: Ink.fury.rgba, glow: 2.4 * vfx.gain,
                       intensity: vfx.intensity(1.3), staticUnderReduceMotion: false)
        }
    }

    /// Pure Swiftal `.glassPanel` fill, rim, and corner L-brackets in one call (matches panel & morph 1:1).
    static func draw(_ out: inout PrimitiveEmitter, _ style: Style) {
        drawFill(&out, style)
        drawRim(&out, style)
    }
}
