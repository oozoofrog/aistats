import Foundation
import CydeckCore

enum MetricID: String, CaseIterable, Codable {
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
        case .thermal: return L10n.text("warning.thermal")
        case .memory(let pressure): return pressure == "critical" ? L10n.text("strain.criticalMemory") : L10n.text("strain.memoryWarning")
        case .disk: return L10n.text("warning.disk")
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
        /// The CPU leader while the CPU slot is `.critical`, or the memory leader while the memory slot is.
        let isCulprit: Bool
        let logicalCores: Int
        let accessibilityLabel: String

        /// `rank` is the row's CPU leadership (0 = the CPU leader) and `memoryRank` its memory leadership, with the
        /// same leaders TRACE uses (`ProcessTreeRows.leaders`), so both views name the same culprit.
        init(_ process: ProcessUsage, rank: Int? = nil, memoryRank: Int? = nil, logicalCores: Int = 0,
             memoryTotal: UInt64 = 0, strain: SystemStrain = SystemStrain(nil)) {
            id = process.pid
            pid = process.pid
            startToken = process.startToken
            name = process.name
            cpu = String(format: "%.1f%%", process.cpuPercent)
            memory = Format.bytes(process.memoryBytes)
            self.logicalCores = logicalCores
            cpuFraction = ProcessHeat.cpuFraction(process.cpuPercent, logicalCores: logicalCores)
            memFraction = ProcessHeat.memFraction(process.memoryBytes, total: memoryTotal)
            fault = ProcessHeat.fault(cpuPercent: process.cpuPercent, memoryBytes: process.memoryBytes, strain: strain,
                                      cpuRank: rank, memoryRank: memoryRank)
            isCulprit = ProcessHeat.isCulprit(fault)
            let state = isCulprit ? L10n.text("scan.culprit") : fault == .none ? nil : "\(fault.label)"
            accessibilityLabel = [name, "PID \(pid)", "CPU \(cpu)", L10n.text("scan.memory", memory), state].compactMap { $0 }.joined(separator: ", ")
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
        processRows = Self.processRows(screen, logicalCores: cores, memoryTotal: memoryTotal, strain: strain)
        guard let s = screen.sample else { return }
        warnings = PanelWarning.active(in: s)
        metrics = Self.readings(s)
    }

    /// Unified culprit rule: SCAN marks the CPU *and* memory leaders exactly as TRACE does. With a process tree the
    /// leaders are the tree's top own-CPU / own-memory nodes (`ProcessTreeRows.leaders`); without one, the top
    /// rows of this list by CPU and by memory.
    static func processRows(_ screen: ScreenSnapshot, logicalCores: Int, memoryTotal: UInt64,
                            strain: SystemStrain) -> [ProcessRow] {
        let list = screen.topProcesses
        let fallbackMemory = list.indices.max { (list[$0].memoryBytes, list[$1].pid) < (list[$1].memoryBytes, list[$0].pid) }
        let leaders = screen.tree.map(ProcessTreeRows.leaders)
        return list.enumerated().map { i, process in
            let cpu: Int?, memory: Int?
            if let leaders {
                cpu = leaders.cpu == process.pid ? 0 : nil
                memory = leaders.memory == process.pid ? 0 : nil
            } else {
                cpu = i
                memory = fallbackMemory == i ? 0 : nil
            }
            return ProcessRow(process, rank: cpu, memoryRank: memory, logicalCores: logicalCores,
                              memoryTotal: memoryTotal, strain: strain)
        }
    }

    static func readings(_ s: Snapshot) -> [MetricID: MetricDisplay] {
        var metrics: [MetricID: MetricDisplay] = [:]
        let pressure = s.isAvailable("memoryPressure") ? s.memory.pressure : nil
        let memoryWarning = pressure == "warning" || pressure == "critical"

        let cpu = s.isAvailable("cpu")
        let memory = s.isAvailable("memory")
        let network = s.isAvailable("network")
        let failed = L10n.text("metric.failed")
        metrics[.cpu] = MetricDisplay(reading: cpu ? Format.percent(s.cpu.usagePercent) : failed,
                                      detail: String(format: L10n.text("cpu.load"), s.cpu.loadAverage1m),
                                      fraction: cpu ? s.cpu.usagePercent / 100 : nil, available: cpu)
        if let gpu = s.gpu, s.isAvailable("gpu") {
            let stats = [
                gpu.rendererPercent.map { L10n.text("gpu.render", Format.percent($0)) },
                gpu.tilerPercent.map { L10n.text("gpu.tiler", Format.percent($0)) },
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
        case "warning": pressureNote = L10n.text("memory.warning")
        case "critical": pressureNote = L10n.text("memory.critical")
        case nil: pressureNote = L10n.text("memory.unavailable")
        default: pressureNote = ""
        }
        let total = Format.bytes(s.memory.totalBytes)
        metrics[.memory] = MetricDisplay(reading: memory ? Format.percent(s.memory.usedPercent) : failed,
                                         detail: (memory ? "\(Format.bytes(s.memory.usedBytes)) / \(total)" : L10n.text("metric.total", total)) + pressureNote,
                                         fraction: memory ? s.memory.usedPercent / 100 : nil,
                                         available: memory, warning: memory && memoryWarning)
        if let d = s.disk, d.totalBytes > 0, s.isAvailable("disk") {
            let lowSpace = d.availableBytes < PanelWarning.lowDiskFloor
            metrics[.disk] = MetricDisplay(reading: L10n.text("disk.free", Format.bytes(d.availableBytes)),
                                           detail: L10n.text("metric.total", Format.bytes(d.totalBytes)),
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
                                              detail: b.isCharging ? L10n.text("battery.charging") : (b.powerSource == "AC Power" ? L10n.text("battery.connected") : L10n.text("battery.discharging")),
                                              fraction: Double(b.percent) / 100)
        }
        return metrics
    }

    var powerSlotDisplay: MetricDisplay {
        if let battery = metrics[.battery] { return battery }
        guard let s = screen.sample else { return MetricDisplay(reading: L10n.text("metric.loading"), available: false) }
        return Self.desktopPower(s)
    }

    static func desktopPower(_ s: Snapshot) -> MetricDisplay {
        let watts = s.sensors?.systemWatts
        return MetricDisplay(reading: watts.map { String(format: "%.0fW", $0) } ?? L10n.text("power.ac"),
                             detail: thermalLabel(s) + L10n.text("power.uptime", Format.duration(s.uptimeSeconds)),
                             fraction: watts.map { min(1, max(0, $0 / 100)) },
                             warning: ["serious", "critical"].contains(s.thermalState),
                             compactReading: watts == nil ? "AC" : nil)
    }

    private static func thermalLabel(_ s: Snapshot) -> String {
        let thermal = ["nominal": L10n.text("fault.normal"), "fair": L10n.text("fault.warn"), "serious": L10n.text("thermal.high"), "critical": L10n.text("thermal.critical")]
        return L10n.text("thermal.state", thermal[s.thermalState] ?? L10n.text("thermal.unknown"))
    }

    func inspectorLines(_ id: MetricID) -> [String] {
        guard let s = screen.sample else { return [] }
        let h = s.sensors
        func core(_ label: String, _ percent: Double?, _ count: Int?) -> String? {
            percent.map { L10n.text("cpu.cores", label, Format.percent($0)) + (count.map { " (\($0)C)" } ?? "") }
        }
        func temperature(_ value: Double?) -> String? { value.map { String(format: L10n.text("metric.temp"), $0) } }
        func power(_ value: Double?, _ label: String = L10n.text("sensor.power")) -> String? {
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
                row(L10n.text("memory.wired", Format.bytes(s.memory.wiredBytes)), L10n.text("memory.compressed", Format.bytes(s.memory.compressedBytes)))
            }
            row(s.isAvailable("swap") ? L10n.text("memory.swap", Format.bytes(s.memory.swapUsedBytes)) : nil, power(h?.dramWatts, L10n.text("memory.power")))
        case .disk:
            if s.isAvailable("disk") {
                row(s.disk?.readBytesPerSecond.map { L10n.text("disk.read") + Format.rate($0) },
                    s.disk?.writeBytesPerSecond.map { L10n.text("disk.write") + Format.rate($0) })
            }
            row(temperature(h?.ssdTempCelsius))
        case .network:
            row(h?.activeExternalPorts.map { L10n.text("network.ports", $0) })
        case .battery:
            let rpmFormat = FloatingPointFormatStyle<Double>.number.locale(L10n.locale)
                .precision(.fractionLength(0))
            let speeds = h?.fans.map { $0.rpm.formatted(rpmFormat) } ?? []
            row(h?.systemWatts.map { String(format: L10n.text("power.system"), $0) },
                speeds.isEmpty ? nil : L10n.text("power.fan") + speeds.joined(separator: " / ") + " RPM")
            if s.battery != nil { row(Self.thermalLabel(s)) }
        }
        return lines
    }

    func fault(_ id: MetricID) -> ComponentFault { strain.fault(id) }

    /// Every active hardware warning and fault, most severe first: the strain causes (thermal throttling,
    /// memory pressure, low disk, saturated CPU / GPU / network), plus any `PanelWarning` whose slot has no
    /// cause of its own (reported as `.warning`). Drives the `Z0 SYS` rail dot, its spoken label, the rail's
    /// fault auto-select and the inspector cause line, so all four always agree.
    var hardwareAlerts: [SystemStrain.Cause] {
        var alerts = strain.causes
        for warning in warnings where !alerts.contains(where: { $0.metric == warning.metric }) {
            alerts.append(SystemStrain.Cause(metric: warning.metric, fault: .warning, text: warning.text))
        }
        return alerts.enumerated().sorted {
            $0.element.fault != $1.element.fault ? $0.element.fault > $1.element.fault : $0.offset < $1.offset
        }.map(\.element)
    }

    /// Active hardware alerts of one slot (the inspector cause line), most severe first.
    func alerts(for id: MetricID) -> [SystemStrain.Cause] { hardwareAlerts.filter { $0.metric == id } }

    /// The slot the `Z0 SYS` rail selects while alerts are active: the most severe one (critical before
    /// warning, then sampling order). `nil` when the machine is healthy.
    var mostSevereAlertSlot: MetricID? { hardwareAlerts.first?.metric }

    /// Worst active hardware alert severity (`.none` when healthy).
    var alertSeverity: ComponentFault { hardwareAlerts.first?.fault ?? .none }

    /// Semantic load of the bezel rim and the `Z0 SYS` rail readout.
    var deckLoad: DeckLoad { DeckLoad(strain, alerts: alertSeverity) }

    func display(_ id: MetricID) -> MetricDisplay? {
        id == .battery ? powerSlotDisplay : metrics[id]
    }

    var bootLabels: Set<String> {
        var labels: Set<String> = ["CYDECK", "// SYSTEM", "// AGENTS"]
        if screen.sample != nil { labels.formUnion(["CPU", "GPU", "MEM", "DISK", "NET", metrics[.battery] == nil ? "PWR" : "BATTERY"]) }
        if !screen.topProcesses.isEmpty || screen.tree != nil || screen.orphans != nil { labels.insert("// PROCESSES") }
        if (screen.orphans?.matched ?? 0) > 0 { labels.insert("// ORPHANS") }
        if !screen.otherClients.isEmpty { labels.insert("// CLIENTS") }
        if !screen.recentCalls.isEmpty { labels.insert("// CALLS") }
        return labels
    }
}
