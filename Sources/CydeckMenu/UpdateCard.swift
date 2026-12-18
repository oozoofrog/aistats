import CydeckCore
import Swiftal

/// A single status line in the existing panel title or HUD readout.
struct UpdateStatus: SwiftalView {
    let notice: UpdateNotice
    let width: Float
    var history = false
    var language = L10n.language
    let perform: @Sendable () -> Void

    static let height: Float = 24

    var body: some SwiftalView {
        L10n.withLocale(language.rawValue) {
            let feedback = Canvas { frame, out in
                L10n.withLocale(language.rawValue) { draw(&out, frame) }
            }.frame(width: width, height: Self.height)
            let install = history && notice.canInstall
            if let action = install ? notice.phase.action : notice.retryAction {
                let id = install ? "update.install" : "update.retry"
                return AnySwiftalView(feedback.focusable(id: id, action: perform)
                    .cursor(.pointingHand)
                    .accessibility(identifier: id, label: action,
                                   help: install ? notice.versionLine : notice.spokenStatus, role: .button))
            }
            return AnySwiftalView(feedback.accessibility(identifier: "update.status",
                                                         label: notice.spokenStatus, role: .staticText))
        }
    }

    private func draw(_ out: inout PrimitiveEmitter, _ f: Rect2D) {
        let phase = notice.phase
        let ink: ColorRGBA
        switch phase {
        case .failed, .offline, .unavailable: ink = history ? HistorySheet.cursor : Ink.danger.rgba
        case .complete, .current: ink = history ? HistorySheet.teal : Ink.green.rgba
        default: ink = history ? HistorySheet.teal : Ink.cyan.rgba
        }
        let version = notice.release?.version ?? CydeckVersion.current
        let short = "v" + version
        let text: String
        if history, notice.canInstall, let action = phase.action {
            let font = FontSpec(size: 11, weight: .bold)
            let full = short + " · " + action
            let title = CoreTextMeasurer.shared.measure(full, font: font).width <= width - 12 ? full : action
            out.roundedRect(f, fill: HistorySheet.teal, cornerRadius: 3)
            fitBadge(&out, title, .init(x: f.x + 6, y: f.y, width: width - 12, height: f.height), font, HistorySheet.paper)
            return
        }
        if history { out.roundedRect(f, fill: HistorySheet.paper, cornerRadius: 3) }
        else { out.chamferRect(f, cut: 4, fill: Ink.ground.rgba) }
        if case .downloading(let percent) = phase {
            let ratio = Float(min(100, max(0, percent))) / 100
            let full = short + " · " + notice.detail
            let partial = short + "  \(percent)%"
            let font = FontSpec(size: 11, weight: .bold)
            let space = width - 6
            text = [full, partial].first { CoreTextMeasurer.shared.measure($0, font: font).width <= space } ?? "\(percent)%"
            out.roundedRect(.init(x: f.x + 4, y: f.maxY - 3, width: (width - 8) * ratio, height: 2), fill: ink)
        } else if let elapsed = notice.waitedSeconds {
            text = phase.title + " · \(elapsed)s+"
        } else if let retry = notice.retryAction {
            let small = FontSpec(size: 9, weight: .medium)
            let title = phase.title
            if CoreTextMeasurer.shared.measure(title, font: small).width <= width - 6 {
                out.label(title, .init(x: f.x + 3, y: f.y, width: width - 6, height: 11), small,
                          history ? HistorySheet.ink : Ink.text.rgba)
                fitBadge(&out, retry, .init(x: f.x + 3, y: f.y + 11, width: width - 6, height: 13),
                         FontSpec(size: 10, weight: .bold), ink)
                return
            }
            text = retry
        } else {
            let full = short + " · " + phase.title
            text = phase != .checking && CoreTextMeasurer.shared.measure(full, font: FontSpec(size: 11, weight: .bold)).width <= width - 8
                ? full : phase.title
        }
        fitBadge(&out, text, .init(x: f.x + 3, y: f.y, width: width - 6, height: f.height),
                 FontSpec(size: 11, weight: .bold), ink)
    }

    /// Use the second line for long translations in the 74 pt model slot.
    private func fitBadge(_ out: inout PrimitiveEmitter, _ label: String, _ box: Rect2D,
                          _ font: FontSpec, _ ink: ColorRGBA) {
        let measurer = CoreTextMeasurer.shared
        if measurer.measure(label, font: font).width <= box.width {
            out.label(label, box, font, ink)
            return
        }
        var small = font
        small.size = 9
        if box.height >= 20, measurer.measure(label, font: small).width > box.width {
            let chars = Array(label)
            let gaps = chars.indices.filter { chars[$0].isWhitespace }
            let candidates = gaps.isEmpty ? Array(chars.indices.dropFirst()) : gaps
            if let cut = candidates.min(by: { abs($0 * 2 - chars.count) < abs($1 * 2 - chars.count) }) {
                let lines = [String(chars[..<cut]), String(chars[cut...].drop(while: { $0.isWhitespace }))]
                for (index, line) in lines.enumerated() {
                    var row = box
                    row.height /= 2
                    row.y += Float(index) * row.height
                    drawFitted(&out, line, row, small, ink)
                }
                return
            }
        }
        drawFitted(&out, label, box, font, ink)
    }

    private func drawFitted(_ out: inout PrimitiveEmitter, _ label: String, _ box: Rect2D,
                            _ font: FontSpec, _ ink: ColorRGBA) {
        let measurer = CoreTextMeasurer.shared
        var face = font
        while face.size > 8 && measurer.measure(label, font: face).width > box.width { face.size -= 0.5 }
        var line = label
        if measurer.measure(line, font: face).width > box.width {
            while !line.isEmpty && measurer.measure(line + "…", font: face).width > box.width { line.removeLast() }
            line += "…"
        }
        out.label(line, box, face, ink)
    }
}

extension UpdateNotice {
    var retryAction: String? { phase == .ready ? nil : phase.action }

    func showsStatus(_ options: DisplayOptions) -> Bool {
        return transit == nil && !holdsScreen(options)
    }
}
