import Darwin
import Foundation
import Testing

typealias ProbeObject = [String: Any]

struct IntegrationFixture {
    let cli: URL
    let home = TestTemp.dir()

    init() throws {
        cli = Bundle(for: ProbeChild.self).bundleURL.deletingLastPathComponent().appendingPathComponent("cydeck")
        try #require(FileManager.default.isExecutableFile(atPath: cli.path), "Missing test product at \(cli.path)")
    }
}

struct ProbeFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) { self.description = description }
}

extension Dictionary where Key == String, Value == Any {
    func field<T>(_ key: String, _ type: T.Type) throws -> T {
        guard let value = self[key] as? T else {
            throw ProbeFailure("Missing or invalid \(key); expected \(type)")
        }
        return value
    }
}

func probeObject(_ bytes: Data) throws -> ProbeObject {
    guard let result = try JSONSerialization.jsonObject(with: bytes) as? ProbeObject else {
        throw ProbeFailure("Expected a JSON object")
    }
    return result
}

func filePermissions(_ url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

/// One interactive subprocess. Consume stdout up to a newline without reading past a deadline.
final class ProbeChild {
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var pending = Data()
    private let finished = DispatchGroup()
    var pid: Int32 { process.processIdentifier }

    init(_ executable: URL, _ arguments: [String], home: URL? = nil, discardOutput: Bool = false) throws {
        process.executableURL = executable
        process.arguments = arguments
        if let home {
            var environment = ProcessInfo.processInfo.environment
            environment["CYDECK_HOME"] = home.path
            process.environment = environment
        }
        process.standardInput = input
        process.standardOutput = discardOutput ? FileHandle.nullDevice as Any : output
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        finished.enter()
        process.terminationHandler = { [finished] _ in finished.leave() }
        do { try process.run() } catch { finished.leave(); throw error }
    }

    deinit {
        closeInput()
        if process.isRunning {
            _ = kill(pid, SIGKILL)
            process.waitUntilExit()
        }
    }

    func send(_ data: Data) throws { try input.fileHandleForWriting.write(contentsOf: data) }
    func closeInput() { try? input.fileHandleForWriting.close() }
    func signal(_ number: Int32) { if process.isRunning { _ = kill(pid, number) } }

    @discardableResult
    func wait(_ seconds: TimeInterval) throws -> Int32 {
        guard finished.wait(timeout: .now() + seconds) == .success else {
            throw ProbeFailure("Timed out waiting for PID \(pid) (\(process.arguments ?? []))")
        }
        return process.terminationStatus
    }

    func readLine(timeout: TimeInterval = 12) throws -> Data {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            if let newline = pending.firstIndex(of: 10) {
                let line = Data(pending[..<newline])
                pending.removeSubrange(...newline)
                return line
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw ProbeFailure("Timed out reading from PID \(pid)") }
            let handle = output.fileHandleForReading
            var fd = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&fd, 1, Int32(ceil(remaining * 1000)))
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { throw ProbeFailure("No response from PID \(pid)") }
            let bytes = handle.availableData
            guard !bytes.isEmpty else { throw ProbeFailure("Unexpected EOF from PID \(pid)") }
            pending.append(bytes)
        }
    }

    /// Only call after wait when the child writes a small, bounded final result.
    func remainingOutput() throws -> Data {
        pending + (try output.fileHandleForReading.readToEnd() ?? Data())
    }
}

final class ProbeSession {
    let child: ProbeChild
    private var id = 0
    private(set) var lastWireBytes = 0

    init(_ fixture: IntegrationFixture, client: String, name: String? = nil) throws {
        let args = ["mcp"] + (name.map { ["--name", $0] } ?? [])
        child = try ProbeChild(fixture.cli, args, home: fixture.home)
        _ = try request("initialize", ["protocolVersion": "2025-06-18", "capabilities": ProbeObject(),
                                       "clientInfo": ["name": client, "version": "1"]])
        try child.send(Data("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n".utf8))
    }

    func close() throws {
        child.closeInput()
        try #require(try child.wait(5) == 0, "MCP server exit")
    }

    func request(_ method: String, _ params: ProbeObject = [:]) throws -> ProbeObject {
        id += 1
        let message: ProbeObject = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        var line = try JSONSerialization.data(withJSONObject: message)
        line.append(10)
        try child.send(line)
        let bytes = try child.readLine()
        lastWireBytes = bytes.count + 1
        let response = try probeObject(bytes)
        try #require(response["id"] as? Int == id, "Unexpected response to \(method) (id \(id))")
        return try response.field("result", ProbeObject.self)
    }

    func schemas() throws -> [String: ProbeObject] {
        let tools = try request("tools/list").field("tools", [ProbeObject].self)
        var schemas: [String: ProbeObject] = [:]
        for tool in tools {
            let name = try tool.field("name", String.self)
            let schema = try tool.field("inputSchema", ProbeObject.self)
            schemas[name] = try schema.field("properties", ProbeObject.self)
        }
        return schemas
    }

    func result(_ tool: String, _ args: ProbeObject) throws -> ProbeObject {
        try request("tools/call", ["name": tool, "arguments": args])
    }

    func rejected(_ tool: String, _ args: ProbeObject) throws {
        let result = try result(tool, args)
        try #require(result["isError"] as? Bool == true, "Expected rejection of \(tool) \(args)")
    }

    func content(_ tool: String, _ args: ProbeObject, verifyText: Bool = false) throws -> ProbeObject {
        let result = try result(tool, args)
        try #require(result["isError"] as? Bool == false, "Tool failed: \(tool) \(args): \(result)")
        let structured = try result.field("structuredContent", ProbeObject.self)
        if verifyText {
            let items = try result.field("content", [ProbeObject].self)
            guard let text = items.first?["text"] as? String, let line = text.split(separator: "\n").last else {
                throw ProbeFailure("Missing MCP text for \(tool)")
            }
            let bytes = Data(line.utf8)
            try #require(bytes.count <= 4096, "\(tool) exceeded the structured text budget")
            let parsed = try probeObject(bytes)
            try #require(NSDictionary(dictionary: structured).isEqual(to: parsed), "Mismatched MCP text and content")
        }
        return structured
    }
}
