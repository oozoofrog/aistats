import Foundation
import CydeckCore
import Swiftal

extension PanelFocus {
    var id: String {
        switch self {
        case .row(let target): "agent.row." + target.rawValue
        case .action(let target, _): "agent.action." + target.rawValue
        case .orphan(let pid, let token): "orphan.\(pid).\(token)"
        case .process(let pid, let token): "process.\(pid).\(token)"
        case .metric(let metric): "metric." + metric.rawValue
        case .anatomyMode(let mode): "panel.mode." + mode.rawValue
        case .implant(let slot): "implant." + slot.rawValue
        case .menuBarToggle: "panel.settings"
        case .starGitHub: "panel.githubStar"
        case .quit: "panel.quit"
        }
    }
}

extension SwiftalMainPanelView {
    private var screen: ScreenSnapshot { state.data.screen }
    private var width: Float { state.contentWidth }

    func control(_ id: String, _ title: String, _ w: Float, label: String? = nil,
                         value: String? = nil, help: String? = nil, checked: Bool? = nil,
                         choice: Bool = false, enabled: Bool = true, ink: Ink = .cyan,
                         action: @escaping @Sendable () -> Void) -> AnySwiftalView {
        let selected = checked == true
        let color: Ink = enabled ? ink : .muted
        let prefix = choice || checked == nil ? "" : selected ? "☑ " : "☐ "
        let role: AccessibilityRole = choice ? .radioButton : checked == nil ? .button : .checkBox
        if state.isHistoryScreen {
            return HistorySheet.control(id, title, w, label: label ?? title, value: value, help: help,
                                        role: role, selected: selected, enabled: enabled, options: state.theme.options,
                                        destructive: ink == .danger, action: action)
        }
        return AnySwiftalView(Canvas { frame, out in
            out.fitted(prefix + title, Rect2D(x: frame.x + 3, y: frame.y + 5, width: w - 6, height: 16),
                       FontSpec(size: 11, weight: .semibold), (selected ? Ink.ground : color).rgba, alignment: .center)
        }.frame(width: w, height: 26)
            .background((selected ? color : Ink.surface).rgba)
            .chamfer(5, border: color.rgba, borderWidth: Float(state.theme.boundary))
            .focusable(id: id, action: enabled ? action : nil).cursor(.pointingHand)
            .accessibility(identifier: id, label: label ?? title, value: value, help: help, role: role,
                           isSelected: selected, isEnabled: enabled)
            .proximityFocus(id: id, ink: color.rgba, cut: 5, options: state.theme.options))
    }

    private func heading(_ tag: String, _ key: String) -> some SwiftalView {
        let title = L10n.text(key)
        return Text("// " + tag + "  " + title).font(FontSpec(size: 12, weight: .bold))
            .foregroundColor(Ink.magenta.rgba).accessibility(identifier: key, label: title, role: .header)
    }

    private func message(_ text: String, _ id: String, ink: Ink = .text, help: String? = nil) -> some SwiftalView {
        Text(text).font(FontSpec(size: 12)).foregroundColor(state.isHistoryScreen ? HistorySheet.inkColor(ink) : ink.rgba)
            .frame(width: width, alignment: .leading)
            .accessibility(identifier: id, label: text, help: help, role: .staticText)
    }

    var registrations: some SwiftalView {
        VStack(alignment: .leading, spacing: 6) {
            heading("AGENTS", "section.agents")
            message(screen.agents.isEmpty ? L10n.text("agent.idle") : L10n.text("agent.active", screen.agents.count),
                    "agent.sessions", ink: .cyan)
            AgentTarget.allCases.map { target in
                registration(target, state.data.agentPresentation(target))
            }
        }
    }

    private func registration(_ target: AgentTarget, _ row: PanelAgentPresentation) -> some SwiftalView {
        let id = PanelFocus.row(target).id
        let status = row.status
        let help = row.help
        let busy = row.busy
        let share = row.share
        let result: Ink = row.messageIsError ? .magenta : .green
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if busy {
                    Canvas { frame, out in
                        out.effect(state.effect(.pulse, period: Motion.busy), in: frame, color: Ink.yellow.rgba)
                    }.frame(width: 10, height: 10)
                }
                Text(target.displayName).font(FontSpec(size: 12, weight: .bold)).foregroundColor(Ink.yellow.rgba)
                Spacer()
                if !busy { agentActions(target, row) }
            }.frame(width: width - 16, height: 26)
            HStack(alignment: .top, spacing: 4) {
                Text([status, row.operation].compactMap { $0 }.joined(separator: " · "))
                    .font(FontSpec(size: 12)).foregroundColor(Ink.text.rgba)
                    .frame(width: width - 16 - (share.map { Self.agentTraceWidth($0.cpu) + 4 } ?? 0), alignment: .leading)
                    .focusable(id: id)
                    .accessibility(identifier: id, label: target.displayName, value: row.operation ?? status, help: help, role: .group)
                if let share { traceChip(target, share) }
            }
            if let text = row.message {
                Text((row.messageIsError ? "× " : "✓ ") + text).font(FontSpec(size: 12))
                    .foregroundColor(result.rgba).frame(width: width - 16, alignment: .leading)
                    .accessibility(identifier: id + ".result", label: text, help: row.messageDetail, role: .staticText)
            }
        }.padding(horizontal: 8, vertical: 6)
            .background(Ink.surface.rgba)
            .chamfer(7, border: (row.message == nil ? Ink.muted : result).rgba, borderWidth: Float(state.theme.boundary))
            .overlay {
                if state.animated, let epoch = state.resultEpochs[target] {
                    Canvas { f, out in
                        let pulse = GPUEffectDescriptor(kind: .pulse, speed: 4, startTime: epoch,
                                                        duration: Float(Motion.resultRise + Motion.resultDecay))
                        out.effect(pulse, in: Rect2D(x: f.x, y: f.y, width: 3, height: f.height), color: result.rgba)
                    }
                }
            }
            .proximityFocus(id: id, ink: (row.message == nil ? Ink.cyan : result).rgba, cut: 7, options: state.theme.options)
    }

    /// `L3`: `▸ TRACE · 48.2%` — opens `Z1/TRACE` filtered to the agent's busiest session.
    private static let agentTraceFont = FontSpec(size: 11, weight: .semibold, monospacedDigits: true)

    /// `48.2%`, or `148%` from 100 % up, so the chip stays compact on a busy multi-core agent.
    static func agentTraceValue(_ cpu: Double) -> String {
        String(format: cpu >= 100 ? "%.0f%%" : "%.1f%%", cpu)
    }

    /// Sized from the measured label, so the value is never truncated.
    static func agentTraceWidth(_ cpu: Double) -> Float {
        let measured = CoreTextMeasurer.shared.measure("▸ TRACE · " + agentTraceValue(cpu), font: agentTraceFont).width
        return (measured + 16).rounded(.up)
    }

    private func traceChip(_ target: AgentTarget, _ share: (sessions: Int, cpu: Double)) -> some SwiftalView {
        let id = "agent.trace." + target.rawValue
        let focused = state.focusedID == id
        let value = Self.agentTraceValue(share.cpu)
        return Canvas { f, out in
            out.chamferRect(f, cut: 4, fill: Ink.ground.rgba, border: focused ? Ink.focus.rgba : Ink.cyan.rgba,
                            borderWidth: focused ? 2 : Float(state.theme.boundary))
            out.fitted("▸ TRACE · " + value, Rect2D(x: f.x + 3, y: f.y + 5, width: f.width - 6, height: 16),
                       Self.agentTraceFont, Ink.cyan.rgba, alignment: .center)
        }
        .frame(width: Self.agentTraceWidth(share.cpu), height: 26)
        .onTap { actions.onTraceAgent(target) }
        .focusable(id: id, action: { actions.onTraceAgent(target) })
        .cursor(.pointingHand)
        .accessibility(identifier: id, label: L10n.text("agent.traceLabel", target.displayName, value, share.sessions),
                       help: L10n.text("rail.help"), role: .button)
        .proximityFocus(id: id, ink: Ink.cyan.rgba, cut: 4, options: state.theme.options)
    }

    @Swiftal.ViewBuilder private func agentActions(_ target: AgentTarget, _ row: PanelAgentPresentation) -> some SwiftalView {
        switch row.state {
        case .notInstalled?:
            agentButton(target, "agent.connect") { actions.perform(.connect, target) }
        case .installed?:
            agentButton(target, "agent.disconnect", ink: .danger) { actions.perform(.disconnect, target) }
        case .pathUpdateNeeded?:
            agentButton(target, "agent.reconnect", help: L10n.text("agent.pathHelp")) { actions.perform(.connect, target) }
            agentButton(target, "agent.disconnect", suffix: ".remove", ink: .danger) { actions.perform(.disconnect, target) }
        case .checkFailed?:
            agentButton(target, "agent.retry", action: actions.refreshRegistrations)
        case .nameConflict?:
            agentButton(target, "agent.replace", ink: .amber, help: L10n.text("agent.replaceHelp")) { actions.confirm(target) }
        default: EmptyView()
        }
    }

    private func agentButton(_ target: AgentTarget, _ key: String, suffix: String = "", ink: Ink = .cyan,
                             help: String? = nil, action: @escaping @Sendable () -> Void) -> AnySwiftalView {
        let title = L10n.text(key)
        return control(PanelFocus.action(target, title).id + suffix, title, 80,
                       label: target.displayName + ", " + title, help: help, ink: ink, action: action)
    }

    var activity: some SwiftalView {
        let others = screen.otherClients
        return VStack(alignment: .leading, spacing: 6) {
            if !others.isEmpty {
                heading("CLIENTS", "section.clients")
                others.prefix(4).map { client in
                    message("◆ " + client.name + " · " + L10n.text("client.sessions", client.count), "client." + client.name)
                }
                if others.count > 4 { message(L10n.text("client.more", others.count - 4), "client.more") }
            }
            if !screen.recentCalls.isEmpty {
                heading("CALLS", "section.calls")
                state.data.visibleCalls.enumerated().map { index, call in
                    let time = call.date.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: L10n.locale))
                    return message(time + "  " + call.agent + " · " + PanelView.toolLabel(call), "call.\(index)")
                }
            }
            if let error = screen.recordingError { message(L10n.text("calls.error", error), "calls.error", ink: .amber) }
        }
    }

    /// `CFG` utility sheet body (`⌘,`): every display and app setting on one focal plane.
    var settings: some SwiftalView {
        let options = screen.menuBarOptions
        let summary = options.summaryText + L10n.text(screen.soundEnabled ? "settings.soundOn" : "settings.soundOff")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                heading("CFG", "settings.menu").frame(width: width - 64, alignment: .leading)
                Text("⌘,  Esc", lineLimit: 1).font(FontSpec(family: "JetBrainsMono-Regular", size: 10))
                    .foregroundColor(Ink.muted.rgba).frame(width: 64, alignment: .trailing)
            }.frame(width: width)
            message(summary, "settings.summary", ink: .cyan)
            themeChoice
            settingsDrawer(options)
        }
    }

    var themeChoice: some SwiftalView {
        let label = L10n.text("settings.panelTheme")
        return HStack(spacing: 4) {
            Text(label).font(FontSpec(size: 12, weight: .medium))
                .foregroundColor(state.isHistoryScreen ? HistoryMechanism.ivory : Ink.text.rgba)
                .frame(width: width - 174, alignment: .leading)
            for theme in PanelAppearance.allCases {
                control("cydeck.theme." + theme.rawValue, theme.title, 83, label: label + ", " + theme.title,
                        checked: screen.panelAppearance == theme, choice: true) { actions.setAppearance(theme) }
            }
        }
    }

    func settingsDrawer(_ options: MenuBarOptions) -> some SwiftalView {
        let login = screen.launchAtLogin
        return VStack(alignment: .leading, spacing: state.isHistoryScreen ? 10 : 6) {
            if state.isHistoryScreen { settingsHeading("settings.menu") }
            HStack(spacing: 3) {
                for metric in MenuBarMetric.allCases {
                    control("cydeck.menuBar." + metric.rawValue, metric.tag, (width - 12) / 5,
                            checked: options.metrics.contains(metric)) { actions.setMenuBarOptions(options.toggling(metric)) }
                }
            }
            if state.isHistoryScreen { settingsHeading("settings.hud") }
            overlaySettings
            if state.isHistoryScreen { settingsHeading("settings.behavior") }
            HStack(spacing: 4) {
                control("cydeck.crtEffect", L10n.text("settings.crt"), (width - 4) / 2, checked: screen.crtEffectEnabled) {
                    actions.setCRT(!screen.crtEffectEnabled)
                }
                control("cydeck.soundEffects", L10n.text("settings.sound"), (width - 4) / 2, checked: screen.soundEnabled) {
                    actions.setSound(!screen.soundEnabled)
                }
            }
            iceShieldRow
            control("cydeck.launchAtLogin", L10n.text("settings.login"), width, help: L10n.text("login.help"),
                    checked: login.isEnabled, enabled: !login.busy) { actions.onSetLaunchAtLogin(!login.isEnabled) }
            if let text = login.message { message(text, "login.message", ink: login.messageIsError ? .magenta : .amber) }
            if login.offerSettings {
                control("cydeck.loginSettings", L10n.text("login.settings"), width, action: actions.openLoginItemsSettings)
            }
        }
    }

    /// `ICE Shield` (`ICE 완충`): four segments setting how much raw overload VFX passes through the deck's ICE.
    /// Telemetry (fault colors, numbers, `PSY`, `Z0 SYS` score, the inspector cause line) is never filtered.
    private var iceShieldRow: some SwiftalView {
        let current = screen.iceShield
        let title = L10n.text("settings.ice")
        let help = L10n.text("settings.iceHelp")
        return VStack(alignment: .leading, spacing: 3) {
            settingsCaption("settings.ice", help: help)
            HStack(spacing: 4) {
                for level in ICEShieldLevel.allCases {
                    control("cydeck.ice." + level.rawValue, level.title, (width - 12) / 4,
                            label: title + ", " + level.title, help: help, checked: level == current, choice: true) {
                        actions.setICEShield(level)
                    }
                }
            }
        }
    }

    private var overlaySettings: some SwiftalView {
        let overlay = screen.overlayOptions
        let half = (width - 4) / 2
        // The compact HUD is always draggable (drag ≥ 4 pt moves, a click expands): no Move/Lock mode.
        return VStack(spacing: 6) {
            control("cydeck.overlayHUD", L10n.text(state.isHistoryScreen ? "settings.deviceHUD" : "settings.hud"), width, checked: overlay.isEnabled) {
                var next = overlay
                next.isEnabled.toggle()
                actions.setOverlayOptions(next)
            }
            if overlay.isEnabled {
                if !state.isHistoryScreen {
                    HStack(spacing: 4) {
                        for style in OverlayStyle.allCases {
                            // Minimal uses the existing strip layout and its persisted raw value.
                            let title = style == .strip ? L10n.text("style.minimal") : style.label
                            control("cydeck.overlayStyle." + style.rawValue, title, half,
                                    label: L10n.text("settings.style") + ", " + title,
                                    checked: style == overlay.style, choice: true) {
                                var next = overlay
                                next.style = style
                                actions.setOverlayOptions(next)
                            }
                        }
                    }
                }
                surfaceLockRow(overlay)
                if state.isHistoryScreen { settingsCaption("settings.corner") }
                // Four columns only when every corner label fits a quarter of this panel at full size
                // (short CJK labels); longer European labels take two columns.
                let corners = OverlayCorner.allCases
                let quarter = (width + 4) / 4 - 4 - 6
                let columns = corners.allSatisfy {
                    CoreTextMeasurer.shared.measure($0.label, font: FontSpec(size: 11, weight: .semibold)).width <= quarter
                } ? 4 : 2
                stride(from: 0, to: corners.count, by: columns).map { start in
                    HStack(spacing: 4) {
                        corners.dropFirst(start).prefix(columns).map { corner in
                            control("cydeck.overlayCorner." + corner.rawValue, corner.label,
                                    (width + 4) / Float(columns) - 4,
                                    label: L10n.text("settings.corner") + ", " + corner.fullLabel, help: corner.fullLabel,
                                    checked: overlay.preset == corner, choice: true) {
                                actions.setOverlayOptions(overlay.pinned(to: corner))
                            }
                        }
                    }
                }
            }
        }
    }

    private func settingsCaption(_ key: String, help: String? = nil) -> some SwiftalView {
        let title = L10n.text(key)
        return Text(title, lineLimit: 1).font(FontSpec(size: 11, weight: .bold))
            .foregroundColor(state.isHistoryScreen ? HistoryMechanism.ivory : Ink.cyan.rgba)
            .frame(width: width, height: 14, alignment: .leading)
            .accessibility(identifier: key, label: title, help: help, role: .header)
    }

    private func surfaceLockRow(_ overlay: OverlayHUDOptions) -> some SwiftalView {
        let title = L10n.text("settings.surfaceLock")
        let help = L10n.text("settings.surfaceLockHelp")
        let segW = (width - 8) / 3
        return VStack(alignment: .leading, spacing: 3) {
            settingsCaption("settings.surfaceLock", help: help)
            HStack(spacing: 4) {
                for lock in DeckSurfaceLock.allCases {
                    control("cydeck.surfaceLock." + lock.rawValue, lock.title, segW,
                            label: title + ", " + lock.title, help: help,
                            checked: lock == overlay.surfaceLock, choice: true) {
                        var next = overlay
                        next.surfaceLock = lock
                        actions.setOverlayOptions(next)
                    }
                }
            }
        }
    }

    /// Star button with an ink/border morph from the previous state and a one-shot GPU neon sweep on success.
    private func starControl(_ title: String, help: String, ink: Ink) -> some SwiftalView {
        let transitions = state.transitions
        let blend = SwiftalSharedComponents.clamp01(transitions.starBlend)
        let animated = state.animated
        return control(PanelFocus.starGitHub.id, title, 84, label: L10n.text("action.starLabel"), help: help,
                       ink: ink, action: actions.onStarGitHub)
            .overlay {
                Canvas { f, out in
                    guard !state.isHistoryScreen else { return }
                    if blend < 1, let from = transitions.starFromColor {
                        out.chamferRect(f, cut: 5, fill: .clear, border: from.opacity(1 - blend), borderWidth: 2)
                    }
                    if animated, let epoch = transitions.starFlashEpoch {
                        let sweep = GPUEffectDescriptor(kind: .pulse, speed: 4, startTime: epoch,
                                                        duration: Float(Motion.starFlash))
                        out.effect(sweep, in: f, color: ink.rgba.opacity(0.55), cornerRadius: 5)
                    }
                }
            }
    }

    var footer: some SwiftalView {
        let version = Bundle.main.bundleIdentifier == "com.oozoofrog.cydeck"
            ? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String : nil
        let status = screen.sample == nil ? L10n.text("metric.loading") : state.data.strain.tier.label
        let title = "Cydeck" + (version.map { " v" + $0 } ?? "") + " · " + status
        let starTitle: String
        let starHelp: String
        let starInk: Theme.Ink
        switch state.gitHubStarState {
        case .idle:
            starTitle = L10n.text("action.star")
            starHelp = L10n.text("action.starHelp")
            starInk = .yellow
        case .starring:
            starTitle = L10n.text("action.starring")
            starHelp = L10n.text("action.starHelp")
            starInk = .cyan
        case .starred:
            starTitle = L10n.text("action.starred")
            starHelp = L10n.text("action.starredHelp")
            starInk = .green
        }
        return HStack(spacing: 6) {
            Text(title).font(FontSpec(size: 11)).foregroundColor(state.isHistoryScreen ? HistoryMechanism.ivory : Ink.text.rgba)
                .accessibility(identifier: "panel.status", label: title, role: .staticText)
            Spacer()
            starControl(starTitle, help: starHelp, ink: starInk)
            control(PanelFocus.quit.id, L10n.text("action.quit") + (state.isHistoryScreen ? "" : "  ⌘Q"), 78, label: L10n.text("action.quit"),
                    ink: .danger, action: actions.onQuit)
        }.frame(width: width, height: state.isHistoryScreen ? 38 : Float(S.buttonHeight))
    }
}
