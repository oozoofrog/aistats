#!/usr/bin/env swift
import AppKit
import ApplicationServices

struct CheckError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func attribute(_ name: String, of element: AXUIElement) throws -> CFTypeRef? {
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
    switch result {
    case .success: return value
    case .noValue, .attributeUnsupported: return nil
    default: throw CheckError("Could not read \(name) (AX error \(result.rawValue)).")
    }
}

func deck(of app: AXUIElement) throws -> CGSize? {
    let windows = try attribute(kAXWindowsAttribute, of: app) as? [AXUIElement] ?? []
    guard let window = try windows.first(where: {
        try attribute(kAXIdentifierAttribute, of: $0) as? String == "cydeck.deck"
    }) else { return nil }
    guard let value = try attribute(kAXSizeAttribute, of: window),
          CFGetTypeID(value) == AXValueGetTypeID() else { throw CheckError("Missing deck size.") }
    var size = CGSize.zero
    guard AXValueGetValue(value as! AXValue, .cgSize, &size) else { throw CheckError("Invalid deck size.") }
    return size
}

func press(_ element: AXUIElement) throws {
    let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
    guard result == .success else { throw CheckError("Could not press the status item (AX error \(result.rawValue)).") }
}

func waitUntil(_ predicate: () throws -> Bool) throws -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(3)
    repeat {
        if try predicate() { return true }
        Thread.sleep(forTimeInterval: 0.1)
    } while clock.now < deadline
    return try predicate()
}

func check(bundleID: String) throws {
    let matches = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    guard matches.count == 1, let target = matches.first else {
        throw CheckError("Expected one running app with bundle identifier \(bundleID). Found \(matches.count).")
    }
    guard AXIsProcessTrusted() else { throw CheckError("Accessibility permission is required to inspect the status item.") }

    let app = AXUIElementCreateApplication(target.processIdentifier)
    guard let bar = try attribute(kAXExtrasMenuBarAttribute, of: app),
          CFGetTypeID(bar) == AXUIElementGetTypeID() else { throw CheckError("Status menu bar is unavailable.") }
    let items = try attribute(kAXChildrenAttribute, of: bar as! AXUIElement) as? [AXUIElement] ?? []
    guard let statusItem = try items.first(where: {
        try attribute(kAXIdentifierAttribute, of: $0) as? String == "cydeck.statusItem"
    }) else { throw CheckError("Cydeck status item is unavailable.") }
    let initial = try deck(of: app)
    guard (initial?.height ?? 0) < 200 else { throw CheckError("Close the expanded panel first.") }
    try press(statusItem)
    guard try waitUntil({ (try deck(of: app)?.height ?? 0) >= 200 }) else {
        throw CheckError("The panel did not expand.")
    }
    try press(statusItem)
    guard try waitUntil({ try deck(of: app) == initial }) else {
        throw CheckError("The panel did not return to the previous HUD or hidden state.")
    }
    print("The status item opened and closed the Cydeck panel.")
}

do {
    guard CommandLine.arguments.count == 2 else { throw CheckError("Usage: check-popover.swift <bundle-identifier>") }
    try check(bundleID: CommandLine.arguments[1])
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
