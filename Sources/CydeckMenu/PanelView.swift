import AppKit
import CoreText
import Observation
import CydeckCore

enum PanelFocus: Hashable {
    case row(AgentTarget)
    case action(AgentTarget, String)
    /// The terminate action of one orphan row, by pid and Start Token.
    case orphan(Int32, String)
    /// One SCAN row of the process module, by pid and Start Token ("" when the sampler had none).
    case process(Int32, String)
    case metric(MetricID)
    case anatomyMode(AnatomyMode)
    case implant(ImplantSlotID)
    case menuBarToggle
    case starGitHub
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

@Observable final class PanelSelection {
    var showSettingsSheet: Bool
    var stratum: PanelStratum
    var metric: MetricID
    var anatomyMode: AnatomyMode
    var selectedImplant: ImplantSlotID

    init(showSettingsSheet: Bool = false, stratum: PanelStratum = .system, metric: MetricID = .cpu,
         anatomyMode: AnatomyMode = .internal, selectedImplant: ImplantSlotID = .dock) {
        self.showSettingsSheet = showSettingsSheet
        self.stratum = stratum
        self.metric = metric
        self.anatomyMode = anatomyMode
        self.selectedImplant = selectedImplant
    }
}

enum PanelView {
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
        case "get_external_devices": return L10n.text("calls.externalDevices")
        default: return call.tool
        }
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
        ["CYDECK", "// SYSTEM", "// PROCESSES", "// ORPHANS", "// AGENTS", "// CLIENTS", "// CALLS", "CPU", "GPU", "PWR", "MEM", "DISK", "NET", "BATTERY"]
            .map { ($0, InstrumentLayout($0, role: $0 == "CYDECK" ? .wordmark : .instrument)) })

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
