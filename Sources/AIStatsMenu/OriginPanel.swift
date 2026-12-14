import AppKit
import StatsCore
import SwiftUI
import UserNotifications
import os

extension OriginMetric {
    var label: String {
        switch self { case .cpu: return "CPU"; case .memory: return L10n.text("metric.memory"); case .disk: return L10n.text("metric.diskIO") }
    }
    var thresholdUnit: String {
        switch self { case .cpu: return "%"; case .memory: return "MiB"; case .disk: return "MiB/s" }
    }
    var defaultThreshold: Double { self == .memory ? 1024 : self == .disk ? 1 : 85 }
    /// Short chip title for the shared SORT rail.
    var tag: String {
        switch self { case .cpu: return "CPU"; case .memory: return "MEM"; case .disk: return "DISK" }
    }

    func reading(_ row: AgentSessions.Busy) -> String {
        switch self {
        case .cpu: return String(format: "%.1f%%", row.cpuPercent)
        case .memory: return Format.bytes(row.memoryBytes)
        case .disk: return Format.rate(row.diskBytesPerSecond ?? 0)
        }
    }
}

/// Why a process has no agent origin, in the words both the alert and the TRACE inspector use.
func originReasonText(_ reason: String?) -> String {
    switch reason {
    case "no_agent_ancestor": return L10n.text("origin.launchd")
    case "walk_limit": return L10n.text("origin.limit")
    default: return L10n.text("origin.unknown")
    }
}

extension AgentSessions.Busy {
    var originLabel: String {
        if let agentPid { return "\(agentName ?? L10n.text("agent.name")) (PID \(agentPid))" }
        return originReasonText(unattributed)
    }
}

struct OriginAlertRule: Equatable {
    let metric: OriginMetric
    let threshold: Double

    static var supportsNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    @MainActor static func requestPermission() async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized:
            return true
        case .notDetermined, .provisional:
            return try await center.requestAuthorization(options: [.alert])
        default:
            return false
        }
    }

    static func current(_ defaults: UserDefaults = .standard) -> Self? {
        guard defaults.bool(forKey: "originAlerts"),
              let metric = OriginMetric(rawValue: defaults.string(forKey: "originMetric") ?? "cpu") else { return nil }
        let stored = (defaults.object(forKey: "originThreshold." + metric.rawValue) as? NSNumber)?.doubleValue ?? metric.defaultThreshold
        // A value stored before the stepper (0, negative or out of range) is clamped, so the rule never turns off silently.
        let value = ThresholdStepper.clamp(stored, metric)
        return Self(metric: metric, threshold: metric == .cpu ? value : value * 1_048_576)
    }
}

// Confined to the serial sampler queue.
final class OriginCrossings: @unchecked Sendable {
    private var below: Set<Proc.Key> = []
    private var lastRule: OriginAlertRule?
    private var lastGeneration: UInt64?

    func crossed(processes: [ProcessUsage], rule: OriginAlertRule?, generation: UInt64?) -> [ProcessUsage] {
        if rule != lastRule || generation != lastGeneration { below.removeAll() }
        lastRule = rule
        lastGeneration = generation
        guard let rule, generation != nil else { return [] }
        var next: Set<Proc.Key> = []
        var crossings: [ProcessUsage] = []
        for row in processes {
            guard let token = row.startToken, let start = UInt64(token),
                  let value = OriginSnapshot.value(row, rule.metric) else { continue }
            let key = Proc.Key(pid: row.pid, start: start)
            if value < rule.threshold { next.insert(key) }
            else if below.contains(key) { crossings.append(row) }
        }
        below = next
        return crossings
    }
}

/// The TRACE tab of the process module: the ALERT strip above the origin tree and its inspector.
/// The sort metric belongs to the module header, so the alert binds to the same metric the tree sorts by.
struct OriginPanel: View {
    let tree: ProcessTree?
    let metric: OriginMetric
    let scale: ProcessScale
    var request: TraceRequest?
    var narrow = false
    /// Fixture state for the alert toggle, so a render does not depend on stored defaults.
    var alertsPin: Bool?
    @AppStorage("originAlerts") private var storedEnabled = false
    @State private var requesting = false
    @State private var message = ""
    @State private var offerSettings = false
    @Environment(\.panelTheme) private var theme

    private var enabled: Bool {
        get { alertsPin ?? storedEnabled }
        nonmutating set { storedEnabled = newValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: S.rowGap) {
            alertStrip
            if !message.isEmpty {
                HStack(alignment: .top, spacing: S.iconGap) {
                    Glyph(symbol: "exclamationmark.triangle", color: .amber)
                        .padding(.top, S.xxs)
                    Text(message).foregroundStyle(theme.detail).fixedSize(horizontal: false, vertical: true)
                }
                if offerSettings {
                    KeyButton(title: L10n.text("alerts.settings")) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.oozoofrog.aistats")!)
                    }
                }
            }
            if let tree {
                ProcessTreeView(tree: tree, metric: metric, scale: scale, request: request, narrow: narrow)
            } else {
                Text(L10n.text("origin.loading")).font(Theme.TypeRole.body.font).foregroundStyle(theme.detail)
            }
        }
    }

    private var alertStrip: some View {
        let alertToggle = KeyToggle(title: L10n.text("alerts.toggle"), isOn: Binding(get: { enabled }, set: toggle), disabled: requesting)
            .fixedSize()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: S.sm) {
                alertToggle
                Spacer(minLength: S.xs)
                threshold.fixedSize()
            }
            VStack(alignment: .leading, spacing: S.xs) {
                alertToggle
                threshold
            }
        }
        .font(Theme.TypeRole.body.font)
        .padding(.horizontal, S.sm).padding(.vertical, S.xs)
        .background {
            Chamfer(cut: S.xs).fill(Ink.ground.color.opacity(0.75))
                .overlay { Chamfer(cut: S.xs).strokeBorder(theme.options.increaseContrast ? Ink.focus.color : Ink.track.color, lineWidth: theme.boundary) }
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var threshold: some View {
        if enabled {
            ThresholdControl(metric: metric).id(metric)
        } else {
            Text(L10n.text("alerts.off", metric.label)).font(Theme.TypeRole.data.font).foregroundStyle(theme.detail)
        }
    }

    private func toggle(_ value: Bool) {
        message = ""
        offerSettings = false
        guard value else { enabled = false; return }
        guard OriginAlertRule.supportsNotifications else {
            message = L10n.text("alerts.openApp")
            return
        }
        ThresholdStepper.normalize(metric)
        requesting = true
        Task { @MainActor in
            defer { requesting = false }
            do {
                enabled = try await OriginAlertRule.requestPermission()
                if !enabled { message = L10n.text("alerts.allow"); offerSettings = true }
            } catch {
                let error = error as NSError
                Logger(subsystem: "com.oozoofrog.aistats", category: "notifications")
                    .error("requestAuthorization failed: \(error.domain, privacy: .public) \(error.code, privacy: .public)")
                message = L10n.text("alerts.permission")
                offerSettings = true
            }
        }
    }
}

/// Segmented choice that Tab reaches without macOS Keyboard Navigation; Left and Right change the selection.
struct KeyChoice<Value: Hashable>: View {
    enum Arrangement { case row, wrap, stretch }

    let label: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var activeInk = Ink.cyan
    var arrangement = Arrangement.row
    /// A danger count drawn after the title, with a glyph so it does not rely on color.
    var badge: (Value) -> Int? = { _ in nil }
    var help: (Value) -> String = { _ in "" }
    @FocusState private var focused: Bool
    @Environment(\.panelTheme) private var theme

    var body: some View {
        let layout = arrangement == .wrap ? AnyLayout(WrapLayout(spacing: S.xxs)) : AnyLayout(HStackLayout(spacing: S.xxs))
        layout {
            ForEach(options.indices, id: \.self) { i in
                chip(options[i])
            }
        }
        .padding(S.xxs)
        .focusable().focusEffectDisabled().focused($focused)
        .overlay {
            if focused {
                Chamfer(cut: S.smallChamfer).strokeBorder(Ink.focus.color, lineWidth: S.focusStroke)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard !options.isEmpty else { return .ignored }
            let i = options.firstIndex { $0.value == selection } ?? 0
            let next = options[press.key == .leftArrow ? max(0, i - 1) : min(options.count - 1, i + 1)].value
            if next != selection { selection = next }
            return .handled
        }
        .accessibilityRepresentation {
            Picker(label, selection: $selection) {
                ForEach(options.indices, id: \.self) { i in
                    let option = options[i]
                    Text(badge(option.value).map { L10n.text("alerts.count", option.title, $0) } ?? option.title).tag(option.value)
                }
            }.pickerStyle(.radioGroup)
        }
    }

    private func chip(_ option: (value: Value, title: String)) -> some View {
        let on = option.value == selection
        let stretch = arrangement == .stretch
        return HStack(spacing: S.xxs) {
            Text(option.title)
                .lineLimit(1)
                .minimumScaleFactor(stretch ? 0.8 : 1)
            if let count = badge(option.value) {
                HStack(spacing: 1) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 7, weight: .bold))
                    Text(verbatim: "\(count)").monospacedDigit()
                }
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(Ink.ground.color)
                .padding(.horizontal, S.xxs)
                .background(Chamfer(cut: 2).fill(Ink.danger.color))
                .fixedSize()
            }
        }
        .fixedSize(horizontal: !stretch, vertical: false)
        .padding(.horizontal, S.sm).padding(.vertical, stretch ? S.xs : S.xxs)
        .frame(maxWidth: stretch ? .infinity : nil)
        .foregroundStyle(on ? Ink.ground.color : Ink.text.color)
        .background(on ? activeInk.color : Ink.track.color, in: Chamfer(cut: S.xs))
        .overlay {
            if on && theme.options.increaseContrast {
                Chamfer(cut: S.xs).strokeBorder(Ink.focus.color, lineWidth: S.baseStroke).accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if selection != option.value { selection = option.value }; focused = true }
        .help(help(option.value))
        .id(option.value)
    }
}

/// Button that Tab reaches without macOS Keyboard Navigation; Space or Return activates it.
struct KeyButton: View {
    let title: String
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(title, action: action)
            .buttonStyle(PanelButtonStyle(kind: .secondary, focused: focused))
            .focusable().focusEffectDisabled().focused($focused)
            .onKeyPress(keys: [.space, .return]) { _ in action(); return .handled }
    }
}

/// Checkbox that Tab reaches without macOS Keyboard Navigation; Space toggles it.
struct KeyToggle: View {
    let title: String
    @Binding var isOn: Bool
    var disabled = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: S.xs) {
            Image(systemName: isOn ? "checkmark.square.fill" : "square")
                .foregroundStyle(isOn ? Ink.cyan.color : Ink.muted.color)
            Text(title)
        }
        .padding(S.xxs)
        .contentShape(Rectangle())
        .onTapGesture { if !disabled { focused = true; isOn.toggle() } }
        .focusable().focusEffectDisabled().focused($focused)
        .overlay {
            if focused {
                Chamfer(cut: S.smallChamfer).strokeBorder(Ink.focus.color, lineWidth: S.focusStroke)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .onKeyPress(.space) { guard !disabled else { return .ignored }; isOn.toggle(); return .handled }
        .opacity(disabled ? 0.5 : 1)
        .accessibilityRepresentation { Toggle(title, isOn: $isOn).disabled(disabled) }
    }
}

enum ThresholdStepper {
    static func key(_ metric: OriginMetric) -> String { "originThreshold." + metric.rawValue }

    /// One step, in the metric's threshold unit (% · MiB · MiB/s).
    static func step(_ metric: OriginMetric) -> Double {
        switch metric { case .cpu: return 5; case .memory: return 256; case .disk: return 1 }
    }

    static func range(_ metric: OriginMetric) -> ClosedRange<Double> {
        switch metric { case .cpu: return 5...1600; case .memory: return 256...65536; case .disk: return 1...1024 }
    }

    /// Always finite and > 0. A non-finite value falls back to the metric's default.
    static func clamp(_ value: Double, _ metric: OriginMetric) -> Double {
        let range = range(metric)
        guard value.isFinite else { return metric.defaultThreshold }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    static func stepped(_ value: Double, _ metric: OriginMetric, by steps: Int) -> Double {
        clamp(clamp(value, metric) + Double(steps) * step(metric), metric)
    }

    /// Writes back a stored value the stepper could not show, so the readout and the alert rule agree.
    static func normalize(_ metric: OriginMetric, defaults: UserDefaults = .standard) {
        let key = key(metric)
        guard let stored = (defaults.object(forKey: key) as? NSNumber)?.doubleValue else { return }
        let clamped = clamp(stored, metric)
        if clamped != stored { defaults.set(clamped, forKey: key) }
    }

    static func readout(_ value: Double) -> String { String(format: "%.0f", value) }

    static func spokenUnit(_ metric: OriginMetric) -> String {
        switch metric { case .cpu: return L10n.text("unit.percent"); case .memory: return L10n.text("unit.mib"); case .disk: return L10n.text("unit.rate") }
    }
}

/// Keyboard-first alert threshold: `ALERT [◂] 85 % [▸]`. Left and Right step it, Shift steps ten times.
/// The value is clamped to a positive range per metric, so `OriginAlertRule.current` never turns off silently.
struct ThresholdControl: View {
    let metric: OriginMetric
    @AppStorage private var threshold: Double
    @FocusState private var focused: Bool
    @Environment(\.panelTheme) private var theme

    init(metric: OriginMetric) {
        self.metric = metric
        _threshold = AppStorage(wrappedValue: metric.defaultThreshold, ThresholdStepper.key(metric))
    }

    var body: some View {
        let value = ThresholdStepper.clamp(threshold, metric)
        HStack(spacing: S.xs) {
            Text(verbatim: "ALERT").font(.system(size: 10, weight: .heavy, design: .monospaced)).foregroundStyle(theme.detail)
            arrow("◂", by: -1, enabled: value > ThresholdStepper.range(metric).lowerBound)
            HStack(alignment: .firstTextBaseline, spacing: S.xxs) {
                Text(verbatim: ThresholdStepper.readout(value)).font(Theme.TypeRole.reading.font).monospacedDigit()
                Text(verbatim: metric.thresholdUnit).font(Theme.TypeRole.data.font).foregroundStyle(theme.detail)
            }
            .foregroundStyle(Ink.amber.color)
            .padding(.horizontal, S.sm)
            .background {
                Chamfer(cut: S.xs).fill(Ink.ground.color)
                    .overlay { Chamfer(cut: S.xs).strokeBorder(theme.options.increaseContrast ? Ink.focus.color : Ink.amber.color, lineWidth: S.baseStroke) }
            }
            arrow("▸", by: 1, enabled: value < ThresholdStepper.range(metric).upperBound)
        }
        .padding(S.xxs)
        .focusable().focusEffectDisabled().focused($focused)
        .overlay {
            if focused {
                Chamfer(cut: S.smallChamfer).strokeBorder(Ink.focus.color, lineWidth: S.focusStroke)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            let steps = (press.key == .leftArrow ? -1 : 1) * (press.modifiers.contains(.shift) ? 10 : 1)
            threshold = ThresholdStepper.stepped(threshold, metric, by: steps)
            return .handled
        }
        .onAppear { ThresholdStepper.normalize(metric) }
        .help(L10n.text("alerts.step", ThresholdStepper.readout(ThresholdStepper.step(metric)), metric.thresholdUnit))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("alerts.threshold", metric.label))
        .accessibilityValue("\(ThresholdStepper.readout(value)) \(ThresholdStepper.spokenUnit(metric))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: threshold = ThresholdStepper.stepped(threshold, metric, by: 1)
            case .decrement: threshold = ThresholdStepper.stepped(threshold, metric, by: -1)
            @unknown default: break
            }
        }
    }

    private func arrow(_ glyph: String, by steps: Int, enabled: Bool) -> some View {
        Text(verbatim: glyph)
            .font(.system(size: 11, weight: .black))
            .frame(width: 20, height: 20)
            .foregroundStyle(enabled ? Ink.text.color : theme.detail.opacity(0.5))
            .background(Ink.track.color, in: Chamfer(cut: 3))
            .contentShape(Rectangle())
            .onTapGesture {
                guard enabled else { return }
                focused = true
                threshold = ThresholdStepper.stepped(threshold, metric, by: steps)
            }
            .accessibilityHidden(true)
    }
}
