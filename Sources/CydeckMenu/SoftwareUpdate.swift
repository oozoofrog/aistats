import AppKit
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
    let topLeft: CGPoint
    let cube: CGPoint
    var isValid: Bool {
        [topLeft.x, topLeft.y, cube.x, cube.y].allSatisfy { $0.isFinite && abs($0) < 1_000_000 }
    }

    init(frame: CGRect, focus: Point2D) {
        topLeft = CGPoint(x: frame.minX, y: frame.maxY)
        cube = CGPoint(x: frame.minX + CGFloat(focus.x), y: frame.maxY - CGFloat(focus.y))
    }

    var arguments: [String] {
        [Self.flag] + [topLeft.x, topLeft.y, cube.x, cube.y].map { String(Double($0)) }
    }

    init?(arguments: [String]) {
        guard let index = arguments.firstIndex(of: Self.flag) else { return nil }
        let p = arguments.dropFirst(index + 1).prefix(4).compactMap { Double($0) }
        guard p.count == 4, p.allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }) else { return nil }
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
    /// Shared by the panel and alert. Reopening an offer must not replay its pulse.
    var verifiedAt: Double? = nil
    var transit: UpdateTransit? = nil
    var automaticInstall = false
    var diagnostic: String?

    var detail: String {
        switch phase {
        case .ready: return L10n.text(automaticInstall ? "update.installSoon" : "update.automatic")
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
        var prepare: @MainActor (UpdateRelease, @escaping UpdateInstaller.Progress) async throws -> UpdateInstaller.Prepared = {
            try await UpdateInstaller.prepare($0, installed: Bundle.main.bundleURL, report: $1)
        }
        var revalidate: @MainActor (UpdateInstaller.Prepared) async throws -> Void = {
            try await UpdateInstaller.revalidate($0, installed: Bundle.main.bundleURL)
        }
        var commit: @MainActor (UpdateInstaller.Prepared, @escaping @Sendable () async -> Bool) async throws -> Void = {
            try await UpdateInstaller.commit($0, installed: Bundle.main.bundleURL, launch: $1)
        }
        var terminate: @MainActor () -> Void = { NSApp.terminate(nil) }
        var waitForInstall: @MainActor () async throws -> Void = {
            try await Task.sleep(for: .seconds(12))
        }
    }

    private let operations: Operations
    private let defaults: UserDefaults
    private let storage: UpdateStorage?
    private let now: () -> Double
    private var expiration: Double?
    private var manualOffer = false
    private var approval: UpdateStorage.Approval?
    private var offer: UpdateRelease?
    private var prepared: UpdateInstaller.Prepared?
    private var verifiedAt: Double?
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
    private(set) var scheduledInstall: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private(set) var notice: UpdateNotice?
    private let alert = UpdateAlert()
    private var updateSound: UpdateSoundPlayer?
    private weak var panel: PanelHost?
    private var anchor: () -> CGRect? = { nil }

    init(operations: Operations? = nil, defaults: UserDefaults = .standard, storage: UpdateStorage? = nil,
         now: @escaping () -> Double = GPUMotionClock.now) {
        var live = Operations()
        live.prepare = { release, report in
            try await UpdateInstaller.prepare(release, installed: Bundle.main.bundleURL, storage: storage, report: report)
        }
        self.operations = operations ?? live
        self.storage = storage
        self.now = now
        self.defaults = defaults
    }

    var automaticChecks: Bool {
        get { !defaults.bool(forKey: "update.disableChecks") }
        set {
            defaults.set(!newValue, forKey: "update.disableChecks")
            if !newValue && automaticPreparation { preparation?.cancel() }
            if !newValue {
                cancelScheduledInstall()
                if notice?.automaticInstall == true { show(.ready) }
            }
            if polling != nil { restartStream() }
        }
    }

    private static let lastShown = "update.lastNotified"
    private static let launchFlag = "--cydeck-update-ready"
    private static let ready = Notification.Name("com.oozoofrog.cydeck.updateReady")
    private static let release = Notification.Name("com.oozoofrog.cydeck.updateRelease")
    var replacing: Bool { notice?.phase == .installing || notice?.phase == .restarting }

    func start(panel: PanelHost, anchor: @escaping () -> CGRect?, open: () -> Void,
               restore: (UpdateHandoff) -> Point2D?) {
        guard Bundle.main.bundleIdentifier == UpdateInstaller.bundleID else { return }
        self.panel = panel
        updateSound = UpdateSoundPlayer(settings: .shared, visible: { [weak panel, weak alert] in
            if alert?.isExposed == true { return true }
            guard let window = panel?.window else { return false }
            return window.isVisible && window.occlusionState.contains(.visible)
        }, now: now)
        self.anchor = anchor
        panel.onUpdate = { [weak self] notice in self?.act(notice) }
        alert.install = { [weak self] notice in self?.act(notice, fromAlert: true) }
        alert.onDismiss = { [weak self] in self?.hideAlert() }
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: Self.launchFlag), index + 1 < args.count,
           let token = UUID(uuidString: args[index + 1]) {
            if let origin = UpdateHandoff(arguments: args), let focus = restore(origin) {
                handoff = origin
                Task { await self.receive(token: token, focus: focus) }
            } else {
                if args.contains("--cydeck-restore-panel") { open() }
                show(.complete, notify: !panel.isExposed)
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
        // A notification can arrive during a previous lookup or a restored bundle check.
        await preparation?.value
        guard !Task.isCancelled, prepared?.release.version != version else { return }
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
        let release = now() + 1.55
        let wallRelease = Date.timeIntervalSinceReferenceDate + 1.55
        show(.complete, transit: .arriving(origin: focus, release: release))
        DistributedNotificationCenter.default().postNotificationName(Self.release, object: token.uuidString,
            userInfo: ["time": wallRelease], deliverImmediately: true)
        guard await waitForFrame(after: release + 0.65) else { return }
        Self.acknowledge(token)
        await finishArrival(focus: focus, release: release)
    }

    private func finishArrival(focus: Point2D, release: Double) async {
        let remaining = max(0, release + ParticleAttraction.burstDuration - now())
        do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
        if !stopping, notice?.transit == .arriving(origin: focus, release: release) {
            let deadline = release + ParticleAttraction.burstDuration + 12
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
                                   burstAt: burst, geometry: handoff, manual: manualOffer, alert: alert.isVisible,
                                   approval: replacing ? approval : nil))
        } catch { NSLog("Cydeck could not persist update state: %@", error.localizedDescription) }
    }

    /// Reconstruct visual time, but derive installation and transfer progress from the actual files.
    @discardableResult
    func restoreSavedState(restoreWindow: (UpdateHandoff) -> Point2D? = { _ in nil }) -> Task<Void, Never>? {
        guard notice == nil, preparation == nil, !stopping, let storage, let saved = storage.load() else { return nil }
        let time = now()
        let deadline = min(time + 12, saved.expiresAt ?? saved.changedAt + 12)
        let notify = saved.alert && (saved.expiresAt == nil || deadline > time)
        manualOffer = saved.manual
        if case .failed(.recovery) = saved.phase {
            show(saved.phase, notify: notify, deadline: deadline)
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
            let end = release + ParticleAttraction.burstDuration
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
            if deadline > time { show(saved.phase, notify: notify, deadline: deadline) }
            else { try? storage.save(nil) }
            return nil
        case .failed:
            verifiedAt = saved.verifiedAt.map { min(time, $0) }
            offer = saved.offer
            show(saved.phase, notify: notify, deadline: deadline)
            return nil
        case .checking:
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
        automaticPreparation = !verified && !saved.manual
        let candidate = verified ? storage.staged(for: latest) : nil
        if let candidate {
            if saved.phase == .installing, let click = saved.approval,
               click.matches(candidate), verifiedAt != nil {
                handoff = saved.geometry
                // commit() checks both signatures and the installed version again before swap.
                return install(candidate, click: click, notify: notify)
            }
            prepared = candidate
            verifiedAt = verifiedAt ?? min(time, saved.changedAt)
            show(.ready, notify: notify)
        } else {
            let progress = storage.downloaded(latest)
            show(progress == 100 ? .verifying : .downloading(progress), notify: notify)
        }
        let task = Task {
            defer { preparation = nil }
            do {
                if let candidate { try await operations.revalidate(candidate) }
                else {
                    try await prepareOffer(latest)
                    show(.ready)
                }
            } catch {
                guard !stopping, !replacing else { return }
                if Task.isCancelled {
                    if automaticPreparation { show(nil) }
                    return
                }
                prepared = nil
                if let candidate { await candidate.discard() }
                if error is URLError { show(.offline) }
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
                show(phase, notify: true)
            } else if prepared == nil {
                offer = nil
                attemptID = UUID()
                show(.checking, notify: true)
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
                scheduleInstall()
                if manual || notice?.automaticInstall != (scheduledInstall != nil) {
                    show(.ready, notify: manual)
                }
                return
            }

            let obsolete = prepared
            prepared = nil
            offer = latest
            attemptID = UUID()
            if latest != previous { verifiedAt = nil }
            manualOffer = manual
            handoff = nil
            guard let latest else {
                show(manual ? .current : nil)
                await obsolete?.discard()
                return
            }
            let first = defaults.string(forKey: Self.lastShown) != latest.version
            show(.available, notify: manual || (first && panel?.isExposed != true))
            defaults.set(latest.version, forKey: Self.lastShown)
            await obsolete?.discard()
            try Task.checkCancellation()
            try await prepareOffer(latest)
            scheduleInstall()
            show(.ready)
        } catch {
            if Task.isCancelled {
                if !stopping && (notice?.phase == .checking || (notice?.phase.busy == true && !replacing)) { show(nil) }
            } else if prepared != nil {
                // A failed metadata refresh does not invalidate a previous verified download.
                if !automaticPreparation { show(.ready, notify: true) }
            } else if let failure = error as? UpdateFailure {
                show(.failed(failure))
            } else if !automaticPreparation || notice?.phase.busy == true {
                if let lookup = error as? UpdateRelease.LookupFailure {
                    show(.unavailable, diagnostic: lookup.detail)
                } else if storage != nil && offer != nil && error is URLError { show(.offline) }
                else { show(error is URLError ? .unavailable : .failed(.install)) }
            }
        }
    }

    private func prepareOffer(_ latest: UpdateRelease) async throws {
        let id = attemptID
        let candidate = try await operations.prepare(latest) { [weak self] phase in
            await self?.progress(phase, attempt: id)
        }
        guard !Task.isCancelled else {
            if !stopping || storage == nil { await candidate.discard() }
            throw CancellationError()
        }
        prepared = candidate
        verifiedAt = verifiedAt ?? now()
    }

    private func show(_ phase: UpdatePhase?, notify: Bool = false, transit: UpdateTransit? = nil,
                      deadline: Double? = nil, diagnostic: String? = nil) {
        if phase != .ready { cancelScheduledInstall() }
        defer { updateSound?.setNotice(notice) }
        let previous = notice?.phase
        expiration = nil
        expiry?.cancel()
        notice = phase.map {
            UpdateNotice(phase: $0, release: offer, attemptID: attemptID,
                         verifiedAt: $0 == .ready || transit != nil ? verifiedAt : nil, transit: transit,
                         automaticInstall: $0 == .ready && scheduledInstall != nil, diagnostic: diagnostic)
        }
        panel?.softwareUpdate = notice
        guard let notice else { alert.close(); persist(); return }
        if panel != nil && (notify || alert.isVisible) {
            alert.show(notice, under: anchor(), avoiding: panel?.isExposed == true ? panel?.window?.frame : nil)
        }
        if !notice.phase.busy && notice.phase != .checking && notice.phase != .ready && transit == nil {
            let end = deadline ?? now() + 12
            expiration = end
            let remaining = max(0, end - now())
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                guard let self, self.notice == notice else { return }
                self.hideAlert()
                switch notice.phase {
                case .current, .complete, .unavailable: self.show(nil)
                default: break
                }
            }
        }
        // The file length, not the last notification, records individual chunks.
        if case .downloading = previous, case .downloading = phase { return }
        persist()
    }

    func hideAlert() {
        alert.close()
        updateSound?.refresh()
        if notice != nil { persist() }
    }

    private func cancelScheduledInstall() {
        scheduledInstall?.cancel()
        scheduledInstall = nil
    }

    /// Schedule only after an authoritative feed check. Restoring a cached
    /// ready state alone must never start an unattended exchange.
    private func scheduleInstall() {
        guard automaticChecks, !stopping, !Task.isCancelled, scheduledInstall == nil,
              let attemptID, let staged = prepared else { return }
        let wait = operations.waitForInstall
        scheduledInstall = Task { [weak self] in
            do { try await wait() } catch { return }
            guard let self, !Task.isCancelled, !self.stopping, self.automaticChecks,
                  let shown = self.notice, shown.attemptID == attemptID,
                  shown.automaticInstall, shown.release == staged.release,
                  self.prepared?.folder == staged.folder else { return }
            self.scheduledInstall = nil
            let useAlert = self.panel?.isExposed != true && self.alert.isExposed
            await self.accept(shown, fromAlert: useAlert, automatic: true)?.value
        }
    }

    /// The panel and alert must both present the current offer. Retries only prepare another candidate.
    @discardableResult
    func act(_ presented: UpdateNotice, fromAlert: Bool = false) -> Task<Void, Never>? {
        accept(presented, fromAlert: fromAlert, automatic: false)
    }

    private func accept(_ presented: UpdateNotice, fromAlert: Bool, automatic: Bool) -> Task<Void, Never>? {
        guard !stopping, notice == presented, presented.phase.action != nil else { return nil }
        guard presented.phase == .ready else { return beginCheck(manual: true) }
        guard let prepared, prepared.release == presented.release else { return nil }
        cancelScheduledInstall()
        preparation?.cancel() // A background metadata refresh may still be in flight.
        self.prepared = nil
        handoff = nil
        if presented.holdsScreen(.current) {
            if fromAlert, let frame = alert.visibleFrame {
                handoff = UpdateHandoff(frame: frame, focus: Point2D(x: Float(frame.width / 2), y: Float(frame.height / 2)))
            } else if let panel, panel.isExposed, let frame = panel.window?.frame,
                      let flow = panel.swiftalHostView?.engine.latestScene?.particleAttraction {
                handoff = UpdateHandoff(frame: frame, focus: flow.center)
            }
        }
        if !fromAlert { alert.close() }
        // Automatic installs never manufacture a durable click. A restart
        // before the swap will require another feed check and verification.
        if automatic { return install(prepared, click: nil, notify: false) }
        let click = UpdateStorage.Approval(id: UUID(), release: prepared.release, time: now())
        if storage != nil {
            do { try click.record(in: prepared) }
            catch { NSLog("Cydeck could not save the install action: %@", error.localizedDescription) }
        }
        return install(prepared, click: click, notify: false)
    }

    private func install(_ prepared: UpdateInstaller.Prepared, click: UpdateStorage.Approval?,
                         notify: Bool) -> Task<Void, Never> {
        approval = click
        let commit = min(click?.time ?? now(), now())
        show(.installing, notify: notify, transit: handoff == nil ? nil : .departing(commit: commit, release: nil))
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

    private func progress(_ phase: UpdatePhase, attempt: UUID?) {
        guard !stopping, attempt == attemptID, !Task.isCancelled else { return }
        switch (notice?.phase, phase) {
        case (.available, .verifying), (.available, .downloading), (.offline, .downloading),
             (.downloading, .downloading(0)), (.downloading, .offline), (.downloading, .verifying):
            break
        case let (.downloading(previous), .downloading(next)) where next > previous:
            break
        default: return
        }
        show(phase)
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
        cancelScheduledInstall()
        expiry?.cancel()
        preparation?.cancel()
        await preparation?.value
        let staged = prepared
        prepared = nil
        if storage == nil {
            show(nil)
            await staged?.discard()
        } else {
            // Do not erase the last durable state just to tear down a window.
            alert.close()
        }
    }

    private func relaunch(at installed: URL) async -> Bool {
        show(.restarting, transit: notice?.transit)
        return await Self.launchReplacement(at: installed, reopenPanel: panel?.isExposed == true || handoff != nil,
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
