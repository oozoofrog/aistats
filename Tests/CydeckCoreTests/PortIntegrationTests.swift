import Darwin
import Foundation
import Testing
@testable import CydeckCore

private func checkedSocketResult(_ value: Int32) throws -> Int32 {
    guard value >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    return value
}

private struct LoopbackSocket {
    let handle: FileHandle
    let port: Int

    init(family: Int32, port: Int = 0, connect: Bool = false) throws {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_family = family
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        var result: UnsafeMutablePointer<addrinfo>?
        let host = family == AF_INET6 ? "::1" : "127.0.0.1"
        let rc = getaddrinfo(host, String(port), &hints, &result)
        guard rc == 0, let result else { throw NSError(domain: "getaddrinfo", code: Int(rc)) }
        defer { freeaddrinfo(result) }

        let fd = try checkedSocketResult(socket(family, SOCK_STREAM, IPPROTO_TCP))
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        _ = try checkedSocketResult(fcntl(fd, F_SETFD, FD_CLOEXEC))
        if family == AF_INET6 {
            var only: Int32 = 1
            _ = try checkedSocketResult(setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &only, socklen_t(MemoryLayout<Int32>.size)))
        }
        let address = result.pointee.ai_addr, length = result.pointee.ai_addrlen
        if connect {
            _ = try checkedSocketResult(Darwin.connect(fd, address, length))
        } else {
            _ = try checkedSocketResult(Darwin.bind(fd, address, length))
        }

        var bound = sockaddr_storage()
        var boundLength = socklen_t(MemoryLayout<sockaddr_storage>.size)
        self.port = try withUnsafeMutablePointer(to: &bound) { storage in
            try storage.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                _ = try checkedSocketResult(getsockname(fd, pointer, &boundLength))
            }
            let raw = UnsafeRawPointer(storage)
            let networkPort = family == AF_INET6 ? raw.load(as: sockaddr_in6.self).sin6_port : raw.load(as: sockaddr_in.self).sin_port
            return Int(UInt16(bigEndian: networkPort))
        }
    }

    func listen() throws {
        _ = try checkedSocketResult(Darwin.listen(handle.fileDescriptor, 16))
    }
}

/// sleep keeps exactly the descriptor installed as stdin. Foundation reaps each child on exit.
private func socketHolder(_ descriptor: FileHandle) throws -> Process {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["60"]
    child.standardInput = descriptor
    try child.run()
    return child
}

private func stopHolder(_ child: Process) {
    if child.isRunning { child.terminate() }
    child.waitUntilExit()
}

@Test func tcpPortLookupAndWaitOverStdio() throws {
    let fixture = try IntegrationFixture()
    let session = try ProbeSession(fixture, client: "port-check")
    func call(_ tool: String, _ args: ProbeObject) throws -> ProbeObject {
        let payload = try session.content(tool, args)
        #expect(session.lastWireBytes <= 4096)
        return payload
    }
    func find(_ port: Int, _ extra: ProbeObject = [:]) throws -> ProbeObject {
        var args = extra
        args["port"] = port
        return try call("find_processes", args)
    }
    func wait(_ port: Int, timeout: Int = 1) throws -> ProbeObject {
        try call("wait_for", ["condition": "port_listening", "port": port, "timeoutSeconds": timeout])
    }

    let schemas = try session.schemas()
    #expect(schemas["find_processes"]?["port"] != nil)
    #expect(schemas["wait_for"]?["port"] != nil)
    #expect(schemas["track_processes"]?["port"] == nil)
    let invalid: [ProbeObject] = [
        ["port": 0], ["port": 65536], ["port": true], ["port": "80"], ["port": 5, "name": "test"],
        ["port": 5, "match": "glob"], ["port": 5, "argsContain": "test"], ["port": 5, "startToken": "1"],
        ["name": "test", "probeFree": true],
    ]
    for args in invalid {
        try session.rejected("find_processes", args)
        #expect(session.lastWireBytes <= 4096)
    }

    for family in [AF_INET, AF_INET6] {
        let listener = try LoopbackSocket(family: family), port = listener.port
        let bound = try find(port), probed = try find(port, ["probeFree": true])
        #expect(bound["portState"] as? String == "unknown")
        #expect(probed["portState"] as? String == "in_use")
        try listener.listen()
        let lsof = try Subprocess.run("/usr/sbin/lsof", ["-nP", "-a", "-u", String(geteuid()),
                                                        "-iTCP:\(port)", "-sTCP:LISTEN", "-Fp"], timeout: 5)
        try #require(lsof.succeeded, "\(lsof.stderr)")
        let owners = Set(lsof.stdout.split(separator: "\n").filter { $0.first == "p" }.compactMap { Int($0.dropFirst()) })
        #expect(owners == [Int(getpid())])

        var samples = [Double]()
        let clock = ContinuousClock()
        for _ in 0..<20 {
            let start = clock.now
            let report = try find(port, ["match": "exact", "probeFree": true])
            let duration = start.duration(to: clock.now).components
            samples.append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
            #expect(report["portState"] as? String == "listening")
            #expect(report["matched"] as? Int == 1)
            let rows = try report.field("processes", [ProbeObject].self)
            #expect(rows.count == 1)
            let row = try #require(rows.first)
            #expect(try row.field("pid", Int.self) == Int(getpid()))
            #expect(try !row.field("startToken", String.self).isEmpty)
            #expect(row["path"] == nil)
        }
        samples.sort()
        let median = (samples[9] + samples[10]) / 2
        print("Port lookup over \(family == AF_INET ? "IPv4" : "IPv6"): 20 scans, median \(String(format: "%.1f", median)) ms, \(Proc.allPids().count) host processes")

        let observed = try wait(port)
        #expect(observed["state"] as? String == "met")
        #expect(try observed.field("elapsedSeconds", Double.self) <= 0.3)
        #expect((observed["lastObservation"] as? ProbeObject)?["portListening"] as? Bool == true)
        #expect(observed["matched"] as? Int == 1)
        #expect((observed["processes"] as? [ProbeObject])?.first?["pid"] as? Int == Int(getpid()))

        try listener.handle.close()
        let free = try find(port, ["probeFree": true])
        #expect(free["portState"] as? String == "free")
        let rebound = try LoopbackSocket(family: family, port: port)
        try rebound.handle.close()
        let timeout = try wait(port)
        #expect(timeout["state"] as? String == "timed_out")
        #expect(try timeout.field("reason", String.self).contains("other users"))
        #expect((timeout["lastObservation"] as? ProbeObject)?["portListening"] as? Bool == false)
    }

    // Both listeners belong to this process. A different PID holds the connected client.
    let v4 = try LoopbackSocket(family: AF_INET)
    let v6 = try LoopbackSocket(family: AF_INET6, port: v4.port)
    defer { try? v6.handle.close() }
    try v4.listen()
    try v6.listen()
    let clientSocket = try LoopbackSocket(family: AF_INET, port: v4.port, connect: true)
    let client = try socketHolder(clientSocket.handle)
    defer { stopHolder(client) }
    try clientSocket.handle.close()
    let peer = try checkedSocketResult(accept(v4.handle.fileDescriptor, nil, nil))
    defer { Darwin.close(peer) }
    let both = try find(v4.port).field("processes", [ProbeObject].self)
    let owner = try call("find_processes", ["pid": Int(getpid())]).field("processes", [ProbeObject].self)
    #expect(both.count == 1)
    let row = try #require(both.first), identity = try #require(owner.first)
    #expect(try row.field("pid", Int.self) == identity.field("pid", Int.self))
    #expect(try row.field("ppid", Int.self) == identity.field("ppid", Int.self))
    #expect(try row.field("name", String.self) == identity.field("name", String.self))
    #expect(try row.field("startToken", String.self) == identity.field("startToken", String.self))

    let delayed = try LoopbackSocket(family: AF_INET)
    let transition = DispatchGroup()
    transition.enter()
    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(550)) {
        defer { transition.leave() }
        do { try delayed.listen() } catch { Issue.record("Delayed listener failed: \(error)") }
    }
    defer { transition.wait() }
    let becameReady = try wait(delayed.port, timeout: 3)
    #expect(becameReady["state"] as? String == "met")
    #expect(try (0.5...2.1).contains(becameReady.field("elapsedSeconds", Double.self)))

    var holders = [Process]()
    defer { holders.forEach(stopHolder) }
    for _ in 0..<20 { holders.append(try socketHolder(delayed.handle)) }
    let limited = try find(delayed.port, ["limit": 15])
    #expect(limited["matched"] as? Int == 21)
    #expect(limited["truncated"] as? Bool == true)
    let waiting = try wait(delayed.port)
    #expect(waiting["matched"] as? Int == 21)
    #expect(try (1...15).contains(waiting.field("processes", [ProbeObject].self).count))
    try session.close()
}
