import AppKit
import CoreText
import SwiftUI
import StatsCore

enum PanelFocus: Hashable {
    case row(AgentTarget)
    case action(AgentTarget, String)
    /// The terminate action of one orphan row, by pid and Start Token.
    case orphan(Int32, String)
    /// One SCAN row of the process module, by pid and Start Token ("" when the sampler had none).
    case process(Int32, String)
    case metric(MetricID)
    case menuBarToggle
    case quit

    /// The control that gets focus back after a Confirmation Dialog (ADR 0007). Nil when the initiating row is gone.
    static func restored(_ target: FocusTarget, in screen: ScreenSnapshot) -> PanelFocus? {
        switch target {
        case .agent(let agent):
            let row = screen.registrations[agent]
            if case .nameConflict? = row?.state, row?.busy == false { return .action(agent, L10n.text("agent.replace")) }
            return .row(agent)
        case .orphan(let pid, let token):
            return screen.orphans?.processes.contains { $0.pid == pid && $0.startToken == token } == true ? .orphan(pid, token) : nil
        }
    }
}

/// The row or action that started a Confirmation Dialog.
enum FocusTarget: Equatable {
    case agent(AgentTarget)
    case orphan(Int32, String)
}

struct FocusRequest: Equatable {
    let id = UUID()
    let target: FocusTarget
}

// Survives switching between native surfaces and the composited CRT subtree.
@Observable final class PanelSelection {
    var showMenuBarOptions: Bool
    var metric: MetricID

    init(showMenuBarOptions: Bool = false, metric: MetricID = .cpu) {
        self.showMenuBarOptions = showMenuBarOptions
        self.metric = metric
    }
}

final class PanelContent: ObservableObject {
    let selection = PanelSelection()
    let scroll = PanelScroll()
    @Published var data: PanelData
    @Published var theme: Theme
    @Published var size: CGSize
    @Published var focusRequest: FocusRequest?
    @Published var isSheddingMotion = false
    let decoration: DecorationContext
    let cells: [EffectID: FrameCell]
    let perform: (AppModel.Action, AgentTarget) -> Void
    let refreshRegistrations: () -> Void
    let confirm: (AgentTarget) -> Void
    let terminate: (OrphanReport.Row) -> Void
    let setMenuBarOptions: (MenuBarOptions) -> Void
    let setOverlayOptions: (OverlayHUDOptions) -> Void
    let toggleOverlayMoveMode: () -> Void
    let setCRTEffectEnabled: (Bool) -> Void
    let setSoundEnabled: (Bool) -> Void
    let setLaunchAtLogin: (Bool) -> Void
    let openLoginItemsSettings: () -> Void

    init(data: PanelData, theme: Theme, size: CGSize, decoration: DecorationContext,
         cells: [EffectID: FrameCell], perform: @escaping (AppModel.Action, AgentTarget) -> Void,
         refreshRegistrations: @escaping () -> Void, confirm: @escaping (AgentTarget) -> Void,
         terminate: @escaping (OrphanReport.Row) -> Void = { _ in },
         setMenuBarOptions: @escaping (MenuBarOptions) -> Void = { _ in },
         setOverlayOptions: @escaping (OverlayHUDOptions) -> Void = { _ in },
         toggleOverlayMoveMode: @escaping () -> Void = {},
         setCRTEffectEnabled: @escaping (Bool) -> Void = { _ in },
         setSoundEnabled: @escaping (Bool) -> Void = { _ in },
         setLaunchAtLogin: @escaping (Bool) -> Void = { _ in },
         openLoginItemsSettings: @escaping () -> Void = {}) {
        self.data = data
        self.theme = theme
        self.size = size
        self.decoration = decoration
        self.cells = cells
        self.perform = perform
        self.refreshRegistrations = refreshRegistrations
        self.confirm = confirm
        self.terminate = terminate
        self.setMenuBarOptions = setMenuBarOptions
        self.setOverlayOptions = setOverlayOptions
        self.toggleOverlayMoveMode = toggleOverlayMoveMode
        self.setCRTEffectEnabled = setCRTEffectEnabled
        self.setSoundEnabled = setSoundEnabled
        self.setLaunchAtLogin = setLaunchAtLogin
        self.openLoginItemsSettings = openLoginItemsSettings
    }

    func artwork(_ id: EffectID, _ artwork: Artwork) -> some View {
        PanelArtwork(cell: cells[id]!, artwork: artwork, decoration: decoration).equatable()
    }

    /// A decoding instrument label. Titles in `InstrumentLayout.known` reuse one layout, so `.equatable()` holds.
    func instrument(_ title: String, role: Theme.TypeRole = .instrument, color: Ink = .muted) -> some View {
        InstrumentLabel(layout: InstrumentLayout.named(title, role: role), color: color,
                        boot: cells[.boot]!, decoration: decoration).equatable()
    }

    /// A section heading: magenta latin instrument tag over the localized title.
    func heading(_ latin: String, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: S.xxs) {
            instrument(latin, color: .magenta)
            Text(title).font(Theme.TypeRole.heading.font)
                .accessibilityAddTraits(.isHeader)
        }
    }

    /// Corner brackets that slide in with the boot. `group` picks the start delay (0...2).
    func brackets(_ group: Int) -> some View {
        artwork(.boot, .brackets(group)).padding(-FX.bracketSlide)
    }
}

private struct FixtureRenderKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside `ImageRenderer` fixtures, where scroll views are replaced by clipped stacks.
    var fixtureRender: Bool {
        get { self[FixtureRenderKey.self] }
        set { self[FixtureRenderKey.self] = newValue }
    }
}

struct PanelView: View {
    @ObservedObject var content: PanelContent
    let fixtureScrollOffset: CGFloat?
    let processPin: ProcessModule.Pin?
    @Bindable private var selection: PanelSelection

    init(content: PanelContent, fixtureScrollOffset: CGFloat? = nil, initialSelectedMetric: MetricID = .cpu,
         showMenuBarOptions: Bool = false, processPin: ProcessModule.Pin? = nil) {
        self.content = content
        self.fixtureScrollOffset = fixtureScrollOffset
        self.processPin = processPin
        selection = fixtureScrollOffset == nil ? content.selection
            : PanelSelection(showMenuBarOptions: showMenuBarOptions, metric: initialSelectedMetric)
    }

    @Environment(\.panelCRTActive) private var panelCRTActive
    @FocusState private var focus: PanelFocus?

    private var data: PanelData { content.data }
    private var screen: ScreenSnapshot { data.screen }

    var body: some View {
        VStack(alignment: .leading, spacing: S.sectionGap) {
            header
            if panelCRTActive || fixtureScrollOffset != nil {
                GeometryReader { viewport in
                    bodyContents.fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            max(0, proxy.size.height - viewport.size.height)
                        } action: { overflow in
                            if fixtureScrollOffset == nil { content.scroll.overflow = overflow }
                        }
                        .offset(y: -(fixtureScrollOffset ?? content.scroll.offset))
                        .frame(height: viewport.size.height, alignment: .top)
                        .clipped()
                        .contentShape(Rectangle())
                }
            } else {
                ScrollView { bodyContents }
                    .accessibilityIdentifier("panel-body")
            }
            footer
        }
        .padding(.vertical, S.panelInset)
        .frame(width: content.size.width, height: content.size.height)
        .background {
            Ink.ground.color.overlay { gutters }
        }
        .foregroundStyle(Ink.text.color)
        .environment(\.panelTheme, content.theme)
        .environment(\.fixtureRender, fixtureScrollOffset != nil)
        .environment(\.swiftalLiveHost, !panelCRTActive && fixtureScrollOffset == nil && !content.decoration.usesCanvas)
        .onChange(of: content.focusRequest, initial: true) { _, request in
            guard let request, content.decoration.exposure.isCurrent else { return }
            if let restored = PanelFocus.restored(request.target, in: screen) { focus = restored }
        }
        .overlay(alignment: .topLeading) {
            if PanelTrace.isEnabled {
                CommitMarker(decoration: content.decoration, revision: screen.revision)
                    .frame(width: S.baseStroke, height: S.baseStroke)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
    }

    private var bodyContents: some View {
        VStack(alignment: .leading, spacing: S.sectionGap) {
            if !data.warnings.isEmpty { warnings }
            if let metric = data.display(selection.metric), screen.sample != nil {
                MacAnatomyView(data: data, selection: $selection.metric, focus: $focus,
                               sparkCell: content.cells[.spark], sheddingMotion: content.isSheddingMotion)
                inspector(metric)
            } else {
                Label(L10n.text("metric.loading"), systemImage: "waveform.path")
                    .font(Theme.TypeRole.body.font)
                    .foregroundStyle(content.theme.detail)
            }
            if ProcessModule.isShown(screen) {
                ProcessModule(content: content, data: data, focus: $focus, pin: processPin)
            }
            agents
            if !screen.otherClients.isEmpty { clients }
            if !screen.recentCalls.isEmpty { calls }
            if let error = screen.recordingError { recording(error) }
        }
        .padding(.horizontal, S.panelInset)
        .padding(.vertical, S.xs)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: S.xs) {
            HStack(spacing: S.sm) {
                instrument("AISTATS", role: .wordmark, color: .ground)
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize()
                Spacer(minLength: 0)
                hardwareBadge
            }
                .padding(.horizontal, S.lg)
                .padding(.vertical, S.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { Chamfer(cut: S.cardChamfer).fill(Ink.yellow.color) }
            heading("// SYSTEM", L10n.text("section.system"))
        }
        .padding(.horizontal, S.panelInset)
    }

    private var hardwareBadge: some View {
        let hardware = screen.hardware
        let model = hardware.modelName.uppercased()
        let chip = hardware.chipName.replacingOccurrences(of: "Apple ", with: "").uppercased()
        return ViewThatFits(in: .horizontal) {
            if !chip.isEmpty {
                Text(verbatim: "\(model) · \(chip)").fixedSize()
                Text(verbatim: "\(model) · \(chip)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced)).fixedSize()
            }
            Text(verbatim: model).lineLimit(1).minimumScaleFactor(0.8)
        }
        .font(Theme.TypeRole.data.font)
        .foregroundStyle(Ink.yellow.color)
        .padding(.horizontal, S.md)
        .padding(.vertical, S.xxs)
        .background(Chamfer(cut: S.xs).fill(Ink.ground.color))
    }

    private var gutters: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                sideGutter(.left)
                Spacer(minLength: 0)
                sideGutter(.right)
            }
            .padding(.horizontal, S.gutterInset)
            if content.theme.options.gutterEffects {
                content.artwork(.shimmer, .shimmer)
                    .frame(height: S.gutter)
                    .padding([.bottom, .horizontal], S.gutterInset)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func sideGutter(_ side: GutterSide) -> some View {
        ZStack {
            if content.theme.options.gutterEffects {
                content.artwork(.grid, .grid(side))
                StaticArtwork(artwork: .scanlines(side), decoration: content.decoration).equatable()
            }
            content.artwork(.boot, .bootScan(side))
        }
        .frame(width: S.gutter)
    }

    private var footer: some View {
        let login = screen.launchAtLogin
        return VStack(alignment: .leading, spacing: S.xs) {
            menuBarControls
            ViewThatFits(in: .horizontal) {
                HStack(spacing: S.md) {
                    launchAtLoginToggle(login).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: S.xs)
                    quitButton.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: S.xs) {
                    launchAtLoginToggle(login)
                    HStack {
                        Spacer()
                        quitButton
                    }
                }
            }
            if let message = login.message {
                HStack(alignment: .top, spacing: S.iconGap) {
                    Glyph(symbol: login.messageIsError ? "xmark.square" : "exclamationmark.triangle",
                          color: login.messageIsError ? .magenta : .amber)
                    Text(message)
                        .foregroundStyle(login.messageIsError ? Ink.magenta.color : content.theme.detail)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if login.offerSettings {
                    KeyButton(title: L10n.text("login.settings"), action: content.openLoginItemsSettings)
                }
            }
        }
        .font(Theme.TypeRole.body.font)
        .padding(.horizontal, S.panelInset)
    }

    @ViewBuilder private var menuBarControls: some View {
        let options = screen.menuBarOptions
        Button { selection.showMenuBarOptions.toggle() } label: {
            HStack(spacing: S.xs) {
                Image(systemName: selection.showMenuBarOptions ? "chevron.down" : "chevron.right")
                    .accessibilityHidden(true)
                Text(L10n.text("settings.menu")).fixedSize()
                Spacer(minLength: S.xs)
                detail(options.summaryText).multilineTextAlignment(.trailing)
                Image(systemName: screen.soundEnabled ? "speaker.wave.2" : "speaker.slash")
                    .font(.system(size: 11))
                    .foregroundStyle(screen.soundEnabled ? Ink.cyan.color : content.theme.detail)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(PanelButtonStyle(focused: focus == .menuBarToggle))
        .focusable().focusEffectDisabled().focused($focus, equals: .menuBarToggle)
        .accessibilityLabel(L10n.text("settings.menu"))
        .accessibilityValue(options.summaryText + (screen.soundEnabled ? L10n.text("settings.soundOn") : L10n.text("settings.soundOff")) + (selection.showMenuBarOptions ? L10n.text("control.expanded") : L10n.text("control.collapsed")))
        .accessibilityIdentifier("aistats.menuBarToggle")

        if selection.showMenuBarOptions {
            HStack(spacing: S.xxs) {
                ForEach(MenuBarMetric.allCases, id: \.self) { metric in
                    KeyToggle(title: metric.tag, isOn: Binding(
                        get: { options.metrics.contains(metric) },
                        set: { _ in content.setMenuBarOptions(options.toggling(metric)) }
                    ))
                    .frame(maxWidth: .infinity)
                }
            }
            let overlay = screen.overlayOptions
            HStack {
                KeyToggle(title: L10n.text("settings.hud"), isOn: Binding(get: { overlay.isEnabled }, set: { enabled in
                    var next = overlay
                    next.isEnabled = enabled
                    content.setOverlayOptions(next)
                }))
                if overlay.isEnabled {
                    KeyToggle(title: L10n.text("settings.move"), isOn: Binding(
                        get: { screen.overlayUnlocked }, set: { _ in content.toggleOverlayMoveMode() }
                    ))
                }
            }
            if overlay.isEnabled {
                KeyChoice(label: L10n.text("settings.style"), options: OverlayStyle.allCases.map { ($0, $0.label) },
                          selection: Binding(get: { overlay.style }, set: { style in
                              var next = overlay
                              next.style = style
                              content.setOverlayOptions(next)
                          }), arrangement: .stretch)
                KeyChoice(label: L10n.text("settings.corner"), options: OverlayCorner.allCases.map { (Optional($0), $0.label) },
                          selection: Binding(get: { overlay.preset }, set: { corner in
                              if let corner { content.setOverlayOptions(overlay.pinned(to: corner)) }
                          }), arrangement: L10n.language == .en ? .wrap : .stretch, help: { $0?.fullLabel ?? "" })
            }
            HStack {
                KeyToggle(title: L10n.text("settings.sound"), isOn: Binding(get: { screen.soundEnabled }, set: content.setSoundEnabled))
                    .accessibilityIdentifier("aistats.soundEffects")
                KeyToggle(title: L10n.text("settings.crt"), isOn: Binding(get: { screen.crtEffectEnabled }, set: content.setCRTEffectEnabled))
                    .accessibilityIdentifier("aistats.crtEffect")
            }
        }
    }

    private func launchAtLoginToggle(_ login: LaunchAtLoginState) -> some View {
        KeyToggle(
            title: L10n.text("settings.login"),
            isOn: Binding(get: { login.isEnabled }, set: content.setLaunchAtLogin),
            disabled: login.busy
        )
        .accessibilityIdentifier("aistats.launchAtLogin")
        .help(L10n.text("login.help"))
    }

    private var quitButton: some View {
        Button { NSApp.terminate(nil) } label: {
            HStack(spacing: S.iconGap) {
                Text(L10n.text("action.quit"))
                Text("⌘Q").font(Theme.TypeRole.data.font).accessibilityHidden(true)
            }
        }
        .buttonStyle(PanelButtonStyle(focused: focus == .quit))
        .focusEffectDisabled()
        .focused($focus, equals: .quit)
        .keyboardShortcut("q")
    }

    private func heading(_ latin: String, _ title: String) -> some View { content.heading(latin, title) }

    private func instrument(_ title: String, role: Theme.TypeRole = .instrument, color: Ink = .muted) -> some View {
        content.instrument(title, role: role, color: color)
    }

    private var warnings: some View {
        VStack(alignment: .leading, spacing: S.rowGap) {
            content.artwork(.hazard, .hazard)
                .frame(height: S.hazardHeight)
            ForEach(data.warnings, id: \.symbol) { warning in
                HStack(alignment: .top, spacing: S.iconGap) {
                    Glyph(symbol: warning.symbol, color: .amber, size: S.warningGlyph)
                    Text(warning.text).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(Theme.TypeRole.body.font)
        .padding(S.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { CardSurface(outline: .amber, opacity: 1) }
        .background {
            if !content.theme.options.increaseContrast {
                content.artwork(.warning, .warning).padding(-FX.warningOffset)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("fault.warning"))
    }

    private func inspector(_ metric: MetricDisplay) -> some View {
        let id = selection.metric
        let label = data.label(id)
        let context = data.hardwareContext(id)
        return VStack(alignment: .leading, spacing: S.rowGap) {
            HStack(spacing: S.sm) {
                instrument(label.tag == "BAT" ? "BATTERY" : label.tag, color: .cyan)
                Text(label.name).font(Theme.TypeRole.body.font)
                Spacer(minLength: 0)
                Text(verbatim: context).font(Theme.TypeRole.data.font)
                    .foregroundStyle(content.theme.detail)
                    .lineLimit(1).minimumScaleFactor(L10n.language == .en ? 0.8 : 1).truncationMode(.middle)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: S.md) {
                    primary(metric).fixedSize()
                    Spacer(minLength: 0)
                    if metric.detail != context {
                        detail(metric.detail).monospacedDigit().fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: S.xxs) {
                    primary(metric)
                    if metric.detail != context { detail(metric.detail).monospacedDigit() }
                }
            }
            ForEach(data.inspectorLines(id), id: \.self) { line in
                detail(line).monospacedDigit()
            }
            if metric.fraction != nil { track(id, metric) }
            if id == .cpu || id == .gpu { sparkline(id) }
        }
        .padding(S.cardInset)
        .background { CardSurface(outline: .cyan, opacity: FX.cyanOutline, glow: true) }
        .overlay { content.artwork(.reading(id), .edge(S.cardChamfer)) }
        .overlay { brackets(0) }
    }

    private func primary(_ metric: MetricDisplay) -> some View {
        Text(verbatim: metric.reading)
            .font((metric.reading.hasSuffix("%") ? Theme.TypeRole.cpu : .reading).font)
            .monospacedDigit()
            .foregroundStyle(!metric.available ? content.theme.detail : (metric.warning ? Ink.amber : .yellow).color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func sparkline(_ id: MetricID) -> some View {
        let gpu = id == .gpu
        return VStack(spacing: S.xxs) {
            ZStack {
                Ink.ground.color
                if !content.theme.options.reduceMotion && (gpu ? screen.gpuHistory : screen.cpuHistory).count >= 2 {
                    content.artwork(.chartScan, .chartMask)
                }
                SwiftalHistoryChartView(history: gpu ? screen.gpuHistory : screen.cpuHistory)
            }
            .frame(height: S.plotHeight)
            HStack {
                detail(L10n.text("chart.start"))
                Spacer()
                detail(L10n.text("chart.now"))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(gpu ? L10n.text("chart.gpu") : L10n.text("chart.cpu"))
    }

    private func detail(_ value: String) -> some View {
        Text(value).font(Theme.TypeRole.body.font).foregroundStyle(content.theme.detail)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func track(_ id: MetricID, _ metric: MetricDisplay) -> some View {
        content.artwork(.segment(id), .segments(metric.warning ? .amber : .cyan, metric.available))
            .frame(height: S.slotHeight)
    }

    private func brackets(_ group: Int) -> some View { content.brackets(group) }

    private var agents: some View {
        VStack(alignment: .leading, spacing: S.rowGap) {
            HStack(alignment: .bottom, spacing: S.md) {
                heading("// AGENTS", L10n.text("section.agents")).layoutPriority(1)
                Spacer(minLength: 0)
                detail(screen.agents.isEmpty ? L10n.text("agent.idle") : L10n.text("agent.active", screen.agents.count))
            }
            VStack(alignment: .leading, spacing: S.rowGap) {
                ForEach(AgentTarget.allCases, id: \.self) { target in
                    let row = data.agentRows[target]!
                    AgentRowView(content: content, target: target, row: row.registration,
                                 sessions: row.sessions, focus: $focus)
                }
            }
            .padding(S.cardInset)
            .background { CardSurface() }
            .overlay { brackets(2) }
        }
    }

    private var clients: some View {
        let others = screen.otherClients
        return VStack(alignment: .leading, spacing: S.rowGap) {
            heading("// CLIENTS", L10n.text("section.clients"))
            ForEach(others.prefix(4), id: \.name) { client in
                HStack(spacing: S.iconGap) {
                    Glyph(symbol: "diamond.fill", color: .green)
                    Text(client.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    detail(L10n.text("client.sessions", client.count))
                }
                .accessibilityElement(children: .combine)
            }
            if others.count > 4 { detail(L10n.text("client.more", others.count - 4)) }
        }
        .font(Theme.TypeRole.body.font)
    }

    private var calls: some View {
        VStack(alignment: .leading, spacing: S.rowGap) {
            heading("// CALLS", L10n.text("section.calls"))
            ForEach(screen.recentCalls) { call in
                HStack(alignment: .firstTextBaseline, spacing: S.iconGap) {
                    Text(call.date.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: L10n.locale)))
                        .font(Theme.TypeRole.data.font)
                        .foregroundStyle(content.theme.detail)
                    Text(call.agent).foregroundStyle(Ink.magenta.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: S.xxs)
                    detail(Self.toolLabel(call))
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(Theme.TypeRole.body.font)
    }

    private func recording(_ error: String) -> some View {
        HStack(alignment: .top, spacing: S.iconGap) {
            Glyph(symbol: "exclamationmark.triangle", color: .amber, size: S.warningGlyph)
            Text(L10n.text("calls.error", error))
                .font(Theme.TypeRole.body.font)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(S.cardInset)
        .background { CardSurface(outline: .amber, opacity: 1) }
    }
    static func toolLabel(_ call: ActivityStore.Call) -> String {
        let detail = call.detail ?? ""
        switch call.tool {
        case "get_system_stats": return L10n.text("calls.stats")
        case "get_top_processes":
            let parts = detail.split(separator: " ")
            let by = parts.first == "memory" ? L10n.text("metric.memory") : "CPU"
            guard parts.count > 1 else { return L10n.text("calls.topDefault", by) }
            return L10n.text("calls.top", parts[1], by)
        case "get_stats_history":
            let range = detail.replacingOccurrences(of: "m", with: L10n.text("time.minuteUnit"))
            return L10n.text("calls.history", range)
        case "diagnose_system": return detail == "heavy_work" ? L10n.text("calls.preflight") : L10n.text("calls.diagnose")
        case "find_processes": return L10n.text("calls.find")
        case "track_processes":
            if detail.hasPrefix("start") { return L10n.text("calls.start") }
            switch detail {
            case "status": return L10n.text("calls.status")
            case "stop": return L10n.text("calls.stop")
            case "list": return L10n.text("calls.list")
            default: return L10n.text("calls.track")
            }
        case "wait_for":
            switch detail {
            case "cpu_idle": return L10n.text("calls.idle")
            case "process_exit": return L10n.text("calls.exit")
            case "memory_pressure_normal": return L10n.text("calls.memory")
            default: return L10n.text("calls.wait")
            }
        case "get_environment": return L10n.text("calls.environment")
        default: return call.tool
        }
    }
}

struct Glyph: View {
    let symbol: String
    let color: Ink
    var size = S.statusGlyph

    var body: some View {
        Image(systemName: symbol)
            .resizable().scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(color.color)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

// AppKit drawing surfaces are outside the texture sampled by layerEffect.
private struct PanelArtwork: View, Equatable {
    let cell: FrameCell
    let artwork: Artwork
    let decoration: DecorationContext
    @Environment(\.panelCRTActive) private var active

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.cell === rhs.cell && lhs.artwork == rhs.artwork && lhs.decoration.exposure === rhs.decoration.exposure
    }

    var body: some View {
        if active && !decoration.usesCanvas {
            AnimatedCanvas(cell: cell, artwork: artwork, decoration: decoration)
        } else {
            MotionArtwork(cell: cell, artwork: artwork, decoration: decoration)
        }
    }

    private struct AnimatedCanvas: View {
        @ObservedObject var cell: FrameCell
        let artwork: Artwork
        let decoration: DecorationContext
        @Environment(\.panelTheme) private var theme

        var body: some View {
            let frame = artwork.visibleFrame(cell.frame)
            Canvas { context, size in
                context.withCGContext { cg in
                    if decoration.draw(artwork, effect: cell.id, event: "Effect draw", paint: {
                        artwork.draw(cg, size, frame: frame, options: theme.options)
                    }) {
                        cell.recordDraw(frame)
                    }
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

struct InstrumentLabel: View, Equatable {
    let layout: InstrumentLayout
    let color: Ink
    let boot: FrameCell
    let decoration: DecorationContext
    @Environment(\.panelTheme) private var theme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layout == rhs.layout && lhs.color == rhs.color && lhs.boot === rhs.boot
            && lhs.decoration.exposure === rhs.decoration.exposure
    }

    var body: some View {
        let ink = theme.options.increaseContrast && color == .muted ? Ink.text : color
        PanelArtwork(cell: boot, artwork: .label(layout, ink), decoration: decoration)
            .equatable()
            .frame(width: layout.width, height: layout.height)
            .accessibilityRepresentation { Text(verbatim: layout.title) }
    }
}

final class InstrumentLayout: Equatable {
    private struct GlyphLine {
        let line: CTLine
        let width: CGFloat

        init(_ character: Character, font: NSFont) {
            line = CTLineCreateWithAttributedString(NSAttributedString(
                string: String(character), attributes: [
                    .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
                ]))
            width = CTLineGetTypographicBounds(line, nil, nil, nil)
        }
    }

    private struct Cell {
        let glyph: GlyphLine
        let character: Character
        let letter: Int
        let width: CGFloat
    }

    let title: String
    let width: CGFloat
    let height: CGFloat
    private let baseline: CGFloat
    private let cells: [Cell]
    private let glyphs: [Character: GlyphLine]
    private let spacing: CGFloat

    private static let pools = Dictionary(uniqueKeysWithValues: [Theme.TypeRole.wordmark, .instrument].map { role in
        let font = role.nsFont
        let glyphs = Dictionary(uniqueKeysWithValues: MotionMath.glyphPool.map { ($0, GlyphLine($0, font: font)) })
        return (role, glyphs)
    })
    private static let known = Dictionary(uniqueKeysWithValues:
        ["AISTATS", "// SYSTEM", "// PROCESSES", "// ORPHANS", "// AGENTS", "// CLIENTS", "// CALLS", "CPU", "GPU", "PWR", "MEM", "DISK", "NET", "BATTERY"]
            .map { ($0, InstrumentLayout($0, role: $0 == "AISTATS" ? .wordmark : .instrument)) })

    static func named(_ title: String, role: Theme.TypeRole) -> InstrumentLayout {
        known[title] ?? InstrumentLayout(title, role: role)
    }

    static func == (lhs: InstrumentLayout, rhs: InstrumentLayout) -> Bool { lhs === rhs }

    private init(_ title: String, role: Theme.TypeRole) {
        self.title = title
        let font = role.nsFont
        let pool = Self.pools[role] ?? [:]
        glyphs = pool
        let widest = pool.values.map(\.width).max() ?? 0
        let tracking = role.tracking
        spacing = tracking
        var letter = 0
        cells = title.map { glyph in
            let line = GlyphLine(glyph, font: font)
            if glyph == "/" || glyph == " " {
                return Cell(glyph: line, character: glyph, letter: 0, width: line.width + tracking)
            }
            letter += 1
            return Cell(glyph: line, character: glyph, letter: letter, width: max(line.width, widest) + tracking)
        }
        width = cells.reduce(0) { $0 + $1.width }
        height = ceil(font.ascender - font.descender + font.leading)
        baseline = (height + font.ascender + font.descender) / 2
    }

    func visibleFrame(_ frame: EffectFrame) -> EffectFrame {
        guard case .boot(let elapsed, let titles) = frame, titles.contains(title),
              elapsed < Double(cells.last?.letter ?? 0) * Motion.letterDeadline else { return .none }
        return frame
    }

    func draw(_ context: CGContext, color: CGColor, frame: EffectFrame) {
        let elapsed = frame.elapsed ?? Motion.decode
        context.translateBy(x: 0, y: baseline)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.setFillColor(color)
        var x: CGFloat = 0
        for cell in cells {
            let character = MotionMath.decode(cell.character, letter: cell.letter, elapsed: elapsed)
            let glyph = character == cell.character ? cell.glyph : glyphs[character] ?? cell.glyph
            context.textPosition = CGPoint(x: x + (cell.width - spacing - glyph.width) / 2, y: 0)
            CTLineDraw(glyph.line, context)
            x += cell.width
        }
    }
}

private struct AgentRowView: View {
    let content: PanelContent
    let target: AgentTarget
    let row: AppModel.AgentRow
    let sessions: Int
    @FocusState.Binding var focus: PanelFocus?
    @Environment(\.panelTheme) private var theme

    private var stateHelp: String {
        [row.state?.detail, row.cliPath.map { L10n.text("agent.command", $0) }].compactMap { $0 }.joined(separator: "\n")
    }

    private var state: String {
        guard let state = row.state else { return L10n.text("agent.checking") }
        return AppModel.stateLabel(state) + (sessions > 0 ? L10n.text("agent.sessions", sessions) : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: S.xxs) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: S.xs) {
                    status.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: S.xxs)
                    actions.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: S.xxs) {
                    status
                    actions.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            if let operation = row.operation, row.state != nil {
                Text(operation).foregroundStyle(theme.detail)
                    .padding(.leading, S.iconGap)
            }
            if let message = row.message {
                HStack(alignment: .top, spacing: S.iconGap) {
                    Glyph(symbol: row.messageIsError ? "xmark.square" : "checkmark", color: row.messageIsError ? .magenta : .green)
                    Text(message)
                        .foregroundStyle(row.messageIsError ? Ink.magenta.color : theme.detail)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .help(row.messageDetail ?? "")
                }
                .padding(.horizontal, S.xs)
            }
        }
        .font(Theme.TypeRole.body.font)
        .background {
            Chamfer(cut: S.smallChamfer).strokeBorder((theme.options.increaseContrast ? Ink.focus.color : Ink.muted.color.opacity(FX.inactiveOutline)),
                                                      lineWidth: theme.boundary)
                .padding(-S.xxs)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
        .overlay { content.artwork(.result(target), .edge(S.smallChamfer)).padding(-S.xxs) }
        .accessibilityElement(children: .contain)
    }

    private var status: some View {
        HStack(alignment: .firstTextBaseline, spacing: S.iconGap) {
            stateGlyph
            VStack(alignment: .leading, spacing: S.xxs) {
                Text(target.displayName)
                Text(state).foregroundStyle(theme.detail)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(stateHelp)
            }
        }
        .padding(S.xs)
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .row(target))
        .overlay {
            if focus == .row(target) {
                Chamfer(cut: S.smallChamfer).strokeBorder(Ink.focus.color, lineWidth: S.focusStroke)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private var stateGlyph: some View {
        if row.busy || row.state == nil {
            content.artwork(.busy(target), .busy)
                .frame(width: FX.busyGlyph, height: FX.busyGlyph)
        } else {
            switch row.state {
            case .installed?: Glyph(symbol: sessions > 0 ? "diamond.fill" : "diamond", color: sessions > 0 ? .green : .cyan)
            case .notInstalled?: Glyph(symbol: "circle", color: .muted)
            case .agentNotFound?: Glyph(symbol: "minus.square", color: .muted)
            case .pathUpdateNeeded?, .nameConflict?, .checkFailed?:
                Glyph(symbol: "exclamationmark.triangle", color: .amber)
            case nil: EmptyView()
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if !row.busy {
            switch row.state {
            case .notInstalled?:
                button(L10n.text("agent.connect"), kind: .primary) { content.perform(.connect, target) }
            case .installed?:
                button(L10n.text("agent.disconnect"), kind: .destructive) { content.perform(.disconnect, target) }
            case .pathUpdateNeeded?:
                HStack(spacing: S.xxs) {
                    button(L10n.text("agent.reconnect"), kind: .primary, help: L10n.text("agent.pathHelp")) {
                        content.perform(.connect, target)
                    }
                    button(L10n.text("agent.disconnect"), kind: .destructive) { content.perform(.disconnect, target) }
                }
            case .checkFailed?:
                button(L10n.text("agent.retry"), action: content.refreshRegistrations)
            case .nameConflict?:
                button(L10n.text("agent.replace"), help: L10n.text("agent.replaceHelp")) {
                    content.confirm(target)
                }
            default: EmptyView()
            }
        }
    }

    private func button(_ label: String, kind: PanelButtonKind = .secondary, help: String = "",
                        action: @escaping () -> Void) -> some View {
        let id = PanelFocus.action(target, label)
        return Button(label, action: action)
            .buttonStyle(PanelButtonStyle(kind: kind, focused: focus == id))
            .focusEffectDisabled()
            .focused($focus, equals: id)
            .help(help)
    }
}

private struct CommitMarker: NSViewRepresentable {
    let decoration: DecorationContext
    let revision: UInt64

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        view.decoration = decoration
        if view.revision != revision {
            view.revision = revision
            view.needsDisplay = true
        }
    }

    final class Marker: NSView {
        var decoration: DecorationContext?
        var revision: UInt64?

        override func draw(_ rect: NSRect) {
            guard let decoration, decoration.exposure.isCurrent else { return }
            PanelTrace.event("Render commit", decoration.host, revision.map(String.init) ?? "")
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
