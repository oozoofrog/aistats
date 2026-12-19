import AppKit
import Combine
import CydeckCore
import Swiftal

enum UpdatePhase: Equatable, Sendable, Codable {
    case checking, current, unavailable, available, downloading(Int), offline, verifying, ready, installing, restarting, complete
    case failed(UpdateFailure)

    var title: String {
        let key: String
        switch self {
        case .checking: key = "checking"
        case .current: key = "current"
        case .unavailable: key = "unavailable"
        case .available: key = "available"
        case .downloading: key = "download"
        case .offline: key = "offline"
        case .verifying: key = "verify"
        case .ready: key = "ready"
        case .installing: key = "install"
        case .restarting: key = "restart"
        case .complete: key = "complete"
        case .failed(.invalid): key = "invalid"
        case .failed(.restored): key = "restored"
        case .failed(.install), .failed(.recovery): key = "failed"
        }
        return L10n.text("update." + key)
    }

    var action: String? {
        switch self {
        case .ready: L10n.text("update.installAction")
        case .failed(.recovery): nil
        case .unavailable, .failed: L10n.text("update.retry")
        default: nil
        }
    }

    var isPreparing: Bool {
        self == .checking || (busy && self != .installing && self != .restarting)
    }

    var busy: Bool {
        switch self {
        case .available, .downloading, .verifying, .installing, .restarting, .offline: true
        default: false
        }
    }
}

/// Both processes map the handoff instant onto their presentation clock.
enum UpdateTransit: Equatable, Sendable {
    case departing(commit: Double, release: Double?)
    case arriving(origin: Point2D, release: Double)
}

/// Screen coordinates are in AppKit points, with a bottom-left origin. Pass
/// geometry only. The new process renders its own live scene, never a screenshot.
struct UpdateHandoff: Equatable, Sendable, Codable {
    static let flag = "--cydeck-update-origin"
    private static let hudFlag = "--cydeck-update-hud"
    // Older persisted handoffs omitted the surface and always opened a panel.
    private static let historyFlag = "--cydeck-history-exchange"
    private let history: Bool?
    var isHistory: Bool { history == true }
    private let compact: Bool?
    var isHUD: Bool { compact == true }
    let topLeft: CGPoint
    let cube: CGPoint
    var isValid: Bool {
        [topLeft.x, topLeft.y, cube.x, cube.y].allSatisfy { $0.isFinite && abs($0) < 1_000_000 }
    }

    init(frame: CGRect, focus: Point2D, hud: Bool = false, his: Bool = false) {
        history = his ? true : nil
        compact = hud ? true : nil
        topLeft = CGPoint(x: frame.minX, y: frame.maxY)
        cube = CGPoint(x: frame.minX + CGFloat(focus.x), y: frame.maxY - CGFloat(focus.y))
    }

    var arguments: [String] {
        [Self.flag] + [topLeft.x, topLeft.y, cube.x, cube.y].map { String(Double($0)) } + (isHUD ? [Self.hudFlag] : []) + (isHistory ? [Self.historyFlag] : [])
    }

    init?(arguments: [String]) {
        guard let index = arguments.firstIndex(of: Self.flag) else { return nil }
        let p = arguments.dropFirst(index + 1).prefix(4).compactMap { Double($0) }
        guard p.count == 4, p.allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }) else { return nil }
        history = arguments.dropFirst(index + 5).contains(Self.historyFlag) ? true : nil
        compact = arguments.dropFirst(index + 5).first == Self.hudFlag ? true : nil
        topLeft = CGPoint(x: p[0], y: p[1])
        cube = CGPoint(x: p[2], y: p[3])
    }

    func placement(size: CGSize, in bounds: CGRect) -> (frame: CGRect, focus: Point2D) {
        let x = max(bounds.minX, min(topLeft.x, bounds.maxX - size.width))
        let y = max(bounds.minY, min(topLeft.y - size.height, bounds.maxY - size.height))
        let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        return (frame, Point2D(x: Float(max(1, min(size.width - 1, cube.x - x))),
                               y: Float(max(1, min(size.height - 1, frame.maxY - cube.y)))))
    }
}

struct UpdateNotice: Equatable, Sendable {
    var phase: UpdatePhase
    var release: UpdateRelease?
    /// Binds a queued UI action to the preparation the user actually saw.
    var attemptID: UUID? = nil
    /// Shared by the panel and compact HUD. Reopening an offer must not replay its pulse.
    var verifiedAt: Double? = nil
    var transit: UpdateTransit? = nil
    var diagnostic: String?
    /// Visual time is independent of the version, signature and install decision.
    var signalAt: Double? = nil
    var motion: UpdateMotion? = nil
    /// Changes once when the GPU finishes assembly, invalidating queued input.
    var assembling = false
    var lastTransfer: Int?
    var receivedBytes: Int64?
    var inspection: UpdateInstaller.Check?
    var waitedSeconds: Int? = nil

    var detail: String {
        switch phase {
        case .ready: return assembling ? versionLine : L10n.text("update.cubeHint")
        case .unavailable: return diagnostic ?? versionLine
        case .downloading(let n):
            let total = Double(release?.bytes ?? 0) / 1_000_000
            return String(format: "%.1f / %.1f MB · %d%%", total * Double(n) / 100, total, n)
        case .offline: return L10n.text("update.autoRetry")
        case .failed(.recovery), .failed(.install): return L10n.text("update.location")
        case .failed: return L10n.text("update.kept")
        case .complete: return L10n.text("update.preserved")
        default: return versionLine
        }
    }

    var versionLine: String {
        guard let release else { return "Cydeck \(CydeckVersion.current)" }
        return "\(CydeckVersion.current) → \(release.version)"
    }

    var downloadSize: String {
        String(format: "%.1f MB", Double(release?.bytes ?? 0) / 1_000_000)
    }
}

@MainActor
final class SoftwareUpdate {
    struct Operations {
        var latest: @MainActor () async throws -> UpdateRelease? = {
            try await UpdateRelease.latest(current: CydeckVersion.current)
        }
        var prepare: @MainActor (UpdateRelease, @escaping UpdateInstaller.Progress,
                                 @escaping UpdateInstaller.Inspection, @escaping UpdateInstaller.Received) async throws -> UpdateInstaller.Prepared = {
            try await UpdateInstaller.prepare($0, installed: Bundle.main.bundleURL, inspect: $2, received: $3, report: $1)
        }
        var revalidate: @MainActor (UpdateInstaller.Prepared) async throws -> Void = {
            try await UpdateInstaller.revalidate($0, installed: Bundle.main.bundleURL)
        }
        var commit: @MainActor (UpdateInstaller.Prepared, @escaping @Sendable () async -> Bool) async throws -> Void = {
            try await UpdateInstaller.commit($0, installed: Bundle.main.bundleURL, launch: $1)
        }
        var terminate: @MainActor () -> Void = { NSApp.terminate(nil) }
    }

    private let operations: Operations
    private let defaults: UserDefaults
    private let storage: UpdateStorage?
    private let now: () -> Double
    private let display: @MainActor () -> DisplayOptions
    private var expiration: Double?
    private var manualOffer = false
    private var approval: UpdateStorage.Approval?
    private var offer: UpdateRelease?
    private var prepared: UpdateInstaller.Prepared?
    private var verifiedAt: Double?
    private var signalAt: Double?
    private var motion: UpdateMotion?
    private var handoff: UpdateHandoff?
    private var attemptID: UUID?
    private var preparation: Task<Void, Never>?
    private var automaticPreparation = false
    private var stopping = false
    private var polling: Task<Void, Never>?
    private var stream: Task<Void, Never>?
    private var lastHint: Double?
    private var lastLookup: Double?
    private var currentSignalAt: Double?
    private var expiry: Task<Void, Never>?
    private var displayObserver: AnyCancellable?
    private(set) var notice: UpdateNotice?
    private var updateSound: UpdateSoundPlayer?
    private weak var panel: PanelHost?

    init(operations: Operations? = nil, defaults: UserDefaults = .standard, storage: UpdateStorage? = nil,
         now: @escaping () -> Double = GPUMotionClock.now,
         display: @escaping @MainActor () -> DisplayOptions = { .current }) {
        var live = Operations()
        live.prepare = { release, report, inspect, received in
            try await UpdateInstaller.prepare(release, installed: Bundle.main.bundleURL, storage: storage, inspect: inspect, received: received, report: report)
        }
        self.operations = operations ?? live
        self.storage = storage
        self.now = now
        self.display = display
        self.defaults = defaults
    }

    var automaticChecks: Bool {
        get { !defaults.bool(forKey: "update.disableChecks") }
        set {
            defaults.set(!newValue, forKey: "update.disableChecks")
            if !newValue && automaticPreparation { preparation?.cancel() }
            if polling != nil { restartStream() }
        }
    }

    private static let launchFlag = "--cydeck-update-ready"
    private static let ready = Notification.Name("com.oozoofrog.cydeck.updateReady")
    private static let release = Notification.Name("com.oozoofrog.cydeck.updateRelease")
    private var usesAltUpdates: Bool {
        (panel?.appearance ?? PanelAppearance.stored(in: defaults)).usesAltUpdates
    }

    var updateOwnsInput: Bool {
        panel?.softwareUpdate?.ownsInput == true && panel?.window?.isVisible == true
    }

    var replacing: Bool { notice?.phase == .installing || notice?.phase == .restarting }

    func start(panel: PanelHost, open: () -> Void,
               restore: (UpdateHandoff) -> Point2D?) {
        guard Bundle.main.bundleIdentifier == UpdateInstaller.bundleID else { return }
        self.panel = panel
        displayObserver = DisplayOptions.observeChanges { [weak self] in
            self?.refreshAssembly()
        }
        updateSound = UpdateSoundPlayer(settings: .shared, visible: { [weak panel] in
            guard let window = panel?.window else { return false }
            return window.isVisible && window.occlusionState.contains(.visible)
        }, now: now)
        panel.onUpdate = { [weak self] notice in self?.act(notice) }
        panel.onUpdateAppearanceChange = { [weak self] in
            guard let self else { return }
            self.refreshAssembly()
            self.updateSound?.setNotice(self.panel?.altUpdate)
        }
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: Self.launchFlag), index + 1 < args.count,
           let token = UUID(uuidString: args[index + 1]) {
            if let origin = UpdateHandoff(arguments: args), let focus = restore(origin) {
                handoff = origin
                Task { await self.receive(token: token, focus: focus) }
            } else {
                if args.contains("--cydeck-restore-panel") { open() }
                show(.complete)
                Self.acknowledge(token)
            }
        } else { restoreSavedState(restoreWindow: restore) }
        polling = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            await self?.preparation?.value
            while !Task.isCancelled {
                guard self != nil else { return }
                await self?.checkIfDue()
                do { try await Task.sleep(for: .seconds(Int.random(in: 20_700...22_500))) } catch { return }
            }
        }
        restartStream()
    }

    private func restartStream() {
        stream?.cancel()
        stream = nil
        guard automaticChecks, !stopping else { return }
        stream = Task { [weak self] in
            await UpdateStream.listen { [weak self] version in
                await self?.receiveReleaseHint(version)
            }
        }
    }

    func didWake() async {
        refreshAssembly()
        guard automaticChecks, !stopping else { return }
        restartStream()
        await checkIfDue()
    }

    func checkIfDue() async {
        // The server sends the current version on connect. Skip the redundant
        // launch lookup, but never let a stale stream suppress the periodic audit.
        if prepared == nil, let signal = currentSignalAt, now() - signal < 60 {
            currentSignalAt = nil
            return
        }
        guard lastLookup.map({ now() - $0 < 60 }) != true else { return }
        await check()
    }

    func receiveReleaseHint(_ version: String) async {
        guard automaticChecks, !stopping, !replacing, !Task.isCancelled else { return }
        if version == CydeckVersion.current {
            currentSignalAt = now()
            return
        }
        guard let current = UpdateRelease.components(CydeckVersion.current),
              let next = UpdateRelease.components(version), current.lexicographicallyPrecedes(next),
              prepared?.release.version != version, lastHint.map({ now() - $0 < 60 }) != true else { return }
        lastHint = now()
        // Present the signal before awaiting the network. A hint can join a silent
        // lookup but must never displace an already prepared or in-flight release.
        if prepared == nil, notice?.transit == nil, notice?.phase != .failed(.recovery),
           notice?.phase.busy != true, signalAt == nil {
            signalAt = now()
            if preparation == nil { manualOffer = false }
            show(.checking)
        }
        if let pending = preparation {
            await pending.value
            guard !Task.isCancelled, prepared?.release.version != version else { return }
        }
        await check()
    }

    private static func acknowledge(_ token: UUID) {
        DistributedNotificationCenter.default().postNotificationName(ready, object: token.uuidString,
                                                                     userInfo: nil, deliverImmediately: true)
    }

    /// The original process stays on screen while this window is transparent.
    /// A drawable presentation, not merely a submitted command buffer, is the
    /// barrier for scheduling the shared release and later retiring its owner.
    private func receive(token: UUID, focus: Point2D) async {
        func waitForFrame(after time: Double) async -> Bool {
            for _ in 0..<120 {
                if let renderer = panel?.swiftalHostView?.metalView.renderer,
                   renderer.lastPresentedClock > time { return true }
                if stopping || Task.isCancelled { return false }
                try? await Task.sleep(for: .milliseconds(40))
            }
            return false
        }
        guard await waitForFrame(after: 0) else { return }
        if handoff?.isHistory == true {
            // First present a transparent, fully laid-out receiving instrument.
            // The original window remains locked underneath until a live frame is on screen.
            let release = now()
            show(.complete, transit: .arriving(origin: focus, release: release))
            guard await waitForFrame(after: release) else { return }
            Self.acknowledge(token)
            await finishArrival(focus: focus, release: release)
            return
        }
        let release = now() + 1.55
        let wallRelease = Date.timeIntervalSinceReferenceDate + 1.55
        show(.complete, transit: .arriving(origin: focus, release: release))
        DistributedNotificationCenter.default().postNotificationName(Self.release, object: token.uuidString,
            userInfo: ["time": wallRelease], deliverImmediately: true)
        guard await waitForFrame(after: release + 0.65) else { return }
        Self.acknowledge(token)
        await finishArrival(focus: focus, release: release)
    }

    private var arrivalDuration: Double {
        guard handoff?.isHistory == true else { return ParticleAttraction.burstDuration }
        return display().reduceMotion ? 0 : HistoryDrive.returnDuration
    }

    private func finishArrival(focus: Point2D, release: Double) async {
        let remaining = max(0, release + arrivalDuration - now())
        do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
        if !stopping, notice?.transit == .arriving(origin: focus, release: release) {
            let deadline = release + arrivalDuration + 12
            show(deadline > now() ? .complete : nil, deadline: deadline)
        }
    }

    private func persist() {
        guard let storage, !stopping else { return }
        guard let notice else { try? storage.save(nil); return }
        // Once the receiver has scheduled its burst it owns this receipt.
        if case .departing(_, .some) = notice.transit { return }
        var burst: Double?
        if case .arriving(_, let release) = notice.transit { burst = release }
        do {
            try storage.save(.init(version: CydeckVersion.current, phase: notice.phase, offer: notice.release,
                                   verifiedAt: verifiedAt, changedAt: now(), expiresAt: expiration,
                                   burstAt: burst, geometry: handoff, manual: manualOffer,
                                   approval: replacing ? approval : nil, signalAt: notice.signalAt, motion: motion))
        } catch { NSLog("Cydeck could not persist update state: %@", error.localizedDescription) }
    }

    /// Reconstruct visual time, but derive installation and transfer progress from the actual files.
    @discardableResult
    func restoreSavedState(restoreWindow: (UpdateHandoff) -> Point2D? = { _ in nil }) -> Task<Void, Never>? {
        guard notice == nil, preparation == nil, !stopping, let storage, let saved = storage.load() else { return nil }
        let time = now()
        let deadline = min(time + 12, saved.expiresAt ?? saved.changedAt + 12)
        manualOffer = saved.manual
        if case .failed(.recovery) = saved.phase {
            show(saved.phase, deadline: deadline)
            return nil
        }
        if saved.version != CydeckVersion.current {
            // A swap may have succeeded before either process could acknowledge it.
            if saved.offer?.version == CydeckVersion.current, [.installing, .restarting].contains(saved.phase),
               deadline > time { show(.complete, deadline: deadline) }
            else { try? storage.save(nil) }
            return nil
        }
        if saved.phase == .complete, let burst = saved.burstAt {
            let release = min(time + 1.55, burst)
            let end = release + (saved.geometry?.isHistory == true ? HistoryDrive.returnDuration : ParticleAttraction.burstDuration)
            if end > time, let geometry = saved.geometry, let focus = restoreWindow(geometry) {
                handoff = geometry
                show(.complete, transit: .arriving(origin: focus, release: release))
                return Task { await finishArrival(focus: focus, release: release) }
            }
            if end + 12 > time { show(.complete, deadline: end + 12) }
            else { try? storage.save(nil) }
            return nil
        }
        switch saved.phase {
        case .current, .complete, .unavailable:
            if deadline > time { show(saved.phase, deadline: deadline) }
            else { try? storage.save(nil) }
            return nil
        case .failed:
            verifiedAt = saved.verifiedAt.map { min(time, $0) }
            offer = saved.offer
            show(saved.phase, deadline: deadline)
            return nil
        case .checking:
            if automaticChecks || saved.manual, let start = saved.signalAt {
                signalAt = min(start, time)
                show(.checking)
            }
            return beginCheck(manual: saved.manual)
        default: break
        }
        guard let latest = saved.offer, let current = UpdateRelease.components(CydeckVersion.current),
              let next = UpdateRelease.components(latest.version), current.lexicographicallyPrecedes(next) else {
            try? storage.save(nil)
            return nil
        }
        let verified = [.ready, .installing, .restarting].contains(saved.phase)
        guard automaticChecks || saved.manual || verified else { return nil }
        attemptID = UUID()
        offer = latest
        verifiedAt = saved.verifiedAt.map { min($0, time) }
        signalAt = saved.signalAt.map { min($0, verifiedAt ?? time) }
        motion = saved.motion?.restored(at: time)
        automaticPreparation = !verified && !saved.manual
        let candidate = verified ? storage.staged(for: latest) : nil
        if let candidate {
            if saved.phase == .installing, let click = saved.approval,
               click.matches(candidate), verifiedAt != nil {
                handoff = saved.geometry
                // commit() checks both signatures and the installed version again before swap.
                return install(candidate, click: click)
            }
            // The persisted click affordance cannot authorize unvalidated staging.
            verifiedAt = verifiedAt ?? min(time, saved.changedAt)
            // Keep the original receipt until validation finishes. A second
            // restart during this check can still find the staged copy.
            show(.verifying, saveReceipt: false)
        } else {
            let progress = storage.downloaded(latest)
            let phase: UpdatePhase = progress == 100 ? .verifying : .downloading(progress)
            // Chunk notifications are deliberately not journalled. Restore
            // the actual transfer checkpoint before starting the new clock.
            verifiedAt = nil
            if signalAt != nil && progress > 0 {
                let confirmed = UpdateMotion.limit(for: phase)
                motion = UpdateMotion(origin: time - confirmed * UpdateEcho.assemblyDuration, limit: confirmed)
            }
            show(phase)
        }
        let task = Task {
            defer { preparation = nil }
            do {
                if let candidate {
                    try await operations.revalidate(candidate)
                    try Task.checkCancellation()
                    prepared = candidate
                } else {
                    try await prepareOffer(latest)
                }
                show(.ready)
            } catch {
                guard !stopping, !replacing else { return }
                if Task.isCancelled {
                    if automaticPreparation { show(nil) }
                    return
                }
                prepared = nil
                if let candidate { await candidate.discard() }
                if error is URLError { show(.unavailable) }
                else { show(.failed(error as? UpdateFailure ?? .install)) }
            }
        }
        preparation = task
        return task
    }

    func check(manual: Bool = false) async {
        // A manual request immediately after opting out must not join the cancelled transfer.
        if let preparation, preparation.isCancelled { await preparation.value }
        await beginCheck(manual: manual)?.value
    }

    private func beginCheck(manual: Bool) -> Task<Void, Never>? {
        guard !stopping, !replacing, notice?.transit == nil, manual || automaticChecks,
              notice?.phase != .failed(.recovery) else { return nil }
        let previous = offer
        if manual {
            // A menu request can join a silent lookup while it is awaiting the network.
            // Keep one transfer, but report its result to the user who asked for it.
            automaticPreparation = false
            manualOffer = true
            if preparation != nil, let phase = notice?.phase,
               phase.busy || phase == .ready || phase == .checking {
                show(phase)
            } else if prepared == nil {
                offer = nil
                attemptID = UUID()
                show(.checking)
            }
        }
        if let preparation { return preparation }
        automaticPreparation = !manual
        let task = Task {
            defer { preparation = nil }
            await prepareLatest(previous: previous)
        }
        preparation = task
        return task
    }

    private func prepareLatest(previous: UpdateRelease?) async {
        guard !Task.isCancelled else { return }
        lastLookup = now()
        do {
            let latest = try await operations.latest()
            try Task.checkCancellation()
            let manual = !automaticPreparation
            if let prepared, prepared.release == latest {
                if manual { show(.ready) }
                return
            }

            let obsolete = prepared
            prepared = nil
            offer = latest
            attemptID = UUID()
            // A new staging attempt needs its own verification clock, even if
            // installation failed and the server offers the same release again.
            verifiedAt = nil
            if latest != previous && notice?.phase != .checking { signalAt = nil; motion = nil }
            manualOffer = manual
            handoff = nil
            guard let latest else {
                show(manual ? .current : nil)
                await obsolete?.discard()
                return
            }
            // Polls and manual checks have no push. Their first real signal is
            // the newer release returned by the metadata lookup.
            if signalAt == nil { signalAt = now() }
            show(.available)
            await obsolete?.discard()
            try Task.checkCancellation()
            try await prepareOffer(latest)
            show(.ready)
        } catch {
            if Task.isCancelled {
                if !stopping && (notice?.phase == .checking || (notice?.phase.busy == true && !replacing)) { show(nil) }
            } else if prepared != nil {
                // A failed metadata refresh does not invalidate a previous verified download.
                if !automaticPreparation { show(.ready) }
            } else if let failure = error as? UpdateFailure {
                show(.failed(failure))
            } else if !automaticPreparation || notice?.phase.busy == true || signalAt != nil {
                if let lookup = error as? UpdateRelease.LookupFailure {
                    show(.unavailable, diagnostic: lookup.detail)
                } else {
                    show(error is URLError ? .unavailable : .failed(.install))
                }
            }
        }
    }

    private func prepareOffer(_ latest: UpdateRelease) async throws {
        let id = attemptID
        let candidate = try await operations.prepare(latest, { [weak self] phase in
            await self?.progress(phase, attempt: id)
        }, { [weak self] check in
            await self?.inspecting(check, attempt: id)
        }, { [weak self] offset in
            guard latest.bytes > 0, (0...latest.bytes).contains(offset) else { return }
            await self?.progress(.downloading(Int(offset*100/latest.bytes)), attempt: id, offset: offset)
        })
        guard !Task.isCancelled else {
            if !stopping || storage == nil { await candidate.discard() }
            throw CancellationError()
        }
        prepared = candidate
        verifiedAt = verifiedAt ?? now()
    }

    private var assemblyRemaining: Double {
        guard usesAltUpdates, let verifiedAt else { return 0 }
        let options = display()
        guard options.gutterEffects && !options.reduceMotion else { return 0 }
        let start = motion?.origin ?? UpdateEcho.assemblyStart(signalAt: signalAt, verifiedAt: verifiedAt)
        return max(0, start + UpdateEcho.assemblyDuration - now())
    }

    func refreshAssembly() {
        guard !stopping, let notice else { return }
        if notice.phase == .ready, notice.assembling != (assemblyRemaining > 0) {
            show(.ready)
        }
    }

    private func show(_ phase: UpdatePhase?, transit: UpdateTransit? = nil,
                      deadline: Double? = nil, diagnostic: String? = nil, saveReceipt: Bool = true, offset: Int64? = nil) {
        defer { updateSound?.setNotice(panel?.altUpdate) }
        let previous = notice?.phase
        let transferred = notice?.transferPercent
        let previousOffset = notice?.release == offer ? notice?.receivedBytes : nil
        expiration = nil
        expiry?.cancel()
        if phase?.isPreparing != true && phase != .ready && transit == nil { signalAt = nil }
        if let signalAt, let phase {
            // A restored verified offer is revalidated with input disabled.
            // Never rewind a completed timeline during this check.
            if motion == nil {
                let origin = verifiedAt.map { UpdateEcho.assemblyStart(signalAt: signalAt, verifiedAt: $0) } ?? signalAt
                motion = UpdateMotion(origin: origin, limit: verifiedAt == nil ? UpdateMotion.limit(for: phase) : 1)
            }
            if verifiedAt == nil || phase == .ready {
                motion?.advance(to: phase, at: now())
            }
        } else {
            motion = nil
        }
        let delay = phase == .ready ? assemblyRemaining : 0
        notice = phase.map {
            UpdateNotice(phase: $0, release: offer, attemptID: attemptID,
                         verifiedAt: $0 == .ready || transit != nil ? verifiedAt : nil, transit: transit,
                         diagnostic: diagnostic, signalAt: signalAt,
                         motion: motion, assembling: delay > 0, lastTransfer: $0 == .offline ? transferred : nil,
                         receivedBytes: $0 == .offline ? previousOffset : offset)
        }
        panel?.softwareUpdate = notice
        guard let notice else { persist(); return }
        if delay > 0 {
            // Only schedule the next state change. Metal owns every frame between
            // the initial signal, the sealed hold and the final install affordance.
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, self.notice == notice else { return }
                self.refreshAssembly()
            }
        } else if case .departing(let commit, nil) = transit {
            // Only change the status at confirmed wait thresholds. No per-frame
            // timer, extra authorization, or estimate of remaining install time.
            expiry = Task { [weak self] in
                for threshold in [3, 10, 30, 60] {
                    guard let time = self?.now() else { return }
                    let delay = max(0, commit + Double(threshold) - time)
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    guard let self, !self.stopping, self.notice?.transit == transit,
                          self.notice?.phase == phase else { return }
                    self.notice?.waitedSeconds = threshold
                    self.panel?.softwareUpdate = self.notice
                }
            }
        } else if !notice.phase.busy && notice.phase != .checking && notice.phase != .ready && transit == nil {
            let end = deadline ?? now() + 12
            expiration = end
            let remaining = max(0, end - now())
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                guard let self, self.notice == notice else { return }
                switch notice.phase {
                case .current, .complete, .unavailable: self.show(nil)
                default: break
                }
            }
        }
        // The file length, not the last notification, records individual chunks.
        if case .downloading = previous, case .downloading = phase { return }
        if saveReceipt { persist() }
    }

    /// Accept actions only from the offer currently displayed in the deck.
    @discardableResult
    func act(_ presented: UpdateNotice) -> Task<Void, Never>? {
        guard !stopping, notice == presented, presented.phase.action != nil else { return nil }
        guard presented.phase == .ready else { return beginCheck(manual: true) }
        guard presented.canInstall, assemblyRemaining == 0,
              let prepared, prepared.release == presented.release else { return nil }
        preparation?.cancel() // A background metadata refresh may still be in flight.
        self.prepared = nil
        handoff = nil
        if !usesAltUpdates, let panel, let window = panel.window, window.isVisible {
            let size = Size2D(width: Float(window.frame.width), height: Float(window.frame.height))
            let pose = HistoryPlacement(presented, compact: panel.deck.isCompact, size: size)
            handoff = UpdateHandoff(frame: window.frame, focus: pose.center, hud: panel.deck.isCompact, his: true)
        } else if let panel, panel.deck.isCompact, let hud = panel.deck.hud,
           let window = panel.window, window.isVisible {
            handoff = UpdateHandoff(frame: window.frame, focus: hud.updatePose.focus, hud: true)
        } else if usesAltUpdates, presented.holdsScreen(display()), let panel, panel.isExposed, let frame = panel.window?.frame,
                  let flow = panel.swiftalHostView?.engine.latestScene?.particleAttraction {
            handoff = UpdateHandoff(frame: frame, focus: flow.center)
        }
        let click = UpdateStorage.Approval(id: UUID(), release: prepared.release, time: now())
        if storage != nil {
            do { try click.record(in: prepared) }
            catch { NSLog("Cydeck could not save the install action: %@", error.localizedDescription) }
        }
        return install(prepared, click: click)
    }

    private func install(_ prepared: UpdateInstaller.Prepared, click: UpdateStorage.Approval) -> Task<Void, Never> {
        approval = click
        let commit = min(click.time, now())
        let options = display()
        let animate = handoff?.isHistory == true || (usesAltUpdates && handoff != nil && options.gutterEffects && !options.reduceMotion)
        show(.installing, transit: animate ? .departing(commit: commit, release: nil) : nil)
        return Task {
            do {
                try await operations.commit(prepared) {
                    await self.relaunch(at: Bundle.main.bundleURL)
                }
                // Do not publish a normal panel between the last particles and termination.
                self.notice = nil
                operations.terminate()
            } catch let failure as UpdateFailure {
                show(.failed(failure))
            } catch {
                show(.failed(.install))
            }
        }
    }

    private func inspecting(_ check: UpdateInstaller.Check, attempt: UUID?) {
        guard !usesAltUpdates, !stopping, !Task.isCancelled, attempt == attemptID,
              notice?.phase == .verifying else { return }
        notice?.inspection = check
        panel?.softwareUpdate = notice
    }

    private func progress(_ phase: UpdatePhase, attempt: UUID?, offset: Int64? = nil) {
        guard !stopping, attempt == attemptID, !Task.isCancelled else { return }
        switch (notice?.phase, phase) {
        case (.available, .verifying), (.available, .downloading), (.offline, .downloading),
             (.downloading, .downloading(0)), (.downloading, .offline), (.downloading, .verifying):
            break
        case let (.downloading(previous), .downloading(next)) where next > previous || (next == previous && offset != nil && notice?.receivedBytes == nil):
            break
        default: return
        }
        show(phase, offset: offset)
    }

    func shouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !replacing else { return .terminateCancel }
        guard prepared != nil || preparation != nil else { return .terminateNow }
        stopping = true
        Task {
            await shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func shutdown() async {
        stopping = true
        updateSound?.setNotice(nil)
        polling?.cancel()
        stream?.cancel()
        expiry?.cancel()
        displayObserver = nil
        preparation?.cancel()
        await preparation?.value
        let staged = prepared
        prepared = nil
        if storage == nil {
            show(nil)
            await staged?.discard()
        }
    }

    private func relaunch(at installed: URL) async -> Bool {
        if handoff?.isHistory == true { panel?.beforeReplacement?() }
        show(.restarting, transit: notice?.transit)
        return await Self.launchReplacement(at: installed, reopenPanel: handoff.map { !$0.isHUD } ?? (panel?.isExposed == true),
                                            handoff: handoff) { [weak self] release in
            guard let self, case .departing(let commit, _) = self.notice?.transit else { return }
            self.show(.restarting, transit: .departing(commit: commit, release: release))
        } != nil
    }

    static func launchReplacement(at installed: URL, reopenPanel: Bool, handoff: UpdateHandoff? = nil,
                                  onRelease: @escaping @MainActor (Double) -> Void = { _ in }) async -> NSRunningApplication? {
        let token = UUID().uuidString
        let center = DistributedNotificationCenter.default()
        let latch = LaunchLatch()
        let observer = center.addObserver(forName: Self.ready, object: token, queue: .main) { _ in
            Task { @MainActor in latch.ready = true }
        }
        let releaseObserver = center.addObserver(forName: Self.release, object: token, queue: .main) { note in
            guard let time = note.userInfo?["time"] as? Double, time.isFinite,
                  abs(time - Date.timeIntervalSinceReferenceDate) < 3 else { return }
            let release = GPUMotionClock.now() + (time - Date.timeIntervalSinceReferenceDate)
            Task { @MainActor in
                guard !latch.expired && !latch.ready && !latch.releasing else { return }
                latch.releasing = true
                onRelease(release)
            }
        }
        defer { center.removeObserver(observer); center.removeObserver(releaseObserver) }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = false
        config.arguments = [Self.launchFlag, token] + (reopenPanel ? ["--cydeck-restore-panel"] : [])
        if let handoff { config.arguments += handoff.arguments }
        NSWorkspace.shared.openApplication(at: installed, configuration: config) { app, _ in
            Task { @MainActor in
                guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                      app.bundleURL?.resolvingSymlinksInPath() == installed.resolvingSymlinksInPath() else {
                    latch.failed = true
                    return
                }
                if latch.expired { app.terminate() }
                else { latch.app = app }
            }
        }
        for _ in 0..<150 {
            if latch.failed || latch.app?.isTerminated == true { return nil }
            if let app = latch.app, latch.ready && app.isFinishedLaunching { return app }
            try? await Task.sleep(for: .milliseconds(100))
        }
        latch.expired = true
        latch.app?.terminate()
        return nil
    }

    @MainActor private final class LaunchLatch {
        var app: NSRunningApplication?
        var ready = false
        var releasing = false
        var failed = false
        var expired = false
    }
}
