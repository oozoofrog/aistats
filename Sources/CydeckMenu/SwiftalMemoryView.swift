import CydeckCore
import Foundation
import Swiftal

enum MemoryPanel: Equatable, Sendable {
    case closed, details, copied, copyFailed
}

enum MemoryAction: Sendable {
    case open, close, trace(Int32, token: String), orphans, notify, cancel, copyWait
}

enum MemoryWait {
    /// No shell is launched by the app. The user supplies the command after &&.
    static func prefix(executable: URL? = Bundle.main.executableURL) -> String {
        let cli = executable?.deletingLastPathComponent().appendingPathComponent("cydeck")
        let command: String
        if let cli, FileManager.default.isExecutableFile(atPath: cli.path) {
            command = "'" + cli.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        } else {
            command = "cydeck"
        }
        return command + " wait memory_pressure_normal --timeout 55 && "
    }
}

extension ScreenSnapshot {
    var liveMemoryPressure: HistoryWindow.Pressure? {
        guard let sample, sample.isAvailable("memoryPressure") else { return nil }
        return HistoryWindow.Pressure(rawValue: sample.memory.pressure)
    }

    var memoryReadout: String? {
        guard let sample else { return nil }
        var parts: [String] = []
        if sample.isAvailable("memory") {
            let ram = sample.memory
            parts.append(Format.bytes(ram.usedBytes) + " / " + Format.bytes(ram.totalBytes))
            parts.append(L10n.text("memory.compressed", Format.bytes(ram.compressedBytes)))
        }
        if sample.isAvailable("swap") {
            parts.append(L10n.text("memory.swap", Format.bytes(sample.memory.swapUsedBytes)))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Only individual footprints. A parent's total would count its children twice.
    var memoryLeaders: [ProcessTree.Node] {
        guard let tree else { return [] }
        var top: [ProcessTree.Node] = []
        for node in tree.nodes.values {
            guard let bytes = node.own.memoryBytes, bytes > 0 else { continue }
            let index = top.firstIndex {
                let other = $0.own.memoryBytes ?? 0
                return bytes > other || (bytes == other && node.pid < $0.pid)
            } ?? top.count
            if index < 3 {
                top.insert(node, at: index)
                if top.count > 3 { top.removeLast() }
            }
        }
        return top
    }
}

extension SwiftalMainPanelView {
    private var liveLabel: String {
        let level = state.data.screen.liveMemoryPressure?.rawValue ?? "unknown"
        return L10n.text("memory.state.live") + "   ·   " + L10n.text("memory.state." + level)
    }

    private var liveInk: ColorRGBA {
        switch state.data.screen.liveMemoryPressure {
        case .normal: HistorySheet.teal
        case .warning: HistorySheet.cursor
        case .critical: HistorySheet.cursor
        case nil: HistorySheet.detail
        }
    }

    var memoryButton: some SwiftalView {
        memoryButtonView(torqueTeeth: 0)
    }

    func memoryPressMechanismOnly(torqueTeeth: Float) -> some SwiftalView {
        let size = Size2D(width: state.historyWidth, height: HistorySheet.row)
        return HistoryPress(size: size, torqueTeeth: torqueTeeth).frame(width: size.width, height: size.height)
    }

    func memoryNameplateOnly() -> some SwiftalView {
        let size = Size2D(width: state.historyWidth, height: HistorySheet.row)
        let title = liveLabel
        return Canvas(size: size) { f, out in
            let nameplate = Rect2D(x: f.x + 65, y: f.y + 3, width: f.width - 65, height: f.height - 6)
            HistoryChassis.key(&out, nameplate, depressed: true)
            let rect = Rect2D(x: f.x + 67, y: f.y, width: f.width - 72, height: f.height)
            let ink = liveInk == HistorySheet.cursor ? RGB(hex: 0xFFAD73).rgba : HistoryMechanism.ivory
            out.sheetText(title, rect, FontSpec(size: 12, weight: .bold), ink, alignment: .center)
        }.frame(width: size.width, height: size.height)
    }

    func memoryButtonView(torqueTeeth: Float) -> some SwiftalView {
        let send = actions.onMemory
        let hint = L10n.text("memory.state.hint") + " " + L10n.text("memory.state.hint2")
        let size = Size2D(width:state.historyWidth,height:HistorySheet.row)
        let title = liveLabel
        return ZStack(alignment: .topLeading) {
            Canvas(size:size) { f,out in
                let nameplate = Rect2D(x:f.x+65,y:f.y+3,width:f.width-65,height:f.height-6)
                HistoryChassis.key(&out,nameplate,depressed:true)
                let rect = Rect2D(x:f.x+67,y:f.y,width:f.width-72,height:f.height)
                let ink = liveInk == HistorySheet.cursor ? RGB(hex:0xFFAD73).rgba : HistoryMechanism.ivory
                out.sheetText(title,rect,FontSpec(size:12,weight:.bold),ink,alignment:.center)
            }
            HistoryPress(size:size,torqueTeeth:torqueTeeth)
        }.frame(width:size.width,height:size.height)
            .onTap { send(.open) }
            .focusable(id:"history.memory",action:{ send(.open) })
            .cursor(.pointingHand)
            .accessibility(identifier:"history.memory",label:liveLabel,help:hint,role:.button)
            .proximityFocus(id:"history.memory",ink:HistorySheet.teal,cut:3,options:state.theme.options)
    }

    var memoryHeading: some SwiftalView {
        HStack(spacing: 6) {
            memoryLine("level", liveLabel, liveInk, width: state.contentWidth - 91, size: 14)
            sheetAction("history.memory.back", L10n.text("memory.state.return"), 85) { actions.onMemory(.close) }
        }.frame(height: HistorySheet.head / 2)
    }

    var memoryDetails: some SwiftalView {
        let screen = state.data.screen
        let width = state.contentWidth
        let send = actions.onMemory
        let rows = screen.memoryLeaders
        let stamp = screen.tree.map { "   ·   " + clockLabel($0.observedAt) } ?? ""
        let relief = screen.memoryRelief
        let cancel = relief.canCancel
        let canRequest = screen.canRequestMemoryReliefNotification
        let copyKey = state.memoryPanel == .copied ? "copied" : state.memoryPanel == .copyFailed ? "copyFailed" : "wait"
        return VStack(alignment: .leading, spacing: 5) {
            memoryLine("hint", L10n.text("memory.state.hint"), HistorySheet.ink)
            memoryLine("hint2", L10n.text("memory.state.hint2"), HistorySheet.ink)
            if let readout = screen.memoryReadout { memoryLine("readout", readout, HistorySheet.detail, size: 11) }
            memoryLine("top", L10n.text("memory.state.top") + stamp, HistorySheet.teal)
            if rows.isEmpty {
                memoryLine("empty", L10n.text("memory.state.empty"), HistorySheet.detail)
            }
            rows.map { node in
                memoryRow(node)
            }
            sheetAction("history.memory.orphans", L10n.text("memory.state.orphans"), width,
                    color: (screen.orphans?.matched ?? 0) > 0 ? HistorySheet.cursor : HistorySheet.teal) { send(.orphans) }
            HStack(spacing: 6) {
                sheetAction("history.memory.notify", L10n.text(cancel ? "memory.relief.cancel" : "memory.relief.request"),
                        (width - 6) / 2, enabled: cancel || canRequest, color: cancel ? HistorySheet.cursor : HistorySheet.teal) {
                    send(cancel ? .cancel : .notify)
                }
                sheetAction("history.memory.copy", L10n.text("memory.state." + copyKey), (width - 6) / 2,
                        color: state.memoryPanel == .copyFailed ? HistorySheet.cursor : HistorySheet.teal) { send(.copyWait) }
            }
            if relief != .idle || !canRequest {
                memoryLine("notification", L10n.text(relief.messageKey), relief == .denied || relief == .failed ? HistorySheet.cursor : HistorySheet.detail)
            }
            memoryLine("command", L10n.text("memory.state.command"), HistorySheet.ink)
            memoryLine("timeout", L10n.text("memory.state.timeout"), HistorySheet.detail)
        }
    }

    private func memoryLine(_ id: String, _ title: String, _ color: ColorRGBA, width: Float? = nil,
                            size: Float = 12) -> some SwiftalView {
        HistoryReadout("memory."+id,width ?? state.contentWidth,17) { f, out in
            out.fitted(title, f, FontSpec(size: size, weight: .medium), color)
        }.frame(width: width ?? state.contentWidth, height: 17)
            .accessibility(identifier: "history.memory." + id, label: title, role: .staticText)
    }

    private func memoryRow(_ node: ProcessTree.Node) -> some SwiftalView {
        let pid = node.pid
        let send = actions.onMemory
        let id = "history.memory.task." + node.identity
        let size = node.own.display(.memory)
        let owner = node.owner.flatMap { state.data.screen.tree?.nodes[$0] }
        let name = owner.map { $0.pid == pid ? node.name : $0.name + " › " + node.name } ?? node.name
        let title = name + "   PID " + String(pid) + "   " + size
        let action: @Sendable () -> Void = {
            if let token = node.startToken { send(.trace(pid, token: token)) }
        }
        let enabled = node.startToken != nil
        return HistoryReadout(id,state.contentWidth,26) { f, out in
            let face = FontSpec(size: 12, weight: .semibold, monospacedDigits: true)
            out.line(from: Point2D(x: f.x, y: f.y), to: Point2D(x: f.maxX, y: f.y), color: HistorySheet.rule, width: 1, glow: 0)
            let label = Rect2D(x: f.x + 7, y: f.y + 4, width: f.width - 151, height: 18)
            out.emit(TextRun(text: name, frame: label, font: face, color: HistorySheet.ink, lineLimit: 1))
            out.fitted("PID " + String(pid), Rect2D(x: f.maxX - 140, y: label.y, width: 61, height: 18),
                       FontSpec(size: 11, monospacedDigits: true), HistorySheet.detail)
            out.fitted(size, Rect2D(x: f.maxX - 78, y: label.y, width: 70, height: 18),
                       face, HistorySheet.teal, alignment: .trailing)
        }.frame(width: state.contentWidth, height: 26)
            .focusable(id: id, action: enabled ? action : nil)
            .cursor(enabled ? .pointingHand : .arrow)
            .accessibility(identifier: id, label: title, role: .button, isEnabled: enabled)
            .proximityFocus(id: id, ink: HistorySheet.teal, cut: 4, options: state.theme.options)
    }
}

private extension MemoryReliefState {
    var messageKey: String {
        switch self {
        case .idle: "memory.relief.idle"
        case .requesting: "memory.relief.requesting"
        case .armed: "memory.relief.armed"
        case .delivering: "memory.relief.delivering"
        case .denied: "memory.relief.denied"
        case .failed: "memory.relief.failed"
        case .notified: "memory.relief.notified"
        }
    }
}
