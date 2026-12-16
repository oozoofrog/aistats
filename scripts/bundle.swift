#!/usr/bin/env swift
import Darwin
import Foundation

struct InstallError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

let files = FileManager.default
let project = URL(fileURLWithPath: #filePath).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent()

@discardableResult
func run(_ tool: String, _ arguments: [String], capture: Bool = false) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.currentDirectoryURL = project
    let pipe = capture ? Pipe() : nil
    if let pipe { process.standardOutput = pipe }
    try process.run()
    let output = pipe?.fileHandleForReading.readDataToEndOfFile() ?? Data()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw InstallError("\(tool) \(arguments.joined(separator: " ")) exited with status \(process.terminationStatus).")
    }
    return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

func temporaryDirectory(in parent: URL, prefix: String) throws -> URL {
    var template = Array(parent.appendingPathComponent(prefix + ".XXXXXX").path.utf8CString)
    guard mkdtemp(&template) != nil else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return URL(fileURLWithPath: String(cString: template), isDirectory: true)
}

func buildAndInstall(in destination: URL) throws {
    var isDirectory: ObjCBool = false
    guard files.fileExists(atPath: destination.path, isDirectory: &isDirectory),
          isDirectory.boolValue, files.isWritableFile(atPath: destination.path) else {
        throw InstallError("Install directory must exist and be writable: \(destination.path)")
    }
    let volume = URL(fileURLWithPath: "/Volumes/InternalFast")
    let eyebuild = (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":")
        .map { URL(fileURLWithPath: $0).appendingPathComponent("eyebuild").path }
        .first(where: files.isExecutableFile(atPath:))
    let usesVolume = project.path.hasPrefix(volume.path + "/") || files.fileExists(atPath: volume.path)
    var scratchParent = files.temporaryDirectory
    if usesVolume {
        guard try volume.resourceValues(forKeys: [.volumeURLKey]).volume?.standardizedFileURL.path == volume.path else {
            throw InstallError("\(volume.path) must be mounted before building Cydeck.")
        }
        let buildRoot = volume.appendingPathComponent("build", isDirectory: true)
        let temporaryRoot = volume.appendingPathComponent("tmp", isDirectory: true)
        for root in [buildRoot, temporaryRoot] {
            guard try root.resolvingSymlinksInPath().resourceValues(forKeys: [.volumeURLKey]).volume?.path == volume.path,
                  files.isWritableFile(atPath: root.path) else {
                throw InstallError("Expected a writable directory on \(volume.path): \(root.path)")
            }
        }
        scratchParent = buildRoot.appendingPathComponent("cydeck", isDirectory: true)
        try files.createDirectory(at: scratchParent, withIntermediateDirectories: true)
        setenv("EYEBUILD_ROOT", buildRoot.path, 1)
        setenv("TMPDIR", temporaryRoot.path, 1)
    }

    let scratch = try temporaryDirectory(in: scratchParent, prefix: "install")
    defer { try? files.removeItem(at: scratch) }
    let buildTool = eyebuild ?? "/usr/bin/env"
    let prefix = eyebuild == nil ? [] : ["lock", "cydeck-install", "--"]
    let buildArgs = prefix + ["swift", "build", "--scratch-path", scratch.path, "-c", "release"]
    try run(buildTool, buildArgs)
    let bin = URL(fileURLWithPath: try run(buildTool, buildArgs + ["--show-bin-path"], capture: true))
    let fontBundle = bin.appendingPathComponent("Cydeck_CydeckMenu.bundle")
    var fonts = fontBundle.appendingPathComponent("Contents/Resources/Fonts")
    if !files.fileExists(atPath: fonts.path) { fonts = fontBundle.appendingPathComponent("Fonts") }
    for name in ["Orbitron-Black.ttf", "Orbitron-Bold.ttf", "JetBrainsMono-Regular.ttf",
                 "JetBrainsMono-Bold.ttf", "Orbitron-OFL.txt", "JetBrainsMono-OFL.txt", "NOTICE.md"] {
        let font = fonts.appendingPathComponent(name)
        guard (try font.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else {
            throw InstallError("Empty font resource at \(font.path).")
        }
    }

    // Stage beside the destination so one rename can publish the entire verified bundle.
    let stage = try temporaryDirectory(in: destination, prefix: ".cydeck-install")
    defer { try? files.removeItem(at: stage) }
    let app = stage.appendingPathComponent("Cydeck.app", isDirectory: true)
    let contents = app.appendingPathComponent("Contents")
    let executables = contents.appendingPathComponent("MacOS")
    let resources = contents.appendingPathComponent("Resources")
    try files.createDirectory(at: executables, withIntermediateDirectories: true)
    try files.createDirectory(at: resources, withIntermediateDirectories: true)
    for name in ["CydeckMenu", "cydeck"] {
        try files.copyItem(at: bin.appendingPathComponent(name), to: executables.appendingPathComponent(name))
    }
    try files.copyItem(at: fontBundle, to: resources.appendingPathComponent(fontBundle.lastPathComponent))
    let swiftalMetalBundle = bin.appendingPathComponent("Swiftal_SwiftalMetal.bundle")
    if files.fileExists(atPath: swiftalMetalBundle.path) {
        try files.copyItem(at: swiftalMetalBundle, to: resources.appendingPathComponent(swiftalMetalBundle.lastPathComponent))
    }
    let plist = contents.appendingPathComponent("Info.plist")
    try files.copyItem(at: project.appendingPathComponent("Resources/Info.plist"), to: plist)
    try files.copyItem(at: project.appendingPathComponent("Resources/AppIcon.icns"),
                       to: resources.appendingPathComponent("AppIcon.icns"))

    let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
    let cli = executables.appendingPathComponent("cydeck")
    let version = try run(cli.path, ["version"], capture: true)
    guard let appVersion = info?["CFBundleShortVersionString"] as? String, appVersion == version else {
        throw InstallError("CLI version \(version) does not match the staged Info.plist.")
    }
    let configuredIdentity = ProcessInfo.processInfo.environment["CYDECK_SIGN_IDENTITY"] ?? ""
    let identity = configuredIdentity.isEmpty ? "-" : configuredIdentity
    try run("/usr/bin/codesign", ["--force", "--sign", identity, cli.path])
    try run("/usr/bin/codesign", ["--force", "--sign", identity, app.path])
    try run("/usr/bin/codesign", ["--verify", "--strict", app.path])

    let installed = destination.appendingPathComponent("Cydeck.app")
    if renamex_np(app.path, installed.path, UInt32(RENAME_EXCL)) != 0 {
        guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard let identifier = info?["CFBundleIdentifier"] as? String,
              Bundle(url: installed)?.bundleIdentifier == identifier else {
            throw InstallError("Another bundle occupies \(installed.path).")
        }
        guard renamex_np(app.path, installed.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
    print(installed.path)
}

do {
    guard CommandLine.arguments.count <= 2 else { throw InstallError("Usage: bundle.swift [install-directory]") }
    let destination = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "/Applications", isDirectory: true)
    try buildAndInstall(in: destination)
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
