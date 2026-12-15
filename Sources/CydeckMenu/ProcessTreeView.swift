import CydeckCore
import Foundation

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
    private func sessionID(_ s: ProcessTree.Session) -> String { Self.sessionFilter(s, in: tree) }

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

    /// The top own-value node for one sort metric (the `L1` culprit jump target). Nil without a positive reading.
    static func leader(_ tree: ProcessTree, metric: OriginMetric) -> Int32? {
        switch metric {
        case .cpu: return leaders(tree).cpu
        case .memory: return leaders(tree).memory
        case .disk:
            var best: (pid: Int32, value: Double)?
            for node in tree.nodes.values {
                guard let value = node.own.diskBytesPerSecond, value > 0 else { continue }
                if value > (best?.value ?? 0) || (value == best?.value && node.pid < best!.pid) { best = (node.pid, value) }
            }
            return best?.pid
        }
    }

    /// TRACE filter key of one agent session (`session/…`).
    static func sessionFilter(_ session: ProcessTree.Session, in tree: ProcessTree) -> String {
        "session/" + (tree.nodes[session.serverPid]?.identity ?? String(session.serverPid))
    }

    /// Sessions in the tree that belong to an agent target, busiest (total CPU) first.
    static func sessions(of target: AgentTarget, in tree: ProcessTree) -> [ProcessTree.Session] {
        tree.sessions.filter { AppModel.target(client: $0.name) == target }
            .sorted { (tree.total([$0.agentPid]).cpuPercent ?? 0) > (tree.total([$1.agentPid]).cpuPercent ?? 0) }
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

    /// Agent target owning this process (through its session name), for the `L2` jump. Nil when unattributed.
    var agentTarget: AgentTarget? {
        guard let owner = node.owner, let session = tree.sessions.first(where: { $0.agentPid == owner }) else { return nil }
        return AppModel.target(client: session.name)
    }

    var uptime: String {
        L10n.text("tree.started", elapsedText(tree.observedAt.timeIntervalSince(node.started)), Self.since.string(from: node.started))
    }
}
