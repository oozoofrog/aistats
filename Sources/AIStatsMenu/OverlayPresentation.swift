import Foundation

struct OverlayPresentation: Equatable {
    let strain: SystemStrain
    let cells: [StatusMetricCell]
    let showUpload: Bool
    let agentCount: Int
    let agentActive: Bool
    let sparkPhase: Double?
    var worstFault: ComponentFault { strain.faults.values.max() ?? .none }
    var showsAgentBadge: Bool { agentCount > 0 || agentActive }

    init(screen: ScreenSnapshot, agentActiveRecently: Bool, options: DisplayOptions) {
        let strain = SystemStrain(screen.sample)
        self.strain = strain
        agentCount = screen.agents.count
        agentActive = agentActiveRecently
        let selected = screen.menuBarOptions.normalized().metrics
        let metrics = selected.isEmpty ? MenuBarOptions().metrics : selected
        if let sample = screen.sample {
            let alerts = MenuBarMetric.allCases.filter { metric in
                !metrics.contains(metric) && strain.faults.keys.contains { $0.rawValue == metric.rawValue }
            }
            let visible = metrics + alerts
            cells = visible.map { StatusMetricCell($0, sample: sample, strain: strain) }
            // Show the busier direction, even within one heat-bar band.
            showUpload = visible.contains(.network)
                && sample.network.sentBytesPerSecond > sample.network.receivedBytesPerSecond
        } else {
            showUpload = false
            cells = []
        }
        if strain.faults.isEmpty && strain.tier != .cyberpsychosis {
            sparkPhase = nil
        } else if options.reduceMotion {
            sparkPhase = SparkGeometry.restingPhase
        } else {
            let step = screen.revision % UInt64(SparkGeometry.steps)
            sparkPhase = (Double(step) + 0.5) / Double(SparkGeometry.steps)
        }
    }

    var cellWidth: CGFloat { 64 - 6 * CGFloat(max(0, cells.count - 3)) }
    var badgeWidth: CGFloat { showsAgentBadge ? 44 + CGFloat(max(0, String(agentCount).count - 1)) * 9 : 0 }

    func estimatedSize(unlocked: Bool) -> CGSize {
        let readings = cells.isEmpty ? 128 : CGFloat(cells.count) * cellWidth
        return CGSize(width: 56 + readings + badgeWidth + (unlocked ? 66 : 0), height: 48)
    }
}

extension OverlayPresentation {
    var tint: RGB {
        switch worstFault {
        case .none: Ink.ground.rgb
        case .warning: Ink.ground.rgb.toward(Ink.amber.rgb, by: 0.15)
        case .critical: Ink.ground.rgb.toward(RGB(hex: 0xEB1743), by: 0.23)
        }
    }
}
