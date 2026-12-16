import Darwin
import Foundation
import Testing
@testable import CydeckCore

@Suite(.serialized)
struct SessionIntegrationTests {
    @Test func eightLiveSessionsReportTheirCallerWithinTheListBudget() throws {
        let fixture = try IntegrationFixture()
        let servers = try (0..<8).map {
            try ProbeSession(fixture, client: "probe", name: "probe-\($0)")
        }
        let caller = servers[7]
        let expectedPIDs = Set(servers.map { $0.child.pid })
        for _ in 0..<10 {
            let start = ContinuousClock.now
            let report = try caller.content("get_agent_sessions", ["attribute": false])
            let elapsed = start.duration(to: .now)
            let sessions = try report.field("sessions", [ProbeObject].self)
            #expect(elapsed < .milliseconds(300))
            #expect(report["caller"] as? String == "probe-7")
            #expect(report["busy"] == nil)
            #expect(Set(sessions.compactMap { $0["serverPid"] as? Int32 }) == expectedPIDs)
            #expect(sessions.allSatisfy { $0["agentPid"] as? Int32 == getpid() })
        }
        let worker = try ProbeChild(URL(fileURLWithPath: "/usr/bin/yes"), [], discardOutput: true)
        let ranked = try caller.content("get_agent_sessions", ["limit": 15, "calls": 20], verifyText: true)
        #expect(caller.lastWireBytes <= 4096)
        #expect(try ranked.field("sessions", [ProbeObject].self).contains { $0["name"] as? String == "probe-7" })
        let rows = try ranked.field("busy", [ProbeObject].self)
        let workerRow = try #require(rows.first { $0["pid"] as? Int32 == worker.pid })
        #expect(workerRow["agentPid"] as? Int32 == getpid())
        #expect(!(try workerRow.field("startToken", String.self)).isEmpty)
        worker.signal(SIGTERM)
        try worker.wait(3)
        for server in servers { try server.close() }
    }

    @Test func stoppedTrackResumesFromItsPrivateCursorInANewServer() throws {
        let fixture = try IntegrationFixture()
        let first = try ProbeSession(fixture, client: "first")
        let tool = "track_processes"
        let track = try first.content(tool, ["action": "start", "pid": getpid()]).field("trackId", String.self)
        _ = try first.content(tool, ["action": "stop", "trackId": track])
        let status: ProbeObject = ["action": "status", "trackId": track]
        let base = try first.content(tool, status)
        let cursor = try base.field("cursor", String.self)
        try first.close()

        let second = try ProbeSession(fixture, client: "second")
        var resume = status
        resume["since"] = cursor
        let delta = try second.content(tool, resume, verifyText: true)
        #expect(delta["delta"] as? Bool == true)
        #expect(try delta.field("state", String.self) == base.field("state", String.self))
        #expect(Set(try delta.field("unchanged", [String].self)) == ["config", "instances", "members", "events", "spikes", "spawn", "notes"])
        #expect(try JSONSerialization.data(withJSONObject: delta, options: .withoutEscapingSlashes).count <= 800)
        for _ in 0..<8 { _ = try second.content(tool, status) }
        let expired = try second.content(tool, resume)
        #expect(expired["deltaReset"] as? String == "expired")
        let index = fixture.home.appendingPathComponent("tracks/\(track).cursors/index.json")
        #expect(try filePermissions(index) == 0o600)
        #expect(try (JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [Any])?.count == 8)
        try second.close()
    }

    @Test func diskWriterIsAttributedThroughItsLiveParent() throws {
        let fixture = try IntegrationFixture()
        let server = try ProbeSession(fixture, client: "origin")
        let file = fixture.home.appendingPathComponent("writer-output")
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_SYNC, 0o600)
        try #require(fd >= 0)
        let destination = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let input = Pipe()
        let parent = Process()
        parent.executableURL = URL(fileURLWithPath: "/usr/bin/time")
        parent.arguments = ["/bin/cat"]
        parent.standardInput = input
        parent.standardOutput = destination
        parent.standardError = FileHandle.nullDevice
        try parent.run()
        defer {
            try? input.fileHandleForWriting.close()
            parent.waitUntilExit()
        }
        let parentPID = parent.processIdentifier
        func writerPID() -> Int32? {
            Proc.currentUserTable()?.first { $0.ppid == parentPID && $0.comm == "cat" }?.pid
        }
        try #require(eventually(5) { writerPID() != nil })
        let writer = try #require(writerPID())
        let identity = try server.content("find_processes", ["pid": writer]).field("processes", [ProbeObject].self)
        let token = try #require(identity.first?["startToken"] as? String)
        let queue = DispatchQueue(label: "CydeckTests.diskWriter")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let bytes = Data(repeating: 0x72, count: 4096)
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        timer.setEventHandler { try? input.fileHandleForWriting.write(contentsOf: bytes) }
        timer.schedule(deadline: .now(), repeating: .milliseconds(15))
        timer.resume()
        defer { timer.cancel(); queue.sync {} }

        let selector: ProbeObject = ["pid": writer, "startToken": token]
        let report = try server.content("get_agent_sessions", [
            "origin": true, "ancestor": selector, "sort": "disk", "limit": 1
        ], verifyText: true)
        let row = try #require(try report.field("busy", [ProbeObject].self).first)
        let chain = try row.field("chain", [ProbeObject].self)
        #expect(chain.compactMap { $0["pid"] as? Int32 } == [writer, parentPID, getpid()])
        #expect(row["pid"] as? Int32 == writer)
        #expect(row["agentPid"] as? Int32 == getpid())
        #expect(try row.field("writtenBytes", Double.self) > 0)
        #expect(try row.field("diskBytesPerSecond", Double.self) > 0)
        try server.close()
    }
}
