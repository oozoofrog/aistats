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
    var update: UpdateNotice?
    var language = L10n.language
    // Recenter the board above the status row without moving the HUD window.
    var historyLift: Float { presentation.historyBoard != nil && update != nil ? UpdateStatus.height / 2 : 0 }
    var altUpdate: UpdateNotice? { presentation.appearance.usesAltUpdates ? update : nil }

    var updatePose: UpdatePose {
        .hud(presentation, bounds: Rect2D(width: viewport.width, height: viewport.height), options: theme.options)
    }

    var proceduralSparks: Bool {
        presentation.sparkPhase != nil && sparkPhaseOverride == nil && !theme.options.reduceMotion
    }

    var viewport: Size2D {
        let size = presentation.estimatedSize()
        return Size2D(width: Float(availableWidth ?? size.width), height: Float(size.height))
    }
}

/// Each update surface owns input until it completes or falls back to inline recovery.
struct SwiftalOverlayHUDView: SwiftalView {
    static let accessibilityID = "cydeck.overlay"

    let state: SwiftalOverlayState
    let historyLift: Float
    let onOpenPanel: @Sendable () -> Void

    let onUpdate: @Sendable (UpdateNotice) -> Void

    init(state: SwiftalOverlayState, historyLift: Float? = nil, onOpenPanel: @escaping @Sendable () -> Void = {},
         onUpdate: @escaping @Sendable (UpdateNotice) -> Void = { _ in }) {
        self.state = state
        self.historyLift = historyLift ?? state.historyLift
        self.onOpenPanel = onOpenPanel
        self.onUpdate = onUpdate
    }

    private var p: OverlayPresentation { state.presentation }
    private var xray: Bool { p.style == .xray }
    private var options: DisplayOptions { state.theme.options }
    private var width: CGFloat { CGFloat(state.viewport.width) }
    private var height: CGFloat { CGFloat(state.viewport.height) }
    private var footerY: CGFloat { xray ? 63 : 24 }
    private var right: CGFloat { width - (xray ? 12 : 17) }
    private var badgeWidth: CGFloat { p.showsAgentBadge ? p.badgeWidth - (xray ? 10 : 0) : 0 }

    private var status: UpdateNotice? {
        state.update.flatMap { !p.appearance.usesAltUpdates || $0.showsStatus(options) ? $0 : nil }
    }

    var body: some SwiftalView {
        let size = state.viewport
        if let board = p.historyBoard, let notice = state.update, notice.ownsInput {
            let layout = MacAnatomyLayout(p.formFactor, historyBoard: board)
            let scene = SwiftalMacSchematic(layout: layout, readings: p.cutaway, selection: p.historyMetric,
                                           options: options, phase: nil, fanRotors: state.fanRotors)
            return AnySwiftalView(HistoryExchange(notice: notice, size: size, compact: true, schematic: scene,
                                                  language: state.language, install: { onUpdate(notice) }))
        }
        return AnySwiftalView(ZStack(alignment: .topLeading) {
            surface.inert(state.altUpdate?.ownsInput == true)
            if let status {
                let history = p.historyBoard != nil
                let start: Float = history ? 10 : (xray ? 108 : 56)
                let top: Float = history ? size.height - 28 : (xray ? Float(footerY) : size.height / 2) - UpdateStatus.height / 2
                let slot = Size2D(width: size.width - start - 8, height: UpdateStatus.height)
                Viewport3D(id: "update.hudStatus", camera: UpdateArtwork.foregroundCamera(slot), depthBuffer: .off) {
                    Surface3D(id: "update.readout") {
                        UpdateStatus(notice: status, width: slot.width, history: history, perform: { onUpdate(status) })
                            .inert(state.altUpdate?.ownsInput == true)
                    }
                }
                .frame(width: slot.width, height: slot.height)
                .padding(EdgeInsets(top: top, leading: start))
                .zIndex(2)
            }
            if let notice = state.altUpdate, notice.ownsInput {
                ZStack(alignment: .topLeading) {
                    Canvas(size: size) { frame, out in
                        if case .arriving(let origin, let release) = notice.transit {
                            let point = Point2D(x: frame.x + origin.x, y: frame.y + origin.y)
                            out.attractParticles(UpdateEcho.arrival(at: point, viewport: size, release: release,
                                                                     hudPose: state.updatePose))
                        }
                    }
                    .accessibility(identifier: "update.status", label: notice.spokenStatus, role: .staticText)
                    if notice.isGathering && notice.holdsScreen(options) {
                        UpdateIntake(notice: notice, pose: state.updatePose, size: size)
                    }
                    if let phase = notice.artworkPhase,
                       let echo = UpdateEcho(phase, reduceMotion: options.reduceMotion, transit: notice.transit) {
                        UpdateSignal(echo: echo, pose: state.updatePose, size: size, options: options,
                                     animated: !options.reduceMotion, install: { onUpdate(notice) },
                                     pulse: notice.assemblyStart, assembling: notice.assembling, versionLine: notice.versionLine, status: notice)
                    }
                }
                .frame(width: size.width, height: size.height)
                .zIndex(3)
            }
        }.frame(width: size.width, height: size.height).clipped())
    }

    private var surface: AnySwiftalView {
        if let board = p.historyBoard {
            return AnySwiftalView(historyDevice(board))
        }
        return AnySwiftalView(standardHUD)
    }

    private func historyDevice(_ board: HistoryBoard) -> some SwiftalView {
        let layout = MacAnatomyLayout(p.formFactor, historyBoard: board)
        let geo = AnatomyStageGeometry(layout: layout, width: state.viewport.width)
        let scene = SwiftalMacSchematic(layout: layout, readings: p.cutaway, selection: p.historyMetric,
                                       options: options, phase: state.sparkPhaseOverride ?? SparkGeometry.restingPhase,
                                       fanRotors: state.fanRotors, proceduralSparks: state.proceduralSparks,
                                       strainTier: p.strain.tier, strainScore: p.strain.score, ice: p.ice,
                                       spatial: AnatomyChoreography(0))
        let readings = MetricID.allCases.compactMap { id in
            p.cutaway.components[id].map { id.rawValue.uppercased() + " " + $0.reading }
        }
        let label = ([p.strain.accessibilityLabel] + readings).joined(separator: ", ")
        return HistoryDeviceSurface(scene: scene, geometry: geo, lift: historyLift)
            .onTap(onOpenPanel)
            .accessibility(identifier: Self.accessibilityID, label: label, help: L10n.text("hud.help"), role: .button)
    }

    private var standardHUD: some SwiftalView {
        let telemetry = xray ? p.telemetry : ""
        let available = right - 90 - badgeWidth
        let pillWidth = telemetry.isEmpty ? 0 : min(available, CGFloat(telemetry.count * 6 + 12))
        let footerRight = xray ? (90 + right + pillWidth + badgeWidth) / 2 : right
        let summary = ([L10n.text("hud.label")] + p.cells.map(\.spoken)).joined(separator: ", ")
            + (state.altUpdate?.signalPhase.map { ", " + $0.title } ?? "")
        let size = state.viewport
        let besideGauge = state.altUpdate?.artworkPhase != nil && state.altUpdate?.holdsScreen(options) != true
        let x = HUDElementGeometry.gaugeX(xray: xray, hasUpdate: besideGauge)
        let y: CGFloat = xray ? 26 : 24
        let start = x + (xray || besideGauge ? 16 : 22)
        let reserved = xray ? 0 : badgeWidth
        let cellWidth = p.cells.isEmpty ? 0 : (right - reserved - start) / CGFloat(p.cells.count)
        let cellTop = Float(max(2, y - 19))
        let cellHeight: Float = 38
        return Viewport3D(id: ProximityFocus.hudViewportID, camera: ProximityFocus.hudCamera(size), depthBuffer: .off) {
            ZStack(alignment: .topLeading) {
                Canvas(size: size) { _, out in
                    backdrop(&out)
                }
                if xray {
                    xrayCutawayLayer
                }
                gaugeLayer(originX: x, originY: y)
                if (xray || status == nil) && p.cells.isEmpty {
                    Canvas(size: size) { _, out in
                        out.label("CYDECK  ···", Rect2D(start, y - 8, right - badgeWidth - start, 16),
                                  FontSpec(family: "Orbitron-Bold", size: 11), Ink.cyan.rgba)
                    }
                } else if xray || status == nil {
                    for (index, cell) in p.cells.enumerated() {
                        let left = start + CGFloat(index) * cellWidth
                        hudCellLayer(cell, left: Float(left), top: cellTop, width: Float(cellWidth),
                                     height: cellHeight, centerY: Float(y))
                    }
                }
                if status == nil && (pillWidth > 0 || p.showsAgentBadge) {
                    footerLayer(telemetry: telemetry, width: pillWidth, end: footerRight)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .frame(width: size.width, height: size.height)
        .onTap(onOpenPanel)
        .accessibility(identifier: Self.accessibilityID, label: summary, help: L10n.text("hud.help"), role: .button)
        .clipped()
    }

    private var xrayCutawayLayer: AnySwiftalView {
        let layout = MacAnatomyLayout(p.formFactor)
        let miniSize = CGSize(width: 172, height: 156)
        let scale: Float = 0.5
        let transform = layout.transform(in: miniSize)
        return AnySwiftalView(ZStack(alignment: .topLeading) {
            Canvas { _, out in
                SwiftalMacSchematic(layout: layout, readings: p.cutaway,
                                    selection: nil, options: options,
                                    phase: state.sparkPhaseOverride ?? p.sparkPhase,
                                    fanRotors: state.fanRotors, proceduralSparks: state.proceduralSparks,
                                    strainTier: p.strain.tier, strainScore: p.strain.score, ice: p.ice)
                    .draw(&out, size: miniSize, miniature: true)
            }
            .frame(width: 90, height: 84)
            // Culled-at-rest die previews that light up when hovering a compact HUD metric cell.
            for cell in p.cells {
                if let id = MetricID(rawValue: cell.metric.rawValue),
                   let units = layout.components[id], !units.isEmpty {
                    let ink = (cell.fault == .critical ? Theme.Ink.danger : cell.fault == .warning ? Theme.Ink.amber : Theme.Ink.cyan).rgba
                    let glow: Float = (!options.increaseContrast && options.gutterEffects) ? 2.5 : 0
                    Surface3D(id: ProximityFocus.previewMetricLayerID(id),
                              transform: Transform3D(opacity: 0, interactive: false)) {
                        Canvas { _, out in
                            for unit in units {
                                let r = unit.applying(transform)
                                let box = Rect2D(x: 4 + Float(r.minX) * scale - 1.5,
                                                 y: 5 + Float(r.minY) * scale - 1.5,
                                                 width: Float(r.width) * scale + 3,
                                                 height: Float(r.height) * scale + 3)
                                out.roundedRect(box, fill: ink.opacity(0.22), cornerRadius: 1.5,
                                                border: ink, borderWidth: 1.4, glow: glow)
                            }
                        }
                        .frame(width: 90, height: 84)
                    }
                }
            }
        }
        .frame(width: 90, height: 84)
        .proximityFocus(id: "hud.schematic", ink: Ink.cyan.rgba, cut: 6, options: options))
    }

    private func gaugeLayer(originX x: CGFloat, originY y: CGFloat) -> AnySwiftalView {
        let left = Float(x - 2), top = Float(y - 16)
        let w: Float = 18, h: Float = 34
        return AnySwiftalView(Canvas { _, out in
            SwiftalStrainGauge.drawCompact(&out, strain: p.strain, originX: x, originY: y)
        }
        .frame(width: w, height: h)
        .proximityFocus(id: "hud.gauge", ink: Ink.yellow.rgba, cut: 3, options: options, reticle: false)
        .padding(EdgeInsets(top: top, leading: left)))
    }

    private func hudCellLayer(_ cell: StatusMetricCell, left: Float, top: Float, width w: Float,
                              height h: Float, centerY cy: Float) -> AnySwiftalView {
        let ink: ColorRGBA = switch cell.fault {
        case .critical: SwiftalBezelFrame.criticalRim
        case .warning: Ink.amber.rgba
        case .none: Ink.cyan.rgba
        }
        return AnySwiftalView(Canvas { _, out in
            SwiftalMetricCell.drawCompact(&out, cell: cell, left: CGFloat(left), centerY: CGFloat(cy),
                                          width: CGFloat(w), xray: xray, cellCount: p.cells.count,
                                          showUpload: p.showUpload)
        }
        .frame(width: w, height: h)
        .proximityFocus(id: "hud.cell." + cell.metric.rawValue, ink: ink, cut: 4, options: options)
        .padding(EdgeInsets(top: top, leading: left)))
    }

    private func footerLayer(telemetry: String, width w: CGFloat, end footerRight: CGFloat) -> AnySwiftalView {
        let totalW = w + badgeWidth
        let left = Float(footerRight - totalW)
        let top = Float(footerY - 12)
        return AnySwiftalView(Canvas { _, out in
            footer(&out, telemetry: telemetry, width: w, end: footerRight)
        }
        .frame(width: max(12, Float(totalW)), height: 24)
        .proximityFocus(id: "hud.footer", ink: Ink.cyan.rgba, cut: 4, options: options, reticle: false)
        .padding(EdgeInsets(top: top, leading: left)))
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

    private func footer(_ out: inout PrimitiveEmitter, telemetry: String, width w: CGFloat, end footerRight: CGFloat) {
        if w > 0 {
            Self.telemetryPill(&out, presentation: p, telemetry: telemetry, width: w, end: footerRight,
                               centerY: footerY, badgeWidth: badgeWidth, options: options, alpha: 1)
        }
        if p.showsAgentBadge {
            Self.agentBadge(&out, presentation: p, end: footerRight, centerY: footerY, badgeWidth: badgeWidth,
                            xray: xray, options: options, alpha: 1)
        }
    }

    /// Rounded thermal telemetry pill shared verbatim by the resting HUD (`alpha = 1`) and the deck morph.
    static func telemetryPill(_ out: inout PrimitiveEmitter, presentation p: OverlayPresentation, telemetry: String,
                              width w: CGFloat, end footerRight: CGFloat, centerY y: CGFloat, badgeWidth: CGFloat,
                              options: DisplayOptions, alpha: Float, scale: Float = 1) {
        guard w > 0, !telemetry.isEmpty, alpha > 0.01 else { return }
        let s = CGFloat(max(0.5, scale))
        let h = 20 * s
        let pill = Rect2D(footerRight - badgeWidth - w, y - h * 0.5, w, h)
        let heat = p.cutaway.thermalHeat
        let pillBorder: ColorRGBA
        let pillGlow: Float
        let glass = options.gutterEffects && !options.increaseContrast
        let borderAlpha: Float = glass ? 1 : alpha
        if heat > 0.25 && !options.increaseContrast {
            let heatRGB = CutawayReadings.thermalColor(for: heat)
            pillBorder = Ink.muted.rgb.toward(heatRGB, by: heat).rgba.opacity(Float(0.45 + heat * 0.45) * borderAlpha)
            pillGlow = options.gutterEffects ? Float(heat * 3.5) * borderAlpha : 0
        } else {
            pillBorder = Ink.muted.rgba.opacity(0.35 * borderAlpha)
            pillGlow = 0
        }
        if glass {
            SwiftalSharedComponents.glassControl(&out, frame: pill, fill: Ink.ground.rgba,
                                                 radius: Float(10 * s), specular: 0.70, tint: 0.58,
                                                 border: pillBorder, width: 1, glow: pillGlow, opacity: alpha)
        } else {
            out.roundedRect(pill, fill: Ink.ground.rgba.opacity(0.58 * alpha), cornerRadius: Float(10 * s),
                            border: pillBorder, borderWidth: 1, glow: pillGlow)
        }
        let size = min(Float(10 * s), Float(w - 12 * s) / (0.6 * Float(telemetry.count)))
        out.label(telemetry, pill, FontSpec(family: "JetBrainsMono-Bold", size: size), Ink.text.rgba.opacity(alpha))
    }

    /// Agent diamond + count, shared with the deck morph (which fades it out as the panel arrives).
    static func agentBadge(_ out: inout PrimitiveEmitter, presentation p: OverlayPresentation, end: CGFloat,
                           centerY y: CGFloat, badgeWidth: CGFloat, xray: Bool, options: DisplayOptions,
                           alpha: Float, scale: Float = 1) {
        let s = CGFloat(max(0.5, scale))
        let color = Ink.cyan.rgba.opacity((p.agentActive || options.increaseContrast ? 1 : 0.7) * alpha)
        if !xray { out.roundedRect(Rect2D(end - badgeWidth + 4 * s, y - 12 * s, 1, 24 * s), fill: color.opacity(0.45)) }
        let digits = CGFloat(String(p.agentCount).count * 9) * s
        let x = end - digits - 11 * s
        out.trace([CGPoint(x: x, y: y - 6 * s), CGPoint(x: x + 6 * s, y: y), CGPoint(x: x, y: y + 6 * s),
                   CGPoint(x: x - 6 * s, y: y), CGPoint(x: x, y: y - 6 * s)], color, 1.5, glow: p.agentActive ? 3 * alpha : 0)
        out.label(String(p.agentCount), Rect2D(end - digits, y - 10 * s, digits, 20 * s),
                  FontSpec(family: "JetBrainsMono-Bold", size: Float(14 * s)), color)
    }
}
