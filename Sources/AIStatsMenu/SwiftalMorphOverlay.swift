import AppKit
import QuartzCore
import StatsCore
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
        let fallbackHeader = Rect2D(x: inset, y: inset, width: contentWidth, height: 66)
        let columns = MacAnatomyLayout.columns(for: CGFloat(contentWidth))
        let stageTop = inset + 66 + Float(S.sectionGap) + Float(S.xs)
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
    let bounds: Rect2D
    let schematicRect: Rect2D?
    let gaugeRect: Rect2D
    let gaugeBarRects: [Rect2D]
    let metricRects: [MetricID: Rect2D]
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

        var bars: [Rect2D] = []
        bars.reserveCapacity(7)
        for i in 0..<7 {
            let top = y + CGFloat(13 - i * 5 + (i > 4 ? 1 : 0))
            bars.append(Rect2D(ox + x + 3, oy + top, 9, 3))
        }
        let gaugeRect = Rect2D(ox + x, oy + y - 16, 15, 34)

        let start = x + (xray ? 16 : 22)
        let reserved = xray ? 0 : badgeWidth
        var metricRects: [MetricID: Rect2D] = [:]
        if !p.cells.isEmpty {
            let cellW = (right - reserved - start) / CGFloat(p.cells.count)
            for (index, cell) in p.cells.enumerated() {
                if let id = MetricID(rawValue: cell.metric.rawValue) {
                    let left = start + CGFloat(index) * cellW
                    metricRects[id] = Rect2D(ox + left, oy + y - 18, cellW, 38)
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

        return HUDElementGeometry(bounds: hudRect, schematicRect: schematicRect, gaugeRect: gaugeRect,
                                  gaugeBarRects: bars, metricRects: metricRects, telemetryRect: telemetryRect)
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
    /// `0.0` = HUD at rest, `1.0` = full 0.5s hover bloom before morph begins.
    var bloom: Float = 0
    /// `0.0` = HUD (at current bloom), `1.0` = full Main Panel layout.
    var progress: Float = 0
}

/// Shared-element GPU morph stage: smoothly interpolates the outer card, Mac X-Ray chassis
/// (with continuously spinning GPU fan rotors), 7-segment strain gauge, and each matching
/// metric cell directly into their exact Main Panel slot coordinates.
struct SwiftalMorphView: SwiftalView {
    let state: SwiftalMorphState
    private static let maxBloomScale: Float = 1.07

    var body: some SwiftalView {
        Canvas(size: state.targets.panelSize) { _, out in
            draw(&out)
        }
        .frame(width: state.targets.panelSize.width, height: state.targets.panelSize.height)
    }

    private func draw(_ out: inout PrimitiveEmitter) {
        let t = clamp01(state.progress)
        let bloom = clamp01(state.bloom)
        let panelSize = state.targets.panelSize
        let panelBounds = Rect2D(x: 0, y: 0, width: panelSize.width, height: panelSize.height)
        let bloomScale = 1 + (Self.maxBloomScale - 1) * bloom
        let startHUD = HUDElementGeometry.bloomedRect(state.hudRectInPanel, corner: state.corner,
                                                      scale: bloomScale, panelSize: panelSize)
        let hudGeo = HUDElementGeometry.compute(presentation: state.hud, hudRect: startHUD)
        let container = lerpRect(startHUD, panelBounds, t)

        // 1. Container card morphing seamlessly from HUD pill/card to 12pt bezelless panel.
        let radius = lerp(Float(state.hud.style.cornerRadius), Float(MainPanelWindow.cornerRadius), t)
        let hudFill = state.theme.options.gutterEffects ? state.hud.tint.rgba.opacity(0.78) : Ink.ground.rgba
        let fill = lerpColor(hudFill, Ink.ground.rgba, smoothstep(0.05, 0.55, t))
        let baseRimAlpha: Float = 0.35 + 0.50 * bloom * (1 - t)
        let rim = Ink.cyan.rgba.opacity(state.theme.options.increaseContrast ? 0.85 : baseRimAlpha)
        out.roundedRect(container, fill: fill, cornerRadius: radius,
                        border: rim, borderWidth: Float(state.theme.boundary),
                        glow: state.theme.options.gutterEffects ? (4 * bloom * (1 - t)) : 0)

        // Corner ticks fade out gently as the panel expands.
        let tickAlpha = 1 - smoothstep(0, 0.35, t)
        if tickAlpha > 0.01 {
            let tickColor = rim.opacity(tickAlpha)
            for dx: CGFloat in [-1, 1] {
                for dy: CGFloat in [-1, 1] {
                    let x = dx > 0 ? CGFloat(container.x) + 7.5 : CGFloat(container.maxX) - 7.5
                    let y = dy > 0 ? CGFloat(container.y) + 7.5 : CGFloat(container.maxY) - 7.5
                    out.trace([CGPoint(x: x + dx * 5, y: y), CGPoint(x: x, y: y), CGPoint(x: x, y: y + dy * 5)], tickColor, 1)
                }
            }
        }

        // 2. Shared Element #1: Mac X-Ray schematic + continuously spinning GPU fans.
        drawSchematic(&out, hudGeo: hudGeo, t: t)

        // 3. Shared Element #2: 7-segment strain gauge morphing into the panel's left gauge card.
        drawStrainGauge(&out, hudGeo: hudGeo, t: t)

        // 4. Shared Element #3: Individual metric cells flying directly into their Main Panel slot cards.
        drawMetrics(&out, hudGeo: hudGeo, t: t)

        // 5. HUD telemetry pill fades out early; yellow AISTATS header preview glides in late.
        drawTelemetryPill(&out, hudGeo: hudGeo, t: t)
        drawHeaderPreview(&out, container: container, t: t)
    }

    private func drawSchematic(_ out: inout PrimitiveEmitter, hudGeo: HUDElementGeometry, t: Float) {
        let target = state.targets.schematicRect
        let start = hudGeo.schematicRect ?? Rect2D(x: hudGeo.bounds.x + 8, y: hudGeo.bounds.y + 8,
                                                   width: max(48, hudGeo.bounds.height - 16),
                                                   height: max(48, hudGeo.bounds.height - 16))
        if hudGeo.schematicRect == nil && t < 0.08 { return }
        let rect = lerpRect(start, target, t)
        let scale = lerp(hudGeo.schematicRect == nil ? 0.45 : 0.5, 1.0, t)
        let layout = MacAnatomyLayout(state.panel.screen.hardware.formFactor)
        let readings = CutawayReadings(state.panel.screen, strain: state.panel.strain,
                                       options: state.theme.options, metrics: state.panel.metrics)
        let scene = SwiftalMacSchematic(layout: layout, readings: readings,
                                        selection: t > 0.55 ? state.selectedMetric : nil,
                                        options: state.theme.options,
                                        phase: state.theme.options.reduceMotion ? SparkGeometry.restingPhase : state.hud.sparkPhase,
                                        fanRotors: state.fanRotors,
                                        proceduralSparks: !state.theme.options.reduceMotion)
        scene.draw(&out, in: CGRect(x: CGFloat(rect.x), y: CGFloat(rect.y),
                                    width: CGFloat(rect.width), height: CGFloat(rect.height)),
                   scale: scale, showLeaders: t > 0.68, miniatureFillAlpha: 1 - t)
    }

    private func drawStrainGauge(_ out: inout PrimitiveEmitter, hudGeo: HUDElementGeometry, t: Float) {
        let target = state.targets.gaugeRect
        let frame = lerpRect(hudGeo.gaugeRect, target, t)
        let strain = state.panel.strain
        let ink = strain.tier.ink.rgba
        let cardAlpha = smoothstep(0.15, 0.72, t)
        if cardAlpha > 0.01 {
            out.chamferRect(frame, cut: 5, fill: Ink.surface.rgba.opacity(cardAlpha),
                            border: ink.opacity(cardAlpha), borderWidth: Float(state.theme.boundary))
        }
        let lit = SwiftalMacAnatomySection.litSegments(strain.score)
        let targetPitch = (target.height - 44) / 7
        for i in 0..<7 {
            let startBar = hudGeo.gaugeBarRects[i]
            let endBar = Rect2D(x: target.x + 5, y: target.y + 22 + Float(6 - i) * targetPitch,
                                width: target.width - 10, height: max(2, targetPitch - 3))
            let bar = lerpRect(startBar, endBar, t)
            let litColor: Ink = i >= 5 ? .danger : (i == 4 ? .yellow : .cyan)
            let hudColor: Ink = strain.tier == .cyberpsychosis ? .danger : strain.tier == .elevated ? .amber : .cyan
            let color = i < lit ? lerpColor(hudColor.rgba, litColor.rgba, t) : Ink.track.rgba
            out.roundedRect(bar, fill: color,
                            border: (i >= 5 && cardAlpha > 0.2) ? Ink.danger.rgba.opacity(cardAlpha) : .clear,
                            borderWidth: i >= 5 ? 1 : 0)
        }
        let labelAlpha = smoothstep(0.40, 0.85, t)
        if labelAlpha > 0.01 {
            out.label(strain.tier.tag, Rect2D(x: frame.x, y: frame.y + 5, width: frame.width, height: 14),
                      FontSpec(size: 8, weight: .bold, monospaced: true), ink.opacity(labelAlpha))
            out.label(String(strain.score), Rect2D(x: frame.x, y: frame.maxY - 20, width: frame.width, height: 16),
                      .caption, ink.opacity(labelAlpha))
        }
    }

    private func drawMetrics(_ out: inout PrimitiveEmitter, hudGeo: HUDElementGeometry, t: Float) {
        let cellByID: [MetricID: StatusMetricCell] = Dictionary(
            uniqueKeysWithValues: state.hud.cells.compactMap { cell in
                MetricID(rawValue: cell.metric.rawValue).map { ($0, cell) }
            }
        )
        let cardAlpha = smoothstep(0.18, 0.72, t)
        let nonSharedAlpha = smoothstep(0.38, 0.90, t)

        for id in MetricID.allCases {
            guard let target = state.targets.metricRects[id],
                  let display = state.panel.display(id) else { continue }
            let fault = state.panel.slotFault(id)
            let ink = id.ink(display, fault).rgba
            let active = id == state.selectedMetric
            let label = state.panel.label(id)

            if let startRect = hudGeo.metricRects[id], let hudCell = cellByID[id] {
                // Shared metric: flies directly from its HUD cell to its Main Panel slot card.
                let rect = lerpRect(startRect, target, t)
                if cardAlpha > 0.01 {
                    out.chamferRect(rect, cut: Float(S.smallChamfer),
                                    fill: Ink.surface.rgba.opacity(cardAlpha),
                                    border: ink.opacity(cardAlpha * (active || fault != .none ? 1 : 0.55)),
                                    borderWidth: active ? 2 : Float(state.theme.boundary))
                }
                let inset: Float = lerp(2, rect.width < 90 ? 4 : 7, t)
                let innerX = rect.x + inset
                let innerW = max(12, rect.width - 2 * inset)
                let tagText = (t > 0.5 && active ? "▸" : "") + label.tag + (t < 0.5 && hudCell.fault != .none ? "!" : "")
                let tagSize = lerp(9, 10, t)
                out.text(tagText,
                         frame: Rect2D(x: innerX, y: rect.y + lerp(0, 6, t), width: innerW, height: 15),
                         font: FontSpec(family: "Orbitron-Bold", size: tagSize, tracking: 0.5),
                         color: ink, alignment: t < 0.35 ? .center : .leading)

                let valueText = t < 0.45
                    ? (hudCell.available ? hudCell.compactPixelValue : "—")
                    : (display.compactReading ?? display.reading)
                let valueSize = lerp(13, id == .network || !display.available ? 12 : 16, t)
                let valueColor = lerpColor(hudCell.fault == .none ? Ink.text.rgba : ink, ink, t)
                out.text(valueText,
                         frame: Rect2D(x: innerX, y: rect.y + lerp(12, 22, t), width: innerW, height: 22),
                         font: FontSpec(family: "JetBrainsMono-Bold", size: valueSize, monospaced: true),
                         color: valueColor, alignment: t < 0.35 ? .center : .leading)

                let bar = Rect2D(x: innerX, y: rect.maxY - lerp(5, 10, t), width: innerW, height: 3)
                out.roundedRect(bar, fill: Ink.track.rgba)
                if let fraction = display.fraction {
                    var filled = bar
                    filled.width *= Float(MotionMath.clamp(fraction))
                    if filled.width > 0 { out.roundedRect(filled, fill: ink) }
                }
            } else if nonSharedAlpha > 0.01 {
                // Slots not shown in the compact HUD emerge smoothly in place.
                let grow = lerp(0.88, 1.0, nonSharedAlpha)
                let w = target.width * grow, h = target.height * grow
                let rect = Rect2D(x: target.x + (target.width - w) * 0.5,
                                  y: target.y + (target.height - h) * 0.5,
                                  width: w, height: h)
                out.chamferRect(rect, cut: Float(S.smallChamfer),
                                fill: Ink.surface.rgba.opacity(nonSharedAlpha),
                                border: ink.opacity(nonSharedAlpha * (active ? 1 : 0.55)),
                                borderWidth: active ? 2 : Float(state.theme.boundary))
                let inset: Float = rect.width < 90 ? 4 : 7
                let x = rect.x + inset, innerW = max(12, rect.width - 2 * inset)
                out.text((active ? "▸" : "") + label.tag,
                         frame: Rect2D(x: x, y: rect.y + 6, width: innerW, height: 15),
                         font: .caption, color: ink.opacity(nonSharedAlpha))
                out.text(display.compactReading ?? display.reading,
                         frame: Rect2D(x: x, y: rect.y + 22, width: innerW, height: 22),
                         font: FontSpec(family: "JetBrainsMono-Bold", size: id == .network ? 12 : 16, monospaced: true),
                         color: ink.opacity(nonSharedAlpha))
            }
        }
    }

    private func drawTelemetryPill(_ out: inout PrimitiveEmitter, hudGeo: HUDElementGeometry, t: Float) {
        let alpha = 1 - smoothstep(0, 0.35, t)
        guard alpha > 0.01, let pill = hudGeo.telemetryRect, !state.hud.telemetry.isEmpty else { return }
        out.roundedRect(pill, fill: Ink.ground.rgba.opacity(0.82 * alpha), cornerRadius: 5,
                        border: Ink.cyan.rgba.opacity(0.45 * alpha), borderWidth: 1)
        out.text(state.hud.telemetry, frame: pill,
                 font: FontSpec(family: "JetBrainsMono-Bold", size: 9.5, monospaced: true),
                 color: Ink.text.rgba.opacity(alpha), alignment: .center)
    }

    private func drawHeaderPreview(_ out: inout PrimitiveEmitter, container: Rect2D, t: Float) {
        let alpha = smoothstep(0.35, 0.85, t)
        guard alpha > 0.01 else { return }
        let target = state.targets.headerRect
        let yOffset = (1 - alpha) * 14
        let bar = Rect2D(x: target.x, y: max(container.y + 6, target.y - yOffset),
                         width: min(target.width, max(40, container.width - 2 * Float(S.panelInset))), height: 42)
        out.chamferRect(bar, cut: 12, fill: Ink.yellow.rgba.opacity(alpha))
        out.text("AISTATS", frame: Rect2D(x: bar.x + 12, y: bar.y + 8, width: 128, height: 28),
                 font: FontSpec(family: "Orbitron-Black", size: 21, tracking: 1),
                 color: Ink.ground.rgba.opacity(alpha))
    }

    private func clamp01(_ v: Float) -> Float { max(0, min(1, v)) }
    private func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
    private func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let u = clamp01((x - edge0) / max(1e-5, edge1 - edge0))
        return u * u * (3 - 2 * u)
    }
    private func lerpRect(_ a: Rect2D, _ b: Rect2D, _ t: Float) -> Rect2D {
        Rect2D(x: lerp(a.x, b.x, t), y: lerp(a.y, b.y, t),
               width: lerp(a.width, b.width, t), height: lerp(a.height, b.height, t))
    }
    private func lerpColor(_ a: ColorRGBA, _ b: ColorRGBA, _ t: Float) -> ColorRGBA {
        ColorRGBA(r: lerp(a.r, b.r, t), g: lerp(a.g, b.g, t), b: lerp(a.b, b.b, t), a: lerp(a.a, b.a, t))
    }
}

/// Drives a smooth 60–120 Hz shared-element morph (`bloom` or `progress`) on a temporary
/// `SwiftalHostView` layered over the real interactive Main Panel, retiring all GPU resources on finish.
@MainActor
final class SwiftalMorphController: NSObject {
    private(set) var hostView: SwiftalHostView?
    private var signal: Signal<SwiftalMorphState>?
    private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0
    private var fromBloom: Float = 0
    private var toBloom: Float = 0
    private var fromProgress: Float = 0
    private var toProgress: Float = 0
    private var crossfadePanel: (() -> SwiftalHostView?)?
    private var completion: (() -> Void)?
    private var isMorphPhase = false

    deinit {
        displayLink?.invalidate()
    }

    func prepare(in container: NSView, state: SwiftalMorphState) -> SwiftalHostView? {
        if let existing = hostView, existing.superview === container, let signal {
            signal.value = state
            existing.frame = container.bounds
            container.addSubview(existing, positioned: .above, relativeTo: nil)
            return existing
        }
        teardown()
        let sig = Signal(state)
        do {
            let host = try SwiftalHostView(clearColor: .clear, context: SwiftalMetalContext.shared()) {
                SwiftalMorphView(state: sig.value)
            }
            host.frame = container.bounds
            host.autoresizingMask = [.width, .height]
            host.wantsLayer = true
            host.layer?.cornerRadius = MainPanelWindow.cornerRadius
            host.layer?.masksToBounds = true
            host.frameRatePolicy = .capped(120)
            container.addSubview(host, positioned: .above, relativeTo: nil)
            _ = host.engine.buildSceneSync()
            self.hostView = host
            self.signal = sig
            return host
        } catch {
            NSLog("Cannot initialize Swiftal morph overlay: %@", error.localizedDescription)
            return nil
        }
    }

    /// Animates `bloom` (0.5s hover growth) or `progress` (shared-element morph in/out).
    func animate(on window: NSWindow, duration: CFTimeInterval,
                 bloom toBloom: Float, progress toProgress: Float,
                 isMorphPhase: Bool,
                 panelHost: (() -> SwiftalHostView?)? = nil,
                 completion: @escaping () -> Void) {
        stopDisplayLink()
        guard let signal, let host = hostView else { completion(); return }
        let current = signal.peek()
        self.fromBloom = current.bloom
        self.toBloom = toBloom
        self.fromProgress = current.progress
        self.toProgress = toProgress
        self.duration = max(0.01, duration)
        self.startTime = CACurrentMediaTime()
        self.isMorphPhase = isMorphPhase
        self.crossfadePanel = panelHost
        self.completion = completion
        host.layer?.opacity = 1
        applyCrossfade(progress: current.progress)

        let link = window.displayLink(target: self, selector: #selector(step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let signal else { stopDisplayLink(); return }
        let raw = min(1.0, max(0.0, (CACurrentMediaTime() - startTime) / duration))
        let u = Float(raw)
        // Smooth ease-out cubic for expansion & bloom; smooth ease-in-out for reverse collapse.
        let eased: Float = toProgress < fromProgress
            ? (u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2)
            : (1 - pow(1 - u, 3))
        var next = signal.peek()
        next.bloom = fromBloom + (toBloom - fromBloom) * eased
        next.progress = fromProgress + (toProgress - fromProgress) * eased
        signal.value = next
        if isMorphPhase { applyCrossfade(progress: next.progress) }

        if raw >= 1.0 {
            let done = completion
            stopDisplayLink()
            done?()
        }
    }

    private func applyCrossfade(progress p: Float) {
        guard let panelView = crossfadePanel?() else { return }
        // Panel fades in over the final 35% once shared elements have nearly arrived at exact slots;
        // morph overlay fades out over the final 22% for a crisp, ghost-free handoff.
        let panelAlpha = smoothstep(0.62, 1.0, p)
        let morphAlpha = 1 - smoothstep(0.78, 1.0, p)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panelView.layer?.opacity = panelAlpha
        hostView?.layer?.opacity = morphAlpha
        CATransaction.commit()
    }

    private func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let u = max(0, min(1, (x - a) / max(1e-5, b - a)))
        return u * u * (3 - 2 * u)
    }

    func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        completion = nil
    }

    func teardown() {
        stopDisplayLink()
        crossfadePanel = nil
        if let host = hostView {
            hostView = nil
            host.retire()
        }
        signal = nil
    }
}
