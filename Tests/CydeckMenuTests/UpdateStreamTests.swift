import Foundation
import Testing
@testable import CydeckMenu

struct UpdateStreamTests {
    private func events(_ text: String) throws -> [String] {
        var decoder = UpdateStream.Decoder()
        return try text.utf8.compactMap { try decoder.append($0) }
    }

    @Test func onlyCompleteVersionEventsAreDelivered() throws {
        #expect(try events(": keepalive\n\ndata: 1.11.0\r\n\r\ndata: 1.12.0\n\ndata: 1.13.0\n") == ["1.11.0", "1.12.0"])
        #expect(UpdateRelease.feed.host == "github.com")
        #expect(UpdateRelease.feed.lastPathComponent == "cydeck-update.json")
    }

    @Test func untrustedInputCannotNameADownloadOrGrowWithoutBound() {
        for input in ["data: https://other.test/file", "data: 1.2.3\ndata: 4.5.6",
                      "data: 01.0.0", "data: 1.0.0/../../../me", "event: install",
                      "data: 2.0.0 \r", String(repeating: "x", count: 49)] {
            #expect(throws: UpdateFailure.invalid) { try events(input + "\n\n") }
        }
    }

    @Test func failedPrimaryLookupUsesVerifiedMetadataAndShowsBothErrors() async throws {
        let file = "Cydeck-2.1.0-universal.dmg"
        let url = "https://github.com/oozoofrog/cydeck/releases/download/v2.1.0/" + file
        let digest = "sha256:" + String(repeating: "a", count: 64)
        let body = Data("""
        {"tag_name":"v2.1.0","draft":false,"prerelease":false,"assets":[
          {"name":"\(file)","browser_download_url":"\(url)","size":123,"digest":"\(digest)"}]}
        """.utf8)
        var reads: [URL] = []
        let release = try await UpdateRelease.lookup(current: "1.10.1") { source in
            reads.append(source)
            if source == UpdateRelease.feed { throw UpdateRelease.LookupFailure(detail: "HTTP 403") }
            return body
        }
        #expect(release?.url.absoluteString == url)
        #expect(reads == [UpdateRelease.feed, UpdateStream.endpoint])
        do {
            _ = try await UpdateRelease.lookup(current: "1.10.1") { source in
                if source == UpdateRelease.feed { throw UpdateRelease.LookupFailure(detail: "HTTP 429") }
                throw URLError(.cannotFindHost)
            }
            Issue.record("Expected both failed lookups to be reported")
        } catch let failure as UpdateRelease.LookupFailure {
            #expect(failure.detail == "GitHub · HTTP 429 / Cydeck · DNS")
        }
        await #expect(throws: UpdateFailure.invalid) {
            try await UpdateRelease.lookup(current: "1.10.1") { source in
                if source == UpdateRelease.feed { throw URLError(.timedOut) }
                return Data(String(decoding: body, as: UTF8.self).replacingOccurrences(of: url, with: "https://other.example").utf8)
            }
        }
    }
}
