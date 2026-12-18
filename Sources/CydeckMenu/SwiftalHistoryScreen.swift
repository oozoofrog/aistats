import CydeckCore
import Foundation
import Swiftal

/// One continuous recording strip. Its y coordinate is time, including gaps in collection.
enum HistorySheet {
    static let paper = RGB(hex: 0xF4F1E7).rgba
    static let ink = RGB(hex: 0x172F32).rgba
    static let detail = RGB(hex: 0x475F60).rgba
    static let rule = RGB(hex: 0xBDCBC3).rgba
    static let teal = RGB(hex: 0x006553).rgba
    static let cursor = RGB(hex: 0xB43718).rgba
    static let head: Float = 88
    static let stamp: Float = 26
    static let stageHeight: Float = 236
    static let row: Float = 36
    static let stageTop = head + stamp
    static let readingTop = stamp + stageHeight + 2 * row
    static func readingHeight(_ page: Float) -> Float { page - readingTop - row }
    static func stripWidth(_ width: Float) -> Float { min(72, width * 0.195) }
    static func boardWidth(_ width: Float) -> Float { width - stripWidth(width) - gutter }
    static let gutter: Float = 12
    static let margin: Float = 42

    static func index(at y: Float, height: Float) -> Int {
        let fraction = (y - margin) / max(1, height - 2 * margin)
        return max(0, min(HistoryWindow.columns - 1, Int(floor(fraction * Float(HistoryWindow.columns)))))
    }
}

extension SwiftalPanelState {
    var isHistoryScreen: Bool { data.screen.panelAppearance == .his }
    var stripWidth: Float { HistorySheet.stripWidth(contentWidth) }
    var historyWidth: Float {
        memoryPanel == .closed ? HistorySheet.boardWidth(contentWidth) : contentWidth
    }
}

extension SwiftalMainPanelView {
    private typealias Sheet = HistorySheet

    var historyScreen: AnySwiftalView {
        let width = Float(state.size.width), height = Float(state.size.height)
        let page = max(618, height - Sheet.head - 14)
        let plot = state.history.map(historyPlot)
        return AnySwiftalView(ZStack(alignment: .topLeading) {
            Canvas { f, out in
                guard !state.hideSharedElements else { return }
                out.roundedRect(f, fill: Sheet.paper, cornerRadius: state.hasRoundedFrame ? 12 : 0)
            }.frame(width: width, height: height)
            VStack(spacing: 0) {
                if state.showSettingsSheet {
                    historySettings
                } else {
                    sheetTitle
                    if let plot {
                        historySections(plot)
                    } else if state.memoryPanel != .closed {
                        memoryHeading
                    } else if state.stratum == .processes {
                        reviewHeading
                    } else {
                        Canvas { _, _ in }.frame(width: state.contentWidth, height: Sheet.head / 2)
                    }
                    historyContent(plot, page: page)
                }
            }.frame(width: width, height: height, alignment: .top)
        }.frame(width: width, height: height))
    }

    private func historyContent(_ plot: HistoryPlot?, page: Float) -> AnySwiftalView {
        let width = Float(state.size.width), height = Float(state.size.height)
        return AnySwiftalView(Swiftal.ScrollView(.vertical, id: state.stratum.scrollRegion) {
            if state.stratum == .processes && plot == nil {
                SwiftalProcessModuleView(panel: state, controller: processes, terminate: actions.onTerminateOrphan)
                    .memoryReview
            } else {
                HStack(alignment: .top, spacing: Sheet.gutter) {
                    if state.memoryPanel == .closed {
                        if let plot {
                            strip(plot, height: page)
                        } else {
                            Canvas { _, _ in }.frame(width: state.stripWidth, height: page)
                        }
                    }
                    if let plot, plot.isActivity {
                        activitySheet(plot, height: page)
                    } else {
                        sheetBody(plot, height: page)
                    }
                }.padding(horizontal: Float(S.panelInset), vertical: 0)
            }
        }.frame(width: width, height: height - Sheet.head))
    }

    private var reviewHeading: some SwiftalView {
        let tab = processes.state.value.tab
        return HStack(spacing: 0) {
            Text(tab.title).font(FontSpec(size: 15, weight: .bold)).foregroundColor(Sheet.ink)
                .frame(width: state.contentWidth - 110, alignment: .leading)
                .accessibility(identifier: "process.tab." + tab.rawValue, label: tab.title, role: .header)
            sheetAction("history.review.done", L10n.text("settings.done"), 110, action: actions.onBack)
        }.frame(height: Sheet.head / 2)
    }

    private var sheetTitle: some SwiftalView {
        let hardware = state.data.screen.hardware
        let chip = hardware.chipName.replacingOccurrences(of: "Apple ", with: "")
        let name = [hardware.modelName, chip].filter { !$0.isEmpty }.joined(separator: " · ")
        let overlay = state.data.screen.overlayOptions
        let close = state.standalone ? actions.onClose : nil
        let pin = close != nil && overlay.isEnabled
        let locked = overlay.surfaceLock == .panel
        let w = state.contentWidth - 30 - (close == nil ? 0 : 28) - (pin ? 28 : 0)
        return HStack(spacing: 0) {
            if let notice = state.softwareUpdate {
                UpdateStatus(notice: notice, width: w, history: true, language: state.language,
                             perform: { actions.onUpdate(notice) })
                    .frame(width: w, height: Sheet.head / 2)
            } else {
                Canvas { f, out in
                    out.sheetText(name, f, FontSpec(size: 17, weight: .bold), Sheet.ink)
                }.frame(width: w, height: Sheet.head / 2)
                    .accessibility(identifier: "history.title", label: name, role: .header)
            }
            sheetAction(PanelFocus.menuBarToggle.id, "⚙", 30, label: L10n.text("settings.title"), size: 18, action: actions.onToggleSettings)
            if pin {
                let toggle: @Sendable () -> Void = {
                    var next = overlay
                    next.surfaceLock = locked ? .auto : .panel
                    actions.setOverlayOptions(next)
                }
                Canvas { frame, out in
                    out.panelPin(frame, color: locked ? Sheet.cursor : Sheet.teal)
                }.frame(width: 28, height: 36)
                    .focusable(id: "panel.pin", action: toggle)
                    .cursor(.pointingHand)
                    .accessibility(identifier: "panel.pin", label: L10n.text(locked ? "action.unpin" : "action.pin"),
                                   help: L10n.text("action.pinHelp"), role: .button, isSelected: locked)
                    .proximityFocus(id: "panel.pin", ink: Sheet.teal, cut: 0, options: state.theme.options)
            }
            if let close { sheetAction("panel.close", "×", 28, label: L10n.text("action.close"), size: 20, action: close) }
        }
    }

    func sheetAction(_ id: String, _ title: String, _ width: Float, label: String? = nil, help: String? = nil,
                     enabled: Bool = true, selected: Bool = false, color: ColorRGBA = HistorySheet.teal,
                     size: Float = 12, height: Float = HistorySheet.row,
                     action: @escaping @Sendable () -> Void) -> some SwiftalView {
        let focus = state.focusedID == id
        return Canvas { f, out in
            let ink = enabled ? (selected ? Sheet.cursor : color) : Sheet.detail
            out.sheetText(title, f, FontSpec(size: size, weight: .semibold, monospacedDigits: true), ink, alignment: .center)
            if selected || focus {
                out.line(from: Point2D(x: f.x + 4, y: f.maxY - 4), to: Point2D(x: f.maxX - 4, y: f.maxY - 4),
                         color: ink, width: focus ? 3 : 2, glow: 0)
            }
        }
        .frame(width: width, height: height)
        .onTap { if enabled { action() } }
        .focusable(id: id, action: enabled ? action : nil)
        .cursor(enabled ? .pointingHand : .arrow)
        .accessibility(identifier: id, label: label ?? title, help: help, role: .button, isSelected: selected, isEnabled: enabled)
        .proximityFocus(id: id, ink: Sheet.teal, cut: 0, options: state.theme.options)
    }

    private func historyPlot(_ display: HistoryDisplay) -> HistoryPlot {
        HistoryPlot(display, metric: state.selectedMetric, battery: state.data.screen.sample?.battery != nil,
                    contrast: state.theme.options.increaseContrast, section: state.stratum)
    }

    private func sheetBody(_ plot: HistoryPlot?, height: Float) -> AnySwiftalView {
        // SYS can be looking at peripherals. Preserve that choice when returning to SYS.
        var current = state
        current.anatomyMode = .internal
        current.implantBlend = 0
        let w = state.historyWidth
        let screen = state.data.screen
        let stamp = L10n.text("history.live") + "  " + (screen.sample.map { clockLabel($0.timestamp) } ?? "—")
        let strain = state.data.strain
        let score = L10n.text("strain.score", strain.score, strain.tier.label)
        return AnySwiftalView(VStack(spacing: 0) {
            Canvas { f, out in
                let font = FontSpec(size: 11, weight: .semibold, monospacedDigits: true)
                out.fitted(stamp, Rect2D(x: f.x, y: f.y, width: 86, height: f.height), font, Sheet.teal)
                out.sheetText(score, Rect2D(x: f.x + 90, y: f.y, width: f.width - 90, height: f.height),
                              font, Sheet.detail, alignment: .trailing)
            }.frame(width: w, height: Sheet.stamp)
                .accessibility(identifier: "history.current", label: stamp + ", " + strain.accessibilityLabel,
                               help: strain.helpText, role: .staticText)
            if screen.sample != nil {
                SwiftalMacAnatomySection(state: current, actions: actions, streams: streams)
            } else {
                Text(L10n.text("metric.loading")).foregroundColor(Sheet.ink).frame(width: w, height: Sheet.stageHeight)
            }
            if state.memoryPanel != .closed {
                memoryDetails
            } else {
                memoryButton
                if let plot {
                    record(plot, height: Sheet.readingHeight(height))
                } else {
                    Text(L10n.text("metric.loading")).foregroundColor(Sheet.detail)
                }
            }
        }.frame(width: w, alignment: .top))
    }

    private func strip(_ plot: HistoryPlot, height: Float) -> some SwiftalView {
        let select = actions.onHistory
        let pin: @Sendable () -> Void = { select(.pin(plot.display.index)) }
        let adjust: @Sendable (Int) -> Void = { select(.step($0)) }
        return Canvas { f, out in
            L10n.withLocale(state.language.rawValue) { plot.drawStrip(f, &out) }
        }
        .frame(width: state.stripWidth, height: height)
        .onDrag { event in
            guard event.phase == .began || event.phase == .changed else { return }
            select(.pin(Sheet.index(at: event.localLocation.y, height: height)))
        }
        .focusable(id: "history.plot", action: pin, onAdjust: adjust)
        .cursor(.crosshair)
        .accessibility(identifier: "history.plot", label: L10n.text("stratum.history"), value: plot.value,
                       help: L10n.text("history.stripHelp"), role: .slider, pressAction: pin, adjustAction: adjust)
        .proximityFocus(id: "history.plot", ink: Sheet.teal, cut: 0, options: state.theme.options)
    }

    func spanPicker(_ d: HistoryDisplay) -> some SwiftalView {
        let width = state.historyWidth
        let select = actions.onHistory
        return HStack(spacing: 0) {
            HistoryWindow.Span.allCases.map { span in
                sheetAction("history.\(span.rawValue)", L10n.text("time.minutes", span.rawValue), width * 0.29,
                            selected: d.window.span == span) { select(.span(span)) }
            }
            sheetAction("history.live", L10n.text(d.pinned == nil ? "history.live" : "history.resume"),
                        width * 0.42, selected: d.pinned == nil) { select(.live) }
        }
    }

    /// Each column reports the selected interval, even when another signal is enlarged.
    private func historySections(_ plot: HistoryPlot) -> some SwiftalView {
        let d = plot.display
        let width = state.contentWidth / 3
        return HStack(spacing: 0) {
            PanelStratum.allCases.map { section in
                let id = "history.section." + section.rawValue
                let title = section == .system ? L10n.text("anatomy.internal") : section.title
                let value: String = switch section {
                case .system: plot.primary.tag + " " + plot.primary.label(d.bin)
                case .processes: d.activity == nil ? "—" : L10n.text("history.scans", d.scans.count)
                case .agents: d.activity == nil ? "—" : "MCP  " + String(d.calls.count)
                }
                let selected = state.stratum == section
                let select: @Sendable () -> Void = { actions.onSelectStratum(section) }
                return Canvas { f, out in
                    let ink = selected ? Sheet.cursor : Sheet.ink
                    let label = Rect2D(x: f.x, y: f.y, width: f.width, height: 19)
                    let reading = Rect2D(x: f.x, y: f.y + 18, width: f.width, height: 18)
                    out.sheetText(title, label, FontSpec(size: 13, weight: .bold), ink, alignment: .center)
                    out.sheetText(value, reading, FontSpec(size: 11, weight: .medium, monospacedDigits: true),
                                  selected ? ink : Sheet.detail, alignment: .center)
                    out.line(from: .init(x: f.x, y: f.maxY - 3), to: .init(x: f.maxX, y: f.maxY - 3),
                             color: selected ? ink : Sheet.rule, width: selected ? 2.5 : 1, glow: 0)
                }
                .frame(width: width, height: Sheet.head / 2)
                .onTap(select)
                .focusable(id: id, action: select)
                .cursor(.pointingHand)
                .accessibility(identifier: id, label: title, value: value, role: .radioButton, isSelected: selected)
                .proximityFocus(id: id, ink: Sheet.teal, cut: 0, options: state.theme.options)
            }
        }
    }

    private func record(_ plot: HistoryPlot, height: Float) -> some SwiftalView {
        let d = plot.display
        let select = actions.onHistory
        let width = state.historyWidth
        let peak = plot.peakIndex
        let extreme = peak.map { plot.primary.label(d.window.bins[$0]) } ?? "—"
        let count = d.window.bins.reduce(0) { $0 + $1.critical }
        let critical = d.window.bins.contains { $0.knownPressure > 0 }
            ? L10n.text("history.critical", count) : L10n.text("history.pressure") + " —"
        let peakTitle = (plot.primary == .space ? plot.primary.tag : L10n.text("history.peak")) + " " + extreme
        return VStack(spacing: 0) {
            spanPicker(d)
            recordReading(plot, height: height)
            HStack(spacing: 0) {
                sheetAction("history.peak", peakTitle, width * 0.45, enabled: peak != nil) {
                    if let peak { select(.pin(peak)) }
                }
                sheetAction("history.critical", critical, width * 0.55, enabled: count > 0, color: Sheet.cursor) {
                    if let i = d.criticalIndex { select(.pin(i)) }
                }
            }
        }
    }
}

private extension SwiftalMainPanelView {
    func recordReading(_ plot: HistoryPlot, height: Float) -> some SwiftalView {
        let d = plot.display, c = d.bin
        let track = plot.primary
        let reading = track.reading(c)
        let mean = track == .incoming ? reading?.mean.map(Format.rate) ?? "—" : percent(reading?.mean)
        let stamp = L10n.text(d.pinned == nil ? "history.live" : "history.pinned")
        let sampleCount = L10n.text("history.samples", c.count)
        let samples = reading == nil || reading?.count == c.count ? "" : "  \(reading?.count ?? 0)/\(c.count)"
        let primary = track.tag + (track == .space || track == .power ? "" : "  " + L10n.text("history.peak"))
        let value = track.label(c)
        let average: String
        switch track {
        case .space: average = L10n.text("history.space", deltaLabel(d.window.freeChange), d.window.diskReads)
        case .power: average = L10n.text("history.empty")
        default: average = L10n.text("history.mean") + "  " + mean + samples
        }
        let availability = L10n.text("memory.state.title") + "   " + Track.pressure.label(c)
        let related = c.critical > 0 ? L10n.text("history.together", c.critical, percent(c.cpuDuringCritical.peak))
            : plot.tracks[1...2].map { $0.tag + " ↑ " + $0.label(c) }.joined(separator: "      ")
        let empty = L10n.text("history.empty")
        let hint = L10n.text("history.stripHelp")
        let interval = plot.interval
        let lines = [stamp, interval] + (c.count == 0 ? [empty, hint] : [sampleCount, primary, value, average, availability, related])
        return Canvas { f, out in
            let dy = f.height / 10
            func line(_ title: String, _ offset: Float, _ size: Float, _ color: ColorRGBA, trailing: Bool = false) {
                let font = FontSpec(size: size, weight: size > 16 ? .bold : .semibold, monospacedDigits: true)
                let h = size * 1.4
                out.sheetText(title, Rect2D(x: f.x, y: f.y + offset * dy - h / 2, width: f.width, height: h),
                           font, color, alignment: trailing ? .trailing : .leading)
            }
            for y in [f.y + 3, f.maxY - 1] {
                out.line(from: Point2D(x: f.x, y: y), to: Point2D(x: f.maxX, y: y), color: Sheet.rule, width: 1, glow: 0)
            }
            line(stamp, 0.92, 11, Sheet.cursor)
            line(sampleCount, 0.92, 11, Sheet.detail, trailing: true)
            line(interval, 2, 19, Sheet.ink)
            guard c.count > 0 else {
                line(empty, 5, 15, Sheet.ink)
                line(hint, 6.5, 12, Sheet.detail)
                return
            }
            line(primary, 3.38, 12, Sheet.cursor)
            line(value, 4.92, 43, Sheet.ink)
            line(average, 6.55, 13, Sheet.detail)
            line(related, 7.86, 13, c.critical > 0 ? Sheet.cursor : Sheet.ink)
            line(availability, 9.08, 12, c.critical + c.warnings > 0 ? Sheet.cursor : Sheet.detail)
        }.frame(width: state.historyWidth, height: height)
            .accessibility(identifier: "history.summary", label: lines.joined(separator: ", "), role: .staticText)
    }
}

private extension HistoryPlot {
    private func captionSign(_ out: inout PrimitiveEmitter, x: Float, y: Float, positive: Bool, ink: ColorRGBA) {
        out.fitted(positive ? "+" : "−", Rect2D(x: x, y: y - 7, width: 10, height: 14),
                   FontSpec(size: 10, weight: .bold), ink, alignment: .center)
    }

    func drawStrip(_ f: Rect2D, _ out: inout PrimitiveEmitter) {
        typealias Sheet = HistorySheet
        let bins = display.window.bins
        let pitch = (f.height - Sheet.margin * 2) / Float(bins.count)
        let start = f.y + Sheet.margin
        let origin = f.x + 6
        let scale = f.width - 17
        let label = FontSpec(size: 10, weight: .semibold, monospacedDigits: true)
        func caption(_ s: String, _ y: Float, _ ink: ColorRGBA) {
            out.fitted(s, Rect2D(x: f.x, y: y, width: f.width, height: 16), label, ink, alignment: .center)
        }
        caption(signal, f.y, Sheet.teal)
        caption(clockLabel(bins[0].start), f.y + 18, Sheet.detail)
        caption(clockLabel(display.window.through), f.maxY - 35, Sheet.detail)
        caption(L10n.text("time.seconds", Int(display.window.span.step)), f.maxY - 17, Sheet.teal)
        out.line(from: Point2D(x: origin, y: start), to: Point2D(x: origin, y: f.maxY - Sheet.margin),
                 color: Sheet.rule, width: 1, glow: 0)
        // The leader joins the selected tick to the printed interval, even at either endpoint.
        let selectedY = start + (Float(display.index) + 0.5) * pitch
        let fold = f.maxX + Sheet.gutter / 2
        let timeY = f.y + (isActivity ? 77 : Sheet.readingTop + Sheet.readingHeight(f.height) * 0.2)
        out.line(from: Point2D(x: f.maxX, y: selectedY), to: Point2D(x: fold, y: selectedY),
                 color: Sheet.cursor, width: 1, glow: 0)
        if abs(selectedY - timeY) > 0.5 {
            out.line(from: Point2D(x: fold, y: selectedY), to: Point2D(x: fold, y: timeY),
                     color: Sheet.cursor, width: 1, glow: 0)
        }
        out.circle(Rect2D(x: fold - 2, y: timeY - 2, width: 4, height: 4), fill: Sheet.cursor)
        var last: Point2D?
        for (i, c) in bins.enumerated() {
            let y = start + (Float(i) + 0.5) * pitch
            let current = i == display.index
            let ink = current ? Sheet.cursor : Sheet.teal
            let len: Double?
            if isActivity {
                len = activityValues.indices.contains(i) ? activityValues[i].map { $0 / activityMax } : nil
            } else {
                switch primary {
                case .space: len = c.freeChange.map { abs(Double($0)) / changeMax }
                case .incoming, .outgoing: len = primary.reading(c)?.peak.map { $0 / rateMax }
                default: len = primary.reading(c)?.peak.map { $0 / 100 }
                }
            }
            if current {
                out.roundedRect(Rect2D(x: f.x, y: y - pitch / 2, width: f.width, height: pitch), fill: Sheet.cursor.opacity(0.11))
                out.line(from: Point2D(x: f.x, y: y), to: Point2D(x: f.maxX - 9, y: y), color: ink, width: 1.5, glow: 0)
            }
            let mark: Float = i.isMultiple(of: 5) ? 6 : 3
            out.line(from: Point2D(x: origin - mark, y: y), to: Point2D(x: origin, y: y), color: Sheet.detail, width: 1, glow: 0)
            if let len {
                let x = origin + max(1, min(1, Float(len)) * scale)
                let point = Point2D(x: x, y: y)
                if let last { out.line(from: last, to: point, color: Sheet.teal, width: contrast ? 2 : 1.2, glow: 0) }
                out.line(from: Point2D(x: origin, y: y), to: point, color: ink.opacity(current || contrast ? 1 : 0.38),
                         width: current ? 6 : 3, glow: 0)
                out.roundedRect(Rect2D(x: x - 1.5, y: y - 1.5, width: 3, height: 3), fill: ink)
                if !isActivity, primary == .space, let change = c.freeChange, change != 0 {
                    captionSign(&out, x: min(x + 1, f.maxX - 19), y: y, positive: change > 0, ink: Sheet.ink)
                }
                last = point
            } else {
                last = nil
            }
            if c.critical + c.warnings > 0 {
                out.fitted(c.critical > 0 ? "!" : "•", Rect2D(x: f.maxX - 9, y: y - 7, width: 9, height: 14),
                           FontSpec(size: 12, weight: .bold), Sheet.cursor, alignment: .center)
            }
        }
    }
}

extension PrimitiveEmitter {
    /// Shrink in half points so glyph advances rounded by Core Text still fit the printed column.
    mutating func sheetText(_ text: String, _ box: Rect2D, _ font: FontSpec, _ ink: ColorRGBA,
                            alignment: TextAlignment = .leading) {
        var face = font
        let measured = CoreTextMeasurer.shared.measure(text, font: face).width
        if measured > box.width - 2 {
            face.size = max(8, floor(face.size * (box.width - 2) / measured * 2) / 2)
            while face.size > 8 && CoreTextMeasurer.shared.measure(text, font: face).width > box.width - 2 {
                face.size -= 0.5
            }
        }
        emit(TextRun(text: text, frame: box, font: face, color: ink, alignment: alignment, lineLimit: 1))
    }
}
