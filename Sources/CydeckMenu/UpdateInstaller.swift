import AppKit
import Security
import Darwin

/// The running copy stays alive until its replacement finishes launching. All blocking operations
/// (including signature checks and mounting the disk image) run off the main actor.
enum UpdateInstaller {
    static let bundleID = "com.oozoofrog.cydeck"
    private static let developer = """
        anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and
        certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "HY47J4787Q"
        """

    static func verifySignature(_ url: URL, identifier: String) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = #"identifier "\#(identifier)" and "# + developer
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let code, SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
        else { throw UpdateFailure.invalid }
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw UpdateFailure.install }
    }

    static func stage(_ release: UpdateRelease, disk: URL, in folder: URL) throws -> URL {
        try release.verifyDigest(disk)
        try verifySignature(disk, identifier: "Cydeck-\(release.version)-universal")
        try Task.checkCancellation()
        let mount = folder.appendingPathComponent("volume")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        try run("/usr/bin/hdiutil", ["attach", disk.path, "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path])
        defer { try? run("/usr/bin/hdiutil", ["detach", mount.path]) }
        try Task.checkCancellation()
        let source = mount.appendingPathComponent("Cydeck.app")
        let candidate = folder.appendingPathComponent("Cydeck.app")
        guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
        else { throw UpdateFailure.invalid }
        try FileManager.default.copyItem(at: source, to: candidate)
        try Task.checkCancellation()
        try verifyCandidate(candidate, for: release)
        return candidate
    }

    private static func verifyCandidate(_ candidate: URL, for release: UpdateRelease) throws {
        guard try candidate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
        else { throw UpdateFailure.invalid }
        try verifySignature(candidate, identifier: bundleID)
        let cli = candidate.appendingPathComponent("Contents/MacOS/cydeck")
        try verifySignature(cli, identifier: bundleID + ".cli")
        let info = candidate.appendingPathComponent("Contents/Info.plist")
        guard let plist = NSDictionary(contentsOf: info),
              plist["CFBundleIdentifier"] as? String == bundleID,
              plist["CFBundleExecutable"] as? String == "CydeckMenu",
              plist["CFBundleShortVersionString"] as? String == release.version,
              (try? run("/usr/sbin/spctl", ["--assess", "--type", "execute", candidate.path])) != nil
        else { throw UpdateFailure.invalid }
    }

    private static func verifyUpgrade(_ release: UpdateRelease, installed: URL) throws {
        try verifySignature(installed, identifier: bundleID)
        guard let info = NSDictionary(contentsOf: installed.appendingPathComponent("Contents/Info.plist")),
              let current = info["CFBundleShortVersionString"] as? String,
              let old = UpdateRelease.components(current), let next = UpdateRelease.components(release.version),
              old.lexicographicallyPrecedes(next) else { throw UpdateFailure.install }
    }

    /// Atomic exchange leaves the last good bundle at candidate, even across a failed relaunch.
    static func replace(installed: URL, candidate: URL, launch: () async -> Bool) async throws {
        guard renamex_np(installed.path, candidate.path, UInt32(RENAME_SWAP)) == 0 else { throw UpdateFailure.install }
        if await launch() { return }
        guard renamex_np(installed.path, candidate.path, UInt32(RENAME_SWAP)) == 0 else { throw UpdateFailure.recovery }
        throw UpdateFailure.restored
    }

    struct Prepared: Sendable {
        let release: UpdateRelease
        let folder: URL
        var candidate: URL { folder.appendingPathComponent("Cydeck.app") }

        func discard() async {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    typealias Progress = @Sendable (UpdatePhase) async -> Void

    /// Leave only the verified bundle on the installation volume. No installed files change here.
    static func prepare(_ release: UpdateRelease, installed: URL, report: @escaping Progress) async throws -> Prepared {
        let fm = FileManager.default
        let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed, create: true)
        var prepared = false
        defer { if !prepared { try? fm.removeItem(at: folder) } }
        let disk = folder.appendingPathComponent(release.fileName)
        for attempt in 0...3 {
            try Task.checkCancellation()
            await report(.downloading(0))
            do {
                try await release.download(to: disk) { value in
                    await report(.downloading(value))
                }
                break
            } catch let error as URLError where attempt < 3 && error.code != .cancelled {
                await report(.offline)
                try await Task.sleep(for: .seconds(3 << attempt))
            }
        }
        try Task.checkCancellation()
        await report(.verifying)
        try Task.checkCancellation()
        _ = try stage(release, disk: disk, in: folder)
        try fm.removeItem(at: disk)
        try verifyUpgrade(release, installed: installed)
        try Task.checkCancellation()
        prepared = true
        return Prepared(release: release, folder: folder)
    }

    /// Consent may arrive hours later. Revalidate both sides immediately before the exchange.
    static func commit(_ prepared: Prepared, installed: URL, launch: @escaping @Sendable () async -> Bool) async throws {
        var preserveBackup = false
        defer { if !preserveBackup { try? FileManager.default.removeItem(at: prepared.folder) } }
        try verifyCandidate(prepared.candidate, for: prepared.release)
        try verifyUpgrade(prepared.release, installed: installed)
        try Task.checkCancellation()
        do {
            try await replace(installed: installed, candidate: prepared.candidate, launch: launch)
        } catch UpdateFailure.recovery {
            preserveBackup = true
            throw UpdateFailure.recovery
        }
    }
}
