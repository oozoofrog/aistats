import AppKit
import CydeckCore

enum UpdatePhase: Equatable, Sendable {
    case checking, current, unavailable, available, downloading(Int), offline, verifying, installing, restarting, complete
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
        case .available: L10n.text("update.action")
        case .failed(.recovery): nil
        case .unavailable, .failed: L10n.text("update.retry")
        default: nil
        }
    }

    var busy: Bool {
        switch self {
        case .downloading, .verifying, .installing, .restarting, .offline: true
        default: false
        }
    }
}

struct UpdateNotice: Equatable, Sendable {
    var phase: UpdatePhase
    var release: UpdateRelease?

    var detail: String {
        switch phase {
        case .available: return L10n.text("update.automatic")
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
    private var offer: UpdateRelease?
    private var checking = false
    private var installing = false
    private var polling: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var notice: UpdateNotice?
    private let alert = UpdateAlert()
    private weak var panel: PanelHost?
    private var anchor: () -> CGRect? = { nil }
    var automaticChecks: Bool {
        get { !UserDefaults.standard.bool(forKey: "update.disableChecks") }
        set { UserDefaults.standard.set(!newValue, forKey: "update.disableChecks") }
    }

    private static let lastShown = "update.lastNotified"
    private static let launchFlag = "--cydeck-update-ready"
    private static let ready = Notification.Name("com.oozoofrog.cydeck.updateReady")
    var replacing: Bool { notice?.phase == .installing || notice?.phase == .restarting }

    func start(panel: PanelHost, anchor: @escaping () -> CGRect?, open: () -> Void) {
        guard Bundle.main.bundleIdentifier == UpdateInstaller.bundleID else { return }
        self.panel = panel
        self.anchor = anchor
        panel.onUpdate = { [weak self] in self?.act() }
        alert.install = { [weak self] in self?.act() }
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
        guard (manual || automaticChecks), !installing, !checking else { return }
        checking = true
        defer { checking = false }
        if manual { offer = nil; show(.checking, notify: true) }
        do {
            offer = try await UpdateRelease.latest(current: CydeckVersion.current)
            guard let offer else {
                show(manual ? .current : nil)
                return
            }
            let first = UserDefaults.standard.string(forKey: Self.lastShown) != offer.version
            show(.available, notify: manual || (first && panel?.isExposed != true))
            UserDefaults.standard.set(offer.version, forKey: Self.lastShown)
        } catch {
            if manual { show(.unavailable) }
        }
    }

    private func show(_ phase: UpdatePhase?, notify: Bool = false) {
        expiry?.cancel()
        notice = phase.map { UpdateNotice(phase: $0, release: offer) }
        panel?.softwareUpdate = notice
        guard let notice else { alert.close(); return }
        if notify || alert.isVisible {
            alert.show(notice, under: anchor(), avoiding: panel?.isExposed == true ? panel?.window?.frame : nil)
        }
        if !notice.phase.busy && notice.phase != .checking {
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                self?.alert.close()
                if notice.phase.action == nil || notice.phase == .unavailable { self?.show(nil) }
            }
        }
    }

    func hideAlert() { alert.close() }

    private func act() {
        guard !installing, !checking, let phase = notice?.phase, phase.action != nil else { return }
        guard let offer else {
            Task { await check(manual: true) }
            return
        }
        installing = true
        show(.downloading(0))
        Task {
            do {
                let installed = Bundle.main.bundleURL
                try await UpdateInstaller.install(offer, installed: installed,
                    report: { phase in await self.progress(phase) },
                    launch: { await self.relaunch(at: installed) })
                show(nil)
                NSApp.terminate(nil)
            } catch let failure as UpdateFailure {
                show(.failed(failure))
            } catch is URLError {
                show(.unavailable)
            } catch {
                show(.failed(.install))
            }
            installing = false
        }
    }

    private func progress(_ phase: UpdatePhase) {
        guard installing else { return }
        if case let .downloading(next) = phase {
            if case let .downloading(previous) = notice?.phase {
                guard next > previous else { return }
            } else if next != 0 { return }
        }
        show(phase)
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
