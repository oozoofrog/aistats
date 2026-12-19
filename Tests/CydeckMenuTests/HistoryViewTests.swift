import AppKit
import CydeckCore
import Swiftal
import Testing
@testable import CydeckMenu

extension PanelFixtures {
    static func historyRecording() throws -> (ScreenSnapshot, HistoryWindow) {
        var screen = try PanelFixtures.screen()
        screen.panelAppearance = .his
        let sample = try #require(screen.sample)
        let points = (0..<30).map { i in
            var point = HistoryPoint(snapshot: sample)
            point.t = Date(timeIntervalSince1970: Double(i * 30 + 10))
            point.cpuPercent = Double((i * 13) % 100)
            point.gpuPercent = Double((i * 7) % 100)
            point.memoryPressure = i == 14 ? "critical" : i == 15 ? "warning" : "normal"
            return point
        }
        return (screen, HistoryWindow(points: points, span: .quarterHour, through: Date(timeIntervalSince1970: 895)))
    }

    static func historyActivity(_ window: HistoryWindow) -> HistoryActivity {
        var scans: [HistoryScan] = []
        var calls: [ActivityStore.Call] = []
        let agents = ["Codex", "Claude Code", "Codex", "Gemini CLI"]
        let tools = ["get_system_stats", "get_top_processes", "diagnose_system", "find_processes"]
        for (i, bin) in window.bins.enumerated() where i != 5 && i != 12 {
            for j in 0..<12 {
                let cpu = Double(50 + (j * 101 + i * 37) % 146)
                let rows: [HistoryScan.Entry] = [
                    .init(name: "swift-frontend", pid: 5281, cpu: cpu, agent: "Codex"),
                    .init(name: "SourceKitService", pid: 412, cpu: 32.1, agent: nil),
                    .init(name: "node", pid: 19458, cpu: 26.4, agent: "Claude Code")
                ]
                scans.append(.init(at: bin.start.addingTimeInterval(Double(j * 2 + 3)), rows: rows))
            }
            for j in 0..<(i % 8) {
                calls.append(.init(date: bin.start.addingTimeInterval(Double(1 + j * 4)),
                                   agent: agents[j % 4], tool: tools[j % 4]))
            }
        }
        return HistoryActivity(window: window, scans: scans, calls: calls)
    }

}

@MainActor @Suite(.serialized) struct HistoryViewTests {
    private func fixture() throws -> (ScreenSnapshot, HistoryWindow) {
        try PanelFixtures.historyRecording()
    }

    @Test func timeBoundariesAndMissingProcessData() throws {
        let (_, window) = try fixture()
        let calls = [419, 420, 449, 450].map { t in
            ActivityStore.Call(date: Date(timeIntervalSince1970: Double(t)), agent: "client", tool: "get_system_stats")
        }
        let review = HistoryInspection(window: window, index: 14, scans: [], calls: calls)
        #expect(review.calls == Array(calls[1...2]))
        #expect(review.scans.isEmpty)
        let display = HistoryDisplay(window: window, pinned: review.index)
        #expect(display.criticalIndex == 14 && display.bin.critical == 1)
        #expect(display.peakScan == nil)
    }

    @Test(arguments: [CGFloat(320), 380], [L10n.Language.en, .ko])
    func dedicatedHistoryActivity(width: CGFloat, language: L10n.Language) throws {
        let (screen, window) = try fixture()
        let records = PanelFixtures.historyActivity(window)
        let d = HistoryDisplay(window: window, pinned: 14, activity: records)
        #expect(d.scans.count == 12 && d.calls.count == 6)
        #expect(d.pageCount(.agents) == 2 && d.pageCount(.processes) == 12)
        #expect(d.scans[d.pageIndex(.processes)] == d.peakScan)
        #expect(d.page(closestTo: d.scans[5].at, in: .processes) == 5)
        #expect(d.page(closestTo: d.calls[5].date, in: .agents) == 1)
        #expect(records.bins[5].scans.isEmpty && records.bins[5].calls.isEmpty)
        for tab in [PanelStratum.processes, .agents] {
            let state = SwiftalPanelState(data: PanelData(screen), size: .init(width: width, height: 760),
                                          stratum: tab, history: d, pinnedPhase: 0, language: language)
            let root = SwiftalMainPanelView(state: state, streams: SwiftalPanelChartStreams(screen))
            let shot = try SwiftalSnapshot.render(root: root, viewport: .init(width: Float(width), height: 760),
                                                  scale: 2, clearColor: .clear)
            let scene = shot.scene
            let ids = Set(scene.accessibilityNodes.compactMap(\.identifier))
            #expect(ids.isSuperset(of: ["history.title", "history.summary", "history.plot", "history.section.system",
                                         "history.previous", "history.next", "history.live", "history.section.processes", "history.section.agents"]))
            #expect(ids.isDisjoint(with: ["panel.header", "panel.quit", "panel.githubStar", "agent.sessions",
                                           "process.tab.scan", "history.empty", "history.owner", "history.core"]))
            let rows = ids.filter { $0.hasPrefix("history.row.") }
            let calls = ids.filter { $0.hasPrefix("history.call.") }
            #expect(rows.count == (tab == .processes ? 3 : 0))
            #expect(calls.count == (tab == .agents ? 4 : 0))
            #expect(ids.contains("history.path.0") == (tab == .agents))
            #expect(scene.scrollOverflow == 0)
            for run in scene.textRuns {
                let measured = CoreTextMeasurer.shared.measure(run.text, font: run.font).width
                #expect(measured <= run.frame.width + 0.5, "\(run.text) \(measured) in \(run.frame.width)")
                #expect(run.frame.x >= 0 && run.frame.maxX <= Float(width) && run.frame.maxY <= 760, "\(run.text)")
            }
            if let directory = ProcessInfo.processInfo.environment["CYDECK_HISTORY_SNAPSHOTS"] {
                let data = try #require(NSBitmapImageRep(cgImage: shot.image).representation(using: .png, properties: [:]))
                let name = "\(language.rawValue)-\(Int(width))-HIS-\(tab.tag).png"
                try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
            }
        }
    }

    private func cpuFlaps(_ scene: RenderScene, row: Int) -> [Int] {
        scene.meshes3D.filter { $0.id.hasPrefix("his.flap.cpu.\(row).") }
            .map { Int(round(-$0.transform.rotationEuler.x * 5 / .pi)) }
    }

    @Test(arguments: [CGFloat(320), 380], OverlayStyle.allCases)
    func collapsedHistoryShowsOnlyTheSameDevice(width: CGFloat, style: OverlayStyle) throws {
        var screen = try PanelFixtures.screen()
        screen.panelAppearance = .his
        screen.overlayOptions.style = style
        let expanded = SwiftalPanelState(data: PanelData(screen), size: .init(width: width, height: 760),
                                         pinnedPhase: 0)
        let presentation = OverlayPresentation(screen: screen, agentActiveRecently: true, options: .init(), panelWidth: width)
        let hud = SwiftalOverlayState(presentation: presentation, theme: Theme(), sparkPhaseOverride: 0)
        #expect(hud.viewport.width == expanded.historyWidth && hud.viewport.height == HistorySheet.stageHeight)
        let shot = try SwiftalSnapshot.render(root: SwiftalOverlayHUDView(state: hud), viewport: hud.viewport,
                                              scale: 2, clearColor: .clear)
        let scene = shot.scene
        let ids = scene.accessibilityNodes.compactMap(\.identifier)
        #expect(ids == [SwiftalOverlayHUDView.accessibilityID])
        #expect(scene.meshes3D.filter { $0.id == HistoryBoard.meshID }.count == 1)
        #expect(scene.viewports3D.contains { $0.id == HistoryBoard.viewportID && $0.camera.orthographic })
        #expect(cpuFlaps(scene,row:2) == [2,3])
        #expect(scene.textRuns.contains { $0.text == "%" })
        #expect(scene.textRuns.contains { $0.text == "RPM" })
        #expect(!scene.textRuns.contains { ["HIS", "SYS", "CYDECK"].contains($0.text) })
        let bitmap = NSBitmapImageRep(cgImage: shot.image)
        #expect(bitmap.colorAt(x: 2, y: 2)?.alphaComponent == 0)
        if style == .strip, let directory = ProcessInfo.processInfo.environment["CYDECK_HISTORY_SNAPSHOTS"] {
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("HIS-HUD-\(Int(width)).png"))
        }
    }

    @Test func stripUsesTheSameIntervalForDraggingAndDisplay() {
        let height: Float = 668
        let pitch = (height - HistorySheet.margin * 2) / Float(HistoryWindow.columns)
        #expect(HistorySheet.index(at: -10, height: height) == 0)
        for i in 0..<HistoryWindow.columns {
            let y = HistorySheet.margin + (Float(i) + 0.5) * pitch
            #expect(HistorySheet.index(at: y, height: height) == i)
        }
        #expect(HistorySheet.index(at: height + 2, height: height) == 29)
    }

    @Test func boardUsesMeasuredCoolingInsteadOfModelSilhouettes() throws {
        let base = try PanelFixtures.screen()
        let fan = try #require(base.sample?.sensors?.fans.first)
        for count in [0, 1, 2, 3, 4, 10] {
            var screen = base
            screen.sample?.sensors?.fans = Array(repeating: fan, count: count)
            var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: 320, height: 760), pinnedPhase: 0)
            #expect(!state.anatomyLayout.onBoard)
            screen.panelAppearance = .his
            state.data = PanelData(screen)
            let layout = state.anatomyLayout
            #expect(layout.onBoard && layout.fans.count == count)
            #expect(layout.components.count == MetricID.allCases.count)
            let geo = AnatomyStageGeometry(layout: layout, width: state.historyWidth)
            #expect(geo.board.width >= 190 && geo.board.height >= 155)
            let root = SwiftalMainPanelView(state: state, streams: SwiftalPanelChartStreams(screen))
            let scene = SwiftalEngine(root: root, viewport: .init(width: 320, height: 760)).buildSceneSync()
            let board = try #require(scene.meshes3D.first { $0.id == HistoryBoard.meshID })
            #expect(board.layerID == PanelSpatial.coreLayer && board.viewportID == HistoryBoard.viewportID)
            let parts = try #require(layout.historyBoard).parts
            let solids = scene.meshes3D.filter { $0.viewportID == HistoryBoard.viewportID && $0.id.hasPrefix("history.") }
            #expect(scene.meshes3D.filter { $0.id.hasPrefix("his.train.") }.count == HistoryGearTrain.wheels.count)
            #expect(solids.count == parts.count)
            #expect(Set(solids.map(\.id)) == Set(parts.map { "history." + $0.key }))
            #expect(solids.filter { $0.id.hasPrefix("history.fan.") }.count == count)
            for item in solids where item.id != HistoryBoard.meshID {
                #expect(item.layerID == item.id + ".mount")
                #expect(item.mesh.vertices.allSatisfy { $0.normal.x.isFinite && $0.normal.y.isFinite && $0.normal.z.isFinite })
            }
            #expect(scene.viewports3D.contains { $0.id == board.viewportID && $0.depthBuffer == .automatic && $0.camera.orthographic })
            #expect(board.mesh.triangleCount > 0 && board.mesh.triangleCount < 2000)
            #expect(board.mesh.vertices.allSatisfy { $0.normal.x.isFinite && $0.position.z < 0 })
            #expect(Set(board.mesh.vertices.map { $0.position.z }).count >= 5)
            #expect(board.mesh.indices.allSatisfy { Int($0) < board.mesh.vertices.count })
            if let directory = ProcessInfo.processInfo.environment["CYDECK_HISTORY_SNAPSHOTS"] {
                let shot = try SwiftalSnapshot.render(root: root, viewport: .init(width: 320, height: 760), scale: 2,
                                                      clearColor: Ink.ground.rgba)
                let board = try #require(shot.image.cropping(to: CGRect(x: 146, y: 154, width: 480, height: 510)))
                let data = try #require(NSBitmapImageRep(cgImage: board).representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("his-board-\(count).png"))
            }
        }
    }

    @Test(arguments: [CGFloat(320), 380], MacFormFactor.allCases)
    func onlyHistoryPlacesMetricTargetsOnTheirPackages(width: CGFloat, factor: MacFormFactor) throws {
        var screen = try PanelFixtures.screen(formFactor: factor)
        var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: width, height: 760), pinnedPhase: 0)
        let normal = AnatomyStageGeometry(layout: state.anatomyLayout, width: state.contentWidth)
        #expect(normal.stage.slotRects.count == 6)
        screen.panelAppearance = .his
        state.data = PanelData(screen)
        let geo = AnatomyStageGeometry(layout: state.anatomyLayout, width: state.historyWidth)
        #expect(geo.stage.slotRects.isEmpty && geo.board.width > 2 * normal.board.width)
        let root = SwiftalMainPanelView(state: state, streams: SwiftalPanelChartStreams(screen))
        let scene = SwiftalEngine(root: root, viewport: .init(width: Float(width), height: 760)).buildSceneSync()
        let nodes = scene.accessibilityNodes
        let core = try #require(nodes.first { $0.identifier == "history.core" })
        let spaces = scene.legacySpaces(scrollOffsetY: 0)
        let layer = try #require(scene.spatialLayers.first { $0.id == PanelSpatial.coreLayer })
        #expect(layer.declared.rotationEuler == .zero)
        #expect(!scene.spaceChain(core.scrollGroup).contains(layer.groupId))
        for id in MetricID.allCases {
            let matches = nodes.filter { $0.identifier == "metric." + id.rawValue }
            #expect(matches.count == 1)
            let node = try #require(matches.first)
            let target = node.frame
            #expect(scene.spaceChain(node.scrollGroup).contains(layer.groupId))
            let center = spaces[Int(node.scrollGroup)].toView(Point2D(x: target.midX, y: target.midY))
            #expect(scene.hitRegion(at: center, spaces: spaces)?.nodeID == node.id)
            let die = geo.die(id)
            #expect(abs(target.x - core.frame.x - die.x) < 1 && abs(target.y - core.frame.y - die.y) < 1)
            #expect(abs(target.width - die.width) < 1 && abs(target.height - die.height) < 1)
            #expect(target.width >= 40 && target.height >= 24)
            #expect(state.anatomyLayout.leader(id, in: geo.schematicSize).isEmpty)
        }
        for run in scene.textRuns where run.frame.y >= core.frame.y && run.frame.maxY <= core.frame.maxY {
            let w = CoreTextMeasurer.shared.measure(run.text, font: run.font).width
            #expect(w <= run.frame.width + 0.1, "\(run.text) \(w) in \(run.frame.width)")
        }
        #expect(cpuFlaps(scene,row:2) == [2,3])
        #expect(scene.textRuns.contains { $0.text == "%" })
        #expect(cpuFlaps(scene,row:1) == [6,8])
        #expect(scene.textRuns.contains { $0.text == "°C" })
        #expect(scene.textRuns.contains { $0.text == "RPM" } == !state.anatomyLayout.fans.isEmpty)
        state.implantBlend = 1
        #expect(state.anatomyLayout.onBoard)
    }

    @Test(arguments: [L10n.Language.ko, .en])
    func standaloneHistoryOwnsTheWholePanelAndDoesNotInventPowerReadings(_ language: L10n.Language) throws {
        let fixture = try fixture()
        var screen = fixture.0
        screen.sample?.battery = nil
        screen.overlayOptions.isEnabled = true
        var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: 320, height: 760),
                                      history: HistoryDisplay(window: fixture.1, pinned: nil),
                                      pinnedPhase: 0, standalone: true, language: language)
        state.implantBlend = 1
        state.anatomyMode = .implants
        for metric in MetricID.allCases {
            state.selectedMetric = metric
            let root = SwiftalMainPanelView(state: state, actions: SwiftalPanelActions(onClose: {}),
                                            streams: SwiftalPanelChartStreams(screen))
            let scene = SwiftalEngine(root: root, viewport: .init(width: 320, height: 760)).buildSceneSync()
            let ids = Set(scene.accessibilityNodes.compactMap(\.identifier))
            #expect(ids.isSuperset(of: ["history.core", "history.plot", "panel.close", "panel.pin", "metric." + metric.rawValue]))
            #expect(!ids.contains(where: { $0.hasPrefix("implant.") }))
            if metric == .battery {
                let peak = try #require(scene.accessibilityNodes.first { $0.identifier == "history.peak" })
                #expect(!peak.isEnabled)
                #expect(scene.textRuns.contains { $0.text == "PWR" })
                #expect(scene.textRuns.contains { $0.text == L10n.withLocale(language.rawValue) { L10n.text("history.empty") } })
            }
            for run in scene.textRuns {
                let w = CoreTextMeasurer.shared.measure(run.text, font: run.font).width
                #expect(w <= run.frame.width + 0.5, "\(run.text) \(w) in \(run.frame.width)")
            }
        }
    }

    @Test(arguments: [CGFloat(320), 380], [L10n.Language.en, .ko])
    func pinnedPanelFits(width: CGFloat, language: L10n.Language) throws {
        let (screen, window) = try fixture()
        let size = CGSize(width: width, height: 760)
        let streams = SwiftalPanelChartStreams(screen)
        for tab in PanelStratum.allCases {
            let state = SwiftalPanelState(data: PanelData(screen), size: size, stratum: tab,
                                          history: HistoryDisplay(window: window, pinned: 14), canGoBack: true,
                                          pinnedPhase: 0, language: language)
            let root = SwiftalMainPanelView(state: state, streams: streams)
            let result = try SwiftalSnapshot.render(root: root, viewport: .init(width: Float(width), height: 760),
                                                    scale: 2, clearColor: Ink.ground.rgba, streams: [streams.cpu, streams.gpu])
            let scene = result.scene
            let ids = Set(scene.accessibilityNodes.compactMap(\.identifier))
            #expect(ids.contains("history.plot") && ids.contains("history.summary"))
            let choices = scene.accessibilityNodes.filter { $0.identifier?.hasPrefix("history.section.") == true }
            #expect(choices.count == 3 && choices.allSatisfy { $0.role == .radioButton })
            #expect(choices.filter(\.isSelected).compactMap(\.identifier) == ["history.section." + tab.rawValue])
            #expect(!scene.textRuns.contains { $0.text == "HIS" || $0.text.contains("↗") || $0.text.contains("SYS") })
            #expect(!ids.contains { $0.hasPrefix("cydeck.theme.") })
            if tab == .system {
                let strip = try #require(scene.accessibilityNodes.first { $0.identifier == "history.plot" })
                #expect(strip.frame.height > 6 * strip.frame.width)
                #expect(ids.contains("history.title") && !ids.contains("stratum.system"))
                #expect(ids.isDisjoint(with: ["panel.header", "panel.mode.internal", "panel.mode.implants", "strain.gauge",
                                               "panel.githubStar", "panel.quit", "stratum.processes", "stratum.agents"]))
                #expect(!scene.spatialLayers.contains { $0.id == PanelSpatial.gridLayer })
            }
            #expect(ids.contains("history.empty") == (tab == .processes))
            #expect(ids.contains("history.owner") == (tab == .agents))
            #expect(!ids.contains("process.tab.scan") && !ids.contains("agent.sessions"))
            #expect(scene.scrollOverflow == 0)
            for run in scene.textRuns {
                #expect(run.frame.x >= -0.5 && run.frame.maxX <= Float(width) + 0.5, "\(run.text)")
                if tab == .system {
                    let measured = CoreTextMeasurer.shared.measure(run.text, font: run.font).width
                    #expect(measured <= run.frame.width + 0.1, "\(run.text) \(measured) in \(run.frame.width)")
                }
                if run.frame.y > 95 && run.frame.y < 701 {
                    #expect(!run.text.hasSuffix("…"), "\(run.text)")
                }
            }
            if let directory = ProcessInfo.processInfo.environment["CYDECK_HISTORY_SNAPSHOTS"] {
                let data = try #require(NSBitmapImageRep(cgImage: result.image).representation(using: .png, properties: [:]))
                let name = "\(language.rawValue)-\(Int(width))-\(tab == .system ? "HIS" : tab.tag).png"
                try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
            }
        }
    }

    @Test(arguments: [CGFloat(320), 380], [L10n.Language.ko, .en])
    func settingsUseTheActiveTheme(width: CGFloat, language: L10n.Language) throws {
        var screen = try PanelFixtures.screen()
        screen.overlayOptions.isEnabled = true
        for theme in PanelAppearance.allCases {
            screen.panelAppearance = theme
            let state = SwiftalPanelState(data: PanelData(screen), size: .init(width: width, height: 760),
                                          stratum: .agents, showSettingsSheet: true, pinnedPhase: 0,
                                          language: language)
            let root = SwiftalMainPanelView(state: state, streams: SwiftalPanelChartStreams(screen))
            let shot = try SwiftalSnapshot.render(root: root, viewport: .init(width: Float(width), height: 760),
                                                  scale: 2, clearColor: .clear)
            let scene = shot.scene
            let ids = Set(scene.accessibilityNodes.compactMap(\.identifier))
            #expect(ids.isSuperset(of: ["panel.settings", "cydeck.theme.his", "cydeck.theme.cydeck",
                                        "cydeck.overlayHUD", "cydeck.launchAtLogin", "cydeck.soundEffects", "cydeck.crtEffect"]))
            let choices = scene.accessibilityNodes.filter { $0.identifier?.hasPrefix("cydeck.theme.") == true }
            #expect(choices.filter(\.isSelected).compactMap(\.identifier) == ["cydeck.theme." + theme.rawValue])
            #expect(ids.contains("panel.header") == (theme == .cydeck))
            #expect(ids.contains("history.settings") == (theme == .his))
            #expect(!ids.contains("stratum.history"))
            #expect(scene.scrollRegions.map(\.id) == [PanelStratum.settingsScrollRegion])
            guard theme == .his else { continue }
            #expect(!ids.contains { $0.hasPrefix("cydeck.overlayStyle.") || $0.hasPrefix("history.section.") })
            #expect(!scene.spatialLayers.contains { $0.id == PanelSpatial.gridLayer })
            #expect(scene.scrollOverflow == 0)
            for run in scene.textRuns {
                #expect(run.frame.x >= -0.5 && run.frame.maxX <= Float(width) + 0.5, "\(run.text)")
                #expect(!run.text.hasSuffix("…"), "\(run.text)")
                let measured = CoreTextMeasurer.shared.measure(run.text, font: run.font).width
                #expect(measured <= run.frame.width + 0.5, "\(run.text) \(measured) in \(run.frame.width)")
            }
            if let directory = ProcessInfo.processInfo.environment["CYDECK_HISTORY_SNAPSHOTS"] {
                let png = try #require(NSBitmapImageRep(cgImage: shot.image).representation(using: .png, properties: [:]))
                let name = "\(language.rawValue)-\(Int(width))-HIS-settings.png"
                try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
            }
        }
    }

    @Test(arguments: PanelAppearance.allCases)
    func fansAdvanceCounterclockwiseOnPanelAndHUD(_ appearance: PanelAppearance) throws {
        var screen = try PanelFixtures.screen(formFactor: .macBookPro)
        screen.panelAppearance = appearance
        screen.overlayOptions.style = .xray
        let fan = try #require(screen.sample?.sensors?.fans.first)
        screen.sample?.sensors?.fans = [fan, fan]
        var panel = SwiftalPanelState(data: PanelData(screen), size: .init(width: 380, height: 760))
        let count = panel.anatomyLayout.fans.count
        #expect(count == 2)
        var bank = FanRotorBank()
        bank.update(fanCount: count, readings: panel.readings, allowMotion: true, at: 0)
        panel.fanRotors = bank.rotors
        let main = SwiftalMainPanelView(state: panel, streams: .init(screen))
        let expanded = SwiftalEngine(root: main, viewport: .init(width: 380, height: 760)).buildSceneSync()
        let presentation = OverlayPresentation(screen: screen, agentActiveRecently: false, options: .init())
        let hud = SwiftalOverlayState(presentation: presentation, theme: Theme(), fanRotors: bank.rotors)
        let compact = SwiftalEngine(root: SwiftalOverlayHUDView(state: hud), viewport: hud.viewport).buildSceneSync()
        for scene in [expanded, compact] {
            let blades = scene.primitives.map(\.motion).filter(\.isAnimated)
            #expect(Set(blades.map(\.pivot)).count == count)
            #expect(blades.allSatisfy { $0.rate < 0 })
        }
        bank.update(fanCount: count, readings: panel.readings, allowMotion: false, at: 0.25)
        #expect(!bank.isSpinning)
    }
}
