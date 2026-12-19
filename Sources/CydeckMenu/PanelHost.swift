import os
import AppKit
import Combine
import CydeckCore
import Swiftal

/// The independently timed channels of the panel screen transitions.
enum PanelTransitionChannel: Int, CaseIterable, Sendable, Codable {
    case implantBlend, selectionPulse, inspector, telemetry, processTab
    case traceReveal, orphanReveal, settingsReveal, starBlend, tierScramble, overload
    /// Causal Z-strata switch (and the `0.12 s` Z0 return before a HUD collapse).
    case stratum

    var duration: Double {
        switch self {
        case .implantBlend: Motion.implantBlend
        case .selectionPulse: Motion.selectionPulse
        case .inspector: Motion.inspector
        case .telemetry: Motion.telemetry
        case .processTab: Motion.processTab
        case .traceReveal: Motion.traceReveal
        case .orphanReveal: Motion.orphanReveal
        case .settingsReveal: Motion.settingsReveal
        case .starBlend: Motion.starFlash
        case .tierScramble: Motion.tierScramble
        case .overload: CRTMath.impactDuration
        case .stratum: Motion.stratum
        }
    }

    /// Mode, tab and overload channels drive the Sandevistan hue trail while they move.
    var drivesSandevistan: Bool { self == .implantBlend || self == .processTab || self == .overload }
}

/// Pure, clock-injected interpolation state shared by every panel transition.
struct PanelTransitionTimeline: Equatable, Sendable, Codable {
    struct Track: Equatable, Sendable, Codable {
        var from: Float
        var to: Float
        var start: Double
        var duration: Double
        /// Quintic in-out (smootherstep) instead of ease-out cubic: the INTERNAL ↔ IMPLANTS choreography reads
        /// its phases off the eased value, so it needs a symmetric curve.
        var quintic = false

        func progress(at now: Double) -> Float {
            guard duration > 0 else { return 1 }
            return Float(min(1, max(0, (now - start) / duration)))
        }

        /// Ease-out cubic (or quintic in-out); exactly `to` once finished.
        func value(at now: Double) -> Float {
            let p = progress(at: now)
            guard p < 1 else { return to }
            let eased = quintic ? p * p * p * (p * (p * 6 - 15) + 10) : 1 - pow(1 - p, 3)
            return from + (to - from) * eased
        }
    }

    private(set) var tracks: [PanelTransitionChannel: Track] = [:]
    var isIdle: Bool { tracks.isEmpty }

    mutating func start(_ channel: PanelTransitionChannel, from: Float, to: Float, at now: Double,
                        duration: Double? = nil) {
        tracks[channel] = Track(from: from, to: to, start: now, duration: duration ?? channel.duration,
                                quintic: channel == .implantBlend || channel == .stratum)
    }

    func value(_ channel: PanelTransitionChannel, at now: Double) -> Float? { tracks[channel]?.value(at: now) }

    /// Removes and returns every channel that reached its target at `now`.
    mutating func removeFinished(at now: Double) -> [PanelTransitionChannel] {
        let done = tracks.filter { $0.value.progress(at: now) >= 1 }.map(\.key).sorted { $0.rawValue < $1.rawValue }
        for channel in done { tracks[channel] = nil }
        return done
    }

    mutating func removeAll() { tracks.removeAll() }

    mutating func cancel(_ channel: PanelTransitionChannel) { tracks[channel] = nil }

    func sandevistan(at now: Double) -> Float {
        tracks.filter { $0.key.drivesSandevistan }.map { track -> Float in
            let p = track.value.progress(at: now)
            return p >= 1 ? 0 : CRTScreenEffect.sandevistanPeak * Float(sin(Double(p) * .pi))
        }.max() ?? 0
    }
}

@MainActor
final class PanelHost {
    let crt: CRTController
    var isClosingCRT: Bool { crt.isClosing }
    let controller = NSViewController()
    let standalone: Bool
    let bezelless: Bool
    private(set) var swiftalHostView: SwiftalHostView?
    private let id: String
    private let processes: SwiftalProcessController
    private var streams: SwiftalPanelChartStreams?
    /// The Main Panel inside the one deck view (`nil` while compact: no panel exposure, no process sampling).
    private var root: Signal<SwiftalMainPanelView?>?
    /// Expansion, compact HUD and flight geometry of the one deck view (see `SwiftalDeckView`).
    /// Read by the one live surface. Replaced on retire so a retired engine never observes another write.
    private var deckSignal = Signal(SwiftalDeckLayer())
    private(set) var deck = SwiftalDeckLayer()
    var beforeReplacement: (() -> Void)?
    private(set) var inheritedBoard: HistoryBoard?
    var onMotionChange: (@MainActor () -> Void)?
    private(set) var activeCRT: CRTTransition?
    private var settingsOffset: Float = 0
    private var cameraReturns: [CameraTransition] = []

    func motionSnapshot() -> PanelMotion {
        PanelMotion(stratum: viewModel.stratum, settings: viewModel.showSettingsSheet, metric: viewModel.metric,
                    anatomy: viewModel.anatomyMode, implant: viewModel.selectedImplant, tab: processes.state.peek().tab,
                    scroll: scrollOffsets, settingsScroll: settingsOffset,
                    board: deck.hud?.presentation.historyBoard ?? root?.peek()?.state.historyBoard,
                    rotors: rotors, cameraReturns: cameraReturns,
                    boot: bootEpoch, results: resultEpochs, tier: tierScrambleEpoch, impact: impactLimiter,
                    blend: implantBlend, channels: timeline, values: transitions,
                    telemetryFrom: telemetryFrom, telemetryTo: telemetryTo, strainFrom: strainFrom, strainTo: strainTo)
    }

    /// Seed the first scene before attachment. Finishing an elapsed channel only resolves its
    /// visual endpoint. There are no action closures or sounds to run a second time.
    func restoreMotion(_ saved: PanelMotion, at time: Double, expanded: Bool) {
        viewModel.restoreSelection(saved)
        var process = processes.state.peek()
        process.tab = saved.tab
        processes.state.value = process
        scrollOffsets = saved.scroll
        settingsOffset = saved.settingsScroll
        rotors = saved.rotors
        inheritedBoard = saved.board
        impactLimiter = saved.impact
        implantBlend = viewModel.anatomyMode == .implants ? 1 : 0
        guard expanded, !theme.options.reduceMotion else { return }
        func active(_ start: Double?, _ duration: Double) -> Double? {
            guard let start, start <= time, time < start + duration else { return nil }
            return start
        }
        cameraReturns = saved.cameraReturns.filter {
            !$0.timeline.repeats && PanelSpatial.parallaxViewports.contains($0.viewportID)
                && active($0.timeline.startTime, Motion.parallaxReturn) != nil
        }
        bootEpoch = active(saved.boot, Motion.decode)
        resultEpochs = saved.results.compactMapValues { active($0, Motion.resultRise + Motion.resultDecay) }
        tierScrambleEpoch = active(saved.tier, Motion.tierScramble)
        implantBlend = saved.blend
        timeline = saved.channels
        transitions = saved.values
        transitions.empEpoch = active(transitions.empEpoch, Motion.empShockwave)
        transitions.starFlashEpoch = active(transitions.starFlashEpoch, Motion.starFlash)
        telemetryFrom = saved.telemetryFrom
        telemetryTo = saved.telemetryTo
        strainFrom = saved.strainFrom
        strainTo = saved.strainTo
        stepTransitions(at: time)
    }

    func resumeCRT(_ effect: CRTTransition, completion: (@MainActor () -> Void)? = nil) {
        guard effect.timeline.startTime + Double(effect.timeline.duration) > clock(),
              !theme.options.reduceMotion, isExposed else { completion?(); return }
        play(effect.kind, resuming: effect)
        if effect.kind == .powerOff, let completion {
            crt.playTurnOff(startedAt: effect.timeline.startTime, completion: completion)
        }
    }

    private func checkpointScroll() {
        guard onMotionChange != nil, let host = swiftalHostView, isExposed else { return }
        if viewModel.showSettingsSheet {
            settingsOffset = host.engine.scrollOffset(forRegion: PanelStratum.settingsScrollRegion).y
        } else { rememberScroll() }
        onMotionChange?()
    }

    var onUpdate: (@MainActor (UpdateNotice) -> Void)?
    var onUpdatePresentationChange: (@MainActor () -> Void)?
    var onCompactUpdate: (@MainActor () -> Void)?
    var onUpdateAppearanceChange: (@MainActor () -> Void)?
    var altUpdate: UpdateNotice? { appearance.usesAltUpdates ? softwareUpdate : nil }
    var softwareUpdate: UpdateNotice? {
        didSet {
            guard oldValue != softwareUpdate else { return }
            refreshUpdate(from: oldValue)
        }
    }

    func updateAppearanceChanged(from previous: PanelAppearance) {
        guard let softwareUpdate else { return }
        refreshUpdate(from: softwareUpdate)
        onUpdateAppearanceChange?()
    }

    private func refreshUpdate(from previousNotice: UpdateNotice?) {
        if previousNotice?.phase == .ready { focusInstallTarget(false, animated: false) }
        if (previousNotice?.ownsInput == true) != (softwareUpdate?.ownsInput == true) {
            if softwareUpdate?.ownsInput == true { clearPointerEffects() }
            if bezelless && standalone && embedded == nil {
                swiftalHostView?.allowsWindowDrag = softwareUpdate?.ownsInput != true
            }
            onUpdatePresentationChange?()
        }
        syncWindowShadow()
        if deck.isCompact { onCompactUpdate?() } else { render() }
        if softwareUpdate?.canInstall == true { refreshInstallHover() }
    }

    /// Compact HUD press (VoiceOver / keyboard on the `cydeck.overlay` button): the deck expands.
    var onOpenPanel: (@MainActor () -> Void)?
    /// One phase-continuous rotor bank for the HUD, the flight and the panel: fans never jump phase.
    private var rotors = FanRotorBank()
    private var transition: CRTTransitionKind?
    private var bootEpoch: Double?
    private var resultEpochs: [AgentTarget: Double] = [:]
    private let viewModel: PanelViewModel
    struct EmbeddedActions {
        let collapse: @MainActor () -> Void
        let unavailable: @MainActor () -> Void
    }
    private let embedded: EmbeddedActions?
    private func playSound(_ cue: CyberSoundCue) {
        if embedded == nil { CyberSoundPlayer.shared.play(cue) }
    }
    private var theme: Theme
    private var dimensions: CGSize
    static let gitHubRepositoryURL = GitHubStarService.repositoryURL
    private let confirm: (PanelHost, AgentTarget) -> Void
    private let terminate: (PanelHost, OrphanReport.Row) -> Void
    private let openURL: (URL) -> Void
    private let starRepository: (@escaping @MainActor @Sendable (GitHubStarOutcome) -> Void) -> Void
    private let starDefaults: UserDefaults
    private let traceClose: (String) -> Void
    private var updates: AnyCancellable?
    private var exposure: Exposure?
    /// Per-stratum scroll memory, so a `Z1` offset never leaks onto `Z0` or `Z2` (also across host re-creation).
    private var scrollOffsets: [PanelStratum: Float] = [:]
    var appearance: PanelAppearance { viewModel.appearance }
    var inspection: HistoryInspection? { viewModel.inspection }
    var memoryPanel: MemoryPanel { viewModel.memoryPanel }
    /// Runs once the running stratum rise settles (the HUD collapse waits on the Z0 return).
    private var stratumCompletion: (@MainActor () -> Void)?
    private var focusRequest: FocusRequest?
    private var applicationHidden = false
    private var minimizing = false
    private var wantsImmediateSample = false
    private var hideSharedElements = false
    private var implantBlend: Float = 0
    // One shared short-lived interpolation task drives all 11 transitions; nil when settled.
    private var transitions = SwiftalPanelTransitions.settled
    private var timeline = PanelTransitionTimeline()
    private var transitionTask: Task<Void, Never>?
    private var telemetryFrom: [MetricID: Float] = [:]
    private var telemetryTo: [MetricID: Float] = [:]
    private var strainFrom: Float = 0
    private var strainTo: Float = 0
    private var lastProcessState: SwiftalProcessPanelState?
    private var lastStrain: (fault: ComponentFault, tier: StrainTier)?
    private var impactLimiter = CRTImpactLimiter()
    private(set) var tierScrambleEpoch: Double?
    private var orphanCardShown = false
    private let clock: () -> Double
    private(set) var gitHubStarState: GitHubStarState

    weak var window: NSWindow? {
        didSet {
            (window as? CydeckDeckPanel)?.shortcutHandler = { [weak self] event in self?.handleShortcut(event) ?? false }
        }
    }
    /// The deck owns the window frame (HUD frame at rest, panel frame expanded); plain hosts size their window.
    /// A deck-owned controller must not publish `preferredContentSize`: AppKit turns it into priority-501 size
    /// constraints that would resize the compact HUD window to the panel size when it orders front.
    var managesWindowSize = true {
        didSet { controller.preferredContentSize = managesWindowSize ? dimensions : .zero }
    }
    private(set) var shown = false
    private(set) var presentation: UInt64 = 0
    var isExposed: Bool { exposure?.isCurrent == true }
    var size: CGSize { dimensions }
    var selectedMetric: MetricID { viewModel.metric }
    var anatomyMode: AnatomyMode { viewModel.anatomyMode }
    var selectedImplant: ImplantSlotID { viewModel.selectedImplant }
    var stratum: PanelStratum { viewModel.stratum }
    var isSettingsSheetOpen: Bool { viewModel.showSettingsSheet }
    var breadcrumbs: [PanelCrumb] { viewModel.crumbs }
    /// Remembered scroll offset of a stratum (live for the active one).
    func scrollOffset(for stratum: PanelStratum) -> Float {
        if stratum == viewModel.stratum, !viewModel.showSettingsSheet, let host = swiftalHostView {
            return host.engine.scrollOffset(forRegion: stratum.scrollRegion).y
        }
        return scrollOffsets[stratum] ?? 0
    }
    var currentImplantBlend: Float { implantBlend }
    var currentTransitions: SwiftalPanelTransitions { transitions }
    var processController: SwiftalProcessController { processes }
    var isTransitionTaskRunning: Bool { transitionTask != nil }
    var lastImpactTime: Double? { impactLimiter.lastFire }
    var currentEmpEpoch: Double? { transitions.empEpoch }
    private(set) var impactCount = 0
    var currentFanRotors: [GPURotor] { rotors.rotors }
    /// Shared-element hiding: explicit (`setHideSharedElements`) or while the deck flies (the deck view draws them).
    private var hidesShared: Bool { hideSharedElements || deck.isFlying }
    var appliedData: PanelData? { viewModel.appliedData }
    private(set) var appliedFocusRequest: FocusRequest?
    private var parallaxTracker: PanelParallaxTracker?
    /// Current hover head shift of the panel's spatial viewports (pt, Y down).
    private(set) var parallaxOffset: SIMD2<Float> = .zero
    /// GPU proximity-focus & Kiroshi reticle driver (zero layout passes on pointer motion).
    private let proximityFocus = ProximityFocusController()
    private(set) var installFocused = false
    private var pointerRevision: UInt64 = 0
    var hoveredFocusKey: String? { proximityFocus.hoveredFocusKey }

    init(id: String, model: any PanelModel, theme: Theme,
         embedded: EmbeddedActions? = nil,
         standalone: Bool = false,
         bezelless: Bool = false,
         crt: CRTController? = nil,
         traceClose: @escaping (String) -> Void = { PanelTrace.event("Close start", $0) },
         openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
         starRepository: @escaping (@escaping @MainActor @Sendable (GitHubStarOutcome) -> Void) -> Void = { GitHubStarService.live.star(completion: $0) },
         starDefaults: UserDefaults = .standard,
         clock: @escaping () -> Double = { GPUMotionClock.now() },
         confirm: @escaping (PanelHost, AgentTarget) -> Void,
         terminate: @escaping (PanelHost, OrphanReport.Row) -> Void = { _, _ in }) {
        self.clock = clock
        self.standalone = standalone
        self.bezelless = standalone || bezelless
        viewModel = PanelViewModel(model: model)
        self.embedded = embedded
        processes = SwiftalProcessController(defaults: embedded == nil ? .standard : nil)
        let crt = crt ?? CRTController()
        self.crt = crt
        self.theme = theme
        crt.reduceMotion = theme.options.reduceMotion
        self.confirm = confirm
        self.terminate = terminate
        self.openURL = openURL
        self.starRepository = starRepository
        self.starDefaults = starDefaults
        self.gitHubStarState = starDefaults.bool(forKey: GitHubStarService.starredDefaultsKey) ? .starred : .idle
        self.traceClose = traceClose
        self.id = id
        dimensions = S.fit(CGSize(width: S.panelWidth, height: S.panelHeight), on: NSScreen.main)
        controller.view = NSView(frame: CGRect(origin: .zero, size: dimensions))
        controller.view.wantsLayer = true
        controller.preferredContentSize = dimensions
        processes.onChange = { [weak self] next in
            Task { @MainActor [weak self] in self?.processChanged(next) }
        }
    }

    func open(on screen: NSScreen?, suppressCRTTransition: Bool = false) {
        if gitHubStarState != .starring {
            gitHubStarState = starDefaults.bool(forKey: GitHubStarService.starredDefaultsKey) ? .starred : .idle
        }
        resize(on: screen)
        wantsImmediateSample = true
        guard !shown || crt.isClosing else { return }
        minimizing = false
        if !shown {
            shown = true
            presentation += 1
            if !suppressCRTTransition { bootEpoch = nil }
        }
        if suppressCRTTransition {
            crt.snapOpen()
            return
        }
        crt.playTurnOn()
        if isExposed { play(.powerOn) }
        playSound(.crtOn)
    }

    /// Blanks the panel's own bezel and shared anatomy elements so the deck view's single bezel and shared
    /// components draw them (zero double-draw). The deck flight does this by itself (`deck.isFlying`).
    func setHideSharedElements(_ hidden: Bool) {
        guard hideSharedElements != hidden else { return }
        hideSharedElements = hidden
        // The flight hands off at zero head shift so both bezels and every stratum land pixel-exact.
        if hidden { clearPointerEffects() }
        render()
        if let host = swiftalHostView {
            _ = host.engine.buildSceneSync()
        }
    }

    /// Exact `Z0 SYS` shared-element destinations, laid out once on a throwaway engine from the live panel state
    /// (never a pass on the live host, so steady motion keeps `0` layout passes).
    func extractMorphTargets() -> MorphTargets {
        guard let data = appliedData, let streams else { return MorphTargets.extract(from: nil, panelSize: dimensions) }
        var state = makeState(data)
        state.hideSharedElements = false
        state.bootEpoch = nil
        state.fanRotors = rotors.rotors
        let view = SwiftalMainPanelView(state: state, streams: streams)
        let viewport = Size2D(width: Float(dimensions.width), height: Float(dimensions.height))
        return MorphTargets.extract(from: SwiftalEngine(root: view, viewport: viewport).buildSceneSync(), panelSize: dimensions)
    }

    // MARK: - Deck (one window, one host, one view)

    /// WindowServer can keep the old outline after the Metal bezel breaks up.
    /// Change the shadow on state transitions only, never on an animation tick.
    func syncWindowShadow() {
        guard let window = window as? CydeckDeckPanel else { return }
        let dissolving = altUpdate?.holdsScreen(theme.options) == true
        let enabled = !deck.isFlying && !dissolving
        if window.hasShadow != enabled { window.hasShadow = enabled }
    }

    /// Writes the deck layer. Expansion frames are one cheap signal write; crossing into or out of a flight also
    /// re-renders the panel once (its own bezel and shared elements hand over to the deck view).
    func setDeck(_ next: SwiftalDeckLayer) {
        let flying = deck.isFlying, compact = deck.isCompact
        deck = next
        if deckSignal.peek() != next { deckSignal.value = next }
        if next.isFlying != flying || next.isCompact != compact {
            if next.isFlying { clearPointerEffects() }
            render()
            if !next.isFlying && softwareUpdate?.canInstall == true { refreshInstallHover() }
        } else if next.isFlying {
            updateEffect()
        }
    }

    /// Compact HUD fan rotors from the shared bank (rebased on the HUD's readings: zero phase jump at handoff).
    func hudFanRotors(fanCount: Int, readings: CutawayReadings, allowMotion: Bool) -> [GPURotor] {
        let before = rotors
        rotors.update(fanCount: fanCount, readings: readings, allowMotion: allowMotion)
        if before != rotors { onMotionChange?() }
        return rotors.rotors
    }

    func freezeFanRotors() { rotors.freeze(at: GPUMotionClock.now()) }

    /// Compact deck: the one host view renders the HUD with no panel exposure (no activity lease, no process
    /// sampling). Returns the host, created on first use.
    @discardableResult
    func attachCompactSurface() -> SwiftalHostView? {
        ensureSurface()
    }

    /// Ends the panel exposure (collapse landed on the HUD) but keeps the single host view for the HUD.
    func endExposureKeepingSurface() {
        guard shown else { return }
        detach(closing: true, retireSurface: false)
        if crt.isClosing { crt.snapOpen() }
        if crt.phase != .off { crt.snapClosed() }
    }

    /// Retires the single host view (`0 bytes` GPU retained). The deck calls this once the HUD is off and the
    /// panel closed.
    func retireSurface() {
        if shown { close() }
        guard let host = swiftalHostView else { return }
        focusInstallTarget(false, animated: false)
        parallaxTracker?.detach()
        parallaxTracker = nil
        proximityFocus.resetState()
        swiftalHostView = nil
        host.retire()
        root = nil
        deckSignal = Signal(deck)
    }

    func requestClose(completion: @escaping @MainActor () -> Void) {
        guard shown else { completion(); return }
        if !crt.isClosing {
            playSound(.crtOff)
            play(.powerOff)
        }
        crt.playTurnOff(completion: completion)
    }

    func close() {
        guard shown else { return }
        detach(closing: true)
        // A native close supersedes pending delegate callbacks.
        if crt.isClosing { crt.snapOpen() }
        if crt.phase != .off { crt.snapClosed() }
    }

    func setApplicationHidden(_ hidden: Bool) {
        if hidden {
            detach { applicationHidden = true }
            return
        }
        applicationHidden = hidden
        reconcile()
    }

    func setMinimizing(_ minimizing: Bool) {
        if minimizing {
            detach { self.minimizing = true }
            return
        }
        self.minimizing = false
        wantsImmediateSample = true
        reconcile()
    }

    func resize(on screen: NSScreen?) {
        resize(to: S.fit(CGSize(width: S.panelWidth, height: S.panelHeight), on: screen))
    }

    /// Panel size for a display (`resize(on:)`) or an explicit short display.
    func resize(to new: CGSize) {
        guard dimensions != new else { return }
        dimensions = new
        if managesWindowSize { controller.preferredContentSize = new }
        // The deck owns its window (and content) frame: HUD-sized when compact, panel-sized when expanded.
        if managesWindowSize { controller.view.frame.size = new }
        render()
        if managesWindowSize { window?.setContentSize(new) }
    }

    func settings(_ theme: Theme) {
        if installFocused { focusInstallTarget(false, animated: false) }
        self.theme = theme
        syncWindowShadow()
        crt.reduceMotion = theme.options.reduceMotion
        if theme.options.reduceMotion {
            cancelTransition()
            settleTransitions()
            bootEpoch = nil
            clearPointerEffects()
        }
        render()
        if softwareUpdate?.canInstall == true { refreshInstallHover() }
        PanelTrace.event("Display options applied", id)
    }

    func reconcile() {
        guard shown, !applicationHidden, !minimizing, let window, window.isVisible, !window.isMiniaturized, !NSApp.isHidden,
              window.occlusionState.contains(.visible) else {
            detach()
            return
        }
        guard exposure == nil else {
            requestSampleIfNeeded()
            return
        }
        attachExposedContent()
    }

    private func cancelTransition() {
        transition = nil
        activeCRT = nil
        swiftalHostView?.stopCRTTransition()
    }

    private func play(_ kind: CRTTransitionKind, resuming: CRTTransition? = nil) {
        guard let host = swiftalHostView, !theme.options.reduceMotion, isExposed else { return }
        if kind == .impact { impactCount += 1 }
        transition = kind
        updateEffect()
        let effect = resuming ?? CRTMath.transition(kind)
        activeCRT = effect
        onMotionChange?()
        host.playCRTTransition(effect) { [weak self, weak host] in
            guard let self, self.swiftalHostView === host, self.transition == kind else { return }
            self.transition = nil
            self.activeCRT = nil
            self.updateEffect()
        }
    }

    private func updateEffect() {
        // Compact: the deck drives the HUD effect and frame policy.
        guard let host = swiftalHostView, let data = appliedData, !deck.isCompact else { return }
        let options = theme.options
        let enabled = data.screen.crtEffectEnabled
        let power = transition == .powerOn || transition == .powerOff
        let overdrive = data.strain.tier == .cyberpsychosis
        let tear = implantBlend < 0.5 ? Self.schematicTearRect(scene: host.engine.latestScene, size: dimensions,
                                                               scrollOffset: host.scrollOffsetY) : .zero
        var effect: CRTScreenEffect = enabled ? .panel(options: options, launching: false,
                                                       overdrive: overdrive && !power,
                                                       strain: power ? nil : data.strain,
                                                       tearRect: tear, sandevistan: transitions.sandevistan,
                                                       ice: data.screen.iceShield) : .off
        // Blend CRT barrel curvature smoothly from 0 (flat compact HUD) to panel curvature during flight so the
        // top edge never snaps into a curve away from the Liquid Glass backdrop on frame 0.
        if deck.isFlying && enabled {
            let t = SwiftalSharedComponents.clamp01(deck.expansion)
            effect.curvature *= t
            effect.vignette *= t
        }
        host.setScreenEffect(effect)
        host.animationSuspended = options.reduceMotion
        let fast = transition != nil || !data.strain.faults.isEmpty || overdrive || transitionTask != nil
        host.frameRatePolicy = deck.isFlying ? .capped(120) : options.reduceMotion ? .onDemand : fast ? .capped(60)
            : .adaptive(maximum: Int(Motion.quietGutterFPS), lowPower: 0)
    }

    func attachExposedContent(from snapshots: AnyPublisher<ScreenSnapshot, Never>? = nil) {
        guard shown, exposure == nil else { return }
        let token = Exposure()
        exposure = token
        if case .turningOn = crt.phase, !theme.options.reduceMotion { bootEpoch = GPUMotionClock.now() }
        let source = snapshots ?? viewModel.snapshots
        updates = source.sink { [weak self] snapshot in
            guard let self, self.exposure === token, token.isCurrent else { return }
            self.apply(snapshot)
        }
        if case .turningOn = crt.phase { play(.powerOn) }
        if stepTransitions(at: clock()) { ensureTransitionTask() }
        if let request = focusRequest {
            focusRequest = nil
            applyFocus(request)
        } else if let host = swiftalHostView {
            window?.makeFirstResponder(host.metalView)
        }
        PanelTrace.event("Exposure start", id)
        let sampled = viewModel.setExposed(id, exposed: true)
        requestSampleIfNeeded(alreadyRequested: sampled)
    }

    private func apply(_ snapshot: ScreenSnapshot) {
        if let streams { streams.update(snapshot) }
        else { streams = SwiftalPanelChartStreams(snapshot) }
        let previousResults = resultEpochs
        for (target, row) in snapshot.registrations {
            if row.message == nil { resultEpochs[target] = nil }
            else if let previous = appliedData, row.resultID != 0,
                    previous.screen.registrations[target]?.resultID != row.resultID {
                resultEpochs[target] = GPUMotionClock.now()
            }
        }
        let previous = appliedData
        let next = viewModel.apply(snapshot)
        if let previous, previous.screen.panelAppearance != next.screen.panelAppearance {
            scrollOffsets.removeAll()
            settingsOffset = 0
            clearUpdatePose()
            if let host = swiftalHostView {
                Self.setScroll(host, PanelStratum.settingsScrollRegion, 0)
                Self.setScroll(host, stratum.scrollRegion, 0)
            }
        }
        if let previous { scheduleDataTransitions(from: previous, to: next) }
        else { primeDataTransitions(next) }
        if previousResults != resultEpochs { onMotionChange?() }
        render()
        PanelTrace.event("Screen update", id)
    }

    private func makeState(_ data: PanelData) -> SwiftalPanelState {
        var state = viewModel.makeState(data, theme: theme, size: dimensions)
        state.implantBlend = implantBlend
        state.resultEpochs = resultEpochs
        state.bootEpoch = bootEpoch
        state.standalone = standalone
        state.bezelless = bezelless
        state.hideSharedElements = hidesShared
        state.softwareUpdate = softwareUpdate
        state.inheritedBoard = inheritedBoard
        state.gitHubStarState = gitHubStarState
        state.transitions = transitions
        return state
    }

    private func render() {
        guard let data = appliedData, let streams, let exposure else { return }
        var state = makeState(data)
        let before = rotors
        let fans = appearance == .his ? state.readings.fans.count : state.anatomyLayout.fans.count
        if !state.isHistoryScreen || data.screen.sample != nil || inheritedBoard == nil {
            rotors.update(fanCount: fans, readings: state.readings, allowMotion: state.animated)
        }
        state.fanRotors = rotors.rotors
        if rotors != before { onMotionChange?() }
        if root?.peek()?.state != state {
            guard let host = ensureSurface(), let root else { return }
            let entering = root.peek() == nil
            root.value = SwiftalMainPanelView(state: state, actions: actions(for: exposure), streams: streams,
                                              processes: processes)
            if entering {
                restoreScroll(on: host)
                if !cameraReturns.isEmpty { resumeCameras(on: host) }
            }
        }
        updateEffect()
    }

    /// Creates the single `SwiftalHostView` on first use. Its root is the one `SwiftalDeckView`: the compact HUD,
    /// the flight and the Main Panel are all states of that view.
    @discardableResult
    private func ensureSurface() -> SwiftalHostView? {
        if let host = swiftalHostView { return host }
        let panel = Signal<SwiftalMainPanelView?>(nil)
        let deck = deckSignal
        let open: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in self?.onOpenPanel?() }
        }
        let activateUpdate: @Sendable (UpdateNotice) -> Void = { [weak self] notice in
            Task { @MainActor [weak self] in
                guard let self, self.deck.isCompact, self.softwareUpdate == notice else { return }
                self.onUpdate?(notice)
            }
        }
        let host: SwiftalHostView
        do {
            host = try SwiftalHostView(clearColor: .clear,
                                       context: SwiftalMetalContext.shared()) {
                SwiftalDeckView(layer: deck.value, panel: panel.value, onOpenPanel: open, onUpdate: activateUpdate)
            }
        } catch {
            NSLog("Cannot initialize Swiftal deck: %@", error.localizedDescription)
            return nil
        }
        host.frame = controller.view.bounds
        host.autoresizingMask = [.width, .height]
        let drive = OSAllocatedUnfairLock(initialState: HistoryDrive())
        host.engine.onScenePublished = { [weak engine = host.engine] scene in
            guard let engine else { return }
            let changes = drive.withLock { $0.advance(scene, at: GPUMotionClock.now()) }
            for change in changes { engine.playSpatialTransition(change) }
        }
        host.allowsKeyboardFocus = true
        if bezelless {
            host.allowsWindowDrag = standalone && embedded == nil && softwareUpdate?.ownsInput != true
            host.acceptsFirstMouseClick = true
            host.wantsLayer = true
            host.layer?.cornerRadius = CydeckDeckPanel.cornerRadius
            host.layer?.masksToBounds = true
            host.onEscape = { [weak self] in self?.handleEscape() }
        }
        processes.attach(to: host) { [weak self] in self?.appliedData?.screen.tree }
        host.onScrollChange = { [weak self] _ in
            // The CRT tear and proximity focus follow the scrolled layout (input-driven, never a timer).
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateEffect()
                self.checkpointScroll()
                if let pointer = self.proximityFocus.lastPointer {
                    self.pointerMoved(CGPoint(x: CGFloat(pointer.x), y: CGFloat(pointer.y)))
                }
            }
        }
        controller.view.addSubview(host)
        swiftalHostView = host
        installParallaxTracking(on: host)
        root = panel
        if softwareUpdate?.canInstall == true { refreshInstallHover() }
        if bezelless { window?.invalidateShadow() }
        return host
    }

    /// Restores the remembered per-stratum scroll offsets when the panel enters the deck view.
    private func restoreScroll(on host: SwiftalHostView) {
        let offsets = scrollOffsets.filter { $0.value > 0 }
        let sheet = viewModel.showSettingsSheet ? settingsOffset : 0
        guard !offsets.isEmpty || sheet > 0 else { return }
        for (stratum, offset) in offsets { Self.setScroll(host, stratum.scrollRegion, offset) }
        // Clamped by the first laid-out pass; re-applied once the content exists.
        let token = exposure
        Task { @MainActor [weak self] in
            await host.engine.waitUntilIdle()
            guard let self, self.exposure === token, self.swiftalHostView === host else { return }
            if sheet > 0 && self.viewModel.showSettingsSheet && self.settingsOffset == sheet {
                Self.setScroll(host, PanelStratum.settingsScrollRegion, sheet)
            }
            for (stratum, offset) in offsets where self.scrollOffsets[stratum] == offset {
                Self.setScroll(host, stratum.scrollRegion, offset)
            }
        }
    }

    private func actions(for token: Exposure) -> SwiftalPanelActions {
        let run: @Sendable (@escaping @MainActor @Sendable (PanelHost) -> Void) -> Void = { [weak self] action in
            Task { @MainActor [weak self] in
                guard let self, self.exposure === token, token.isCurrent, self.softwareUpdate?.ownsInput != true else { return }
                action(self)
            }
        }
        let onClose: (@Sendable () -> Void)?
        if standalone {
            onClose = { run { $0.dismissPanel() } }
        } else {
            onClose = nil
        }
        return SwiftalPanelActions(
            onSelectMetric: { metric in run {
                $0.selectMetric(metric)
            } },
            onSelectAnatomyMode: { mode in run {
                $0.setAnatomyMode(mode)
            } },
            onSelectImplant: { slot in run {
                $0.selectImplant(slot)
            } },
            perform: { action, target in run { $0.viewModel.send(.perform(action, target)) } },
            confirm: { target in run { $0.confirm($0, target) } },
            refreshRegistrations: { run { $0.viewModel.send(.refreshRegistrations) } },
            setMenuBarOptions: { options in run { $0.viewModel.send(.menuBar(options)) } },
            setOverlayOptions: { options in run { $0.viewModel.send(.overlay(options)) } },
            setAppearance: { theme in run { $0.chooseAppearance(theme) } },
            setCRT: { enabled in run { $0.viewModel.send(.crt(enabled)) } },
            setICEShield: { level in run { $0.viewModel.send(.shield(level)) } },
            setSound: { enabled in run { $0.viewModel.send(.sound(enabled)) } },
            openLoginItemsSettings: { run { $0.viewModel.send(.loginSettings) } },
            onUpdate: { [weak self] notice in
                Task { @MainActor [weak self] in
                    guard let self, self.exposure === token, token.isCurrent, self.softwareUpdate == notice else { return }
                    self.onUpdate?(notice)
                }
            },
            onStarGitHub: { run { host in
                if let embedded = host.embedded { embedded.unavailable() } else { host.triggerGitHubStar() }
            } },
            onClose: onClose,
            onQuit: { run { host in
                if let embedded = host.embedded { embedded.unavailable() } else { NSApp.terminate(nil) }
            } },
            onTerminateOrphan: { row in run { $0.terminate($0, row) } },
            onToggleSettings: { run { $0.toggleSettings() } },
            onSetLaunchAtLogin: { enabled in run { $0.viewModel.send(.launchAtLogin(enabled)) } },
            onSelectStratum: { stratum in run { $0.railSelect(stratum) } },
            onHistory: { action in run { $0.historyAction(action) } },
            onMemory: { action in run { $0.memoryAction(action) } },
            onBack: { run { $0.goBack() } },
            onTraceProcess: { pid, token, metric in run { $0.traceProcess(pid, token: token, metric: metric) } },
            onJumpToAgent: { target in run { $0.jumpToAgent(target) } },
            onTraceAgent: { target in run { $0.traceAgent(target) } })
    }

    func setAnatomyMode(_ mode: AnatomyMode, animated: Bool = true) {
        let target: Float = mode == .implants ? 1 : 0
        guard viewModel.anatomyMode != mode || abs(implantBlend - target) > 0.001 else { return }
        let fromInk = inspectorInk()
        viewModel.send(.anatomy(mode))
        playSound(.select)
        if animated && !theme.options.reduceMotion && isExposed, let data = appliedData, let streams {
            // Measured once per switch so the shared inspector card glides between natural heights.
            transitions.inspectorHeights = SwiftalMacAnatomySection.inspectorHeights(state: makeState(data), streams: streams)
        }
        animate(.implantBlend, from: implantBlend, to: target, animated: animated)
        startInspectorMorph(from: fromInk, animated: animated)
        render()
    }

    func selectMetric(_ metric: MetricID) {
        let previous = viewModel.metric
        let fromInk = inspectorInk()
        viewModel.send(.metric(metric))
        playSound(.select)
        if previous != metric {
            transitions.previousMetric = previous
            transitions.previousImplant = nil
            animate(.selectionPulse, from: 0, to: 1)
            startInspectorMorph(from: fromInk)
        }
        render()
    }

    func selectImplant(_ slot: ImplantSlotID) {
        let previous = viewModel.selectedImplant
        let fromInk = inspectorInk()
        viewModel.send(.implant(slot))
        playSound(.select)
        if previous != slot {
            transitions.previousImplant = previous
            transitions.previousMetric = nil
            animate(.selectionPulse, from: 0, to: 1)
            startInspectorMorph(from: fromInk)
        }
        render()
    }

    /// Border ink of the shared `metric.inspector` card for the current selection.
    private func inspectorInk() -> ColorRGBA {
        // Matches the view: the implant inspector shows once the blend crosses 0.5.
        guard implantBlend >= 0.5 else { return Ink.cyan.rgba }
        let slot = viewModel.selectedImplant
        let connected = appliedData?.screen.externalDevices?.slot(slot).connected ?? false
        return (connected ? slot.ink : .muted).rgba
    }

    private func startInspectorMorph(from color: ColorRGBA, animated: Bool = true) {
        transitions.inspectorColor = color
        animate(.inspector, from: 0, to: 1, animated: animated)
    }

    // MARK: - Shared transition driver

    /// Starts (or retargets) one channel. Snaps instantly under Reduce Motion, while hidden, or when not animated.
    private func animate(_ channel: PanelTransitionChannel, from: Float, to: Float, animated: Bool = true,
                         duration: Double? = nil) {
        defer { onMotionChange?() }
        if !animated || theme.options.reduceMotion || !isExposed {
            timeline.cancel(channel)
            write(channel, to)
            finish(channel)
            return
        }
        let now = clock()
        timeline.start(channel, from: from, to: to, at: now, duration: duration)
        write(channel, from)
        transitions.sandevistan = timeline.sandevistan(at: now)
        ensureTransitionTask()
    }

    private func ensureTransitionTask() {
        guard transitionTask == nil, !timeline.isIdle else { return }
        let interval = Duration.milliseconds(Int(1000 / Motion.transitionFPS))
        transitionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard self.isExposed else {
                    self.transitionTask = nil
                    self.settleTransitions()
                    return
                }
                let active = self.stepTransitions(at: self.clock())
                if !active { self.transitionTask = nil }
                self.render()
                if !active { return }
            }
        }
    }

    /// Writes every channel's value at `now`. Returns `true` while any channel still moves.
    @discardableResult
    func stepTransitions(at now: Double) -> Bool {
        for channel in PanelTransitionChannel.allCases {
            if let value = timeline.value(channel, at: now) { write(channel, value) }
        }
        for channel in timeline.removeFinished(at: now) { finish(channel) }
        transitions.sandevistan = timeline.sandevistan(at: now)
        return !timeline.isIdle
    }

    private func write(_ channel: PanelTransitionChannel, _ value: Float) {
        switch channel {
        case .implantBlend: implantBlend = value
        case .selectionPulse: transitions.selectionPulse = value
        case .inspector: transitions.inspectorTransition = value
        case .telemetry:
            var fractions: [MetricID: Float] = [:]
            for (id, to) in telemetryTo {
                let from = telemetryFrom[id] ?? to
                fractions[id] = from + (to - from) * value
            }
            transitions.smoothedFractions = fractions
            transitions.smoothedStrain = strainFrom + (strainTo - strainFrom) * value
        case .processTab:
            transitions.processTabPosition = value
            if let track = timeline.tracks[.processTab], abs(track.to - track.from) > 0.001 {
                transitions.processTabReveal = SwiftalSharedComponents.clamp01(1 - abs(track.to - value) / abs(track.to - track.from))
            }
        case .traceReveal: transitions.traceReveal = value
        case .orphanReveal: transitions.orphanReveal = value
        case .settingsReveal: transitions.settingsReveal = value
        case .starBlend: transitions.starBlend = value
        case .tierScramble: transitions.tierScramble = value
        case .overload: break
        case .stratum: transitions.stratumReveal = value
        }
    }

    /// Exact settled end state per channel.
    private func finish(_ channel: PanelTransitionChannel) {
        switch channel {
        case .implantBlend:
            implantBlend = viewModel.anatomyMode == .implants ? 1 : 0
            transitions.inspectorHeights = nil
        case .selectionPulse:
            transitions.selectionPulse = 1
            transitions.previousMetric = nil
            transitions.previousImplant = nil
        case .inspector:
            transitions.inspectorTransition = 1
            transitions.inspectorColor = nil
        case .telemetry:
            transitions.smoothedFractions = [:]
            transitions.smoothedStrain = nil
        case .processTab:
            transitions.processTabPosition = nil
            transitions.processTabReveal = 1
        case .traceReveal:
            transitions.traceReveal = 1
            transitions.traceRevealParent = nil
        case .orphanReveal: transitions.orphanReveal = 1
        case .settingsReveal:
            if viewModel.showSettingsSheet { clearUpdatePose() }
            transitions.settingsReveal = 1
            transitions.settingsClosing = false
        case .starBlend:
            transitions.starBlend = 1
            transitions.starFromColor = nil
        case .tierScramble: transitions.tierScramble = 1
        case .overload: break
        case .stratum:
            transitions.stratumReveal = 1
            transitions.stratumFrom = nil
            if !viewModel.showSettingsSheet { clearUpdatePose() }
            resyncParallax()
            if let done = stratumCompletion {
                // Publish the settled stratum before the waiter reads the live scene (HUD morph targets).
                stratumCompletion = nil
                render()
                done()
            }
        }
        if timeline.isIdle { transitions.sandevistan = 0 }
    }

    /// Snaps every running transition to its exact end state and stops the shared task.
    private func settleTransitions() {
        transitionTask?.cancel()
        transitionTask = nil
        let running = PanelTransitionChannel.allCases.filter { timeline.tracks[$0] != nil }
        timeline.removeAll()
        for channel in running { finish(channel) }
        implantBlend = viewModel.anatomyMode == .implants ? 1 : 0
        let star = transitions.starFlashEpoch
        let emp = transitions.empEpoch
        transitions = .settled
        if !theme.options.reduceMotion && isExposed {
            transitions.starFlashEpoch = star
            transitions.empEpoch = emp
        }
    }

    /// First snapshot of an exposure: record baselines without animating.
    private func primeDataTransitions(_ next: PanelData) {
        lastStrain = (Self.worstFault(next.strain), next.strain.tier)
        orphanCardShown = Self.orphanCardShown(next.screen)
        lastProcessState = processes.state.peek()
    }

    private func scheduleDataTransitions(from previous: PanelData, to next: PanelData) {
        // Hardware warnings appear on the rail badge and the inspector cause line: no banner, no transition,
        // 0 pt layout shift. 5. Damped HeatBar fills and PSY gauge.
        let fromFractions = displayedFractions(previous)
        let toFractions = Self.fractions(next)
        let fromLevel = transitions.smoothedStrain ?? Float(SwiftalStrainGauge.litSegments(previous.strain.score))
        let toLevel = Float(SwiftalStrainGauge.litSegments(next.strain.score))
        let moved = toFractions.contains { id, value in abs((fromFractions[id] ?? value) - value) >= 0.02 }
        if moved || abs(fromLevel - toLevel) >= 0.01 {
            telemetryFrom = fromFractions
            telemetryTo = toFractions
            strainFrom = fromLevel
            strainTo = toLevel
            animate(.telemetry, from: 0, to: 1)
        }
        // 8. ORPHAN danger card.
        let shown = Self.orphanCardShown(next.screen)
        if shown && !orphanCardShown { animate(.orphanReveal, from: 0, to: 1) }
        orphanCardShown = shown
        // Direction 3: escalation edges → rate-limited impact flash, EMP shockwave and tag decode.
        let worst = Self.worstFault(next.strain)
        let current = (fault: worst, tier: next.strain.tier)
        let before = lastStrain ?? (Self.worstFault(previous.strain), previous.strain.tier)
        lastStrain = current
        let options = theme.options
        if current.tier > before.tier && current.tier >= .elevated && !options.reduceMotion {
            tierScrambleEpoch = clock()
            animate(.tierScramble, from: 0, to: 1)
        }
        // Total meltdown (4+ faulted devices) is an escalation edge too; `.seal` lets no impact through.
        let meltdown = OverloadCascade(next.strain).stage >= 4 && OverloadCascade(previous.strain).stage < 4
        let escalating = (CRTImpactLimiter.isEscalation(from: before, to: current) || meltdown)
            && next.screen.iceShield != .seal
        guard !options.reduceMotion, isExposed, impactLimiter.admit(escalating: escalating, at: clock()) else { return }
        if !options.increaseContrast { transitions.empEpoch = clock() }
        animate(.overload, from: 0, to: 1)
        if next.screen.crtEffectEnabled && transition == nil { play(.impact) }
    }

    private func displayedFractions(_ data: PanelData) -> [MetricID: Float] {
        var fractions = Self.fractions(data)
        for (id, value) in transitions.smoothedFractions { fractions[id] = value }
        return fractions
    }

    static func fractions(_ data: PanelData) -> [MetricID: Float] {
        var result: [MetricID: Float] = [:]
        for id in MetricID.allCases {
            if let fraction = data.display(id)?.fraction { result[id] = Float(MotionMath.clamp(fraction)) }
        }
        return result
    }

    static func worstFault(_ strain: SystemStrain) -> ComponentFault { strain.faults.values.max() ?? .none }

    static func orphanCardShown(_ screen: ScreenSnapshot) -> Bool {
        guard let report = screen.orphans else { return false }
        return OrphanDangerCard.isShown(report, results: screen.terminations)
    }

    /// 6 & 7. Process tab slide and TRACE disclosure, observed from the retained process controller.
    private func processChanged(_ next: SwiftalProcessPanelState) {
        defer { lastProcessState = next }
        guard let previous = lastProcessState, appliedData != nil else { return }
        var changed = false
        if previous.tab != next.tab {
            let tabs = ProcessTab.allCases
            let from = transitions.processTabPosition ?? Float(tabs.firstIndex(of: previous.tab) ?? 0)
            let to = Float(tabs.firstIndex(of: next.tab) ?? 0)
            animate(.processTab, from: from, to: to)
            changed = true
        }
        if next.tab == .trace && (previous.expanded != next.expanded || previous.selected != next.selected) {
            let opened = next.expanded.subtracting(previous.expanded)
            transitions.traceRevealParent = opened.first
            animate(.traceReveal, from: 0, to: 1)
            changed = true
        }
        if changed { render() }
    }

    /// Schematic cutaway bounds in normalized panel UV `[minX, minY, maxX, maxY]`. Slot columns, the PSY
    /// gauge and the inspector stay outside, so the CRT tear can never shear a numeric readout.
    static func schematicTearRect(scene: RenderScene?, size: CGSize, scrollOffset: Float) -> SIMD4<Float> {
        guard size.width > 0, size.height > 0,
              let gauge = scene?.accessibilityNodes.first(where: { $0.identifier == "strain.gauge" }) else { return .zero }
        let content = Float(size.width - 2 * S.panelInset)
        let stage = CydeckStageLayout.resolve(stage: .panelInternal, width: CGFloat(content))
        let x0 = Float(S.panelInset) + stage.schematicRect.x + 2
        let x1 = x0 + stage.schematicRect.width - 4
        var y0 = gauge.frame.y - scrollOffset
        var y1 = y0 + gauge.frame.height
        if let viewport = scene?.scrollViewport, viewport.height > 0 {
            y0 = max(y0, viewport.y)
            y1 = min(y1, viewport.maxY)
        }
        guard y1 - y0 >= 8, x1 > x0 else { return .zero }
        let w = Float(size.width), h = Float(size.height)
        return SIMD4(x0 / w, y0 / h, x1 / w, y1 / h)
    }

    // MARK: - Hover 2.5D optical parallax (camera-only: zero layout passes, zero timers)

    private func installParallaxTracking(on host: SwiftalHostView) {
        parallaxTracker?.detach()
        parallaxTracker = PanelParallaxTracker(view: host) { [weak self] point in
            self?.displayPointerMoved(point)
        }
    }

    // Tracking areas bypass Swiftal's native input routing. Convert at this
    // boundary only. Replaying a stored scene pointer after scrolling is 1:1.
    private func displayPointerMoved(_ display: CGPoint?) {
        guard let display, let host = swiftalHostView else {
            pointerMoved(nil)
            return
        }
        let p = host.metalView.renderer.scenePoint(fromDisplay: .init(x: Float(display.x), y: Float(display.y)))
        pointerMoved(CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)))
    }

    private func clearPointerEffects() {
        applyParallax(.zero, animated: false)
        if let host = swiftalHostView {
            proximityFocus.update(pointer: nil, on: host, options: theme.options,
                                  panelHeight: Float(dimensions.height), animatedExit: false)
        } else {
            proximityFocus.resetState()
        }
    }

    /// The hit region is a sibling of both animated layers, so a hover never
    /// changes what can be clicked. Only the two GPU transforms change.
    private func focusInstallTarget(_ focused: Bool, animated: Bool) {
        guard installFocused != focused else { return }
        installFocused = focused
        if focused { NSCursor.pointingHand.set() }
        else if NSCursor.current == .pointingHand { NSCursor.arrow.set() }
        guard let host = swiftalHostView else { return }
        let motion = !theme.options.reduceMotion
        let size: Float = focused && motion ? 1.3 : 1
        let timeline = GPUTimeline(duration: 0.14, curve: .easeOut)
        func set(_ id: String, _ target: Transform3D) {
            guard let current = host.engine.spatialTransform(forLayer: id) else { return }
            if animated && motion {
                host.playSpatialTransition(SpatialTransition(id: id, from: current, to: target, timeline: timeline))
            } else {
                host.setSpatialTransform(target, forLayer: id)
            }
        }
        if appearance == .his {
            let id = "his.update.focus"
            guard var cap = host.engine.spatialTransform(forLayer: id) else { return }
            let k: Float = focused && motion ? 1.13 : 1
            cap.scale = SIMD3(k,k,1)
            cap.translation.z = focused && motion ? 4 : 0
            set(id, cap)
            return
        }
        set("update.cube", Transform3D(scale: SIMD3(size, size, 1)))
        set("update.glow", Transform3D(opacity: focused ? 1 : 0, interactive: false))
    }

    /// Verification may finish while the pointer is already resting over the install target.
    private func refreshInstallHover() {
        guard let host = swiftalHostView else { return }
        // A tracking event delivered after this request already owns hover.
        // Do not overwrite it with the out-of-stream cursor sample.
        let revision = pointerRevision
        Task { @MainActor [weak self, weak host] in
            guard let host else { return }
            await host.engine.waitUntilIdle()
            guard let self, self.pointerRevision == revision, self.swiftalHostView === host,
                  self.softwareUpdate?.canInstall == true,
                  let window = host.window, window.isVisible,
                  NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
            else { return }
            let local = host.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            self.displayPointerMoved(CGPoint(x: local.x, y: host.isFlipped ? local.y : host.bounds.height - local.y))
        }
    }

    /// Pointer in scene coordinates, or nil when it leaves the panel.
    func pointerMoved(_ point: CGPoint?) {
        pointerRevision &+= 1
        if softwareUpdate?.canInstall == true {
            let inside = point.map { p in
                let box = swiftalHostView?.engine.latestScene?.accessibilityNodes.first { $0.identifier == "update.install" }?.frame
                return box?.contains(Point2D(x: Float(p.x), y: Float(p.y))) == true
            } ?? false
            focusInstallTarget(inside, animated: true)
            return
        }
        if softwareUpdate?.ownsInput == true && point != nil { return }
        // The compact HUD routes its own bloom-adjusted pointer through hudFocus.
        guard !deck.isCompact else { return }
        let active = isExposed && !hidesShared && deck.expansion >= 1
        if let host = swiftalHostView {
            let target = (active ? point : nil).map { Point2D(x: Float($0.x), y: Float($0.y)) }
            proximityFocus.update(pointer: target, on: host, options: theme.options,
                                  panelHeight: Float(dimensions.height), compactHUD: false,
                                  animatedExit: point == nil && !theme.options.reduceMotion)
        } else if point == nil {
            proximityFocus.resetState()
        }
        guard let point, active, softwareUpdate?.ownsInput != true, !theme.options.reduceMotion else {
            applyParallax(.zero, animated: point == nil && !theme.options.reduceMotion)
            return
        }
        applyParallax(PanelSpatial.parallaxOffset(pointer: point, in: dimensions), animated: false)
    }

    private func resumeCameras(on host: SwiftalHostView) {
        Task { @MainActor [weak self] in
            await host.engine.waitUntilIdle()
            guard let self, self.swiftalHostView === host, self.proximityFocus.lastPointer == nil else { return }
            let time = self.clock()
            for move in self.cameraReturns where time < move.timeline.startTime + Motion.parallaxReturn {
                host.playCameraTransition(move)
            }
        }
    }

    /// Moves only the cameras of the spatial viewports: the renderer re-projects retained geometry on the GPU.
    private func applyParallax(_ offset: SIMD2<Float>, animated: Bool) {
        guard let host = swiftalHostView else {
            parallaxOffset = .zero
            return
        }
        guard offset != parallaxOffset || animated else { return }
        parallaxOffset = offset
        let cancelReturn = !cameraReturns.isEmpty
        cameraReturns.removeAll(keepingCapacity: true)
        defer { if cancelReturn || !cameraReturns.isEmpty { onMotionChange?() } }
        for id in PanelSpatial.parallaxViewports {
            guard let current = host.camera(forViewport: id) else { continue }
            let next = current.withParallax(offset)
            if animated {
                let move = CameraTransition(viewportID: id, from: current, to: next,
                    timeline: GPUTimeline(duration: Float(Motion.parallaxReturn), curve: .easeOut))
                if current != next { cameraReturns.append(move) }
                host.playCameraTransition(move)
            } else {
                host.setCamera3D(next, forViewport: id)
            }
        }
    }

    /// Re-seats the hover parallax on viewports that mount with a stratum (the `Z0` anatomy stage only exists
    /// at rest), so the cutaway never sits at a different head position than the panel after a switch.
    private func resyncParallax() {
        guard let host = swiftalHostView else { return }
        Task { @MainActor [weak self] in
            await host.engine.waitUntilIdle()
            guard let self, self.swiftalHostView === host else { return }
            for id in PanelSpatial.parallaxViewports {
                guard let camera = host.camera(forViewport: id), camera.parallaxOffset != self.parallaxOffset else { continue }
                host.setCamera3D(camera.withParallax(self.parallaxOffset), forViewport: id)
            }
            if let pointer = self.proximityFocus.lastPointer {
                self.proximityFocus.resetState()
                self.pointerMoved(CGPoint(x: CGFloat(pointer.x), y: CGFloat(pointer.y)))
            }
        }
    }

    func syncGitHubStarState() {
        guard gitHubStarState != .starring else { return }
        let next: GitHubStarState = starDefaults.bool(forKey: GitHubStarService.starredDefaultsKey) ? .starred : .idle
        guard gitHubStarState != next else { return }
        gitHubStarState = next
        render()
    }

    func triggerGitHubStar() {
        switch gitHubStarState {
        case .starred:
            playSound(.select)
            openURL(Self.gitHubRepositoryURL)
        case .starring:
            return
        case .idle:
            gitHubStarState = .starring
            playSound(.select)
            render()
            starRepository { [weak self] outcome in
                guard let self else { return }
                switch outcome {
                case .starredViaAPI:
                    self.gitHubStarState = .starred
                    self.starDefaults.set(true, forKey: GitHubStarService.starredDefaultsKey)
                    playSound(.success)
                    self.transitions.starFromColor = Ink.cyan.rgba
                    if !self.theme.options.reduceMotion { self.transitions.starFlashEpoch = self.clock() }
                    self.animate(.starBlend, from: 0, to: 1)
                    self.render()
                case .fallbackToBrowser:
                    self.gitHubStarState = .idle
                    self.render()
                    self.openURL(Self.gitHubRepositoryURL)
                }
            }
        }
    }

    // MARK: - Causal Z-strata navigation

    func memoryAction(_ action: MemoryAction) {
        guard softwareUpdate?.ownsInput != true,
              let effect = viewModel.memoryAction(action) else { return }
        switch effect {
        case .focus(let id):
            render()
            focusAfterLayout(id)
        case .trace(let pid, let token):
            traceProcess(pid, token: token, metric: .memory)
        case .orphans:
            pushCrumb(leavingHistory: true)
            processes.update { $0.tab = .orphan }
            scrollOffsets[.processes] = 0
            switchStratum(to: .processes)
            focusAfterLayout("orphan.record")
        case .copyWait:
            if let embedded { embedded.unavailable(); return }
            let clipboard = NSPasteboard.general
            clipboard.clearContents()
            viewModel.didCopyWait(clipboard.setString(MemoryWait.prefix(), forType: .string))
            render()
        }
    }

    func historyAction(_ action: HistoryAction) {
        guard softwareUpdate?.ownsInput != true, viewModel.historyAction(action) else { return }
        if case .live = action, let host = swiftalHostView { Self.setScroll(host, stratum.scrollRegion, 0) }
        render()
    }

    private func clearUpdatePose() {
        transitions.updateFrom = nil
        transitions.updateScroll = 0
    }

    /// Retarget even a partially completed flight from its visible pose.
    private func captureUpdatePose() {
        guard altUpdate?.signalPhase != nil, let state = root?.peek()?.state else { return }
        let source = PanelStratum.system
        let offset = swiftalHostView?.engine.scrollOffset(forRegion: source.scrollRegion).y ?? 0
        transitions.updateFrom = state.updatePose(scroll: state.transitions.updateFrom == nil ? offset : state.transitions.updateScroll)
        transitions.updateScroll = scrollOffsets[source] ?? 0
    }

    /// `⚙` / `⌘,`: opens the `CFG` utility sheet (the only mounted body while open) or closes it back onto the
    /// stratum underneath, which rises again with its scroll position intact.
    func toggleSettings() {
        captureUpdatePose()
        let opening = !viewModel.showSettingsSheet
        if opening { rememberScroll(); settingsOffset = 0 }
        viewModel.send(.settings(opening))
        transitions.settingsClosing = false
        if opening {
            if let host = swiftalHostView { Self.setScroll(host, PanelStratum.settingsScrollRegion, 0) }
            animate(.settingsReveal, from: 0, to: 1)
        } else {
            timeline.cancel(.settingsReveal)
            transitions.settingsReveal = 1
            transitions.stratumFrom = nil
            animate(.stratum, from: 0, to: 1)
            restoreScroll(viewModel.stratum)
        }
        playSound(.toggle)
        render()
    }

    /// `Esc` closes the CFG sheet first, then the panel.
    func handleEscape() {
        guard softwareUpdate?.ownsInput != true else { return }
        if viewModel.showSettingsSheet {
            toggleSettings()
        } else if memoryPanel != .closed {
            memoryAction(.close)
        } else if viewModel.reviewingMemoryProcess {
            goBack()
        } else { dismissPanel() }
    }

    private func dismissPanel() {
        if let embedded { embedded.collapse() }
        else { window?.performClose(nil) }
    }

    // One persistent theme for every surface. Navigation never writes this preference.
    func chooseAppearance(_ next: PanelAppearance) {
        if let screen = viewModel.chooseAppearance(next) { apply(screen) }
    }

    /// Manual section selection starts a new causal chain and keeps the current time cursor.
    func selectStratum(_ next: PanelStratum, animated: Bool = true) {
        let leavingReview = viewModel.reviewingMemoryProcess
        viewModel.clearCrumbs()
        if appearance == .his {
            if next != stratum { scrollOffsets[next] = 0 }
            if leavingReview && next == stratum { render() }
        }
        switchStratum(to: next, animated: animated)
    }

    func cycleStratum(_ delta: Int) { selectStratum(viewModel.stratum.cycled(delta)) }

    /// `⌘[`: pops the causal breadcrumb (restoring the earlier stratum, selection and focus), or steps up one
    /// stratum (`Z2 → Z1 → Z0`). With the CFG sheet open it closes the sheet.
    func goBack() {
        if viewModel.showSettingsSheet {
            toggleSettings()
            return
        }
        if memoryPanel != .closed { memoryAction(.close); return }
        guard let crumb = viewModel.popCrumb() else {
            if appearance == .his && stratum != .system { switchStratum(to: .system) }
            else if let parent = viewModel.stratum.parent { switchStratum(to: parent) }
            return
        }
        switch crumb.stratum {
        case .system:
            if viewModel.metric != crumb.selectedMetric { selectMetric(crumb.selectedMetric) }
        case .processes:
            let saved = crumb.process
            processes.update {
                $0.tab = saved.tab
                $0.metric = saved.metric
                $0.filter = saved.filter
                $0.expanded = saved.expanded
                $0.selected = saved.selected
            }
        case .agents:
            break
        }
        switchStratum(to: crumb.stratum)
        viewModel.restorePage(crumb.historyPage)
        if crumb.historyPage != nil { render() }
        if let focus = crumb.focusID { focusAfterLayout(focus) }
    }

    /// `L1` (inspector culprit) and the SCAN glance: `Z0 → Z1/TRACE` revealing `pid`.
    func traceProcess(_ pid: Int32, token: String?, metric: OriginMetric?) {
        pushCrumb(leavingHistory: true)
        let tree = appliedData?.screen.tree
        var next = processes.state.peek()
        if let metric { next.metric = metric }
        next.reveal(pid, token: token, in: tree)
        processes.update { $0 = next }
        switchStratum(to: .processes)
        focusAfterLayout(next.selected.map { "process.tree." + $0 } ?? "process.tab.trace")
    }

    /// `L2`: TRACE origin → the owning agent's `Z2` row.
    func jumpToAgent(_ target: AgentTarget) {
        pushCrumb()
        switchStratum(to: .agents)
        focusAfterLayout(PanelFocus.row(target).id)
    }

    /// `L3`: agent row → `Z1/TRACE` filtered to the agent's busiest live session.
    func traceAgent(_ target: AgentTarget) {
        guard let filter = viewModel.sessionFilter(target) else { return }
        pushCrumb()
        processes.update {
            $0.tab = .trace
            $0.filter = filter
            $0.selected = nil
            $0.expanded.formUnion(["agents"])
        }
        scrollOffsets[.processes] = 0
        switchStratum(to: .processes)
        focusAfterLayout("process.filter." + filter)
    }

    /// Rail click. `Z0 SYS` with active hardware warnings or faults is the `L4` causal jump: it lands on `Z0` with
    /// the most severe faulted slot selected (INTERNAL, so the slot and its inspector cause line are visible).
    func railSelect(_ stratum: PanelStratum) {
        guard appearance == .cydeck, stratum == .system, let slot = appliedData?.mostSevereAlertSlot else {
            selectStratum(stratum)
            return
        }
        focusSystemFault(slot)
    }

    /// `L4`: `Z0` with `slot` selected. From another stratum (or CFG) it pushes a breadcrumb that `⌘[` pops.
    func focusSystemFault(_ slot: MetricID) {
        if viewModel.stratum != .system || viewModel.showSettingsSheet {
            pushCrumb()
            switchStratum(to: .system)
        }
        if viewModel.anatomyMode != .internal { setAnatomyMode(.internal) }
        if viewModel.metric != slot { selectMetric(slot) }
        focusAfterLayout(PanelFocus.metric(slot).id)
    }

    /// HUD → Panel: keep the recorded interval in HIS. CYDECK lands on `Z0` at its top with the CFG sheet closed, before morph targets are extracted,
    /// so every shared element starts on its live `Z0` node.
    func prepareForHUDExpand() {
        stratumCompletion = nil
        timeline.cancel(.stratum)
        timeline.cancel(.settingsReveal)
        viewModel.prepareForHUDExpand()
        if appearance == .his {
            transitions.stratumReveal = 1
            transitions.stratumFrom = nil
            transitions.settingsReveal = 1
            clearUpdatePose()
            render()
            return
        }
        transitions.stratumReveal = 1
        transitions.stratumFrom = nil
        clearUpdatePose()
        transitions.settingsReveal = 1
        transitions.settingsClosing = false
        scrollOffsets[.system] = 0
        if let host = swiftalHostView { Self.setScroll(host, PanelStratum.system.scrollRegion, 0) }
        render()
    }

    func afterStratumTransition(_ completion: @escaping @MainActor () -> Void) {
        if timeline.tracks[.stratum] != nil && isExposed { stratumCompletion = completion }
        else { completion() }
    }

    /// Panel → HUD: a crisp `0.12 s` return to `Z0` (snapped under Reduce Motion or while hidden), then
    /// `completion` with the settled `Z0` scene published, ready for `extractMorphTargets()`.
    func returnToSystemStratum(completion: @escaping @MainActor () -> Void) {
        viewModel.clearCrumbs()
        let away = viewModel.stratum != .system || viewModel.showSettingsSheet
        if away { rememberScroll() }
        scrollOffsets[.system] = 0
        if let host = swiftalHostView { Self.setScroll(host, PanelStratum.system.scrollRegion, 0) }
        guard away else {
            render()
            completion()
            return
        }
        stratumCompletion?()
        stratumCompletion = completion
        switchStratum(to: .system, duration: Motion.zReturn)
    }

    /// Core switch shared by every path. Only the incoming stratum is mounted; it rises from `z = -22` while the
    /// rail pill glides, and its own scroll offset comes back.
    private func switchStratum(to next: PanelStratum, animated: Bool = true, duration: Double? = nil) {
        let sheet = viewModel.showSettingsSheet
        let from = viewModel.stratum
        guard next != from || sheet else {
            if let done = stratumCompletion, timeline.tracks[.stratum] == nil {
                stratumCompletion = nil
                render()
                done()
            }
            return
        }
        rememberScroll()
        captureUpdatePose()
        if sheet {
            viewModel.send(.settings(false))
            timeline.cancel(.settingsReveal)
            transitions.settingsReveal = 1
            transitions.settingsClosing = false
        }
        viewModel.enter(next)
        transitions.stratumFrom = next == from ? nil : Float(from.index)
        playSound(.select)
        restoreScroll(next)
        animate(.stratum, from: 0, to: 1, animated: animated, duration: duration)
        render()
    }

    private func pushCrumb(leavingHistory: Bool = false) {
        viewModel.pushCrumb(process: processes.state.peek(), focusID: swiftalHostView?.focusedID,
                            leavingHistory: leavingHistory)
    }

    /// Saves the active stratum's offset (never the CFG sheet's).
    private func rememberScroll() {
        guard !viewModel.showSettingsSheet, let host = swiftalHostView else { return }
        scrollOffsets[viewModel.stratum] = host.engine.scrollOffset(forRegion: viewModel.stratum.scrollRegion).y
    }

    private func restoreScroll(_ stratum: PanelStratum) {
        guard let host = swiftalHostView else { return }
        Self.setScroll(host, stratum.scrollRegion, scrollOffsets[stratum] ?? 0)
    }

    static func setScroll(_ host: SwiftalHostView, _ region: String, _ offset: Float) {
        host.engine.setScrollOffset(Point2D(x: 0, y: offset), forRegion: region)
    }

    /// Focuses (and, through Swiftal, scrolls into view) a control of the newly mounted stratum.
    private func focusAfterLayout(_ id: String) {
        guard let host = swiftalHostView else { return }
        Task { @MainActor [weak self] in
            await host.engine.waitUntilIdle()
            guard let self, self.swiftalHostView === host else { return }
            host.setFocus(id: id)
        }
    }

    /// Window-level panel shortcuts. Never bare digits, never vertical scroll.
    func handleShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, isExposed, !hidesShared, deck.expansion >= 1,
              softwareUpdate?.ownsInput != true else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 48, flags == .control || flags == [.control, .shift] {
            cycleStratum(flags.contains(.shift) ? -1 : 1)
            return true
        }
        guard flags == .command, let key = event.charactersIgnoringModifiers else { return false }
        switch key {
        case "1": selectStratum(.system)
        case "2": selectStratum(.processes)
        case "3": selectStratum(.agents)
        case ",": toggleSettings()
        case "[": goBack()
        default: return false
        }
        return true
    }

    private func requestSampleIfNeeded(alreadyRequested: Bool = false) {
        guard wantsImmediateSample else { return }
        wantsImmediateSample = false
        if !alreadyRequested { viewModel.send(.refresh) }
    }

    func interact() {
        guard isExposed, let host = swiftalHostView else { return }
        if window?.firstResponder !== host.metalView { window?.makeFirstResponder(host.metalView) }
    }

    func restoreFocus(_ target: FocusTarget, presentation: UInt64) {
        guard shown, self.presentation == presentation else { return }
        let request = FocusRequest(target: target)
        if isExposed { applyFocus(request) }
        else { focusRequest = request }
    }

    private func applyFocus(_ request: FocusRequest) {
        appliedFocusRequest = request
        window?.makeKey()
        Task { @MainActor [weak self] in
            guard let host = self?.swiftalHostView else { return }
            await host.engine.waitUntilIdle()
            guard let self, self.swiftalHostView === host, self.appliedFocusRequest == request, let data = self.appliedData,
                  let focus = PanelFocus.restored(request.target, in: data.screen) else { return }
            host.setFocus(id: focus.id)
        }
    }

    private func detach(closing: Bool = false, retireSurface: Bool = true, updateState: () -> Void = {}) {
        let wasExposed = exposure != nil
        if wasExposed { viewModel.setExposed(id, exposed: false) }
        if closing {
            viewModel.close(retireSurface: retireSurface)
            traceClose(id)
            shown = false
            focusRequest = nil
            wantsImmediateSample = false
        }
        updateState()
        guard closing || wasExposed else { return }
        cancelTransition()
        settleTransitions()
        transitions = .settled
        lastProcessState = nil
        lastStrain = nil
        orphanCardShown = false
        updates = nil
        exposure?.invalidate()
        exposure = nil
        if retireSurface { rotors.freeze(at: GPUMotionClock.now()) }
        parallaxOffset = .zero
        if swiftalHostView != nil { rememberScroll() }
        if retireSurface {
            focusInstallTarget(false, animated: false)
            parallaxTracker?.detach()
            parallaxTracker = nil
            if let host = swiftalHostView {
                swiftalHostView = nil
                host.retire()
            }
            root = nil
        } else {
            // The deck keeps its one host for the HUD: only the panel leaves the deck view.
            root?.value = nil
        }
        streams = nil
        viewModel.releaseData()
        appliedFocusRequest = nil
        resultEpochs.removeAll()
        hideSharedElements = false
        if wasExposed { PanelTrace.event("Exposure end", id) }
    }
}

extension SwiftalHostView {
    /// Detach synchronously. GPU completion owns only this retired surface, never its replacement.
    func retire() {
        animationSuspended = true
        frameRatePolicy = .onDemand
        removeFromSuperview()
        Task {
            // Swiftal drains in-flight frames on its render queue and calls
            // context.purgeUnusedResources() after dropping this renderer's atlas lease.
            await releaseResources(.allRecreatable)
        }
    }
}

/// Tracks the pointer over the panel host for the hover parallax. Owner of an `NSTrackingArea`, so it adds no
/// timers and never touches layout.
@MainActor
final class PanelParallaxTracker: NSResponder {
    private weak var view: NSView?
    private var area: NSTrackingArea?
    private let onMove: (CGPoint?) -> Void

    init(view: NSView, onMove: @escaping (CGPoint?) -> Void) {
        self.view = view
        self.onMove = onMove
        super.init()
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        view.addTrackingArea(area)
        self.area = area
    }

    required init?(coder: NSCoder) { nil }

    func detach() {
        if let area { view?.removeTrackingArea(area) }
        area = nil
    }

    private func report(_ event: NSEvent) {
        guard let view else { return }
        let local = view.convert(event.locationInWindow, from: nil)
        onMove(CGPoint(x: local.x, y: view.isFlipped ? local.y : view.bounds.height - local.y))
    }

    override func mouseMoved(with event: NSEvent) { report(event) }
    override func mouseEntered(with event: NSEvent) { report(event) }
    override func mouseExited(with event: NSEvent) { onMove(nil) }
}
