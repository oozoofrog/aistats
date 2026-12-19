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
    static let feed = URL(string: "https://github.com/oozoofrog/cydeck/releases/latest/download/cydeck-update.json")!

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

    struct LookupFailure: Error, Sendable {
        let detail: String
        static func reason(_ error: Error) -> String {
            if let failure = error as? Self { return failure.detail }
            guard let url = error as? URLError else { return "JSON" }
            switch url.code {
            case .cannotFindHost, .dnsLookupFailed: return "DNS"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot: return "TLS"
            case .timedOut: return "Timeout"
            case .notConnectedToInternet: return "Offline"
            default: return "URL \(url.errorCode)"
            }
        }
    }

    static func latest(current: String) async throws -> Self? {
        try await lookup(current: current) { try await metadata(at: $0, current: current) }
    }

    static func lookup(current: String, read: (URL) async throws -> Data) async throws -> Self? {
        do {
            return try decode(try await read(feed), current: current)
        } catch let failure as UpdateFailure {
            throw failure
        } catch {
            try Task.checkCancellation()
            let primary = LookupFailure.reason(error)
            do {
                return try decode(try await read(UpdateStream.endpoint), current: current)
            } catch let failure as UpdateFailure {
                throw failure
            } catch {
                try Task.checkCancellation()
                throw LookupFailure(detail: "GitHub · \(primary) / Cydeck · \(LookupFailure.reason(error))")
            }
        }
    }

    static func metadata(at source: URL, current: String) async throws -> Data {
        var request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Cydeck/\(current)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (stream, response) = try await URLSession.shared.bytes(for: request)
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else { throw LookupFailure(detail: "HTTP \(http.statusCode)") }
        guard response.url?.scheme == "https", let host = response.url?.host,
              source == feed ? (host == "github.com" || host == "release-assets.githubusercontent.com")
                             : response.url == UpdateStream.endpoint && response.mimeType == "application/json"
        else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in stream {
            guard data.count < 4096 else { throw UpdateFailure.invalid }
            data.append(byte)
        }
        return data
    }

    func download(to destination: URL, progress: @Sendable (Int) async -> Void) async throws {
        try await downloadBytes(to: destination) { offset in
            await progress(Int(offset * 100 / bytes))
        }
    }

    /// Keep the file offset at each percent crossing, including a range restart.
    func downloadBytes(to destination: URL, progress: @Sendable (Int64) async -> Void) async throws {
        try Task.checkCancellation()
        guard isValid else { throw UpdateFailure.invalid }
        let file = try Self.openPartial(destination, limit: bytes)
        let offset = try file.seekToEnd()
        if offset == bytes {
            do {
                try verifyDigest(destination)
                await progress(bytes)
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
            await progress(start)
        }
        // Drain progress in order before verification. A late callback must never revive a previous attempt.
        let (events, sink) = AsyncThrowingStream<Int64, Error>.makeStream()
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
        await progress(bytes)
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
        let events: AsyncThrowingStream<Int64, Error>.Continuation
        var offset: Int64
        private var failure: Error?

        init(size: Int64, file: FileHandle, offset: Int64, events: AsyncThrowingStream<Int64, Error>.Continuation) {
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
                if value > previous && value < 100 { events.yield(offset) }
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
