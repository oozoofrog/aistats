import AppKit
import CydeckCore
import Foundation
import UserNotifications
import os

extension OriginMetric {
    var label: String {
        switch self { case .cpu: return "CPU"; case .memory: return L10n.text("metric.memory"); case .disk: return L10n.text("metric.diskIO") }
    }
    var thresholdUnit: String {
        switch self { case .cpu: return "%"; case .memory: return "MiB"; case .disk: return "MiB/s" }
    }
    var defaultThreshold: Double { self == .memory ? 1024 : self == .disk ? 1 : 85 }
    /// Short chip title for the shared SORT rail.
    var tag: String {
        switch self { case .cpu: return "CPU"; case .memory: return "MEM"; case .disk: return "DISK" }
    }

    func reading(_ row: AgentSessions.Busy) -> String {
        switch self {
        case .cpu: return String(format: "%.1f%%", row.cpuPercent)
        case .memory: return Format.bytes(row.memoryBytes)
        case .disk: return Format.rate(row.diskBytesPerSecond ?? 0)
        }
    }
}

/// Why a process has no agent origin, in the words both the alert and the TRACE inspector use.
func originReasonText(_ reason: String?) -> String {
    switch reason {
    case "no_agent_ancestor": return L10n.text("origin.launchd")
    case "walk_limit": return L10n.text("origin.limit")
    default: return L10n.text("origin.unknown")
    }
}

extension AgentSessions.Busy {
    var originLabel: String {
        if let agentPid { return "\(agentName ?? L10n.text("agent.name")) (PID \(agentPid))" }
        return originReasonText(unattributed)
    }
}

struct OriginAlertRule: Equatable {
    let metric: OriginMetric
    let threshold: Double

    static var supportsNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    @MainActor static func requestPermission() async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized:
            return true
        case .notDetermined, .provisional:
            return try await center.requestAuthorization(options: [.alert])
        default:
            return false
        }
    }

    static func current(_ defaults: UserDefaults = .standard) -> Self? {
        guard defaults.bool(forKey: "originAlerts"),
              let metric = OriginMetric(rawValue: defaults.string(forKey: "originMetric") ?? "cpu") else { return nil }
        let stored = (defaults.object(forKey: "originThreshold." + metric.rawValue) as? NSNumber)?.doubleValue ?? metric.defaultThreshold
        // A value stored before the stepper (0, negative or out of range) is clamped, so the rule never turns off silently.
        let value = ThresholdStepper.clamp(stored, metric)
        return Self(metric: metric, threshold: metric == .cpu ? value : value * 1_048_576)
    }
}

// Confined to the serial sampler queue.
final class OriginCrossings: @unchecked Sendable {
    private var below: Set<Proc.Key> = []
    private var lastRule: OriginAlertRule?
    private var lastGeneration: UInt64?

    func crossed(processes: [ProcessUsage], rule: OriginAlertRule?, generation: UInt64?) -> [ProcessUsage] {
        if rule != lastRule || generation != lastGeneration { below.removeAll() }
        lastRule = rule
        lastGeneration = generation
        guard let rule, generation != nil else { return [] }
        var next: Set<Proc.Key> = []
        var crossings: [ProcessUsage] = []
        for row in processes {
            guard let token = row.startToken, let start = UInt64(token),
                  let value = OriginSnapshot.value(row, rule.metric) else { continue }
            let key = Proc.Key(pid: row.pid, start: start)
            if value < rule.threshold { next.insert(key) }
            else if below.contains(key) { crossings.append(row) }
        }
        below = next
        return crossings
    }
}

enum ThresholdStepper {
    static func key(_ metric: OriginMetric) -> String { "originThreshold." + metric.rawValue }

    /// One step, in the metric's threshold unit (% · MiB · MiB/s).
    static func step(_ metric: OriginMetric) -> Double {
        switch metric { case .cpu: return 5; case .memory: return 256; case .disk: return 1 }
    }

    static func range(_ metric: OriginMetric) -> ClosedRange<Double> {
        switch metric { case .cpu: return 5...1600; case .memory: return 256...65536; case .disk: return 1...1024 }
    }

    /// Always finite and > 0. A non-finite value falls back to the metric's default.
    static func clamp(_ value: Double, _ metric: OriginMetric) -> Double {
        let range = range(metric)
        guard value.isFinite else { return metric.defaultThreshold }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    static func stepped(_ value: Double, _ metric: OriginMetric, by steps: Int) -> Double {
        clamp(clamp(value, metric) + Double(steps) * step(metric), metric)
    }

    /// Writes back a stored value the stepper could not show, so the readout and the alert rule agree.
    static func normalize(_ metric: OriginMetric, defaults: UserDefaults = .standard) {
        let key = key(metric)
        guard let stored = (defaults.object(forKey: key) as? NSNumber)?.doubleValue else { return }
        let clamped = clamp(stored, metric)
        if clamped != stored { defaults.set(clamped, forKey: key) }
    }

    static func readout(_ value: Double) -> String { String(format: "%.0f", value) }

    static func spokenUnit(_ metric: OriginMetric) -> String {
        switch metric { case .cpu: return L10n.text("unit.percent"); case .memory: return L10n.text("unit.mib"); case .disk: return L10n.text("unit.rate") }
    }
}
