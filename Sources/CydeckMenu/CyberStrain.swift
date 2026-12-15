import CoreGraphics
import Foundation
import CydeckCore

/// How badly one hardware component is stressed, from measured telemetry only.
enum ComponentFault: Int, Comparable, CaseIterable {
    case none, warning, critical

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var label: String {
        switch self {
        case .none: return L10n.text("fault.normal")
        case .warning: return L10n.text("fault.warning")
        case .critical: return L10n.text("fault.critical")
        }
    }

    /// The lowest strain score a fault of this severity implies.
    var scoreFloor: Int {
        switch self {
        case .none: return 0
        case .warning: return SystemStrain.elevatedScore
        case .critical: return SystemStrain.overdriveScore
        }
    }
}

/// The band of the strain gauge: 0–59 nominal, 60–79 elevated, 80–100 overdrive.
enum StrainTier: Int, Comparable {
    case nominal, elevated, cyberpsychosis

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    init(score: Int) {
        if score >= SystemStrain.overdriveScore { self = .cyberpsychosis }
        else if score >= SystemStrain.elevatedScore { self = .elevated }
        else { self = .nominal }
    }

    var label: String {
        switch self {
        case .nominal: return L10n.text("fault.normal")
        case .elevated: return L10n.text("fault.warn")
        case .cyberpsychosis: return L10n.text("strain.overload")
        }
    }

    var tag: String { self == .cyberpsychosis ? "OVR" : "PSY" }

    var symbol: String {
        switch self {
        case .nominal: return "cpu"
        case .elevated: return "bolt.fill"
        case .cyberpsychosis: return "bolt.trianglebadge.exclamationmark.fill"
        }
    }
}

/// System strain for the Cyberpsychosis gauge.
///
/// `score` is the mean of the measured CPU, GPU and memory utilization, raised to the floor of the
/// worst component fault (warning 60, critical 80) so the gauge band always agrees with the faults.
/// Nothing is estimated: a reading the sampler could not take does not contribute.
struct SystemStrain: Equatable {
    struct Cause: Equatable {
        let metric: MetricID
        let fault: ComponentFault
        let text: String
    }

    static let elevatedScore = 60
    static let overdriveScore = 80
    static let busyPercent = 85.0
    static let saturatedPercent = 95.0
    static let lowDiskBytes: UInt64 = PanelWarning.lowDiskFloor
    static let criticalDiskBytes: UInt64 = 5 * 1024 * 1024 * 1024
    static let busyNetworkBytesPerSecond: Double = 500_000_000
    static let saturatedNetworkBytesPerSecond: Double = 900_000_000

    /// 0...100.
    let score: Int
    /// Mean measured utilization of CPU, GPU and memory, when at least one was measured.
    let load: Int?
    /// Only stressed components; a missing key means `.none`.
    let faults: [MetricID: ComponentFault]
    /// Most severe first.
    let causes: [Cause]

    var tier: StrainTier { StrainTier(score: score) }

    func fault(_ id: MetricID) -> ComponentFault { faults[id] ?? .none }

    init(_ sample: Snapshot?) {
        guard let s = sample else {
            score = 0
            load = nil
            faults = [:]
            causes = []
            return
        }
        var causes: [Cause] = []
        func usage(_ percent: Double) -> ComponentFault {
            percent >= Self.saturatedPercent ? .critical : percent >= Self.busyPercent ? .warning : .none
        }
        var loads: [Double] = []
        if s.isAvailable("cpu") {
            loads.append(s.cpu.usagePercent)
            let fault = usage(s.cpu.usagePercent)
            if fault != .none { causes.append(Cause(metric: .cpu, fault: fault, text: L10n.text("strain.cpu", Format.percent(s.cpu.usagePercent)))) }
        }
        switch s.thermalState {
        case "critical": causes.append(Cause(metric: .cpu, fault: .critical, text: L10n.text("strain.criticalHeat")))
        case "serious": causes.append(Cause(metric: .cpu, fault: .warning, text: L10n.text("strain.highHeat")))
        default: break
        }
        if let gpu = s.gpu, s.isAvailable("gpu") {
            loads.append(gpu.usagePercent)
            let fault = usage(gpu.usagePercent)
            if fault != .none { causes.append(Cause(metric: .gpu, fault: fault, text: L10n.text("strain.gpu", Format.percent(gpu.usagePercent)))) }
        }
        if s.isAvailable("memory"), s.memory.totalBytes > 0 { loads.append(s.memory.usedPercent) }
        if s.isAvailable("memoryPressure") {
            switch s.memory.pressure {
            case "critical": causes.append(Cause(metric: .memory, fault: .critical, text: L10n.text("strain.criticalMemory")))
            case "warning": causes.append(Cause(metric: .memory, fault: .warning, text: L10n.text("strain.memoryWarning")))
            default: break
            }
        }
        if let disk = s.disk, s.isAvailable("disk"), disk.totalBytes > 0, disk.availableBytes < Self.lowDiskBytes {
            let fault: ComponentFault = disk.availableBytes < Self.criticalDiskBytes ? .critical : .warning
            causes.append(Cause(metric: .disk, fault: fault, text: L10n.text("strain.disk", Format.bytes(disk.availableBytes))))
        }
        if s.isAvailable("network") {
            let totalRate = max(0, s.network.receivedBytesPerSecond) + max(0, s.network.sentBytesPerSecond)
            if totalRate >= Self.busyNetworkBytesPerSecond {
                let fault: ComponentFault = totalRate >= Self.saturatedNetworkBytesPerSecond ? .critical : .warning
                causes.append(Cause(metric: .network, fault: fault, text: L10n.text("strain.network", Format.rate(totalRate))))
            }
        }

        var faults: [MetricID: ComponentFault] = [:]
        for cause in causes { faults[cause.metric] = max(faults[cause.metric] ?? .none, cause.fault) }
        let load = loads.isEmpty ? nil : Int((loads.reduce(0, +) / Double(loads.count)).rounded())
        let floor = faults.values.max()?.scoreFloor ?? 0
        self.load = load.map { min(100, max(0, $0)) }
        self.score = min(100, max(0, max(self.load ?? 0, floor)))
        self.faults = faults
        // Stable sort: most severe first, then sampling order.
        self.causes = causes.enumerated().sorted {
            $0.element.fault != $1.element.fault ? $0.element.fault > $1.element.fault : $0.offset < $1.offset
        }.map(\.element)
    }

    func causes(for id: MetricID) -> [Cause] { causes.filter { $0.metric == id } }

    /// Tooltip text. Every line is a measured reading.
    var helpText: String {
        var lines = [L10n.text("strain.score", score, tier.label)]
        if let load { lines.append(L10n.text("strain.average", load)) }
        if causes.isEmpty {
            lines.append(L10n.text("strain.healthy"))
        } else {
            lines.append(L10n.text("strain.causes"))
            lines += causes.map { "· \($0.text) (\($0.fault.label))" }
        }
        lines.append(L10n.text("strain.threshold"))
        return lines.joined(separator: "\n")
    }

    var accessibilityLabel: String {
        var parts = [L10n.text("strain.gauge"), "\(score)", tier.label]
        if let load { parts.append(L10n.text("strain.averageSpoken", load)) }
        parts.append(causes.isEmpty ? L10n.text("strain.healthy") : L10n.text("strain.cause") + causes.map(\.text).joined(separator: ", "))
        return parts.joined(separator: ", ")
    }
}

/// How hot one process runs, on the same scales as the anatomy slots. Pure: no sampling, no state.
///
/// CPU fractions share the CPU slot's whole-machine scale (`percent / (100 × cores)`), so the rows add up
/// toward the slot reading. A row is `.warning` at `SystemStrain.busyPercent` per-core CPU or 1 GiB of memory.
/// It is `.critical` only as the culprit: the top consumer (`rank == 0`) of a metric whose slot is `.critical`.
enum ProcessHeat {
    static let memoryWarningBytes: UInt64 = 1 << 30

    /// 0...1 of the whole machine. Nil when the core count is unknown.
    static func cpuFraction(_ percent: Double, logicalCores: Int) -> Double? {
        guard logicalCores > 0, percent.isFinite else { return nil }
        return min(1, max(0, percent / (100 * Double(logicalCores))))
    }

    /// 0...1 of physical memory. Nil when the total is unknown.
    static func memFraction(_ bytes: UInt64, total: UInt64) -> Double? {
        guard total > 0 else { return nil }
        return min(1, Double(bytes) / Double(total))
    }

    /// `rank` is the row's 0-based position in that metric's descending order. Nil skips the culprit check.
    static func fault(cpuPercent: Double?, memoryBytes: UInt64?, strain: SystemStrain,
                      cpuRank: Int? = nil, memoryRank: Int? = nil) -> ComponentFault {
        if cpuRank == 0, strain.fault(.cpu) == .critical, (cpuPercent ?? 0) > 0 { return .critical }
        if memoryRank == 0, strain.fault(.memory) == .critical, (memoryBytes ?? 0) > 0 { return .critical }
        if let cpuPercent, cpuPercent >= SystemStrain.busyPercent { return .warning }
        if let memoryBytes, memoryBytes >= memoryWarningBytes { return .warning }
        return .none
    }

    /// The plan's `fault(cpuPercent:memoryBytes:strain:rank:)`: `rank` applies to both metrics,
    /// for lists such as Top Processes that are ranked once.
    static func fault(cpuPercent: Double?, memoryBytes: UInt64?, strain: SystemStrain, rank: Int?) -> ComponentFault {
        fault(cpuPercent: cpuPercent, memoryBytes: memoryBytes, strain: strain, cpuRank: rank, memoryRank: rank)
    }

    /// True when the row is `.critical` because it leads a `.critical` slot.
    static func isCulprit(_ fault: ComponentFault) -> Bool { fault == .critical }

    static func ink(_ fault: ComponentFault, calm: Ink = .yellow) -> Ink {
        switch fault {
        case .none: return calm
        case .warning: return .amber
        case .critical: return .danger
        }
    }

    /// Words that go with the color of a row, so the state never relies on color alone.
    static func tagText(_ fault: ComponentFault) -> String? {
        switch fault {
        case .none: return nil
        case .warning: return L10n.text("fault.warn")
        case .critical: return L10n.text("fault.culprit")
        }
    }
}

/// Deterministic electric-arc geometry for a stressed component. Pure math: the same rect, fault,
/// phase and seed always produce the same points.
struct SparkGeometry: Equatable {
    struct Dash: Equatable {
        var from: CGPoint
        var to: CGPoint
        var length: CGFloat { hypot(to.x - from.x, to.y - from.y) }
    }

    /// The phase drawn when no live frame exists (Reduce Motion, closed panel, fixtures).
    static let restingPhase = 0.37
    /// Arc shapes change in steps, which reads as crackling instead of morphing.
    static let steps = 18

    let arcs: [[CGPoint]]
    let dashes: [Dash]

    static func step(_ phase: Double) -> Int {
        let wrapped = phase - phase.rounded(.down)
        return min(steps - 1, max(0, Int(wrapped * Double(steps))))
    }

    static func reach(_ fault: ComponentFault) -> CGFloat {
        switch fault {
        case .none: return 0
        case .warning: return 8
        case .critical: return 11
        }
    }

    static func amplitude(_ fault: ComponentFault) -> CGFloat { fault == .critical ? 2.6 : 1.8 }

    /// No point of any arc or dash lies farther than this outside the component's rect.
    static func maxReach(_ fault: ComponentFault) -> CGFloat {
        fault == .none ? 0 : reach(fault) * 1.15 + 4 + amplitude(fault)
    }

    static func arcCount(_ fault: ComponentFault, phase: Double, seed: Int) -> Int {
        let extra = noise(seed, step(phase), 0) < 0.5 ? 0 : 1
        switch fault {
        case .none: return 0
        case .warning: return 1 + extra
        case .critical: return 3 + extra
        }
    }

    init(rect: CGRect, fault: ComponentFault, phase: Double, seed: Int) {
        guard fault != .none, rect.width > 0, rect.height > 0 else {
            arcs = []
            dashes = []
            return
        }
        let step = Self.step(phase)
        let reach = Self.reach(fault)
        let amp = Self.amplitude(fault)
        var arcs: [[CGPoint]] = []
        for k in 0..<Self.arcCount(fault, phase: phase, seed: seed) {
            let n = 3 + Int(Self.noise(seed, step, k, 5) * 3)
            let start: CGPoint
            let end: CGPoint
            if fault == .critical && k == 0 {
                // A bridge arc crackles across the package face from one edge to the other.
                let horizontal = rect.width >= rect.height
                let a = 0.2 + 0.6 * Self.noise(seed, step, k, 2)
                let b = 0.2 + 0.6 * Self.noise(seed, step, k, 3)
                start = horizontal ? CGPoint(x: rect.minX, y: rect.minY + a * rect.height)
                                   : CGPoint(x: rect.minX + a * rect.width, y: rect.minY)
                end = horizontal ? CGPoint(x: rect.maxX, y: rect.minY + b * rect.height)
                                 : CGPoint(x: rect.minX + b * rect.width, y: rect.maxY)
            } else {
                let edge = Self.edgePoint(rect, seed, step, k)
                let tilt = (Self.noise(seed, step, k, 3) - 0.5) * 1.2
                let dir = Self.rotate(edge.normal, by: tilt)
                let length = reach * (0.55 + 0.45 * Self.noise(seed, step, k, 4))
                start = edge.point
                end = CGPoint(x: start.x + dir.x * length, y: start.y + dir.y * length)
            }
            let dx = end.x - start.x, dy = end.y - start.y
            let span = max(0.001, hypot(dx, dy))
            let perp = CGPoint(x: -dy / span, y: dx / span)
            arcs.append((0...n).map { i in
                let f = CGFloat(i) / CGFloat(n)
                let scale: CGFloat = i == 0 || i == n ? 0 : 1
                let jitter = (Self.noise(seed, step, k, 6 + i) - 0.5) * 2 * amp * scale
                return CGPoint(x: start.x + dx * f + perp.x * jitter, y: start.y + dy * f + perp.y * jitter)
            })
        }
        let count = fault == .critical ? 7 : 3
        let wrapped = phase - phase.rounded(.down)
        let dashes: [Dash] = (0..<count).map { j in
            let salt = 100 + j
            let edge = Self.edgePoint(rect, seed, 0, salt)
            let dir = Self.rotate(edge.normal, by: (Self.noise(seed, salt, 3) - 0.5) * 1.6)
            var life = wrapped * 2 + Self.noise(seed, salt, 7)
            life -= life.rounded(.down)
            let distance = 1.5 + CGFloat(life) * reach * 1.1
            let length = 1.5 + Self.noise(seed, salt, 8)
            let from = CGPoint(x: edge.point.x + dir.x * distance, y: edge.point.y + dir.y * distance)
            return Dash(from: from, to: CGPoint(x: from.x + dir.x * length, y: from.y + dir.y * length))
        }
        self.arcs = arcs
        self.dashes = dashes
    }

    /// Inserts a short-circuit zigzag in the middle of the longest leader segment.
    /// Returns the original points when no segment is long enough to carry one.
    static func kink(_ points: [CGPoint]) -> (points: [CGPoint], node: CGPoint)? {
        guard points.count >= 2 else { return nil }
        var longest = 0
        var best: CGFloat = 0
        for i in 0..<(points.count - 1) {
            let length = hypot(points[i + 1].x - points[i].x, points[i + 1].y - points[i].y)
            if length > best { best = length; longest = i }
        }
        guard best >= 10 else { return nil }
        let a = points[longest], b = points[longest + 1]
        let dir = CGPoint(x: (b.x - a.x) / best, y: (b.y - a.y) / best)
        let perp = CGPoint(x: -dir.y, y: dir.x)
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        func at(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
            CGPoint(x: mid.x + dir.x * along + perp.x * across, y: mid.y + dir.y * along + perp.y * across)
        }
        let zigzag = [at(-3.5, 0), at(-1.2, 2.8), at(1.2, -2.8), at(3.5, 0)]
        return (Array(points[...longest]) + zigzag + Array(points[(longest + 1)...]), mid)
    }

    /// Short rays of the spark node that sits on a kinked leader.
    static func node(at center: CGPoint, phase: Double, seed: Int) -> [Dash] {
        let step = step(phase)
        let turn = Double(step) * .pi / 9
        return (0..<4).map { i in
            let angle = turn + Double(i) * .pi / 2
            let length = 2.5 + 1.5 * noise(seed, step, 200 + i)
            let dir = CGPoint(x: cos(angle), y: sin(angle))
            return Dash(from: CGPoint(x: center.x + dir.x * 1.2, y: center.y + dir.y * 1.2),
                        to: CGPoint(x: center.x + dir.x * (1.2 + length), y: center.y + dir.y * (1.2 + length)))
        }
    }

    private static func edgePoint(_ rect: CGRect, _ seed: Int, _ step: Int, _ salt: Int) -> (point: CGPoint, normal: CGPoint) {
        let t = 0.15 + 0.7 * noise(seed, step, salt, 2)
        switch Int(noise(seed, step, salt, 1) * 4) {
        case 0: return (CGPoint(x: rect.minX + t * rect.width, y: rect.minY), CGPoint(x: 0, y: -1))
        case 1: return (CGPoint(x: rect.maxX, y: rect.minY + t * rect.height), CGPoint(x: 1, y: 0))
        case 2: return (CGPoint(x: rect.minX + t * rect.width, y: rect.maxY), CGPoint(x: 0, y: 1))
        default: return (CGPoint(x: rect.minX, y: rect.minY + t * rect.height), CGPoint(x: -1, y: 0))
        }
    }

    private static func rotate(_ v: CGPoint, by angle: Double) -> CGPoint {
        let c = CGFloat(cos(angle)), s = CGFloat(sin(angle))
        return CGPoint(x: v.x * c - v.y * s, y: v.x * s + v.y * c)
    }

    /// SplitMix64 over the inputs, mapped to 0..<1.
    static func noise(_ values: Int...) -> CGFloat {
        var x: UInt64 = 0x9E37_79B9_7F4A_7C15
        for value in values {
            x ^= UInt64(bitPattern: Int64(value))
            x = x &+ 0x9E37_79B9_7F4A_7C15
            x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
            x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
            x ^= x >> 31
        }
        return CGFloat(Double(x >> 11) / Double(UInt64(1) << 53))
    }
}
