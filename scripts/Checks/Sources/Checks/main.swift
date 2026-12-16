import Darwin
import Foundation

typealias Object = [String: Any]

struct CheckFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

func require(_ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () throws -> String) throws {
    if try !condition() { throw CheckFailure(try message()) }
}

struct Harness {
    let cli: URL
    let home: URL

    // A session can write more than a pipe buffer while the client holds stdin open.
    func run(_ args: [String], input: Data = Data(), hold: TimeInterval = 0, tail: Data = Data()) throws
        -> (status: Int32, stdout: Data, stderr: Data) {
        let files = FileManager.default
        let out = home.appendingPathComponent("stdout"), err = home.appendingPathComponent("stderr")
        for file in [out, err] { try Data().write(to: file) }
        defer { for file in [out, err] { try? files.removeItem(at: file) } }
        let stdout = try FileHandle(forWritingTo: out), stderr = try FileHandle(forWritingTo: err)
        defer { try? stdout.close(); try? stderr.close() }
        let child = Process(), pipe = Pipe()
        child.executableURL = cli
        child.arguments = args
        child.environment = ProcessInfo.processInfo.environment.merging(["CYDECK_HOME": home.path]) { _, local in local }
        child.standardOutput = stdout
        child.standardError = stderr
        child.standardInput = pipe
        let writer = pipe.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let done = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in done.signal() }
        try child.run()
        defer {
            if child.isRunning { child.terminate(); child.waitUntilExit() }
        }
        try writer.write(contentsOf: input)
        if hold > 0 { Thread.sleep(forTimeInterval: hold) }
        if !tail.isEmpty { try writer.write(contentsOf: tail) }
        try writer.close()
        try require(done.wait(timeout: .now() + 45) == .success, "Timed out waiting for \(args)")
        return (child.terminationStatus, try Data(contentsOf: out), try Data(contentsOf: err))
    }

    func mcpWire(_ input: Data, hold: TimeInterval, tail: Data) throws -> Data {
        let output = try run(["mcp"], input: input, hold: hold, tail: tail)
        try require(output.status == 0, String(decoding: output.stderr, as: UTF8.self))
        return output.stdout
    }
}

func check() throws {
    try require(CommandLine.arguments.count == 2, "Usage: Checks /path/to/cydeck")
    let path = CommandLine.arguments[1]
    if path == "fixture-spawn-loop" { try smokeSpawnLoop(); return }
    let files = FileManager.default
    try require(files.isExecutableFile(atPath: path), "Missing cydeck at \(path)")
    let home = files.temporaryDirectory.appendingPathComponent("cydeck-check-\(UUID())")
    try files.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: home) }
    try smoke(Harness(cli: URL(fileURLWithPath: path), home: home))
}

do { try check() } catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
