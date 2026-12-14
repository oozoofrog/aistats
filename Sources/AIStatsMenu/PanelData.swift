import Foundation
import StatsCore

enum MetricID: String, CaseIterable {
    case cpu, gpu, memory, disk, network, battery
}

struct MetricDisplay: Equatable {
    var reading: String
    var detail = ""
    var fraction: Double?
    var available = true
    var warning = false
    var compactReading: String?
}

enum PanelWarning: Equatable {
    static let lowDiskFloor: UInt64 = 10 * 1024 * 1024 * 1024
    case thermal, memory(String), disk

    static func active(in sample: Snapshot?) -> [Self] {
        guard let s = sample else { return [] }
        var warnings: [Self] = []
        if s.thermalState == "serious" || s.thermalState == "critical" { warnings.append(.thermal) }
        if s.isAvailable("memoryPressure"), s.memory.pressure == "warning" || s.memory.pressure == "critical" {
            warnings.append(.memory(s.memory.pressure))
        }
        if let disk = s.disk, s.isAvailable("disk"), disk.totalBytes > 0, disk.availableBytes < lowDiskFloor {
            warnings.append(.disk)
        }
        return warnings
    }

    var text: String {
        switch self {
        case .thermal: return "발열로 성능이 제한되고 있습니다"
        case .memory(let pressure): return pressure == "critical" ? "메모리 압박 심각" : "메모리 압박 경고"
        case .disk: return "디스크 여유 10 GiB 미만"
        }
    }

    var symbol: String {
        switch self {
        case .thermal: return "thermometer.high"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        }
    }
}

struct PanelData {
    struct AgentRow: Equatable {
        let registration: AppModel.AgentRow
        let sessions: Int
    }

    struct ProcessRow: Equatable, Identifiable {
        let id: Int32
        let pid: Int32
        /// Nil when the sampler had no start time; the row then cannot be matched to a tree node.
        let startToken: String?
        let name: String
        let cpu: String
        let memory: String
        /// Share of the whole machine, the CPU slot's scale. Nil when the core count is unknown.
        let cpuFraction: Double?
        let memFraction: Double?
        let fault: ComponentFault
        /// The top CPU row while the CPU slot is `.critical`.
        let isCulprit: Bool
        let logicalCores: Int
        let accessibilityLabel: String

        /// `rank` is the row's position in the CPU-ordered Top Processes list.
        init(_ process: ProcessUsage, rank: Int? = nil, logicalCores: Int = 0, memoryTotal: UInt64 = 0,
             strain: SystemStrain = SystemStrain(nil)) {
            id = process.pid
            pid = process.pid
            startToken = process.startToken
            name = process.name
            cpu = String(format: "%.1f%%", process.cpuPercent)
            memory = Format.bytes(process.memoryBytes)
            self.logicalCores = logicalCores
            cpuFraction = ProcessHeat.cpuFraction(process.cpuPercent, logicalCores: logicalCores)
            memFraction = ProcessHeat.memFraction(process.memoryBytes, total: memoryTotal)
            // Top Processes is ranked by CPU only, so only the CPU culprit can be named here.
            fault = ProcessHeat.fault(cpuPercent: process.cpuPercent, memoryBytes: process.memoryBytes, strain: strain, cpuRank: rank)
            isCulprit = ProcessHeat.isCulprit(fault)
            let state = isCulprit ? "CPU 과부하 원인" : fault == .none ? nil : "\(fault.label)"
            accessibilityLabel = [name, "PID \(pid)", "CPU \(cpu)", "메모리 \(memory)", state].compactMap { $0 }.joined(separator: ", ")
        }

        /// The CPU reading's tag, with the same words as `ProcessHeat.tagText`.
        var faultText: String? { ProcessHeat.tagText(fault) }
    }

    let screen: ScreenSnapshot
    let agentRows: [AgentTarget: AgentRow]
    let processRows: [ProcessRow]
    /// Gauge score and per-component faults, from the same sample as `metrics`.
    let strain: SystemStrain
    var warnings: [PanelWarning] = []
    var metrics: [MetricID: MetricDisplay] = [:]

    init(_ screen: ScreenSnapshot) {
        self.screen = screen
        agentRows = Dictionary(uniqueKeysWithValues: AgentTarget.allCases.map { target in
            (target, AgentRow(registration: screen.registrations[target] ?? .init(), sessions: screen.sessionCount(target)))
        })
        let strain = SystemStrain(screen.sample)
        self.strain = strain
        let cores = screen.sample?.cpu.logicalCores ?? 0
        let memoryTotal = screen.sample?.memory.totalBytes ?? screen.hardware.memoryBytes
        processRows = screen.topProcesses.enumerated().map { i, process in
            ProcessRow(process, rank: i, logicalCores: cores, memoryTotal: memoryTotal, strain: strain)
        }
        guard let s = screen.sample else { return }
        warnings = PanelWarning.active(in: s)
        metrics = Self.readings(s)
    }

    static func readings(_ s: Snapshot) -> [MetricID: MetricDisplay] {
        var metrics: [MetricID: MetricDisplay] = [:]
        let pressure = s.isAvailable("memoryPressure") ? s.memory.pressure : nil
        let memoryWarning = pressure == "warning" || pressure == "critical"

        let cpu = s.isAvailable("cpu")
        let memory = s.isAvailable("memory")
        let network = s.isAvailable("network")
        let failed = "측정 실패"
        metrics[.cpu] = MetricDisplay(reading: cpu ? Format.percent(s.cpu.usagePercent) : failed,
                                      detail: String(format: "부하 %.2f", s.cpu.loadAverage1m),
                                      fraction: cpu ? s.cpu.usagePercent / 100 : nil, available: cpu)
        if let gpu = s.gpu, s.isAvailable("gpu") {
            let stats = [
                gpu.rendererPercent.map { "렌더 \(Format.percent($0))" },
                gpu.tilerPercent.map { "타일러 \(Format.percent($0))" },
                gpu.memoryInUseBytes.map(Format.bytes)
            ].compactMap { $0 }
            metrics[.gpu] = MetricDisplay(reading: Format.percent(gpu.usagePercent),
                                          detail: stats.isEmpty ? gpu.name ?? "" : stats.joined(separator: " · "),
                                          fraction: gpu.usagePercent / 100)
        } else {
            metrics[.gpu] = MetricDisplay(reading: failed, detail: s.gpu?.name ?? "", available: false)
        }
        let pressureNote: String
        switch pressure {
        case "warning": pressureNote = " · 압박 경고"
        case "critical": pressureNote = " · 압박 심각"
        case nil: pressureNote = " · 압박 측정 실패"
        default: pressureNote = ""
        }
        let total = Format.bytes(s.memory.totalBytes)
        metrics[.memory] = MetricDisplay(reading: memory ? Format.percent(s.memory.usedPercent) : failed,
                                         detail: (memory ? "\(Format.bytes(s.memory.usedBytes)) / \(total)" : "전체 \(total)") + pressureNote,
                                         fraction: memory ? s.memory.usedPercent / 100 : nil,
                                         available: memory, warning: memory && memoryWarning)
        if let d = s.disk, d.totalBytes > 0, s.isAvailable("disk") {
            let lowSpace = d.availableBytes < PanelWarning.lowDiskFloor
            metrics[.disk] = MetricDisplay(reading: "\(Format.bytes(d.availableBytes)) 남음",
                                           detail: "전체 \(Format.bytes(d.totalBytes))",
                                           fraction: Double(d.totalBytes - min(d.totalBytes, d.availableBytes)) / Double(d.totalBytes),
                                           warning: lowSpace, compactReading: Format.bytes(d.availableBytes))
        } else {
            metrics[.disk] = MetricDisplay(reading: failed, available: false)
        }
        metrics[.network] = MetricDisplay(reading: network ? "↓ \(Format.rate(s.network.receivedBytesPerSecond))\n↑ \(Format.rate(s.network.sentBytesPerSecond))" : failed,
                                          available: network)
        if network {
            let rate = Format.rate(s.network.receivedBytesPerSecond)
            metrics[.network]?.compactReading = "↓ " + rate.replacingOccurrences(of: " ", with: "")
        }
        if let b = s.battery {
            metrics[.battery] = MetricDisplay(reading: "\(b.percent)%",
                                              detail: b.isCharging ? "충전 중" : (b.powerSource == "AC Power" ? "전원 연결됨" : "배터리 사용"),
                                              fraction: Double(b.percent) / 100)
        }
        return metrics
    }

    var powerSlotDisplay: MetricDisplay {
        if let battery = metrics[.battery] { return battery }
        guard let s = screen.sample else { return MetricDisplay(reading: "측정 중…", available: false) }
        return Self.desktopPower(s)
    }

    static func desktopPower(_ s: Snapshot) -> MetricDisplay {
        let watts = s.sensors?.systemWatts
        return MetricDisplay(reading: watts.map { String(format: "%.0fW", $0) } ?? "AC 전원",
                             detail: thermalLabel(s) + " · 가동 \(Format.duration(s.uptimeSeconds))",
                             fraction: watts.map { min(1, max(0, $0 / 100)) },
                             warning: ["serious", "critical"].contains(s.thermalState),
                             compactReading: watts == nil ? "AC" : nil)
    }

    private static func thermalLabel(_ s: Snapshot) -> String {
        let thermal = ["nominal": "정상", "fair": "주의", "serious": "높음", "critical": "위험"]
        return "열 상태 \(thermal[s.thermalState] ?? "미상")"
    }

    func inspectorLines(_ id: MetricID) -> [String] {
        guard let s = screen.sample else { return [] }
        let h = s.sensors
        func core(_ label: String, _ percent: Double?, _ count: Int?) -> String? {
            percent.map { "\(label)-코어 \(Format.percent($0))" + (count.map { " (\($0)C)" } ?? "") }
        }
        func temperature(_ value: Double?) -> String? { value.map { String(format: "온도 %.1f°C", $0) } }
        func power(_ value: Double?, _ label: String = "전력") -> String? {
            value.map { label + String(format: $0 > 0 && $0 < 0.1 ? " %.2fW" : " %.1fW", $0) }
        }
        var lines: [String] = []
        func row(_ items: String?...) {
            let line = items.compactMap { $0 }.joined(separator: " · ")
            if !line.isEmpty { lines.append(line) }
        }
        switch id {
        case .cpu:
            if s.isAvailable("cpu") {
                row(core("P", s.cpu.pCorePercent, s.cpu.pCoreCount), core("E", s.cpu.eCorePercent, s.cpu.eCoreCount))
            }
            row(temperature(h?.cpuTempCelsius), power(h?.cpuWatts))
        case .gpu:
            row(temperature(h?.gpuTempCelsius), power(h?.gpuWatts), power(h?.aneWatts, "ANE"))
        case .memory:
            if s.isAvailable("memory") {
                row("고정 \(Format.bytes(s.memory.wiredBytes))", "압축 \(Format.bytes(s.memory.compressedBytes))")
            }
            row(s.isAvailable("swap") ? "스왑 \(Format.bytes(s.memory.swapUsedBytes))" : nil, power(h?.dramWatts, "DRAM 전력"))
        case .disk:
            if s.isAvailable("disk") {
                row(s.disk?.readBytesPerSecond.map { "읽기 " + Format.rate($0) },
                    s.disk?.writeBytesPerSecond.map { "쓰기 " + Format.rate($0) })
            }
            row(temperature(h?.ssdTempCelsius))
        case .network:
            row(h?.activeExternalPorts.map { "활성 포트/연결 \($0)" })
        case .battery:
            let rpmFormat = FloatingPointFormatStyle<Double>.number.locale(Locale(identifier: "ko_KR"))
                .precision(.fractionLength(0))
            let speeds = h?.fans.map { $0.rpm.formatted(rpmFormat) } ?? []
            row(h?.systemWatts.map { String(format: "시스템 전력 %.1f W", $0) },
                speeds.isEmpty ? nil : "팬 " + speeds.joined(separator: " / ") + " RPM")
            if s.battery != nil { row(Self.thermalLabel(s)) }
        }
        return lines
    }

    func fault(_ id: MetricID) -> ComponentFault { strain.fault(id) }

    func display(_ id: MetricID) -> MetricDisplay? {
        id == .battery ? powerSlotDisplay : metrics[id]
    }

    var bootLabels: Set<String> {
        var labels: Set<String> = ["AISTATS", "// SYSTEM", "// AGENTS"]
        if screen.sample != nil { labels.formUnion(["CPU", "GPU", "MEM", "DISK", "NET", metrics[.battery] == nil ? "PWR" : "BATTERY"]) }
        if !screen.topProcesses.isEmpty || screen.tree != nil || screen.orphans != nil { labels.insert("// PROCESSES") }
        if (screen.orphans?.matched ?? 0) > 0 { labels.insert("// ORPHANS") }
        if !screen.otherClients.isEmpty { labels.insert("// CLIENTS") }
        if !screen.recentCalls.isEmpty { labels.insert("// CALLS") }
        return labels
    }
}
