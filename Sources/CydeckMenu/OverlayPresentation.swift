import Foundation
import QuartzCore
import CydeckCore
import Swiftal

/// Small value projection shared by both canvases. No agent, history or process rows.
struct CutawayReadings: Equatable {
    struct FanReading: Equatable, Sendable {
        let rpm: Int
        let fraction: Double
    }

    let components: [MetricID: MetricDisplay]
    let faults: [MetricID: ComponentFault]
    let hasBattery: Bool
    let pCorePercent: Double?
    let eCorePercent: Double?
    let swapActive: Bool
    let aneActive: Bool
    let fanFraction: Double?
    let fanRPM: Int?
    let fans: [FanReading]
    let bladeStep: Int
    let thermalState: String?
    let systemWatts: Double?
    let topTempCelsius: Double?
    let cpuTempCelsius: Double?
    let gpuTempCelsius: Double?
    let ssdTempCelsius: Double?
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
        let fanList = sensors?.fans ?? []
        let fan = fanList.first
        fanRPM = fan.flatMap { Int(exactly: $0.rpm.rounded()) }
        if let fan, let limit = fan.maxRPM, limit > 0 {
            fanFraction = min(1, max(0, fan.rpm / limit))
        } else {
            fanFraction = nil
        }
        fans = fanList.map { entry in
            let rpm = max(0, Int(entry.rpm.rounded()))
            let fraction: Double
            if rpm <= 0 {
                fraction = 0
            } else if let limit = entry.maxRPM, limit > 0 {
                fraction = min(1, max(0, entry.rpm / limit))
            } else {
                fraction = min(1, max(0, entry.rpm / 5000))
            }
            return FanReading(rpm: rpm, fraction: fraction)
        }
        bladeStep = options.reduceMotion || (fanRPM ?? 0) <= 0 ? 0 : Int(screen.revision % 6)
        thermalState = sample?.thermalState
        systemWatts = sensors?.systemWatts
        cpuTempCelsius = sensors?.cpuTempCelsius
        gpuTempCelsius = sensors?.gpuTempCelsius
        ssdTempCelsius = sensors?.ssdTempCelsius
        topTempCelsius = [sensors?.cpuTempCelsius, sensors?.gpuTempCelsius].compactMap { $0 }.max()
        let disk = sample?.isAvailable("disk") == true ? sample?.disk : nil
        diskThroughputActive = (disk?.readBytesPerSecond ?? 0) + (disk?.writeBytesPerSecond ?? 0) >= 1_000_000
        activePorts = sensors?.activeExternalPorts ?? (sample?.network.interfaces.count ?? 0)
    }

    func fanReading(at index: Int) -> FanReading? {
        if index >= 0 && index < fans.count { return fans[index] }
        return fans.first
    }

    /// RPM-only fan rotation speed in full revolutions per second.
    /// Returns 0 when stopped (`rpm <= 0`). Capped at 0.68 turns/s so 19-blade fans stay strictly
    /// below the 30 FPS Nyquist limit (30 / 38 ≈ 0.789 turns/s) with no wagon-wheel reversal.
    static func fanTurnsPerSecond(rpm: Int, fraction: Double) -> Double {
        guard rpm > 0 else { return 0 }
        return 0.12 + min(1, max(0, fraction)) * 0.56
    }

    func fanRate(at index: Int) -> Double {
        guard let reading = fanReading(at: index), reading.rpm > 0 else { return 0 }
        return Self.fanTurnsPerSecond(rpm: reading.rpm, fraction: reading.fraction)
    }

    var hasSpinningFan: Bool {
        fans.contains { $0.rpm > 0 }
    }

    /// Continuous thermal intensity in `[0, 1]` from measured Celsius temperature and macOS thermalState.
    /// Cool <= 45°C (0.0), Warm 45..72°C (0.0..0.55), Hot 72..95°C (0.55..1.0).
    static func heatFraction(celsius: Double?, thermalState: String? = nil) -> Double {
        let measured: Double
        if let celsius, celsius.isFinite {
            if celsius <= 45 {
                measured = 0
            } else if celsius <= 72 {
                measured = ((celsius - 45) / 27) * 0.55
            } else {
                measured = 0.55 + min(1, (celsius - 72) / 23) * 0.45
            }
        } else {
            measured = 0
        }
        let stateFloor: Double
        switch thermalState {
        case "critical": stateFloor = 0.95
        case "serious": stateFloor = 0.68
        case "fair": stateFloor = 0.38
        default: stateFloor = 0
        }
        return min(1, max(measured, stateFloor))
    }

    var thermalHeat: Double {
        Self.heatFraction(celsius: topTempCelsius, thermalState: thermalState)
    }

    func componentHeat(_ id: MetricID) -> Double {
        switch id {
        case .cpu: return Self.heatFraction(celsius: cpuTempCelsius, thermalState: thermalState)
        case .gpu: return Self.heatFraction(celsius: gpuTempCelsius, thermalState: thermalState)
        case .disk: return Self.heatFraction(celsius: ssdTempCelsius)
        default: return 0
        }
    }

    static func thermalColor(for heat: Double) -> RGB {
        let clamped = min(1, max(0, heat))
        if clamped <= 0.55 {
            return Ink.cyan.rgb.toward(Ink.amber.rgb, by: clamped / 0.55)
        }
        return Ink.amber.rgb.toward(Ink.danger.rgb, by: (clamped - 0.55) / 0.45)
    }
}

/// Maintains phase-continuous `GPURotor` state for every fan slot in a Mac chassis.
struct FanRotorBank: Equatable, Sendable {
    private(set) var rotors: [GPURotor] = []

    var isSpinning: Bool { rotors.contains { $0.isSpinning } }

    mutating func update(fanCount: Int, readings: CutawayReadings, allowMotion: Bool,
                         at now: Double = GPUMotionClock.now()) {
        guard fanCount > 0 else {
            rotors.removeAll()
            return
        }
        if rotors.count < fanCount {
            rotors.append(contentsOf: repeatElement(GPURotor(), count: fanCount - rotors.count))
        } else if rotors.count > fanCount {
            rotors.removeLast(rotors.count - fanCount)
        }
        for i in 0..<fanCount {
            let rate = allowMotion ? readings.fanRate(at: i) : 0
            rotors[i] = rate > 0 ? rotors[i].rebased(rate: rate, at: now) : rotors[i].frozen(at: now)
        }
    }

    mutating func freeze(at now: Double = GPUMotionClock.now()) {
        for i in rotors.indices {
            rotors[i] = rotors[i].frozen(at: now)
        }
    }
}

struct OverlayPresentation: Equatable {
    // Swiftal builds its scene on a separate queue, outside the caller's task-local scope.
    let lockTitle = L10n.text("hud.lock")
    let openPanelTitle = L10n.text("hud.openPanel")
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

enum OverlayPanelPlacement {
    static func windowOrigin(for panelSize: CGSize, anchoredNear hudFrame: CGRect,
                             visibleFrame: CGRect) -> CGPoint {
        let gap: CGFloat = 10
        let maxX = visibleFrame.maxX - panelSize.width
        let maxY = visibleFrame.maxY - panelSize.height
        var x = hudFrame.midX - panelSize.width / 2
        var y = hudFrame.maxY - panelSize.height
        if hudFrame.maxX + gap <= maxX {
            x = hudFrame.maxX + gap
        } else if hudFrame.minX - gap - panelSize.width >= visibleFrame.minX {
            x = hudFrame.minX - gap - panelSize.width
        } else if hudFrame.minY - gap - panelSize.height >= visibleFrame.minY {
            y = hudFrame.minY - gap - panelSize.height
        } else if hudFrame.maxY + gap <= maxY {
            y = hudFrame.maxY + gap
        } else {
            x = visibleFrame.midX - panelSize.width / 2
            y = visibleFrame.midY - panelSize.height / 2
        }
        return CGPoint(x: max(visibleFrame.minX, min(x, maxX)),
                       y: max(visibleFrame.minY, min(y, maxY)))
    }

    /// Places the main panel directly over the HUD anchored to the same screen corner,
    /// so expanding from the HUD keeps the pointer inside the panel and stays within `visibleFrame`.
    static func morphFrame(for panelSize: CGSize, over hudFrame: CGRect,
                           corner: OverlayCorner, visibleFrame: CGRect) -> CGRect {
        let size = CGSize(width: min(panelSize.width, visibleFrame.width),
                          height: min(panelSize.height, visibleFrame.height))
        let rawX: CGFloat
        let rawY: CGFloat
        switch corner {
        case .bottomRight:
            rawX = hudFrame.maxX - size.width
            rawY = hudFrame.minY
        case .topRight:
            rawX = hudFrame.maxX - size.width
            rawY = hudFrame.maxY - size.height
        case .bottomLeft:
            rawX = hudFrame.minX
            rawY = hudFrame.minY
        case .topLeft:
            rawX = hudFrame.minX
            rawY = hudFrame.maxY - size.height
        }
        let maxX = visibleFrame.maxX - size.width
        let maxY = visibleFrame.maxY - size.height
        let x = max(visibleFrame.minX, min(rawX, maxX))
        let y = max(visibleFrame.minY, min(rawY, maxY))
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// Layer transform mapping a view's full `target` bounds onto `source` (both in screen coordinates),
    /// independent of the layer's `anchorPoint`, enabling zero-relayout GPU morphing.
    static func morphTransform(from source: CGRect, to target: CGRect,
                               anchorPoint: CGPoint = .zero) -> CATransform3D {
        guard target.width > 0, target.height > 0, source.width > 0, source.height > 0 else {
            return CATransform3DIdentity
        }
        let sx = source.width / target.width
        let sy = source.height / target.height
        let localX = source.minX - target.minX
        let localY = source.minY - target.minY
        let ax = anchorPoint.x * target.width
        let ay = anchorPoint.y * target.height
        let tx = localX - ax * (1 - sx)
        let ty = localY - ay * (1 - sy)
        var transform = CATransform3DMakeTranslation(tx, ty, 0)
        transform = CATransform3DScale(transform, sx, sy, 1)
        return transform
    }

    /// Places a bezelless menu-bar panel centered directly under the status item button,
    /// clamped inside `visibleFrame` with a small margin.
    static func menuBarOrigin(for panelSize: CGSize, under buttonFrame: CGRect,
                              visibleFrame: CGRect) -> CGPoint {
        let gap: CGFloat = 6
        let margin: CGFloat = 6
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - panelSize.width - margin)
        let rawX = buttonFrame.isEmpty ? visibleFrame.midX - panelSize.width / 2 : buttonFrame.midX - panelSize.width / 2
        let x = max(minX, min(rawX, maxX))

        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - panelSize.height)
        let rawY = buttonFrame.isEmpty ? maxY : buttonFrame.minY - gap - panelSize.height
        let y = max(minY, min(rawY, maxY))
        return CGPoint(x: x, y: y)
    }
}
