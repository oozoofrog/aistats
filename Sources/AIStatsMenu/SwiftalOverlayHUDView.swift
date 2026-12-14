import Foundation
import StatsCore
import Swiftal

extension CRTFrame {
    var envelope: CRTEnvelope {
        let lit = beamOpacity > 0 || dotOpacity > 0 || scanlineOpacity > 0 || flashOpacity > 0
        return CRTEnvelope(scaleX: Float(scaleX), scaleY: Float(scaleY), alpha: Float(contentOpacity),
                           phosphor: lit ? CRTPhosphor(beamWidthFraction: Float(beamWidthFraction),
                               beamHeight: Float(beamHeight), beamOpacity: Float(beamOpacity),
                               dotOpacity: Float(dotOpacity), scanlineOpacity: Float(scanlineOpacity),
                               bloomOpacity: Float(flashOpacity)) : nil)
    }
}

struct SwiftalOverlayState: Equatable, Sendable {
    let presentation: OverlayPresentation
    let theme: Theme
    let unlocked: Bool
    var hovered = false
    var availableWidth: CGFloat?
    var fanRotors: [GPURotor] = []
    var sparkPhaseOverride: Double? = nil

    var proceduralSparks: Bool {
        presentation.sparkPhase != nil && sparkPhaseOverride == nil && !theme.options.reduceMotion
    }

    var viewport: Size2D {
        let size = presentation.estimatedSize(unlocked: unlocked)
        return Size2D(width: Float(availableWidth ?? size.width), height: Float(size.height))
    }
}

struct SwiftalOpenPanelButton: SwiftalView {
    let title: String
    let onOpenPanel: @Sendable () -> Void

    static let side: CGFloat = 22
    static let inset: CGFloat = 5

    static func screenRect(in frame: CGRect) -> CGRect {
        CGRect(x: frame.maxX - inset - side, y: frame.maxY - inset - side, width: side, height: side)
    }

    var body: some SwiftalView {
        Button(action: onOpenPanel) {
            Text("↗").font(FontSpec(size: 16, weight: .bold))
                .foregroundColor(Ink.focus.rgba)
                .frame(width: Float(Self.side), height: Float(Self.side))
                .background(Ink.ground.rgba)
                .chamfer(5, border: Ink.cyan.rgba, borderWidth: 1.5)
        }
        .cursor(.pointingHand)
        .accessibility(identifier: "aistats.overlay.openPanel", label: title, role: .button)
    }
}

struct SwiftalOverlayHUDView: SwiftalView {
    let state: SwiftalOverlayState
    let onLock: @Sendable () -> Void
    let onOpenPanel: @Sendable () -> Void

    init(state: SwiftalOverlayState, onLock: @escaping @Sendable () -> Void = {}) {
        self.init(state: state, onLock: onLock, onOpenPanel: {})
    }

    init(state: SwiftalOverlayState, onLock: @escaping @Sendable () -> Void,
         onOpenPanel: @escaping @Sendable () -> Void) {
        self.state = state
        self.onLock = onLock
        self.onOpenPanel = onOpenPanel
    }

    private var p: OverlayPresentation { state.presentation }
    private var xray: Bool { p.style == .xray }
    private var options: DisplayOptions { state.theme.options }
    private var width: CGFloat { CGFloat(state.viewport.width) }
    private var height: CGFloat { CGFloat(state.viewport.height) }
    private var footerY: CGFloat { xray ? 63 : 24 }
    private var right: CGFloat { width - (xray ? 12 : 17) }
    private var badgeWidth: CGFloat { p.showsAgentBadge ? p.badgeWidth - (xray ? 10 : 0) : 0 }
    private var controls: CGFloat { state.unlocked ? (xray ? 58 : 66) : 0 }
    private var rim: ColorRGBA {
        if options.increaseContrast { return Ink.focus.rgba }
        if state.unlocked { return Ink.yellow.rgba }
        if !options.gutterEffects { return Ink.focus.rgba }
        switch p.worstFault {
        case .critical: return ColorRGBA(r: 1, g: 0.19, b: 0.32)
        case .warning: return Ink.amber.rgba
        case .none: return Ink.cyan.rgba.opacity(p.agentActive ? 1 : 0.35)
        }
    }

    var body: some SwiftalView {
        let telemetry = xray ? p.telemetry : ""
        let available = right - 90 - controls - badgeWidth
        let pillWidth = telemetry.isEmpty ? 0 : min(available, CGFloat(telemetry.count * 6 + 12))
        let footerRight = xray ? (90 + right + pillWidth + controls + badgeWidth) / 2 : right
        ZStack(alignment: .topLeading) {
            Canvas(size: state.viewport) { _, out in
                backdrop(&out)
                if xray {
                    SwiftalMacSchematic(layout: MacAnatomyLayout(p.formFactor), readings: p.cutaway,
                                        selection: nil, options: options,
                                        phase: state.sparkPhaseOverride ?? p.sparkPhase,
                                        fanRotors: state.fanRotors, proceduralSparks: state.proceduralSparks)
                        .draw(&out, size: CGSize(width: 172, height: 156), miniature: true)
                }
                metrics(&out)
                footer(&out, telemetry: telemetry, width: pillWidth, end: footerRight)
            }
            if state.unlocked {
                Button(action: onLock) {
                    Text(p.lockTitle).font(FontSpec(size: 11, weight: .bold))
                        .foregroundColor(Ink.yellow.rgba)
                        .frame(width: 40, height: 26)
                        .background(Ink.yellow.rgba.opacity(0.12), cornerRadius: 13)
                        .border(Ink.yellow.rgba, cornerRadius: 13)
                }
                .padding(EdgeInsets(top: Float(footerY - 13), leading: Float(footerRight - 40)))
            } else if state.hovered {
                let inset = SwiftalOpenPanelButton.inset
                SwiftalOpenPanelButton(title: p.openPanelTitle, onOpenPanel: onOpenPanel)
                    .padding(EdgeInsets(top: Float(inset), leading: Float(width - inset - SwiftalOpenPanelButton.side)))
            }
        }
        .clipped()
    }

    private func backdrop(_ out: inout PrimitiveEmitter) {
        let radius = Float(p.style.cornerRadius)
        let fill = options.gutterEffects ? p.tint.rgba.opacity(0.76) : Ink.ground.rgba
        out.emit(RenderPrimitive(frame: out.bounds, kind: .roundedRect, fill: fill,
                                 borderColor: rim, borderWidth: Float(state.theme.boundary),
                                 cornerRadius: radius))
        for dx: CGFloat in [-1, 1] {
            for dy: CGFloat in [-1, 1] {
                let x = dx > 0 ? 7.5 : width - 7.5
                let y = dy > 0 ? 7.5 : height - 7.5
                out.trace([CGPoint(x: x + dx * 5, y: y), CGPoint(x: x, y: y), CGPoint(x: x, y: y + dy * 5)], rim, 1)
            }
        }
        if (!xray || p.strain.faults.isEmpty), let phase = state.sparkPhaseOverride ?? p.sparkPhase {
            SwiftalMacSchematic.sparks(&out, CGRect(x: 0, y: 0, width: 52, height: 3), max(.warning, p.worstFault), phase, 7,
                   CGAffineTransform(translationX: width / 2 - 26, y: 2).scaledBy(x: 1, y: 0.45), options: options, procedural: state.proceduralSparks)
        }
    }

    private func metrics(_ out: inout PrimitiveEmitter) {
        let x: CGFloat = xray ? 90 : 17
        let y: CGFloat = xray ? 26 : 24
        let strain = p.strain
        let gauge: Ink = strain.tier == .cyberpsychosis ? .danger : strain.tier == .elevated ? .amber : .cyan
        let n = strain.score >= 80 ? (strain.score >= 90 ? 7 : 6) : (strain.score * 5 + 79) / 80
        for i in 0..<7 {
            let top = y + CGFloat(13 - i * 5 + (i > 4 ? 1 : 0))
            out.roundedRect(Rect2D(x + 3, top, 9, 3), fill: (i < n ? gauge : Ink.track).rgba)
        }
        out.trace([CGPoint(x: x + 2, y: y - 15.5), CGPoint(x: x + 0.5, y: y - 15.5),
                   CGPoint(x: x + 0.5, y: y - 6.5), CGPoint(x: x + 2, y: y - 6.5)], gauge.rgba, 1)
        let start = x + (xray ? 16 : 22)
        if p.cells.isEmpty {
            out.label("AISTATS  ···", Rect2D(start, y - 8, right - controls - badgeWidth - start, 16),
                      FontSpec(family: "Orbitron-Bold", size: 11), Ink.cyan.rgba)
            return
        }
        let reserved = xray ? 0 : controls + badgeWidth
        let w = (right - reserved - start) / CGFloat(p.cells.count)
        for (index, cell) in p.cells.enumerated() {
            let left = start + CGFloat(index) * w
            let ink: Ink = cell.fault == .critical ? .danger : cell.fault == .warning ? .amber : .cyan
            let upload = cell.metric == .network && p.showUpload
            let value = cell.metric == .network && cell.available
                ? (upload ? "↑" + (cell.secondaryText ?? "") : "↓" + cell.valueText)
                : cell.available ? cell.compactPixelValue : "—"
            let segments = upload ? cell.secondarySegments : cell.segments
            out.label(cell.metric.tag + (cell.fault == .none ? "" : "!"), Rect2D(left, y - 18, w, 11),
                      FontSpec(family: "Orbitron-Bold", size: 9, tracking: 0.7), ink.rgba)
            let size: Float = xray && p.cells.count == 5 ? 12 : 14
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
    }

    private func footer(_ out: inout PrimitiveEmitter, telemetry: String, width w: CGFloat, end footerRight: CGFloat) {
        let y = footerY
        let end = footerRight - controls
        if w > 0 {
            let pill = Rect2D(end - badgeWidth - w, y - 10, w, 20)
            let heat = p.cutaway.thermalHeat
            let pillBorder: ColorRGBA
            let pillGlow: Float
            if heat > 0.25 && !options.increaseContrast {
                let heatRGB = CutawayReadings.thermalColor(for: heat)
                pillBorder = Ink.muted.rgb.toward(heatRGB, by: heat).rgba.opacity(Float(0.45 + heat * 0.45))
                pillGlow = options.gutterEffects ? Float(heat * 3.5) : 0
            } else {
                pillBorder = Ink.muted.rgba.opacity(0.35)
                pillGlow = 0
            }
            out.roundedRect(pill, fill: Ink.ground.rgba.opacity(0.58), cornerRadius: 10,
                            border: pillBorder, borderWidth: 1, glow: pillGlow)
            let size = min(10, Float(w - 12) / (0.6 * Float(telemetry.count)))
            out.label(telemetry, pill, FontSpec(family: "JetBrainsMono-Bold", size: size), Ink.text.rgba)
        }
        if p.showsAgentBadge {
            let color = Ink.cyan.rgba.opacity(p.agentActive || options.increaseContrast ? 1 : 0.7)
            if !xray { out.roundedRect(Rect2D(end - badgeWidth + 4, y - 12, 1, 24), fill: color.opacity(0.45)) }
            let digits = CGFloat(String(p.agentCount).count * 9)
            let x = end - digits - 11
            out.trace([CGPoint(x: x, y: y - 6), CGPoint(x: x + 6, y: y), CGPoint(x: x, y: y + 6),
                       CGPoint(x: x - 6, y: y), CGPoint(x: x, y: y - 6)], color, 1.5, glow: p.agentActive ? 3 : 0)
            out.label(String(p.agentCount), Rect2D(end - digits, y - 10, digits, 20),
                      FontSpec(family: "JetBrainsMono-Bold", size: 14), color)
        }
        if state.unlocked {
            for i in 0..<6 {
                out.circle(Rect2D(footerRight - 54 + CGFloat(i % 2) * 4, y - 5 + CGFloat(i / 2) * 4, 2, 2),
                           fill: Ink.yellow.rgba)
            }
        }
    }
}
