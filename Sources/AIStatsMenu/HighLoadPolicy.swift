import Foundation
import StatsCore

/// Backs off the heavy process-table scan while the Mac is busy, so the scan never competes with the fast
/// telemetry lane or the panel's animation frames when CPU is pinned at 100 %.
///
/// Pure value type: the caller feeds it the time, the latest CPU reading and the last scan's duration.
struct HighLoadPolicy: Equatable {
    static let normalScanInterval: TimeInterval = 2.0
    static let highLoadScanInterval: TimeInterval = 4.0
    static let saturatedScanInterval: TimeInterval = 6.0
    static let highLoadCPU = 85.0
    static let saturatedCPU = 95.0
    static let highLoadScanDuration: TimeInterval = 0.15
    static let saturatedScanDuration: TimeInterval = 0.35
    /// The refresh timer fires every 2 s with 0.5 s tolerance, so a scan counts as due slightly early;
    /// otherwise a tick that lands at 1.98 s would push a 2 s interval out to 4 s.
    static let dueSlack: TimeInterval = 0.5

    private(set) var lastScanStart: TimeInterval?
    private(set) var lastScanDuration: TimeInterval?

    /// The interval between process scans for the current load. Always below `SystemSampler.maxProcessInterval`,
    /// so per-process CPU percentages stay fresh across scans.
    static func scanInterval(cpuPercent: Double?, lastScanDuration: TimeInterval?) -> TimeInterval {
        let cpu = cpuPercent ?? 0
        let duration = lastScanDuration ?? 0
        if cpu >= saturatedCPU || duration >= saturatedScanDuration { return saturatedScanInterval }
        if cpu >= highLoadCPU || duration >= highLoadScanDuration { return highLoadScanInterval }
        return normalScanInterval
    }

    func scanInterval(cpuPercent: Double?) -> TimeInterval {
        Self.scanInterval(cpuPercent: cpuPercent, lastScanDuration: lastScanDuration)
    }

    func isDue(at now: TimeInterval, cpuPercent: Double?) -> Bool {
        guard let lastScanStart else { return true }
        return now - lastScanStart >= scanInterval(cpuPercent: cpuPercent) - Self.dueSlack
    }

    mutating func began(at now: TimeInterval) { lastScanStart = now }
    mutating func finished(duration: TimeInterval) { lastScanDuration = max(0, duration) }

    /// Forgets the backoff so the next tick scans at once (a Host was just exposed).
    mutating func reset() {
        lastScanStart = nil
        lastScanDuration = nil
    }

    /// Hysteresis for shedding decorative ambient loops under CPU saturation: enter at ≥ 95 % CPU or a critical
    /// thermal state, leave only below 88 % CPU with a non-critical thermal state, so the panel does not flap
    /// between shed and unshed while the CPU hovers around the threshold.
    struct Saturation: Equatable {
        static let enterCPU = 95.0
        static let exitCPU = 88.0
        /// Ambient decoration that stops while saturated. Sparks, hazard, boot, warnings, busy rows, readings,
        /// segment and chart transitions and the CRT power cycle keep running.
        static let shedLoops: Set<EffectID> = [.grid, .shimmer, .chartScan]

        private(set) var isSaturated = false

        /// Feeds the newest reading. A missing CPU reading keeps the current state unless the thermal state is
        /// critical. Returns true when the state changed.
        @discardableResult
        mutating func update(cpuPercent: Double?, thermalState: String?) -> Bool {
            let critical = thermalState == "critical"
            let next: Bool
            if isSaturated {
                guard let cpu = cpuPercent else { return false }
                next = critical || cpu >= Self.exitCPU
            } else {
                next = critical || (cpuPercent ?? 0) >= Self.enterCPU
            }
            defer { isSaturated = next }
            return next != isSaturated
        }

        mutating func update(_ sample: Snapshot?) -> Bool {
            guard let sample else { return false }
            return update(cpuPercent: sample.isAvailable("cpu") ? sample.cpu.usagePercent : nil,
                          thermalState: sample.thermalState)
        }
    }
}

/// Keeps the app's activity latency-critical while a Host is exposed (`AppModel.setExposed`).
/// Injected so tests can count acquires and releases without touching `ProcessInfo`.
struct ActivityLease {
    let acquire: () -> NSObjectProtocol
    let release: (NSObjectProtocol) -> Void

    static let reason = "AIStats panel exposed"

    static let live = ActivityLease(
        acquire: {
            ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: reason)
        },
        release: { ProcessInfo.processInfo.endActivity($0) }
    )
}
