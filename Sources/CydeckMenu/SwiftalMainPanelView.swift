import Foundation
import CydeckCore
import Swiftal

struct SwiftalProcessPanelState: Equatable, Sendable {
    var tab = ProcessTab.scan
    var metric = OriginMetric.cpu
    var alerts = false
    var thresholds: [OriginMetric: Double] = [:]
    var closedPanel = false
    var filter = "all"
    var expanded: Set<String> = ["agents", "unknown"]
    var selected: String?
    var requesting = false
    var alertMessage: String?
    var offerSettings = false

    var threshold: Double { ThresholdStepper.clamp(thresholds[metric] ?? metric.defaultThreshold, metric) }

    mutating func reveal(_ pid: Int32, token: String?, in tree: ProcessTree?) {
        tab = .trace
        selected = nil
        guard let tree, let token, token == tree.nodes[pid]?.startToken,
              let path = ProcessTreeRows.reveal(pid, in: tree, metric: metric) else { return }
        filter = "all"
        expanded.formUnion(path.expand)
        selected = path.select
    }
}

/// Interpolated values for the 11 panel screen transitions. `.settled` renders exactly the static
/// layout, so fixtures, snapshots and tests that never animate stay pixel-stable.
/// `PanelHost` drives every channel from one short-lived interpolation task.
struct SwiftalPanelTransitions: Equatable, Sendable {
    /// 1. Warning banner reveal `0...1`. `exitingWarnings` keeps the cleared texts alive while it collapses.
    var warningReveal: Float = 1
    var exitingWarnings: [String] = []
    /// 3. Slot selection crossfade `0...1` with a traveling energy dot along the selected leader.
    var selectionPulse: Float = 1
    var previousMetric: MetricID?
    var previousImplant: ImplantSlotID?
    /// Natural INTERNAL (`x`) and IMPLANTS (`y`) inspector heights while `implantBlend` moves (0 pt jump).
    var inspectorHeights: SIMD2<Float>?
    /// 4. Shared `metric.inspector` border morph from `inspectorColor` and a `+6 pt → 0` content settle.
    var inspectorTransition: Float = 1
    var inspectorColor: ColorRGBA?
    /// 5. Damped bar fills (`nil` entries use the live reading) and the smoothed PSY level `0...7`.
    var smoothedFractions: [MetricID: Float] = [:]
    var smoothedStrain: Float?
    /// 6. Sliding process tab chip position `0...2` (`nil` = resting on the selected tab) and content reveal.
    var processTabPosition: Float?
    var processTabReveal: Float = 1
    /// 7. TRACE disclosure / inspector reveal. Rows whose parent is `traceRevealParent` fade in.
    var traceReveal: Float = 1
    var traceRevealParent: String?
    /// 8. ORPHAN danger card slide-in.
    var orphanReveal: Float = 1
    /// 9. Settings drawer reveal. `settingsClosing` keeps the drawer drawn while it collapses.
    var settingsReveal: Float = 1
    var settingsClosing = false
    /// 10. GitHub star ink morph from `starFromColor` plus a one-shot GPU neon sweep.
    var starBlend: Float = 1
    var starFromColor: ColorRGBA?
    var starFlashEpoch: Double?
    /// Direction 3: decorative tag-only decode on tier entry (`0...1`, never numeric readouts).
    var tierScramble: Float = 1
    /// Direction 3: one-shot GPU EMP shockwave start on the shared `GPUMotionClock`.
    var empEpoch: Double?
    /// Sandevistan hue trail `0...0.85` while a mode, tab or morph transition is moving.
    var sandevistan: Float = 0

    static let settled = Self()

    var isSettled: Bool { self == Self.settled }

    /// True when only GPU-expiring one-shots remain (no CPU interpolation needed).
    var isInterpolationSettled: Bool {
        var copy = self
        copy.starFlashEpoch = nil
        copy.empEpoch = nil
        return copy == Self.settled
    }
}

struct SwiftalPanelState: Equatable, Sendable {
    var data: PanelData
    var theme = Theme()
    var size: CGSize
    var selectedMetric: MetricID = .cpu
    var anatomyMode: AnatomyMode = .internal
    var selectedImplant: ImplantSlotID = .dock
    var implantBlend: Float = 0
    var resultEpochs: [AgentTarget: Double] = [:]
    var fanRotors: [GPURotor] = []
    var showMenuBarOptions = false
    var processState = SwiftalProcessPanelState()
    var focusedID: String?
    var bootEpoch: Double?
    var pinnedBoot: Double?
    var pinnedPhase: Double?
    var standalone = false
    var bezelless = false
    var hideSharedElements = false
    var gitHubStarState: GitHubStarState = .idle
    var transitions = SwiftalPanelTransitions.settled
    // Swiftal resolves bodies on its own queue, outside the caller's task-local scope.
    var language = L10n.language

    var hasRoundedFrame: Bool { standalone || bezelless }

    var contentWidth: Float { Float(size.width - 2 * S.panelInset) }
    var animated: Bool { !theme.options.reduceMotion && pinnedPhase == nil }
    var readings: CutawayReadings {
        // The overlay's static fallback derives a blade step from revision. Panel fans
        // always have RPM rotors, so history writes must not change the cutaway.
        var screen = data.screen
        screen.revision = 0
        return CutawayReadings(screen, strain: data.strain, options: theme.options, metrics: data.metrics)
    }

    // A revision that only changes chart history goes directly to the GPU streams.
    static func == (lhs: Self, rhs: Self) -> Bool {
        let a = lhs.data, b = rhs.data
        return lhs.resultEpochs == rhs.resultEpochs && lhs.pinnedBoot == rhs.pinnedBoot
            && a.screen.registrations == b.screen.registrations && a.screen.agents == b.screen.agents
            && a.screen.recentCalls == b.screen.recentCalls && a.screen.recordingError == b.screen.recordingError
            && a.screen.menuBarOptions == b.screen.menuBarOptions && a.screen.overlayOptions == b.screen.overlayOptions
            && a.screen.overlayUnlocked == b.screen.overlayUnlocked && a.screen.soundEnabled == b.screen.soundEnabled
            && a.screen.crtEffectEnabled == b.screen.crtEffectEnabled && a.metrics == b.metrics
            && lhs.theme == rhs.theme && lhs.size == rhs.size
            && lhs.selectedMetric == rhs.selectedMetric && lhs.anatomyMode == rhs.anatomyMode
            && lhs.selectedImplant == rhs.selectedImplant && lhs.implantBlend == rhs.implantBlend
            && lhs.fanRotors == rhs.fanRotors
            && lhs.showMenuBarOptions == rhs.showMenuBarOptions && lhs.processState == rhs.processState
            && lhs.focusedID == rhs.focusedID && lhs.bootEpoch == rhs.bootEpoch && lhs.pinnedPhase == rhs.pinnedPhase
            && lhs.standalone == rhs.standalone && lhs.bezelless == rhs.bezelless
            && lhs.hideSharedElements == rhs.hideSharedElements && lhs.gitHubStarState == rhs.gitHubStarState
            && lhs.transitions == rhs.transitions && lhs.language == rhs.language && a.screen.hardware == b.screen.hardware
            && a.screen.launchAtLogin == b.screen.launchAtLogin && a.warnings == b.warnings
            && a.screen.topProcesses == b.screen.topProcesses && a.screen.terminations == b.screen.terminations
            && a.screen.tree?.observedAt == b.screen.tree?.observedAt
            && a.screen.orphans?.observedAt == b.screen.orphans?.observedAt
            && a.screen.orphans?.processes == b.screen.orphans?.processes
            && a.screen.externalDevices == b.screen.externalDevices
            && a.strain == b.strain && lhs.readings == rhs.readings
            && a.hardwareContext(lhs.selectedMetric) == b.hardwareContext(rhs.selectedMetric)
            && a.inspectorLines(lhs.selectedMetric) == b.inspectorLines(rhs.selectedMetric)
    }

    func effect(_ kind: GPUProceduralEffect, period: Double, pitch: Float = 0, stroke: Float = 0) -> GPUEffectDescriptor {
        GPUEffectDescriptor(kind: kind, parameters: SIMD4(pitch, stroke, 0, 0),
                            speed: animated ? Float(1 / period) : 0, phase: Float(pinnedPhase ?? 0))
    }
}

struct SwiftalPanelActions: Sendable {
    var onSelectMetric: @Sendable (MetricID) -> Void = { _ in }
    var onSelectAnatomyMode: @Sendable (AnatomyMode) -> Void = { _ in }
    var onSelectImplant: @Sendable (ImplantSlotID) -> Void = { _ in }
    var perform: @Sendable (AppModel.Action, AgentTarget) -> Void = { _, _ in }
    var confirm: @Sendable (AgentTarget) -> Void = { _ in }
    var refreshRegistrations: @Sendable () -> Void = {}
    var setMenuBarOptions: @Sendable (MenuBarOptions) -> Void = { _ in }
    var setOverlayOptions: @Sendable (OverlayHUDOptions) -> Void = { _ in }
    var toggleOverlayMoveMode: @Sendable () -> Void = {}
    var setCRT: @Sendable (Bool) -> Void = { _ in }
    var setSound: @Sendable (Bool) -> Void = { _ in }
    var openLoginItemsSettings: @Sendable () -> Void = {}
    var onStarGitHub: @Sendable () -> Void = {}
    var onClose: (@Sendable () -> Void)? = nil
    var onQuit: @Sendable () -> Void = {}
    var onProcessChange: @Sendable (SwiftalProcessPanelState) -> Void = { _ in }
    var onTerminateOrphan: @Sendable (OrphanReport.Row) -> Void = { _ in }
    var onToggleMenuBarOptions: @Sendable () -> Void = {}
    var onSetLaunchAtLogin: @Sendable (Bool) -> Void = { _ in }
}

/// Retain one pair per host. Ring writes notify the renderer independently of the view tree.
final class SwiftalPanelChartStreams: Sendable {
    let cpu = GPURingStream(capacity: AppModel.sparklineLength, maxValue: 100)
    let gpu = GPURingStream(capacity: AppModel.sparklineLength, maxValue: 100)

    init(_ screen: ScreenSnapshot) { update(screen) }

    func update(_ screen: ScreenSnapshot) {
        update(cpu, screen.cpuHistory)
        update(gpu, screen.gpuHistory)
    }

    private func update(_ stream: GPURingStream, _ history: [CPUPoint]) {
        stream.replace(with: history.suffix(AppModel.sparklineLength).lazy.map {
            $0.value.isFinite ? Float(min(100, max(0, $0.value))) : 0
        })
    }
}

struct SwiftalMainPanelView: SwiftalView {
    let state: SwiftalPanelState
    let actions: SwiftalPanelActions
    let streams: SwiftalPanelChartStreams
    let processes: SwiftalProcessController
    private let bootTime: Signal<Double>?
    private static let wordmark = "CYDECK"

    init(state: SwiftalPanelState, actions: SwiftalPanelActions = .init(), streams: SwiftalPanelChartStreams,
         processes: SwiftalProcessController? = nil) {
        self.state = state
        self.actions = actions
        self.processes = processes ?? SwiftalProcessController(state.processState, changed: actions.onProcessChange)
        self.streams = streams
        // Only the finite glyph substitutions change text. No recurring animation timer.
        guard state.animated, let epoch = state.bootEpoch else {
            bootTime = nil
            return
        }
        let start = max(0, GPUMotionClock.now() - epoch)
        let deadline = min(Motion.decode, Double(Self.wordmark.count) * Motion.letterDeadline)
        guard start < deadline else {
            bootTime = nil
            return
        }
        let elapsed = Signal(start)
        bootTime = elapsed
        let ticks = Array(stride(from: Motion.glyphInterval, to: deadline, by: Motion.glyphInterval)) + [deadline]
        for tick in ticks where tick > start {
            DispatchQueue.global().asyncAfter(deadline: .now() + tick - start) { [weak elapsed] in
                elapsed?.update { $0 = max($0, tick) }
            }
        }
    }

    @MainActor func makeHost(context: SwiftalMetalContext) throws -> SwiftalHostView {
        let host = try SwiftalHostView(root: self, clearColor: Ink.ground.rgba, context: context)
        host.allowsKeyboardFocus = true
        host.frame.size = state.size
        processes.attach(to: host) { state.data.screen.tree }
        return host
    }

    var body: some SwiftalView {
        L10n.withLocale(state.language.rawValue) { panel }
    }

    private var panel: AnySwiftalView {
        let size = Size2D(width: Float(state.size.width), height: Float(state.size.height))
        // One perspective window over the whole panel: the grid recedes to `z = -36`, the focal UI stays on
        // `z = 0` (pixel-locked under hover parallax), the Mac cutaway lives in the anatomy stage's own viewport.
        // Type-erased layers keep the generic view type shallow enough for worker-thread stacks to demangle.
        return AnySwiftalView(Viewport3D(id: PanelSpatial.viewportID, camera: PanelSpatial.panelCamera(size), depthBuffer: .automatic) {
            ZStack(alignment: .topLeading) {
                Canvas { frame, out in
                    // During a HUD ↔ Panel morph the morph layer owns the one bezel (fill, rim, brackets).
                    guard !state.hideSharedElements else { return }
                    SwiftalBezelFrame.drawFill(&out, bezel(frame))
                }
                .frame(width: size.width, height: size.height)
                Surface3D(id: PanelSpatial.gridLayer, transform: PanelSpatial.gridTransform(size)) {
                    Canvas { frame, out in
                        guard !state.hideSharedElements else { return }
                        Self.drawGrid(&out, frame: frame, theme: state.theme, animated: state.animated,
                                      pinnedPhase: state.pinnedPhase, rounded: state.hasRoundedFrame, alpha: 1)
                    }
                    .frame(width: size.width, height: size.height)
                }
                content
                if state.hasRoundedFrame {
                    // Above the header / footer bands (z-index 1), so the rim and its brackets stay whole.
                    Canvas { frame, out in
                        guard !state.hideSharedElements else { return }
                        SwiftalBezelFrame.drawRim(&out, bezel(frame))
                    }
                    .frame(width: size.width, height: size.height)
                    .zIndex(2)
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .frame(width: size.width, height: size.height))
    }

    /// Resting bezel of this panel; square and rimless for the popover drop-down.
    private func bezel(_ frame: Rect2D) -> SwiftalBezelFrame.Style {
        var style = SwiftalBezelFrame.panel(rect: frame, strain: state.data.strain, theme: state.theme)
        if !state.hasRoundedFrame { style.cornerRadius = 0 }
        return style
    }

    private var content: AnySwiftalView {
        let width = Float(state.size.width)
        let gap = Float(S.sectionGap), inset = Float(S.panelInset)
        return AnySwiftalView(VStack(spacing: 0) {
            header
                .padding(EdgeInsets(top: inset, bottom: gap))
                .frame(width: width)
                .background { band }
                .zIndex(1)
            Swiftal.ScrollView {
                VStack(spacing: Float(S.sectionGap)) {
                    if !state.data.warnings.isEmpty || !state.transitions.exitingWarnings.isEmpty { warnings }
                    if state.data.screen.sample != nil {
                        SwiftalMacAnatomySection(state: state, actions: actions, streams: streams)
                    } else {
                        Text(L10n.text("metric.loading")).foregroundColor(Ink.text.rgba)
                    }
                    if ProcessModule.isShown(state.data.screen) {
                        SwiftalProcessModuleView(panel: state, controller: processes, terminate: actions.onTerminateOrphan)
                    }
                    registrations
                    activity
                    settings
                }
                .padding(horizontal: Float(S.panelInset), vertical: Float(S.xs))
            }
            footer
                .padding(EdgeInsets(top: gap, bottom: inset))
                .frame(width: width)
                .background { band }
                .zIndex(1)
        }
        .frame(width: width, height: Float(state.size.height)))
    }

    /// Opaque backdrop of the header / footer bands: the panel fill and the grid exactly as they lie under the
    /// band, painted above the scroll content. Swiftal 0.8.0 does not intersect a `Surface3D` layer's clip with
    /// its enclosing `ScrollView` viewport, so the `anatomy.core` / `process.content` planes can render past the
    /// scroll edges; the bands cover that overdraw. (During a morph the morph backdrop owns the fill.)
    private var band: some SwiftalView {
        Canvas { frame, out in
            guard !state.hideSharedElements else { return }
            let panel = Rect2D(x: 0, y: 0, width: Float(state.size.width), height: Float(state.size.height))
            var local = PrimitiveEmitter(bounds: panel)
            SwiftalBezelFrame.drawFill(&local, bezel(panel))
            Self.drawGrid(&local, frame: panel, theme: state.theme, animated: state.animated,
                          pinnedPhase: state.pinnedPhase, rounded: state.hasRoundedFrame,
                          alpha: PanelSpatial.gridBrightness)
            out.emitTranslated(local, dx: 0, dy: 0, clip: frame)
        }
    }

    /// Oscilloscope grid, gutter shimmer and registration crosshairs (drawn on the `z = -36` stratum, and flat
    /// by the morph backdrop while it fades in). Outset so the edges stay covered under parallax.
    static func drawGrid(_ out: inout PrimitiveEmitter, frame: Rect2D, theme: Theme, animated: Bool,
                         pinnedPhase: Double?, rounded: Bool, alpha: Float) {
        let options = theme.options
        guard options.gutterEffects, alpha > 0.001 else { return }
        func effect(_ kind: GPUProceduralEffect, period: Double, pitch: Float = 0, stroke: Float = 0) -> GPUEffectDescriptor {
            GPUEffectDescriptor(kind: kind, parameters: SIMD4(pitch, stroke, 0, 0),
                                speed: animated ? Float(1 / period) : 0, phase: Float(pinnedPhase ?? 0))
        }
        let pad: Float = 4
        let outer = Rect2D(x: frame.x - pad, y: frame.y - pad, width: frame.width + 2 * pad, height: frame.height + 2 * pad)
        out.effect(effect(.grid, period: Motion.grid, pitch: Float(S.gridTile), stroke: 1),
                   in: outer, color: Ink.cyan.rgba.opacity(Float(FX.gridAlpha) * alpha),
                   cornerRadius: rounded ? 12 + pad : 0)
        for x in [frame.x + 2, frame.maxX - 8] {
            out.effect(effect(.shimmer, period: Motion.shimmer, pitch: Float(FX.shimmerLength)),
                       in: Rect2D(x: x, y: frame.y, width: 6, height: frame.height),
                       color: Ink.cyan.rgba.opacity(Float(FX.shimmerAlpha) * alpha))
        }
        // Registration crosshairs on a coarse lattice (visible only in the gutters between cards).
        let ink = Ink.cyan.rgba.opacity(0.16 * alpha)
        var y = frame.y + 60
        while y < frame.maxY - 20 {
            var x = frame.x + 70
            while x < frame.maxX - 20 {
                out.line(from: Point2D(x: x - 4, y: y), to: Point2D(x: x + 4, y: y), color: ink, width: 0.75, glow: 0)
                out.line(from: Point2D(x: x, y: y - 4), to: Point2D(x: x, y: y + 4), color: ink, width: 0.75, glow: 0)
                x += 120
            }
            y += 120
        }
    }

    private var header: some SwiftalView {
        let hardware = state.data.screen.hardware
        let model = hardware.modelName.uppercased()
        let chip = hardware.chipName.replacingOccurrences(of: "Apple ", with: "").uppercased()
        let badge = chip.isEmpty ? model : model + " · " + chip
        let title = L10n.text("section.system")
        let health = state.data.screen.sample == nil ? L10n.text("metric.loading") : state.data.strain.tier.label
        let status = health + " · ↻ \(Int(AppModel.refreshInterval))s"
        let elapsed = bootTime?.value ?? state.pinnedBoot ?? Motion.decode
        let wordmark = String(Self.wordmark.enumerated().map { MotionMath.decode($0.element, letter: $0.offset + 1, elapsed: elapsed) })
        let closeReserve: Float = state.standalone && actions.onClose != nil ? 30 : 0
        let systemTag = Self.scrambledTag("// SYSTEM  ", progress: state.transitions.tierScramble)
        return ZStack(alignment: .topTrailing) {
            Canvas { frame, out in
                let x = frame.x, y = frame.y, w = frame.width
                out.chamferRect(Rect2D(x: x, y: y, width: w, height: 42), cut: 12, fill: Ink.yellow.rgba)
                out.text(wordmark, frame: Rect2D(x: x + 12, y: y + 8, width: 128, height: 28),
                         font: FontSpec(family: "Orbitron-Black", size: 21, tracking: 1), color: Ink.ground.rgba)
                let box = Rect2D(x: x + 144, y: y + 9, width: max(40, w - 156 - closeReserve), height: 24)
                out.chamferRect(box, cut: 4, fill: Ink.ground.rgba)
                let font = FontSpec(size: 10, weight: .medium, monospaced: true)
                let fits = CoreTextMeasurer.shared.measure(badge, font: font).width <= box.width - 8
                out.emit(TextRun(text: fits ? badge : model, frame: box, font: font, color: Ink.yellow.rgba,
                                 alignment: .center, lineLimit: 1, truncationMode: .middle))
                out.text(systemTag + title, frame: Rect2D(x: x, y: y + 47, width: 140, height: 18),
                         font: FontSpec(size: 12, weight: .bold), color: Ink.cyan.rgba)
                out.fitted(status, Rect2D(x: x + 140, y: y + 47, width: w - 140, height: 18),
                         .caption, Ink.text.rgba, alignment: .trailing)
            }
            .frame(width: state.contentWidth, height: 66)
            .accessibility(identifier: "panel.header", label: "CYDECK, \(badge), \(title), \(status)", role: .header)
            if state.standalone, let onClose = actions.onClose {
                Canvas { frame, out in
                    out.chamferRect(frame, cut: 4, fill: Ink.ground.rgba)
                    let cx = frame.x + frame.width * 0.5, cy = frame.y + frame.height * 0.5, arm: Float = 4.2
                    out.line(from: Point2D(x: cx - arm, y: cy - arm), to: Point2D(x: cx + arm, y: cy + arm),
                             color: Ink.yellow.rgba, width: 1.8, glow: 0)
                    out.line(from: Point2D(x: cx + arm, y: cy - arm), to: Point2D(x: cx - arm, y: cy + arm),
                             color: Ink.yellow.rgba, width: 1.8, glow: 0)
                }
                .frame(width: 24, height: 24)
                .focusable(id: "panel.close", action: onClose)
                .cursor(.pointingHand)
                .accessibility(identifier: "panel.close", label: L10n.text("action.close"), role: .button)
                .padding(EdgeInsets(top: 9, trailing: 9))
            }
        }
        .frame(width: state.contentWidth, height: 66)
    }

    /// Label-only decode for decorative tags. Digits in the tag stay as-is and numeric readouts never pass here.
    static func scrambledTag(_ tag: String, progress: Float) -> String {
        guard progress < 1 else { return tag }
        let deadline = Double(tag.count) * Motion.letterDeadline
        let elapsed = Double(max(0, progress)) * deadline
        return String(tag.enumerated().map { index, character in
            character.isLetter ? MotionMath.decode(character, letter: index + 1, elapsed: elapsed) : character
        })
    }

    /// Natural height of the warning card, used only while it slides in or out.
    static func warningCardHeight(_ messages: [String], width: Float) -> Float {
        let body = FontSpec(size: 12)
        var height = Float(2 * S.cardInset) + Float(S.hazardHeight)
        for message in messages {
            let text = CoreTextMeasurer.shared.measure(message, font: body, maxWidth: width - 50).height
            let glyph = CoreTextMeasurer.shared.measure("⚠", font: .body).height
            height += Float(S.rowGap) + max(text, glyph)
        }
        return height
    }

    @Swiftal.ViewBuilder private var warnings: some SwiftalView {
        let reveal = SwiftalSharedComponents.clamp01(state.transitions.warningReveal)
        let messages = state.data.warnings.isEmpty ? state.transitions.exitingWarnings : state.data.warnings.map(\.text)
        let label = ([L10n.text("fault.warning")] + messages).joined(separator: ", ")
        if reveal >= 1 && !state.data.warnings.isEmpty {
            warningCard(messages)
                .accessibility(identifier: "panel.warnings", label: label, role: .group)
        } else {
            // Slides in from its top edge: the clip height grows while the card stays bottom-aligned.
            let height = Self.warningCardHeight(messages, width: state.contentWidth) * reveal
            warningCard(messages)
                .frame(width: state.contentWidth, height: max(0, height), alignment: .bottom)
                .clipped()
                .opacity(reveal)
                .accessibility(identifier: "panel.warnings", label: label, role: .group)
        }
    }

    private func warningCard(_ messages: [String]) -> some SwiftalView {
        let contrast = state.theme.options.increaseContrast
        return ChamferCard(cut: 12, fill: Ink.surface.rgba, border: Ink.amber.rgba,
                           borderWidth: Float(state.theme.boundary), glow: contrast ? 0 : 3) {
            VStack(alignment: .leading, spacing: Float(S.rowGap)) {
                Canvas { frame, out in
                    out.effect(state.effect(.stripes, period: Motion.hazard, pitch: 16, stroke: 8),
                               in: frame, color: Ink.amber.rgba.opacity(contrast ? 1 : 0.7))
                }.frame(width: state.contentWidth - 24, height: Float(S.hazardHeight))
                for message in messages {
                    HStack(alignment: .top, spacing: 6) {
                        Text("⚠").foregroundColor(Ink.amber.rgba)
                        Text(message).font(FontSpec(size: 12)).foregroundColor(Ink.text.rgba)
                            .frame(width: state.contentWidth - 50, alignment: .leading)
                    }
                }
            }.padding(Float(S.cardInset))
        }
    }
}
