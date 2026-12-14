import StatsCore
import SwiftUI

/// Dimensions are percentages of the chassis, independent of the panel's scale.
/// The first package in a bank carries the callout.
struct MacAnatomyLayout: Equatable {
    static let slotHeight: CGFloat = 60
    static let gap: CGFloat = 8
    static let stageHeight = 3 * slotHeight + 2 * gap

    let factor: MacFormFactor
    let aspect: CGFloat
    let fans: [CGRect]
    let components: [MetricID: [CGRect]]

    static let gaugeGap: CGFloat = 4

    /// Gauge and slot column widths for a stage width: 26 pt gauge at the 380 pt panel, 22 pt at 320 pt.
    static func columns(for width: CGFloat) -> (gauge: CGFloat, column: CGFloat) {
        let gauge: CGFloat = width < 320 ? 22 : 26
        return (gauge, min(100, ((width - gauge - gaugeGap) * 0.30).rounded()))
    }

    /// The chassis rect inside the schematic canvas.
    func board(in size: CGSize) -> CGRect {
        let width = max(1, min(size.width - 18, (size.height - 26) * aspect))
        let height = width / aspect
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    func transform(in size: CGSize) -> CGAffineTransform {
        let board = board(in: size)
        return CGAffineTransform(translationX: board.minX, y: board.minY).scaledBy(x: board.width, y: board.height)
    }

    /// Callout trace from a slot card's edge to the component, in canvas points.
    func leader(_ id: MetricID, in size: CGSize) -> [CGPoint] {
        let row = CGFloat((MetricID.left.firstIndex(of: id) ?? MetricID.right.firstIndex(of: id)) ?? 0)
        let h = Self.slotHeight
        let start = CGPoint(x: id.onLeft ? 0 : size.width, y: h / 2 + row * (h + Self.gap))
        let end = anchor(id).applying(transform(in: size))
        let sign: CGFloat = id.onLeft ? 1 : -1
        let length = min(abs(end.y - start.y), max(0, abs(end.x - start.x) - 8), 23)
        let elbow = CGPoint(x: start.x + 5 * sign, y: end.y + (start.y > end.y ? length : -length))
        return [start, CGPoint(x: elbow.x, y: start.y), elbow, CGPoint(x: elbow.x + sign * length, y: end.y), end]
    }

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

extension MetricID {
    static let left: [Self] = [.cpu, .gpu, .network]
    static let right: [Self] = [.memory, .disk, .battery]
    var onLeft: Bool { Self.left.contains(self) }
    var seed: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }

    func ink(_ metric: MetricDisplay, _ fault: ComponentFault = .none) -> Ink {
        if !metric.available { return .muted }
        if fault == .critical { return .danger }
        if fault == .warning || metric.warning { return .amber }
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
        case .cpu: return ("CPU", L10n.text("metric.processor"))
        case .gpu: return ("GPU", L10n.text("metric.graphics"))
        case .memory: return ("MEM", L10n.text("metric.memory"))
        case .disk: return ("DISK", L10n.text("metric.disk"))
        case .network: return ("NET", L10n.text("metric.network"))
        case .battery: return metrics[id] == nil ? ("PWR", L10n.text("metric.power")) : ("BAT", L10n.text("metric.battery"))
        }
    }

    /// The fault shown on a slot: the measured fault, or the metric's own warning flag.
    func slotFault(_ id: MetricID) -> ComponentFault {
        max(fault(id), display(id)?.warning == true ? .warning : .none)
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
    /// The `.spark` loop. Only the stage and gauge observe it.
    var sparkCell: FrameCell? = nil
    /// Pins the spark phase for fixtures and tests.
    var staticSparkPhase: Double? = nil
    var sheddingMotion: Bool = false
    @Environment(\.panelTheme) private var theme

    var body: some View {
        GeometryReader { proxy in
            let columns = MacAnatomyLayout.columns(for: proxy.size.width)
            let layout = MacAnatomyLayout(data.screen.hardware.formFactor)
            HStack(spacing: 0) {
                CyberpsychosisGauge(strain: data.strain, options: theme.options, sparkCell: sparkCell,
                                    staticPhase: staticSparkPhase)
                    .frame(width: columns.gauge)
                    .padding(.trailing, MacAnatomyLayout.gaugeGap)
                column(MetricID.left, width: columns.column).frame(width: columns.column)
                let readings = CutawayReadings(data.screen, strain: data.strain, options: theme.options, metrics: data.metrics)
                SparkPhaseReader(cell: staticSparkPhase == nil && !readings.faults.isEmpty ? sparkCell : nil) { phase in
                    SwiftalMacStageView(scene: SwiftalMacSchematic(
                        layout: layout, readings: readings, selection: selection, options: theme.options,
                        phase: staticSparkPhase ?? phase ?? SparkGeometry.restingPhase
                    ), soundEnabled: data.screen.soundEnabled, sheddingMotion: sheddingMotion) { selection = $0 }
                }
                .accessibilityHidden(true)
                column(MetricID.right, width: columns.column).frame(width: columns.column)
            }
        }
        .frame(height: MacAnatomyLayout.stageHeight)
    }

    private func column(_ ids: [MetricID], width: CGFloat) -> some View {
        VStack(spacing: MacAnatomyLayout.gap) {
            ForEach(ids, id: \.self) { id in
                if let metric = data.display(id) { slot(id, metric, compact: width < 90 && L10n.language == .en) }
            }
        }
    }

    private func slot(_ id: MetricID, _ metric: MetricDisplay, compact: Bool) -> some View {
        let label = data.label(id)
        let active = selection == id
        let fault = data.slotFault(id)
        let ink = id.ink(metric, fault)
        let color = ink.color
        let shape = Chamfer(cut: S.smallChamfer)
        let causes = data.strain.causes(for: id).map(\.text)
        let status = metric.available ? ([fault.label] + causes).joined(separator: ", ") : L10n.text("metric.unavailable")
        return Button {
            if selection != id {
                selection = id
                CyberSoundPlayer.shared.play(.select)
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: compact ? 1 : 2) {
                    if active { Text("▸") }
                    Text(verbatim: label.tag)
                        .font(compact ? .system(size: 10, weight: .bold, design: .monospaced) : Theme.TypeRole.data.font.bold())
                    Spacer(minLength: 0)
                    Text(verbatim: label.name).font(.system(size: compact ? 9 : 10, weight: .medium))
                        .foregroundStyle(theme.detail)
                }
                HStack(spacing: 3) {
                    if !metric.available { Image(systemName: "minus.square") }
                    else if fault == .critical { Image(systemName: "bolt.trianglebadge.exclamationmark") }
                    else if fault == .warning { Image(systemName: "exclamationmark.triangle") }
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
            .padding(.horizontal, compact ? 4 : 7)
            .frame(maxWidth: .infinity)
            .frame(height: MacAnatomyLayout.slotHeight)
            .background { CardSurface(cut: S.smallChamfer, outline: ink, opacity: active || fault != .none ? 1 : 0.55) }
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
        .help(causes.joined(separator: "\n"))
        .focusEffectDisabled()
        .focused(focus, equals: .metric(id))
        .accessibilityLabel([label.tag, label.name, metric.reading, status, active ? L10n.text("metric.selected") : ""]
            .filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct MacSchematicCanvas: View {
    let layout: MacAnatomyLayout
    let readings: CutawayReadings
    let selection: MetricID?
    var miniature: Bool = false
    let options: DisplayOptions

    var body: some View {
        Canvas { context, size in
            let board = layout.board(in: size)
            let transform = layout.transform(in: size)
            chassis(&context, board)
            if readings.swapActive { swapBus(&context, transform) }
            for fan in layout.fans { blower(&context, fan.applying(transform)) }
            for id in MetricID.allCases {
                guard let metric = readings.components[id], let bank = layout.components[id] else { continue }
                for (index, rect) in bank.enumerated() {
                    package(&context, rect.applying(transform), id, metric, stencil: index == 0)
                }
            }
            guard !miniature else { return }
            for id in MetricID.left + MetricID.right {
                guard let metric = readings.components[id] else { continue }
                var points = layout.leader(id, in: size)
                // A critical component shorts its trace: the kink is static, its spark node animates.
                if readings.faults[id] == .critical, let kinked = SparkGeometry.kink(points) { points = kinked.points }
                leader(&context, points, ink: id.ink(metric, readings.faults[id] ?? .none), active: selection == id)
            }
        }
    }

    private func chassis(_ context: inout GraphicsContext, _ board: CGRect) {
        let edge = options.increaseContrast ? Ink.text.color : Ink.blue.color
        let wire = edge.opacity(0.52)
        let radius: CGFloat = [.macMini, .macStudio].contains(layout.factor) ? board.width * 0.15 : 4
        let shell = Path(roundedRect: board, cornerRadius: radius)
        context.fill(shell, with: .color(Ink.surface.color.opacity(miniature && options.gutterEffects ? 0.52 : 1)))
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

    private func swapBus(_ context: inout GraphicsContext, _ transform: CGAffineTransform) {
        let mem = layout.components[.memory]![0].applying(transform)
        let disk = layout.components[.disk]![0].applying(transform)
        let start = CGPoint(x: mem.midX, y: mem.midY)
        let end = CGPoint(x: disk.midX, y: disk.midY)
        let bend = disk.minY > mem.maxY ? max(mem.maxY + 3, disk.minY - 4) : min(mem.minY, disk.minY) - 4
        var bus = Path()
        bus.addLines([start, CGPoint(x: start.x, y: bend), CGPoint(x: end.x, y: bend), end])
        let light = GraphicsContext.Shading.linearGradient(Gradient(colors: [Ink.magenta.color, Ink.amber.color]),
                                                           startPoint: start, endPoint: end)
        if options.gutterEffects {
            var glow = context
            glow.addFilter(.blur(radius: 2))
            glow.stroke(bus, with: light, lineWidth: 5)
        }
        context.stroke(bus, with: light, lineWidth: 2)
    }

    private func blower(_ context: inout GraphicsContext, _ box: CGRect) {
        var fan = context
        fan.translateBy(x: box.midX, y: box.midY)
        let r = min(box.width, box.height) / 2
        func ring(_ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))
        }
        fan.fill(ring(r), with: .color(Ink.ground.color))
        let speed = readings.fanFraction ?? 0
        let heat: Ink
        switch readings.thermalState {
        case "critical": heat = .danger
        case "serious", "fair": heat = .amber
        default: heat = .cyan
        }
        let light = Ink.muted.rgb.toward(heat.rgb, by: 0.3 + speed * 0.7).color
        if speed > 0 && options.gutterEffects {
            fan.addFilter(.shadow(color: heat.color.opacity(speed), radius: 2))
        }
        fan.stroke(ring(r), with: .color(light), lineWidth: 1 + speed * 1.5)
        fan.stroke(ring(r * 0.82), with: .color(light.opacity(0.6)))
        fan.stroke(ring(r * 0.22), with: .color(Ink.cyan.color))
        var vane = Path()
        vane.move(to: CGPoint(x: r * 0.28, y: 0))
        vane.addQuadCurve(to: CGPoint(x: r * 0.74, y: r * 0.42),
                          control: CGPoint(x: r * 0.68, y: 0))
        fan.rotate(by: .degrees(Double(readings.bladeStep) * 3))
        for _ in 0..<19 {
            fan.stroke(vane, with: .color(light), lineWidth: miniature ? 1.3 : 0.85)
            fan.rotate(by: .degrees(360 / 19))
        }
    }

    private func package(_ context: inout GraphicsContext, _ rect: CGRect, _ id: MetricID,
                         _ metric: MetricDisplay, stencil: Bool) {
        let active = id == selection
        let fault = readings.faults[id] ?? .none
        let ink = id.ink(metric, fault).color
        let outline = options.increaseContrast && metric.available && fault != .critical ? Ink.text.color : ink
        let shape = Path(roundedRect: rect, cornerRadius: 1)
        let level = max(0, min(1, metric.fraction ?? 0))
        context.fill(shape, with: .color(Ink.ground.color))
        let busy = id == .disk && readings.diskThroughputActive
        if (active || busy || (miniature && level > 0)) && options.gutterEffects {
            var glow = context
            glow.addFilter(.blur(radius: 3))
            glow.stroke(shape, with: .color(ink), lineWidth: 3)
        }
        context.fill(shape, with: .color(ink.opacity(0.09 + level * (miniature ? 0.48 : 0.21))))
        context.stroke(shape, with: .color(outline),
                       style: StrokeStyle(lineWidth: active || options.increaseContrast || miniature || fault == .critical ? 2 : 1,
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
        switch id {
        case .cpu:
            if let p = readings.pCorePercent, let e = readings.eCorePercent {
                let split = rect.divided(atDistance: rect.width * 0.58, from: .minXEdge)
                for (box, value, tag, color) in [(split.slice, p, "P", ink), (split.remainder, e, "E", Ink.cyan.color)] {
                    let die = box.insetBy(dx: 0.8, dy: 0.8)
                    context.fill(Path(die), with: .color(Ink.ground.color))
                    let intensity = 0.2 + min(1, value / 100) * 0.65
                    context.fill(Path(die), with: .color(color.opacity(intensity)))
                    stencilText(&context, tag, die, dark: value >= 60 && options.gutterEffects)
                }
            } else {
                stencilText(&context, "CPU", rect)
            }
        case .gpu:
            let (ane, gpu) = rect.divided(atDistance: rect.width * 0.36, from: .maxXEdge)
            let block = Path(ane.insetBy(dx: 0.7, dy: 0.7))
            var neural = context
            if readings.aneActive && options.gutterEffects {
                neural.addFilter(.shadow(color: Ink.magenta.color, radius: 3))
            }
            neural.fill(block, with: .color(readings.aneActive ? Ink.magenta.color : Ink.track.color))
            neural.stroke(block, with: .color(readings.aneActive ? .white : Ink.muted.color), lineWidth: 0.8)
            stencilText(&context, "ANE", ane, dark: readings.aneActive)
            stencilText(&context, "GPU", gpu)
        case .network:
            let horizontal = rect.width > rect.height
            let count = min(6, max(1, Int(max(rect.width, rect.height) / 5)))
            var leds = context
            if options.gutterEffects { leds.addFilter(.shadow(color: ink, radius: 1.5)) }
            for i in 0..<count {
                let t = (CGFloat(i) + 0.5) / CGFloat(count)
                let point = CGPoint(x: horizontal ? rect.minX + t * rect.width : rect.midX,
                                    y: horizontal ? rect.midY : rect.minY + t * rect.height)
                let dot = CGRect(origin: point, size: .zero).insetBy(dx: -1.6, dy: -1.6)
                leds.fill(Path(ellipseIn: dot), with: .color(i < readings.activePorts ? ink : Ink.track.color))
            }
        case .disk: stencilText(&context, "SSD", rect)
        case .memory: stencilText(&context, "MEM", rect)
        case .battery: stencilText(&context, readings.hasBattery ? "BAT" : "PWR", rect)
        }
    }

    private func stencilText(_ context: inout GraphicsContext, _ tag: String, _ rect: CGRect, dark: Bool = false) {
        guard !miniature else { return }
        var lettering = context
        lettering.translateBy(x: rect.midX, y: rect.midY)
        if tag.count > 1 && rect.height > rect.width { lettering.rotate(by: .degrees(-90)) }
        let size = min(7, min(rect.width, rect.height) - 1, (max(rect.width, rect.height) - 1) / (0.64 * CGFloat(tag.count)))
        guard size >= 4.5 else { return }
        let text = Text(verbatim: tag).font(.system(size: size, weight: .bold, design: .monospaced))
            .foregroundColor(dark ? Ink.ground.color : Ink.text.color)
        lettering.draw(text, at: .zero)
    }

    private func leader(_ context: inout GraphicsContext, _ points: [CGPoint], ink: Ink, active: Bool) {
        guard let end = points.last else { return }
        var path = Path()
        path.addLines(points)
        context.stroke(path, with: .color(Ink.ground.color), lineWidth: 3)
        context.stroke(path, with: .color(ink.color), lineWidth: active ? 2 : 1)
        let dot = Path(ellipseIn: CGRect(origin: end, size: .zero).insetBy(dx: -2, dy: -2))
        context.fill(dot, with: .color(ink.color))
        context.stroke(dot, with: .color(Ink.ground.color))
    }
}

extension StrainTier {
    var ink: Ink {
        switch self {
        case .nominal: return .cyan
        case .elevated: return .yellow
        case .cyberpsychosis: return .danger
        }
    }
}

/// Reads the `.spark` phase in a small subtree, so a spark tick re-renders only that subtree.
/// A nil cell renders the content once with a nil phase.
struct SparkPhaseReader<Content: View>: View {
    let cell: FrameCell?
    let content: (Double?) -> Content

    var body: some View {
        if let cell { Live(cell: cell, content: content) } else { content(nil) }
    }

    private struct Live: View {
        @ObservedObject var cell: FrameCell
        let content: (Double?) -> Content

        var body: some View {
            content(cell.frame.phase)
                // The loop's clock starts at the first drawn seed, as with the NSView effect surfaces.
                .onChange(of: cell.frame, initial: true) { _, frame in cell.recordDraw(frame) }
        }
    }
}

/// Vertical system-strain gauge: 20 segments bottom to top, cyan to 59, yellow and amber to 79,
/// and a bracketed, hatched overdrive zone from the 80 tick up.
struct CyberpsychosisGauge: View {
    static let segmentCount = 20
    /// First segment of the overdrive zone (80 %).
    static let overdriveSegment = 16

    let strain: SystemStrain
    let options: DisplayOptions
    var sparkCell: FrameCell? = nil
    var staticPhase: Double? = nil

    /// Lit segments for a score. Each segment covers 5 points; a score of 80 lights the first overdrive segment.
    static func litSegments(_ score: Int) -> Int {
        score <= 0 ? 0 : min(segmentCount, score / 5 + 1)
    }

    var body: some View {
        let tier = strain.tier
        let ink = tier.ink
        GeometryReader { proxy in
            let compact = proxy.size.width < 24
            VStack(spacing: 2) {
                Image(systemName: tier.symbol)
                    .font(.system(size: compact ? 10 : 12, weight: .bold))
                    .foregroundStyle(tier == .nominal ? (options.increaseContrast ? Ink.text : Ink.muted).color : ink.color)
                    .frame(height: 14)
                Text(verbatim: tier.tag)
                    .font(.system(size: compact ? 7 : 8, weight: .heavy, design: .monospaced))
                    .foregroundStyle(ink.color)
                SparkPhaseReader(cell: tier == .cyberpsychosis && staticPhase == nil ? sparkCell : nil) { phase in
                    GaugeBar(strain: strain, phase: staticPhase ?? phase ?? SparkGeometry.restingPhase, options: options)
                }
                .padding(.vertical, 3)
                Text("\(strain.score)")
                    .font(.system(size: compact ? 10 : 11, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(ink.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.vertical, 6)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .frame(height: MacAnatomyLayout.stageHeight)
        .background { CardSurface(cut: 5, outline: ink, opacity: tier == .nominal ? FX.neutralOutline : 1) }
        .contentShape(Rectangle())
        .help(strain.helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strain.accessibilityLabel)
    }
}

private struct GaugeBar: View {
    let strain: SystemStrain
    let phase: Double
    let options: DisplayOptions

    static func ink(_ segment: Int) -> Ink {
        if segment >= CyberpsychosisGauge.overdriveSegment { return .danger }
        if segment >= 14 { return .amber }
        if segment >= 12 { return .yellow }
        return .cyan
    }

    var body: some View {
        Canvas { context, size in
            let count = CyberpsychosisGauge.segmentCount
            let over = CyberpsychosisGauge.overdriveSegment
            let lit = CyberpsychosisGauge.litSegments(strain.score)
            let pitch = size.height / CGFloat(count)
            let inset: CGFloat = 5
            let barX = inset, barWidth = max(1, size.width - inset * 2)
            func segment(_ i: Int) -> CGRect {
                CGRect(x: barX, y: size.height - CGFloat(i + 1) * pitch + 1, width: barWidth, height: max(1, pitch - 2))
            }
            let overdrive = strain.tier == .cyberpsychosis
            let step = SparkGeometry.step(phase)
            let danger = Ink.danger.color

            if overdrive, options.gutterEffects, lit > over {
                var glow = context
                glow.addFilter(.blur(radius: FX.overdriveGlowRadius))
                let pulse = 0.6 + 0.3 * sin(phase * 2 * .pi)
                for i in over..<lit { glow.fill(Path(segment(i).insetBy(dx: -1.5, dy: 0)), with: .color(danger.opacity(pulse))) }
            }
            for i in 0..<count {
                let rect = segment(i)
                if i < lit {
                    context.fill(Path(rect), with: .color(Self.ink(i).color))
                    if overdrive, i >= over, options.increaseContrast {
                        context.stroke(Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(Ink.text.color), lineWidth: 1)
                    }
                } else {
                    context.fill(Path(rect), with: .color(Ink.track.color.opacity(0.6)))
                    guard i >= over else { continue }
                    // Hazard hatching marks the unlit overdrive slots without relying on color.
                    var hatch = context
                    hatch.clip(to: Path(rect))
                    var lines = Path()
                    var x = rect.minX - rect.height
                    while x < rect.maxX {
                        lines.move(to: CGPoint(x: x, y: rect.maxY))
                        lines.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
                        x += 3
                    }
                    hatch.stroke(lines, with: .color(danger.opacity(0.6)), lineWidth: 1)
                }
            }
            if overdrive, !options.increaseContrast, lit > over {
                // Stepped glitch: one lit overdrive slice tears sideways with a cyan ghost.
                for (n, salt) in [0, 7].enumerated() {
                    let j = over + (step + salt) % (lit - over)
                    let dx: CGFloat = (step + n) % 2 == 0 ? 2 : -2
                    let rect = segment(j)
                    let slice = CGRect(x: rect.minX + dx, y: rect.minY + rect.height * 0.25,
                                       width: rect.width, height: max(1, rect.height * 0.5))
                    context.fill(Path(slice), with: .color(danger))
                    context.fill(Path(CGRect(x: rect.minX - dx, y: rect.midY - 0.5, width: rect.width, height: 1)),
                                 with: .color(Ink.cyan.color.opacity(0.85)))
                }
            }
            let top = segment(count - 1).minY - 1.5
            let bottom = segment(over).maxY + 1.5
            var bracket = Path()
            for (x, arm) in [(barX - 3, CGFloat(2.5)), (barX + barWidth + 3, CGFloat(-2.5))] {
                bracket.move(to: CGPoint(x: x + arm, y: top))
                bracket.addLine(to: CGPoint(x: x, y: top))
                bracket.addLine(to: CGPoint(x: x, y: bottom))
                bracket.addLine(to: CGPoint(x: x + arm, y: bottom))
            }
            context.stroke(bracket, with: .color(danger.opacity(overdrive || options.increaseContrast ? 1 : 0.75)),
                           lineWidth: options.increaseContrast ? 1.5 : 1)
            let y = size.height - CGFloat(over) * pitch
            var tick = Path()
            tick.move(to: CGPoint(x: 0, y: y))
            tick.addLine(to: CGPoint(x: size.width, y: y))
            if options.gutterEffects {
                var glow = context
                glow.addFilter(.blur(radius: 2))
                glow.stroke(tick, with: .color(danger), lineWidth: 2.5)
            }
            context.stroke(tick, with: .color(danger), lineWidth: 1.2)
        }
    }
}

/// Electric arcs, hot particles, chromatic ghosts and short-circuit nodes over stressed components.
struct SparkCanvas: View {
    let layout: MacAnatomyLayout
    let readings: CutawayReadings
    var miniature: Bool = false
    let phase: Double
    let options: DisplayOptions

    var body: some View {
        Canvas { context, size in
            let transform = layout.transform(in: size)
            let step = SparkGeometry.step(phase)
            for id in MetricID.allCases {
                guard let fault = readings.faults[id], let bank = layout.components[id] else { continue }
                for (index, unit) in bank.enumerated() {
                    let rect = unit.applying(transform)
                    if !options.reduceMotion, !options.increaseContrast {
                        let offset = FX.chromaticOffset * ((step + index) % 2 == 0 ? 1 : -1)
                        let outline = Path(roundedRect: rect, cornerRadius: 1)
                        context.stroke(outline.offsetBy(dx: offset, dy: 0), with: .color(Ink.cyan.color.opacity(0.6)), lineWidth: 0.8)
                        context.stroke(outline.offsetBy(dx: -offset, dy: 0), with: .color(Ink.danger.color.opacity(0.6)), lineWidth: 0.8)
                    }
                    let sparks = SparkGeometry(rect: rect, fault: fault, phase: phase, seed: id.seed * 16 + index)
                    for (k, arc) in sparks.arcs.enumerated() { bolt(&context, arc, fault: fault, index: k) }
                    for (j, dash) in sparks.dashes.enumerated() {
                        var path = Path()
                        path.move(to: dash.from)
                        path.addLine(to: dash.to)
                        let ink: Ink = options.increaseContrast ? .text
                            : fault == .warning ? .yellow : [Ink.text, .danger, .cyan][j % 3]
                        context.stroke(path, with: .color(ink.color), lineWidth: FX.sparkDash)
                    }
                }
                if !miniature, fault == .critical, let kink = SparkGeometry.kink(layout.leader(id, in: size)) {
                    node(&context, kink.node, rays: SparkGeometry.node(at: kink.node, phase: phase, seed: id.seed))
                }
            }
        }
    }

    private func bolt(_ context: inout GraphicsContext, _ points: [CGPoint], fault: ComponentFault, index: Int) {
        var path = Path()
        path.addLines(points)
        let style = StrokeStyle(lineWidth: FX.sparkStroke, lineCap: .round, lineJoin: .miter)
        if options.increaseContrast {
            context.stroke(path, with: .color(Ink.text.color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            return
        }
        let ink: Ink = fault == .warning ? .amber : [Ink.cyan, .danger, .text][index % 3]
        if options.gutterEffects {
            var glow = context
            glow.addFilter(.blur(radius: FX.sparkGlowRadius))
            glow.stroke(path, with: .color(ink.color.opacity(0.9)), lineWidth: FX.sparkGlowStroke)
        }
        context.stroke(path, with: .color(ink.color), style: style)
        context.stroke(path, with: .color(.white.opacity(0.95)), lineWidth: FX.sparkCore)
    }

    private func node(_ context: inout GraphicsContext, _ center: CGPoint, rays: [SparkGeometry.Dash]) {
        let dot = Path(ellipseIn: CGRect(x: center.x - 1.6, y: center.y - 1.6, width: 3.2, height: 3.2))
        if options.gutterEffects {
            var glow = context
            glow.addFilter(.blur(radius: FX.sparkGlowRadius))
            glow.fill(Path(ellipseIn: CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7)),
                      with: .color(Ink.danger.color))
        }
        var lines = Path()
        for ray in rays {
            lines.move(to: ray.from)
            lines.addLine(to: ray.to)
        }
        context.stroke(lines, with: .color(Ink.text.color), lineWidth: 1)
        context.fill(dot, with: .color(Ink.text.color))
    }
}
