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

    static var stageTop: Float {
        Float(S.panelInset + S.headerHeight + S.sectionGap + S.xs + 24 + S.rowGap)
    }

    static func extract(from scene: RenderScene?, panelSize: CGSize) -> MorphTargets {
        let size = Size2D(width: Float(panelSize.width), height: Float(panelSize.height))
        let inset = Float(S.panelInset)
        let contentWidth = max(120, size.width - 2 * inset)
        let headerHeight = Float(S.headerHeight)
        let fallbackHeader = Rect2D(x: inset, y: inset, width: contentWidth, height: headerHeight)
        let columns = MacAnatomyLayout.columns(for: CGFloat(contentWidth))
        // `Z0 SYS` at rest with zero scroll: header (CYDECK slab + Z-depth rail), the stratum scroll's top inset,
        // then the INTERNAL ↔ IMPLANTS mode bar.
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
    let telemetryWidth: CGFloat

    /// Computes exact top-down HUD internal rects inside `hudRect`, uniformly scaled by `scale`
    /// (`1.0` at rest; `1.07` when handing off directly from compact HUD hover bloom so zero pixels jump).
    static func compute(presentation p: OverlayPresentation, hudRect: Rect2D, scale: Float = 1,
                        hasUpdate: Bool = false) -> HUDElementGeometry {
        let s = CGFloat(max(0.5, scale))
        let xray = p.style == .xray
        let w = CGFloat(hudRect.width) / s
        let ox = CGFloat(hudRect.x), oy = CGFloat(hudRect.y)
        let right = w - (xray ? 12 : 17)
        let badgeWidth: CGFloat = p.showsAgentBadge ? p.badgeWidth - (xray ? 10 : 0) : 0
        let x = gaugeX(xray: xray, hasUpdate: hasUpdate)
        let y: CGFloat = xray ? 26 : 24

        let schematicRect: Rect2D? = xray
            ? Rect2D(ox + 4 * s, oy + 5 * s, 86 * s, 78 * s)
            : nil
        let gaugeBounds = Rect2D(ox + x * s, oy + (y - 16) * s, 15 * s, 34 * s)

        let start = x + (xray || hasUpdate ? 16 : 22)
        let reserved = xray ? 0 : badgeWidth
        var metricSlots: [MetricID: MetricSlot] = [:]
        if !p.cells.isEmpty {
            let cellW = (right - reserved - start) / CGFloat(p.cells.count)
            for (index, cell) in p.cells.enumerated() {
                if let id = MetricID(rawValue: cell.metric.rawValue) {
                    metricSlots[id] = MetricSlot(left: ox + (start + CGFloat(index) * cellW) * s,
                                                 centerY: oy + y * s, width: cellW * s)
                }
            }
        }

        let telemetry = xray ? p.telemetry : ""
        let available = right - 90 - badgeWidth
        let pillWidth = telemetry.isEmpty ? 0 : min(available, CGFloat(telemetry.count * 6 + 12))
        let footerRight = xray ? (90 + right + pillWidth + badgeWidth) / 2 : right
        let telemetryRect: Rect2D? = pillWidth > 0
            ? Rect2D(ox + (footerRight - badgeWidth - pillWidth) * s, oy + 53 * s, pillWidth * s, 20 * s)
            : nil

        return HUDElementGeometry(bounds: hudRect, schematicRect: schematicRect,
                                  gaugeOriginX: ox + x * s, gaugeOriginY: oy + y * s, gaugeBounds: gaugeBounds,
                                  metricSlots: metricSlots, telemetryRect: telemetryRect,
                                  footerRight: ox + footerRight * s, footerY: oy + (xray ? 63 : 24) * s,
                                  badgeWidth: badgeWidth * s, telemetryWidth: pillWidth * s)
    }

    static func gaugeX(xray: Bool, hasUpdate: Bool) -> CGFloat {
        xray ? 90 : (hasUpdate ? 49 : 17)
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
    /// Hover-bloom scale at flight start (`1.0` at rest, `~1.07` on hover-expand handoff).
    var startScale: Float = 1
    /// The deck's `expansion`: `0.0` = compact HUD layout, `1.0` = expanded Main Panel layout.
    var progress: Float = 0
    var update: UpdateNotice?
    var landing: UpdatePose?

    var updatePose: UpdatePose? {
        guard let landing else { return nil }
        return UpdatePose.hud(hud, bounds: hudRectInPanel, options: theme.options, scale: startScale)
            .toward(landing, at: geometry)
    }

    var panelBounds: Rect2D { Rect2D(x: 0, y: 0, width: targets.panelSize.width, height: targets.panelSize.height) }

    /// Flight geometry progress (`expansion` is already eased once by `DeckHost.advanceFlight`; keep geometry
    /// linear in `expansion` so expand and collapse follow one continuous curve instead of double-easing).
    static func geometry(_ expansion: Float) -> Float {
        SwiftalSharedComponents.clamp01(expansion)
    }

    var geometry: Float { Self.geometry(progress) }

    /// The single pure-Swiftal `.glassPanel` bezel of the deck at an expansion: the resting HUD glass bezel at `0`,
    /// the resting Main Panel obsidian bezel at `1`.
    func bezel(at t: Float? = nil) -> SwiftalBezelFrame.Style {
        let g = Self.geometry(t ?? progress)
        let hudStyle = SwiftalBezelFrame.hud(rect: hudRectInPanel, presentation: hud, theme: theme)
        let panelStyle = SwiftalBezelFrame.panel(rect: panelBounds, strain: panel.strain, theme: theme,
                                                 alerts: panel.alertSeverity)
        return SwiftalBezelFrame.interpolated(hudStyle, panelStyle, g)
    }

    func containerRect() -> (rect: Rect2D, cornerRadius: Float) {
        let style = bezel()
        return (style.rect, style.cornerRadius)
    }

    /// Rectangular clip of the Main Panel subtree while it fades in:
    /// - Pulls in by the rounded corner wedge during travel and eases to `0` by `t = 1`.
    /// - Keeps the header (`y < 94`) and footer (`y > height - 56`) excluded until the bezel fully encloses their
    ///   button bounds (`r.y <= panelInset` / `r.maxY >= panelH - panelInset`), then `SwiftalMorphView.drawBase`
    ///   fades them in smoothly so buttons are neither sliced mid-flight nor popped in a single frame.
    func panelClip(at t: Float? = nil) -> Rect2D {
        let g = Self.geometry(t ?? progress)
        let style = bezel(at: t)
        let wedgeFade = 1 - SwiftalSharedComponents.smoothstep(0.82, 1.0, g)
        let d = (0.3 * style.cornerRadius + style.borderWidth) * wedgeFade
        let r = style.rect
        var minY = r.y + d
        var maxY = r.maxY - d
        let panelH = targets.panelSize.height
        let inset = Float(S.panelInset)
        let headerBand = inset + Float(S.headerHeight + S.sectionGap)
        let footerBand = Float(S.sectionGap + S.buttonHeight) + inset
        if g < 0.999 {
            if r.y > inset { minY = max(minY, headerBand) }
            if r.maxY < panelH - inset { maxY = min(maxY, panelH - footerBand) }
        }
        return Rect2D(x: r.x + d, y: minY, width: max(0, r.width - 2 * d), height: max(0, maxY - minY))
    }

    /// Opacity of the non-shared Main Panel chrome (header + Z-rail, inspector, SCAN, footer, `z = -36` grid):
    /// waits until moving cards have cleared the `INTERNAL/IMPLANTS` button band (`[0.58, 0.94]`).
    func chromeAlpha(at t: Float? = nil) -> Float {
        SwiftalSharedComponents.smoothstep(0.58, 0.94, t ?? progress)
    }

}

/// A single lens below the chrome keeps changing dimensions without refracting the text above it.
struct SwiftalMorphBackdrop: SwiftalView {
    let state: SwiftalMorphState?

    var body: some SwiftalView {
        Canvas { frame, out in
            guard let state else { return }
            let style = state.bezel()
            SwiftalBezelFrame.drawFill(&out, style)
            let gridAlpha = SwiftalSharedComponents.smoothstep(0.54, 0.96, state.progress) * PanelSpatial.gridBrightness
            guard gridAlpha > 0.01 else { return }
            SwiftalMainPanelView.drawGrid(&out, frame: style.rect, theme: state.theme, animated: !state.theme.options.reduceMotion,
                                          pinnedPhase: nil, rounded: true, alpha: gridAlpha)
        }
    }
}

/// A single update projection stays above both surfaces for the whole flight.
private struct UpdateFlight: SwiftalView {
    let state: SwiftalMorphState
    let clip: Rect2D

    var body: some SwiftalView {
        ZStack(alignment: .topLeading) {
            if let pose = state.updatePose, let notice = state.update,
               notice.isGathering, notice.holdsScreen(state.theme.options) {
                UpdateIntake(notice: notice, pose: pose.moved(x: -clip.x, y: -clip.y), size: clip.size, inFlight: true)
                    .clipped()
                    .padding(EdgeInsets(top: clip.y, leading: clip.x))
            }
            if let pose = state.updatePose, let notice = state.update, let phase = notice.artworkPhase,
               let echo = UpdateEcho(phase, reduceMotion: state.theme.options.reduceMotion, transit: notice.transit) {
                UpdateArtwork(echo: echo, pose: pose.moved(x: -clip.x, y: -clip.y), size: clip.size,
                              animated: true, gain: state.theme.options.gutterEffects ? 1 : 0,
                              pulse: notice.assemblyStart)
                    .clipped()
                    .padding(EdgeInsets(top: clip.y, leading: clip.x))

            }
        }.frame(width: state.panelBounds.width, height: state.panelBounds.height)
        .zIndex(3)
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
            UpdateFlight(state: state, clip: state.containerRect().rect)
        }
        .frame(width: state.targets.panelSize.width, height: state.targets.panelSize.height)
        .zIndex(10)
    }

    private func drawBase(_ out: inout PrimitiveEmitter) {
        let t = state.geometry
        let hudGeo = HUDElementGeometry.compute(presentation: state.hud, hudRect: state.hudRectInPanel,
                                                 scale: state.startScale, hasUpdate: state.landing != nil)
        let options = state.theme.options
        let detail = (options.increaseContrast ? Ink.text : Ink.muted).rgba

        let style = state.bezel()
        // Smooth edge band reveals once the bezel encloses the header/footer buttons (no 1-frame pop-in).
        let panelH = state.targets.panelSize.height
        let inset = Float(S.panelInset)
        let r = style.rect
        if r.maxY >= panelH - inset && r.maxY < panelH - 0.5 {
            let footerBand = Float(S.sectionGap + S.buttonHeight) + inset
            let reveal = SwiftalSharedComponents.smoothstep(panelH - inset, panelH - 0.5, r.maxY)
            let cover = (1 - reveal) * state.chromeAlpha()
            if cover > 0.01 {
                out.roundedRect(Rect2D(x: r.x + 2, y: panelH - footerBand, width: max(0, r.width - 4),
                                       height: max(0, r.maxY - (panelH - footerBand) - 1)),
                                fill: style.fill.opacity(cover * style.fillOpacity), cornerRadius: 0)
            }
        }
        if r.y <= inset && r.y > 0.5 {
            let headerBand = inset + Float(S.headerHeight + S.sectionGap)
            let reveal = 1 - SwiftalSharedComponents.smoothstep(0.5, inset, r.y)
            let cover = (1 - reveal) * state.chromeAlpha()
            if cover > 0.01 {
                out.roundedRect(Rect2D(x: r.x + 2, y: r.y + 1, width: max(0, r.width - 4),
                                       height: max(0, headerBand - r.y - 1)),
                                fill: style.fill.opacity(cover * style.fillOpacity), cornerRadius: 0)
            }
        }
        SwiftalBezelFrame.drawRim(&out, style)

        // 2. Non-shared slots (e.g. PWR/BAT) fade in in lockstep with the panel chrome.
        drawMetrics(&out, hudGeo: hudGeo, options: options, detail: detail, t: t, shared: false)

        // 3. Shared Component #1: Mac X-Ray schematic + continuously spinning GPU fans.
        drawSchematic(&out, hudGeo: hudGeo, t: t)
    }

    private func drawMovingCards(_ out: inout PrimitiveEmitter) {
        let t = state.geometry
        let hudGeo = HUDElementGeometry.compute(presentation: state.hud, hudRect: state.hudRectInPanel,
                                                 scale: state.startScale, hasUpdate: state.landing != nil)
        let options = state.theme.options
        let detail = (options.increaseContrast ? Ink.text : Ink.muted).rgba

        // 4. Shared Component #2: 7-segment strain gauge leads slightly so it clears the fan before the schematic grows.
        let gaugeT = SwiftalSharedComponents.smoothstep(0.0, 0.78, t)
        SwiftalStrainGauge.drawInterpolated(&out,
                                            compactOriginX: hudGeo.gaugeOriginX,
                                            compactOriginY: hudGeo.gaugeOriginY,
                                            compactBounds: hudGeo.gaugeBounds,
                                            expandedFrame: state.targets.gaugeRect,
                                            strain: state.panel.strain,
                                            theme: state.theme,
                                            options: options,
                                            t: gaugeT,
                                            startScale: state.startScale,
                                            bezel: state.bezel().rect)

        // 5. Shared Component #3: Individual metric cells on staged non-colliding paths.
        drawMetrics(&out, hudGeo: hudGeo, options: options, detail: detail, t: t, shared: true)

        // 6. Compact telemetry pill & agent badge fade out swiftly (`[0, 0.20]`) to clear the lower runway.
        drawTelemetryPill(&out, hudGeo: hudGeo, t: state.progress)
        drawAgentBadge(&out, hudGeo: hudGeo, t: state.progress)
    }

    private func drawAgentBadge(_ out: inout PrimitiveEmitter, hudGeo: HUDElementGeometry, t: Float) {
        let alpha = 1 - SwiftalSharedComponents.smoothstep(0, 0.14, t)
        guard alpha > 0.01, state.hud.showsAgentBadge else { return }
        SwiftalOverlayHUDView.agentBadge(&out, presentation: state.hud, end: hudGeo.footerRight, centerY: hudGeo.footerY,
                                         badgeWidth: hudGeo.badgeWidth, xray: state.hud.style == .xray,
                                         options: state.theme.options, alpha: alpha, scale: state.startScale)
    }

    private func drawSchematic(_ out: inout PrimitiveEmitter, hudGeo: HUDElementGeometry, t: Float) {
        let target = state.targets.schematicRect
        let start = hudGeo.schematicRect ?? Rect2D(x: hudGeo.bounds.x + 8, y: hudGeo.bounds.y + 8,
                                                   width: max(48, hudGeo.bounds.height - 16),
                                                   height: max(48, hudGeo.bounds.height - 16))
        if hudGeo.schematicRect == nil && t < 0.06 { return }
        // Drop the schematic vertically FIRST into the expanding lower space, opening a clean top highway for
        // the strain gauge, CPU, and GPU to glide left without crossing over the fan or board.
        let sy = SwiftalSharedComponents.smoothstep(0.02, 0.56, t)
        let sx = SwiftalSharedComponents.smoothstep(0.18, 0.82, t)
        let sizeT = SwiftalSharedComponents.smoothstep(0.10, 0.84, t)
        let bezelRect = state.bezel().rect
        let w = SwiftalSharedComponents.lerp(start.width, target.width, sizeT)
        let h = SwiftalSharedComponents.lerp(start.height, target.height, sizeT)
        let rawX = SwiftalSharedComponents.lerp(start.x, target.x, sx)
        let rawY = SwiftalSharedComponents.lerp(start.y, target.y, sy)
        let minY = bezelRect.y
        let maxY = max(minY, bezelRect.maxY - h)
        let rect = Rect2D(x: rawX, y: min(maxY, max(minY, rawY)), width: w, height: h)
        let startSchematicScale = (hudGeo.schematicRect == nil ? 0.45 : 0.5) * state.startScale
        let scale = SwiftalSharedComponents.lerp(startSchematicScale, 1.0, sizeT)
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
        let leaderAlpha = SwiftalSharedComponents.smoothstep(0.78, 0.98, t)
        scene.draw(&out, in: CGRect(x: CGFloat(rect.x), y: CGFloat(rect.y),
                                    width: CGFloat(rect.width), height: CGFloat(rect.height)),
                   scale: scale, leaderAlpha: leaderAlpha, miniatureFillAlpha: 1 - sizeT)
    }

    /// Staged non-colliding trajectory for one shared metric cell:
    /// - Left-column cards (`CPU`, `GPU`): glide LEFT early across the cleared top highway above the descending
    ///   schematic, then drop cleanly down the left column (never crossing the fan, board, or mode buttons).
    /// - Right-column cards (`MEM`, `DISK`): stay in the right rail and drop cleanly into rows 0 & 1.
    /// - Cross-board Row 2 (`NET`): drops down the right rail first, then sweeps cleanly beneath the schematic
    ///   into bottom-left `row 2`.
    /// Every flying card is strictly clamped inside `bezel` so no card can ever protrude beyond the glass rim.
    static func cardFlightRect(start: Rect2D, target: Rect2D, row: Int, schematic: Rect2D,
                               bezel: Rect2D? = nil, t: Float) -> Rect2D {
        let u = SwiftalSharedComponents.clamp01(t)
        let leftColumn = target.midX < schematic.midX
        let crossesCenter = (start.midX > schematic.midX && target.midX < schematic.midX)
            || (start.midX < schematic.midX && target.midX > schematic.midX)
        let tx: Float
        let ty: Float
        var arcY: Float = 0
        if row == 2 && crossesCenter {
            ty = SwiftalSharedComponents.smoothstep(0.04, 0.52, u)
            tx = SwiftalSharedComponents.smoothstep(0.40, 0.90, u)
            let arcPhase = SwiftalSharedComponents.clamp01((u - 0.24) / 0.66)
            let clearance = max(0, schematic.maxY + 14 - target.midY)
            arcY = clearance * sin(.pi * arcPhase)
        } else if leftColumn && row == 0 {
            // CPU stays in the upper highway while gliding left, then settles into row 0 above GPU.
            tx = SwiftalSharedComponents.smoothstep(0.02, 0.48, u)
            ty = SwiftalSharedComponents.smoothstep(0.30, 0.74, u)
        } else if leftColumn && row == 1 {
            // GPU drops below CPU first so their digits never overlap, then settles into left row 1.
            ty = SwiftalSharedComponents.smoothstep(0.02, 0.48, u)
            tx = SwiftalSharedComponents.smoothstep(0.18, 0.74, u)
        } else if row == 0 {
            // MEM glides to the outer right lane while high, clearing DISK below.
            tx = SwiftalSharedComponents.smoothstep(0.02, 0.46, u)
            ty = SwiftalSharedComponents.smoothstep(0.30, 0.78, u)
        } else {
            // DISK drops straight down from its inner HUD lane first, then opens into right row 1 below MEM.
            ty = SwiftalSharedComponents.smoothstep(0.02, 0.48, u)
            tx = SwiftalSharedComponents.smoothstep(0.24, 0.78, u)
        }
        let sizeT = SwiftalSharedComponents.smoothstep(0.38, 0.90, u)
        let w = SwiftalSharedComponents.lerp(start.width, target.width, sizeT)
        let h = SwiftalSharedComponents.lerp(start.height, target.height, sizeT)
        let cx = SwiftalSharedComponents.lerp(start.midX, target.midX, tx)
        let cy = SwiftalSharedComponents.lerp(start.midY, target.midY, ty) + arcY
        var x = cx - w * 0.5
        var y = cy - h * 0.5
        if let bezel, bezel.width > w + 16, bezel.height > h + 16 {
            let pad: Float = 8
            x = min(bezel.maxX - pad - w, max(bezel.x + pad, x))
            y = min(bezel.maxY - pad - h, max(bezel.y + pad, y))
        }
        return Rect2D(x: x, y: y, width: w, height: h)
    }

    private func drawMetrics(_ out: inout PrimitiveEmitter, hudGeo: HUDElementGeometry,
                             options: DisplayOptions, detail: ColorRGBA, t: Float, shared: Bool) {
        let cellByID: [MetricID: StatusMetricCell] = Dictionary(
            uniqueKeysWithValues: state.hud.cells.compactMap { cell in
                MetricID(rawValue: cell.metric.rawValue).map { ($0, cell) }
            }
        )
        let xray = state.hud.style == .xray
        // Non-shared slots share the panel chrome fade so PWR/BAT never appears ahead of the header.
        let nonSharedAlpha = state.chromeAlpha()
        let effectiveImplantBlend = state.implantBlend * SwiftalSharedComponents.smoothstep(0.30, 0.96, t)
        let s = CGFloat(state.startScale)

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
                let row = state.targets.metricRects.values.filter { abs($0.x - target.x) < 1 && $0.y < target.y - 1 }.count
                let startRect = Rect2D(slot.left, slot.centerY - 18 * s, slot.width, 38 * s)
                let rect = Self.cardFlightRect(start: startRect, target: target, row: row,
                                               schematic: state.targets.schematicRect,
                                               bezel: state.bezel().rect, t: t)
                if effectiveImplantBlend > 0.01 && t > 0.65 {
                    SwiftalImplantCell.drawBlended(&out, frame: rect, id: id, metric: display, label: label,
                                                   fault: fault, metricActive: active,
                                                   implant: implant, implantActive: implantActive,
                                                   focused: false, theme: state.theme, options: options,
                                                   detail: detail, blend: effectiveImplantBlend)
                } else {
                    SwiftalMetricCell.drawInterpolated(&out,
                                                       rect: rect,
                                                       compactWidth: slot.width,
                                                       xray: xray, cellCount: state.hud.cells.count, showUpload: state.hud.showUpload,
                                                       hudCell: hudCell, expandedFrame: target, id: id, metric: display,
                                                       label: label, fault: fault, active: active,
                                                       theme: state.theme, options: options, detail: detail,
                                                       t: t, startScale: state.startScale)
                }
            } else if !shared, nonSharedAlpha > 0.01 {
                let grow = SwiftalSharedComponents.lerp(0.92, 1.0, nonSharedAlpha)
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
        let alpha = 1 - SwiftalSharedComponents.smoothstep(0, 0.14, t)
        guard alpha > 0.01, hudGeo.telemetryWidth > 0, !state.hud.telemetry.isEmpty else { return }
        SwiftalOverlayHUDView.telemetryPill(&out, presentation: state.hud, telemetry: state.hud.telemetry,
                                            width: hudGeo.telemetryWidth, end: hudGeo.footerRight,
                                            centerY: hudGeo.footerY, badgeWidth: hudGeo.badgeWidth,
                                            options: state.theme.options, alpha: alpha, scale: state.startScale)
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
    /// Hover-bloom scale carried into an expand flight (`1.0` at rest or collapse).
    var startScale: Float = 1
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

    let onUpdate: @Sendable (UpdateNotice) -> Void

    init(layer: SwiftalDeckLayer, panel: SwiftalMainPanelView?, onOpenPanel: @escaping @Sendable () -> Void = {},
         onUpdate: @escaping @Sendable (UpdateNotice) -> Void = { _ in }) {
        self.layer = layer
        self.panel = panel
        self.onOpenPanel = onOpenPanel
        self.onUpdate = onUpdate
    }

    /// The flight state, or `nil` at rest (or without a HUD to fly from).
    static func morph(_ layer: SwiftalDeckLayer, panel state: SwiftalPanelState) -> SwiftalMorphState? {
        guard layer.isFlying, let hud = layer.hud, let targets = layer.targets else { return nil }
        return SwiftalMorphState(hud: hud.presentation, panel: state.data, theme: state.theme, corner: layer.corner,
                                 hudRectInPanel: layer.hudRectInPanel, targets: targets,
                                 fanRotors: state.fanRotors.isEmpty ? hud.fanRotors : state.fanRotors,
                                 selectedMetric: state.selectedMetric, selectedImplant: state.selectedImplant,
                                 implantBlend: state.implantBlend,
                                 startScale: layer.startScale,
                                 progress: SwiftalSharedComponents.clamp01(layer.expansion),
                                 update: state.altUpdate,
                                 landing: state.altUpdate?.signalPhase == nil ? nil : state.updatePose())
    }

    var body: some SwiftalView {
        content
    }

    /// HIS keeps the board at its native size. The sheet recedes under it and
    /// the original board settles at the HUD corner, without passing through SYS.
    private func historyFlight(_ panel: SwiftalMainPanelView, _ hud: SwiftalOverlayState,
                               _ morph: SwiftalMorphState) -> AnySwiftalView {
        let state = panel.state
        let full = morph.panelBounds
        let t = morph.geometry
        let paper = SwiftalSharedComponents.lerpRect(layer.hudRectInPanel, full, t)
        let shared = state.isHistoryScreen && state.hasAnatomy
        let width = state.historyWidth
        let destination = Rect2D(x: full.width - Float(S.panelInset) - width, y: HistorySheet.stageTop,
                                 width: width, height: HistorySheet.stageHeight)
        let frame = SwiftalSharedComponents.lerpRect(layer.hudRectInPanel, destination, t)
        let alpha = SwiftalSharedComponents.smoothstep(0.47, 0.96, t)
        let deviceAlpha: Float = shared ? 1 : 1 - SwiftalSharedComponents.smoothstep(0.12, 0.52, t)
        var device = hud
        device.update = nil
        device.availableWidth = CGFloat(frame.width)
        return AnySwiftalView(ZStack(alignment: .topLeading) {
            Canvas(size: full.size) { _, out in
                out.roundedRect(paper, fill: HistorySheet.paper.opacity(min(1, 2 * t)), cornerRadius: 12)
            }
            panel.inert(true).opacity(alpha)
            if deviceAlpha > 0 {
                SwiftalOverlayHUDView(state: device, historyLift: hud.historyLift * (1 - t))
                    .inert(true).opacity(deviceAlpha)
                    .padding(EdgeInsets(top: frame.y, leading: frame.x))
                    .zIndex(2)
            }
        }.frame(width: full.width, height: full.height))
    }

    private var content: AnySwiftalView {
        if let hud = layer.hud, layer.isCompact || panel == nil {
            return AnySwiftalView(SwiftalOverlayHUDView(state: hud, onOpenPanel: onOpenPanel, onUpdate: onUpdate))
        }
        guard let panel else { return AnySwiftalView(Canvas { _, _ in }) }
        let width = Float(panel.state.size.width), height = Float(panel.state.size.height)
        let morph = Self.morph(layer, panel: panel.state)
        if let morph, let hud = layer.hud, hud.presentation.historyBoard != nil {
            return historyFlight(panel, hud, morph)
        }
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
