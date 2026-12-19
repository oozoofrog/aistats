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

    // The display observes work in progress. Only prepare() returning a staged
    // candidate can authorize an install action.
    enum Check: String, Sendable, CaseIterable {
        case digest, signature, bundle, gatekeeper
    }
    typealias Inspection = @Sendable (Check) async -> Void

    static func stage(_ release: UpdateRelease, disk: URL, in folder: URL,
                      inspect: Inspection = { _ in }) async throws -> URL {
        await inspect(.digest)
        try release.verifyDigest(disk)
        await inspect(.signature)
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
        try await verifyCandidate(candidate, for: release, inspect: inspect)
        return candidate
    }

    private static func verifyCandidate(_ candidate: URL, for release: UpdateRelease,
                                        inspect: Inspection = { _ in }) async throws {
        await inspect(.bundle)
        guard try candidate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
        else { throw UpdateFailure.invalid }
        try verifySignature(candidate, identifier: bundleID)
        let cli = candidate.appendingPathComponent("Contents/MacOS/cydeck")
        try verifySignature(cli, identifier: bundleID + ".cli")
        let info = candidate.appendingPathComponent("Contents/Info.plist")
        guard let plist = NSDictionary(contentsOf: info),
              plist["CFBundleIdentifier"] as? String == bundleID,
              plist["CFBundleExecutable"] as? String == "CydeckMenu",
              plist["CFBundleShortVersionString"] as? String == release.version else { throw UpdateFailure.invalid }
        await inspect(.gatekeeper)
        guard (try? run("/usr/sbin/spctl", ["--assess", "--type", "execute", candidate.path])) != nil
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

    typealias Received = @Sendable (Int64) async -> Void
    typealias Progress = @Sendable (UpdatePhase) async -> Void

    /// A force quit can leave a read-only image mounted while the candidate is being copied.
    /// Confine cleanup to the staging directory belonging to this digest.
    private static func clearVerification(_ scratch: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: scratch.path) else { return }
        let mount = scratch.appendingPathComponent("volume")
        guard try scratch.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw UpdateFailure.invalid
        }
        if fm.fileExists(atPath: mount.path) {
            let info = try mount.resourceValues(forKeys: [.isSymbolicLinkKey, .isVolumeKey])
            guard info.isSymbolicLink != true else { throw UpdateFailure.invalid }
            if info.isVolume == true { try run("/usr/bin/hdiutil", ["detach", mount.path]) }
        }
        try fm.removeItem(at: scratch)
    }

    /// Leave the verified bundle in staging. No installed files change here.
    static func prepare(_ release: UpdateRelease, installed: URL, storage: UpdateStorage? = nil,
                        inspect: @escaping Inspection = { _ in }, received: Received? = nil, report: @escaping Progress) async throws -> Prepared {
        let fm = FileManager.default
        guard release.isValid else { throw UpdateFailure.invalid }
        let folder = try storage?.workspace(for: release) ??
            fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed, create: true)
        var prepared = false
        defer { if !prepared && storage == nil { try? fm.removeItem(at: folder) } }
        let scratch = folder.appendingPathComponent("verification", isDirectory: true)
        try clearVerification(scratch)
        if let staged = storage?.staged(for: release) {
            await report(.verifying)
            do { try await revalidate(staged, installed: installed) }
            catch UpdateFailure.invalid {
                await staged.discard()
                throw UpdateFailure.invalid
            }
            return staged
        }
        let disk = folder.appendingPathComponent(release.fileName)
        for attempt in 0...3 {
            try Task.checkCancellation()
            await report(.downloading(storage?.downloaded(release) ?? 0))
            do {
                try await release.downloadBytes(to: disk) { offset in
                    if let received { await received(offset) }
                    else { await report(.downloading(Int(offset * 100 / release.bytes))) }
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
        // Publish only the finished, verified candidate with one same-volume rename.
        try UpdateStorage.directory(scratch)
        defer { try? clearVerification(scratch) }
        let verified = try await stage(release, disk: disk, in: scratch, inspect: inspect)
        try verifyUpgrade(release, installed: installed)
        try Task.checkCancellation()
        try fm.moveItem(at: verified, to: folder.appendingPathComponent("Cydeck.app"))
        try fm.removeItem(at: disk)
        prepared = true
        return Prepared(release: release, folder: folder)
    }

    static func revalidate(_ prepared: Prepared, installed: URL) async throws {
        try await verifyCandidate(prepared.candidate, for: prepared.release)
        try verifyUpgrade(prepared.release, installed: installed)
    }

    /// Consent may arrive hours later. Revalidate both sides immediately before the exchange.
    static func commit(_ prepared: Prepared, installed: URL, launch: @escaping @Sendable () async -> Bool) async throws {
        let fm = FileManager.default
        var preserveBackup = false
        var local: URL?
        defer {
            if !preserveBackup {
                if let local { try? fm.removeItem(at: local) }
                try? fm.removeItem(at: prepared.folder)
            }
        }
        var candidate = prepared.candidate
        try await verifyCandidate(candidate, for: prepared.release)
        try verifyUpgrade(prepared.release, installed: installed)
        try Task.checkCancellation()
        // RENAME_SWAP requires both bundles to be on the same volume. The user's
        // Application Support directory can be on a different disk from Applications.
        let sourceDevice = try fm.attributesOfItem(atPath: candidate.path)[.systemNumber] as? NSNumber
        let targetDevice = try fm.attributesOfItem(atPath: installed.path)[.systemNumber] as? NSNumber
        if sourceDevice != targetDevice {
            let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed, create: true)
            local = folder
            candidate = folder.appendingPathComponent("Cydeck.app")
            try fm.copyItem(at: prepared.candidate, to: candidate)
            try await verifyCandidate(candidate, for: prepared.release)
            try Task.checkCancellation()
        }
        do {
            try await replace(installed: installed, candidate: candidate, launch: launch)
        } catch UpdateFailure.recovery {
            preserveBackup = true
            throw UpdateFailure.recovery
        }
    }
}
