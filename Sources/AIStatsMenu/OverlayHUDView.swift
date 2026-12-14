import SwiftUI

struct OverlayHUDView: View {
    let presentation: OverlayPresentation
    let theme: Theme
    let isUnlocked: Bool
    let fixtureBackdrop: Bool
    let onLock: () -> Void

    private let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    private var rim: Color {
        if theme.options.increaseContrast { return Ink.focus.color }
        if isUnlocked { return Ink.yellow.color }
        if !theme.options.gutterEffects { return Ink.focus.color }
        switch presentation.worstFault {
        case .critical: return Color(red: 1, green: 0.19, blue: 0.32)
        case .warning: return Ink.amber.color
        case .none: return Ink.cyan.color.opacity(presentation.agentActive ? 1 : 0.35)
        }
    }

    var body: some View {
        let size = presentation.estimatedSize(unlocked: isUnlocked)
        HStack(spacing: 0) {
            gauge.frame(width: 12, height: 32).padding(.trailing, 10)
            if presentation.cells.isEmpty {
                Text("AISTATS  ···").font(Theme.TypeRole.instrument.font)
                    .foregroundStyle(Ink.cyan.color).frame(width: 128)
            }
            ForEach(presentation.cells, id: \.metric) { cell in
                reading(cell).frame(width: presentation.cellWidth)
            }
            if presentation.showsAgentBadge { badge }
            if isUnlocked {
                HStack(spacing: 5) {
                    Text("⠿").font(.system(size: 15)).accessibilityHidden(true)
                    Button(action: onLock) {
                        Text("고정")
                            .font(.system(size: 11, weight: .bold))
                            .frame(width: 40, height: 26)
                            .background(Ink.yellow.color.opacity(0.12), in: Capsule())
                            .overlay(Capsule().strokeBorder(Ink.yellow.color))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(Ink.yellow.color)
                .frame(width: 66, alignment: .trailing)
            }
        }
        .lineLimit(1)
        .shadow(color: Ink.ground.color.opacity(0.85), radius: 1.5, y: 1)
        .frame(width: size.width, height: size.height)
        .background {
            if !theme.options.gutterEffects {
                Ink.ground.color
            } else if fixtureBackdrop {
                LinearGradient(colors: [Ink.muted.color.opacity(0.24), .clear, Ink.blue.color.opacity(0.09)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .background(presentation.tint.color.opacity(0.91))
                    .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .clear],
                                                               startPoint: .top, endPoint: .center), lineWidth: 1))
            }
        }
        .overlay(reticle.allowsHitTesting(false))
        .overlay(shape.strokeBorder(rim, lineWidth: theme.boundary).allowsHitTesting(false))
        .clipShape(shape)
        .environment(\.panelTheme, theme)
        .accessibilityHidden(!isUnlocked)
    }

    private var gauge: some View {
        let strain = presentation.strain
        let ink: Ink = strain.tier == .cyberpsychosis ? .danger : strain.tier == .elevated ? .amber : .cyan
        let count = strain.score >= 80 ? (strain.score >= 90 ? 7 : 6) : (strain.score * 5 + 79) / 80
        return Canvas { context, _ in
            for i in 0..<7 {
                let slot = CGRect(x: 3, y: 29 - i * 5 + (i > 4 ? 1 : 0), width: 9, height: 3)
                context.fill(Path(slot), with: .color(i < count ? ink.color : Ink.track.color))
            }
            var bracket = Path()
            bracket.addLines([CGPoint(x: 2, y: 0.5), CGPoint(x: 0.5, y: 0.5),
                              CGPoint(x: 0.5, y: 9.5), CGPoint(x: 2, y: 9.5)])
            context.stroke(bracket, with: .color(ink.color), lineWidth: 1)
        }
        .accessibilityElement()
        .accessibilityLabel(strain.accessibilityLabel)
    }

    private func reading(_ cell: StatusMetricCell) -> some View {
        let ink: Ink = cell.fault == .critical ? .danger : cell.fault == .warning ? .amber : .cyan
        let upload = cell.metric == .network && presentation.showUpload
        let text = cell.metric == .network && cell.available
            ? (upload ? "↑" + (cell.secondaryText ?? "") : "↓" + cell.valueText)
            : cell.available ? cell.compactPixelValue : "—"
        let segments = upload ? cell.secondarySegments : cell.segments
        return VStack(spacing: 1) {
            Text(cell.metric.tag + (cell.fault == .none ? "" : "!"))
                .font(.custom("Orbitron-Bold", fixedSize: 9)).tracking(0.7)
                .foregroundStyle(ink.color)
            Text(verbatim: text)
                .font(.custom("JetBrainsMono-Bold", fixedSize: 14)).monospacedDigit()
                .foregroundStyle(cell.fault == .none ? Ink.text.color : ink.color)
                .minimumScaleFactor(0.85)
            HeatBar(fraction: segments.map { Double($0) / 5 }, ink: ink, slots: 5)
                .frame(width: 40, height: 3)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cell.spoken)
    }

    private var badge: some View {
        let color = Ink.cyan.color.opacity(presentation.agentActive || theme.options.increaseContrast ? 1 : 0.7)
        return HStack(spacing: 4) {
            Rectangle().fill(color.opacity(0.45)).frame(width: 1, height: 24).padding(.trailing, 4)
            Text("◇").font(.system(size: 16, weight: .bold))
                .shadow(color: color, radius: presentation.agentActive ? 3 : 0)
            Text(verbatim: String(presentation.agentCount)).font(.custom("JetBrainsMono-Bold", fixedSize: 14))
        }
        .foregroundStyle(color)
        .frame(width: presentation.badgeWidth, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("에이전트 \(presentation.agentCount)개" + (presentation.agentActive ? ", 활동 중" : ""))
    }

    private var reticle: some View {
        Canvas { context, size in
            var marks = Path()
            for dx: CGFloat in [-1, 1] {
                for dy: CGFloat in [-1, 1] {
                    let x = dx > 0 ? 7.5 : size.width - 7.5
                    let y = dy > 0 ? 7.5 : size.height - 7.5
                    marks.addLines([CGPoint(x: x + dx * 5, y: y), CGPoint(x: x, y: y),
                                    CGPoint(x: x, y: y + dy * 5)])
                }
            }
            context.stroke(marks, with: .color(rim), lineWidth: 1)
            guard let phase = presentation.sparkPhase else { return }
            let severity = max(.warning, presentation.worstFault)
            let spark = SparkGeometry(rect: CGRect(x: 0, y: 0, width: 52, height: 3),
                                      fault: severity, phase: phase, seed: 7)
            context.clip(to: Path(CGRect(x: 0, y: 0, width: size.width, height: 7)))
            context.translateBy(x: size.width / 2 - 26, y: 2)
            context.scaleBy(x: 1, y: 0.45)
            var arcs = Path()
            for arc in spark.arcs { arcs.addLines(arc) }
            for dash in spark.dashes { arcs.addLines([dash.from, dash.to]) }
            context.stroke(arcs, with: .color(severity == .critical ? Ink.danger.color : Ink.amber.color), lineWidth: 3)
            context.stroke(arcs, with: .color(.white), lineWidth: 1)
        }
    }
}
