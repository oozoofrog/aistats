import AppKit
import QuartzCore
import CydeckCore
import Swiftal

/// Pixel-exact destinations extracted directly from the live `SwiftalMainPanelView` scene,
/// guaranteeing zero-offset shared-element morphing regardless of warnings, width, or Mac model.
struct MorphTargets: Equatable, Sendable {
    let panelSize: Size2D
    let headerRect: Rect2D
    let gaugeRect: Rect2D
    let schematicRect: Rect2D
    let metricRects: [MetricID: Rect2D]

    static func extract(from scene: RenderScene?, panelSize: CGSize) -> MorphTargets {
        let size = Size2D(width: Float(panelSize.width), height: Float(panelSize.height))
        let inset = Float(S.panelInset)
        let contentWidth = max(120, size.width - 2 * inset)
        let headerHeight = Float(S.headerHeight)
        let fallbackHeader = Rect2D(x: inset, y: inset, width: contentWidth, height: headerHeight)
        let columns = MacAnatomyLayout.columns(for: CGFloat(contentWidth))
        // `Z0 SYS` at rest with zero scroll: header (CYDECK slab + Z-depth rail), the stratum scroll's top inset,
        // then the INTERNAL ↔ IMPLANTS mode bar.
        let stageTop = inset + headerHeight + Float(S.sectionGap) + Float(S.xs) + 24 + Float(S.rowGap)
        let stageH = Float(MacAnatomyLayout.stageHeight)
        let fallbackGauge = Rect2D(x: inset, y: stageTop, width: Float(columns.gauge), height: stageH)

        var header = fallbackHeader
        var gauge = fallbackGauge
        var metrics: [MetricID: Rect2D] = [:]

        if let scene {
            for node in scene.accessibilityNodes {
                guard let ident = node.identifier else { continue }
                if ident == "panel.header" {
                    header = node.frame
                } else if ident == "strain.gauge" {
                    gauge = node.frame
                } else if ident.hasPrefix("metric.") {
                    let raw = String(ident.dropFirst("metric.".count))
                    if let id = MetricID(rawValue: raw) {
                        metrics[id] = node.frame
                    }
                } else if ident.hasPrefix("implant.") {
                    let raw = String(ident.dropFirst("implant.".count))
                    if let slot = ImplantSlotID(rawValue: raw) {
                        metrics[slot.slotContainer] = node.frame
                    }
                }
            }
        }

        let colW = Float(columns.column)
        let leftX = gauge.maxX + Float(MacAnatomyLayout.gaugeGap)
        let centerX = MetricID.left.compactMap { metrics[$0]?.maxX }.max() ?? (leftX + colW)
        let rightX = MetricID.right.compactMap { metrics[$0]?.x }.min() ?? (inset + contentWidth - colW)
        let schematic = Rect2D(x: centerX, y: gauge.y, width: max(40, rightX - centerX), height: gauge.height)

        let slotH = Float(MacAnatomyLayout.slotHeight)
        let slotGap = Float(MacAnatomyLayout.gap)
        for (idx, id) in MetricID.left.enumerated() where metrics[id] == nil {
            metrics[id] = Rect2D(x: leftX, y: gauge.y + Float(idx) * (slotH + slotGap), width: colW, height: slotH)
        }
        for (idx, id) in MetricID.right.enumerated() where metrics[id] == nil {
            metrics[id] = Rect2D(x: rightX, y: gauge.y + Float(idx) * (slotH + slotGap), width: colW, height: slotH)
        }

        return MorphTargets(panelSize: size, headerRect: header, gaugeRect: gauge,
                            schematicRect: schematic, metricRects: metrics)
    }
}

/// Exact HUD element rects in top-down panel coordinates, matching `SwiftalOverlayHUDView` layout math.
struct HUDElementGeometry: Equatable, Sendable {
    struct MetricSlot: Equatable, Sendable {
        let left: CGFloat
        let centerY: CGFloat
        let width: CGFloat
    }

    let bounds: Rect2D
    let schematicRect: Rect2D?
    let gaugeOriginX: CGFloat
    let gaugeOriginY: CGFloat
    let gaugeBounds: Rect2D
    let metricSlots: [MetricID: MetricSlot]
    let telemetryRect: Rect2D?
    /// Agent badge anchor (`footerRight`, `footerY`) and width, as `SwiftalOverlayHUDView` lays them out.
    let footerRight: CGFloat
    let footerY: CGFloat
    let badgeWidth: CGFloat

    static func compute(presentation p: OverlayPresentation, hudRect: Rect2D) -> HUDElementGeometry {
        let xray = p.style == .xray
        let w = CGFloat(hudRect.width)
        let ox = CGFloat(hudRect.x), oy = CGFloat(hudRect.y)
        let right = w - (xray ? 12 : 17)
        let badgeWidth: CGFloat = p.showsAgentBadge ? p.badgeWidth - (xray ? 10 : 0) : 0
        let x: CGFloat = xray ? 90 : 17
        let y: CGFloat = xray ? 26 : 24

        let schematicRect: Rect2D? = xray
            ? Rect2D(ox + 4, oy + 5, 86, 78)
            : nil
        let gaugeBounds = Rect2D(ox + x, oy + y - 16, 15, 34)

        let start = x + (xray ? 16 : 22)
        let reserved = xray ? 0 : badgeWidth
        var metricSlots: [MetricID: MetricSlot] = [:]
        if !p.cells.isEmpty {
            let cellW = (right - reserved - start) / CGFloat(p.cells.count)
            for (index, cell) in p.cells.enumerated() {
                if let id = MetricID(rawValue: cell.metric.rawValue) {
                    metricSlots[id] = MetricSlot(left: ox + start + CGFloat(index) * cellW,
                                                 centerY: oy + y, width: cellW)
                }
            }
        }

        let telemetry = xray ? p.telemetry : ""
        let available = right - 90 - badgeWidth
        let pillWidth = telemetry.isEmpty ? 0 : min(available, CGFloat(telemetry.count * 6 + 12))
        let footerRight = xray ? (90 + right + pillWidth + badgeWidth) / 2 : right
        let telemetryRect: Rect2D? = pillWidth > 0
            ? Rect2D(ox + footerRight - badgeWidth - pillWidth, oy + 53, pillWidth, 20)
            : nil

        return HUDElementGeometry(bounds: hudRect, schematicRect: schematicRect,
                                  gaugeOriginX: ox + x, gaugeOriginY: oy + y, gaugeBounds: gaugeBounds,
                                  metricSlots: metricSlots, telemetryRect: telemetryRect,
                                  footerRight: ox + footerRight, footerY: oy + (xray ? 63 : 24), badgeWidth: badgeWidth)
    }

    /// Converts AppKit bottom-up screen rects into Swiftal top-down coordinates inside `panelFrame`.
    static func hudRectInPanel(hudFrame: CGRect, panelFrame: CGRect) -> Rect2D {
        Rect2D(x: Float(hudFrame.minX - panelFrame.minX),
               y: Float(panelFrame.maxY - hudFrame.maxY),
               width: Float(hudFrame.width),
               height: Float(hudFrame.height))
    }

    /// Screen frame of the compact HUD enlarged by `scale` (`≥ 1`), anchored on its saved `corner`
    /// so hovering swells inward toward the panel destination without shifting the screen edge.
    static func bloomedScreenFrame(_ hudFrame: CGRect, corner: OverlayCorner, scale: CGFloat,
                                   visibleFrame: CGRect) -> CGRect {
        let s = max(1, scale)
        let nw = min(visibleFrame.width, hudFrame.width * s)
        let nh = min(visibleFrame.height, hudFrame.height * s)
        let nx: CGFloat
        let ny: CGFloat
        switch corner {
        case .bottomRight:
            nx = hudFrame.maxX - nw
            ny = hudFrame.minY
        case .topRight:
            nx = hudFrame.maxX - nw
            ny = hudFrame.maxY - nh
        case .bottomLeft:
            nx = hudFrame.minX
            ny = hudFrame.minY
        case .topLeft:
            nx = hudFrame.minX
            ny = hudFrame.maxY - nh
        }
        let x = max(visibleFrame.minX, min(nx, visibleFrame.maxX - nw))
        let y = max(visibleFrame.minY, min(ny, visibleFrame.maxY - nh))
        return CGRect(x: x, y: y, width: nw, height: nh)
    }
}

struct SwiftalMorphState: Sendable {
    var hud: OverlayPresentation
    var panel: PanelData
    var theme: Theme
    var corner: OverlayCorner
    var hudRectInPanel: Rect2D
    var targets: MorphTargets
    var fanRotors: [GPURotor]
    var selectedMetric: MetricID = .cpu
    var selectedImplant: ImplantSlotID = .dock
    var implantBlend: Float = 0
    /// The deck's `expansion`: `0.0` = compact HUD layout, `1.0` = expanded Main Panel layout.
    var progress: Float = 0

    var panelBounds: Rect2D { Rect2D(x: 0, y: 0, width: targets.panelSize.width, height: targets.panelSize.height) }

    /// Flight geometry progress (`expansion` is already eased once by `DeckHost.advanceFlight`; keep geometry
    /// linear in `expansion` so expand and collapse follow one continuous curve instead of double-easing).
    static func geometry(_ expansion: Float) -> Float {
        SwiftalSharedComponents.clamp01(expansion)
    }

    var geometry: Float { Self.geometry(progress) }

    /// The single bezel of the deck at an expansion: the resting HUD bezel at `0`, the resting Main Panel bezel
    /// at `1` (rect, radius and colors follow `geometry`).
    func bezel(at t: Float? = nil) -> SwiftalBezelFrame.Style {
        let hudStyle = SwiftalBezelFrame.hud(rect: hudRectInPanel, presentation: hud, theme: theme)
        let panelStyle = SwiftalBezelFrame.panel(rect: panelBounds, strain: panel.strain, theme: theme,
                                                 alerts: panel.alertSeverity)
        return SwiftalBezelFrame.interpolated(hudStyle, panelStyle, Self.geometry(t ?? progress))
    }

    func containerRect() -> (rect: Rect2D, cornerRadius: Float) {
        let style = bezel()
        return (style.rect, style.cornerRadius)
    }

    /// Rectangular clip of the Main Panel subtree while it fades in: pulls in by the rounded corner wedge during
    /// travel and eases that inset to `0` by `t = 1` so landing on the settled panel has zero edge jump.
    func panelClip(at t: Float? = nil) -> Rect2D {
        let g = Self.geometry(t ?? progress)
        let style = bezel(at: t)
        let wedgeFade = 1 - SwiftalSharedComponents.smoothstep(0.82, 1.0, g)
        let d = (0.3 * style.cornerRadius + style.borderWidth) * wedgeFade
        let r = style.rect
        return Rect2D(x: r.x + d, y: r.y + d, width: max(0, r.width - 2 * d), height: max(0, r.height - 2 * d))
    }

    /// Opacity of the non-shared Main Panel chrome (header + Z-rail, inspector, SCAN, footer, `z = -36` grid):
    /// `0` until `0.45`, `1` from `0.90`, always behind the single bezel veil.
    func chromeAlpha(at t: Float? = nil) -> Float {
        SwiftalSharedComponents.smoothstep(0.45, 0.90, t ?? progress)
    }

    /// Opacity of the veil (the bezel fill drawn again above the panel's non-shared content) and of the backdrop
    /// under the panel. Together they composite to exactly the interpolated bezel fill.
    func fillLayers(at t: Float? = nil) -> (backdrop: Float, veil: Float) {
        let t = SwiftalSharedComponents.clamp01(t ?? progress)
        let a = bezel(at: t).fill.a
        let veil = a * (1 - SwiftalSharedComponents.smoothstep(0.45, 0.88, t))
        guard a < 1, veil < 1 else { return (1, veil) }
        return (max(0, 1 - (1 - a) / (1 - veil)), veil)
    }
}

/// Bezel fill and the panel's background grid under the masked Main Panel during a morph. Always present in
/// the host's `ZStack` (empty when idle) so the panel keeps its structural identity.
struct SwiftalMorphBackdrop: SwiftalView {
    let state: SwiftalMorphState?

    var body: some SwiftalView {
        Canvas { frame, out in
            guard let state else { return }
            let style = state.bezel()
            let layers = state.fillLayers()
            if layers.backdrop > 0.001 {
                var fill = style
                fill.fill = style.fill.opacity(layers.backdrop / max(1e-3, style.fill.a))
                SwiftalBezelFrame.drawFill(&out, fill)
            }
            let gridAlpha = SwiftalSharedComponents.smoothstep(0.45, 0.95, state.progress)
            guard gridAlpha > 0.01 else { return }
            SwiftalMainPanelView.drawGrid(&out, frame: style.rect, theme: state.theme, animated: !state.theme.options.reduceMotion,
                                          pinnedPhase: nil, rounded: true, alpha: gridAlpha)
        }
    }
}

/// Unified shared-element layer of the deck: renders the exact same `SwiftalMacSchematic`, `SwiftalStrainGauge`
/// and `SwiftalMetricCell` components shared by the compact HUD and the Main Panel, interpolating them directly
/// from HUD positions (`expansion = 0`) to `Z0 SYS` slots (`expansion = 1`) while the real Main Panel chrome fades
/// in beneath, clipped to the same single bezel (no window swap, no layer mask).
struct SwiftalMorphView: SwiftalView {
    let state: SwiftalMorphState

    var body: some SwiftalView {
        // Two paint bands: text never bands across a `zIndex`, so the moving gauge and cards (upper band) fully
        // cover the schematic's chip labels (lower band) instead of letting them show through.
        ZStack(alignment: .topLeading) {
            Canvas(size: state.targets.panelSize) { _, out in
                drawBase(&out)
            }
            Canvas(size: state.targets.panelSize) { _, out in
                drawMovingCards(&out)
            }
            .zIndex(1)
        }
        .frame(width: state.targets.panelSize.width, height: state.targets.panelSize.height)
        .zIndex(10)
    }

    private func drawBase(_ out: inout PrimitiveEmitter) {
        let t = state.geometry
        let hudGeo = HUDElementGeometry.compute(presentation: state.hud, hudRect: state.hudRectInPanel)
        let options = state.theme.options
        let detail = (options.increaseContrast ? Ink.text : Ink.muted).rgba

        // 1. The single bezel: veil over the panel's non-shared content, rim and corner L-brackets.
        let style = state.bezel()
        let veil = state.fillLayers().veil
        if veil > 0.001 {
            var cover = style
            cover.fill = style.fill.opacity(veil / max(1e-3, style.fill.a))
            SwiftalBezelFrame.drawFill(&out, cover)
        }
        SwiftalBezelFrame.drawRim(&out, style)

        // 2. Non-shared slots fade in at their `Z0` positions underneath every moving part.
        drawMetrics(&out, hudGeo: hudGeo, options: options, detail: detail, t: t, shared: false)

        // 3. Shared Component #1: Mac X-Ray schematic + continuously spinning GPU fans.
        drawSchematic(&out, hudGeo: hudGeo, t: t)
    }

    private func drawMovingCards(_ out: inout PrimitiveEmitter) {
        let t = state.geometry
        let hudGeo = HUDElementGeometry.compute(presentation: state.hud, hudRect: state.hudRectInPanel)
        let options = state.theme.options
        let detail = (options.increaseContrast ? Ink.text : Ink.muted).rgba

        // 4. Shared Component #2: 7-segment strain gauge (identical code as HUD & Main Panel).
        SwiftalStrainGauge.drawInterpolated(&out,
                                            compactOriginX: hudGeo.gaugeOriginX,
                                            compactOriginY: hudGeo.gaugeOriginY,
                                            compactBounds: hudGeo.gaugeBounds,
                                            expandedFrame: state.targets.gaugeRect,
                                            strain: state.panel.strain,
                                            theme: state.theme,
                                            options: options,
                                            t: t)

        // 5. Shared Component #3: Individual metric cells (identical code as HUD & Main Panel), on top: their
        // opaque cards slide over the schematic instead of mixing text with it.
        drawMetrics(&out, hudGeo: hudGeo, options: options, detail: detail, t: t, shared: true)

        // 6. Compact telemetry pill and agent badge fade out as the panel's inspector reveals beneath.
        drawTelemetryPill(&out, hudGeo: hudGeo, t: state.progress)
        drawAgentBadge(&out, hudGeo: hudGeo, t: state.progress)
    }

    private func drawAgentBadge(_ out: inout PrimitiveEmitter, hudGeo: HUDElementGeometry, t: Float) {
        let alpha = 1 - SwiftalSharedComponents.smoothstep(0, 0.30, t)
        guard alpha > 0.01, state.hud.showsAgentBadge else { return }
        SwiftalOverlayHUDView.agentBadge(&out, presentation: state.hud, end: hudGeo.footerRight, centerY: hudGeo.footerY,
                                         badgeWidth: hudGeo.badgeWidth, xray: state.hud.style == .xray,
                                         options: state.theme.options, alpha: alpha)
    }

    private func drawSchematic(_ out: inout PrimitiveEmitter, hudGeo: HUDElementGeometry, t: Float) {
        let target = state.targets.schematicRect
        let start = hudGeo.schematicRect ?? Rect2D(x: hudGeo.bounds.x + 8, y: hudGeo.bounds.y + 8,
                                                   width: max(48, hudGeo.bounds.height - 16),
                                                   height: max(48, hudGeo.bounds.height - 16))
        if hudGeo.schematicRect == nil && t < 0.06 { return }
        let rect = SwiftalSharedComponents.lerpRect(start, target, t)
        let scale = SwiftalSharedComponents.lerp(hudGeo.schematicRect == nil ? 0.45 : 0.5, 1.0, t)
        let layout = MacAnatomyLayout(state.panel.screen.hardware.formFactor)
        let readings = CutawayReadings(state.panel.screen, strain: state.panel.strain,
                                       options: state.theme.options, metrics: state.panel.metrics)
        let effectiveImplantBlend = state.implantBlend * SwiftalSharedComponents.smoothstep(0.25, 0.95, t)
        let scene = SwiftalMacSchematic(layout: layout, readings: readings,
                                        selection: t > 0.55 ? state.selectedMetric : nil,
                                        options: state.theme.options,
                                        phase: state.theme.options.reduceMotion ? SparkGeometry.restingPhase : state.hud.sparkPhase,
                                        fanRotors: state.fanRotors,
                                        proceduralSparks: !state.theme.options.reduceMotion,
                                        implantBlend: effectiveImplantBlend,
                                        selectedImplant: effectiveImplantBlend >= 0.5 ? state.selectedImplant : nil,
                                        externalDevices: state.panel.screen.externalDevices,
                                        ice: state.panel.screen.iceShield)
        scene.draw(&out, in: CGRect(x: CGFloat(rect.x), y: CGFloat(rect.y),
                                    width: CGFloat(rect.width), height: CGFloat(rect.height)),
                   scale: scale, showLeaders: t > 0.72, miniatureFillAlpha: 1 - t)
    }

    private func drawMetrics(_ out: inout PrimitiveEmitter, hudGeo: HUDElementGeometry,
                             options: DisplayOptions, detail: ColorRGBA, t: Float, shared: Bool) {
        let cellByID: [MetricID: StatusMetricCell] = Dictionary(
            uniqueKeysWithValues: state.hud.cells.compactMap { cell in
                MetricID(rawValue: cell.metric.rawValue).map { ($0, cell) }
            }
        )
        let xray = state.hud.style == .xray
        // Non-shared slots are panel chrome: they share its `[0.45, 0.90]` fade.
        let nonSharedAlpha = state.chromeAlpha()
        let effectiveImplantBlend = state.implantBlend * SwiftalSharedComponents.smoothstep(0.30, 0.96, t)

        for id in MetricID.allCases {
            guard let target = state.targets.metricRects[id],
                  let display = state.panel.display(id) else { continue }
            let fault = state.panel.slotFault(id)
            let active = id == state.selectedMetric
            let label = state.panel.label(id)
            let implantID = ImplantSlotID.forMetric(id)
            let implant = state.panel.screen.externalDevices?.slot(implantID) ?? .vacant(implantID)
            let implantActive = implantID == state.selectedImplant

            if let slot = hudGeo.metricSlots[id], let hudCell = cellByID[id] {
                guard shared else { continue }
                // Lower `Z0` rows trail slightly, so cells that sit side by side in the HUD separate vertically
                // before they converge on a column.
                let row = state.targets.metricRects.values.filter { abs($0.x - target.x) < 1 && $0.y < target.y - 1 }.count
                let t = row == 0 ? t : pow(t, 1 + 0.12 * Float(row))
                if effectiveImplantBlend > 0.01 && t > 0.65 {
                    let startRect = Rect2D(slot.left, slot.centerY - 18, slot.width, 38)
                    let rect = SwiftalSharedComponents.lerpRect(startRect, target, t)
                    SwiftalImplantCell.drawBlended(&out, frame: rect, id: id, metric: display, label: label,
                                                   fault: fault, metricActive: active,
                                                   implant: implant, implantActive: implantActive,
                                                   focused: false, theme: state.theme, options: options,
                                                   detail: detail, blend: effectiveImplantBlend)
                } else {
                    SwiftalMetricCell.drawInterpolated(&out,
                                                       compactLeft: slot.left, compactCenterY: slot.centerY, compactWidth: slot.width,
                                                       xray: xray, cellCount: state.hud.cells.count, showUpload: state.hud.showUpload,
                                                       hudCell: hudCell, expandedFrame: target, id: id, metric: display,
                                                       label: label, fault: fault, active: active,
                                                       theme: state.theme, options: options, detail: detail, t: t)
                }
            } else if !shared, nonSharedAlpha > 0.01 {
                let grow = SwiftalSharedComponents.lerp(0.88, 1.0, nonSharedAlpha)
                let w = target.width * grow, h = target.height * grow
                let rect = Rect2D(x: target.x + (target.width - w) * 0.5,
                                  y: target.y + (target.height - h) * 0.5,
                                  width: w, height: h)
                if effectiveImplantBlend > 0.01 {
                    SwiftalImplantCell.drawBlended(&out, frame: rect, id: id, metric: display, label: label,
                                                   fault: fault, metricActive: active,
                                                   implant: implant, implantActive: implantActive,
                                                   focused: false, theme: state.theme, options: options,
                                                   detail: detail, blend: effectiveImplantBlend)
                } else {
                    SwiftalMetricCell.drawExpanded(&out, frame: rect, id: id, metric: display, label: label,
                                                   fault: fault, active: active, focused: false,
                                                   theme: state.theme, options: options, detail: detail, alpha: nonSharedAlpha)
                }
            }
        }
    }

    private func drawTelemetryPill(_ out: inout PrimitiveEmitter, hudGeo: HUDElementGeometry, t: Float) {
        let alpha = 1 - SwiftalSharedComponents.smoothstep(0, 0.32, t)
        guard alpha > 0.01, let pill = hudGeo.telemetryRect, !state.hud.telemetry.isEmpty else { return }
        out.roundedRect(pill, fill: Ink.ground.rgba.opacity(0.82 * alpha), cornerRadius: 5,
                        border: Ink.cyan.rgba.opacity(0.45 * alpha), borderWidth: 1)
        out.text(state.hud.telemetry, frame: pill,
                 font: FontSpec(family: "JetBrainsMono-Bold", size: 9.5, monospaced: true),
                 color: Ink.text.rgba.opacity(alpha), alignment: .center)
    }
}

/// Deck inputs besides the Main Panel itself. Written by `PanelHost` (expansion each animation frame, the compact
/// HUD state on every sample), read by the single `SwiftalDeckView` root of the deck's one `SwiftalHostView`.
struct SwiftalDeckLayer: Equatable, Sendable {
    /// `0` = compact HUD (window sized to `hudFrame`), `1` = Main Panel (window sized to `panelFrame`).
    var expansion: Float = 1
    /// Compact HUD state; `nil` when the deck has no HUD (opened from the menu bar with the HUD off).
    var hud: SwiftalOverlayState?
    /// HUD rect in top-down panel coordinates while the deck flies (`0 < expansion < 1`).
    var hudRectInPanel = Rect2D(x: 0, y: 0, width: 0, height: 0)
    var corner = OverlayCorner.bottomRight
    /// Live `Z0 SYS` shared-element destinations, extracted once per flight.
    var targets: MorphTargets?

    /// Settled compact HUD: the window is the exact `hudFrame` and the view is the HUD alone.
    var isCompact: Bool { expansion <= 0 && hud != nil && targets == nil }
    /// In flight (`targets` set, both endpoints `0` and `1` included): the window is the panel frame and one bezel
    /// plus the shared components interpolate between their HUD and `Z0` positions.
    var isFlying: Bool { hud != nil && targets != nil }
}

/// The ONE view of the deck. One bezel and one set of shared components render the whole `expansion ∈ [0, 1]`
/// continuum: the compact HUD at `0`, a single-bezel flight in between, and the full interactive Main Panel
/// (`Z0`/`Z1`/`Z2`/`CFG`) at `1`. The panel keeps one structural identity across flight and rest (same clip +
/// opacity wrapper, full bounds when settled), so focus, scroll regions and spatial cameras never remount.
struct SwiftalDeckView: SwiftalView {
    let layer: SwiftalDeckLayer
    let panel: SwiftalMainPanelView?
    let onOpenPanel: @Sendable () -> Void

    init(layer: SwiftalDeckLayer, panel: SwiftalMainPanelView?, onOpenPanel: @escaping @Sendable () -> Void = {}) {
        self.layer = layer
        self.panel = panel
        self.onOpenPanel = onOpenPanel
    }

    /// The flight state, or `nil` at rest (or without a HUD to fly from).
    static func morph(_ layer: SwiftalDeckLayer, panel state: SwiftalPanelState) -> SwiftalMorphState? {
        guard layer.isFlying, let hud = layer.hud, let targets = layer.targets else { return nil }
        return SwiftalMorphState(hud: hud.presentation, panel: state.data, theme: state.theme, corner: layer.corner,
                                 hudRectInPanel: layer.hudRectInPanel, targets: targets,
                                 fanRotors: state.fanRotors.isEmpty ? hud.fanRotors : state.fanRotors,
                                 selectedMetric: state.selectedMetric, selectedImplant: state.selectedImplant,
                                 implantBlend: state.implantBlend,
                                 progress: SwiftalSharedComponents.clamp01(layer.expansion))
    }

    var body: some SwiftalView {
        content
    }

    private var content: AnySwiftalView {
        if let hud = layer.hud, layer.isCompact || panel == nil {
            return AnySwiftalView(SwiftalOverlayHUDView(state: hud, onOpenPanel: onOpenPanel))
        }
        guard let panel else { return AnySwiftalView(Canvas { _, _ in }) }
        let width = Float(panel.state.size.width), height = Float(panel.state.size.height)
        let morph = Self.morph(layer, panel: panel.state)
        let alpha = morph?.chromeAlpha() ?? 1
        let full = Rect2D(x: 0, y: 0, width: width, height: height)
        let clip = alpha > 0.001 ? (morph?.panelClip() ?? full) : full
        return AnySwiftalView(ZStack(alignment: .topLeading) {
            // Bezel fill and the fading `z = -36` grid under the chrome (empty at rest).
            SwiftalMorphBackdrop(state: morph)
            // Negative padding keeps panel coordinates while the wrapper's frame is the clip rect.
            panel
                .padding(EdgeInsets(top: -clip.y, leading: -clip.x, bottom: clip.maxY - height, trailing: clip.maxX - width))
                .frame(width: clip.width, height: clip.height, alignment: .topLeading)
                .clipped()
                .opacity(alpha)
                .padding(EdgeInsets(top: clip.y, leading: clip.x))
            if let morph { SwiftalMorphView(state: morph) }
        }
        .frame(width: width, height: height, alignment: .topLeading))
    }
}
