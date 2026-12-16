import AppKit
import CydeckCore

enum UpdatePhase: Equatable, Sendable {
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

struct UpdateNotice: Equatable, Sendable {
    var phase: UpdatePhase
    var release: UpdateRelease?
    /// Binds a queued UI action to the preparation the user actually saw.
    var attemptID: UUID? = nil

    var detail: String {
        switch phase {
        case .ready: return L10n.text("update.automatic")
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
        var commit: @MainActor (UpdateInstaller.Prepared, @escaping @Sendable () async -> Bool) async throws -> Void = {
            try await UpdateInstaller.commit($0, installed: Bundle.main.bundleURL, launch: $1)
        }
        var terminate: @MainActor () -> Void = { NSApp.terminate(nil) }
    }

    private let operations: Operations
    private let defaults: UserDefaults
    private var offer: UpdateRelease?
    private var prepared: UpdateInstaller.Prepared?
    private var attemptID: UUID?
    private var preparation: Task<Void, Never>?
    private var automaticPreparation = false
    private var stopping = false
    private var polling: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private(set) var notice: UpdateNotice?
    private let alert = UpdateAlert()
    private weak var panel: PanelHost?
    private var anchor: () -> CGRect? = { nil }

    init(operations: Operations = Operations(), defaults: UserDefaults = .standard) {
        self.operations = operations
        self.defaults = defaults
    }

    var automaticChecks: Bool {
        get { !defaults.bool(forKey: "update.disableChecks") }
        set {
            defaults.set(!newValue, forKey: "update.disableChecks")
            if !newValue && automaticPreparation { preparation?.cancel() }
        }
    }

    private static let lastShown = "update.lastNotified"
    private static let launchFlag = "--cydeck-update-ready"
    private static let ready = Notification.Name("com.oozoofrog.cydeck.updateReady")
    var replacing: Bool { notice?.phase == .installing || notice?.phase == .restarting }

    func start(panel: PanelHost, anchor: @escaping () -> CGRect?, open: () -> Void) {
        guard Bundle.main.bundleIdentifier == UpdateInstaller.bundleID else { return }
        self.panel = panel
        self.anchor = anchor
        panel.onUpdate = { [weak self] notice in self?.act(notice) }
        alert.install = { [weak self] notice in self?.act(notice) }
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: Self.launchFlag), index + 1 < args.count,
           let token = UUID(uuidString: args[index + 1]) {
            if args.contains("--cydeck-restore-panel") { open() }
            show(.complete, notify: !panel.isExposed)
            DistributedNotificationCenter.default().postNotificationName(Self.ready, object: token.uuidString,
                                                                          userInfo: nil, deliverImmediately: true)
        }
        polling = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    func check(manual: Bool = false) async {
        // A manual request immediately after opting out must not join the cancelled transfer.
        if let preparation, preparation.isCancelled { await preparation.value }
        await beginCheck(manual: manual)?.value
    }

    private func beginCheck(manual: Bool) -> Task<Void, Never>? {
        guard !stopping, !replacing, manual || automaticChecks,
              notice?.phase != .failed(.recovery) else { return nil }
        if let preparation {
            if manual, let phase = notice?.phase { show(phase, notify: true) }
            return preparation
        }
        automaticPreparation = !manual
        let task = Task {
            defer { preparation = nil }
            await prepareLatest(manual: manual)
        }
        preparation = task
        return task
    }

    private func prepareLatest(manual: Bool) async {
        guard !Task.isCancelled else { return }
        if manual && prepared == nil {
            offer = nil
            attemptID = UUID()
            show(.checking, notify: true)
        }
        do {
            let latest = try await operations.latest()
            try Task.checkCancellation()
            if let prepared, prepared.release == latest {
                if manual { show(.ready, notify: true) }
                return
            }

            let obsolete = prepared
            prepared = nil
            offer = latest
            attemptID = UUID()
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
            let id = attemptID
            let candidate = try await operations.prepare(latest) { [weak self] phase in
                await self?.progress(phase, attempt: id)
            }
            guard !Task.isCancelled else {
                await candidate.discard()
                throw CancellationError()
            }
            prepared = candidate
            show(.ready)
        } catch {
            if Task.isCancelled {
                if notice?.phase == .checking || (notice?.phase.busy == true && !replacing) { show(nil) }
            } else if prepared != nil {
                // A failed metadata refresh does not invalidate a previous verified download.
                if manual { show(.ready, notify: true) }
            } else if let failure = error as? UpdateFailure {
                show(.failed(failure))
            } else if manual || notice?.phase.busy == true {
                show(error is URLError ? .unavailable : .failed(.install))
            }
        }
    }

    private func show(_ phase: UpdatePhase?, notify: Bool = false) {
        expiry?.cancel()
        notice = phase.map { UpdateNotice(phase: $0, release: offer, attemptID: attemptID) }
        panel?.softwareUpdate = notice
        guard let notice else { alert.close(); return }
        if panel != nil && (notify || alert.isVisible) {
            alert.show(notice, under: anchor(), avoiding: panel?.isExposed == true ? panel?.window?.frame : nil)
        }
        if !notice.phase.busy && notice.phase != .checking {
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                guard let self, self.notice == notice else { return }
                self.alert.close()
                switch notice.phase {
                case .current, .complete, .unavailable: self.show(nil)
                default: break
                }
            }
        }
    }

    func hideAlert() { alert.close() }

    /// The panel and alert must both present the current offer. Retries only prepare another candidate.
    @discardableResult
    func act(_ presented: UpdateNotice) -> Task<Void, Never>? {
        guard !stopping, notice == presented, presented.phase.action != nil else { return nil }
        guard presented.phase == .ready else { return beginCheck(manual: true) }
        guard let prepared, prepared.release == presented.release else { return nil }
        preparation?.cancel() // A background metadata refresh may still be in flight.
        self.prepared = nil
        show(.installing)
        return Task {
            do {
                try await operations.commit(prepared) {
                    await self.relaunch(at: Bundle.main.bundleURL)
                }
                show(nil)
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
        case (.available, .downloading(0)), (.offline, .downloading(0)),
             (.downloading, .offline), (.downloading, .verifying):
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
        polling?.cancel()
        expiry?.cancel()
        preparation?.cancel()
        await preparation?.value
        let staged = prepared
        prepared = nil
        show(nil)
        await staged?.discard()
    }

    private func relaunch(at installed: URL) async -> Bool {
        show(.restarting)
        return await Self.launchReplacement(at: installed, reopenPanel: panel?.isExposed == true) != nil
    }

    static func launchReplacement(at installed: URL, reopenPanel: Bool) async -> NSRunningApplication? {
        let token = UUID().uuidString
        let center = DistributedNotificationCenter.default()
        let latch = LaunchLatch()
        let observer = center.addObserver(forName: Self.ready, object: token, queue: .main) { _ in
            Task { @MainActor in latch.ready = true }
        }
        defer { center.removeObserver(observer) }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = false
        config.arguments = [Self.launchFlag, token] + (reopenPanel ? ["--cydeck-restore-panel"] : [])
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
        var failed = false
        var expired = false
    }
}
