import StatsCore
import SwiftUI

/// Dimensions are percentages of the chassis, independent of the panel's scale.
/// The first package in a bank carries the callout.
struct MacAnatomyLayout {
    static let slotHeight: CGFloat = 60
    static let gap: CGFloat = 8
    static let stageHeight = 3 * slotHeight + 2 * gap

    let factor: MacFormFactor
    let aspect: CGFloat
    let fans: [CGRect]
    let components: [MetricID: [CGRect]]

    func anchor(_ id: MetricID) -> CGPoint {
        let rect = components[id]![0]
        // Land above the storage bank so the MEM and SSD traces stay separate.
        let y = id == .memory ? rect.minY + rect.height * 0.16 : rect.midY
        return CGPoint(x: id.onLeft ? rect.minX : rect.maxX, y: y)
    }

    init(_ factor: MacFormFactor) {
        self.factor = factor
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: x / 100, y: y / 100, width: w / 100, height: h / 100)
        }
        func cells(_ count: Int, top: CGFloat) -> [CGRect] {
            let step = 90 / CGFloat(count)
            return (0..<count).reversed().map { box(6 + CGFloat($0) * step, top, step - 2, 94 - top) }
        }
        switch factor {
        case .macMini:
            aspect = 1
            fans = [box(29, 4, 42, 42)]
            components = [
                .cpu: [box(27, 49, 27, 12)], .gpu: [box(27, 63, 27, 14)],
                .memory: [box(56, 49, 10, 28), box(15, 49, 10, 28)],
                .disk: [box(73, 54, 18, 23)], .network: [box(9, 84, 41, 9)],
                .battery: [box(55, 81, 35, 12)]
            ]
        case .macStudio:
            aspect = 1
            fans = [box(5, 4, 43, 43), box(52, 4, 43, 43)]
            components = [
                .cpu: [box(35, 49, 30, 13)], .gpu: [box(35, 64, 30, 15)],
                .memory: [box(67, 49, 10, 13), box(67, 64, 10, 15), box(23, 49, 10, 13), box(23, 64, 10, 15)],
                .disk: [box(82, 47, 12, 32), box(6, 47, 12, 32)],
                .network: [box(8, 85, 38, 9)], .battery: [box(50, 83, 42, 11)]
            ]
        case .macBookPro:
            aspect = 1.34
            fans = [box(4, 9, 23, 31), box(73, 9, 23, 31)]
            components = [
                .cpu: [box(32, 14, 22, 12)], .gpu: [box(32, 28, 22, 15)],
                .memory: [box(56, 14, 12, 29)], .disk: [box(72, 42, 17, 8)],
                .network: [box(4, 42, 19, 9), box(94, 40, 4, 11)], .battery: cells(6, top: 55)
            ]
        case .macBookAir:
            aspect = 1.46
            fans = []
            components = [
                .cpu: [box(27, 9, 24, 11)], .gpu: [box(27, 22, 24, 12)],
                .memory: [box(53, 9, 13, 25)], .disk: [box(71, 11, 19, 21)],
                .network: [box(4, 11, 10, 24)], .battery: cells(4, top: 39)
            ]
        case .iMac:
            aspect = 1.32
            fans = [box(4, 60, 17, 23), box(79, 60, 17, 23)]
            components = [
                .cpu: [box(26, 59, 21, 11)], .gpu: [box(26, 72, 21, 12)],
                .memory: [box(49, 59, 10, 25)], .disk: [box(63, 61, 13, 21)],
                .network: [box(12, 88, 31, 8)], .battery: [box(48, 88, 40, 8)]
            ]
        case .macPro:
            aspect = 0.62
            fans = [box(6, 7, 31, 19), box(6, 30, 31, 19), box(6, 53, 31, 19)]
            components = [
                .cpu: [box(43, 12, 26, 10)], .gpu: [box(43, 24, 26, 12)],
                .memory: [box(72, 12, 16, 24)], .disk: [box(43, 42, 44, 10)],
                .network: [box(90, 54, 6, 22)], .battery: [box(10, 81, 80, 13)]
            ]
        case .unknown:
            aspect = 0.88
            fans = []
            components = [
                .cpu: [box(23, 21, 34, 18)], .gpu: [box(23, 41, 34, 21)],
                .memory: [box(60, 21, 14, 41)], .disk: [box(79, 35, 14, 40)],
                .network: [box(6, 70, 29, 20)], .battery: [box(42, 74, 32, 16)]
            ]
        }
    }
}

private extension MetricID {
    static let left: [Self] = [.cpu, .gpu, .network]
    static let right: [Self] = [.memory, .disk, .battery]
    var onLeft: Bool { Self.left.contains(self) }

    func ink(_ metric: MetricDisplay) -> Ink {
        if !metric.available { return .muted }
        if metric.warning { return .amber }
        switch self {
        case .cpu: return .yellow
        case .gpu: return .magenta
        case .memory: return .cyan
        case .disk: return .text
        case .network: return .green
        case .battery: return .cyan
        }
    }
}

extension PanelData {
    func label(_ id: MetricID) -> (tag: String, name: String) {
        switch id {
        case .cpu: return ("CPU", "프로세서")
        case .gpu: return ("GPU", "그래픽")
        case .memory: return ("MEM", "메모리")
        case .disk: return ("DISK", "디스크")
        case .network: return ("NET", "네트워크")
        case .battery: return metrics[id] == nil ? ("PWR", "전원") : ("BAT", "배터리")
        }
    }

    func hardwareContext(_ id: MetricID) -> String {
        let hardware = screen.hardware
        switch id {
        case .cpu: return "\(hardware.chipName) · \(hardware.coreCount) CORE"
        case .gpu: return screen.sample?.gpu?.name ?? hardware.chipName
        case .memory: return Format.bytes(hardware.memoryBytes)
        case .disk: return screen.sample?.disk?.mountPath ?? ""
        case .network: return screen.sample?.network.interfaces.joined(separator: " · ") ?? ""
        case .battery: return hardware.modelName
        }
    }
}

struct MacAnatomyView: View {
    let data: PanelData
    @Binding var selection: MetricID
    let focus: FocusState<PanelFocus?>.Binding
    @Environment(\.panelTheme) private var theme

    var body: some View {
        GeometryReader { proxy in
            let width = min(100, (proxy.size.width * 0.30).rounded())
            HStack(spacing: 0) {
                column(MetricID.left).frame(width: width)
                MacSchematicCanvas(layout: MacAnatomyLayout(data.screen.hardware.formFactor),
                                   data: data, selection: selection, options: theme.options)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                column(MetricID.right).frame(width: width)
            }
        }
        .frame(height: MacAnatomyLayout.stageHeight)
    }

    private func column(_ ids: [MetricID]) -> some View {
        VStack(spacing: MacAnatomyLayout.gap) {
            ForEach(ids, id: \.self) { id in
                if let metric = data.display(id) { slot(id, metric) }
            }
        }
    }

    private func slot(_ id: MetricID, _ metric: MetricDisplay) -> some View {
        let label = data.label(id)
        let active = selection == id
        let color = id.ink(metric).color
        let shape = Chamfer(cut: S.smallChamfer)
        let status = metric.available ? (metric.warning ? "경고" : "정상") : "사용 불가"
        return Button {
            if selection != id {
                selection = id
                CyberSoundPlayer.shared.play(.select)
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 2) {
                    if active { Text("▸") }
                    Text(verbatim: label.tag).font(Theme.TypeRole.data.font.bold())
                    Spacer(minLength: 0)
                    Text(verbatim: label.name).font(.system(size: 10, weight: .medium))
                        .foregroundStyle(theme.detail)
                }
                HStack(spacing: 3) {
                    if !metric.available { Image(systemName: "minus.square") }
                    else if metric.warning { Image(systemName: "exclamationmark.triangle") }
                    Text(verbatim: metric.compactReading ?? metric.reading)
                        .font((id == .network || !metric.available ? Theme.TypeRole.data : .reading).font)
                        .monospacedDigit()
                }
                GeometryReader { bar in
                    Rectangle().fill(Ink.track.color)
                    if let fraction = metric.fraction {
                        Rectangle().fill(color).frame(width: bar.size.width * min(1, max(0, fraction)))
                    } else if metric.available {
                        HStack(spacing: 2) {
                            ForEach(0..<3) { _ in Rectangle().fill(color).frame(width: 5) }
                        }
                    }
                }.frame(height: 3)
            }
            .font(.system(size: 11, weight: .bold))
            .lineLimit(1)
            .minimumScaleFactor(0.78)
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity)
            .frame(height: MacAnatomyLayout.slotHeight)
            .background { CardSurface(cut: S.smallChamfer, outline: id.ink(metric), opacity: active ? 1 : 0.55) }
            .overlay {
                if active {
                    shape.strokeBorder(theme.options.increaseContrast ? Ink.focus.color : color, lineWidth: 2)
                }
                if focus.wrappedValue == .metric(id) {
                    shape.inset(by: -3).stroke(Ink.focus.color, lineWidth: 2)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focused(focus, equals: .metric(id))
        .accessibilityLabel([label.tag, label.name, metric.reading, status, active ? "선택됨" : ""]
            .filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct MacSchematicCanvas: View {
    let layout: MacAnatomyLayout
    let data: PanelData
    let selection: MetricID
    let options: DisplayOptions

    var body: some View {
        Canvas { context, size in
            let width = max(1, min(size.width - 18, (size.height - 26) * layout.aspect))
            let height = width / layout.aspect
            let board = CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2,
                               width: width, height: height)
            let transform = CGAffineTransform(translationX: board.minX, y: board.minY)
                .scaledBy(x: width, y: height)
            chassis(&context, board)
            for fan in layout.fans { blower(&context, fan.applying(transform)) }
            for id in MetricID.allCases {
                guard let metric = data.display(id), let bank = layout.components[id] else { continue }
                for (index, rect) in bank.enumerated() {
                    package(&context, rect.applying(transform), id, metric, stencil: index == 0)
                }
            }
            for ids in [MetricID.left, MetricID.right] {
                for (row, id) in ids.enumerated() {
                    guard let metric = data.display(id) else { continue }
                    let h = MacAnatomyLayout.slotHeight
                    let y = h / 2 + CGFloat(row) * (h + MacAnatomyLayout.gap)
                    let start = CGPoint(x: id.onLeft ? 0 : size.width, y: y)
                    leader(&context, start, layout.anchor(id).applying(transform),
                           ink: id.ink(metric), active: selection == id)
                }
            }
        }
    }

    private func chassis(_ context: inout GraphicsContext, _ board: CGRect) {
        let edge = options.increaseContrast ? Ink.text.color : Ink.blue.color
        let wire = edge.opacity(0.52)
        let radius: CGFloat = [.macMini, .macStudio].contains(layout.factor) ? board.width * 0.15 : 4
        let shell = Path(roundedRect: board, cornerRadius: radius)
        context.fill(shell, with: .color(Ink.surface.color))
        context.stroke(shell, with: .color(edge), lineWidth: options.increaseContrast ? 2 : 1)
        context.stroke(Path(roundedRect: board.insetBy(dx: 3, dy: 3), cornerRadius: max(1, radius - 2)),
                       with: .color(wire), lineWidth: 0.6)
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: board.minX + x * board.width, y: board.minY + y * board.height,
                   width: w * board.width, height: h * board.height)
        }
        var traces = Path()
        for i in 0..<5 {
            let d = CGFloat(i) * 0.025
            traces.move(to: rect(0.09 + d, 0.17, 0, 0).origin)
            traces.addLine(to: rect(0.09 + d, 0.38 - d, 0, 0).origin)
            traces.addLine(to: rect(0.42 + d, 0.71 - d, 0, 0).origin)
            traces.addLine(to: rect(0.88, 0.71 - d, 0, 0).origin)
            traces.addRect(rect(0.78, 0.09 + d, 0.09, 0.01))
        }
        for x in [0.08, 0.92] {
            for y in [0.08, 0.92] {
                traces.addEllipse(in: rect(x, y, 0, 0).insetBy(dx: -1.5, dy: -1.5))
            }
        }
        context.stroke(traces, with: .color(wire), lineWidth: 0.65)
        switch layout.factor {
        case .macBookAir, .macBookPro:
            context.fill(Path(rect(0.15, -0.04, 0.7, 0.04)), with: .color(edge))
            if layout.factor == .macBookAir {
                context.fill(Path(rect(0.18, 0.06, 0.75, 0.30)), with: .color(Ink.track.color))
            } else {
                let pipe = Path(roundedRect: rect(0.13, 0.07, 0.74, 0.18), cornerRadius: 5)
                context.stroke(pipe, with: .color(Ink.amber.color), lineWidth: 2)
            }
        case .iMac:
            let display = Path(rect(0.04, 0.04, 0.92, 0.49))
            context.fill(display, with: .color(Ink.ground.color))
            context.stroke(display, with: .color(wire))
            context.stroke(Path(rect(0.4, 1, 0.2, 0.12)), with: .color(edge))
            context.fill(Path(rect(0.32, 1.12, 0.36, 0.02)), with: .color(edge))
        case .macPro:
            for x in [0.09, 0.76] {
                context.stroke(Path(rect(x, -0.05, 0.15, 0.05)), with: .color(edge), lineWidth: 2)
                context.fill(Path(rect(x, 1, 0.15, 0.04)), with: .color(edge))
            }
            for index in 0..<5 {
                context.stroke(Path(rect(0.43, 0.56 + CGFloat(index) * 0.045, 0.42, 0.02)), with: .color(wire))
            }
        default: break
        }
        let soc = layout.components[.cpu]![0].union(layout.components[.gpu]![0])
        let frame = rect(soc.minX, soc.minY, soc.width, soc.height).insetBy(dx: -1.5, dy: -1.5)
        context.stroke(Path(frame), with: .color(Ink.text.color.opacity(0.8)), lineWidth: 0.6)
    }

    private func blower(_ context: inout GraphicsContext, _ box: CGRect) {
        var fan = context
        fan.translateBy(x: box.midX, y: box.midY)
        let r = min(box.width, box.height) / 2
        func ring(_ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))
        }
        fan.fill(ring(r), with: .color(Ink.ground.color))
        fan.stroke(ring(r), with: .color(Ink.muted.color))
        fan.stroke(ring(r * 0.82), with: .color(Ink.track.color))
        fan.stroke(ring(r * 0.22), with: .color(Ink.cyan.color))
        var vane = Path()
        vane.move(to: CGPoint(x: r * 0.28, y: 0))
        vane.addQuadCurve(to: CGPoint(x: r * 0.74, y: r * 0.42),
                          control: CGPoint(x: r * 0.68, y: 0))
        for _ in 0..<19 {
            fan.stroke(vane, with: .color(Ink.muted.color), lineWidth: 0.75)
            fan.rotate(by: .degrees(360 / 19))
        }
    }

    private func package(_ context: inout GraphicsContext, _ rect: CGRect, _ id: MetricID,
                         _ metric: MetricDisplay, stencil: Bool) {
        let active = id == selection
        let ink = id.ink(metric).color
        let outline = options.increaseContrast && metric.available ? Ink.text.color : ink
        let shape = Path(roundedRect: rect, cornerRadius: 1)
        let level = max(0, min(1, metric.fraction ?? 0))
        context.fill(shape, with: .color(Ink.ground.color))
        if active && options.gutterEffects {
            var glow = context
            glow.addFilter(.blur(radius: 3))
            glow.stroke(shape, with: .color(ink), lineWidth: 3)
        }
        context.fill(shape, with: .color(ink.opacity(0.09 + level * 0.21)))
        context.stroke(shape, with: .color(outline),
                       style: StrokeStyle(lineWidth: active || options.increaseContrast ? 2 : 1,
                                          dash: metric.available ? [] : [2, 2]))
        if active {
            var ticks = Path()
            for x: CGFloat in [-1, 1] {
                for y: CGFloat in [-1, 1] {
                    let p = CGPoint(x: rect.midX + x * (rect.width / 2 + 2), y: rect.midY + y * (rect.height / 2 + 2))
                    ticks.move(to: CGPoint(x: p.x - x * 3, y: p.y))
                    ticks.addLine(to: p)
                    ticks.addLine(to: CGPoint(x: p.x, y: p.y - y * 3))
                }
            }
            context.stroke(ticks, with: .color(Ink.text.color), lineWidth: 1.3)
        }
        guard stencil else {
            let cap = CGRect(x: rect.minX + 2, y: rect.minY + 2, width: max(1, rect.width - 4), height: 2)
            context.fill(Path(cap), with: .color(ink.opacity(0.65)))
            return
        }
        let tag: String
        switch id {
        case .network: tag = "I/O"
        case .disk: tag = "SSD"
        case .battery: tag = data.metrics[id] == nil ? "PSU" : "BAT"
        default: tag = data.label(id).tag
        }
        var lettering = context
        lettering.translateBy(x: rect.midX, y: rect.midY)
        if rect.height > rect.width { lettering.rotate(by: .degrees(-90)) }
        if max(rect.width, rect.height) >= 16 && min(rect.width, rect.height) >= 7.5 {
            let text = Text(verbatim: tag).font(.system(size: 7, weight: .bold, design: .monospaced))
                .foregroundColor(Ink.text.color)
            lettering.draw(text, at: .zero)
        }
    }

    private func leader(_ context: inout GraphicsContext, _ start: CGPoint, _ end: CGPoint, ink: Ink, active: Bool) {
        let sign: CGFloat = start.x == 0 ? 1 : -1
        let length = min(abs(end.y - start.y), max(0, abs(end.x - start.x) - 8), 23)
        let elbow = CGPoint(x: start.x + 5 * sign, y: end.y + (start.y > end.y ? length : -length))
        var path = Path()
        path.move(to: start)
        path.addLine(to: CGPoint(x: elbow.x, y: start.y))
        path.addLine(to: elbow)
        path.addLine(to: CGPoint(x: elbow.x + sign * length, y: end.y))
        path.addLine(to: end)
        context.stroke(path, with: .color(Ink.ground.color), lineWidth: 3)
        context.stroke(path, with: .color(ink.color), lineWidth: active ? 2 : 1)
        let dot = Path(ellipseIn: CGRect(origin: end, size: .zero).insetBy(dx: -2, dy: -2))
        context.fill(dot, with: .color(ink.color))
        context.stroke(dot, with: .color(Ink.ground.color))
    }
}
