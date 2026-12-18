import CryptoKit
import Foundation

/// One namespace per installed copy. Receipts never contain file paths or download URLs.
struct UpdateStorage: Sendable {
    let root: URL

    static func live(installed: URL = Bundle.main.bundleURL) -> Self? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let key = SHA256.hash(data: Data(installed.standardizedFileURL.path.utf8))
            .prefix(12).map { String(format: "%02x", $0) }.joined()
        return Self(root: support.appendingPathComponent("Cydeck/Continuity/\(key)", isDirectory: true))
    }

    /// Absolute timestamps use the same epoch as Swiftal's persistent clock.
    struct Receipt: Codable, Equatable {
        let version: String
        let phase: UpdatePhase
        let offer: UpdateRelease?
        let verifiedAt: Double?
        let changedAt: Double
        let expiresAt: Double?
        let burstAt: Double?
        let geometry: UpdateHandoff?
        let manual: Bool
        var approval: Approval? = nil
        var signalAt: Double? = nil
        var motion: UpdateMotion? = nil
    }

    /// Written only by an install action. An interrupted exchange may continue
    /// only for that same signed candidate in the same private staging folder.
    struct Approval: Codable, Equatable, Sendable {
        let id: UUID
        let release: UpdateRelease
        let time: Double

        private func url(in staged: UpdateInstaller.Prepared) -> URL {
            staged.folder.appendingPathComponent("install-v1.json")
        }

        func record(in staged: UpdateInstaller.Prepared) throws {
            try JSONEncoder().encode(self).write(to: url(in: staged), options: .atomic)
        }

        func matches(_ staged: UpdateInstaller.Prepared) -> Bool {
            guard staged.release == release, let data = try? Data(contentsOf: url(in: staged)), data.count <= 1024,
                  let value = try? JSONDecoder().decode(Self.self, from: data) else { return false }
            return value == self
        }
    }

    private var url: URL { root.appendingPathComponent("update-v1.json") }

    func save(_ receipt: Receipt?) throws {
        guard let receipt else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        try Self.directory(root)
        try JSONEncoder().encode(receipt).write(to: url, options: .atomic)
    }

    func load() -> Receipt? {
        guard let data = try? Data(contentsOf: url), data.count <= 16_384,
              let value = try? JSONDecoder().decode(Receipt.self, from: data),
              UpdateRelease.components(value.version) != nil, value.offer?.isValid != false,
              value.geometry?.isValid != false else { return nil }
        return value
    }

    static func directory(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw UpdateFailure.invalid }
    }

    func workspace(for release: UpdateRelease) throws -> URL {
        guard release.isValid else { throw UpdateFailure.invalid }
        try Self.directory(root)
        let folder = root.appendingPathComponent("stage-" + release.digest.dropFirst(7), isDirectory: true)
        try Self.directory(folder)
        return folder
    }

    func staged(for release: UpdateRelease) -> UpdateInstaller.Prepared? {
        guard let folder = try? workspace(for: release) else { return nil }
        let staged = UpdateInstaller.Prepared(release: release, folder: folder)
        guard let values = try? staged.candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return nil }
        return staged
    }

    func downloaded(_ release: UpdateRelease) -> Int {
        guard let folder = try? workspace(for: release),
              let values = try? folder.appendingPathComponent(release.fileName)
                .resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let bytes = values.fileSize, bytes > 0, bytes <= release.bytes else { return 0 }
        return Int(Int64(bytes) * 100 / release.bytes)
    }
}
