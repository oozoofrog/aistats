import Foundation
import CryptoKit

/// Decode only stable releases from this repository. Never treat feed strings as commands or arbitrary URLs.
struct UpdateRelease: Equatable, Sendable {
    let version: String
    let bytes: Int64
    let digest: String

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
              (1...256_000_000).contains(asset.size),
              let digest = asset.digest, digest.wholeMatch(of: #/sha256:[a-f0-9]{64}/#) != nil else {
            throw UpdateFailure.invalid
        }
        let release = Self(version: version, bytes: asset.size, digest: digest)
        guard asset.browser_download_url == release.url.absoluteString else { throw UpdateFailure.invalid }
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
        // Drain progress in order before verification. A late callback must never revive a previous attempt.
        let (events, sink) = AsyncThrowingStream<Int, Error>.makeStream()
        let delegate = Transfer(size: bytes, destination: destination, events: sink)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.downloadTask(with: url).resume()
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

    /// One task per session. URLSession serializes these callbacks on its private delegate queue.
    private final class Transfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let size: Int64
        let destination: URL
        let events: AsyncThrowingStream<Int, Error>.Continuation
        private var result: Result<Void, Error> = .failure(URLError(.badServerResponse))
        private var last = 0

        init(size: Int64, destination: URL, events: AsyncThrowingStream<Int, Error>.Continuation) {
            self.size = size
            self.destination = destination
            self.events = events
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten total: Int64, totalBytesExpectedToWrite expected: Int64) {
            guard total <= size, expected <= size else { downloadTask.cancel(); return }
            let value = Int(total * 100 / size)
            guard value > last && value < 100 else { return }
            last = value
            events.yield(value)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
            result = Result { try FileManager.default.moveItem(at: location, to: destination) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { events.finish(throwing: error) }
            else if case let .failure(failure) = result { events.finish(throwing: failure) }
            else { events.finish() }
        }
    }
}

enum UpdateFailure: Error, Sendable {
    case invalid, install, restored, recovery
}
