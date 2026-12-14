import Foundation
import ServiceManagement
import os

struct LaunchAtLoginState: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case enabled
        case notRegistered
        case requiresApproval
        case notFound
        case unsupported
    }

    var status: Status = .notRegistered
    var busy = false
    var message: String?
    var messageIsError = false
    var offerSettings = false

    var isEnabled: Bool { status == .enabled }

    static func refreshed(from current: Status) -> Self {
        switch current {
        case .requiresApproval:
            return Self(status: current,
                        message: L10n.text("login.approval"),
                        messageIsError: false,
                        offerSettings: true)
        default:
            return Self(status: current)
        }
    }

    static func applied(requested enabled: Bool, after: Status, error: Error?) -> Self {
        if after == .unsupported {
            return Self(status: .unsupported,
                        message: L10n.text("login.openApp"))
        }
        if after == .requiresApproval {
            return refreshed(from: .requiresApproval)
        }
        let achieved = enabled ? after == .enabled : after == .notRegistered
        if achieved {
            return Self(status: after)
        }
        if error != nil {
            return Self(status: after,
                        message: enabled
                            ? L10n.text("login.enableFailed")
                            : L10n.text("login.disableFailed"),
                        messageIsError: true,
                        offerSettings: true)
        }
        if enabled, after == .notFound {
            return Self(status: after,
                        message: L10n.text("login.install"),
                        messageIsError: true,
                        offerSettings: false)
        }
        return Self(status: after)
    }
}

struct LaunchAtLoginOperations: Sendable {
    let status: @Sendable () -> LaunchAtLoginState.Status
    let setEnabled: @Sendable (Bool) throws -> Void
    let openSettings: @MainActor @Sendable () -> Void

    static var supportsLoginItem: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    static let live = Self(
        status: {
            guard supportsLoginItem else { return .unsupported }
            switch SMAppService.mainApp.status {
            case .enabled: return .enabled
            case .notRegistered: return .notRegistered
            case .requiresApproval: return .requiresApproval
            case .notFound: return .notFound
            @unknown default: return .notFound
            }
        },
        setEnabled: { enabled in
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        },
        openSettings: {
            SMAppService.openSystemSettingsLoginItems()
        }
    )

    static func logFailure(_ error: Error, enabled: Bool) {
        let nsError = error as NSError
        Logger(subsystem: "com.oozoofrog.aistats", category: "loginItem")
            .error("SMAppService \(enabled ? "register" : "unregister", privacy: .public) failed: \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
    }
}
