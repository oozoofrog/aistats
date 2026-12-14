import Foundation
import StatsCore
import Swiftal

struct SwiftalMacAnatomySection: SwiftalView {
    let state: SwiftalPanelState
    let actions: SwiftalPanelActions
    let streams: SwiftalPanelChartStreams

    private var data: PanelData { state.data }
    private var options: DisplayOptions { state.theme.options }
    private var detail: ColorRGBA { (options.increaseContrast ? Ink.text : Ink.muted).rgba }
    private var width: Float { state.contentWidth }
    private var inner: Float { width - Float(2 * S.cardInset) }

    var body: some SwiftalView {
        L10n.withLocale(state.language.rawValue) { content }
    }

    private var content: some SwiftalView {
        let columns = MacAnatomyLayout.columns(for: CGFloat(width))
        let center = CGFloat(width) - columns.gauge - MacAnatomyLayout.gaugeGap - 2 * columns.column
        return VStack(spacing: Float(S.sectionGap)) {
            HStack(spacing: 0) {
                gauge.frame(width: Float(columns.gauge), height: Float(MacAnatomyLayout.stageHeight))
                    .padding(EdgeInsets(trailing: Float(MacAnatomyLayout.gaugeGap)))
                column(MetricID.left, width: Float(columns.column))
                schematic(size: CGSize(width: center, height: MacAnatomyLayout.stageHeight))
                column(MetricID.right, width: Float(columns.column))
            }
            if let metric = data.display(state.selectedMetric) {
                inspector(state.selectedMetric, metric)
            }
        }
    }

    static func litSegments(_ score: Int) -> Int {
        score >= 90 ? 7 : score >= SystemStrain.overdriveScore ? 6 : (max(0, score) * 5 + 79) / 80
    }

    private var gauge: some SwiftalView {
        let strain = data.strain
        let ink = strain.tier.ink.rgba
        let overdrive = strain.tier == .cyberpsychosis
        return Canvas { f, out in
            out.chamferRect(f, cut: 5, fill: Ink.surface.rgba, border: ink, borderWidth: Float(state.theme.boundary),
                            glow: overdrive && options.gutterEffects ? Float(FX.overdriveGlowRadius) : 0)
            out.label(strain.tier.tag, Rect2D(x: f.x, y: f.y + 5, width: f.width, height: 14),
                      FontSpec(size: 8, weight: .bold, monospaced: true), ink)
            let pitch = (f.height - 44) / 7
            for i in 0..<7 {
                let lit = i < Self.litSegments(strain.score)
                let color: Ink = i >= 5 ? .danger : i == 4 ? .yellow : .cyan
                let box = Rect2D(x: f.x + 5, y: f.y + 22 + Float(6 - i) * pitch, width: f.width - 10, height: pitch - 3)
                out.roundedRect(box, fill: lit ? color.rgba : Ink.track.rgba,
                                border: i >= 5 ? Ink.danger.rgba : .clear, borderWidth: 1,
                                glow: lit && i >= 5 && options.gutterEffects ? 3 : 0)
            }
            if overdrive {
                let zone = CGRect(x: CGFloat(f.x + 5), y: CGFloat(f.y + 22),
                                  width: CGFloat(f.width - 10), height: CGFloat(2 * pitch - 3))
                SwiftalMacSchematic.sparks(&out, zone, .critical, state.pinnedPhase ?? SparkGeometry.restingPhase,
                                            77, .identity, options: options, procedural: state.animated)
            }
            out.label(String(strain.score), Rect2D(x: f.x, y: f.maxY - 20, width: f.width, height: 16), .caption, ink)
        }
        .accessibility(identifier: "strain.gauge", label: strain.accessibilityLabel, help: strain.helpText, role: .staticText)
    }

    private func column(_ ids: [MetricID], width: Float) -> some SwiftalView {
        VStack(spacing: Float(MacAnatomyLayout.gap)) {
            ids.compactMap { id in
                data.display(id).map { slot(id, $0).frame(width: width, height: Float(MacAnatomyLayout.slotHeight)) }
            }
        }
    }

    private func slot(_ id: MetricID, _ metric: MetricDisplay) -> some SwiftalView {
        let key = "metric." + id.rawValue
        let label = data.label(id)
        let active = id == state.selectedMetric
        let focused = state.focusedID == key
        let fault = data.slotFault(id)
        let ink = id.ink(metric, fault).rgba
        let causes = data.strain.causes(for: id).map(\.text)
        let status = metric.available ? ([fault.label] + causes).joined(separator: ", ") : L10n.text("metric.unavailable")
        let ax = [label.tag, label.name, metric.reading, status, active ? L10n.text("metric.selected") : ""]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        let symbol = !metric.available ? "⊟ " : fault == .critical ? "ϟ " : fault == .warning ? "⚠ " : ""
        let reading = symbol + (metric.compactReading ?? metric.reading)
        return Canvas { f, out in
            let inset: Float = f.width < 90 ? 4 : 7
            let x = f.x + inset, w = f.width - 2 * inset
            let border = active && options.increaseContrast ? Ink.focus.rgba : ink
            out.chamferRect(f, cut: Float(S.smallChamfer), fill: Ink.surface.rgba,
                            border: border.opacity(active || fault != .none || options.increaseContrast ? 1 : 0.55),
                            borderWidth: active ? 2 : Float(state.theme.boundary))
            if focused {
                out.chamferRect(Rect2D(x: f.x - 2, y: f.y - 2, width: f.width + 4, height: f.height + 4),
                                cut: 8, fill: .clear, border: Ink.focus.rgba, borderWidth: 2)
            }
            let tag = (active ? "▸" : "") + label.tag
            let tagWidth = CoreTextMeasurer.shared.measure(tag, font: .caption).width + 3
            out.text(tag, frame: Rect2D(x: x, y: f.y + 6, width: tagWidth, height: 15), font: .caption, color: ink)
            out.fitted(label.name, Rect2D(x: x + tagWidth, y: f.y + 6, width: w - tagWidth, height: 15),
                       FontSpec(size: f.width < 90 ? 9 : 10), detail, alignment: .trailing)
            out.fitted(reading, Rect2D(x: x, y: f.y + 22, width: w, height: 22),
                       FontSpec(family: "JetBrainsMono-Bold", size: id == .network || !metric.available ? 12 : 16,
                                monospaced: true), ink)
            let bar = Rect2D(x: x, y: f.maxY - 10, width: w, height: 3)
            out.roundedRect(bar, fill: Ink.track.rgba)
            if let fraction = metric.fraction {
                var filled = bar
                filled.width *= Float(MotionMath.clamp(fraction))
                if filled.width > 0 { out.roundedRect(filled, fill: ink) }
            } else if metric.available {
                for i in 0..<3 {
                    out.roundedRect(Rect2D(x: x + Float(i * 7), y: bar.y, width: 5, height: 3), fill: ink)
                }
            }
        }
        .onTap { actions.onSelectMetric(id) }
        .focusable(id: key).cursor(.pointingHand)
        .accessibility(identifier: key, label: ax, help: causes.joined(separator: "\n"), isSelected: active)
    }

    private func schematic(size: CGSize) -> some SwiftalView {
        let layout = MacAnatomyLayout(data.screen.hardware.formFactor)
        let readings = state.readings
        let rotors = layout.fans.indices.map { index -> GPURotor in
            guard state.animated else { return GPURotor(phase: Float(state.pinnedPhase ?? 0)) }
            let rate = readings.fanRate(at: index)
            guard state.fanRotors.indices.contains(index) else {
                return GPURotor(rate: GPUMotionClock.quantize(rate: rate))
            }
            return state.fanRotors[index].rebased(rate: rate)
        }
        let scene = SwiftalMacSchematic(layout: layout, readings: readings, selection: state.selectedMetric,
                                        options: options, phase: state.pinnedPhase ?? SparkGeometry.restingPhase,
                                        fanRotors: rotors, proceduralSparks: state.animated)
        return ZStack(alignment: .topLeading) {
            Canvas { frame, out in
                out.drawSchematic(scene, size: size, origin: frame.origin)
            }.frame(width: Float(size.width), height: Float(size.height))
            for id in MetricID.allCases {
                for unit in layout.components[id] ?? [] {
                    let box = Rect2D(unit.applying(layout.transform(in: size)))
                    Canvas { _, _ in }
                        .frame(width: box.width, height: box.height)
                        .onTap { actions.onSelectMetric(id) }.cursor(.pointingHand)
                        .padding(EdgeInsets(top: box.y, leading: box.x))
                }
            }
        }.frame(width: Float(size.width), height: Float(size.height))
    }

    private func inspector(_ id: MetricID, _ metric: MetricDisplay) -> some SwiftalView {
        let label = data.label(id)
        let context = data.hardwareContext(id)
        let lines = (metric.detail == context || metric.detail.isEmpty ? [] : [metric.detail]) + data.inspectorLines(id)
        let ax = ([label.tag, label.name, context, metric.reading] + lines).filter { !$0.isEmpty }.joined(separator: ", ")
        return ChamferCard(cut: Float(S.cardChamfer), fill: Ink.surface.rgba, border: Ink.cyan.rgba,
                           borderWidth: Float(state.theme.boundary), glow: options.gutterEffects ? 2 : 0) {
            VStack(alignment: .leading, spacing: Float(S.rowGap)) {
                HStack(spacing: 6) {
                    Text(label.tag == "BAT" ? "BATTERY" : label.tag).font(FontSpec(family: "Orbitron-Bold", size: 11))
                        .foregroundColor(Ink.cyan.rgba)
                    Text(label.name).font(FontSpec(size: 12)).foregroundColor(Ink.text.rgba)
                    Text(context, lineLimit: 1, truncationMode: .middle).font(.caption).foregroundColor(detail)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }.frame(width: inner)
                Text(metric.reading).font(.readout).foregroundColor(id.ink(metric, data.slotFault(id)).rgba)
                    .frame(width: inner, alignment: .leading)
                for line in lines {
                    Text(line).font(FontSpec(size: 12, monospacedDigits: true)).foregroundColor(detail)
                        .frame(width: inner, alignment: .leading)
                }
                if let fraction = metric.fraction {
                    Swiftal.HeatBar(fraction: Float(MotionMath.clamp(fraction)), segments: S.slotCount,
                                    fill: (metric.warning ? Ink.amber : Ink.cyan).rgba, track: Ink.track.rgba)
                        .frame(width: inner, height: Float(S.slotHeight))
                }
                if id == .cpu || id == .gpu { chart(id) }
            }.padding(Float(S.cardInset))
        }.accessibility(identifier: "metric.inspector", label: ax, role: .group)
    }

    private func chart(_ id: MetricID) -> some SwiftalView {
        let start = L10n.text("chart.start"), now = L10n.text("chart.now")
        return VStack(spacing: 2) {
            ZStack {
                Canvas { f, out in
                    out.roundedRect(f, fill: Ink.ground.rgba)
                    for i in 1...3 {
                        let y = f.y + f.height * Float(i) / 4
                        out.line(from: Point2D(x: f.x, y: y), to: Point2D(x: f.maxX, y: y),
                                 color: detail.opacity(options.increaseContrast ? 0.6 : 0.25), width: 0.5, glow: 0)
                    }
                    if !options.reduceMotion && !options.increaseContrast {
                        out.effect(state.effect(.scanline, period: Motion.chart), in: f,
                                   color: Ink.cyan.rgba.opacity(Float(FX.chartScanAlpha)))
                    }
                }
                Sparkline(stream: id == .cpu ? streams.cpu : streams.gpu, color: Ink.magenta.rgba,
                          strokeWidth: options.increaseContrast ? 2 : Float(S.traceStroke),
                          fillAlpha: Float(FX.chartAreaAlpha), reservesCapacity: true).padding(vertical: 1)
            }.frame(width: inner, height: Float(S.plotHeight))
            HStack {
                Text(start)
                Spacer()
                Text(now)
            }.frame(width: inner).font(.caption).foregroundColor(detail)
        }.accessibility(identifier: "chart." + id.rawValue, label: data.label(id).tag + ", " + start + " – " + now,
                         role: .staticText)
    }
}

extension PrimitiveEmitter {
    mutating func fitted(_ text: String, _ box: Rect2D, _ font: FontSpec, _ ink: ColorRGBA,
                         alignment: TextAlignment = .leading) {
        var face = font
        let width = CoreTextMeasurer.shared.measure(text, font: face).width
        if width > box.width { face.size = max(8, face.size * box.width / width) }
        emit(TextRun(text: text, frame: box, font: face, color: ink, alignment: alignment, lineLimit: 1))
    }

    // The shared cutaway draws in local coordinates. Swiftal's canvas, line
    // endpoints and rotation pivots all use viewport coordinates.
    fileprivate mutating func drawSchematic(_ scene: SwiftalMacSchematic, size: CGSize, origin: Point2D) {
        var local = PrimitiveEmitter(bounds: Rect2D(CGRect(origin: .zero, size: size)))
        scene.draw(&local, size: size)
        for var p in local.primitives {
            p.frame.x += origin.x
            p.frame.y += origin.y
            if p.kind == .lineSegment {
                p.param0 += origin.x
                p.param1 += origin.y
                p.param2 += origin.x
                p.param3 += origin.y
                if p.motion != .none {
                    p.motion.pivot.x += origin.x
                    p.motion.pivot.y += origin.y
                }
            }
            emit(p)
        }
        for var run in local.textRuns {
            run.frame.x += origin.x
            run.frame.y += origin.y
            emit(run)
        }
    }
}
