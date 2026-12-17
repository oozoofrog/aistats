import AppKit
import CydeckCore
import Swiftal

/// Retain across telemetry updates. A pinned panel has no defaults or notification side effects.
final class SwiftalProcessController: @unchecked Sendable {
    let state: Signal<SwiftalProcessPanelState>
    private let defaults: UserDefaults?
    private let changed: @Sendable (SwiftalProcessPanelState) -> Void
    /// Host observer for tab slide and TRACE reveal transitions. Set once on the main actor before attach.
    var onChange: (@Sendable (SwiftalProcessPanelState) -> Void)?
    @MainActor private weak var host: SwiftalHostView?

    init(_ initial: SwiftalProcessPanelState = .init(), defaults: UserDefaults? = nil,
         changed: @escaping @Sendable (SwiftalProcessPanelState) -> Void = { _ in }) {
        var value = initial
        if let defaults {
            value.tab = ProcessTab(rawValue: defaults.string(forKey: "processTab") ?? "") ?? .scan
            value.metric = OriginMetric(rawValue: defaults.string(forKey: "originMetric") ?? "") ?? .cpu
            value.alerts = defaults.bool(forKey: "originAlerts")
            value.closedPanel = defaults.bool(forKey: Lineage.closedPanelKey)
            for metric in OriginMetric.allCases {
                ThresholdStepper.normalize(metric, defaults: defaults)
                value.thresholds[metric] = (defaults.object(forKey: ThresholdStepper.key(metric)) as? NSNumber)?.doubleValue
            }
        }
        state = Signal(value)
        self.defaults = defaults
        self.changed = changed
    }

    func update(focus: String? = nil, _ edit: (inout SwiftalProcessPanelState) -> Void) {
        let old = state.peek()
        var next = old
        edit(&next)
        if next != old {
            if let defaults {
                if old.tab != next.tab { defaults.set(next.tab.rawValue, forKey: "processTab") }
                if old.metric != next.metric { defaults.set(next.metric.rawValue, forKey: "originMetric") }
                if old.alerts != next.alerts { defaults.set(next.alerts, forKey: "originAlerts") }
                if old.closedPanel != next.closedPanel { defaults.set(next.closedPanel, forKey: Lineage.closedPanelKey) }
                if old.thresholds != next.thresholds { defaults.set(next.threshold, forKey: ThresholdStepper.key(next.metric)) }
            }
            state.value = next
            changed(next)
            onChange?(next)
        }
        if let focus {
            Task { @MainActor [weak self] in
                guard let host = self?.host else { return }
                await host.engine.waitUntilIdle()
                host.setFocus(id: focus)
            }
        }
    }

    func adjust(_ steps: Int) {
        update(focus: "process.threshold") {
            $0.thresholds[$0.metric] = ThresholdStepper.stepped($0.threshold, $0.metric, by: steps)
        }
    }

    func toggleAlerts() {
        guard !state.peek().requesting else { return }
        update {
            $0.alertMessage = nil
            $0.offerSettings = false
            if $0.alerts || defaults == nil { $0.alerts.toggle() }
            else if OriginAlertRule.supportsNotifications { $0.requesting = true }
            else { $0.alertMessage = "alerts.openApp" }
        }
        guard state.peek().requesting else { return }
        Task { @MainActor in
            let allowed = try? await OriginAlertRule.requestPermission()
            update {
                $0.requesting = false
                $0.alerts = allowed == true
                $0.offerSettings = !$0.alerts
                if !$0.alerts { $0.alertMessage = allowed == nil ? "alerts.permission" : "alerts.allow" }
            }
        }
    }

    @MainActor func restoreFocus(after consent: TerminationConsent, in screen: ScreenSnapshot) {
        guard PanelFocus.restored(consent.focus, in: screen) != nil else { return }
        host?.setFocus(id: consent.row.terminationFocusID)
    }

    func activate(_ item: TreeItem, tree: ProcessTree, disclosure: Bool = false) {
        let target = item.link ? item.pids.first.flatMap { tree.nodes[$0]?.identity } ?? item.id : item.id
        update(focus: "process.tree." + target) {
            if item.link, let pid = item.pids.first {
                $0.reveal(pid, token: tree.nodes[pid]?.startToken, in: tree)
            } else {
                $0.selected = item.id
                if disclosure && item.expandable { $0.expanded.formSymmetricDifference([item.id]) }
            }
        }
    }

    /// Swiftal forwards unhandled arrows here. Tree navigation needs four directions,
    /// whereas adjustable controls receive a signed step from the engine.
    @MainActor func attach(to host: SwiftalHostView, tree: @escaping @MainActor () -> ProcessTree?) {
        self.host = host
        host.allowsKeyboardFocus = true
        host.metalView.onAdjust = { [weak host] delta in
            guard let host else { return false }
            let largeStep = host.focusedID == "process.threshold" && NSApp?.currentEvent?.modifierFlags.contains(.shift) == true
            return host.engine.adjustFocus(largeStep ? delta * 10 : delta)
        }
        let fallback = host.onKeyDown
        host.onKeyDown = { [weak self, weak host] event in
            guard let self, let id = host?.focusedID, (id.hasPrefix("process.tree.") || id.hasPrefix("process.disclose.")),
                  (123...126).contains(event.keyCode), let tree = tree() else { return fallback?(event) ?? false }
            let value = state.peek()
            let rows = ProcessTreeRows(tree: tree, metric: value.metric, scale: .init(),
                                       filter: value.filter, expanded: value.expanded).items
            let key = id.dropFirst(id.hasPrefix("process.tree.") ? "process.tree.".count : "process.disclose.".count)
            guard let index = rows.firstIndex(where: { $0.id == key }) else { return false }
            func move(to row: TreeItem) {
                update(focus: "process.tree." + row.id) { $0.selected = row.id }
            }
            let item = rows[index]
            let open = value.expanded.contains(item.id)
            switch event.keyCode {
            case 125: move(to: rows[min(index + 1, rows.count - 1)])
            case 126: move(to: rows[max(index - 1, 0)])
            case 123:
                if open { activate(item, tree: tree, disclosure: true) }
                else if let parent = rows.first(where: { $0.id == item.parent }) { activate(parent, tree: tree) }
            default:
                if open, index + 1 < rows.count, rows[index + 1].parent == item.id { move(to: rows[index + 1]) }
                else { activate(item, tree: tree, disclosure: true) }
            }
            return true
        }
    }
}

struct SwiftalProcessModuleView: SwiftalView {
    let panel: SwiftalPanelState
    let controller: SwiftalProcessController
    let terminate: @Sendable (OrphanReport.Row) -> Void
    /// `L2`: TRACE origin → `Z2 AGT` row of the owning agent.
    var jumpToAgent: (@Sendable (AgentTarget) -> Void)? = nil

    private var screen: ScreenSnapshot { panel.data.screen }
    private var width: Float { panel.contentWidth - 2 * Float(S.cardInset) }
    private var narrow: Bool { width < 300 }
    private var detail: Ink { panel.theme.options.increaseContrast ? .text : .muted }
    private var boundary: Float { Float(panel.theme.boundary) }

    private func color(_ ink: Ink) -> ColorRGBA {
        panel.isHistoryScreen ? HistorySheet.inkColor(ink) : ink.rgba
    }

    // Live memory review shares TRACE and ORPHAN actions, including identity checks and confirmation.
    var memoryReview: AnySwiftalView {
        let value = controller.state.value
        return AnySwiftalView(VStack(alignment: .leading, spacing: 12) {
            if value.tab == .orphan {
                orphanSettings(value).padding(horizontal: Float(S.cardInset), vertical: 0)
                if let report = screen.orphans, OrphanDangerCard.isShown(report, results: screen.terminations) {
                    dangerCard(report)
                }
            } else {
                trace(value).padding(horizontal: Float(S.cardInset), vertical: 0)
            }
        }.padding(horizontal: Float(S.panelInset), vertical: 6))
    }

    /// Whole module (heading, sort, tabs, body and danger card) in one column; used by fixtures and probes.
    var body: some SwiftalView {
        L10n.withLocale(panel.language.rawValue) {
            AnySwiftalView(VStack(alignment: .leading, spacing: Float(S.rowGap)) {
                pinnedBar(controller.state.value)
                scrollingBody(controller.state.value)
            })
        }
    }

    /// `Z1` pinned top bar: heading, `SORT [CPU|MEM|DISK]` and the `SCAN | TRACE | ORPHAN` tabs.
    var pinned: some SwiftalView {
        L10n.withLocale(panel.language.rawValue) { pinnedBar(controller.state.value) }
    }

    /// `Z1` local scroll content: the tab body and the ORPHAN danger card.
    var scrolling: some SwiftalView {
        L10n.withLocale(panel.language.rawValue) { scrollingBody(controller.state.value) }
    }

    // Keep compound view values bounded on Swiftal’s background layout stack.
    private func pinnedBar(_ value: SwiftalProcessPanelState) -> AnySwiftalView {
        AnySwiftalView(VStack(alignment: .leading, spacing: Float(S.rowGap)) {
            HStack(spacing: 4) {
                line(narrow ? "// PROCESSES" : "// PROCESSES  " + L10n.text("section.processes"),
                     panel.contentWidth - 165, .cyan, bold: true)
                    .accessibility(identifier: "process.heading", label: L10n.text("section.processes"), role: .header)
                line("SORT", 32, detail)
                OriginMetric.allCases.map { metric in
                    chip("process.sort." + metric.rawValue, metric.tag, 39, selected: metric == value.metric,
                         label: L10n.text("process.sort") + ", " + metric.label,
                         adjust: { delta in selectMetric(adjacent(value.metric, delta)) }) { selectMetric(metric) }
                }
            }
            ZStack(alignment: .topLeading) {
                tabTrack(value)
                HStack(spacing: 3) {
                    ProcessTab.allCases.map { tab in
                        tabChip(tab, value)
                    }
                }
            }
        }.frame(width: panel.contentWidth, alignment: .leading))
    }

    private func scrollingBody(_ value: SwiftalProcessPanelState) -> AnySwiftalView {
        AnySwiftalView(VStack(alignment: .leading, spacing: Float(S.rowGap)) {
            ChamferCard(cut: 12, fill: Ink.surface.rgba, border: Ink.cyan.rgba, borderWidth: boundary) {
                tabContent(value).padding(Float(S.cardInset))
            }
            if let report = screen.orphans, OrphanDangerCard.isShown(report, results: screen.terminations) {
                revealed(dangerCard(report), progress: panel.transitions.orphanReveal, slide: 10)
            }
        }.frame(width: panel.contentWidth, alignment: .leading))
    }

    // MARK: Transitions

    private var tabWidth: Float { (panel.contentWidth - 6) / 3 }

    /// Track chamfers plus the active yellow chamfer pill. The pill glides between tabs while
    /// `processTabPosition` interpolates, and rests on the selected tab otherwise.
    private func tabTrack(_ value: SwiftalProcessPanelState) -> some SwiftalView {
        let tabs = ProcessTab.allCases
        let selected = Float(tabs.firstIndex(of: value.tab) ?? 0)
        let position = min(Float(tabs.count - 1), max(0, panel.transitions.processTabPosition ?? selected))
        let w = tabWidth
        return Canvas { f, out in
            for index in tabs.indices {
                out.chamferRect(Rect2D(x: f.x + Float(index) * (w + 3), y: f.y, width: w, height: 24),
                                cut: 4, fill: Ink.track.rgba)
            }
            out.chamferRect(Rect2D(x: f.x + position * (w + 3), y: f.y, width: w, height: 24),
                            cut: 4, fill: Ink.yellow.rgba)
        }.frame(width: panel.contentWidth, height: 24)
    }

    private func tabContent(_ value: SwiftalProcessPanelState) -> AnySwiftalView {
        let content: AnySwiftalView
        switch value.tab {
        case .scan: content = scan(value)
        case .trace: content = trace(value)
        case .orphan: content = orphanSettings(value)
        }
        let reveal = SwiftalSharedComponents.clamp01(panel.transitions.processTabReveal)
        // 2.5D elevation: the new tab body rises from `z = -22` (dimmed to 0.55) onto the focal plane while it
        // fades in. The previous body is already gone, so text never ghosts. Reduce Motion never animates the
        // reveal. Settled, the plane would be exactly identity, so the body returns to the flat scroll content:
        // Swiftal 0.8.0 does not clip a `Surface3D` to its enclosing `ScrollView` viewport.
        guard reveal < 1 else { return content }
        let transform = PanelSpatial.processTransform(reveal: reveal, panelHeight: Float(panel.size.height))
        return AnySwiftalView(Surface3D(id: PanelSpatial.processLayer, transform: transform) {
            content
        })
    }

    /// Fade + vertical settle for revealed content. Identity once settled.
    private func revealed(_ view: AnySwiftalView, progress: Float, slide: Float) -> AnySwiftalView {
        let t = SwiftalSharedComponents.clamp01(progress)
        guard t < 1 else { return view }
        return AnySwiftalView(view.padding(EdgeInsets(top: slide * (1 - t))).opacity(t))
    }

    private func adjacent<T: CaseIterable & Equatable>(_ current: T, _ delta: Int) -> T {
        let options = Array(T.allCases)
        let index = options.firstIndex(of: current) ?? 0
        return options[min(options.count - 1, max(0, index + delta))]
    }

    private func selectMetric(_ metric: OriginMetric) {
        controller.update(focus: "process.sort." + metric.rawValue) { $0.metric = metric }
    }

    private func selectTab(_ tab: ProcessTab) {
        controller.update(focus: "process.tab." + tab.rawValue) { $0.tab = tab }
    }

    private func tabChip(_ tab: ProcessTab, _ value: SwiftalProcessPanelState) -> some SwiftalView {
        let title = narrow && tab == .trace ? L10n.text("process.traceShort") : tab.title
        let count = tab == .orphan ? screen.orphans?.matched ?? 0 : 0
        let label = count > 0 ? L10n.text("alerts.count", tab.title, count) : tab.title
        let index = Float(ProcessTab.allCases.firstIndex(of: tab) ?? 0)
        let pill = panel.transitions.processTabPosition
        // Dark label only while the sliding pill covers most of this chip.
        let covered = pill.map { abs($0 - index) < 0.5 } ?? (value.tab == tab)
        return chip("process.tab." + tab.rawValue, title, tabWidth, selected: value.tab == tab,
                    label: L10n.text("process.view") + ", " + label, ink: .yellow, count: count,
                    backdrop: false, covered: covered,
                    adjust: { selectTab(adjacent(value.tab, $0)) }) { selectTab(tab) }
    }

    private func chip(_ id: String, _ title: String, _ w: Float, selected: Bool = false, label: String,
                      ink: Ink = .cyan, count: Int = 0, role: AccessibilityRole = .radioButton,
                      enabled: Bool = true, help: String? = nil, backdrop: Bool = true, covered: Bool? = nil,
                      adjust: (@Sendable (Int) -> Void)? = nil,
                      action: @escaping @Sendable () -> Void) -> AnySwiftalView {
        if panel.isHistoryScreen {
            return HistorySheet.control(id, role == .checkBox ? label : title, w, label: label, help: help,
                                        role: role, selected: selected, enabled: enabled, options: panel.theme.options,
                                        height: 24, destructive: ink == .danger, adjust: adjust, action: action)
        }
        let on = selected && role == .radioButton
        let dark = covered ?? on
        let foreground: Ink = !enabled ? .muted : dark ? .ground : role == .radioButton ? .text : ink
        return AnySwiftalView(Canvas { f, out in
            let badge: Float = count > 0 ? min(w * 0.45, 12 + 7 * Float(String(count).count)) : 0
            let box = Rect2D(x: f.x + 2, y: f.y + 4, width: f.width - 4 - badge, height: 16)
            out.fitted(title, box, FontSpec(size: 11, weight: .semibold), foreground.rgba, alignment: .center)
            if count > 0 {
                let rect = Rect2D(x: f.maxX - badge - 2, y: box.y, width: badge, height: 16)
                out.chamferRect(rect, cut: 3, fill: Ink.danger.rgba)
                out.fitted("▲\(count)", rect, .caption, Ink.ground.rgba, alignment: .center)
            }
        }.frame(width: w, height: 24)
            .background(backdrop ? (on ? ink : Ink.track).rgba : .clear)
            .chamfer(4, border: panel.focusedID == id ? Ink.focus.rgba : ink.rgba,
                     borderWidth: panel.focusedID == id ? 2 : role == .button ? boundary : 0)
            .focusable(id: id, action: action, onAdjust: adjust)
            .accessibility(identifier: id, label: label, help: help, role: role, isSelected: selected, isEnabled: enabled)
            .proximityFocus(id: id, ink: ink.rgba, cut: 4, options: panel.theme.options))
    }

    private func line(_ text: String, _ w: Float, _ color: Ink, bold: Bool = false) -> AnySwiftalView {
        return AnySwiftalView(Text(text, lineLimit: 1, truncationMode: .middle)
            .font(FontSpec(size: 11, weight: bold ? .bold : .regular, monospacedDigits: true))
            .foregroundColor(self.color(color)).frame(width: w, height: 18, alignment: .leading))
    }

    private func message(_ text: String, _ color: Ink, id: String, inset: Float = 0, help: String? = nil) -> AnySwiftalView {
        return AnySwiftalView(Text(text).font(FontSpec(size: 12)).foregroundColor(self.color(color))
            .frame(width: width - inset, alignment: .leading)
            .accessibility(identifier: id, label: text, help: help, role: .staticText))
    }

    private func heat(_ fraction: Double?, _ w: Float, _ ink: Ink, slots: Int) -> AnySwiftalView {
        return AnySwiftalView(Canvas { f, out in
            let gap: Float = w >= Float(slots * 3) ? Float(S.slotGap) : 1
            let stride = (w + gap) / Float(slots)
            for i in 0..<slots {
                var r = Rect2D(x: f.x + Float(i) * stride, y: f.y, width: stride - gap, height: 5)
                out.roundedRect(r, fill: panel.isHistoryScreen ? HistorySheet.rule : (fraction == nil ? detail.rgba : Ink.track.rgba))
                if let fraction {
                    r.width *= Float(HeatBar.fill(fraction, slot: i, of: slots))
                    if r.width > 0 { out.roundedRect(r, fill: color(ink)) }
                }
            }
        }.frame(width: w, height: 5))
    }

    private func scan(_ value: SwiftalProcessPanelState) -> AnySwiftalView {
        let rows = panel.data.processRows
        let scale = value.metric == .cpu ? L10n.text("scan.scale", rows.first?.logicalCores ?? 0)
            : L10n.text("scan.order", value.metric.label)
        return AnySwiftalView(VStack(alignment: .leading, spacing: 6) {
            message(rows.isEmpty ? L10n.text("metric.loading") : scale, detail, id: "process.scale")
            rows.map { row in scanRow(row) }
        })
    }

    private func scanRow(_ row: PanelData.ProcessRow) -> AnySwiftalView {
        let id = "process.\(row.pid).\(row.startToken ?? "")"
        let ink = ProcessHeat.ink(row.fault)
        let tag = row.faultText ?? ""
        let tagWidth: Float = tag.isEmpty ? 0 : 60
        return AnySwiftalView(VStack(spacing: 2) {
            HStack(spacing: 0) {
                line(row.name, width - 80 - tagWidth, .text, bold: true)
                if !tag.isEmpty { line("▲ " + tag, tagWidth, ink, bold: true) }
                line(row.cpu, 68, ink, bold: true)
            }
            HStack(spacing: 4) {
                line("PID \(row.pid) · \(row.memory)", 136, detail)
                heat(row.cpuFraction, width - 194, ProcessHeat.ink(row.fault, calm: .cyan), slots: narrow ? 12 : 16)
                line(row.logicalCores > 0 ? "/\(row.logicalCores)C" : "/—C", 38, detail)
            }
        }.padding(6).background(Ink.ground.rgba)
            .chamfer(6, border: (row.fault == .none ? Ink.track : ink).rgba, borderWidth: boundary)
            .focusable(id: id, action: {
                var next = controller.state.peek()
                next.reveal(row.pid, token: row.startToken, in: screen.tree)
                controller.update(focus: next.selected.map { "process.tree." + $0 } ?? "process.tab.trace") { $0 = next }
            })
            .accessibility(identifier: id, label: row.accessibilityLabel, help: L10n.text("scan.hint"))
            .proximityFocus(id: id, ink: ProcessHeat.ink(row.fault, calm: .cyan).rgba, cut: 6, options: panel.theme.options))
    }

    // MARK: TRACE

    private func trace(_ value: SwiftalProcessPanelState) -> AnySwiftalView {
        let title = L10n.text("alerts.toggle")
        return AnySwiftalView(VStack(alignment: .leading, spacing: 5) {
            chip("process.alerts", (value.alerts ? "☑ " : "☐ ") + title, width, selected: value.alerts,
                 label: title, role: .checkBox, enabled: !value.requesting) { controller.toggleAlerts() }
            if value.alerts { threshold(value) }
            else { message(L10n.text("alerts.off", value.metric.label), detail, id: "process.alerts.off") }
            if let key = value.alertMessage { message(L10n.text(key), .amber, id: "process.alerts.message") }
            if value.offerSettings {
                chip("process.settings", L10n.text("alerts.settings"), width, label: L10n.text("alerts.settings"), role: .button) {
                    Task { @MainActor in
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.oozoofrog.cydeck")!)
                    }
                }
            }
            if let tree = screen.tree {
                hierarchy(ProcessTreeRows(tree: tree, metric: value.metric, scale: ProcessScale(panel.data),
                                          filter: value.filter, expanded: value.expanded), value)
            } else { message(L10n.text("origin.loading"), detail, id: "process.loading") }
        })
    }

    private func threshold(_ value: SwiftalProcessPanelState) -> AnySwiftalView {
        let metric = value.metric
        let number = ThresholdStepper.readout(value.threshold)
        let range = ThresholdStepper.range(metric)
        let label = L10n.text("alerts.threshold", metric.label)
        let help = L10n.text("alerts.step", ThresholdStepper.readout(ThresholdStepper.step(metric)), metric.thresholdUnit)
        return AnySwiftalView(HStack(spacing: 4) {
            line("ALERT", 44, detail, bold: true)
            chip("process.decrease", "◂", 26, label: "− " + label, role: .button,
                 enabled: value.threshold > range.lowerBound) { controller.adjust(-1) }
            Text(number + " " + metric.thresholdUnit).font(FontSpec(size: 14, weight: .bold))
                .foregroundColor(color(.amber)).frame(width: width - 108, height: 24)
                .background(panel.isHistoryScreen ? HistorySheet.paper : Ink.ground.rgba)
                .chamfer(panel.isHistoryScreen ? 0 : 4, border: color(.amber), borderWidth: panel.isHistoryScreen ? 0 : boundary)
                .focusable(id: "process.threshold", onAdjust: { controller.adjust($0) })
                .accessibility(identifier: "process.threshold", label: label,
                               value: number + " " + ThresholdStepper.spokenUnit(metric), help: help, role: .slider)
            chip("process.increase", "▸", 26, label: "+ " + label, role: .button,
                 enabled: value.threshold < range.upperBound) { controller.adjust(1) }
        })
    }

    private func hierarchy(_ projection: ProcessTreeRows, _ value: SwiftalProcessPanelState) -> AnySwiftalView {
        let rows = projection.items
        let tree = projection.tree
        let leaders = ProcessTreeRows.leaders(tree)
        let relative = rows.compactMap { tree.total($0.pids).value(value.metric) }.max() ?? 1
        let filters = projection.filters
        let scale = L10n.text("tree.scale", value.metric.label)
        return AnySwiftalView(VStack(alignment: .leading, spacing: 1) {
            line("FILTER", width, detail, bold: true)
            stride(from: 0, to: filters.count, by: 2).map { start in
                HStack(spacing: 4) {
                    (start..<min(start + 2, filters.count)).map { index in
                        let choice = filters[index]
                        return chip("process.filter." + choice.value, choice.title, (width - 4) / 2,
                             selected: choice.value == value.filter, label: L10n.text("tree.filter") + ", " + choice.title,
                             help: projection.help(choice.value), adjust: { delta in
                                let current = filters.firstIndex { $0.value == value.filter } ?? 0
                                selectFilter(filters[max(0, min(filters.count - 1, current + delta))].value)
                             }) { selectFilter(choice.value) }
                    }
                }
            }
            HStack(spacing: 0) {
                line(scale, width - columns, detail)
                if !narrow { line(L10n.text("tree.own"), 52, detail) }
                line(L10n.text("tree.total"), 52, detail)
            }
            rows.map { item in
                let row = treeRow(item, projection, leaders: leaders, relative: relative, selected: item.id == value.selected)
                return item.parent != nil && item.parent == panel.transitions.traceRevealParent
                    ? revealed(row, progress: panel.transitions.traceReveal, slide: 0) : row
            }
            if let item = rows.first(where: { $0.id == value.selected }), item.pids.count == 1,
               let pid = item.pids.first, let node = tree.nodes[pid] {
                revealed(inspector(ProcessOrigin(tree: tree, node: node), scale: projection.scale,
                                   fault: ProcessTreeRows.fault(node, leaders: leaders, strain: projection.scale.strain)),
                         progress: panel.transitions.traceReveal, slide: 6)
            }
        })
    }

    private func selectFilter(_ key: String) {
        controller.update(focus: "process.filter." + key) {
            guard $0.filter != key else { return }
            $0.filter = key
            $0.selected = nil
            $0.expanded.formUnion(["agents", "unknown"])
        }
    }

    private var barWidth: Float { narrow ? 28 : 40 }
    private var columns: Float { (narrow ? 52 : 104) + barWidth }

    private func treeRow(_ item: TreeItem, _ projection: ProcessTreeRows, leaders: (cpu: Int32?, memory: Int32?),
                         relative: Double, selected: Bool) -> AnySwiftalView {
        let tree = projection.tree
        let metric = projection.metric
        let node = item.pids.first.flatMap { tree.nodes[$0] }
        let sum = tree.total(item.pids)
        let expanded = projection.expanded.contains(item.id)
        let name = projection.accessibilityLabel(item, leaders: leaders)
        let id = "process.tree." + item.id
        let fault = item.link || item.pids.count != 1 ? .none : node.map {
            ProcessTreeRows.fault($0, leaders: leaders, strain: projection.scale.strain)
        } ?? .none
        let agent = node.map { tree.agents.contains($0.pid) } ?? false
        let server = tree.sessions.contains { $0.serverPid == node?.pid }
        let role = item.link ? (panel.isHistoryScreen ? "" : "↗ ") : agent ? "◆ " : server ? "▣ " : ""
        let title = role + item.title + (fault == .none ? "" : " ▲")
        let ink: Ink = item.section ? .cyan : ProcessHeat.ink(fault, calm: agent ? .green : .text)
        let prefix = String(item.prefix.suffix(narrow ? 6 : 8))
        let indent: Float = prefix.isEmpty ? 0 : Float(prefix.count) * 7.5 + 2
        let disclosureSlot: Float = 20
        let disclosureGap: Float = 4
        let leadingUsed = indent + disclosureSlot + disclosureGap
        let hasValues = node != nil && !item.link
        return AnySwiftalView(HStack(spacing: 0) {
            if indent > 0 {
                Text(prefix, lineLimit: 1, truncationMode: .none)
                    .font(FontSpec(family: "JetBrainsMono-Regular", size: 11))
                    .foregroundColor(color(detail))
                    .frame(width: indent, height: 24, alignment: .leading)
            }
            if item.expandable {
                chip("process.disclose." + item.id, expanded ? "▾" : "▸", disclosureSlot,
                     label: L10n.text(expanded ? "tree.collapse" : "tree.expand") + " " + item.title,
                     role: .button) { controller.activate(item, tree: tree, disclosure: true) }
            } else { EmptyView().frame(width: disclosureSlot, height: 22) }
            EmptyView().frame(width: disclosureGap, height: 22)
            HStack(spacing: 0) {
                line(title, max(24, width - leadingUsed - (hasValues ? columns : 0)), ink, bold: item.section)
                if hasValues, let node {
                    if !narrow { line(item.pids.count > 1 ? "—" : node.own.display(metric), 52, detail) }
                    line(sum.display(metric, total: true), 52, .text, bold: true)
                    heat(sum.value(metric).map { $0 / max(1, relative) }, barWidth,
                         ProcessHeat.ink(fault, calm: .cyan), slots: narrow ? 6 : 8)
                }
            }.frame(width: max(24, width - leadingUsed), height: 24, alignment: .leading)
                .focusable(id: id, action: { controller.activate(item, tree: tree) })
                .accessibility(identifier: id, label: name, isSelected: selected)
        }.background(color(.cyan).opacity(selected ? 0.18 : 0))
            .proximityFocus(id: id, ink: color(ProcessHeat.ink(fault, calm: .cyan)), cut: 3, options: panel.theme.options))
    }

    private func inspector(_ origin: ProcessOrigin, scale: ProcessScale, fault: ComponentFault) -> AnySwiftalView {
        let node = origin.node
        let route = origin.tree.breadcrumb(node.pid).replacingOccurrences(of: " › ", with: " ▸ ")
        let heading = "\(node.name) · PID \(node.pid)" + (ProcessHeat.tagText(fault).map { " ▲ " + $0 } ?? "")
        let ink = ProcessHeat.ink(fault, calm: .cyan)
        return AnySwiftalView(VStack(alignment: .leading, spacing: 3) {
            line(heading, width - 16, ink, bold: true)
            Text("ROUTE  " + route, lineLimit: 3, truncationMode: .middle).font(.caption)
                .foregroundColor(color(.cyan)).frame(width: width - 16, alignment: .leading)
            line("UP  " + origin.uptime, width - 16, detail)
            line("ORIGIN  " + origin.origin, width - 16, detail)
            if let target = origin.agentTarget, let jumpToAgent { agentChip(target, jump: jumpToAgent) }
            OriginMetric.allCases.map { metric in
                inspectorMetric(node, metric, scale, fault)
            }
        }.padding(8).background(panel.isHistoryScreen ? HistorySheet.paper : Ink.ground.rgba)
            .chamfer(panel.isHistoryScreen ? 0 : 6, border: color(ink), borderWidth: panel.isHistoryScreen ? 0 : boundary)
            .accessibility(identifier: "process.inspector", label: [L10n.text("tree.selected"), heading, route,
                            origin.uptime, origin.origin].joined(separator: ", "), role: .group))
    }

    /// `L2` jump chip: only when the owning session maps to a known agent target.
    private func agentChip(_ target: AgentTarget, jump: @escaping @Sendable (AgentTarget) -> Void) -> AnySwiftalView {
        let id = "process.originAgent"
        let focused = panel.focusedID == id
        let title = "▸ AGENT · " + target.displayName
        return AnySwiftalView(Canvas { f, out in
            out.chamferRect(f, cut: 4, fill: Ink.surface.rgba, border: focused ? Ink.focus.rgba : Ink.green.rgba,
                            borderWidth: focused ? 2 : boundary)
            let hint = PanelStratum.agents.tag + " " + PanelStratum.agents.shortcut
            let hintFont = FontSpec(family: "Orbitron-Bold", size: 7.5, tracking: 0.3)
            let hintWidth = CoreTextMeasurer.shared.measure(hint, font: hintFont).width + 2
            out.emit(TextRun(text: title, frame: Rect2D(x: f.x + 7, y: f.y + 4, width: f.width - hintWidth - 22, height: 14),
                             font: FontSpec(size: 11, weight: .bold), color: Ink.green.rgba,
                             alignment: .leading, lineLimit: 1, truncationMode: .tail))
            out.fitted(hint, Rect2D(x: f.maxX - hintWidth - 8, y: f.y + 5, width: hintWidth, height: 12),
                       hintFont, detail.rgba, alignment: .trailing)
        }
        .frame(width: width - 16, height: 22)
        .onTap { jump(target) }
        .focusable(id: id, action: { jump(target) })
        .cursor(.pointingHand)
        .accessibility(identifier: id, label: L10n.text("origin.agentJump", target.displayName),
                       help: L10n.text("rail.help"), role: .button)
        .proximityFocus(id: id, ink: Ink.green.rgba, cut: 4, options: panel.theme.options))
    }

    private func inspectorMetric(_ node: ProcessTree.Node, _ metric: OriginMetric, _ scale: ProcessScale,
                                 _ fault: ComponentFault) -> AnySwiftalView {
        let fraction: Double?
        let help: String
        switch metric {
        case .cpu:
            fraction = node.total.cpuPercent.flatMap { ProcessHeat.cpuFraction($0, logicalCores: scale.logicalCores) }
            help = L10n.text("tree.cpuScale", scale.logicalCores)
        case .memory:
            fraction = node.total.memoryBytes.flatMap { ProcessHeat.memFraction($0, total: scale.memoryTotal) }
            help = L10n.text("tree.memorySource")
        case .disk:
            fraction = node.total.diskBytesPerSecond.map { $0 / (100 * 1_048_576) }
            help = L10n.text("tree.diskScale")
        }
        let own = node.own.display(metric), total = node.total.display(metric, total: true)
        let calm: Ink = metric == .cpu ? .yellow : metric == .memory ? .cyan : .green
        return AnySwiftalView(HStack(spacing: 0) {
            line(metric.tag, 38, detail, bold: true)
            line(own + " / " + total, 145, .text)
            heat(fraction, width - 199, fault == .critical ? .danger : calm, slots: 12)
        }.accessibility(identifier: "process.inspector." + metric.rawValue,
                         label: L10n.text("tree.values", metric.label, own, total), help: help, role: .staticText))
    }

    // MARK: ORPHAN

    private func orphanSettings(_ value: SwiftalProcessPanelState) -> AnySwiftalView {
        let title = L10n.text("orphan.record")
        return AnySwiftalView(VStack(alignment: .leading, spacing: 6) {
            if let report = screen.orphans {
                message(OrphanCoverage.text(report), OrphanCoverage.tone(report)?.ink ?? detail, id: "orphan.coverage")
                if report.matched > 0 { message("↓ " + L10n.text("orphan.hint"), .danger, id: "orphan.hint") }
            } else { message(L10n.text("orphan.loading"), detail, id: "orphan.loading") }
            chip("orphan.record", (value.closedPanel ? "☑ " : "☐ ") + title, width,
                 selected: value.closedPanel, label: title, role: .checkBox) {
                controller.update { $0.closedPanel.toggle() }
            }
        })
    }

    private func dangerCard(_ report: OrphanReport) -> AnySwiftalView {
        let danger = OrphanDangerCard.isDanger(report)
        let results = OrphanDangerCard.partition(rows: report.processes, results: Array(screen.terminations.prefix(3)))
        let color: Ink = danger ? .danger : .green
        let label = danger ? L10n.text("orphan.count", report.matched) : L10n.text("termination.result")
        let options = panel.theme.options
        let accent = danger && !options.reduceMotion && !options.increaseContrast
        let body = VStack(alignment: .leading, spacing: 6) {
            if danger && !panel.isHistoryScreen {
                Canvas { f, out in
                    out.effect(panel.effect(.stripes, period: Motion.hazard, pitch: 16, stroke: 8),
                               in: f, color: Ink.danger.rgba)
                }.frame(width: width, height: Float(S.hazardHeight))
            }
            if panel.isHistoryScreen {
                line(label, width, color, bold: true)
            } else {
                line(danger ? "▲ // ORPHANS   \(report.matched)" : "✓ // ORPHANS", width, color, bold: true)
            }
            message(L10n.text(danger ? "orphan.title" : "orphan.none"), .text, id: "orphan.title")
            report.processes.map { row in
                VStack(spacing: 4) {
                    orphanRow(row, report)
                    if let result = results.byRow["\(row.pid)/\(row.name)"] { outcome(result) }
                }
            }
            if report.truncated {
                message(L10n.text("orphan.more", max(0, report.matched - report.processes.count)), detail, id: "orphan.more")
            }
            results.unmatched.map { result in outcome(result) }
            message(OrphanCoverage.text(report), OrphanCoverage.tone(report)?.ink ?? detail, id: "orphan.status")
        }.padding(Float(S.cardInset))
        if panel.isHistoryScreen {
            return AnySwiftalView(body.accessibility(identifier: "orphan.card", label: label, role: .group))
        }
        return AnySwiftalView(ChamferCard(cut: 12, fill: Ink.surface.rgba, border: color.rgba, borderWidth: boundary) {
            body
        }
        .overlay {
            if accent {
                // Subtle crimson GPU pulse along the card's leading edge.
                Canvas { f, out in
                    out.effect(panel.effect(.pulse, period: Motion.hazard), in: Rect2D(x: f.x, y: f.y + 12, width: 3,
                                                                                    height: max(1, f.height - 24)),
                               color: Ink.fury.rgba)
                }
            }
        }
        .accessibility(identifier: "orphan.card", label: label, role: .group))
    }

    private func orphanRow(_ row: OrphanReport.Row, _ report: OrphanReport) -> AnySwiftalView {
        let id = row.terminationFocusID
        return AnySwiftalView(VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                line("▲ " + row.name, width - 177, .text, bold: true)
                line("PID \(row.pid)", 73, detail)
                chip(id, L10n.text("termination.action"), 84, label: L10n.text("termination.label", row.name, row.pid),
                     ink: .danger, role: .button) { terminate(row) }
            }
            message(row.summary(at: report.observedAt), detail, id: id + ".details", inset: 12,
                    help: row.endedAt == nil ? L10n.text("orphan.estimate") : nil)
        }.padding(6).background(panel.isHistoryScreen ? HistorySheet.paper : Ink.ground.rgba)
            .chamfer(panel.isHistoryScreen ? 0 : 5, border: color(.danger), borderWidth: panel.isHistoryScreen ? 0 : boundary))
    }

    private func outcome(_ result: AppModel.TerminationResult) -> AnySwiftalView {
        let symbol = result.isPending ? "⬡" : result.isError ? "☒" : "✓"
        let ink: Ink = result.isPending ? .cyan : result.isError ? .magenta : .green
        return AnySwiftalView(message("\(symbol) \(result.name) (PID \(result.pid)): \(result.message)", ink, id: "orphan.result." + result.key))
    }
}
