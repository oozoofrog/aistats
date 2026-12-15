import Foundation
import CydeckCore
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
    var availableWidth: CGFloat?
    var fanRotors: [GPURotor] = []
    var sparkPhaseOverride: Double? = nil

    var proceduralSparks: Bool {
        presentation.sparkPhase != nil && sparkPhaseOverride == nil && !theme.options.reduceMotion
    }

    var viewport: Size2D {
        let size = presentation.estimatedSize()
        return Size2D(width: Float(availableWidth ?? size.width), height: Float(size.height))
    }
}

/// The compact deck (`expansion = 0`). It is always directly interactive: the deck window turns a clean click
/// into `expansion 0 → 1` and a drag of 4 pt or more into a window move, so the HUD carries no lock, grip or
/// hover button. The whole HUD is one accessible button that opens the panel (VoiceOver / keyboard press).
struct SwiftalOverlayHUDView: SwiftalView {
    static let accessibilityID = "cydeck.overlay"

    let state: SwiftalOverlayState
    let onOpenPanel: @Sendable () -> Void

    init(state: SwiftalOverlayState, onOpenPanel: @escaping @Sendable () -> Void = {}) {
        self.state = state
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

    var body: some SwiftalView {
        let telemetry = xray ? p.telemetry : ""
        let available = right - 90 - badgeWidth
        let pillWidth = telemetry.isEmpty ? 0 : min(available, CGFloat(telemetry.count * 6 + 12))
        let footerRight = xray ? (90 + right + pillWidth + badgeWidth) / 2 : right
        let summary = ([L10n.text("hud.label")] + p.cells.map(\.spoken)).joined(separator: ", ")
        return Canvas(size: state.viewport) { _, out in
            backdrop(&out)
            if xray {
                SwiftalMacSchematic(layout: MacAnatomyLayout(p.formFactor), readings: p.cutaway,
                                    selection: nil, options: options,
                                    phase: state.sparkPhaseOverride ?? p.sparkPhase,
                                    fanRotors: state.fanRotors, proceduralSparks: state.proceduralSparks,
                                    strainTier: p.strain.tier, strainScore: p.strain.score, ice: p.ice)
                    .draw(&out, size: CGSize(width: 172, height: 156), miniature: true)
            }
            metrics(&out)
            footer(&out, telemetry: telemetry, width: pillWidth, end: footerRight)
        }
        .onTap(onOpenPanel)
        .accessibility(identifier: Self.accessibilityID, label: summary, help: L10n.text("hud.help"), role: .button)
        .clipped()
    }

    private func backdrop(_ out: inout PrimitiveEmitter) {
        let bezel = SwiftalBezelFrame.hud(rect: out.bounds, presentation: p, theme: state.theme)
        SwiftalBezelFrame.draw(&out, bezel)
        // Minimal hides the cutaway: the multi-device cascade moves onto the bezel (corner embers, rim crackle).
        if !xray && state.proceduralSparks {
            SwiftalBezelFrame.drawOverload(&out, bezel, vfx: OverloadVFX(p.strain, ice: p.ice, options: options))
        }
        // Blazing `.ember` (+ forked `.arc` when critical) along the top rim; static CPU arcs when pinned or reduced.
        if p.ice != .seal, (!xray || p.strain.faults.isEmpty), let phase = state.sparkPhaseOverride ?? p.sparkPhase {
            SwiftalMacSchematic.sparks(&out, CGRect(x: 0, y: 0, width: 52, height: 3), max(.warning, p.worstFault), phase, 7,
                   CGAffineTransform(translationX: width / 2 - 26, y: 2).scaledBy(x: 1, y: 0.45), options: options, procedural: state.proceduralSparks)
        }
    }

    private func metrics(_ out: inout PrimitiveEmitter) {
        let x: CGFloat = xray ? 90 : 17
        let y: CGFloat = xray ? 26 : 24
        SwiftalStrainGauge.drawCompact(&out, strain: p.strain, originX: x, originY: y)
        let start = x + (xray ? 16 : 22)
        if p.cells.isEmpty {
            out.label("CYDECK  ···", Rect2D(start, y - 8, right - badgeWidth - start, 16),
                      FontSpec(family: "Orbitron-Bold", size: 11), Ink.cyan.rgba)
            return
        }
        let reserved = xray ? 0 : badgeWidth
        let w = (right - reserved - start) / CGFloat(p.cells.count)
        for (index, cell) in p.cells.enumerated() {
            let left = start + CGFloat(index) * w
            SwiftalMetricCell.drawCompact(&out, cell: cell, left: left, centerY: y, width: w,
                                          xray: xray, cellCount: p.cells.count, showUpload: p.showUpload)
        }
    }

    private func footer(_ out: inout PrimitiveEmitter, telemetry: String, width w: CGFloat, end footerRight: CGFloat) {
        let y = footerY
        let end = footerRight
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
            SwiftalOverlayHUDView.agentBadge(&out, presentation: p, end: end, centerY: y, badgeWidth: badgeWidth,
                                             xray: xray, options: options, alpha: 1)
        }
    }

    /// Agent diamond + count, shared with the deck morph (which fades it out as the panel arrives).
    static func agentBadge(_ out: inout PrimitiveEmitter, presentation p: OverlayPresentation, end: CGFloat,
                           centerY y: CGFloat, badgeWidth: CGFloat, xray: Bool, options: DisplayOptions, alpha: Float) {
        let color = Ink.cyan.rgba.opacity((p.agentActive || options.increaseContrast ? 1 : 0.7) * alpha)
        if !xray { out.roundedRect(Rect2D(end - badgeWidth + 4, y - 12, 1, 24), fill: color.opacity(0.45)) }
        let digits = CGFloat(String(p.agentCount).count * 9)
        let x = end - digits - 11
        out.trace([CGPoint(x: x, y: y - 6), CGPoint(x: x + 6, y: y), CGPoint(x: x, y: y + 6),
                   CGPoint(x: x - 6, y: y), CGPoint(x: x, y: y - 6)], color, 1.5, glow: p.agentActive ? 3 * alpha : 0)
        out.label(String(p.agentCount), Rect2D(end - digits, y - 10, digits, 20),
                  FontSpec(family: "JetBrainsMono-Bold", size: 14), color)
    }
}
