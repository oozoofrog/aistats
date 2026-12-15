import Foundation

enum GitHubStarState: Equatable, Sendable {
    case idle
    case starring
    case starred
}

enum GitHubStarOutcome: Equatable, Sendable {
    case starredViaAPI
    case fallbackToBrowser
}

/// Stars `oozoofrog/cydeck` via the local `gh` CLI when installed and authenticated,
/// falling back to opening the GitHub repository in the browser. Zero network calls until invoked.
struct GitHubStarService: Sendable {
    static let repositorySlug = "oozoofrog/cydeck"
    static let repositoryURL = URL(string: "https://github.com/oozoofrog/cydeck")!
    static let starredDefaultsKey = "cydeck.githubStarred"
    static let apiArguments = ["api", "-X", "PUT", "/user/starred/\(repositorySlug)"]

    static let live = GitHubStarService()

    private let findCLI: @Sendable () -> String?
    private let runCLI: @Sendable (String, [String], TimeInterval) -> Int32
    private let timeout: TimeInterval

    init(
        timeout: TimeInterval = 5,
        findCLI: @escaping @Sendable () -> String? = { GitHubStarService.locateGH() },
        runCLI: @escaping @Sendable (String, [String], TimeInterval) -> Int32 = { GitHubStarService.executeProcess($0, $1, $2) }
    ) {
        self.timeout = timeout
        self.findCLI = findCLI
        self.runCLI = runCLI
    }

    func starSync() -> GitHubStarOutcome {
        guard let cli = findCLI() else { return .fallbackToBrowser }
        let status = runCLI(cli, Self.apiArguments, timeout)
        return status == 0 ? .starredViaAPI : .fallbackToBrowser
    }

    func star(completion: @escaping @MainActor @Sendable (GitHubStarOutcome) -> Void) {
        let service = self
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = service.starSync()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(outcome) }
            }
        }
    }

    static func locateGH() -> String? {
        var candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            for dir in path.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent("gh").path
                if !candidates.contains(candidate) { candidates.append(candidate) }
            }
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func executeProcess(_ executable: String, _ arguments: [String], _ timeout: TimeInterval) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            return -1
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 0.5)
            return -1
        }
        return process.terminationStatus
    }
}
