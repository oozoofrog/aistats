import Darwin
import Foundation
import Testing

@Test func interruptingStandaloneWaitExits130WithoutOutput() throws {
    let fixture = try IntegrationFixture()
    let wait = try ProbeChild(fixture.cli, ["wait", "process_exit", "--pid", String(getpid())], home: fixture.home)

    // Wait until the executable has installed its handler. A startup-time SIGINT tests the OS default.
    var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, wait.pid]
    try #require(eventually(3) {
        var info = kinfo_proc()
        var length = MemoryLayout.size(ofValue: info)
        guard sysctl(&query, 4, &info, &length, nil, 0) == 0, length > 0 else { return false }
        return info.kp_proc.p_sigcatch & (1 << (SIGINT - 1)) != 0
    })
    wait.signal(SIGINT)
    #expect(try wait.wait(2) == 130)
    #expect(try wait.remainingOutput().isEmpty)
}

@Test func standaloneRecordersPersistRunsBeforeProcessExit() throws {
    let fixture = try IntegrationFixture()
    let store = fixture.home.appendingPathComponent("durations/v1.jsonl")
    func runCount() throws -> Int { try Data(contentsOf: store).split(separator: 10).count }
    func sleeper(_ seconds: Int) throws -> ProbeChild {
        try ProbeChild(URL(fileURLWithPath: "/bin/sleep"), [String(seconds)])
    }

    let first = try sleeper(1)
    let wait = try ProbeChild(fixture.cli, ["wait", "process_exit", "--pid", String(first.pid), "--timeout", "5"],
                              home: fixture.home)
    try first.wait(3)
    #expect(try wait.wait(6) == 0)
    #expect(try runCount() == 1)

    let second = try sleeper(2)
    let track = try ProbeChild(fixture.cli, ["track", "--pid", String(second.pid), "--duration", "30", "--interval", "1"],
                               home: fixture.home)
    try second.wait(5)
    track.signal(SIGINT)
    #expect(try track.wait(10) == 0)
    let baseline = try probeObject(track.remainingOutput()).field("baseline", [String: Any].self)
    #expect(baseline["label"] as? String == "sleep")
    #expect(baseline["runs"] as? Int == 2)
    #expect(try runCount() == 2)

    let server = try ProbeSession(fixture, client: "cli-check")
    let third = try sleeper(1)
    _ = try server.content("track_processes", ["action": "start", "pid": third.pid,
                                              "durationSeconds": 30, "intervalSeconds": 1])
    try third.wait(3)
    // Allow the running recorder to sample the exit while the MCP input pipe stays open.
    Thread.sleep(forTimeInterval: 1.5)
    server.child.signal(SIGTERM)
    #expect(try server.child.wait(10) == 0)
    #expect(try runCount() == 3)
}

@Test func preflightHooksBoundLatencyAndSuppressRepeatedSessionSignals() throws {
    let fixture = try IntegrationFixture()
    let row: [String: Any] = ["t": ISO8601DateFormatter().string(from: Date()),
                              "cpuPercent": 99, "memoryPressure": "normal"]
    var history = try JSONSerialization.data(withJSONObject: row)
    history.append(10)
    try history.write(to: fixture.home.appendingPathComponent("history.jsonl"))

    func hook(_ agent: String, input: String?, deadline: TimeInterval = 2) throws -> Data {
        let clock = ContinuousClock()
        let start = clock.now
        let child = try ProbeChild(fixture.cli, ["preflight", "--agent", agent], home: fixture.home)
        if let input {
            try child.send(Data(input.utf8))
            child.closeInput()
        }
        #expect(try child.wait(deadline) == 0)
        let output = try child.remainingOutput()
        #expect(start.duration(to: clock.now) < .seconds(deadline))
        return output
    }
    func checkOutput(_ data: Data) throws {
        let result = try probeObject(data)
        #expect(Set(result.keys) == ["hookSpecificOutput"])
        let hook = try result.field("hookSpecificOutput", [String: Any].self)
        #expect(Set(hook.keys) == ["additionalContext", "hookEventName"])
        #expect(hook["hookEventName"] as? String == "PreToolUse")
        let context = try hook.field("additionalContext", String.self)
        #expect(context.utf8.count <= 512)
    }

    for _ in 0..<20 {
        try checkOutput(hook("claude-code", input: "{}", deadline: 0.2))
    }
    try checkOutput(hook("codex", input: "{}", deadline: 0.2))
    // Keep stdin open for the entire invocation. A blocking read would miss the hook deadline.
    try checkOutput(hook("codex", input: nil, deadline: 0.2))
    let session = #"{"session_id":"a"}"#
    try checkOutput(hook("codex", input: session))
    #expect(try hook("codex", input: session).isEmpty)
    try checkOutput(hook("codex", input: #"{"session_id":"b"}"#))
    let state = fixture.home.appendingPathComponent("preflight-sessions.json")
    let attributes = try FileManager.default.attributesOfItem(atPath: state.path)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
    #expect(try hook("codex", input: "malformed").isEmpty)
    try FileManager.default.removeItem(at: state)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: false)
    #expect(try hook("codex", input: session).isEmpty)
}
