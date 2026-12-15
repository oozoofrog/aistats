import AppKit
import CydeckCore

private extension MenuBarMetric {
    var metricID: MetricID {
        switch self {
        case .cpu: return .cpu
        case .gpu: return .gpu
        case .memory: return .memory
        case .disk: return .disk
        case .network: return .network
        }
    }
}

struct StatusMetricCell: Equatable {
    let metric: MenuBarMetric
    var valueText = "—"
    var compactPixelValue = "---"
    var secondaryText: String?
    var segments: Int?
    var secondarySegments: Int?
    var fault: ComponentFault = .none
    var available: Bool { segments != nil }

    init(_ metric: MenuBarMetric, sample: Snapshot, strain: SystemStrain? = nil) {
        self.metric = metric
        let resolvedStrain = strain ?? SystemStrain(sample)
        self.fault = resolvedStrain.fault(metric.metricID)
        guard sample.isAvailable(metric.rawValue) else { return }

        switch metric {
        case .cpu:
            setPercent(sample.cpu.usagePercent)
        case .gpu:
            if let value = sample.gpu?.usagePercent { setPercent(value) }
        case .memory:
            if sample.memory.totalBytes > 0 { setPercent(sample.memory.usedPercent) }
        case .disk:
            guard let disk = sample.disk, disk.totalBytes > 0 else { return }
            let compact = Self.compactBytes(disk.availableBytes)
            valueText = Format.bytes(disk.availableBytes)
            compactPixelValue = compact
            let used = Double(disk.totalBytes - min(disk.totalBytes, disk.availableBytes))
            let usedPercent = (used / Double(disk.totalBytes)) * 100
            segments = min(5, max(0, Int((usedPercent + 19) / 20)))
        case .network:
            let down = sample.network.receivedBytesPerSecond
            let up = sample.network.sentBytesPerSecond
            guard down.isFinite, up.isFinite, down >= 0, up >= 0 else { return }
            let (downText, downSeg) = Self.rate(down)
            let (upText, upSeg) = Self.rate(up)
            valueText = downText
            compactPixelValue = downText
            secondaryText = upText
            segments = downSeg
            secondarySegments = upSeg
        }
    }

    private mutating func setPercent(_ value: Double) {
        guard value.isFinite else { return }
        let percent = Int(min(100, max(0, value)).rounded())
        valueText = "\(percent)%"
        compactPixelValue = "\(percent)%"
        segments = (percent + 19) / 20
    }

    private static func compactBytes(_ bytes: UInt64) -> String {
        let gib = Double(bytes) / 1_073_741_824
        if gib >= 1024 {
            let tib = gib / 1024
            return String(format: tib < 9.95 ? "%.1fT" : "%.0fT", tib)
        }
        if gib >= 1 {
            return String(format: gib < 9.95 ? "%.1fG" : "%.0fG", gib)
        }
        let mib = max(0, Double(bytes) / 1_048_576)
        return String(format: "%.0fM", mib)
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
        guard available else { return L10n.text("status.unavailable", metric.tag) }
        let faultNote = fault == .none ? "" : " (\(fault.label))"
        if let secondaryText { return L10n.text("status.network", valueText, secondaryText) }
        if metric == .disk { return L10n.text("status.disk", valueText, faultNote) }
        return "\(metric.tag) \(valueText)\(faultNote)"
    }
}

struct StatusRenderSpec: Equatable {
    var items: [StatusMetricCell]
    var hiddenAlerts: [StatusMetricCell]
    var chipBars: [Int]
    var strainScore: Int
    var strainTier: StrainTier
    var systemWorstFault: ComponentFault
    let glyphs: StatusGlyphs
    let increaseContrast: Bool
    let isDarkAppearance: Bool
    let isPlaceholder: Bool

    var strainLevel: Int {
        guard strainScore > 0 else { return 0 }
        if strainScore >= SystemStrain.overdriveScore {
            return strainScore >= 90 ? 7 : 6
        }
        return min(5, max(1, (strainScore * 5 + 79) / 80))
    }

    var worstFault: ComponentFault {
        let itemMax = items.map(\.fault).max() ?? .none
        let hiddenMax = hiddenAlerts.map(\.fault).max() ?? .none
        let glyphFault: ComponentFault = glyphs.warning ? .warning : .none
        return max(systemWorstFault, max(itemMax, max(hiddenMax, glyphFault)))
    }
}

struct StatusPresentation: Equatable {
    static let placeholder = "Cydeck"
    static let titleInterval: TimeInterval = 4

    private(set) var title: String
    let tooltip: String
    let options: MenuBarOptions
    private(set) var renderSpec: StatusRenderSpec
    var glyphs: StatusGlyphs { renderSpec.glyphs }

    /// Legacy initializer kept for throttle unit tests.
    init(title: String, tooltip: String, glyphs: StatusGlyphs) {
        self.title = title
        self.tooltip = tooltip
        options = MenuBarOptions(metrics: [])
        renderSpec = StatusRenderSpec(
            items: [], hiddenAlerts: [], chipBars: [0, 0, 0],
            strainScore: 0, strainTier: .nominal, systemWorstFault: .none,
            glyphs: glyphs, increaseContrast: false, isDarkAppearance: true,
            isPlaceholder: title == Self.placeholder
        )
    }

    @MainActor
    init(model: AppModel, increaseContrast: Bool = false, isDarkAppearance: Bool = true) {
        self.init(sample: model.screen.sample, options: model.menuBarOptions,
                  glyphs: StatusGlyphs(activity: model.agentActiveRecently, warning: model.hasWarning),
                  increaseContrast: increaseContrast, isDarkAppearance: isDarkAppearance,
                  agentCount: model.screen.agents.count)
    }

    init(sample: Snapshot?, options: MenuBarOptions, glyphs: StatusGlyphs = .init(activity: false, warning: false),
         increaseContrast: Bool = false, isDarkAppearance: Bool = true, agentCount: Int = 0) {
        let options = options.normalized()
        self.options = options
        let strain = SystemStrain(sample)

        let items: [StatusMetricCell]
        let hiddenAlerts: [StatusMetricCell]
        let chipBars: [Int]
        if let sample {
            items = options.metrics.map { StatusMetricCell($0, sample: sample, strain: strain) }
            // In HUD mode (1+ metrics chosen), auto-surface any faulted hidden metric so severe pressure is never silent.
            // In 0-metric chip mode, the live chip icon itself signals faults with border color and sparks.
            hiddenAlerts = options.metrics.isEmpty ? [] : MenuBarMetric.allCases.compactMap { metric in
                guard !options.metrics.contains(metric), strain.fault(metric.metricID) != .none else { return nil }
                return StatusMetricCell(metric, sample: sample, strain: strain)
            }
            let cpuBar = Self.chipBarLevel(sample.isAvailable("cpu") ? sample.cpu.usagePercent : nil)
            let gpuBar = Self.chipBarLevel(sample.isAvailable("gpu") ? sample.gpu?.usagePercent : nil)
            let memBar = Self.chipBarLevel(sample.isAvailable("memory") && sample.memory.totalBytes > 0 ? sample.memory.usedPercent : nil)
            chipBars = [cpuBar, gpuBar, memBar]
        } else {
            items = []
            hiddenAlerts = []
            chipBars = [2, 4, 3]
        }

        let effectiveGlyphs = StatusGlyphs(
            activity: glyphs.activity,
            warning: glyphs.warning || !strain.faults.isEmpty || strain.tier == .cyberpsychosis
        )
        renderSpec = StatusRenderSpec(
            items: items,
            hiddenAlerts: hiddenAlerts,
            chipBars: chipBars,
            strainScore: strain.score,
            strainTier: strain.tier,
            systemWorstFault: strain.faults.values.max() ?? .none,
            glyphs: effectiveGlyphs,
            increaseContrast: increaseContrast,
            isDarkAppearance: isDarkAppearance,
            isPlaceholder: sample == nil
        )
        title = ""

        var tooltipParts = [Self.placeholder]
        if let sample {
            tooltipParts.append(L10n.text("status.load", strain.score, strain.tier.label))
            let spokenMetrics = items.isEmpty
                ? [MenuBarMetric.cpu, .gpu, .memory].map { StatusMetricCell($0, sample: sample, strain: strain).spoken }
                : items.map(\.spoken)
            tooltipParts += spokenMetrics
            tooltipParts += hiddenAlerts.map(\.spoken)
        }
        if agentCount > 0 { tooltipParts.append(L10n.text("status.agents", agentCount)) }
        tooltip = tooltipParts.joined(separator: " · ")
    }

    private static func chipBarLevel(_ percent: Double?) -> Int {
        guard let percent, percent.isFinite else { return 0 }
        return min(6, max(1, Int((min(100, max(0, percent)) * 6 / 100).rounded())))
    }

    var accessibilityLabel: String {
        var readings = renderSpec.items.map(\.spoken) + renderSpec.hiddenAlerts.map(\.spoken)
        if readings.isEmpty, !title.isEmpty, title != Self.placeholder { readings = [title] }
        let strainText = renderSpec.isPlaceholder ? [] : [L10n.text("status.strain", renderSpec.strainScore, renderSpec.strainTier.label)]
        return ([Self.placeholder] + strainText + readings + glyphs.descriptions).joined(separator: " · ")
    }

    struct ReadingSignature: Equatable {
        let title: String
        let items: [StatusMetricCell]
        let hiddenAlerts: [StatusMetricCell]
        let chipBars: [Int]
        let strainScore: Int
        let placeholder: Bool
    }

    var readingSignature: ReadingSignature {
        ReadingSignature(
            title: title, items: renderSpec.items, hiddenAlerts: renderSpec.hiddenAlerts,
            chipBars: renderSpec.chipBars, strainScore: renderSpec.strainScore,
            placeholder: renderSpec.isPlaceholder
        )
    }

    /// Throttle routine numeric updates for 4s while letting fault, tier, glyph, option, or appearance changes apply immediately.
    func holdingTitle(of last: Self?, writtenAt written: TimeInterval?, now: TimeInterval) -> Self {
        guard let last, let written, !last.renderSpec.isPlaceholder, !renderSpec.isPlaceholder,
              options == last.options,
              renderSpec.increaseContrast == last.renderSpec.increaseContrast,
              renderSpec.isDarkAppearance == last.renderSpec.isDarkAppearance,
              renderSpec.strainTier == last.renderSpec.strainTier,
              renderSpec.worstFault == last.renderSpec.worstFault,
              renderSpec.hiddenAlerts.map(\.metric) == last.renderSpec.hiddenAlerts.map(\.metric),
              renderSpec.items.map(\.fault) == last.renderSpec.items.map(\.fault),
              now - written < Self.titleInterval - AppModel.refreshInterval / 2 else { return self }
        var held = self
        held.title = last.title
        held.renderSpec.items = last.renderSpec.items
        held.renderSpec.hiddenAlerts = last.renderSpec.hiddenAlerts
        held.renderSpec.chipBars = last.renderSpec.chipBars
        held.renderSpec.strainScore = last.renderSpec.strainScore
        return held
    }

    enum Artwork: Equatable {
        case liveChip(bars: [Int], strainLevel: Int, worstFault: ComponentFault)
        case hud(items: [StatusMetricCell], hiddenAlerts: [StatusMetricCell], strainLevel: Int, strainTier: StrainTier)
    }

    struct ImageKey: Equatable {
        let artwork: Artwork
        let agentActive: Bool
        let increaseContrast: Bool
        let isDarkAppearance: Bool

        var hasColorEmission: Bool {
            if agentActive { return true }
            switch artwork {
            case .liveChip(_, let strainLevel, let worstFault):
                return worstFault != .none || strainLevel >= 5
            case .hud(let items, let hiddenAlerts, _, let strainTier):
                return strainTier != .nominal || !hiddenAlerts.isEmpty || items.contains { $0.fault != .none }
            }
        }

        var image: NSImage { PixelMenuBarRenderer.render(self) }
    }

    var imageKey: ImageKey {
        let spec = renderSpec
        let artwork: Artwork
        if spec.items.isEmpty && spec.hiddenAlerts.isEmpty {
            let chipStrain = min(6, max(0, (spec.strainScore * 6 + 99) / 100))
            artwork = .liveChip(bars: spec.chipBars, strainLevel: chipStrain, worstFault: spec.worstFault)
        } else {
            artwork = .hud(
                items: spec.items,
                hiddenAlerts: spec.hiddenAlerts,
                strainLevel: spec.strainLevel,
                strainTier: spec.strainTier
            )
        }
        return ImageKey(
            artwork: artwork,
            agentActive: spec.glyphs.activity,
            increaseContrast: spec.increaseContrast,
            isDarkAppearance: spec.isDarkAppearance
        )
    }

    var image: NSImage? {
        if !title.isEmpty { return nil }
        return imageKey.image
    }

    @MainActor
    func apply(to button: NSStatusBarButton, after last: Self?) {
        if title != last?.title {
            button.title = title
            PanelTrace.event("Status write", "", "title")
        }
        let key = imageKey
        if key != last?.imageKey || button.image == nil {
            let rendered = title.isEmpty ? key.image : nil
            button.image = rendered
            button.imagePosition = title.isEmpty ? .imageOnly : (rendered == nil ? .noImage : .imageLeading)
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

struct StatusGlyphs: Equatable {
    var activity: Bool
    var warning: Bool

    var descriptions: [String] {
        (activity ? [L10n.text("status.activity")] : []) + (warning ? [L10n.text("status.warning")] : [])
    }
}
