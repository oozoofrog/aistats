import CydeckCore
import Foundation

/// A sample of the existing CPU top three, never a retained process tree or a termination target.
struct HistoryScan: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let name: String
        let pid: Int32
        let cpu: Double
        let agent: String?
    }

    let at: Date
    let rows: [Entry]

    init(at: Date, rows: [Entry]) {
        self.at = at
        self.rows = Array(rows.prefix(3))
    }

    init(tree: ProcessTree, top: [ProcessUsage]) {
        at = tree.observedAt
        rows = top.prefix(3).map { row in
            var agent: String?
            if let token = row.startToken, let node = tree.nodes[row.pid], node.startToken == token,
               let owner = node.owner {
                agent = tree.nodes[owner]?.name
            }
            return Entry(name: row.name, pid: row.pid, cpu: row.cpuPercent, agent: agent)
        }
    }
}

enum PanelAppearance: String, Codable, CaseIterable, Sendable {
    case cydeck, his

    var usesAltUpdates: Bool { self == .cydeck }

    static func stored(in defaults: UserDefaults) -> Self {
        Self(rawValue: defaults.string(forKey: "panelAppearance") ?? "") ?? .cydeck
    }

    var title: String { self == .his ? "Deus Ex" : "CYDECK" }
}

enum HistoryAction: Sendable {
    case span(HistoryWindow.Span), pin(Int), step(Int), live, page(Int)
}

/// Bucket both event streams once against the hardware clock. A pinned window owns
/// these samples, so moving its cursor cannot silently read a newer process scan.
struct HistoryActivity: Equatable, Sendable {
    struct Interval: Equatable, Sendable {
        var scans: [HistoryScan] = []
        var calls: [ActivityStore.Call] = []
        var peakIndex: Int? {
            scans.indices.max { (scans[$0].rows.first?.cpu ?? 0) < (scans[$1].rows.first?.cpu ?? 0) }
        }
        var peak: HistoryScan? { peakIndex.map { scans[$0] } }
    }

    let bins: [Interval]

    init(window: HistoryWindow, scans: [HistoryScan], calls: [ActivityStore.Call]) {
        var bins = Array(repeating: Interval(), count: window.bins.count)
        let first = window.bins[0].start
        func index(_ date: Date) -> Int? {
            guard date >= first, date <= window.through else { return nil }
            let i = Int(date.timeIntervalSince(first) / window.span.step)
            return bins.indices.contains(i) ? i : nil
        }
        for scan in scans where !scan.rows.isEmpty {
            if let i = index(scan.at) { bins[i].scans.append(scan) }
        }
        for call in calls {
            if let i = index(call.date) { bins[i].calls.append(call) }
        }
        for i in bins.indices {
            bins[i].scans.sort { $0.at < $1.at }
            bins[i].calls.sort { $0.date < $1.date }
        }
        self.bins = bins
    }
}

struct HistoryInspection: Equatable, Sendable {
    let window: HistoryWindow
    let index: Int
    let activity: HistoryActivity
    var scans: [HistoryScan] { activity.bins[index].scans }
    var calls: [ActivityStore.Call] { activity.bins[index].calls }

    init(window: HistoryWindow, index: Int, activity: HistoryActivity) {
        self.window = window
        self.index = index
        self.activity = activity
    }

    init(window: HistoryWindow, index: Int, scans: [HistoryScan], calls: [ActivityStore.Call]) {
        self.init(window: window, index: index, activity: HistoryActivity(window: window, scans: scans, calls: calls))
    }
}

struct HistoryDisplay: Equatable, Sendable {
    let window: HistoryWindow
    let pinned: Int?
    var activity: HistoryActivity?
    var page: Int?

    static let callsPerPage = 4
    var index: Int { pinned ?? (window.bins.count - 1) }
    var bin: HistoryWindow.Column { window.bins[index] }
    var selectionEnd: Date { min(bin.end, window.through) }
    var events: HistoryActivity.Interval { activity?.bins[index] ?? .init() }
    var scans: [HistoryScan] { events.scans }
    var calls: [ActivityStore.Call] { events.calls }
    var peakScan: HistoryScan? { events.peak }
    var criticalIndex: Int? { window.bins.lastIndex { $0.critical > 0 } }

    func page(closestTo date: Date, in section: PanelStratum) -> Int? {
        let stamps = section == .processes ? scans.map(\.at) : calls.map(\.date)
        guard let i = stamps.indices.min(by: {
            abs(stamps[$0].timeIntervalSince(date)) < abs(stamps[$1].timeIntervalSince(date))
        }) else { return nil }
        return section == .processes ? i : i / Self.callsPerPage
    }

    func pageCount(_ section: PanelStratum) -> Int {
        section == .processes ? scans.count : (calls.count + Self.callsPerPage - 1) / Self.callsPerPage
    }

    func pageIndex(_ section: PanelStratum) -> Int {
        let initial = section == .processes ? events.peakIndex ?? 0 : 0
        return max(0, min(page ?? initial, pageCount(section) - 1))
    }
}
