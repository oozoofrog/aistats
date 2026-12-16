import Foundation
import CryptoKit
import Darwin

/// Decode only stable releases from this repository. Never treat feed strings as commands or arbitrary URLs.
struct UpdateRelease: Equatable, Sendable, Codable {
    let version: String
    let bytes: Int64
    let digest: String

    var isValid: Bool {
        Self.components(version) != nil && (1...256_000_000).contains(bytes) &&
            digest.wholeMatch(of: #/sha256:[a-f0-9]{64}/#) != nil
    }

    var fileName: String { "Cydeck-\(version)-universal.dmg" }
    var url: URL { URL(string: "https://github.com/oozoofrog/cydeck/releases/download/v\(version)/\(fileName)")! }
    static let feed = URL(string: "https://api.github.com/repos/oozoofrog/cydeck/releases/latest")!

    private struct Release: Decodable {
        let tag_name: String
        let prerelease, draft: Bool
        let assets: [Asset]
        struct Asset: Decodable {
            let name, browser_download_url: String
            let size: Int64
            let digest: String?
        }
    }

    static func components(_ value: String) -> [Int]? {
        let numbers = value.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ (0...9999).contains($0) }),
              numbers.map(String.init).joined(separator: ".") == value else { return nil }
        return numbers
    }

    static func decode(_ data: Data, current: String) throws -> Self? {
        let feed = try JSONDecoder().decode(Release.self, from: data)
        let version = String(feed.tag_name.dropFirst())
        guard !feed.draft, !feed.prerelease, feed.tag_name.first == "v",
              let next = components(version), let installed = components(current),
              installed.lexicographicallyPrecedes(next) else { return nil }
        let name = "Cydeck-\(version)-universal.dmg"
        guard let asset = feed.assets.first(where: { $0.name == name }),
              let digest = asset.digest else {
            throw UpdateFailure.invalid
        }
        let release = Self(version: version, bytes: asset.size, digest: digest)
        guard release.isValid, asset.browser_download_url == release.url.absoluteString else { throw UpdateFailure.invalid }
        return release
    }

    static func latest(current: String) async throws -> Self? {
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Cydeck/\(current)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try decode(data, current: current)
    }

    func download(to destination: URL, progress: @Sendable (Int) async -> Void) async throws {
        try Task.checkCancellation()
        guard isValid else { throw UpdateFailure.invalid }
        let file = try Self.openPartial(destination, limit: bytes)
        let offset = try file.seekToEnd()
        if offset == bytes {
            do {
                try verifyDigest(destination)
                await progress(100)
                return
            } catch {
                try file.truncate(atOffset: 0)
            }
        }
        let start = Int64(try file.offset())
        var request = URLRequest(url: url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if start > 0 {
            request.setValue("bytes=\(start)-", forHTTPHeaderField: "Range")
            await progress(Int(start * 100 / bytes))
        }
        // Drain progress in order before verification. A late callback must never revive a previous attempt.
        let (events, sink) = AsyncThrowingStream<Int, Error>.makeStream()
        let delegate = Transfer(size: bytes, file: file, offset: start, events: sink)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.dataTask(with: request).resume()
        for try await value in events {
            try Task.checkCancellation()
            await progress(value)
        }
        try Task.checkCancellation()
        await progress(100)
    }

    func verifyDigest(_ file: URL) throws {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count == bytes,
              "sha256:" + SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest
        else { throw UpdateFailure.invalid }
    }

    /// Durable partial bytes are the checkpoint. Never trust a saved percentage.
    static func openPartial(_ url: URL, limit: Int64) throws -> FileHandle {
        let fd = open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw UpdateFailure.install }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == geteuid(), flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw UpdateFailure.invalid }
        if info.st_size > limit { try handle.truncate(atOffset: 0) }
        return handle
    }

    static func responseOffset(_ response: HTTPURLResponse, start: Int64, size: Int64) throws -> Int64 {
        let length = response.expectedContentLength
        if response.statusCode == 200 {
            guard length < 0 || length == size else { throw UpdateFailure.invalid }
            return 0
        }
        guard response.statusCode == 206 else { throw URLError(.badServerResponse) }
        guard start > 0, start < size, length < 0 || length == size - start,
              response.value(forHTTPHeaderField: "Content-Range") == "bytes \(start)-\(size - 1)/\(size)"
        else { throw UpdateFailure.invalid }
        return start
    }

    /// Serial URLSession callbacks write bounded chunks directly into the retained file.
    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let size: Int64
        let file: FileHandle
        let events: AsyncThrowingStream<Int, Error>.Continuation
        var offset: Int64
        private var failure: Error?

        init(size: Int64, file: FileHandle, offset: Int64, events: AsyncThrowingStream<Int, Error>.Continuation) {
            self.size = size
            self.file = file
            self.offset = offset
            self.events = events
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            do {
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                let requested = offset
                offset = try UpdateRelease.responseOffset(http, start: requested, size: size)
                if offset == 0 {
                    try file.truncate(atOffset: 0)
                    if requested > 0 { events.yield(0) }
                }
                try file.seek(toOffset: UInt64(offset))
                completionHandler(.allow)
            } catch {
                failure = error
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard failure == nil else { return }
            do {
                guard data.count <= size - offset else { throw UpdateFailure.invalid }
                try file.write(contentsOf: data)
                let previous = offset * 100 / size
                offset += Int64(data.count)
                let value = offset * 100 / size
                if value > previous && value < 100 { events.yield(Int(value)) }
            } catch {
                failure = error
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            do {
                try file.synchronize()
                try file.close()
                if let failure = failure ?? error { throw failure }
                guard offset == size else { throw URLError(.networkConnectionLost) }
                events.finish()
            } catch { events.finish(throwing: error) }
        }
    }
}

enum UpdateFailure: Error, Sendable, Codable {
    case invalid, install, restored, recovery
}
