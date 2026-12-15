import AppKit
import Combine
import CydeckCore
import Swiftal

@MainActor
class MainPanelWindow: NSWindow {
    nonisolated static let cornerRadius: CGFloat = 12
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(contentViewController: NSViewController, size: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: size),
                   styleMask: [.borderless],
                   backing: .buffered,
                   defer: false)
        self.contentViewController = contentViewController
        title = "Cydeck"
        setContentSize(size)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
    }

    override func performClose(_ sender: Any?) {
        if delegate?.windowShouldClose?(self) ?? true {
            close()
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "w":
            performClose(nil)
            return true
        case "q":
            NSApp.terminate(nil)
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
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
    private let selection = PanelSelection()
    private let processes = SwiftalProcessController(defaults: .standard)
    private var streams: SwiftalPanelChartStreams?
    private var root: Signal<SwiftalMainPanelView>?
    let morphSignal = Signal<SwiftalMorphState?>(nil)
    private var rotors = FanRotorBank()
    private var transition: CRTTransitionKind?
    private var bootEpoch: Double?
    private var resultEpochs: [AgentTarget: Double] = [:]
    private let model: AppModel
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
    private var pendingScrollOffset: Float?
    private var focusRequest: FocusRequest?
    private var applicationHidden = false
    private var minimizing = false
    private var wantsImmediateSample = false
    private var hideSharedElements = false
    private var implantBlend: Float = 0
    private var implantBlendTask: Task<Void, Never>?
    private(set) var gitHubStarState: GitHubStarState

    weak var window: NSWindow?
    private(set) var shown = false
    private(set) var presentation: UInt64 = 0
    var isExposed: Bool { exposure?.isCurrent == true }
    var size: CGSize { dimensions }
    var selectedMetric: MetricID { selection.metric }
    var anatomyMode: AnatomyMode { selection.anatomyMode }
    var selectedImplant: ImplantSlotID { selection.selectedImplant }
    var currentImplantBlend: Float { implantBlend }
    var currentFanRotors: [GPURotor] { rotors.rotors }
    private(set) var appliedData: PanelData?
    private(set) var appliedFocusRequest: FocusRequest?

    init(id: String, model: AppModel, theme: Theme,
         standalone: Bool = false,
         bezelless: Bool = false,
         crt: CRTController? = nil,
         traceClose: @escaping (String) -> Void = { PanelTrace.event("Close start", $0) },
         openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
         starRepository: @escaping (@escaping @MainActor @Sendable (GitHubStarOutcome) -> Void) -> Void = { GitHubStarService.live.star(completion: $0) },
         starDefaults: UserDefaults = .standard,
         confirm: @escaping (PanelHost, AgentTarget) -> Void,
         terminate: @escaping (PanelHost, OrphanReport.Row) -> Void = { _, _ in }) {
        self.standalone = standalone
        self.bezelless = standalone || bezelless
        self.model = model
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
            bootEpoch = nil
        }
        if suppressCRTTransition {
            crt.snapOpen()
            return
        }
        crt.playTurnOn()
        if isExposed { play(.powerOn) }
        CyberSoundPlayer.shared.play(.crtOn)
    }

    /// Temporarily blanks shared Anatomy elements during HUD ↔ Panel morph so the morph layer
    /// drives them directly with zero double-draw or ghosting.
    func setHideSharedElements(_ hidden: Bool) {
        guard hideSharedElements != hidden else { return }
        hideSharedElements = hidden
        render()
        if let host = swiftalHostView {
            _ = host.engine.buildSceneSync()
        }
    }

    /// Extracts exact shared-element destinations from the live Main Panel `RenderScene`.
    func extractMorphTargets() -> MorphTargets {
        let scene = swiftalHostView?.engine.buildSceneSync() ?? swiftalHostView?.engine.latestScene
        return MorphTargets.extract(from: scene, panelSize: dimensions)
    }

    func clearMorphAnimation() {
        guard let layer = swiftalHostView?.layer else { return }
        layer.removeAnimation(forKey: "morph")
        layer.transform = CATransform3DIdentity
        layer.opacity = 1
    }

    func requestClose(completion: @escaping @MainActor () -> Void) {
        guard shown else { completion(); return }
        if !crt.isClosing {
            CyberSoundPlayer.shared.play(.crtOff)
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
        let new = S.fit(CGSize(width: S.panelWidth, height: S.panelHeight), on: screen)
        guard dimensions != new else { return }
        dimensions = new
        controller.preferredContentSize = new
        controller.view.frame.size = new
        render()
        window?.setContentSize(new)
    }

    func settings(_ theme: Theme) {
        self.theme = theme
        crt.reduceMotion = theme.options.reduceMotion
        if theme.options.reduceMotion {
            cancelTransition()
            cancelImplantBlend(snap: true)
            bootEpoch = nil
        }
        render()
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
        swiftalHostView?.stopCRTTransition()
    }

    private func play(_ kind: CRTTransitionKind) {
        guard let host = swiftalHostView, !theme.options.reduceMotion, isExposed else { return }
        transition = kind
        updateEffect()
        host.playCRTTransition(CRTMath.transition(kind)) { [weak self, weak host] in
            guard let self, self.swiftalHostView === host, self.transition == kind else { return }
            self.transition = nil
            if kind == .powerOn && self.model.crtEffectEnabled {
                self.play(.glitch)
            } else {
                self.updateEffect()
            }
        }
    }

    private func updateEffect() {
        guard let host = swiftalHostView, let data = appliedData else { return }
        let options = theme.options
        let enabled = data.screen.crtEffectEnabled
        if !enabled && transition == .glitch { cancelTransition() }
        let overdrive = data.strain.tier == .cyberpsychosis
        host.setScreenEffect(enabled ? .panel(options: options, launching: transition == .powerOn,
                                              overdrive: overdrive && transition != .powerOff) : .off)
        host.animationSuspended = options.reduceMotion
        let fast = transition != nil || !data.strain.faults.isEmpty || overdrive
        host.frameRatePolicy = options.reduceMotion ? .onDemand : fast ? .capped(60)
            : .adaptive(maximum: Int(Motion.quietGutterFPS), lowPower: 0)
    }

    func attachExposedContent(from snapshots: AnyPublisher<ScreenSnapshot, Never>? = nil) {
        guard shown, exposure == nil else { return }
        let token = Exposure()
        exposure = token
        if case .turningOn = crt.phase, !theme.options.reduceMotion { bootEpoch = GPUMotionClock.now() }
        let source = snapshots ?? model.screenUpdates.prepend(model.screen).eraseToAnyPublisher()
        updates = source.sink { [weak self] snapshot in
            guard let self, self.exposure === token, token.isCurrent else { return }
            self.apply(snapshot)
        }
        if case .turningOn = crt.phase { play(.powerOn) }
        if let request = focusRequest {
            focusRequest = nil
            applyFocus(request)
        } else if let host = swiftalHostView {
            window?.makeFirstResponder(host.metalView)
        }
        PanelTrace.event("Exposure start", id)
        let sampled = model.setExposed(id, exposed: true)
        requestSampleIfNeeded(alreadyRequested: sampled)
    }

    private func apply(_ snapshot: ScreenSnapshot) {
        if let streams { streams.update(snapshot) }
        else { streams = SwiftalPanelChartStreams(snapshot) }
        for (target, row) in snapshot.registrations {
            if row.message == nil { resultEpochs[target] = nil }
            else if let previous = appliedData, row.resultID != 0,
                    previous.screen.registrations[target]?.resultID != row.resultID {
                resultEpochs[target] = GPUMotionClock.now()
            }
        }
        appliedData = PanelData(snapshot)
        render()
        PanelTrace.event("Screen update", id)
    }

    private func render() {
        guard let data = appliedData, let streams, let exposure else { return }
        var state = SwiftalPanelState(data: data, theme: theme, size: dimensions, selectedMetric: selection.metric,
                                      anatomyMode: selection.anatomyMode, selectedImplant: selection.selectedImplant,
                                      implantBlend: implantBlend,
                                      resultEpochs: resultEpochs, showMenuBarOptions: selection.showMenuBarOptions,
                                      bootEpoch: bootEpoch, standalone: standalone, bezelless: bezelless,
                                      hideSharedElements: hideSharedElements, gitHubStarState: gitHubStarState)
        rotors.update(fanCount: MacAnatomyLayout(data.screen.hardware.formFactor).fans.count,
                      readings: state.readings, allowMotion: state.animated)
        state.fanRotors = rotors.rotors
        if root?.peek().state != state {
            let view = SwiftalMainPanelView(state: state, actions: actions(for: exposure), streams: streams, processes: processes)
            if let root {
                root.value = view
            } else {
                do {
                    let signal = Signal(view)
                    let morph = morphSignal
                    let host = try SwiftalHostView(clearColor: bezelless ? .clear : Ink.ground.rgba,
                                                   context: SwiftalMetalContext.shared()) {
                        ZStack(alignment: .topLeading) {
                            signal.value
                            if let state = morph.value {
                                SwiftalMorphView(state: state)
                            }
                        }
                    }
                    host.frame = controller.view.bounds
                    host.autoresizingMask = [.width, .height]
                    host.allowsKeyboardFocus = true
                    if bezelless {
                        host.allowsWindowDrag = standalone
                        host.acceptsFirstMouseClick = true
                        host.wantsLayer = true
                        host.layer?.cornerRadius = MainPanelWindow.cornerRadius
                        host.layer?.masksToBounds = true
                        host.onEscape = { [weak self] in self?.window?.performClose(nil) }
                    }
                    processes.attach(to: host) { [weak self] in self?.appliedData?.screen.tree }
                    controller.view.addSubview(host)
                    swiftalHostView = host
                    root = signal
                    if bezelless { window?.invalidateShadow() }
                    if let offset = pendingScrollOffset {
                        Task { @MainActor [weak self] in
                            await host.engine.waitUntilIdle()
                            guard let self, self.exposure === exposure else { return }
                            self.pendingScrollOffset = nil
                            host.setScrollOffsetY(offset)
                        }
                    }
                } catch {
                    NSLog("Cannot initialize Swiftal panel: %@", error.localizedDescription)
                    return
                }
            }
        }
        updateEffect()
    }

    private func actions(for token: Exposure) -> SwiftalPanelActions {
        let run: @Sendable (@escaping @MainActor @Sendable (PanelHost) -> Void) -> Void = { [weak self] action in
            Task { @MainActor [weak self] in
                guard let self, self.exposure === token, token.isCurrent else { return }
                action(self)
            }
        }
        let onClose: (@Sendable () -> Void)?
        if standalone {
            onClose = { run { host in host.window?.performClose(nil) } }
        } else {
            onClose = nil
        }
        return SwiftalPanelActions(
            onSelectMetric: { metric in run {
                $0.selection.metric = metric
                CyberSoundPlayer.shared.play(.select)
                $0.render()
            } },
            onSelectAnatomyMode: { mode in run {
                $0.setAnatomyMode(mode)
            } },
            onSelectImplant: { slot in run {
                $0.selection.selectedImplant = slot
                CyberSoundPlayer.shared.play(.select)
                $0.render()
            } },
            perform: { action, target in run { $0.model.perform(action, target) } },
            confirm: { target in run { $0.confirm($0, target) } },
            refreshRegistrations: { run { $0.model.refreshRegistrations() } },
            setMenuBarOptions: { options in run { $0.model.setMenuBarOptions(options) } },
            setOverlayOptions: { options in run { $0.model.setOverlayOptions(options) } },
            toggleOverlayMoveMode: { run { $0.model.toggleOverlayMoveMode() } },
            setCRT: { enabled in run { $0.model.setCRTEffectEnabled(enabled) } },
            setSound: { enabled in run { $0.model.setSoundEnabled(enabled) } },
            openLoginItemsSettings: { run { $0.model.openLoginItemsSettings() } },
            onStarGitHub: { run { $0.triggerGitHubStar() } },
            onClose: onClose,
            onQuit: { run { _ in NSApp.terminate(nil) } },
            onTerminateOrphan: { row in run { $0.terminate($0, row) } },
            onToggleMenuBarOptions: { run { $0.toggleSettings() } },
            onSetLaunchAtLogin: { enabled in run { $0.model.setLaunchAtLogin(enabled) } })
    }

    func setAnatomyMode(_ mode: AnatomyMode, animated: Bool = true) {
        let target: Float = mode == .implants ? 1 : 0
        guard selection.anatomyMode != mode || abs(implantBlend - target) > 0.001 else { return }
        selection.anatomyMode = mode
        CyberSoundPlayer.shared.play(.select)
        cancelImplantBlend(snap: false)
        if !animated || theme.options.reduceMotion || !isExposed {
            implantBlend = target
            render()
            return
        }
        let start = implantBlend
        let startTime = CACurrentMediaTime()
        let duration: CFTimeInterval = 0.26
        implantBlendTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isExposed else { return }
                let raw = min(1.0, max(0.0, (CACurrentMediaTime() - startTime) / duration))
                let u = Float(raw)
                let eased = 1 - pow(1 - u, 3)
                self.implantBlend = start + (target - start) * eased
                self.render()
                if raw >= 1.0 {
                    self.implantBlend = target
                    self.implantBlendTask = nil
                    self.render()
                    return
                }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
    }

    private func cancelImplantBlend(snap: Bool) {
        implantBlendTask?.cancel()
        implantBlendTask = nil
        if snap {
            implantBlend = selection.anatomyMode == .implants ? 1 : 0
        }
    }

    func syncGitHubStarState() {
        guard gitHubStarState != .starring else { return }
        let next: GitHubStarState = starDefaults.bool(forKey: GitHubStarService.starredDefaultsKey) ? .starred : .idle
        guard gitHubStarState != next else { return }
        gitHubStarState = next
        render()
    }

    private func triggerGitHubStar() {
        switch gitHubStarState {
        case .starred:
            CyberSoundPlayer.shared.play(.select)
            openURL(Self.gitHubRepositoryURL)
        case .starring:
            return
        case .idle:
            gitHubStarState = .starring
            CyberSoundPlayer.shared.play(.select)
            render()
            starRepository { [weak self] outcome in
                guard let self else { return }
                switch outcome {
                case .starredViaAPI:
                    self.gitHubStarState = .starred
                    self.starDefaults.set(true, forKey: GitHubStarService.starredDefaultsKey)
                    CyberSoundPlayer.shared.play(.success)
                    self.render()
                case .fallbackToBrowser:
                    self.gitHubStarState = .idle
                    self.render()
                    self.openURL(Self.gitHubRepositoryURL)
                }
            }
        }
    }

    private func toggleSettings() {
        selection.showMenuBarOptions.toggle()
        render()
        guard selection.showMenuBarOptions, let host = swiftalHostView else { return }
        Task { @MainActor [weak self] in
            await host.engine.waitUntilIdle()
            if self?.swiftalHostView === host { host.setScrollOffsetY(host.scrollOverflow) }
        }
    }

    private func requestSampleIfNeeded(alreadyRequested: Bool = false) {
        guard wantsImmediateSample else { return }
        wantsImmediateSample = false
        if !alreadyRequested { model.refresh() }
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

    private func detach(closing: Bool = false, updateState: () -> Void = {}) {
        let wasExposed = exposure != nil
        if wasExposed { model.setExposed(id, exposed: false) }
        if closing {
            traceClose(id)
            shown = false
            focusRequest = nil
            wantsImmediateSample = false
        }
        updateState()
        guard closing || wasExposed else { return }
        cancelTransition()
        cancelImplantBlend(snap: true)
        updates = nil
        exposure?.invalidate()
        exposure = nil
        rotors.freeze(at: GPUMotionClock.now())
        if let host = swiftalHostView {
            if pendingScrollOffset == nil, host.scrollOffsetY > 0 { pendingScrollOffset = host.scrollOffsetY }
            swiftalHostView = nil
            host.retire()
        }
        root = nil
        streams = nil
        appliedData = nil
        appliedFocusRequest = nil
        resultEpochs.removeAll()
        hideSharedElements = false
        morphSignal.value = nil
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
