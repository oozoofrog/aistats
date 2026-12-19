import Foundation
import CydeckCore
import Swiftal

/// Causal Z-strata of the Main Panel. Depth is drill-down: the machine (`Z0 SYS`), the processes loading it
/// (`Z1 PROC`), and the agents that spawned them (`Z2 AGT`). Both themes use the same three sections.
/// Only the active stratum receives focus, accessibility or wheel events.
enum PanelStratum: String, CaseIterable, Sendable, Codable {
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

    /// Focus-ID prefixes owned by this stratum's body (the header rail and footer belong to none).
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
    var inspection: HistoryInspection? = nil
    var memoryDetails = false
    var historyPage: Int?
}

extension PanelWarning {
    /// `L4`: the Z0 metric slot this hardware warning belongs to (the `Z0 SYS` rail auto-selects it).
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

/// Interpolated values for the panel screen transitions. `.settled` renders exactly the static
/// layout, so fixtures, snapshots and tests that never animate stay pixel-stable.
/// `PanelHost` drives every channel from one short-lived interpolation task. Hardware warnings have no banner
/// transition: they live on the `Z0 SYS` rail badge and the inspector cause line (0 pt layout shift).
struct SwiftalPanelTransitions: Equatable, Sendable, Codable {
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
    var updateFrom: UpdatePose?
    var updateScroll: Float = 0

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
    var history: HistoryDisplay?
    var memoryPanel: MemoryPanel = .closed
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
    var softwareUpdate: UpdateNotice?
    var inheritedBoard: HistoryBoard?
    var historyBoard: HistoryBoard? {
        guard isHistoryScreen else { return nil }
        if data.screen.sample == nil, let inheritedBoard { return inheritedBoard }
        return HistoryBoard(data.screen.sample)
    }
    var gitHubStarState: GitHubStarState = .idle
    var transitions = SwiftalPanelTransitions.settled
    // Swiftal resolves bodies on its own queue, outside the caller's task-local scope.
    var language = L10n.language

    var anatomyLayout: MacAnatomyLayout {
        let board = stratum == .system ? historyBoard : nil
        return MacAnatomyLayout(data.screen.hardware.formFactor, historyBoard: board)
    }
    var hasAnatomy: Bool { !cutawayHidden && data.screen.sample != nil }
    var altUpdate: UpdateNotice? { data.screen.panelAppearance.usesAltUpdates ? softwareUpdate : nil }
    var holdsUpdate: Bool { animated && altUpdate?.holdsScreen(theme.options) == true }

    var hasRoundedFrame: Bool { standalone || bezelless }

    var contentWidth: Float { Float(size.width - 2 * S.panelInset) }
    var animated: Bool { !theme.options.reduceMotion && pinnedPhase == nil }
    /// The hardware cutaway is off screen (`Z1 PROC`, `Z2 AGT` or the `CFG` sheet): the load moves onto the
    /// rail readout pulse and the `z = -36` grid heat.
    var cutawayHidden: Bool { stratum != .system || showSettingsSheet }
    /// Multi-device cascade × ICE Shield × accessibility.
    var overloadVFX: OverloadVFX { OverloadVFX(data.strain, ice: data.screen.iceShield, options: theme.options) }
    /// Static `z = -36` grid heat `0...1`: only while the cutaway is hidden (on `Z0` the dies carry the heat).
    var gridHeat: Float { cutawayHidden ? OverloadVFX.gridHeat(stage: overloadVFX.stage, load: data.deckLoad) : 0 }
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
            && a.screen.panelAppearance == b.screen.panelAppearance
            && a.screen.soundEnabled == b.screen.soundEnabled
            && a.screen.crtEffectEnabled == b.screen.crtEffectEnabled
            && a.screen.iceShield == b.screen.iceShield && a.metrics == b.metrics
            && lhs.theme == rhs.theme && lhs.size == rhs.size
            && lhs.selectedMetric == rhs.selectedMetric && lhs.anatomyMode == rhs.anatomyMode
            && lhs.selectedImplant == rhs.selectedImplant && lhs.implantBlend == rhs.implantBlend
            && lhs.fanRotors == rhs.fanRotors
            && lhs.memoryPanel == rhs.memoryPanel && a.screen.memoryRelief == b.screen.memoryRelief
            && a.screen.liveMemoryPressure == b.screen.liveMemoryPressure
            && (!lhs.isHistoryScreen || a.screen.sample?.timestamp == b.screen.sample?.timestamp)
            && lhs.history == rhs.history && lhs.stratum == rhs.stratum && lhs.showSettingsSheet == rhs.showSettingsSheet
            && lhs.canGoBack == rhs.canGoBack && lhs.processState == rhs.processState
            && lhs.focusedID == rhs.focusedID && lhs.bootEpoch == rhs.bootEpoch && lhs.pinnedPhase == rhs.pinnedPhase
            && lhs.standalone == rhs.standalone && lhs.bezelless == rhs.bezelless
            && lhs.softwareUpdate == rhs.softwareUpdate && lhs.inheritedBoard == rhs.inheritedBoard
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
    var setAppearance: @Sendable (PanelAppearance) -> Void = { _ in }
    var setCRT: @Sendable (Bool) -> Void = { _ in }
    var setICEShield: @Sendable (ICEShieldLevel) -> Void = { _ in }
    var setSound: @Sendable (Bool) -> Void = { _ in }
    var openLoginItemsSettings: @Sendable () -> Void = {}
    var onUpdate: @Sendable (UpdateNotice) -> Void = { _ in }
    var onStarGitHub: @Sendable () -> Void = {}
    var onClose: (@Sendable () -> Void)? = nil
    var onQuit: @Sendable () -> Void = {}
    var onProcessChange: @Sendable (SwiftalProcessPanelState) -> Void = { _ in }
    var onTerminateOrphan: @Sendable (OrphanReport.Row) -> Void = { _ in }
    /// `⚙` / `⌘,`: opens or closes the `CFG` utility sheet.
    var onToggleSettings: @Sendable () -> Void = {}
    var onSetLaunchAtLogin: @Sendable (Bool) -> Void = { _ in }
    /// Z-depth rail (`⌘1`–`⌘3`). The `Z0 SYS` segment also selects the most severe faulted slot (`L4`).
    var onSelectStratum: @Sendable (PanelStratum) -> Void = { _ in }
    /// `‹` / `⌘[`: one step back along the causal breadcrumb.
    var onHistory: @Sendable (HistoryAction) -> Void = { _ in }
    var onMemory: @Sendable (MemoryAction) -> Void = { _ in }
    var onBack: @Sendable () -> Void = {}
    /// `L1` and the SCAN glance: drill into `Z1/TRACE` at a pid (`metric` re-sorts the tree first).
    var onTraceProcess: @Sendable (Int32, String?, OriginMetric?) -> Void = { _, _, _ in }
    /// `L2`: TRACE origin → `Z2` agent row.
    var onJumpToAgent: @Sendable (AgentTarget) -> Void = { _ in }
    /// `L3`: agent row → `Z1/TRACE` filtered to its session.
    var onTraceAgent: @Sendable (AgentTarget) -> Void = { _ in }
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
        guard !state.isHistoryScreen, state.animated, let epoch = state.bootEpoch else {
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
        let host = try SwiftalHostView(root: self, clearColor: .clear, context: context)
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
        if state.isHistoryScreen, !state.hideSharedElements, let notice = state.softwareUpdate, notice.ownsInput {
            let screen = state.data.screen
            let board = state.historyBoard
            let layout = MacAnatomyLayout(screen.hardware.formFactor, historyBoard: board)
            let scene = SwiftalMacSchematic(layout: layout, readings: state.readings, selection: state.selectedMetric,
                                           options: state.theme.options, phase: nil, fanRotors: state.fanRotors)
            return AnySwiftalView(HistoryExchange(notice: notice, size: size, compact: false, schematic: scene,
                                                  language: state.language, install: { actions.onUpdate(notice) }))
        }
        // One perspective window over the whole panel: the grid recedes to `z = -36`, the focal UI stays on
        // `z = 0` (pixel-locked under hover parallax), the Mac cutaway lives in the anatomy stage's own viewport.
        // Type-erased layers keep the generic view type shallow enough for worker-thread stacks to demangle.
        return AnySwiftalView(Viewport3D(id: PanelSpatial.viewportID, camera: PanelSpatial.panelCamera(size), depthBuffer: .off) {
            ZStack(alignment: .topLeading) {
                if state.isHistoryScreen {
                    historyScreen
                } else {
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
                                          pinnedPhase: state.pinnedPhase, rounded: state.hasRoundedFrame, alpha: 1,
                                          heat: state.gridHeat)
                        }
                        .frame(width: size.width, height: size.height)
                    }
                    content.inert(state.altUpdate?.ownsInput == true)
                }
                if state.holdsUpdate, case .arriving(let origin, let release) = state.altUpdate?.transit {
                    Canvas(size: size) { frame, out in
                        let point = Point2D(x: frame.x + origin.x, y: frame.y + origin.y)
                        out.attractParticles(UpdateEcho.arrival(at: point, viewport: size, release: release))
                    }
                }
                if !state.hideSharedElements, let notice = state.altUpdate, notice.ownsInput {
                    Canvas(size: size) { _, _ in }
                        .accessibility(identifier: "update.status", label: notice.spokenStatus, role: .staticText)
                }
                if !state.hideSharedElements, let notice = state.altUpdate, notice.isGathering, state.holdsUpdate {
                    UpdateIntake(notice: notice, pose: state.updatePose(), size: size, language: state.language)
                        .zIndex(3)
                }
                // A verified package stays in the viewport even if the system
                // view was scrolled out of sight before the download finished.
                if !state.hideSharedElements,
                   let notice = state.altUpdate, let phase = notice.artworkPhase,
                   let echo = UpdateEcho(phase, reduceMotion: state.theme.options.reduceMotion, transit: notice.transit) {
                    UpdateSignal(echo: echo, pose: state.updatePose(scroll: state.transitions.updateScroll),
                                 size: size, options: state.theme.options, animated: state.animated,
                                 install: { actions.onUpdate(notice) }, language: state.language,
                                 pulse: notice.assemblyStart, moving: state.transitions.updateFrom != nil,
                                 assembling: notice.assembling, versionLine: notice.versionLine, status: notice)
                        .zIndex(3)
                }
                if state.hasRoundedFrame && !state.isHistoryScreen {
                    // Above the header / footer bands (z-index 1), so the rim and its brackets stay whole.
                    Canvas { frame, out in
                        guard !state.hideSharedElements else { return }
                        let style = bezel(frame)
                        SwiftalBezelFrame.drawRim(&out, style)
                        SwiftalBezelFrame.drawOverload(&out, style, vfx: state.overloadVFX, pinnedPhase: state.pinnedPhase)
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
        var style = SwiftalBezelFrame.panel(rect: frame, strain: state.data.strain, theme: state.theme,
                                            alerts: state.data.alertSeverity)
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
                .zIndex(1)
            body(of: state.showSettingsSheet ? nil : state.stratum)
                .background(Ink.ground.rgba.opacity(state.cutawayHidden && state.theme.options.gutterEffects ? 0.42 : 0))
            footer
                .background(Ink.ground.rgba.opacity(state.theme.options.gutterEffects ? 0.4 : 0))
                .padding(EdgeInsets(top: gap, bottom: inset))
                .frame(width: width)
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

    func stratumScroll(_ region: String, @Swiftal.ViewBuilder _ content: () -> some SwiftalView) -> some SwiftalView {
        Swiftal.ScrollView(.vertical, id: region) {
            VStack(alignment: .leading, spacing: Float(S.sectionGap)) { content() }
                .padding(horizontal: Float(S.panelInset), vertical: Float(S.xs))
        }
    }

    /// `Z0 SYS`: the Mac anatomy (INTERNAL ↔ IMPLANTS) with its inspector, and the SCAN Top 3 glance. Hardware
    /// warnings never add a banner here: the rail badge and the inspector cause line carry them (0 pt shift).
    private var systemStratum: AnySwiftalView {
        AnySwiftalView(stratumScroll(PanelStratum.system.scrollRegion) {
            if state.data.screen.sample != nil {
                SwiftalMacAnatomySection(state: state, actions: actions, streams: streams)
                scanGlance.background(Ink.ground.rgba.opacity(state.theme.options.gutterEffects ? 0.43 : 0))
            } else {
                Text(L10n.text("metric.loading")).foregroundColor(Ink.text.rgba)
            }
        })
    }

    /// `Z1 PROC`: pinned sort + tabs; only the variable-length tab body scrolls.
    private var processStratum: AnySwiftalView {
        let module = SwiftalProcessModuleView(panel: state, controller: processes, terminate: actions.onTerminateOrphan,
                                              jumpToAgent: actions.onJumpToAgent)
        return AnySwiftalView(VStack(alignment: .leading, spacing: Float(S.rowGap)) {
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

    /// Oscilloscope grid, gutter shimmer and registration crosshairs (drawn on the `z = -36` stratum, and flat
    /// by the morph backdrop while it fades in). Outset so the edges stay covered under parallax.
    ///
    /// `heat` (`0...1`, see `OverloadVFX.gridHeat`) is the thermal shift while the cutaway is hidden: grid, gutter
    /// shimmer and crosshairs tint cyan → amber → deep crimson at a restrained alpha, and the shimmer runs faster.
    /// It is a static color (kept under Reduce Motion and a sealed ICE); Increase Contrast draws no grid at all.
    static func drawGrid(_ out: inout PrimitiveEmitter, frame: Rect2D, theme: Theme, animated: Bool,
                         pinnedPhase: Double?, rounded: Bool, alpha: Float, heat: Float = 0) {
        let options = theme.options
        guard options.gutterEffects, alpha > 0.001 else { return }
        let heat = SwiftalSharedComponents.clamp01(heat)
        let ink = DeckLoad.heatInk(heat)
        func effect(_ kind: GPUProceduralEffect, period: Double, pitch: Float = 0, stroke: Float = 0) -> GPUEffectDescriptor {
            GPUEffectDescriptor(kind: kind, parameters: SIMD4(pitch, stroke, 0, 0),
                                speed: animated ? Float(1 / period) : 0, phase: Float(pinnedPhase ?? 0))
        }
        let pad: Float = 4
        let outer = Rect2D(x: frame.x - pad, y: frame.y - pad, width: frame.width + 2 * pad, height: frame.height + 2 * pad)
        out.effect(effect(.grid, period: Motion.grid, pitch: Float(S.gridTile), stroke: 1),
                   in: outer, color: ink.opacity(Float(FX.gridAlpha) * (1 + 0.9 * heat) * alpha),
                   cornerRadius: rounded ? 12 + pad : 0)
        // Elevated / overloaded gutters shimmer faster (up to 2.5×).
        let shimmerPeriod = Motion.shimmer / Double(1 + 1.5 * heat)
        for x in [frame.x + 2, frame.maxX - 8] {
            out.effect(effect(.shimmer, period: shimmerPeriod, pitch: Float(FX.shimmerLength)),
                       in: Rect2D(x: x, y: frame.y, width: 6, height: frame.height),
                       color: ink.opacity(Float(FX.shimmerAlpha) * (1 + 0.4 * heat) * alpha))
        }
        // Registration crosshairs on a coarse lattice (visible only in the gutters between cards).
        let cross = ink.opacity((0.16 + 0.14 * heat) * alpha)
        var y = frame.y + 60
        while y < frame.maxY - 20 {
            var x = frame.x + 70
            while x < frame.maxX - 20 {
                out.line(from: Point2D(x: x - 4, y: y), to: Point2D(x: x + 4, y: y), color: cross, width: 0.75, glow: 0)
                out.line(from: Point2D(x: x, y: y - 4), to: Point2D(x: x, y: y + 4), color: cross, width: 0.75, glow: 0)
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
        let title = state.showSettingsSheet ? L10n.text("settings.title") : state.stratum.title
        let elapsed = bootTime?.value ?? state.pinnedBoot ?? Motion.decode
        let wordmark = String(Self.wordmark.enumerated().map { MotionMath.decode($0.element, letter: $0.offset + 1, elapsed: elapsed) })
        let overlay = state.data.screen.overlayOptions
        let showClose = state.standalone && actions.onClose != nil
        let showPin = showClose && overlay.isEnabled
        let closeReserve: Float = showPin ? 58 : showClose ? 30 : 0
        let height = Float(S.headerHeight)
        let badgeWidth = max(40, state.contentWidth - 156 - closeReserve)
        let notice = state.softwareUpdate.flatMap { $0.showsStatus(state.theme.options) ? $0 : nil }
        return ZStack(alignment: .topLeading) {
            Canvas { frame, out in
                let x = frame.x, y = frame.y, w = frame.width
                out.chamferRect(Rect2D(x: x, y: y, width: w, height: 42), cut: 12, fill: Ink.yellow.rgba)
                out.text(wordmark, frame: Rect2D(x: x + 12, y: y + 8, width: 128, height: 28),
                         font: FontSpec(family: "Orbitron-Black", size: 21, tracking: 1), color: Ink.ground.rgba)
                guard notice == nil else { return }
                let box = Rect2D(x: x + 144, y: y + 9, width: badgeWidth, height: 24)
                out.chamferRect(box, cut: 4, fill: Ink.ground.rgba)
                let font = FontSpec(size: 10, weight: .medium, monospaced: true)
                let fits = CoreTextMeasurer.shared.measure(badge, font: font).width <= box.width - 8
                out.emit(TextRun(text: fits ? badge : model, frame: box, font: font, color: Ink.yellow.rgba,
                                 alignment: .center, lineLimit: 1, truncationMode: .middle))
            }
            .frame(width: state.contentWidth, height: height)
            .accessibility(identifier: "panel.header", label: "CYDECK, \(badge), \(state.stratum.depth) \(title)", role: .header)
            if let notice {
                UpdateStatus(notice: notice, width: badgeWidth, language: state.language, perform: { actions.onUpdate(notice) })
                    .padding(EdgeInsets(top: 9, leading: 144))
            }
            depthRail
                .padding(EdgeInsets(top: height - Float(S.railHeight)))
            if showPin {
                let pinned = overlay.surfaceLock == .panel
                let pinLabel = L10n.text(pinned ? "action.unpin" : "action.pin")
                let pinAction: @Sendable () -> Void = {
                    var next = overlay
                    next.surfaceLock = pinned ? .auto : .panel
                    actions.setOverlayOptions(next)
                }
                Canvas { frame, out in
                    let fill = pinned ? Ink.cyan.rgba : Ink.ground.rgba
                    let fg = pinned ? Ink.ground.rgba : Ink.yellow.rgba
                    out.chamferRect(frame, cut: 4, fill: fill,
                                    border: pinned ? Ink.ground.rgba : Ink.ground.rgba, borderWidth: 0)
                    out.panelPin(frame, color: fg)
                }
                .frame(width: 24, height: 24)
                .focusable(id: "panel.pin", action: pinAction)
                .cursor(.pointingHand)
                .accessibility(identifier: "panel.pin", label: pinLabel, help: L10n.text("action.pinHelp"),
                               role: .button, isSelected: pinned)
                .proximityFocus(id: "panel.pin", ink: (pinned ? Ink.cyan : Ink.yellow).rgba, cut: 4, options: state.theme.options)
                .padding(EdgeInsets(top: 9, leading: state.contentWidth - 61))
            }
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
                .proximityFocus(id: "panel.close", ink: Ink.yellow.rgba, cut: 4, options: state.theme.options)
                .padding(EdgeInsets(top: 9, leading: state.contentWidth - 33))
            }
        }
        .frame(width: state.contentWidth, height: height, alignment: .topLeading)
    }

    // MARK: Z-depth rail

    /// Rail geometry for a content width: optional back button, four stratum segments and the `⚙` button.
    struct RailLayout: Equatable {
        static let gap: Float = 4
        static let backWidth: Float = 24
        static let settingsWidth: Float = 30
        // With four tabs, a badge replaces the visual depth prefix. VoiceOver keeps both.
        static func tagRect(_ rect: Rect2D, trailing: Float) -> Rect2D {
            let leading: Float = trailing == 0 && rect.width >= 74 ? 20 : 3
            return Rect2D(x: rect.x + leading, y: rect.y + 4, width: max(12, rect.width - leading - 3 - trailing), height: 14)
        }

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
            let count = PanelStratum.allCases.count
            let segment = (rail - Float(count - 1) * 3) / Float(count)
            segments = PanelStratum.allCases.map { _ in
                let w = segment
                defer { x += w + 3 }
                return Rect2D(x: x, y: 0, width: w, height: h)
            }
        }
    }

    /// Cross-domain badges that stay visible on the rail whichever stratum is active.
    struct RailBadges: Equatable {
        /// Active hardware warning / fault texts, most severe first (the `Z0 SYS` dot and its spoken label).
        var warnings: [String] = []
        /// Worst active hardware severity: an amber dot for `.warning`, a crimson (`#FF3052`) dot for `.critical`.
        var severity = ComponentFault.none
        /// Semantic load and score of the `Z0 SYS` readout (`SYS 84` from overload, `OVR 96` in cyberpsychosis).
        var load = DeckLoad.normal
        var score = 0
        var orphans = 0
        var culprit = false
        var agents = 0

        init(_ data: PanelData) {
            let alerts = data.hardwareAlerts
            // Strain causes first, then every `PanelWarning` text they do not already say.
            warnings = alerts.map(\.text)
            warnings += data.warnings.map(\.text).filter { !warnings.contains($0) }
            severity = alerts.map(\.fault).max() ?? .none
            load = data.deckLoad
            score = data.strain.score
            orphans = data.screen.orphans?.matched ?? 0
            culprit = data.processRows.contains { $0.isCulprit }
            agents = data.screen.agents.count
        }

        func label(_ stratum: PanelStratum) -> String {
            var parts = [stratum.depth + " " + stratum.title, stratum.shortcut]
            switch stratum {
            case .system:
                // VoiceOver announces the load readout and every active warning, not just a count.
                if load >= .elevated { parts.append(L10n.text("rail.strain", score)) }
                if load == .cyberpsychosis { parts.append(L10n.text("strain.overload")) }
                if !warnings.isEmpty { parts.append(L10n.text("rail.warnings", warnings.count)) }
                parts += warnings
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
        let pulse = badges.load >= .overload && (state.stratum != .system || sheet)
            && state.overloadVFX.gain > 0 && !state.theme.options.reduceMotion
        let pulseFX = state.effect(.pulse, period: 1.1)
        return AnySwiftalView(ZStack(alignment: .topLeading) {
            Canvas { f, out in
                func local(_ r: Rect2D) -> Rect2D { Rect2D(x: f.x + r.x, y: f.y + r.y, width: r.width, height: r.height) }
                let segments = layout.segments.map(local)
                let glassRail = state.theme.options.gutterEffects && !contrast
                for rect in segments {
                    if glassRail {
                        SwiftalSharedComponents.glassControl(&out, frame: rect, fill: Ink.track.rgba,
                                                             radius: 4, specular: 0.55, tint: 0.68, group: 1)
                        out.chamferRect(rect, cut: 4, fill: .clear,
                                        border: Ink.cyan.rgba.opacity(0.35), borderWidth: boundary)
                    } else {
                        out.chamferRect(rect, cut: 4, fill: Ink.track.rgba,
                                        border: Ink.cyan.rgba.opacity(contrast ? 1 : 0.35), borderWidth: boundary)
                    }
                }
                // The active pill glides between segments while a stratum rises (yellow; cyan while CFG covers it).
                let lower = Int(pill.rounded(.down)), upper = min(segments.count - 1, lower + 1)
                let pillRect = SwiftalSharedComponents.lerpRect(segments[max(0, lower)], segments[upper], pill - Float(lower))
                out.chamferRect(pillRect, cut: 4, fill: (sheet ? Ink.cyan : Ink.yellow).rgba.opacity(sheet ? 0.28 : 1))
                for stratum in PanelStratum.allCases {
                    let rect = segments[stratum.index]
                    let covered = !sheet && abs(pill - Float(stratum.index)) < 0.5
                    let overloaded = stratum == .system && badges.load == .cyberpsychosis
                    let ink = covered ? Ink.ground.rgba : stratum.index == active && sheet ? Ink.cyan.rgba
                        : overloaded ? (contrast ? Ink.text.rgba : SwiftalBezelFrame.criticalRim) : Ink.text.rgba
                    if stratum == .system && pulse {
                        // Overload while `Z0` is not on screen: a subtle crimson GPU heartbeat on the segment.
                        out.effect(pulseFX, in: rect, color: SwiftalBezelFrame.criticalRim.opacity(0.32), cornerRadius: 4)
                    }
                    let badge = Self.railBadge(stratum, badges)
                    let badgeWidth: Float = badge.map { Self.railBadgeWidth($0.text, readout: stratum == .system) } ?? 0
                    let dot: Bool = stratum == .processes && badges.culprit
                    let tag = RailLayout.tagRect(rect, trailing: badgeWidth + (dot ? 8 : 0))
                    if tag.x - rect.x >= 20 {
                        let depthInk = covered ? Ink.ground.rgba.opacity(0.7) : detail
                        out.emit(TextRun(text: stratum.depth, frame: Rect2D(x: rect.x + 5, y: rect.y + 5, width: 16, height: 12),
                                         font: FontSpec(family: "JetBrainsMono-Bold", size: 7.5, monospaced: true),
                                         color: depthInk, alignment: .leading, lineLimit: 1))
                    }
                    out.fitted(Self.railTag(stratum, badges), tag, Self.railTagFont, ink, alignment: .center)
                    var bx = rect.maxX - 3
                    if let badge {
                        bx -= badgeWidth
                        let box = Rect2D(x: bx, y: rect.y + 4, width: badgeWidth, height: 14)
                        if badge.dot {
                            let cx = box.x + box.width / 2, cy = box.y + 7
                            if badges.severity == .critical && !contrast {
                                // Crimson halo: the critical dot reads apart from the amber warning dot at a glance.
                                out.circle(Rect2D(x: cx - 5, y: cy - 5, width: 10, height: 10), fill: badge.ink.opacity(0.3))
                            }
                            out.circle(Rect2D(x: cx - 3, y: cy - 3, width: 6, height: 6), fill: badge.ink)
                        } else {
                            let readout = stratum == .system
                            out.chamferRect(box, cut: 3, fill: badge.ink, border: readout && contrast ? Ink.text.rgba : .clear,
                                            borderWidth: readout && contrast ? 2 : 0)
                            out.fitted(badge.text, box, readout ? Self.railBadgeFont : .caption,
                                       readout && badges.load == .cyberpsychosis ? Ink.text.rgba : Ink.ground.rgba,
                                       alignment: .center)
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
            railTarget(id: PanelFocus.menuBarToggle.id, rect: layout.settings, label: L10n.text("settings.title"),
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
            .proximityFocus(id: id, ink: (id == PanelFocus.menuBarToggle.id || id == "panel.back" ? Ink.yellow : Ink.cyan).rgba,
                            cut: 4, options: state.theme.options)
            .padding(EdgeInsets(leading: rect.x)))
    }

    /// `Z0 SYS` carries a dot: amber for hardware warnings / `.warning` faults, crimson (`#FF3052`, the critical
    /// bezel rim) as soon as any of them is `.critical`.
    ///
    /// From overload up (`score ≥ 80` or a critical fault) the dot becomes the numeric readout: `SYS 84` on a
    /// crimson badge, `OVR 96` (high-contrast crimson) in cyberpsychosis.
    static func railBadge(_ stratum: PanelStratum, _ badges: RailBadges) -> (text: String, ink: ColorRGBA, dot: Bool)? {
        switch stratum {
        case .system:
            if let readout = badges.load.readout(score: badges.score) {
                return (readout, SwiftalBezelFrame.criticalRim, false)
            }
            switch max(badges.severity, badges.load == .elevated ? .warning : .none) {
            case .none: return nil
            case .warning: return ("", Ink.amber.rgba, true)
            case .critical: return ("", SwiftalBezelFrame.criticalRim, true)
            }
        case .processes: return badges.orphans > 0 ? ("▲\(badges.orphans)", Ink.danger.rgba, false) : nil
        case .agents: return badges.agents > 0 ? ("\(badges.agents)", Ink.green.rgba, false) : nil
        }
    }

    static let railBadgeFont = FontSpec(family: "JetBrainsMono-Bold", size: 9, monospaced: true)
    static let railTagFont = FontSpec(family: "Orbitron-Bold", size: 9.5, tracking: 0.4)

    /// Count badges (`▲15`, `3`) keep their fixed pitch; the `Z0` strain readout (`84`, `96`, `100`) is measured in
    /// its own font so it never truncates and leaves the `OVR` tag room on a 320 pt rail with the back button.
    static func railBadgeWidth(_ text: String, readout: Bool = false) -> Float {
        if text.isEmpty { return 8 }
        return readout ? (CoreTextMeasurer.shared.measure(text, font: railBadgeFont).width + 5).rounded(.up)
            : 8 + 6 * Float(text.count)
    }

    /// `Z0` reads `OVR` in cyberpsychosis; every other tag is the stratum's own.
    static func railTag(_ stratum: PanelStratum, _ badges: RailBadges) -> String {
        stratum == .system ? badges.load.railTag(stratum) : stratum.tag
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
            if rows.isEmpty {
                // Reserve exact Top-3 height while the first process sample arrives so Z0 never jumps after expand.
                Text(L10n.text("metric.loading"), lineLimit: 1)
                    .font(FontSpec(size: 11)).foregroundColor(Ink.muted.rgba)
                    .frame(width: width, height: 72, alignment: .leading)
            } else {
                rows.map { row in glanceRow(row) }
            }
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
        .proximityFocus(id: id, ink: ProcessHeat.ink(row.fault, calm: .cyan).rgba, cut: 4, options: state.theme.options)
    }
}

extension PrimitiveEmitter {
    mutating func panelPin(_ frame: Rect2D, color fg: ColorRGBA) {
        let cx = frame.x + frame.width * 0.5, cy = frame.y + frame.height * 0.5
        // Minimal geometric pushpin: top cap, stem, vertical needle.
        line(from: Point2D(x: cx - 4, y: cy - 4.5), to: Point2D(x: cx + 4, y: cy - 4.5),
                 color: fg, width: 1.8, glow: 0)
        roundedRect(Rect2D(x: cx - 3, y: cy - 4.5, width: 6, height: 5), fill: .clear,
                        cornerRadius: 0.5, border: fg, borderWidth: 1.4)
        line(from: Point2D(x: cx - 5, y: cy + 0.8), to: Point2D(x: cx + 5, y: cy + 0.8),
                 color: fg, width: 1.6, glow: 0)
        line(from: Point2D(x: cx, y: cy + 0.8), to: Point2D(x: cx, y: cy + 5.5),
                 color: fg, width: 1.6, glow: 0)
    }
}
