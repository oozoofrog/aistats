import Foundation

/// Fixed wall-clock columns. Two readings with the same persisted second are distinct samples.
public struct HistoryWindow: Equatable, Sendable {
    public enum Span: Int, CaseIterable, Sendable {
        case quarterHour = 15, hour = 60
        public var step: TimeInterval { Double(rawValue * 60 / HistoryWindow.columns) }
    }

    public enum Pressure: String, Sendable {
        case normal, warning, critical
    }

    public struct Reading: Equatable, Sendable {
        public private(set) var count = 0
        public private(set) var peak: Double?
        private var total = 0.0
        public var mean: Double? { count == 0 ? nil : total / Double(count) }

        fileprivate mutating func add(_ value: Double?) {
            guard let value, value.isFinite, value >= 0 else { return }
            total += value
            count += 1
            peak = max(peak ?? value, value)
        }
    }

    public struct Column: Equatable, Sendable {
        public let start: Date
        public let end: Date
        public private(set) var count = 0
        public private(set) var cpu = Reading()
        public private(set) var gpu = Reading()
        public private(set) var memory = Reading()
        public private(set) var received = Reading()
        public private(set) var sent = Reading()
        public private(set) var battery = Reading()
        public private(set) var knownPressure = 0
        public private(set) var critical = 0
        public private(set) var warnings = 0
        public private(set) var cpuDuringCritical = Reading()
        public private(set) var freeChange: Int64?
        public var pressure: Pressure? {
            if critical > 0 { return .critical }
            if warnings > 0 { return .warning }
            return knownPressure > 0 ? .normal : nil
        }

        fileprivate mutating func add(_ point: HistoryPoint) {
            count += 1
            cpu.add(point.cpuPercent)
            gpu.add(point.gpuPercent)
            memory.add(point.memoryUsedPercent)
            received.add(point.receivedBytesPerSecond)
            sent.add(point.sentBytesPerSecond)
            battery.add(point.batteryPercent.map(Double.init))
            guard let level = Pressure(rawValue: point.memoryPressure) else { return }
            knownPressure += 1
            if level == .warning { warnings += 1 }
            if level == .critical {
                critical += 1
                cpuDuringCritical.add(point.cpuPercent)
            }
        }

        fileprivate mutating func setDiskChange(_ delta: Int64) { freeChange = delta }
    }

    public static let columns = 30
    public let span: Span
    public let bins: [Column]
    public let through: Date
    public let latest: Date?
    public let freeChange: Int64?
    public let diskReads: Int

    /// Include the newest sample, never a later one. Only the final column can be incomplete.
    public init(points: [HistoryPoint], span: Span, through: Date) {
        self.span = span
        self.through = through
        let step = span.step
        let last = floor(through.timeIntervalSince1970 / step) * step
        let start = Date(timeIntervalSince1970: last - Double(Self.columns - 1) * step)
        var columns = (0..<Self.columns).map { i in
            Column(start: start.addingTimeInterval(Double(i) * step),
                   end: start.addingTimeInterval(Double(i + 1) * step))
        }
        var newest: Date?
        var readings: [Date: Int64] = [:]
        for point in points where point.t >= start && point.t <= through {
            let index = Int(point.t.timeIntervalSince(start) / step)
            columns[index].add(point)
            newest = max(newest ?? point.t, point.t)
            if let at = point.diskReadAt, at >= start, at <= through,
               let bytes = point.diskAvailableBytes, let value = Int64(exactly: bytes) {
                readings[at] = value
            }
        }
        // A cached disk read can appear in many samples. Charge each delta once, at its later read.
        let times = readings.keys.sorted()
        for (a, b) in zip(times, times.dropFirst()) where b.timeIntervalSince(a) <= 90 {
            let index = Int(b.timeIntervalSince(start) / step)
            let delta = readings[b]! - readings[a]!
            columns[index].setDiskChange((columns[index].freeChange ?? 0) + delta)
        }
        if times.count > 1, let first = times.first, let last = times.last {
            freeChange = readings[last]! - readings[first]!
        } else {
            freeChange = nil
        }
        diskReads = times.count
        latest = newest
        bins = columns
    }
}
