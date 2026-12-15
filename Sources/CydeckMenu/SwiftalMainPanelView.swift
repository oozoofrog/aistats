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
            && lhs.hideSharedElements == rhs.hideSharedElements && lhs.gitHubStarState == rhs.gitHubStarState && lhs.language == rhs.language && a.screen.hardware == b.screen.hardware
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

    private var panel: some SwiftalView {
        VStack(spacing: Float(S.sectionGap)) {
            header
            Swiftal.ScrollView {
                VStack(spacing: Float(S.sectionGap)) {
                    if !state.data.warnings.isEmpty { warnings }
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
        }
        .padding(vertical: Float(S.panelInset))
        .frame(width: Float(state.size.width), height: Float(state.size.height))
        .background {
            Canvas { frame, out in
                let rounded = state.hasRoundedFrame
                let radius: Float = rounded ? 12 : 0
                out.roundedRect(frame, fill: Ink.ground.rgba, cornerRadius: radius)
                if state.theme.options.gutterEffects {
                    out.effect(state.effect(.grid, period: Motion.grid, pitch: Float(S.gridTile), stroke: 1),
                               in: frame, color: Ink.cyan.rgba.opacity(Float(FX.gridAlpha)), cornerRadius: radius)
                    for x in [frame.x + 2, frame.maxX - 8] {
                        out.effect(state.effect(.shimmer, period: Motion.shimmer, pitch: Float(FX.shimmerLength)),
                                   in: Rect2D(x: x, y: frame.y, width: 6, height: frame.height),
                                   color: Ink.cyan.rgba.opacity(Float(FX.shimmerAlpha)))
                    }
                }
                if rounded {
                    let rim = Ink.cyan.rgba.opacity(state.theme.options.increaseContrast ? 0.75 : 0.35)
                    out.roundedRect(frame, fill: .clear, cornerRadius: radius,
                                    border: rim, borderWidth: Float(state.theme.boundary))
                }
            }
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
                out.text("// SYSTEM  " + title, frame: Rect2D(x: x, y: y + 47, width: 140, height: 18),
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

    private var warnings: some SwiftalView {
        let messages = state.data.warnings.map(\.text)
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
        .accessibility(identifier: "panel.warnings", label: ([L10n.text("fault.warning")] + messages).joined(separator: ", "),
                       role: .group)
    }
}
