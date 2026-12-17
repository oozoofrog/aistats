import Foundation
import CydeckCore
import Swiftal

func clockLabel(_ date: Date) -> String {
    date.formatted(.verbatim("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
                            locale: L10n.locale, timeZone: .current, calendar: .current))
}

func percent(_ value: Double?) -> String {
    value.map { String(format: "%.1f%%", $0) } ?? "—"
}

func deltaLabel(_ bytes: Int64?) -> String {
    guard let bytes else { return "—" }
    return (bytes > 0 ? "+" : bytes < 0 ? "−" : "") + Format.bytes(bytes.magnitude)
}

enum Track {
    case cpu, gpu, memory, pressure, incoming, outgoing, space, battery, power

    static func tracks(_ metric: MetricID, battery: Bool) -> [Self] {
        switch metric {
        case .gpu: [.gpu, .cpu, .memory, .pressure]
        case .memory: [.memory, .cpu, .gpu, .pressure]
        case .network: [.incoming, .outgoing, .cpu, .pressure]
        case .disk: [.space, .incoming, .cpu, .pressure]
        case .battery: [battery ? .battery : .power, .cpu, .gpu, .pressure]
        default: [.cpu, .gpu, .memory, .pressure]
        }
    }

    var tag: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: "MEM"
        case .pressure: L10n.text("history.pressure")
        case .incoming: "NET ↓"
        case .outgoing: "NET ↑"
        case .space: "Δ DISK"
        case .battery: "BAT"
        case .power: "PWR"
        }
    }

    func reading(_ c: HistoryWindow.Column) -> HistoryWindow.Reading? {
        switch self {
        case .cpu: c.cpu
        case .gpu: c.gpu
        case .memory: c.memory
        case .incoming: c.received
        case .outgoing: c.sent
        case .battery: c.battery
        default: nil
        }
    }

    func label(_ c: HistoryWindow.Column) -> String {
        switch self {
        case .pressure:
            return c.pressure.map { L10n.text("memory.state." + $0.rawValue) } ?? "—"
        case .space: return deltaLabel(c.freeChange)
        case .incoming, .outgoing: return reading(c)?.peak.map(Format.rate) ?? "—"
        default: return percent(reading(c)?.peak)
        }
    }
}

/// The three HIS pages share the same clock and draw their own measured signal.
struct HistoryPlot {
    let display: HistoryDisplay
    let tracks: [Track]
    let contrast: Bool
    let rateMax: Double
    let changeMax: Double
    let section: PanelStratum
    let activityValues: [Double?]
    let activityMax: Double
    var isActivity: Bool { section == .agents || section == .processes }
    var signal: String { isActivity ? (section == .agents ? "MCP" : "CPU ↑") : primary.tag }

    init(_ display: HistoryDisplay, metric: MetricID, battery: Bool, contrast: Bool, section: PanelStratum) {
        self.section = section
        let values: [Double?] = display.activity?.bins.map { bin in
            if section == .processes { return bin.peak?.rows.first?.cpu }
            return bin.calls.isEmpty ? nil : Double(bin.calls.count)
        } ?? []
        activityValues = values
        activityMax = max(section == .processes ? 100 : 1, values.compactMap { $0 }.max() ?? 0)
        self.display = display
        self.contrast = contrast
        tracks = Track.tracks(metric, battery: battery)
        rateMax = max(1, display.window.bins.map { max($0.received.peak ?? 0, $0.sent.peak ?? 0) }.max() ?? 0)
        changeMax = max(1, display.window.bins.map { abs(Double($0.freeChange ?? 0)) }.max() ?? 0)
    }

    var primary: Track { tracks[0] }
    var peakIndex: Int? {
        func score(_ column: HistoryWindow.Column) -> Double? {
            if primary == .space { return column.freeChange.map { abs(Double($0)) } }
            return primary.reading(column)?.peak
        }
        let bins = display.window.bins
        return bins.indices.filter { score(bins[$0]) != nil }.max { (score(bins[$0]) ?? 0) < (score(bins[$1]) ?? 0) }
    }

    var interval: String { clockLabel(display.bin.start) + " – " + clockLabel(display.selectionEnd) }
    var value: String {
        if section == .agents { return interval + ", " + L10n.text("history.calls", display.calls.count) }
        if section == .processes {
            return interval + ", " + (display.peakScan?.rows.first.map { $0.name + " " + percent($0.cpu) }
                ?? L10n.text("history.noProcesses"))
        }
        return ([interval] + tracks.map { $0.tag + " " + $0.label(display.bin) }
            + [L10n.text("history.samples", display.bin.count)]).joined(separator: ", ")
    }
}
