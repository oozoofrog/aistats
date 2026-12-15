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
                                  metricSlots: metricSlots, telemetryRect: telemetryRect)
    }

    /// Converts AppKit bottom-up screen rects into Swiftal top-down coordinates inside `panelFrame`.
    static func hudRectInPanel(hudFrame: CGRect, panelFrame: CGRect) -> Rect2D {
        Rect2D(x: Float(hudFrame.minX - panelFrame.minX),
               y: Float(panelFrame.maxY - hudFrame.maxY),
               width: Float(hudFrame.width),
               height: Float(hudFrame.height))
    }

    /// Expands `hudRect` away from `corner` by `scale` while staying clamped inside `panelSize`.
    static func bloomedRect(_ hudRect: Rect2D, corner: OverlayCorner, scale: Float, panelSize: Size2D) -> Rect2D {
        let s = max(1, scale)
        let nw = min(panelSize.width, hudRect.width * s)
        let nh = min(panelSize.height, hudRect.height * s)
        let nx: Float
        let ny: Float
        switch corner {
        case .bottomRight:
            nx = hudRect.maxX - nw
            ny = hudRect.maxY - nh
        case .topRight:
            nx = hudRect.maxX - nw
            ny = hudRect.y
        case .bottomLeft:
            nx = hudRect.x
            ny = hudRect.maxY - nh
        case .topLeft:
            nx = hudRect.x
            ny = hudRect.y
        }
        return Rect2D(x: max(0, min(nx, panelSize.width - nw)),
                      y: max(0, min(ny, panelSize.height - nh)),
                      width: nw, height: nh)
    }

    /// Expands an AppKit bottom-up `hudFrame` away from `corner` by `scale`, clamped inside `visibleFrame`.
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
    /// `0.0` = compact Overlay HUD layout, `1.0` = expanded Main Panel layout.
    var progress: Float = 0
    /// Layer scale of the bloomed HUD at handoff (`OverlayHost.bloomScale`), so radius, border and brackets
    /// continue from exactly what was on screen.
    var handoffBloomScale: Float = 1

    var panelBounds: Rect2D { Rect2D(x: 0, y: 0, width: targets.panelSize.width, height: targets.panelSize.height) }

    /// The single bezel of the morph: the bloomed HUD bezel at `0`, the resting Main Panel bezel at `1`.
    func bezel(at t: Float? = nil) -> SwiftalBezelFrame.Style {
        let hudStyle = SwiftalBezelFrame.hud(rect: hudRectInPanel, presentation: hud, theme: theme,
                                             bloomScale: handoffBloomScale)
        let panelStyle = SwiftalBezelFrame.panel(rect: panelBounds, strain: panel.strain, theme: theme)
        return SwiftalBezelFrame.interpolated(hudStyle, panelStyle, t ?? progress)
    }

    func containerRect() -> (rect: Rect2D, cornerRadius: Float) {
        let style = bezel()
        return (style.rect, style.cornerRadius)
    }

    /// Opacity of the veil (the bezel fill drawn again above the panel's non-shared content) and of the backdrop
    /// under the panel. Together they composite to exactly the interpolated bezel fill.
    func fillLayers(at t: Float? = nil) -> (backdrop: Float, veil: Float) {
        let t = SwiftalSharedComponents.clamp01(t ?? progress)
        let a = bezel(at: t).fill.a
        let veil = a * (1 - SwiftalSharedComponents.smoothstep(0.45, 0.88, t))
        guard a < 0.999, veil < 0.999 else { return (1, veil) }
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
            SwiftalMainPanelView.drawGrid(&out, frame: state.panelBounds, theme: state.theme, animated: !state.theme.options.reduceMotion,
                                          pinnedPhase: nil, rounded: true, alpha: gridAlpha)
        }
    }
}

/// Unified shared-element morph layer: renders the exact same `SwiftalMacSchematic`,
/// `SwiftalStrainGauge`, and `SwiftalMetricCell` components shared by Overlay HUD and Main Panel,
/// interpolating them directly from HUD positions to Main Panel slots while the real Main Panel
/// reveals beneath through a synchronized rounded aperture mask.
struct SwiftalMorphView: SwiftalView {
    let state: SwiftalMorphState

    var body: some SwiftalView {
        Canvas(size: state.targets.panelSize) { _, out in
            draw(&out)
        }
        .frame(width: state.targets.panelSize.width, height: state.targets.panelSize.height)
        .zIndex(10)
    }

    private func draw(_ out: inout PrimitiveEmitter) {
        let t = SwiftalSharedComponents.clamp01(state.progress)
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

        // 2. Shared Component #1: Mac X-Ray schematic + continuously spinning GPU fans.
        drawSchematic(&out, hudGeo: hudGeo, t: t)

        // 3. Shared Component #2: 7-segment strain gauge (identical code as HUD & Main Panel).
        SwiftalStrainGauge.drawInterpolated(&out,
                                            compactOriginX: hudGeo.gaugeOriginX,
                                            compactOriginY: hudGeo.gaugeOriginY,
                                            compactBounds: hudGeo.gaugeBounds,
                                            expandedFrame: state.targets.gaugeRect,
                                            strain: state.panel.strain,
                                            theme: state.theme,
                                            options: options,
                                            t: t)

        // 4. Shared Component #3: Individual metric cells (identical code as HUD & Main Panel).
        drawMetrics(&out, hudGeo: hudGeo, options: options, detail: detail, t: t)

        // 5. Compact telemetry pill fades out smoothly as the panel's inspector reveals beneath.
        drawTelemetryPill(&out, hudGeo: hudGeo, t: t)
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
                                        externalDevices: state.panel.screen.externalDevices)
        scene.draw(&out, in: CGRect(x: CGFloat(rect.x), y: CGFloat(rect.y),
                                    width: CGFloat(rect.width), height: CGFloat(rect.height)),
                   scale: scale, showLeaders: t > 0.72, miniatureFillAlpha: 1 - t)
    }

    private func drawMetrics(_ out: inout PrimitiveEmitter, hudGeo: HUDElementGeometry,
                             options: DisplayOptions, detail: ColorRGBA, t: Float) {
        let cellByID: [MetricID: StatusMetricCell] = Dictionary(
            uniqueKeysWithValues: state.hud.cells.compactMap { cell in
                MetricID(rawValue: cell.metric.rawValue).map { ($0, cell) }
            }
        )
        let xray = state.hud.style == .xray
        let nonSharedAlpha = SwiftalSharedComponents.smoothstep(0.35, 0.90, t)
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
            } else if nonSharedAlpha > 0.01 {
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

/// Drives a 60–120 Hz shared-element morph (`0 ↔ 1`) directly inside the live Main Panel's
/// single `SwiftalHostView` (zero z-order conflict, zero extra Metal surface) while applying
/// a synchronized rounded aperture `CAShapeLayer` mask around the expanding panel container.
@MainActor
final class SwiftalMorphController: NSObject {
    private var signal: Signal<SwiftalMorphState?>?
    private var displayLink: CADisplayLink?
    private var maskLayer: CAShapeLayer?
    private var startTime: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0
    private var fromProgress: Float = 0
    private var toProgress: Float = 0
    private var panelViewProvider: (() -> SwiftalHostView?)?
    private var completion: (() -> Void)?

    deinit {
        displayLink?.invalidate()
    }

    func animate(on window: NSWindow,
                 signal: Signal<SwiftalMorphState?>,
                 initialState: SwiftalMorphState,
                 duration: CFTimeInterval,
                 to toProgress: Float,
                 panelHost: @escaping () -> SwiftalHostView?,
                 completion: @escaping () -> Void) {
        stopDisplayLink()
        self.signal = signal
        self.fromProgress = initialState.progress
        self.toProgress = toProgress
        self.duration = max(0.01, duration)
        self.startTime = CACurrentMediaTime()
        self.panelViewProvider = panelHost
        self.completion = completion

        signal.value = initialState
        if let panelView = panelHost() {
            panelView.frameRatePolicy = .capped(120)
            _ = panelView.engine.buildSceneSync()
        }
        applyApertureMask(state: initialState)

        let link = window.displayLink(target: self, selector: #selector(step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let signal, var next = signal.peek() else { stopDisplayLink(); return }
        let raw = min(1.0, max(0.0, (CACurrentMediaTime() - startTime) / duration))
        let u = Float(raw)
        let eased: Float = toProgress < fromProgress
            ? (u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2)
            : (1 - pow(1 - u, 3))
        next.progress = fromProgress + (toProgress - fromProgress) * eased
        signal.value = next
        applyApertureMask(state: next)

        if raw >= 1.0 {
            let done = completion
            stopDisplayLink()
            done?()
        }
    }

    private func applyApertureMask(state: SwiftalMorphState) {
        guard let panelView = panelViewProvider?(), let layer = panelView.layer else { return }
        let (rect, radius) = state.containerRect()
        let panelH = state.targets.panelSize.height
        let flippedY = CGFloat(panelH - rect.maxY)
        let cgRect = CGRect(x: CGFloat(rect.x), y: flippedY, width: CGFloat(rect.width), height: CGFloat(rect.height))
        let mask = maskLayer ?? {
            let m = CAShapeLayer()
            maskLayer = m
            return m
        }()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.path = CGPath(roundedRect: cgRect, cornerWidth: CGFloat(radius), cornerHeight: CGFloat(radius), transform: nil)
        layer.mask = mask
        layer.opacity = 1
        CATransaction.commit()
    }

    func clearPanelMask() {
        if let panelView = panelViewProvider?() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panelView.layer?.mask = nil
            panelView.layer?.opacity = 1
            CATransaction.commit()
        }
        maskLayer = nil
    }

    func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        completion = nil
    }

    func teardown() {
        stopDisplayLink()
        signal?.value = nil
        signal = nil
        clearPanelMask()
        panelViewProvider = nil
    }
}
