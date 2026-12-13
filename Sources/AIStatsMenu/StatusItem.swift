import AppKit
import StatsCore

struct StatusMetricCell: Equatable {
    let metric: MenuBarMetric
    var valueText = "—"
    var secondaryText: String?
    var segments: Int?
    var secondarySegments: Int?
    var available: Bool { segments != nil }

    init(_ metric: MenuBarMetric, sample: Snapshot) {
        self.metric = metric
        guard sample.isAvailable(metric.rawValue) else { return }
        let value: Double?
        switch metric {
        case .cpu: value = sample.cpu.usagePercent
        case .gpu: value = sample.gpu?.usagePercent
        case .memory: value = sample.memory.totalBytes == 0 ? nil : sample.memory.usedPercent
        case .network:
            let down = sample.network.receivedBytesPerSecond
            let up = sample.network.sentBytesPerSecond
            guard down.isFinite, up.isFinite, down >= 0, up >= 0 else { return }
            (valueText, segments) = Self.rate(down)
            (secondaryText, secondarySegments) = Self.rate(up)
            return
        }
        guard let value, value.isFinite else { return }
        let percent = Int(min(100, max(0, value)).rounded())
        valueText = "\(percent)%"
        segments = (percent + 19) / 20
    }

    private static func rate(_ bytes: Double) -> (String, Int) {
        // One more segment per decade from 10 KB/s to 10 MB/s.
        let level = bytes < 0.5 ? 0 : min(5, max(1, Int(log10(bytes)) - 2))
        var amount = bytes
        var unit = "B"
        for suffix in ["K", "M", "G", "T", "P", "E"] where amount >= 999.5 {
            amount /= 1000
            unit = suffix
        }
        let format = unit != "B" && amount < 9.95 ? "%.1f" : "%.0f"
        return (String(format: format, min(amount, 999)) + unit, level)
    }

    var text: String {
        if let secondaryText { return "↓\(valueText) ↑\(secondaryText)" }
        return "\(metric.tag) \(valueText)"
    }

    var spoken: String {
        guard available else { return "\(metric.tag) 측정 불가" }
        guard let secondaryText else { return text }
        return "NET 다운로드 \(valueText)/s 업로드 \(secondaryText)/s"
    }
}

struct StatusRenderSpec: Equatable {
    let style: MenuBarStyle
    var items: [StatusMetricCell]
    let glyphs: StatusGlyphs
    let increaseContrast: Bool
    let isPlaceholder: Bool
}

struct StatusPresentation: Equatable {
    static let placeholder = "AIStats"
    static let titleInterval: TimeInterval = 4

    private(set) var title: String
    let tooltip: String
    let options: MenuBarOptions
    private(set) var renderSpec: StatusRenderSpec
    var glyphs: StatusGlyphs { renderSpec.glyphs }

    init(title: String, tooltip: String, glyphs: StatusGlyphs) {
        self.title = title
        self.tooltip = tooltip
        options = MenuBarOptions(style: .text)
        renderSpec = StatusRenderSpec(style: .text, items: [], glyphs: glyphs,
                                      increaseContrast: false, isPlaceholder: title == Self.placeholder)
    }

    @MainActor
    init(model: AppModel, increaseContrast: Bool = false) {
        self.init(sample: model.screen.sample, options: model.menuBarOptions,
                  glyphs: StatusGlyphs(activity: model.agentActiveRecently, warning: model.hasWarning),
                  increaseContrast: increaseContrast, agentCount: model.screen.agents.count)
    }

    init(sample: Snapshot?, options: MenuBarOptions, glyphs: StatusGlyphs = .init(activity: false, warning: false),
         increaseContrast: Bool = false, agentCount: Int = 0) {
        let options = options.normalized()
        self.options = options
        let metrics = options.metrics.isEmpty ? MenuBarOptions().metrics : options.metrics
        let items = sample.map { sample in metrics.map { StatusMetricCell($0, sample: sample) } } ?? []
        renderSpec = StatusRenderSpec(style: options.style, items: items, glyphs: glyphs,
                                      increaseContrast: increaseContrast, isPlaceholder: sample == nil)
        title = options.style == .text ? (sample == nil ? Self.placeholder : items.map(\.text).joined(separator: " · ")) : ""
        let agents = agentCount > 0 ? ["에이전트 \(agentCount)개 연결됨"] : []
        tooltip = ([Self.placeholder] + items.map(\.spoken) + agents).joined(separator: " · ")
    }

    var accessibilityLabel: String {
        var readings = renderSpec.items.map(\.spoken)
        if readings.isEmpty, !title.isEmpty, title != Self.placeholder { readings = [title] }
        return ([Self.placeholder] + readings + glyphs.descriptions).joined(separator: " · ")
    }

    struct ReadingSignature: Equatable {
        let title: String
        let items: [StatusMetricCell]
        let placeholder: Bool
    }

    var readingSignature: ReadingSignature {
        ReadingSignature(title: title, items: renderSpec.items, placeholder: renderSpec.isPlaceholder)
    }

    /// Keep glyphs and the tooltip live. Allow half a refresh of jitter on the second tick.
    func holdingTitle(of last: Self?, writtenAt written: TimeInterval?, now: TimeInterval) -> Self {
        guard let last, let written, !last.renderSpec.isPlaceholder, !renderSpec.isPlaceholder,
              options == last.options, renderSpec.increaseContrast == last.renderSpec.increaseContrast,
              now - written < Self.titleInterval - AppModel.refreshInterval / 2 else { return self }
        var held = self
        held.title = last.title
        held.renderSpec.items = last.renderSpec.items
        return held
    }

    // Only include values that change the image's pixels. In particular a new percentage
    // within the same meter segment should never trigger a status item snapshot.
    enum Artwork: Equatable {
        case icon
        case glyphsOnly
        case bars([[Int?]], contrast: Bool)
        case stacked([StatusMetricCell], contrast: Bool)
    }

    struct ImageKey: Equatable {
        let artwork: Artwork
        let glyphs: StatusGlyphs
    }

    var imageKey: ImageKey {
        let artwork: Artwork
        let spec = renderSpec
        if !title.isEmpty {
            artwork = .glyphsOnly
        } else if spec.items.isEmpty {
            artwork = .icon
        } else {
            switch spec.style {
            case .icon, .text: artwork = .icon
            case .bars:
                artwork = .bars(spec.items.map {
                    $0.metric == .network ? [$0.segments, $0.secondarySegments] : [$0.segments]
                }, contrast: spec.increaseContrast)
            case .stacked: artwork = .stacked(spec.items, contrast: spec.increaseContrast)
            }
        }
        return ImageKey(artwork: artwork, glyphs: glyphs)
    }

    var image: NSImage? { imageKey.image }

    @MainActor
    func apply(to button: NSStatusBarButton, after last: Self?) {
        if title != last?.title {
            button.title = title
            PanelTrace.event("Status write", "", "title")
        }
        let key = imageKey
        if key != last?.imageKey {
            let image = key.image
            button.image = image
            button.imagePosition = title.isEmpty ? .imageOnly : (image == nil ? .noImage : .imageLeading)
            PanelTrace.event("Status write", "", "image")
        }
        if tooltip != last?.tooltip {
            button.toolTip = tooltip
            PanelTrace.event("Status write", "", "tooltip")
        }
        if accessibilityLabel != last?.accessibilityLabel {
            button.setAccessibilityLabel(accessibilityLabel)
            PanelTrace.event("Status write", "", "accessibility")
        }
    }
}

private extension StatusPresentation.ImageKey {
    var image: NSImage? {
        let leading = glyphs.image
        let offset = leading.map { $0.size.width + 4 } ?? 0
        let width: CGFloat
        switch artwork {
        case .glyphsOnly: return leading
        case .icon: width = 16
        case .bars(let groups, _): width = CGFloat(groups.count * 11 - 3)
        case .stacked(let items, _): width = items.reduce(-5) { $0 + columnWidth($1) + 5 }
        }
        let result = NSImage(size: NSSize(width: offset + width, height: 16), flipped: true) { rect in
            if let leading {
                leading.draw(in: NSRect(x: 0, y: (16 - leading.size.height) / 2,
                                        width: leading.size.width, height: leading.size.height),
                             from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            var x = offset
            switch artwork {
            case .glyphsOnly: break
            case .icon: drawIcon(x)
            case .bars(let groups, let contrast):
                for group in groups {
                    drawMeter(group, x: x, contrast: contrast)
                    x += 11
                }
            case .stacked(let items, let contrast):
                for item in items {
                    let w = columnWidth(item)
                    drawColumn(item, center: x + w / 2, contrast: contrast)
                    x += w + 5
                }
            }
            return true
        }
        result.isTemplate = true
        return result
    }

    func drawIcon(_ x: CGFloat) {
        NSColor.black.set()
        let frame = NSBezierPath()
        frame.move(to: NSPoint(x: x + 1, y: 4))
        for (dx, y): (CGFloat, CGFloat) in [(4, 1), (15, 1), (15, 12), (12, 15), (1, 15)] {
            frame.line(to: NSPoint(x: x + dx, y: y))
        }
        frame.close()
        frame.lineWidth = 1
        frame.stroke()
        for (i, height) in [4, 8, 6].enumerated() {
            NSRect(x: x + 4 + CGFloat(i * 3), y: 12 - CGFloat(height), width: 2, height: CGFloat(height)).fill()
        }
    }

    func drawMeter(_ group: [Int?], x: CGFloat, contrast: Bool) {
        guard group[0] != nil else {
            NSColor.black.set()
            let outline = NSBezierPath(rect: NSRect(x: x + 0.5, y: 1.5, width: 7, height: 13))
            outline.setLineDash([2, 1], count: 2, phase: 0)
            outline.lineWidth = 1
            outline.stroke()
            return
        }
        for (i, level) in group.enumerated() {
            for slot in 0..<5 {
                let alpha: CGFloat = slot < (level ?? 0) ? 1 : (contrast ? 0.45 : 0.26)
                NSColor.black.withAlphaComponent(alpha).set()
                let rect = NSRect(x: x + CGFloat(i * 5), y: CGFloat(13 - slot * 3),
                                  width: group.count == 1 ? 8 : 3, height: 2)
                if slot == 0 || slot == 4 {
                    NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
                } else {
                    rect.fill()
                }
            }
        }
    }

    func columnWidth(_ item: StatusMetricCell) -> CGFloat { item.metric == .network ? 34 : 28 }

    func drawColumn(_ item: StatusMetricCell, center: CGFloat, contrast: Bool) {
        func line(_ text: String, _ y: CGFloat, _ font: NSFont, _ alpha: CGFloat) {
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black.withAlphaComponent(alpha)]
            let string = text as NSString
            let size = string.size(withAttributes: attrs)
            let point = NSPoint(x: (center * 2 - size.width).rounded() / 2, y: y - size.height / 2)
            string.draw(at: point, withAttributes: attrs)
        }
        if let up = item.secondaryText {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .semibold)
            line("↓" + item.valueText, 4, font, 0.95)
            line("↑" + up, 12, font, 0.72)
        } else {
            line(item.metric.tag, 3.5, .boldSystemFont(ofSize: 7), contrast ? 0.92 : 0.68)
            line(item.valueText, 11.5, .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold), 1)
        }
    }
}

struct StatusGlyphs: Equatable {
    var activity: Bool
    var warning: Bool

    var descriptions: [String] {
        (activity ? ["에이전트가 조회 중"] : []) + (warning ? ["시스템 경고"] : [])
    }

    var image: NSImage? {
        guard activity || warning else { return nil }
        let gap = S.xs
        let height = S.warningGlyph
        let width = (activity ? S.statusGlyph : 0) + (warning ? height : 0) + (activity && warning ? gap : 0)
        let result = NSImage(size: NSSize(width: width, height: height), flipped: true) { rect in
            NSColor.black.set()
            if activity {
                let w = S.statusGlyph
                let x = w / 2, y = rect.midY
                let diamond = NSBezierPath()
                diamond.move(to: NSPoint(x: x, y: y - x))
                diamond.line(to: NSPoint(x: w, y: y))
                diamond.line(to: NSPoint(x: x, y: y + x))
                diamond.line(to: NSPoint(x: 0, y: y))
                diamond.line(to: NSPoint(x: x, y: y))
                diamond.line(to: NSPoint(x: S.xxs, y: y - S.xxs))
                diamond.close()
                diamond.fill()
            }
            if warning {
                let x = rect.maxX - height, mid = x + height / 2
                let triangle = NSBezierPath()
                triangle.move(to: NSPoint(x: mid, y: 1))
                triangle.line(to: NSPoint(x: rect.maxX - 1, y: height - 1))
                triangle.line(to: NSPoint(x: x + 1, y: height - 1))
                triangle.close()
                triangle.move(to: NSPoint(x: mid, y: S.xs + 1))
                triangle.line(to: NSPoint(x: mid, y: S.md))
                triangle.lineWidth = 1.25
                triangle.stroke()
                NSBezierPath(ovalIn: NSRect(x: mid - 0.75, y: height - S.xs, width: 1.5, height: 1.5)).fill()
            }
            return true
        }
        result.isTemplate = true
        result.accessibilityDescription = descriptions.joined(separator: " · ")
        return result
    }
}
