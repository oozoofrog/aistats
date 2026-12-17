import Foundation

/// Events are hints. Only UpdateRelease.latest can select a download.
enum UpdateStream {
    static let endpoint = URL(string: "https://cydeck-updates.oozoofrog.dev/v1/releases")!

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// Accept exactly one canonical version per event, with bounded memory even without a newline.
    struct Decoder {
        private var line: [UInt8] = []
        private var pending: String?

        mutating func append(_ byte: UInt8) throws -> String? {
            guard byte == 10 else {
                guard line.count < 48, byte < 128 else { throw UpdateFailure.invalid }
                line.append(byte)
                return nil
            }
            defer { line.removeAll(keepingCapacity: true) }
            if line.last == 13 { line.removeLast() }
            if line.isEmpty {
                defer { pending = nil }
                return pending
            }
            if line.first == 58 { return nil } // SSE comment / heartbeat
            let text = String(decoding: line, as: UTF8.self)
            guard pending == nil, text.hasPrefix("data: ") else { throw UpdateFailure.invalid }
            let version = String(text.dropFirst(6))
            guard UpdateRelease.components(version) != nil else { throw UpdateFailure.invalid }
            pending = version
            return nil
        }
    }

    static func listen(_ receive: @escaping @MainActor @Sendable (String) async -> Void) async {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 130
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var backoff = 5
        while !Task.isCancelled {
            let start = ContinuousClock.now
            do {
                var request = URLRequest(url: endpoint)
                request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.url == endpoint,
                      http.statusCode == 200, http.mimeType == "text/event-stream" else {
                    bytes.task.cancel()
                    throw UpdateFailure.invalid
                }
                defer { bytes.task.cancel() }
                var decoder = Decoder()
                for try await byte in bytes {
                    try Task.checkCancellation()
                    if let version = try decoder.append(byte) { await receive(version) }
                }
            } catch {
                if Task.isCancelled { return }
            }
            if ContinuousClock.now - start > .seconds(90) { backoff = 5 }
            do { try await Task.sleep(for: .seconds(Int.random(in: backoff...backoff * 2))) }
            catch { return }
            backoff = min(backoff * 2, 300)
        }
    }
}
