import StatsCore
import SwiftUI

/// The scales a process reading is drawn against: the CPU slot's core count, physical memory and the slot faults.
struct ProcessScale {
    var logicalCores = 0
    var memoryTotal: UInt64 = 0
    var strain = SystemStrain(nil)

    init(logicalCores: Int = 0, memoryTotal: UInt64 = 0, strain: SystemStrain = SystemStrain(nil)) {
        self.logicalCores = logicalCores
        self.memoryTotal = memoryTotal
        self.strain = strain
    }

    init(_ data: PanelData) {
        let sampleTotal = data.screen.sample?.memory.totalBytes ?? 0
        self.init(logicalCores: data.screen.sample?.cpu.logicalCores ?? 0,
                  memoryTotal: sampleTotal > 0 ? sampleTotal : data.screen.hardware.memoryBytes,
                  strain: data.strain)
    }
}

/// A request to show one process in the TRACE tree. Each request is new, so the same pid can be asked twice.
struct TraceRequest: Equatable {
    let id = UUID()
    let pid: Int32
    let startToken: String?
}

enum ProcessTab: String, CaseIterable {
    case scan, trace, orphan

    var title: String {
        switch self {
        case .scan: return L10n.text("process.scan")
        case .trace: return L10n.text("process.trace")
        case .orphan: return "ORPHAN"
        }
    }
}

/// One `// PROCESSES` module: a shared SORT rail, a chamfered card with the SCAN · TRACE · ORPHAN tab rail,
/// and the orphan danger card below it, outside the tabs, so a dangerous leftover is never hidden.
struct ProcessModule: View {
    /// Fixture state, so a render does not depend on stored defaults.
    struct Pin {
        var tab: ProcessTab
        var metric = OriginMetric.cpu
        var tracePid: Int32?
        var alerts: Bool?
    }

    let content: PanelContent
    let data: PanelData
    @FocusState.Binding var focus: PanelFocus?
    @AppStorage("processTab") private var storedTab = ProcessTab.scan
    @AppStorage("originMetric") private var storedMetric = OriginMetric.cpu
    @State private var pinnedTab: ProcessTab?
    @State private var pinnedMetric: OriginMetric?
    @State private var request: TraceRequest?
    private let alertsPin: Bool?
    @Environment(\.panelTheme) private var theme

    init(content: PanelContent, data: PanelData, focus: FocusState<PanelFocus?>.Binding, pin: Pin? = nil) {
        self.content = content
        self.data = data
        _focus = focus
        _pinnedTab = State(initialValue: pin?.tab)
        _pinnedMetric = State(initialValue: pin?.metric)
        alertsPin = pin?.alerts
        let token = pin?.tracePid.flatMap { data.screen.tree?.nodes[$0]?.startToken }
        _request = State(initialValue: pin?.tracePid.map { TraceRequest(pid: $0, startToken: token) })
    }

    static func isShown(_ screen: ScreenSnapshot) -> Bool {
        !screen.topProcesses.isEmpty || screen.tree != nil || screen.orphans != nil
    }

    private var screen: ScreenSnapshot { data.screen }
    private var tab: ProcessTab { pinnedTab ?? storedTab }
    private var metric: OriginMetric { pinnedMetric ?? storedMetric }
    /// The width inside the module card. The 320 pt panel leaves 264 pt.
    private var innerWidth: CGFloat { content.size.width - 2 * S.panelInset - 2 * S.cardInset }
    private var narrow: Bool { innerWidth < 300 }

    private func select(_ next: ProcessTab) {
        guard next != tab else { return }
        if pinnedTab != nil { pinnedTab = next } else { storedTab = next }
        CyberSoundPlayer.shared.play(.select)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: S.rowGap) {
            header
            VStack(alignment: .leading, spacing: S.md) {
                KeyChoice(label: L10n.text("process.view"), options: ProcessTab.allCases.map { ($0, narrow && $0 == .trace ? L10n.text("process.traceShort") : $0.title) },
                          selection: Binding(get: { tab }, set: select), activeInk: .yellow, arrangement: .stretch,
                          badge: { $0 == .orphan && (screen.orphans?.matched ?? 0) > 0 ? screen.orphans?.matched : nil })
                    .font(Theme.TypeRole.data.font.bold())
                switch tab {
                case .scan: scan
                case .trace:
                    OriginPanel(tree: screen.tree, metric: metric, scale: ProcessScale(data), request: request, narrow: narrow,
                                 alertsPin: alertsPin)
                case .orphan: OrphanConfigTab(report: screen.orphans)
                }
            }
            .padding(S.cardInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { CardSurface(outline: .cyan, opacity: FX.cyanOutline) }
            .overlay { content.brackets(1) }
            if let orphans = screen.orphans, OrphanDangerCard.isShown(orphans, results: screen.terminations) {
                OrphanDangerCard(report: orphans, results: screen.terminations, terminate: content.terminate,
                                 content: content, focus: $focus)
            }
        }
    }

    private var header: some View {
        let sort = HStack(spacing: S.xs) {
            Text(verbatim: "SORT").font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundStyle(theme.detail)
            KeyChoice(label: L10n.text("process.sort"), options: OriginMetric.allCases.map { ($0, $0.tag) },
                      selection: Binding(get: { metric }, set: { next in
                          if pinnedMetric != nil { pinnedMetric = next } else { storedMetric = next }
                      }))
                .font(Theme.TypeRole.data.font.bold())
        }
        .fixedSize()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: S.md) {
                content.heading("// PROCESSES", L10n.text("section.processes")).layoutPriority(1)
                Spacer(minLength: 0)
                sort
            }
            VStack(alignment: .leading, spacing: S.xs) {
                content.heading("// PROCESSES", L10n.text("section.processes"))
                sort
            }
        }
    }

    // MARK: SCAN

    @ViewBuilder private var scan: some View {
        if data.processRows.isEmpty {
            Text(L10n.text("metric.loading")).font(Theme.TypeRole.body.font).foregroundStyle(theme.detail)
        } else {
            VStack(alignment: .leading, spacing: S.rowGap) {
                let cores = data.processRows.first?.logicalCores ?? 0
                Text(metric == .cpu ? L10n.text("scan.scale", cores) : L10n.text("scan.order", metric.label))
                    .font(Theme.TypeRole.body.font)
                    .foregroundStyle(theme.detail)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(data.processRows) { row in
                    ScanRow(row: row, slots: narrow ? 12 : 16, focus: $focus) { trace(row) }
                }
            }
        }
    }

    private func trace(_ row: PanelData.ProcessRow) {
        request = TraceRequest(pid: row.pid, startToken: row.startToken)
        select(.trace)
    }
}

/// A two-line SCAN row: name, fault tag and CPU reading; then PID · memory, heat bar and the core scale.
/// Click, Space or Return opens the row in TRACE.
private struct ScanRow: View {
    let row: PanelData.ProcessRow
    let slots: Int
    @FocusState.Binding var focus: PanelFocus?
    let open: () -> Void
    @Environment(\.panelTheme) private var theme

    var body: some View {
        let id = PanelFocus.process(row.pid, row.startToken ?? "")
        let shape = Chamfer(cut: S.smallChamfer)
        let ink = ProcessHeat.ink(row.fault)
        let outline: Color = theme.options.increaseContrast ? Ink.focus.color
            : row.fault == .none ? Ink.muted.color.opacity(FX.inactiveOutline) : ink.color
        Button(action: open) {
            VStack(alignment: .leading, spacing: S.xs) {
                HStack(alignment: .firstTextBaseline, spacing: S.xs) {
                    Text(verbatim: row.name).font(Theme.TypeRole.body.font.weight(.semibold))
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    FaultTag(fault: row.fault, text: row.faultText)
                    Text(verbatim: row.cpu).font(Theme.TypeRole.reading.font).monospacedDigit()
                        .foregroundStyle(ink.color)
                        .fixedSize()
                }
                HStack(spacing: S.sm) {
                    Text(verbatim: "PID \(row.pid) · \(row.memory)")
                        .monospacedDigit().foregroundStyle(theme.detail)
                        .lineLimit(1).fixedSize()
                    HeatBar(fraction: row.cpuFraction, ink: ProcessHeat.ink(row.fault, calm: .cyan), slots: slots)
                        .frame(minWidth: 24, maxWidth: .infinity)
                        .frame(height: 5)
                    Text(verbatim: row.logicalCores > 0 ? "/\(row.logicalCores)C" : "/—C")
                        .foregroundStyle(theme.detail).fixedSize()
                }
                .font(Theme.TypeRole.data.font)
            }
            .padding(.horizontal, S.sm).padding(.vertical, S.xs + 1)
            .background {
                shape.fill(row.fault == .critical ? Ink.danger.color.opacity(0.09) : Ink.ground.color.opacity(0.7))
                    .overlay { shape.strokeBorder(outline, lineWidth: row.fault == .none ? theme.boundary : S.contrastStroke) }
            }
            .overlay {
                if focus == id {
                    shape.inset(by: -3).stroke(Ink.focus.color, lineWidth: S.focusStroke)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable().focusEffectDisabled().focused($focus, equals: id)
        .onKeyPress(keys: [.space, .return]) { _ in open(); return .handled }
        .help(L10n.text("scan.help"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint(L10n.text("scan.hint"))
        .accessibilityAddTraits(.isButton)
    }
}
