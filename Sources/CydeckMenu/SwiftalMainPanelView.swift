import Foundation
import CydeckCore
import Swiftal

/// Causal Z-strata of the Main Panel. Depth is drill-down: the machine (`Z0 SYS`), the processes loading it
/// (`Z1 PROC`), and the agents that spawned them (`Z2 AGT`). Only the active stratum is ever mounted, so Tab focus,
/// accessibility and wheel scroll never reach an inactive one.
enum PanelStratum: String, CaseIterable, Sendable {
    case system, processes, agents

    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    /// Fixed compact rail tag (fits 320 pt in every language; the localized title goes to accessibility).
    var tag: String {
        switch self {
        case .system: "SYS"
        case .processes: "PROC"
        case .agents: "AGT"
        }
    }
    var depth: String { "Z\(index)" }
    var title: String { L10n.text("stratum." + rawValue) }
    var shortcut: String { "⌘\(index + 1)" }
    var focusID: String { "stratum." + rawValue }
    /// Scroll region of this stratum's local `ScrollView`; Swiftal keeps one offset per region.
    var scrollRegion: String { "stratum." + rawValue + ".scroll" }
    static let settingsScrollRegion = "stratum.cfg.scroll"

    /// One level up the causal chain (`Z2 → Z1 → Z0`).
    var parent: PanelStratum? {
        switch self {
        case .system: nil
        case .processes: .system
        case .agents: .processes
        }
    }

    /// `⌃Tab` / `⌃⇧Tab` cycling `SYS ↔ PROC ↔ AGT`.
    func cycled(_ delta: Int) -> PanelStratum {
        let all = Self.allCases
        return all[((index + delta) % all.count + all.count) % all.count]
    }

    /// Focus-ID prefixes owned by this stratum's body (the header rail, warning bar and footer belong to none).
    var focusPrefixes: [String] {
        switch self {
        case .system: ["metric.", "implant.", "panel.mode.", "glance.", "inspector."]
        case .processes: ["process.", "orphan."]
        case .agents: ["agent.", "client.", "call."]
        }
    }
    static let settingsFocusPrefixes = ["cydeck."]
}

/// One step of the causal drill-down, restored by `⌘[`.
struct PanelCrumb: Equatable, Sendable {
    var stratum: PanelStratum
    var selectedMetric: MetricID
    var process: SwiftalProcessPanelState
    var focusID: String?
}

extension PanelWarning {
    /// `L4`: the Z0 metric slot a pinned warning bar jumps to.
    var metric: MetricID {
        switch self {
        case .thermal: .cpu
        case .memory: .memory
        case .disk: .disk
        }
    }
}

extension MetricID {
    /// Per-process data behind a slot, if any. GPU, network and power have none, so they never offer a culprit jump.
    var originMetric: OriginMetric? {
        switch self {
        case .cpu: .cpu
        case .memory: .memory
        case .disk: .disk
        case .gpu, .network, .battery: nil
        }
    }
}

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
    /// 12. Causal Z-strata: the incoming stratum (or the returning one after CFG closes) rises from `z = -22`
    /// as this goes `0 → 1`. `stratumFrom` is the rail pill's start index while it glides (`nil` = no glide).
    var stratumReveal: Float = 1
    var stratumFrom: Float?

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
    var stratum: PanelStratum = .system
    /// `CFG` utility sheet (`⌘,`). While open it is the only mounted body, so Tab and VoiceOver stay inside it.
    var showSettingsSheet = false
    /// A causal drill-down breadcrumb exists (`‹` / `⌘[` steps back).
    var canGoBack = false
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
            && lhs.stratum == rhs.stratum && lhs.showSettingsSheet == rhs.showSettingsSheet
            && lhs.canGoBack == rhs.canGoBack && lhs.processState == rhs.processState
            && lhs.focusedID == rhs.focusedID && lhs.bootEpoch == rhs.bootEpoch && lhs.pinnedPhase == rhs.pinnedPhase
            && lhs.standalone == rhs.standalone && lhs.bezelless == rhs.bezelless
            && lhs.hideSharedElements == rhs.hideSharedElements && lhs.gitHubStarState == rhs.gitHubStarState
            && lhs.transitions == rhs.transitions && lhs.language == rhs.language && a.screen.hardware == b.screen.hardware
            && a.screen.launchAtLogin == b.screen.launchAtLogin && a.warnings == b.warnings
            && a.screen.topProcesses == b.screen.topProcesses && a.screen.terminations == b.screen.terminations
            && a.screen.agents == b.screen.agents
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
    /// `⚙` / `⌘,`: opens or closes the `CFG` utility sheet.
    var onToggleSettings: @Sendable () -> Void = {}
    var onSetLaunchAtLogin: @Sendable (Bool) -> Void = { _ in }
    /// Z-depth rail (`⌘1`–`⌘3`).
    var onSelectStratum: @Sendable (PanelStratum) -> Void = { _ in }
    /// `‹` / `⌘[`: one step back along the causal breadcrumb.
    var onBack: @Sendable () -> Void = {}
    /// `L1` and the SCAN glance: drill into `Z1/TRACE` at a pid (`metric` re-sorts the tree first).
    var onTraceProcess: @Sendable (Int32, String?, OriginMetric?) -> Void = { _, _, _ in }
    /// `L2`: TRACE origin → `Z2` agent row.
    var onJumpToAgent: @Sendable (AgentTarget) -> Void = { _ in }
    /// `L3`: agent row → `Z1/TRACE` filtered to its session.
    var onTraceAgent: @Sendable (AgentTarget) -> Void = { _ in }
    /// `L4`: pinned warning bar → `Z0` with the affected metric selected.
    var onWarningJump: @Sendable (PanelWarning) -> Void = { _ in }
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
            body(of: state.showSettingsSheet ? nil : state.stratum)
            footer
                .padding(EdgeInsets(top: gap, bottom: inset))
                .frame(width: width)
                .background { band }
                .zIndex(1)
        }
        .frame(width: width, height: Float(state.size.height)))
    }

    /// Height between the header and footer bands: the room every stratum (and the CFG sheet) gets.
    static func bodyHeight(panelHeight: Float) -> Float {
        let header = Float(S.panelInset + S.headerHeight + S.sectionGap)
        let footer = Float(S.sectionGap + S.buttonHeight + S.panelInset)
        return max(1, panelHeight - header - footer)
    }

    /// The single mounted body: the active stratum, or the CFG sheet (`nil`). While it rises (`reveal < 1`) it
    /// rides a `panel.stratum` plane from `z = -22`; settled it is flat (a `Surface3D` would not clip to the scroll
    /// viewport and costs a layer).
    private func body(of stratum: PanelStratum?) -> AnySwiftalView {
        let reveal = SwiftalSharedComponents.clamp01(stratum == nil ? state.transitions.settingsReveal
                                                                       : state.transitions.stratumReveal)
        let height = Self.bodyHeight(panelHeight: Float(state.size.height))
        let body: AnySwiftalView
        switch stratum {
        case .system?: body = systemStratum
        case .processes?: body = processStratum
        case .agents?: body = agentStratum
        case nil: body = settingsSheet
        }
        let framed = AnySwiftalView(body.frame(width: Float(state.size.width), height: height, alignment: .top))
        guard reveal < 1 else { return framed }
        return AnySwiftalView(Surface3D(id: PanelSpatial.stratumLayer,
                                        transform: PanelSpatial.stratumTransform(reveal: reveal,
                                                                                 panelHeight: Float(state.size.height))) {
            framed
        })
    }

    private func stratumScroll(_ region: String, @Swiftal.ViewBuilder _ content: () -> some SwiftalView) -> some SwiftalView {
        Swiftal.ScrollView(.vertical, id: region) {
            VStack(alignment: .leading, spacing: Float(S.sectionGap)) { content() }
                .padding(horizontal: Float(S.panelInset), vertical: Float(S.xs))
        }
    }

    /// `Z0 SYS`: warnings, the Mac anatomy (INTERNAL ↔ IMPLANTS) with its inspector, and the SCAN Top 3 glance.
    private var systemStratum: AnySwiftalView {
        AnySwiftalView(stratumScroll(PanelStratum.system.scrollRegion) {
            if !state.data.warnings.isEmpty || !state.transitions.exitingWarnings.isEmpty { warnings }
            if state.data.screen.sample != nil {
                SwiftalMacAnatomySection(state: state, actions: actions, streams: streams)
            } else {
                Text(L10n.text("metric.loading")).foregroundColor(Ink.text.rgba)
            }
            if !state.data.processRows.isEmpty { scanGlance }
        })
    }

    /// `Z1 PROC`: pinned sort + tabs; only the variable-length tab body scrolls.
    private var processStratum: AnySwiftalView {
        let module = SwiftalProcessModuleView(panel: state, controller: processes, terminate: actions.onTerminateOrphan,
                                              jumpToAgent: actions.onJumpToAgent)
        return AnySwiftalView(VStack(alignment: .leading, spacing: Float(S.rowGap)) {
            if !state.data.warnings.isEmpty { warningBar.padding(horizontal: Float(S.panelInset)) }
            if ProcessModule.isShown(state.data.screen) {
                module.pinned.padding(EdgeInsets(top: Float(S.xs), leading: Float(S.panelInset), trailing: Float(S.panelInset)))
                stratumScroll(PanelStratum.processes.scrollRegion) { module.scrolling }
            } else {
                stratumScroll(PanelStratum.processes.scrollRegion) {
                    Text(L10n.text("origin.loading")).font(FontSpec(size: 12)).foregroundColor(Ink.text.rgba)
                        .accessibility(identifier: "process.loading", label: L10n.text("origin.loading"), role: .staticText)
                }
            }
        })
    }

    /// `Z2 AGT`: agent targets (with live CPU `L3` jumps), other clients and recent calls.
    private var agentStratum: AnySwiftalView {
        AnySwiftalView(VStack(alignment: .leading, spacing: Float(S.rowGap)) {
            if !state.data.warnings.isEmpty { warningBar.padding(horizontal: Float(S.panelInset)) }
            stratumScroll(PanelStratum.agents.scrollRegion) {
                registrations
                activity
            }
        })
    }

    /// `CFG` utility sheet.
    private var settingsSheet: AnySwiftalView {
        AnySwiftalView(stratumScroll(PanelStratum.settingsScrollRegion) { settings })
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
        let title = state.showSettingsSheet ? L10n.text("settings.menu") : state.stratum.title
        let elapsed = bootTime?.value ?? state.pinnedBoot ?? Motion.decode
        let wordmark = String(Self.wordmark.enumerated().map { MotionMath.decode($0.element, letter: $0.offset + 1, elapsed: elapsed) })
        let closeReserve: Float = state.standalone && actions.onClose != nil ? 30 : 0
        let height = Float(S.headerHeight)
        return ZStack(alignment: .topLeading) {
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
            }
            .frame(width: state.contentWidth, height: height)
            .accessibility(identifier: "panel.header", label: "CYDECK, \(badge), \(state.stratum.depth) \(title)", role: .header)
            depthRail
                .padding(EdgeInsets(top: height - Float(S.railHeight)))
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
                .padding(EdgeInsets(top: 9, leading: state.contentWidth - 33))
            }
        }
        .frame(width: state.contentWidth, height: height, alignment: .topLeading)
    }

    // MARK: Z-depth rail

    /// Rail geometry for a content width: optional back button, three stratum segments and the `⚙` button.
    struct RailLayout: Equatable {
        static let gap: Float = 4
        static let backWidth: Float = 24
        static let settingsWidth: Float = 30
        let back: Rect2D?
        let segments: [Rect2D]
        let settings: Rect2D

        init(width: Float, back hasBack: Bool) {
            let h = Float(S.railHeight)
            var x: Float = 0
            if hasBack {
                back = Rect2D(x: 0, y: 0, width: Self.backWidth, height: h)
                x = Self.backWidth + Self.gap
            } else {
                back = nil
            }
            settings = Rect2D(x: width - Self.settingsWidth, y: 0, width: Self.settingsWidth, height: h)
            let rail = settings.x - Self.gap - x
            let segment = (rail - 2 * 3) / 3
            segments = (0..<3).map { Rect2D(x: x + Float($0) * (segment + 3), y: 0, width: segment, height: h) }
        }
    }

    /// Cross-domain badges that stay visible on the rail whichever stratum is active.
    struct RailBadges: Equatable {
        var warnings = 0
        var orphans = 0
        var culprit = false
        var agents = 0

        init(_ data: PanelData) {
            warnings = data.warnings.count
            orphans = data.screen.orphans?.matched ?? 0
            culprit = data.processRows.contains { $0.isCulprit }
            agents = data.screen.agents.count
        }

        func label(_ stratum: PanelStratum) -> String {
            var parts = [stratum.depth + " " + stratum.title, stratum.shortcut]
            switch stratum {
            case .system:
                if warnings > 0 { parts.append(L10n.text("rail.warnings", warnings)) }
            case .processes:
                if orphans > 0 { parts.append(L10n.text("orphan.count", orphans)) }
                if culprit { parts.append(L10n.text("scan.culprit")) }
            case .agents:
                if agents > 0 { parts.append(L10n.text("agent.active", agents)) }
            }
            return parts.joined(separator: ", ")
        }
    }

    private var depthRail: AnySwiftalView {
        let width = state.contentWidth
        let layout = RailLayout(width: width, back: state.canGoBack)
        let badges = RailBadges(state.data)
        let active = state.stratum.index
        let sheet = state.showSettingsSheet
        let from = state.transitions.stratumFrom
        let reveal = SwiftalSharedComponents.clamp01(state.transitions.stratumReveal)
        let eased = reveal * reveal * reveal * (reveal * (reveal * 6 - 15) + 10)
        let pill = from.map { SwiftalSharedComponents.lerp($0, Float(active), eased) } ?? Float(active)
        let focused = state.focusedID
        let boundary = Float(state.theme.boundary)
        let contrast = state.theme.options.increaseContrast
        let detail = (contrast ? Ink.text : Ink.muted).rgba
        return AnySwiftalView(ZStack(alignment: .topLeading) {
            Canvas { f, out in
                func local(_ r: Rect2D) -> Rect2D { Rect2D(x: f.x + r.x, y: f.y + r.y, width: r.width, height: r.height) }
                let segments = layout.segments.map(local)
                for rect in segments {
                    out.chamferRect(rect, cut: 4, fill: Ink.track.rgba,
                                    border: Ink.cyan.rgba.opacity(contrast ? 1 : 0.35), borderWidth: boundary)
                }
                // The active pill glides between segments while a stratum rises (yellow; cyan while CFG covers it).
                let lower = Int(pill.rounded(.down)), upper = min(2, lower + 1)
                let pillRect = SwiftalSharedComponents.lerpRect(segments[max(0, lower)], segments[upper], pill - Float(lower))
                out.chamferRect(pillRect, cut: 4, fill: (sheet ? Ink.cyan : Ink.yellow).rgba.opacity(sheet ? 0.28 : 1))
                for stratum in PanelStratum.allCases {
                    let rect = segments[stratum.index]
                    let covered = !sheet && abs(pill - Float(stratum.index)) < 0.5
                    let ink = covered ? Ink.ground.rgba : stratum.index == active && sheet ? Ink.cyan.rgba : Ink.text.rgba
                    let depthInk = covered ? Ink.ground.rgba.opacity(0.7) : detail
                    out.emit(TextRun(text: stratum.depth, frame: Rect2D(x: rect.x + 5, y: rect.y + 5, width: 16, height: 12),
                                     font: FontSpec(family: "JetBrainsMono-Bold", size: 7.5, monospaced: true),
                                     color: depthInk, alignment: .leading, lineLimit: 1))
                    let badge = Self.railBadge(stratum, badges)
                    let badgeWidth: Float = badge.map { Self.railBadgeWidth($0.text) } ?? 0
                    let dot: Bool = stratum == .processes && badges.culprit
                    let trailing = badgeWidth + (dot ? 8 : 0)
                    out.fitted(stratum.tag, Rect2D(x: rect.x + 20, y: rect.y + 4, width: max(16, rect.width - 24 - trailing), height: 14),
                               FontSpec(family: "Orbitron-Bold", size: 9.5, tracking: 0.4), ink, alignment: .center)
                    var bx = rect.maxX - 3
                    if let badge {
                        bx -= badgeWidth
                        let box = Rect2D(x: bx, y: rect.y + 4, width: badgeWidth, height: 14)
                        if badge.dot {
                            out.circle(Rect2D(x: box.x + box.width / 2 - 3, y: box.y + 4, width: 6, height: 6), fill: badge.ink.rgba)
                        } else {
                            out.chamferRect(box, cut: 3, fill: badge.ink.rgba)
                            out.fitted(badge.text, box, .caption, Ink.ground.rgba, alignment: .center)
                        }
                    }
                    if dot {
                        out.circle(Rect2D(x: bx - 7, y: rect.y + 8, width: 5, height: 5), fill: Ink.magenta.rgba)
                    }
                    if focused == stratum.focusID {
                        out.chamferRect(rect, cut: 4, fill: .clear, border: Ink.focus.rgba, borderWidth: 2)
                    }
                }
                if let back = layout.back.map(local) {
                    out.chamferRect(back, cut: 4, fill: Ink.ground.rgba, border: Ink.yellow.rgba,
                                    borderWidth: focused == "panel.back" ? 2 : boundary)
                    out.fitted("‹", back, FontSpec(size: 14, weight: .bold), Ink.yellow.rgba, alignment: .center)
                }
                let gear = local(layout.settings)
                out.chamferRect(gear, cut: 4, fill: sheet ? Ink.yellow.rgba : Ink.ground.rgba,
                                border: focused == PanelFocus.menuBarToggle.id ? Ink.focus.rgba : Ink.yellow.rgba,
                                borderWidth: focused == PanelFocus.menuBarToggle.id ? 2 : boundary)
                out.fitted("⚙", gear, FontSpec(size: 13, weight: .bold), (sheet ? Ink.ground : Ink.yellow).rgba,
                           alignment: .center)
            }
            .frame(width: width, height: Float(S.railHeight))
            if let back = layout.back {
                railTarget(id: "panel.back", rect: back, label: L10n.text("rail.back"), help: "⌘[",
                           role: .button, selected: false, action: actions.onBack)
            }
            PanelStratum.allCases.map { stratum in
                railTarget(id: stratum.focusID, rect: layout.segments[stratum.index], label: badges.label(stratum),
                           help: L10n.text("rail.help"), role: .radioButton,
                           selected: !sheet && stratum == state.stratum) { actions.onSelectStratum(stratum) }
            }
            railTarget(id: PanelFocus.menuBarToggle.id, rect: layout.settings, label: L10n.text("settings.menu"),
                       help: "⌘,", role: .checkBox, selected: sheet, action: actions.onToggleSettings)
        }
        .frame(width: width, height: Float(S.railHeight), alignment: .topLeading))
    }

    private func railTarget(id: String, rect: Rect2D, label: String, help: String, role: AccessibilityRole,
                            selected: Bool, action: @escaping @Sendable () -> Void) -> AnySwiftalView {
        AnySwiftalView(Canvas { _, _ in }
            .frame(width: rect.width, height: rect.height)
            .onTap(action)
            .focusable(id: id, action: action)
            .cursor(.pointingHand)
            .accessibility(identifier: id, label: label, help: help, role: role, isSelected: selected)
            .padding(EdgeInsets(leading: rect.x)))
    }

    static func railBadge(_ stratum: PanelStratum, _ badges: RailBadges) -> (text: String, ink: Ink, dot: Bool)? {
        switch stratum {
        case .system: badges.warnings > 0 ? ("", .amber, true) : nil
        case .processes: badges.orphans > 0 ? ("▲\(badges.orphans)", .danger, false) : nil
        case .agents: badges.agents > 0 ? ("\(badges.agents)", .green, false) : nil
        }
    }

    static func railBadgeWidth(_ text: String) -> Float { text.isEmpty ? 8 : 8 + 6 * Float(text.count) }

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

    /// `L4`: collapsed one-line warning bar pinned above `Z1` / `Z2`. It never switches strata by itself;
    /// a click returns to `Z0` with the affected metric selected.
    private var warningBar: some SwiftalView {
        let warnings = state.data.warnings
        let first = warnings[0]
        let more = warnings.count > 1 ? " +\(warnings.count - 1)" : ""
        let hint = "‹ " + PanelStratum.system.tag
        let width = state.contentWidth
        let focused = state.focusedID == "panel.warningBar"
        let label = ([L10n.text("fault.warning")] + warnings.map(\.text)).joined(separator: ", ")
        let contrast = state.theme.options.increaseContrast
        return Canvas { f, out in
            out.chamferRect(f, cut: 5, fill: Ink.surface.rgba, border: focused ? Ink.focus.rgba : Ink.amber.rgba,
                            borderWidth: focused ? 2 : Float(state.theme.boundary))
            out.effect(state.effect(.stripes, period: Motion.hazard, pitch: 12, stroke: 6),
                       in: Rect2D(x: f.x + 4, y: f.y + 4, width: 3, height: f.height - 8),
                       color: Ink.amber.rgba.opacity(contrast ? 1 : 0.8))
            let hintWidth: Float = 46
            out.emit(TextRun(text: "⚠ " + first.text + more,
                             frame: Rect2D(x: f.x + 12, y: f.y + 5, width: f.width - 18 - hintWidth, height: 14),
                             font: FontSpec(size: 11, weight: .semibold), color: Ink.amber.rgba,
                             alignment: .leading, lineLimit: 1, truncationMode: .tail))
            out.fitted(hint, Rect2D(x: f.maxX - hintWidth - 4, y: f.y + 5, width: hintWidth, height: 14),
                       FontSpec(family: "Orbitron-Bold", size: 8.5, tracking: 0.3), Ink.amber.rgba, alignment: .trailing)
        }
        .frame(width: width, height: 24)
        .onTap { actions.onWarningJump(first) }
        .focusable(id: "panel.warningBar", action: { actions.onWarningJump(first) })
        .cursor(.pointingHand)
        .accessibility(identifier: "panel.warningBar", label: label, help: L10n.text("warning.jump"), role: .button)
    }

    /// Read-only SCAN Top 3 under the inspector. Each row drills straight into `Z1/TRACE`.
    private var scanGlance: some SwiftalView {
        let rows = Array(state.data.processRows.prefix(3))
        let width = state.contentWidth
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 0) {
                Text("// SCAN  " + L10n.text("glance.title"), lineLimit: 1, truncationMode: .tail)
                    .font(FontSpec(size: 11, weight: .bold)).foregroundColor(Ink.magenta.rgba)
                    .frame(width: width - 60, alignment: .leading)
                    .accessibility(identifier: "glance.heading", label: L10n.text("glance.title"), role: .header)
                Text("▸ " + PanelStratum.processes.tag, lineLimit: 1)
                    .font(FontSpec(family: "Orbitron-Bold", size: 8.5, tracking: 0.3)).foregroundColor(Ink.muted.rgba)
                    .frame(width: 60, alignment: .trailing)
            }.frame(width: width, height: 16)
            rows.map { row in glanceRow(row) }
        }
    }

    private func glanceRow(_ row: PanelData.ProcessRow) -> some SwiftalView {
        let id = "glance.\(row.pid).\(row.startToken ?? "")"
        let ink = ProcessHeat.ink(row.fault, calm: .text)
        let focused = state.focusedID == id
        let width = state.contentWidth
        let pid = row.pid, token = row.startToken
        let tag = row.faultText.map { "▲ " + $0 + "  " } ?? ""
        return Canvas { f, out in
            out.chamferRect(f, cut: 4, fill: Ink.ground.rgba,
                            border: focused ? Ink.focus.rgba : (row.fault == .none ? Ink.track : ProcessHeat.ink(row.fault)).rgba,
                            borderWidth: focused ? 2 : Float(state.theme.boundary))
            let font = FontSpec(size: 11, weight: .semibold, monospacedDigits: true)
            out.emit(TextRun(text: (row.fault == .none ? "" : "▲ ") + row.name,
                             frame: Rect2D(x: f.x + 8, y: f.y + 4, width: f.width - 160, height: 14),
                             font: font, color: ink.rgba, alignment: .leading, lineLimit: 1, truncationMode: .middle))
            out.emit(TextRun(text: "PID \(row.pid)", frame: Rect2D(x: f.maxX - 150, y: f.y + 4, width: 72, height: 14),
                             font: FontSpec(size: 10, monospacedDigits: true), color: Ink.muted.rgba,
                             alignment: .leading, lineLimit: 1))
            out.emit(TextRun(text: row.cpu, frame: Rect2D(x: f.maxX - 76, y: f.y + 4, width: 52, height: 14),
                             font: font, color: ProcessHeat.ink(row.fault, calm: .yellow).rgba, alignment: .trailing, lineLimit: 1))
            out.fitted("▸", Rect2D(x: f.maxX - 18, y: f.y + 4, width: 12, height: 14), font, Ink.cyan.rgba, alignment: .center)
        }
        .frame(width: width, height: 22)
        .onTap { actions.onTraceProcess(pid, token, nil) }
        .focusable(id: id, action: { actions.onTraceProcess(pid, token, nil) })
        .cursor(.pointingHand)
        .accessibility(identifier: id, label: tag + row.accessibilityLabel, help: L10n.text("glance.hint"), role: .button)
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
