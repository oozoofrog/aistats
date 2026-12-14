import StatsCore
import SwiftUI

struct TreeItem: Identifiable, Sendable {
    var id: String
    var title: String
    var pids: [Int32]
    var prefix: String
    var parent: String?
    var expandable: Bool
    var section = false
    var link = false
}

/// Shared visible hierarchy and spoken descriptions for both renderers.
struct ProcessTreeRows: Sendable {
    let tree: ProcessTree
    let metric: OriginMetric
    let scale: ProcessScale
    let filter: String
    let expanded: Set<String>

    static let devRoots = ["xcode", "sourcekit", "swbbuild", "launchd_sim", "python", "node"]

    static func isDevRoot(_ name: String) -> Bool {
        let name = name.lowercased()
        return devRoots.contains { name.hasPrefix($0) }
    }

    private func id(_ pid: Int32) -> String { tree.nodes[pid]?.identity ?? String(pid) }
    private func sessionID(_ s: ProcessTree.Session) -> String { "session/" + id(s.serverPid) }

    var items: [TreeItem] {
        var result: [TreeItem] = []
        let agents = tree.agents
        func branch(_ pids: [Int32], parent: String, prefix: String, depth: Int, grouped: Bool, isRoot: Bool = false) {
            guard depth <= 65 else { return }
            let groups = grouped ? tree.leafGroups(pids, by: metric) : tree.ordered(pids, by: metric).map { [$0] }
            for (i, group) in groups.enumerated() {
                let pid = group[0]
                let many = group.count > 1
                let stub = !isRoot && (agents.contains(pid) || tree.hosts[pid] != nil)
                let key = many ? parent + "/group/" + (tree.nodes[pid]?.name ?? "") : (stub ? parent + "/link/" : "") + id(pid)
                let children = tree.children[pid] ?? []
                let last = i + 1 == groups.count
                result.append(TreeItem(id: key, title: tree.label(group, cli: false),
                                       pids: group, prefix: prefix + (last ? "└─" : "├─"), parent: parent,
                                       expandable: !stub && (many || !children.isEmpty), link: stub))
                if !stub && expanded.contains(key) {
                    branch(many ? group : children, parent: key, prefix: prefix + (last ? "  " : "│ "),
                           depth: depth + 1, grouped: !many)
                }
            }
        }
        func section(_ key: String, _ title: String, _ pids: [Int32], parent: String? = nil, hasOther: Bool = false) {
            result.append(TreeItem(id: key, title: title, pids: [], prefix: "", parent: parent, expandable: hasOther || !pids.isEmpty, section: true))
            if expanded.contains(key) { branch(pids, parent: key, prefix: "", depth: 0, grouped: false, isRoot: true) }
        }
        if filter == "all" || filter.hasPrefix("session/") {
            let active = filter == "all" ? Array(agents) : tree.sessions.filter { sessionID($0) == filter }.map(\.agentPid)
            section("agents", L10n.text("tree.agents"), active)
        }
        if filter == "all" { section("hosts", L10n.text("tree.hosts"), Array(tree.hosts.keys)) }
        if filter == "all" || filter == "unknown" {
            let dev = tree.unknown.filter { Self.isDevRoot(tree.nodes[$0]?.name ?? "") }
            section("unknown", L10n.text("tree.unknown"), dev, hasOther: dev.count < tree.unknown.count)
            let known = Set(dev)
            let other = tree.unknown.filter { !known.contains($0) }
            if expanded.contains("unknown") && !other.isEmpty { section("other", L10n.text("tree.other", other.count), other, parent: "unknown") }
        }
        return result
    }

    /// The keys to expand and the row to select so `pid` is visible. Nil when the pid is not a tree node.
    static func reveal(_ pid: Int32, in tree: ProcessTree, metric: OriginMetric) -> (expand: [String], select: String)? {
        guard tree.nodes[pid] != nil else { return nil }
        func id(_ p: Int32) -> String { tree.nodes[p]?.identity ?? String(p) }
        let agents = tree.agents
        let unknown = Set(tree.unknown)
        var chain: [Int32] = [pid]
        var current = pid
        while !agents.contains(current), tree.hosts[current] == nil, !unknown.contains(current) {
            guard chain.count <= 66, let node = tree.nodes[current], let parent = tree.nodes[node.parent],
                  tree.children[parent.pid]?.contains(current) == true, !chain.contains(parent.pid) else { return nil }
            chain.append(parent.pid)
            current = parent.pid
        }
        var expand: [String]
        if agents.contains(current) { expand = ["agents"] }
        else if tree.hosts[current] != nil { expand = ["hosts"] }
        else { expand = isDevRoot(tree.nodes[current]?.name ?? "") ? ["unknown"] : ["unknown", "other"] }
        expand += chain.dropFirst().reversed().map(id)
        if chain.count > 1, let name = tree.nodes[pid]?.name,
           let group = tree.leafGroups(tree.children[chain[1]] ?? [], by: metric).first(where: { $0.contains(pid) }), group.count > 1 {
            expand.append(id(chain[1]) + "/group/" + name)
        }
        return (expand, id(pid))
    }

    /// The top own-CPU and own-memory nodes, the culprit candidates for a `.critical` slot.
    static func leaders(_ tree: ProcessTree) -> (cpu: Int32?, memory: Int32?) {
        var cpu: (pid: Int32, value: Double)?
        var memory: (pid: Int32, value: UInt64)?
        for node in tree.nodes.values {
            if let value = node.own.cpuPercent, value > (cpu?.value ?? 0) || (value == cpu?.value && node.pid < cpu!.pid) {
                cpu = (node.pid, value)
            }
            if let value = node.own.memoryBytes, value > (memory?.value ?? 0) || (value == memory?.value && node.pid < memory!.pid) {
                memory = (node.pid, value)
            }
        }
        return (cpu?.pid, memory?.pid)
    }

    static func fault(_ node: ProcessTree.Node, leaders: (cpu: Int32?, memory: Int32?), strain: SystemStrain) -> ComponentFault {
        ProcessHeat.fault(cpuPercent: node.own.cpuPercent, memoryBytes: node.own.memoryBytes, strain: strain,
                          cpuRank: leaders.cpu == node.pid ? 0 : nil, memoryRank: leaders.memory == node.pid ? 0 : nil)
    }

    var filters: [(value: String, title: String)] {
        var seen: [String: Int] = [:]
        let sessions = tree.sessions.map { s -> (value: String, title: String) in
            let n = (seen[s.name] ?? 0) + 1
            seen[s.name] = n
            return (sessionID(s), "◆ " + s.name + (n > 1 ? " \(n)" : ""))
        }
        return [("all", L10n.text("tree.all"))] + sessions + [("unknown", L10n.text("tree.unassigned", tree.unattributedCount))]
    }

    func help(_ key: String) -> String {
        guard let s = tree.sessions.first(where: { sessionID($0) == key }) else { return "" }
        return L10n.text("tree.session", s.name, s.serverPid, s.agentPid)
    }

    func accessibilityLabel(_ item: TreeItem, leaders: (cpu: Int32?, memory: Int32?)) -> String {
        guard !item.section else { return item.title + (expanded.contains(item.id) ? L10n.text("control.expanded") : L10n.text("control.collapsed")) }
        let node = item.pids.first.flatMap { tree.nodes[$0] }
        var parts = [item.title]
        if item.link { parts.append(L10n.text("tree.jump")) }
        if let node {
            if tree.agents.contains(node.pid) { parts.append(L10n.text("agent.name")) }
            else if tree.sessions.contains(where: { $0.serverPid == node.pid }) { parts.append(L10n.text("tree.server")) }
            if !item.link {
                if item.pids.count == 1 {
                    let fault = ProcessTreeRows.fault(node, leaders: leaders, strain: scale.strain)
                    if fault != .none { parts.append(fault == .critical ? L10n.text("tree.culprit") : fault.label) }
                    parts.append(L10n.text("tree.selfValue", metric.label, node.own.display(metric)))
                }
                parts.append(L10n.text("tree.totalValue", tree.total(item.pids).display(metric, total: true)))
            }
        }
        if item.expandable && !item.link { parts.append(expanded.contains(item.id) ? L10n.text("tree.expanded") : L10n.text("tree.collapsed")) }
        return parts.joined(separator: ", ")
    }
}

/// The origin tree of the TRACE tab. One vertical scroll axis: names truncate in the middle and the
/// trailing reading columns keep fixed widths, so nothing scrolls sideways at 380 or 320 pt.
struct ProcessTreeView: View {
    let tree: ProcessTree
    let metric: OriginMetric
    var scale = ProcessScale()
    var request: TraceRequest?
    /// Below 300 pt of content width the `own` column hides; the inspector still shows it.
    var narrow = false
    @State private var filter = "all"
    @State private var expanded: Set<String> = ["agents", "unknown"]
    @State private var selected: String?
    @FocusState private var focused: Bool
    @AccessibilityFocusState private var accessibleRow: String?
    @Environment(\.panelTheme) private var theme
    @Environment(\.panelCRTActive) private var panelCRTActive
    @Environment(\.fixtureRender) private var fixtureRender

    static let ownWidth: CGFloat = 52
    static let totalWidth: CGFloat = 52
    private var barWidth: CGFloat { narrow ? 28 : 40 }
    /// Tree rows run one point under `.data`, so a deep branch keeps room for its name at 320 pt.
    private static let rowFont = Font(Theme.TypeRole.data.nsFont.withSize(11))
    static func reveal(_ pid: Int32, in tree: ProcessTree, metric: OriginMetric) -> (expand: [String], select: String)? {
        ProcessTreeRows.reveal(pid, in: tree, metric: metric)
    }
    static let leaders = ProcessTreeRows.leaders
    private var projection: ProcessTreeRows {
        ProcessTreeRows(tree: tree, metric: metric, scale: scale, filter: filter, expanded: expanded)
    }

    var body: some View {
        let rows = projection.items
        let selectedItem = rows.first { $0.id == selected }
        let relative = rows.compactMap { $0.pids.isEmpty ? nil : tree.total($0.pids).value(metric) }.max() ?? 1
        let leaders = Self.leaders(tree)
        VStack(alignment: .leading, spacing: S.xs) {
            HStack(alignment: .top, spacing: S.xs) {
                Text(verbatim: "FILTER").font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundStyle(theme.detail)
                    .padding(.top, S.xs)
                KeyChoice(label: L10n.text("tree.filter"), options: projection.filters, selection: Binding(get: { filter }, set: { key in
                    guard key != filter else { return }
                    filter = key; selected = nil; expanded.formUnion(["agents", "unknown"])
                }), arrangement: .wrap, help: projection.help)
                .font(Theme.TypeRole.data.font)
            }
            columnHeader
            ScrollViewReader { reader in
                list(rows, relative: relative, leaders: leaders)
                    .focusable().focusEffectDisabled().focused($focused)
                    .overlay {
                        if focused {
                            Chamfer(cut: S.smallChamfer).strokeBorder(Ink.focus.color, lineWidth: S.focusStroke)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
                        guard !rows.isEmpty else { return .ignored }
                        let i = rows.firstIndex { $0.id == selected } ?? 0
                        let item = rows[i]
                        switch press.key {
                        case .upArrow: selected = rows[max(0, i - 1)].id
                        case .downArrow: selected = rows[min(rows.count - 1, i + 1)].id
                        case .leftArrow:
                            if expanded.remove(item.id) == nil { selected = item.parent ?? item.id }
                        default:
                            if item.link { activate(item) }
                            else if item.expandable && expanded.contains(item.id), i + 1 < rows.count { selected = rows[i + 1].id }
                            else if item.expandable { expanded.insert(item.id) }
                        }
                        return .handled
                    }
                    .onChange(of: focused) { _, focus in
                        if focus && selected == nil { selected = rows.first?.id }
                    }
                    .onChange(of: rows.map(\.id)) { _, ids in
                        if let selected, !ids.contains(selected) { self.selected = ids.first }
                    }
                    .onChange(of: selected) { _, key in if let key { reader.scrollTo(key); accessibleRow = key } }
                    .onChange(of: filter) { _, _ in if let first = rows.first { reader.scrollTo(first.id, anchor: .top) } }
                    .onChange(of: request, initial: true) { _, request in reveal(request, reader: reader) }
            }
            if let item = selectedItem, item.pids.count == 1, let pid = item.pids.first, let node = tree.nodes[pid] {
                NodeInspector(tree: tree, node: node, fault: ProcessTreeRows.fault(node, leaders: leaders, strain: scale.strain), scale: scale)
            }
        }
    }

    @ViewBuilder
    private func list(_ rows: [TreeItem], relative: Double, leaders: (cpu: Int32?, memory: Int32?)) -> some View {
        if panelCRTActive || fixtureRender {
            // The CRT panel scrolls the entire tree outside the shader. Only static
            // fixtures need to match the native list's 240-point viewport.
            VStack(alignment: .leading, spacing: 1) {
                ForEach(rows) { row($0, relative: relative, leaders: leaders).id($0.id) }
            }
            .frame(maxWidth: .infinity, maxHeight: fixtureRender ? 240 : nil, alignment: .topLeading)
            .clipped()
        } else {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { row($0, relative: relative, leaders: leaders).id($0.id) }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 108, maxHeight: 240, alignment: .topLeading)
        }
    }

    private var columnHeader: some View {
        HStack(spacing: S.xs) {
            Text(L10n.text("tree.scale", metric.label)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: S.xxs)
            if !narrow { Text(L10n.text("tree.own")).frame(width: Self.ownWidth, alignment: .trailing) }
            Text(L10n.text("tree.total")).frame(width: Self.totalWidth, alignment: .trailing)
            Color.clear.frame(width: barWidth, height: 1)
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(theme.detail)
        .padding(.horizontal, S.xs)
        .accessibilityHidden(true)
    }

    private func reveal(_ request: TraceRequest?, reader: ScrollViewProxy) {
        guard let request, let path = Self.reveal(request.pid, in: tree, metric: metric) else { return }
        if let token = request.startToken, let nodeToken = tree.nodes[request.pid]?.startToken, token != nodeToken { return }
        filter = "all"
        expanded.formUnion(path.expand)
        selected = path.select
        reader.scrollTo(path.select, anchor: .center)
    }

    private func activate(_ item: TreeItem) {
        focused = true
        if item.link, let pid = item.pids.first {
            filter = "all"
            expanded.insert(tree.agents.contains(pid) ? "agents" : "hosts")
            selected = tree.nodes[pid]?.identity
        } else { selected = item.id }
    }

    private func toggle(_ item: TreeItem) {
        activate(item)
        if expanded.contains(item.id) { expanded.remove(item.id) } else { expanded.insert(item.id) }
    }

    @ViewBuilder
    private func chevron(_ item: TreeItem) -> some View {
        if item.expandable && !item.link {
            Image(systemName: expanded.contains(item.id) ? "chevron.down" : "chevron.right")
                .font(.system(size: 8, weight: .bold))
                .frame(width: 10)
                .contentShape(Rectangle())
                .onTapGesture { toggle(item) }
        } else {
            Color.clear.frame(width: 10, height: 1)
        }
    }

    @ViewBuilder
    private func row(_ item: TreeItem, relative: Double, leaders: (cpu: Int32?, memory: Int32?)) -> some View {
        let isSelected = selected == item.id
        let content = Group {
            if item.section { sectionRow(item) } else { processRow(item, relative: relative, leaders: leaders) }
        }
        content
            .padding(.vertical, 2).padding(.horizontal, S.xs)
            .background {
                if isSelected {
                    ZStack(alignment: .leading) {
                        Chamfer(cut: S.xs).fill(Ink.cyan.color.opacity(0.18))
                        Rectangle().fill(Ink.cyan.color).frame(width: 2)
                    }
                    .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { activate(item) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(projection.accessibilityLabel(item, leaders: leaders))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { activate(item) }
            .accessibilityActions {
                if item.expandable && !item.link {
                    Button(expanded.contains(item.id) ? L10n.text("tree.collapse") : L10n.text("tree.expand")) { toggle(item) }
                }
            }
            .accessibilityFocused($accessibleRow, equals: item.id)
    }

    private func sectionRow(_ item: TreeItem) -> some View {
        HStack(spacing: S.xs) {
            chevron(item)
            Text(item.title).font(.system(size: 11, weight: .bold)).lineLimit(1)
                .foregroundStyle(item.parent == nil ? Ink.cyan.color : theme.detail)
            Spacer(minLength: 0)
        }
        .padding(.top, item.parent == nil ? S.xxs : 0)
    }

    private func processRow(_ item: TreeItem, relative: Double, leaders: (cpu: Int32?, memory: Int32?)) -> some View {
        let node = item.pids.first.flatMap { tree.nodes[$0] }
        let sum = tree.total(item.pids)
        let agent = node.map { tree.agents.contains($0.pid) } ?? false
        let server = tree.sessions.contains { $0.serverPid == node?.pid }
        let fault = item.link || item.pids.count != 1 ? .none : node.map { ProcessTreeRows.fault($0, leaders: leaders, strain: scale.strain) } ?? .none
        let color: Color = agent ? Ink.green.color : server ? theme.detail : fault == .none ? Ink.text.color : ProcessHeat.ink(fault).color
        return HStack(spacing: S.xxs + 1) {
            Text(item.prefix).foregroundStyle(theme.detail).fixedSize()
            chevron(item)
            role(agent: agent, server: server, link: item.link)
            Text(item.title).lineLimit(1).truncationMode(.middle).foregroundStyle(color)
                .layoutPriority(-1)
            FaultTag(fault: fault)
            Spacer(minLength: S.xxs)
            if node != nil && !item.link {
                if !narrow {
                    Text(item.pids.count > 1 ? "—" : node!.own.display(metric))
                        .foregroundStyle(theme.detail)
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .frame(width: Self.ownWidth, alignment: .trailing)
                }
                Text(sum.display(metric, total: true)).bold()
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .frame(width: Self.totalWidth, alignment: .trailing)
                HeatBar(fraction: sum.value(metric).map { min(1, $0 / max(1, relative)) },
                        ink: ProcessHeat.ink(fault, calm: .cyan), slots: narrow ? 6 : 8)
                    .frame(width: barWidth, height: 5)
            }
        }
        .font(Self.rowFont)
        .monospacedDigit()
    }

    @ViewBuilder
    private func role(agent: Bool, server: Bool, link: Bool) -> some View {
        if link {
            Text(verbatim: "↗").foregroundStyle(Ink.cyan.color)
        } else if agent {
            Text(verbatim: "◆").foregroundStyle(Ink.green.color)
        } else if server {
            Text(verbatim: "▣").foregroundStyle(theme.detail)
        }
    }
}

struct ProcessOrigin {
    let tree: ProcessTree
    let node: ProcessTree.Node

    private static let since: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    var origin: String {
        if let owner = node.owner {
            if owner == node.pid { return L10n.text("tree.agentSelf") }
            let name = tree.sessions.first { $0.agentPid == owner }?.name ?? tree.nodes[owner]?.name ?? L10n.text("agent.name")
            return "\(name) (PID \(owner))"
        }
        return originReasonText(node.reason)
    }

    var uptime: String {
        L10n.text("tree.started", elapsedText(tree.observedAt.timeIntervalSince(node.started)), Self.since.string(from: node.started))
    }
}

/// The Kiroshi card for the selected tree node: route, uptime, origin and three heat rows.
private struct NodeInspector: View {
    let tree: ProcessTree
    let node: ProcessTree.Node
    let fault: ComponentFault
    let scale: ProcessScale
    @Environment(\.panelTheme) private var theme

    private static let diskScale = 100.0 * 1_048_576

    var body: some View {
        let route = tree.breadcrumb(node.pid).replacingOccurrences(of: " › ", with: " ▸ ")
        VStack(alignment: .leading, spacing: S.xs) {
            HStack(spacing: S.xs) {
                if tree.agents.contains(node.pid) { Text(verbatim: "◆").foregroundStyle(Ink.green.color) }
                Text(node.name).font(Theme.TypeRole.heading.font).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: S.xs)
                Text(verbatim: "PID \(node.pid)").foregroundStyle(theme.detail).monospacedDigit().fixedSize()
                FaultTag(fault: fault, text: ProcessHeat.tagText(fault))
            }
            field("ROUTE") {
                Text(route).foregroundStyle(Ink.cyan.color)
                    .lineLimit(3).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .help(route)
            }
            field("UP") {
                Text(ProcessOrigin(tree: tree, node: node).uptime)
                    .monospacedDigit().lineLimit(1)
            }
            field("ORIGIN") { Text(ProcessOrigin(tree: tree, node: node).origin).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
            ForEach(OriginMetric.allCases, id: \.self) { metric(row: $0) }
        }
        .font(Theme.TypeRole.data.font)
        .padding(S.md)
        .background {
            CardSurface(cut: S.smallChamfer, outline: fault == .none ? .cyan : ProcessHeat.ink(fault),
                        opacity: fault == .none ? FX.neutralOutline : 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("tree.selected"))
    }

    private func field(_ label: String, @ViewBuilder _ value: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: S.sm) {
            Text(verbatim: label).font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundStyle(theme.detail)
                .frame(width: 44, alignment: .leading)
            value()
            Spacer(minLength: 0)
        }
    }

    private func metric(row metric: OriginMetric) -> some View {
        let total = tree.total([node.pid])
        let fraction: Double?
        switch metric {
        case .cpu: fraction = total.cpuPercent.flatMap { ProcessHeat.cpuFraction($0, logicalCores: scale.logicalCores) }
        case .memory: fraction = total.memoryBytes.flatMap { ProcessHeat.memFraction($0, total: scale.memoryTotal) }
        case .disk: fraction = total.diskBytesPerSecond.map { min(1, $0 / Self.diskScale) }
        }
        let calm: Ink = metric == .cpu ? .yellow : metric == .memory ? .cyan : .green
        let help: String
        switch metric {
        case .cpu: help = L10n.text("tree.cpuScale", scale.logicalCores)
        case .memory: help = L10n.text("tree.memorySource")
        case .disk: help = L10n.text("tree.diskScale")
        }
        return HStack(spacing: S.sm) {
            Text(verbatim: metric.tag).font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundStyle(theme.detail)
                .frame(width: 44, alignment: .leading)
            Text("\(node.own.display(metric)) / \(total.display(metric, total: true))")
                .monospacedDigit().lineLimit(1).fixedSize()
            HeatBar(fraction: fraction, ink: fault == .critical ? .danger : calm, slots: 12)
                .frame(minWidth: 24, maxWidth: .infinity)
                .frame(height: 5)
        }
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("tree.values", metric.label, node.own.display(metric), total.display(metric, total: true)))
    }
}
