import AppKit

struct StatusPresentation: Equatable {
    static let placeholder = "AIStats"
    /// The menu bar text changes at most this often. Each change costs AppKit a redraw and a replicant snapshot,
    /// most of the app's idle CPU at the 2 s sample rate. Glyphs and the tooltip still change at once.
    static let titleInterval: TimeInterval = 4

    let title: String
    let tooltip: String
    let glyphs: StatusGlyphs

    init(title: String, tooltip: String, glyphs: StatusGlyphs) {
        self.title = title
        self.tooltip = tooltip
        self.glyphs = glyphs
    }

    @MainActor
    init(model: AppModel) {
        let screen = model.screen
        title = screen.sample.map(AppModel.title(for:)) ?? Self.placeholder
        tooltip = screen.agents.isEmpty ? "AIStats" : "AIStats · 에이전트 \(screen.agents.count)개 연결됨"
        glyphs = StatusGlyphs(activity: model.agentActiveRecently, warning: model.hasWarning)
    }

    /// Keeps the shown readings until `titleInterval` has passed since they were written (`written`, system uptime).
    /// Half a refresh of slack lets the sample that lands about `titleInterval` later through despite timer jitter.
    /// The first readings replace the placeholder at once.
    func holdingTitle(of last: Self?, writtenAt written: TimeInterval?, now: TimeInterval) -> Self {
        guard let last, let written, title != last.title, last.title != Self.placeholder, title != Self.placeholder,
              now - written < Self.titleInterval - AppModel.refreshInterval / 2 else { return self }
        return Self(title: last.title, tooltip: tooltip, glyphs: glyphs)
    }

    @MainActor
    func apply(to button: NSStatusBarButton, after last: Self?) {
        if title != last?.title {
            button.title = title
            PanelTrace.event("Status write", "", "title")
        }
        if glyphs != last?.glyphs {
            button.image = glyphs.image
            PanelTrace.event("Status write", "", "image")
        }
        if tooltip != last?.tooltip {
            button.toolTip = tooltip
            PanelTrace.event("Status write", "", "tooltip")
        }
        if title != last?.title || glyphs != last?.glyphs {
            let labels = title == Self.placeholder ? [title] : ["AIStats", title]
            button.setAccessibilityLabel((labels + glyphs.descriptions).joined(separator: " · "))
            PanelTrace.event("Status write", "", "accessibility")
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
