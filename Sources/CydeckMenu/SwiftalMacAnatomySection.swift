import Foundation
import CydeckCore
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
        let stage = CydeckStageLayout.resolve(
            stage: state.implantBlend >= 0.5 ? .panelImplants : .panelInternal,
            width: CGFloat(width)
        )
        let center = CGFloat(stage.centerWidth)
        return VStack(spacing: Float(S.rowGap)) {
            modeBar
            VStack(spacing: Float(S.sectionGap)) {
                HStack(spacing: 0) {
                    gauge.frame(width: stage.gaugeWidth, height: stage.stageHeight)
                        .padding(EdgeInsets(trailing: Float(MacAnatomyLayout.gaugeGap)))
                    column(MetricID.left, width: stage.slotColumnWidth)
                    schematic(size: CGSize(width: center, height: CGFloat(stage.stageHeight)))
                    column(MetricID.right, width: stage.slotColumnWidth)
                }
                if state.implantBlend >= 0.5 {
                    implantInspector(state.selectedImplant)
                } else if let metric = data.display(state.selectedMetric) {
                    inspector(state.selectedMetric, metric)
                }
            }
        }
    }

    /// One Canvas draws both chamfer buttons and the active pill gliding left ↔ right with a cyan ↔ magenta
    /// lerp synced to `implantBlend`. Transparent hit targets keep both radio buttons focusable and accessible.
    private var modeBar: some SwiftalView {
        let count = data.screen.externalDevices?.linkedCount ?? 0
        let blend = SwiftalSharedComponents.clamp01(state.implantBlend)
        let half = (width - 6) / 2
        let intActive = blend < 0.5
        let impActive = !intActive
        let intTitle = L10n.text("anatomy.internal")
        let impTitle = L10n.text("anatomy.implants", count)
        let intFocus = state.focusedID == PanelFocus.anatomyMode(.internal).id
        let impFocus = state.focusedID == PanelFocus.anatomyMode(.implants).id
        let boundary = Float(state.theme.boundary)
        let contrast = options.increaseContrast
        return ZStack(alignment: .topLeading) {
            Canvas { f, out in
                let left = Rect2D(x: f.x, y: f.y, width: half, height: 24)
                let right = Rect2D(x: f.x + half + 6, y: f.y, width: half, height: 24)
                for (rect, ink) in [(left, Ink.cyan), (right, Ink.magenta)] {
                    out.chamferRect(rect, cut: 5, fill: Ink.surface.rgba,
                                    border: ink.rgba.opacity(contrast ? 1 : 0.45), borderWidth: boundary)
                }
                let pill = SwiftalSharedComponents.lerpRect(left, right, blend)
                let pillInk = SwiftalSharedComponents.lerpColor(Ink.cyan.rgba, Ink.magenta.rgba, blend)
                out.chamferRect(pill, cut: 5, fill: pillInk, border: pillInk, borderWidth: 1.5)
                let titles = [(left, intTitle, Ink.cyan, intActive, 1 - blend), (right, impTitle, Ink.magenta, impActive, blend)]
                for (rect, title, ink, active, cover) in titles {
                    let color = SwiftalSharedComponents.lerpColor(ink.rgba, Ink.ground.rgba,
                                                                  SwiftalSharedComponents.smoothstep(0.35, 0.65, cover))
                    out.fitted((active ? "▸ " : "") + title,
                               Rect2D(x: rect.x + 6, y: rect.y + 4, width: max(12, rect.width - 12), height: 16),
                               FontSpec(family: "Orbitron-Bold", size: 9.5, tracking: 0.4), color, alignment: .center)
                }
                for (rect, focused) in [(left, intFocus), (right, impFocus)] where focused {
                    out.chamferRect(rect, cut: 5, fill: .clear, border: Ink.focus.rgba, borderWidth: 1.5)
                }
            }.frame(width: width, height: 24)
            HStack(spacing: 6) {
                modeHitTarget(id: PanelFocus.anatomyMode(.internal).id, title: intTitle, width: half, active: intActive) {
                    actions.onSelectAnatomyMode(.internal)
                }
                modeHitTarget(id: PanelFocus.anatomyMode(.implants).id, title: impTitle, width: half, active: impActive) {
                    actions.onSelectAnatomyMode(.implants)
                }
            }
        }
        .frame(width: width, height: 24)
    }

    private func modeHitTarget(id: String, title: String, width w: Float, active: Bool,
                               action: @escaping @Sendable () -> Void) -> some SwiftalView {
        Canvas { _, _ in }
            .frame(width: w, height: 24)
            .onTap(action)
            .focusable(id: id, action: action)
            .cursor(.pointingHand)
            .accessibility(identifier: id, label: title, help: L10n.text("anatomy.modeHelp"),
                           role: .radioButton, isSelected: active)
    }

    private func implantSummary(for metric: MetricID) -> ImplantSlotSummary {
        let slotID = ImplantSlotID.forMetric(metric)
        return data.screen.externalDevices?.slot(slotID) ?? .vacant(slotID)
    }

    static func litSegments(_ score: Int) -> Int {
        SwiftalStrainGauge.litSegments(score)
    }

    private var gauge: some SwiftalView {
        let strain = data.strain
        return Canvas { f, out in
            guard !state.hideSharedElements else { return }
            SwiftalStrainGauge.drawExpanded(&out, frame: f, strain: strain, theme: state.theme,
                                            options: options, animated: state.animated, pinnedPhase: state.pinnedPhase,
                                            level: state.transitions.smoothedStrain,
                                            tagScramble: state.transitions.tierScramble)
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
        let implant = implantSummary(for: id)
        let implantsActive = state.implantBlend >= 0.5
        let key = implantsActive ? PanelFocus.implant(implant.slot).id : ("metric." + id.rawValue)
        let label = data.label(id)
        let metricActive = id == state.selectedMetric
        let implantActive = implant.slot == state.selectedImplant
        let active = implantsActive ? implantActive : metricActive
        let focused = state.focusedID == key
        let fault = data.slotFault(id)
        let causes = data.strain.causes(for: id).map(\.text)
        let ax: String
        let help: String
        if implantsActive {
            let name = implant.connected ? (implant.primaryName ?? implant.slot.localizedName) : L10n.text("implant.vacant")
            let status = implant.connected ? L10n.text("implant.statusLinked") : L10n.text("implant.statusVacant")
            ax = [implant.slot.tag, implant.slot.localizedName, name, implant.badge ?? "", status,
                  active ? L10n.text("metric.selected") : ""]
                .filter { !$0.isEmpty }.joined(separator: ", ")
            help = implant.detail ?? ""
        } else {
            let status = metric.available ? ([fault.label] + causes).joined(separator: ", ") : L10n.text("metric.unavailable")
            ax = [label.tag, label.name, metric.reading, status, active ? L10n.text("metric.selected") : ""]
                .filter { !$0.isEmpty }.joined(separator: ", ")
            help = causes.joined(separator: "\n")
        }
        let transitions = state.transitions
        let pulse = SwiftalSharedComponents.clamp01(transitions.selectionPulse)
        let wasActive = implantsActive ? transitions.previousImplant == implant.slot : transitions.previousMetric == id
        let fill = transitions.smoothedFractions[id]
        return Canvas { f, out in
            guard !state.hideSharedElements else { return }
            SwiftalImplantCell.drawBlended(&out, frame: f, id: id, metric: metric, label: label,
                                           fault: fault, metricActive: metricActive,
                                           implant: implant, implantActive: implantActive,
                                           focused: focused, theme: state.theme, options: options,
                                           detail: detail, blend: state.implantBlend, fill: fill)
            guard pulse < 1 else { return }
            // Border / glow crossfade: the new slot blooms in, the previous one keeps a fading 2 pt rim.
            let ink = implantsActive ? (implant.connected ? implant.slot.ink : .muted).rgba : id.ink(metric, fault).rgba
            if active {
                out.chamferRect(f, cut: Float(S.smallChamfer), fill: .clear, border: ink.opacity(1 - pulse),
                                borderWidth: 2, glow: options.gutterEffects ? 6 * (1 - pulse) : 0)
            } else if wasActive {
                out.chamferRect(f, cut: Float(S.smallChamfer), fill: .clear, border: ink.opacity(1 - pulse), borderWidth: 2)
            }
        }
        .onTap {
            if implantsActive {
                actions.onSelectImplant(implant.slot)
            } else {
                actions.onSelectMetric(id)
            }
        }
        .focusable(id: key).cursor(.pointingHand)
        .accessibility(identifier: key, label: ax, help: help, isSelected: active)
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
                                        fanRotors: rotors, proceduralSparks: state.animated,
                                        implantBlend: state.implantBlend,
                                        selectedImplant: state.implantBlend >= 0.5 ? state.selectedImplant : nil,
                                        externalDevices: data.screen.externalDevices,
                                        empEpoch: state.animated ? state.transitions.empEpoch : nil,
                                        strainTier: data.strain.tier, strainScore: data.strain.score,
                                        selectionPulse: state.animated ? state.transitions.selectionPulse : 1)
        let rawPort = layout.portBarRect.applying(layout.transform(in: size))
        let portBox = Rect2D(x: max(0, Float(rawPort.minX - 2)), y: max(0, Float(rawPort.minY)),
                             width: min(Float(size.width), Float(rawPort.width + 4)),
                             height: min(Float(size.height) - max(0, Float(rawPort.minY)), Float(rawPort.height + 4)))
        let nextMode: AnatomyMode = state.anatomyMode == .internal ? .implants : .internal
        return ZStack(alignment: .topLeading) {
            Canvas { frame, out in
                guard !state.hideSharedElements else { return }
                out.drawSchematic(scene, size: size, origin: frame.origin)
            }.frame(width: Float(size.width), height: Float(size.height))
            Canvas { _, _ in }
                .frame(width: max(20, portBox.width), height: max(10, portBox.height))
                .onTap { actions.onSelectAnatomyMode(nextMode) }.cursor(.pointingHand)
                .padding(EdgeInsets(top: portBox.y, leading: portBox.x))
            if state.implantBlend < 0.5 {
                for id in MetricID.allCases {
                    for unit in layout.components[id] ?? [] {
                        let box = Rect2D(unit.applying(layout.transform(in: size)))
                        Canvas { _, _ in }
                            .frame(width: box.width, height: box.height)
                            .onTap { actions.onSelectMetric(id) }.cursor(.pointingHand)
                            .padding(EdgeInsets(top: box.y, leading: box.x))
                    }
                }
            }
        }.frame(width: Float(size.width), height: Float(size.height))
    }

    private func implantInspector(_ slotID: ImplantSlotID) -> some SwiftalView {
        let report = data.screen.externalDevices
        let summary = report?.slot(slotID) ?? .vacant(slotID)
        let slotDevices = summary.devices
        let ink = (summary.connected ? slotID.ink : .muted).rgba
        let status = summary.connected ? L10n.text("implant.statusLinked") : L10n.text("implant.statusVacant")
        let title = summary.connected ? (summary.primaryName ?? slotID.localizedName) : L10n.text("implant.vacant")
        var lines: [String] = []
        if let detailLine = summary.detail, !detailLine.isEmpty {
            lines.append(detailLine)
        }
        var metaParts: [String] = []
        if let bus = summary.bus, !bus.isEmpty {
            metaParts.append(L10n.text("implant.bus") + ": " + bus)
        }
        if let vendor = summary.vendor, !vendor.isEmpty {
            metaParts.append(L10n.text("implant.vendor") + ": " + vendor)
        }
        if !metaParts.isEmpty {
            lines.append(metaParts.joined(separator: " · "))
        }
        if slotDevices.count > 1 {
            let names = slotDevices.prefix(3).map(\.name).joined(separator: " · ")
            let more = slotDevices.count > 3 ? " +\(slotDevices.count - 3)" : ""
            lines.append(L10n.text("implant.devices") + ": " + names + more)
        }
        let ax = ([slotID.tag, slotID.localizedName, status, title] + lines).filter { !$0.isEmpty }.joined(separator: ", ")
        return ChamferCard(cut: Float(S.cardChamfer), fill: Ink.surface.rgba, border: inspectorBorder(ink),
                           borderWidth: Float(state.theme.boundary), glow: options.gutterEffects ? 2 : 0) {
            VStack(alignment: .leading, spacing: Float(S.rowGap)) {
                HStack(spacing: 6) {
                    Text("◈ " + slotID.tag).font(FontSpec(family: "Orbitron-Bold", size: 11))
                        .foregroundColor(ink)
                    Text(slotID.localizedName).font(FontSpec(size: 12)).foregroundColor(Ink.text.rgba)
                    Text(status, lineLimit: 1, truncationMode: .middle).font(.caption).foregroundColor(detail)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }.frame(width: inner)
                Text(title, lineLimit: 1, truncationMode: .tail)
                    .font(FontSpec(family: "JetBrainsMono-Bold", size: 17, monospaced: true))
                    .foregroundColor(summary.connected ? ink : detail)
                    .frame(width: inner, alignment: .leading)
                for line in lines {
                    Text(line, lineLimit: 1, truncationMode: .tail)
                        .font(FontSpec(size: 12, monospacedDigits: true)).foregroundColor(detail)
                        .frame(width: inner, alignment: .leading)
                }
                Swiftal.HeatBar(fraction: Float(MotionMath.clamp(summary.connected ? summary.fillFraction : 0)),
                                segments: S.slotCount, fill: ink, track: Ink.track.rgba)
                    .frame(width: inner, height: Float(S.slotHeight))
            }
            .padding(inspectorInsets)
            .opacity(inspectorContentAlpha)
        }.accessibility(identifier: "metric.inspector", label: ax, role: .group)
    }

    private func inspector(_ id: MetricID, _ metric: MetricDisplay) -> some SwiftalView {
        let label = data.label(id)
        let context = data.hardwareContext(id)
        let lines = (metric.detail == context || metric.detail.isEmpty ? [] : [metric.detail]) + data.inspectorLines(id)
        let ax = ([label.tag, label.name, context, metric.reading] + lines).filter { !$0.isEmpty }.joined(separator: ", ")
        let fill = state.transitions.smoothedFractions[id]
        return ChamferCard(cut: Float(S.cardChamfer), fill: Ink.surface.rgba, border: inspectorBorder(Ink.cyan.rgba),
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
                    Swiftal.HeatBar(fraction: SwiftalSharedComponents.clamp01(fill ?? Float(MotionMath.clamp(fraction))),
                                    segments: S.slotCount,
                                    fill: (metric.warning ? Ink.amber : Ink.cyan).rgba, track: Ink.track.rgba)
                        .frame(width: inner, height: Float(S.slotHeight))
                }
                if id == .cpu || id == .gpu { chart(id) }
            }
            .padding(inspectorInsets)
            .opacity(inspectorContentAlpha)
        }.accessibility(identifier: "metric.inspector", label: ax, role: .group)
    }

    // MARK: Shared inspector morph (border color lerp + content fade and +6 pt settle)

    private var inspectorProgress: Float { SwiftalSharedComponents.clamp01(state.transitions.inspectorTransition) }

    private func inspectorBorder(_ target: ColorRGBA) -> ColorRGBA {
        guard inspectorProgress < 1, let from = state.transitions.inspectorColor else { return target }
        return SwiftalSharedComponents.lerpColor(from, target, inspectorProgress)
    }

    private var inspectorContentAlpha: Float { 0.2 + 0.8 * inspectorProgress }

    /// Card height stays constant: the top inset grows by the settle offset and the bottom shrinks by it.
    private var inspectorInsets: EdgeInsets {
        let inset = Float(S.cardInset)
        let settle = 6 * (1 - inspectorProgress)
        return EdgeInsets(top: inset + settle, leading: inset, bottom: inset - settle, trailing: inset)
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
            }
            if p.motion != .none {
                p.motion.pivot.x += origin.x
                p.motion.pivot.y += origin.y
            }
            // GPU effects (`.ember`, `.arc`, `.shockwave`, `.jitterOutline`, `.pulse`) translate with their frame.
            // Their parameters are frame-center relative (bolt endpoints, ember half extents, ring radius),
            // so they stay invariant under the origin shift.
            if p.clipRect != .infinite {
                p.clipRect.x += origin.x
                p.clipRect.y += origin.y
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
