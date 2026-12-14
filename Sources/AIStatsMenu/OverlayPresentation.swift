import Foundation
import StatsCore

/// Small value projection shared by both canvases. No agent, history or process rows.
struct CutawayReadings: Equatable {
    let components: [MetricID: MetricDisplay]
    let faults: [MetricID: ComponentFault]
    let hasBattery: Bool
    let pCorePercent: Double?
    let eCorePercent: Double?
    let swapActive: Bool
    let aneActive: Bool
    let fanFraction: Double?
    let fanRPM: Int?
    let bladeStep: Int
    let thermalState: String?
    let systemWatts: Double?
    let topTempCelsius: Double?
    let diskThroughputActive: Bool
    let activePorts: Int

    init(_ screen: ScreenSnapshot, strain: SystemStrain, options: DisplayOptions,
         metrics: [MetricID: MetricDisplay]? = nil) {
        let sample = screen.sample
        let sensors = sample?.sensors
        var readings = metrics ?? sample.map(PanelData.readings) ?? [:]
        hasBattery = sample?.battery != nil
        if let sample, !hasBattery { readings[.battery] = PanelData.desktopPower(sample) }
        if let net = sample?.network, readings[.network]?.available == true {
            let rate = max(net.receivedBytesPerSecond, net.sentBytesPerSecond)
            readings[.network]?.fraction = min(1, max(0, rate / SystemStrain.saturatedNetworkBytesPerSecond))
        }
        components = readings
        faults = strain.faults
        pCorePercent = readings[.cpu]?.available == true ? sample?.cpu.pCorePercent : nil
        eCorePercent = readings[.cpu]?.available == true ? sample?.cpu.eCorePercent : nil
        swapActive = sample?.isAvailable("swap") == true && (sample?.memory.swapUsedBytes ?? 0) > 0
        aneActive = (sensors?.aneWatts ?? 0) >= 0.05
        let fan = sensors?.fans.first
        fanRPM = fan.flatMap { Int(exactly: $0.rpm.rounded()) }
        if let fan, let limit = fan.maxRPM, limit > 0 {
            fanFraction = min(1, max(0, fan.rpm / limit))
        } else {
            fanFraction = nil
        }
        bladeStep = options.reduceMotion || (fanRPM ?? 0) <= 0 ? 0 : Int(screen.revision % 6)
        thermalState = sample?.thermalState
        systemWatts = sensors?.systemWatts
        topTempCelsius = [sensors?.cpuTempCelsius, sensors?.gpuTempCelsius].compactMap { $0 }.max()
        let disk = sample?.isAvailable("disk") == true ? sample?.disk : nil
        diskThroughputActive = (disk?.readBytesPerSecond ?? 0) + (disk?.writeBytesPerSecond ?? 0) >= 1_000_000
        activePorts = sensors?.activeExternalPorts ?? (sample?.network.interfaces.count ?? 0)
    }
}

struct OverlayPresentation: Equatable {
    // Swiftal builds its scene on a separate queue, outside the caller's task-local scope.
    let lockTitle = L10n.text("hud.lock")
    let style: OverlayStyle
    let formFactor: MacFormFactor
    let cutaway: CutawayReadings
    var pCorePercent: Double? { cutaway.pCorePercent }
    var eCorePercent: Double? { cutaway.eCorePercent }
    var swapActive: Bool { cutaway.swapActive }
    var aneActive: Bool { cutaway.aneActive }
    var fanFraction: Double? { cutaway.fanFraction }
    var fanRPM: Int? { cutaway.fanRPM }
    var systemWatts: Double? { cutaway.systemWatts }
    var topTempCelsius: Double? { cutaway.topTempCelsius }
    var diskThroughputActive: Bool { cutaway.diskThroughputActive }
    var activePorts: Int { cutaway.activePorts }

    let telemetry: String

    private static func formatTelemetry(systemWatts: Double?, topTempCelsius: Double?, fanRPM: Int?,
                                        pCorePercent: Double?, eCorePercent: Double?) -> String {
        var items = [systemWatts.map { String(format: "%.0fW", $0) },
                     topTempCelsius.map { String(format: "%.0f°C", $0) },
                     fanRPM.map { $0 < 1000 ? "\($0) RPM" : String(format: "%.1fk RPM", Double($0) / 1000) }]
            .compactMap { $0 }
        if systemWatts == nil && fanRPM == nil {
            let cores = [pCorePercent.map { String(format: "P%.0f", $0) },
                         eCorePercent.map { String(format: "E%.0f", $0) }].compactMap { $0 }
            if !cores.isEmpty { items.append(cores.joined(separator: " ")) }
        }
        return items.joined(separator: " · ")
    }

    let strain: SystemStrain
    let cells: [StatusMetricCell]
    let showUpload: Bool
    let agentCount: Int
    let agentActive: Bool
    let sparkPhase: Double?
    var worstFault: ComponentFault { strain.faults.values.max() ?? .none }
    var showsAgentBadge: Bool { agentCount > 0 || agentActive }

    init(screen: ScreenSnapshot, agentActiveRecently: Bool, options: DisplayOptions) {
        let strain = SystemStrain(screen.sample)
        self.strain = strain
        style = screen.overlayOptions.style
        formFactor = screen.hardware.formFactor
        cutaway = CutawayReadings(screen, strain: strain, options: options)
        telemetry = Self.formatTelemetry(systemWatts: cutaway.systemWatts, topTempCelsius: cutaway.topTempCelsius,
                                         fanRPM: cutaway.fanRPM, pCorePercent: cutaway.pCorePercent,
                                         eCorePercent: cutaway.eCorePercent)
        agentCount = screen.agents.count
        agentActive = agentActiveRecently
        let selected = screen.menuBarOptions.normalized().metrics
        let metrics = selected.isEmpty ? MenuBarOptions().metrics : selected
        if let sample = screen.sample {
            let alerts = MenuBarMetric.allCases.filter { metric in
                !metrics.contains(metric) && strain.faults.keys.contains { $0.rawValue == metric.rawValue }
            }
            let visible = metrics + alerts
            cells = visible.map { StatusMetricCell($0, sample: sample, strain: strain) }
            // Show the busier direction, even within one heat-bar band.
            showUpload = visible.contains(.network)
                && sample.network.sentBytesPerSecond > sample.network.receivedBytesPerSecond
        } else {
            showUpload = false
            cells = []
        }
        if strain.faults.isEmpty && strain.tier != .cyberpsychosis {
            sparkPhase = nil
        } else if options.reduceMotion {
            sparkPhase = SparkGeometry.restingPhase
        } else {
            let step = screen.revision % UInt64(SparkGeometry.steps)
            sparkPhase = (Double(step) + 0.5) / Double(SparkGeometry.steps)
        }
    }

    var cellWidth: CGFloat { 64 - 6 * CGFloat(max(0, cells.count - 3)) }
    var badgeWidth: CGFloat { showsAgentBadge ? 44 + CGFloat(max(0, String(agentCount).count - 1)) * 9 : 0 }

    func estimatedSize(unlocked: Bool) -> CGSize {
        if style == .xray {
            // Reserve 118 points for the chassis, gauge and outer insets.
            let metrics = max(148, CGFloat(cells.count) * (cells.count == 5 ? 42 : 47))
            let footer = 148 + max(0, badgeWidth - 18) + (unlocked ? 34 : 0)
            return CGSize(width: 118 + max(metrics, footer), height: 88)
        }
        let readings = cells.isEmpty ? 128 : CGFloat(cells.count) * cellWidth
        return CGSize(width: 56 + readings + badgeWidth + (unlocked ? 66 : 0), height: 48)
    }
}

extension OverlayPresentation {
    var tint: RGB {
        switch worstFault {
        case .none: Ink.ground.rgb
        case .warning: Ink.ground.rgb.toward(Ink.amber.rgb, by: 0.15)
        case .critical: Ink.ground.rgb.toward(RGB(hex: 0xEB1743), by: 0.23)
        }
    }
}
