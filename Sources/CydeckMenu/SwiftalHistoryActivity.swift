import CydeckCore
import Foundation
import Swiftal

private typealias Paper = HistorySheet

extension SwiftalMainPanelView {
    /// Keep the strip and the interval in place while paging the records on the right.
    func activitySheet(_ plot: HistoryPlot, height: Float) -> AnySwiftalView {
        let d = plot.display
        let w = state.historyWidth
        let proc = plot.section == .processes
        let page = d.pageIndex(plot.section)
        let pages = d.pageCount(plot.section)
        let scan = proc && !d.scans.isEmpty ? d.scans[page] : d.peakScan
        let stamp = L10n.text(d.pinned == nil ? "history.live" : "history.pinned")
        let label = proc ? L10n.text("history.scans", d.scans.count) : L10n.text("history.calls", d.calls.count)
        let interval = plot.interval
        let room = height - 248
        return AnySwiftalView(VStack(alignment: .leading, spacing: 0) {
            spanPicker(d)
            HistoryReadout("interval",w,64) { f, out in
                out.rule(f)
                let small = FontSpec(size: 11, weight: .semibold, monospacedDigits: true)
                out.sheetText(stamp, f.slice(4, 20, width: 53), small, Paper.cursor)
                out.sheetText(label, f.slice(4, 20, x: 54), small, Paper.detail, alignment: .trailing)
                out.sheetText(interval, f.slice(25, 32), FontSpec(size: 19, weight: .bold, monospacedDigits: true), Paper.ink)
            }.frame(width: w, height: 64)
                .accessibility(identifier: "history.summary", label: [stamp, interval, label].joined(separator: ", "), role: .staticText)
            eventTrace(plot, scan: scan)
            if pages > 0 {
                HStack(spacing: 0) {
                    sheetAction("history.previous", "‹", 36, label: L10n.text("history.previous"),
                                enabled: page > 0, size: 21) { actions.onHistory(.page(page - 1)) }
                    let index = "\(page + 1) / \(pages)"
                    let title = proc ? (scan.map { clockLabel($0.at) } ?? "—") + "    ·    " + index : index
                    activityLine("page", title, width: w - 72, height: 36, centered: true)
                    sheetAction("history.next", "›", 36, label: L10n.text("history.next"),
                                enabled: page + 1 < pages, size: 21) { actions.onHistory(.page(page + 1)) }
                }
            } else if let last = plot.activityValues.lastIndex(where: { $0 != nil }) {
                sheetAction("history.latest", L10n.text("history.latest") + "   " + clockLabel(d.window.bins[last].start),
                            w) { actions.onHistory(.pin(last)) }
            } else {
                activityLine("hint", L10n.text("history.stripHelp"), width: w, height: 36)
            }
            if proc {
                processRecord(scan, height: room)
            } else {
                callRecord(d, page: page, height: room)
            }
        }.frame(width: w, height: height, alignment: .topLeading))
    }

    private func eventTrace(_ plot: HistoryPlot, scan: HistoryScan?) -> some SwiftalView {
        let d = plot.display
        let proc = plot.section == .processes
        let value = proc ? percent(scan?.rows.first?.cpu) : String(d.calls.count)
        let label = proc ? L10n.text("history.perCore") : "MCP"
        let peak = max(100, d.peakScan?.rows.first?.cpu ?? 0)
        let samples = d.scans
        let calls = d.calls
        let start = d.bin.start, length = max(1, d.selectionEnd.timeIntervalSince(start))
        return HistoryReadout("trace",state.historyWidth,112) { f, out in
            let bold = FontSpec(size: 37, weight: .bold, monospacedDigits: true)
            out.sheetText(value, f.slice(0, 48, width: f.width * 0.61), bold, Paper.ink)
            if proc {
                out.sheetText("CPU", f.slice(4, 19, x: f.width * 0.61), FontSpec(size: 12, weight: .bold),
                              Paper.teal, alignment: .trailing)
            }
            out.sheetText(label, f.slice(proc ? 23 : 10, 21, x: f.width * 0.61), FontSpec(size: 11, weight: .semibold),
                          Paper.teal, alignment: .trailing)
            func x(_ time: Date) -> Float {
                f.x + 2 + Float(min(1, max(0, time.timeIntervalSince(start) / length))) * (f.width - 4)
            }
            let base = f.maxY - 8
            out.rule(f, y: base)
            if proc {
                for reading in samples {
                    guard let cpu = reading.rows.first?.cpu else { continue }
                    let selected = reading.at == scan?.at
                    let h = Float(cpu / peak) * 46
                    let top = base - max(2, h)
                    let ink = selected ? Paper.cursor : Paper.teal
                    out.line(from: .init(x: x(reading.at), y: base), to: .init(x: x(reading.at), y: top),
                             color: ink, width: selected ? 3 : 1.5, glow: 0)
                    if selected { out.circle(.init(x: x(reading.at) - 3, y: top - 3, width: 6, height: 6), fill: ink) }
                }
            } else {
                // One mark per call, positioned by its actual time. Highlight the visible page.
                let offset = d.pageIndex(.agents) * HistoryDisplay.callsPerPage
                for (i, call) in calls.enumerated() {
                    let visible = (offset..<(offset + HistoryDisplay.callsPerPage)).contains(i)
                    let pos = x(call.date)
                    out.line(from: .init(x: pos, y: base - 39), to: .init(x: pos, y: base - 1),
                             color: visible ? Paper.cursor : Paper.teal, width: visible ? 2.5 : 1, glow: 0)
                }
            }
        }.frame(width: state.historyWidth, height: 112)
            .onDrag { event in
                guard event.phase == .began || event.phase == .changed else { return }
                let position = (event.localLocation.x - 2) / max(1, state.historyWidth - 4)
                let when = start.addingTimeInterval(length * Double(position))
                if let page = d.page(closestTo: when, in: plot.section) { actions.onHistory(.page(page)) }
            }
            .cursor(d.pageCount(plot.section) > 0 ? .crosshair : .arrow)
            .accessibility(identifier: "history.signal", label: (proc ? "CPU " : "") + label + " " + value, role: .staticText)
    }

    private func processRecord(_ scan: HistoryScan?, height: Float) -> AnySwiftalView {
        let w = state.historyWidth
        let rows = scan?.rows ?? []
        let maximum = max(100, rows.first?.cpu ?? 0)
        return AnySwiftalView(VStack(alignment: .leading, spacing: 0) {
            if rows.isEmpty {
                activityLine("empty", L10n.text("history.noProcesses"), width: w, height: 44)
            } else {
                activityLine("scan", "CPU TOP 3", width: w, height: 27)
                rows.enumerated().map { index, row in
                    let pid = "PID \(row.pid)", cpu = percent(row.cpu)
                    let caption = row.agent.map { pid + "     ↳  " + $0 } ?? pid
                    let spoken = [row.name, pid, cpu, row.agent].compactMap { $0 }.joined(separator: ", ")
                    return HistoryReadout("proc.\(index)",w,(height-30)/3) { f, out in
                        out.rule(f)
                        let font = FontSpec(size: 15, weight: .bold, monospacedDigits: true)
                        out.sheetText(row.name, f.slice(7, 26, width: f.width - 76), font, Paper.ink)
                        out.sheetText(cpu, f.slice(7, 26, x: f.width - 73), font, Paper.teal, alignment: .trailing)
                        out.sheetText(caption, f.slice(34, 18), FontSpec(size: 11, weight: .medium, monospacedDigits: true), Paper.detail)
                        // Each segment represents one core. Keep the scale common to this scan.
                        let cores = max(1, min(128, Int(ceil(maximum / 100))))
                        let pitch = f.width / Float(cores)
                        for j in 0..<cores {
                            let x = f.x + Float(j) * pitch
                            let extent = max(1, pitch - 2)
                            let filled = extent * Float(min(1, max(0, row.cpu / 100 - Double(j))))
                            out.roundedRect(.init(x: x, y: f.y + 59, width: extent, height: 3), fill: Paper.rule)
                            if filled > 0 {
                                out.roundedRect(.init(x: x, y: f.y + 59, width: filled, height: 3),
                                                fill: index == 0 ? Paper.cursor : Paper.teal)
                            }
                        }
                    }.frame(width: w, height: (height - 30) / 3)
                        .accessibility(identifier: "history.row.\(index)", label: spoken, role: .staticText)
                }
            }
        }.frame(width: w, height: height, alignment: .topLeading))
    }

    private func callRecord(_ d: HistoryDisplay, page: Int, height: Float) -> AnySwiftalView {
        let w = state.historyWidth
        let start = page * HistoryDisplay.callsPerPage
        let visible = d.calls.dropFirst(start).prefix(HistoryDisplay.callsPerPage)
        let owners = d.peakScan?.rows.compactMap { row in row.agent.map { $0 + "  →  " + row.name } } ?? []
        return AnySwiftalView(VStack(alignment: .leading, spacing: 0) {
            if visible.isEmpty {
                activityLine("noCalls", L10n.text("history.noCalls"), width: w, height: 44)
            }
            visible.enumerated().map { i, call in
                let stamp = clockLabel(call.date), name = call.agent, tool = PanelView.toolLabel(call)
                return HistoryReadout("agent.\(i)",w,49) { f, out in
                    out.rule(f)
                    out.circle(.init(x: f.x, y: f.y + 11, width: 5, height: 5), fill: Paper.cursor)
                    out.sheetText(stamp, f.slice(3, 21, x: 10, width: 62), FontSpec(size: 11, monospacedDigits: true), Paper.detail)
                    out.sheetText(name, f.slice(3, 21, x: 73), FontSpec(size: 13, weight: .bold), Paper.teal)
                    out.sheetText(tool, f.slice(23, 22, x: 10), FontSpec(size: 12, weight: .medium), Paper.ink)
                }.frame(width: w, height: 49)
                    .accessibility(identifier: "history.call.\(start + i)", label: stamp + ", " + name + ", " + tool, role: .staticText)
            }
            let stamp = d.peakScan.map { "   " + clockLabel($0.at) } ?? ""
            activityLine("calls", L10n.text("history.owners") + stamp, width: w, height: 35)
            if owners.isEmpty {
                activityLine("owner", L10n.text("history.noOwner"), width: w, height: 28)
            }
            owners.enumerated().map { i, path in
                activityLine("path.\(i)", path, width: w, height: 24)
            }
            if visible.count <= 2 {
                liveSessions
            }
        }.frame(width: w, height: height, alignment: .topLeading))
    }

    private var liveSessions: some SwiftalView {
        let sessions = state.data.screen.agents
        let groups = Dictionary(grouping: sessions, by: { $0.agentName ?? $0.client ?? $0.name })
        let title = L10n.text("history.live") + "   ·   "
            + (sessions.isEmpty ? L10n.text("agent.idle") : L10n.text("agent.active", sessions.count))
        let w = state.historyWidth
        return VStack(alignment: .leading, spacing: 0) {
            HistoryReadout("sessions",w,38) { f, out in
                out.rule(f, y: f.y + 8)
                out.sheetText(title, f.slice(13, 23), FontSpec(size: 12, weight: .bold), Paper.teal)
            }.frame(width: w, height: 38)
                .accessibility(identifier: "history.sessions", label: title, role: .header)
            groups.keys.sorted().prefix(3).enumerated().map { i, name in
                let text = name + "    " + L10n.text("client.sessions", groups[name]?.count ?? 0)
                return activityLine("session.\(i)", text, width: w, height: 23)
            }
        }
    }

    private func activityLine(_ id: String, _ value: String, width: Float, height: Float,
                              centered: Bool = false) -> some SwiftalView {
        HistoryReadout("activity."+id,width,height) { f, out in
            out.sheetText(value, f, FontSpec(size: 12, weight: .semibold, monospacedDigits: true),
                          id == "calls" || id == "scan" ? Paper.teal : Paper.detail,
                          alignment: centered ? .center : .leading)
        }.frame(width: width, height: height)
            .accessibility(identifier: "history." + id, label: value, role: .staticText)
    }
}

private extension Rect2D {
    func slice(_ top: Float, _ h: Float, x inset: Float = 0, width w: Float? = nil) -> Rect2D {
        Rect2D(x: x + inset, y: y + top, width: w ?? (width - inset), height: h)
    }
}

private extension PrimitiveEmitter {
    mutating func rule(_ rect: Rect2D, y: Float? = nil) {
        line(from: .init(x: rect.x, y: y ?? rect.y), to: .init(x: rect.maxX, y: y ?? rect.y),
             color: Paper.rule, width: 1, glow: 0)
    }
}
