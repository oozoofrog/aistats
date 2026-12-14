import Swiftal
import AppKit
import StatsCore
import SwiftUI
import Testing
@testable import AIStatsMenu

struct MacAnatomyAndCRTHostTests {
    @Test func cutawaysHaveDistinctBoundedZones() throws {
        let fanCounts: [MacFormFactor: Int] = [
            .macMini: 1, .macStudio: 2, .macBookPro: 2, .macBookAir: 0, .iMac: 2, .macPro: 3, .unknown: 0
        ]
        #expect(MacFormFactor.allCases.count == 7)
        #expect(MetricID.allCases.count == 6)
        var previous: [MacAnatomyLayout] = []
        for factor in MacFormFactor.allCases {
            let layout = MacAnatomyLayout(factor)
            #expect(layout.fans.count == fanCounts[factor])
            #expect(layout.components.count == 6)
            var anchors: [CGPoint] = []
            for id in MetricID.allCases {
                let bank = try #require(layout.components[id])
                let first = try #require(bank.first)
                let anchor = layout.anchor(id)
                #expect(!anchors.contains(anchor))
                anchors.append(anchor)
                #expect(anchor.x >= first.minX && anchor.x <= first.maxX)
                #expect(anchor.y > first.minY && anchor.y < first.maxY)
                for rect in bank {
                    #expect(!rect.isEmpty)
                    #expect(rect.minX > 0 && rect.minY > 0 && rect.maxX < 1 && rect.maxY < 1)
                }
                if id == .battery && factor == .macBookPro {
                    #expect(bank.count == 6)
                    #expect(first.minY > 0.5)
                }
                if id == .battery && factor == .macBookAir { #expect(bank.count == 4) }
            }
            for other in previous {
                #expect(layout.components != other.components)
                #expect(anchors != MetricID.allCases.map(other.anchor))
            }
            previous.append(layout)
        }
    }

    @Test(KoreanUI()) func inspectorIncludesOnlyMeasuredHardware() throws {
        var screen = try PanelFixtures.screen()
        screen.sample?.battery = nil
        let data = PanelData(screen)
        #expect(data.powerSlotDisplay.reading == "22W")
        #expect(data.powerSlotDisplay.fraction == 22.4 / 100)
        #expect(data.inspectorLines(.cpu) == ["P-코어 15% (8C) · E-코어 26% (4C)", "온도 67.8°C · 전력 12.4W"])
        #expect(data.inspectorLines(.gpu) == ["온도 61.3°C · 전력 4.2W · ANE 0.01W"])
        #expect(data.inspectorLines(.memory).contains("스왑 0 B · DRAM 전력 1.7W"))
        #expect(data.inspectorLines(.disk) == ["읽기 74.7 MB/s · 쓰기 9.3 MB/s", "온도 55.6°C"])
        #expect(data.inspectorLines(.battery) == ["시스템 전력 22.4 W · 팬 1,545 RPM"])
        #expect(data.inspectorLines(.network) == ["활성 포트/연결 3"])
        screen.sample?.sensors = nil
        screen.sample?.cpu.pCorePercent = nil
        screen.sample?.cpu.eCoreCount = nil
        screen.sample?.disk?.writeBytesPerSecond = nil
        let partial = PanelData(screen)
        #expect(partial.powerSlotDisplay.reading == "AC 전원")
        #expect(partial.powerSlotDisplay.fraction == nil)
        #expect(partial.inspectorLines(.cpu) == ["E-코어 26%"])
        #expect(partial.inspectorLines(.disk) == ["읽기 74.7 MB/s"])
        #expect(partial.inspectorLines(.battery).isEmpty)
        #expect(partial.inspectorLines(.gpu).isEmpty)
    }

    @Test(KoreanUI()) func telemetryAndStatusTitle() throws {
        var screen = try PanelFixtures.screen(warning: true, formFactor: .macStudio)
        let data = PanelData(screen)
        let gpu = try #require(data.metrics[.gpu])
        #expect(screen.gpuHistory.count == 60)
        #expect(gpu.available && gpu.reading == "46%")
        #expect(gpu.detail == "렌더 41% · 타일러 12% · 4.0 GB")
        #expect(gpu.fraction == 46.2 / 100)
        #expect(data.metrics[.battery] == nil)
        #expect(data.powerSlotDisplay.warning)
        #expect(data.powerSlotDisplay.reading == "22W")
        #expect(data.powerSlotDisplay.detail == "열 상태 높음 · 가동 1h 23m")
        #expect(data.bootLabels.contains("GPU") && !data.bootLabels.contains("BATTERY"))
        #expect(!PanelData(ScreenSnapshot()).bootLabels.contains("GPU"))
        var sample = try #require(screen.sample)
        #expect(AppModel.title(for: sample) == "CPU 23%  GPU 46%  MEM 61%")
        sample.unavailable = ["gpu"]
        screen.sample = sample
        let failed = try #require(PanelData(screen).metrics[.gpu])
        #expect(!failed.available && failed.reading == "측정 실패")
        #expect(failed.fraction == nil && failed.detail == "Apple M4 Pro")
        #expect(AppModel.title(for: sample) == "CPU 23%  GPU —  MEM 61%")
        sample.gpu = nil
        sample.unavailable = nil
        screen.sample = sample
        #expect(PanelData(screen).metrics[.gpu]?.reading == "측정 실패")
        #expect(AppModel.title(for: sample) == "CPU 23%  MEM 61%")
    }

    @MainActor @Test func gpuPlotAnimatesIndependently() throws {
        let motion = HostMotion(host: "gpu", clock: AnimationClock(time: { 10 }))
        var screen = try PanelFixtures.screen()
        motion.expose(Exposure(), data: PanelData(screen))
        defer { motion.pause(closing: true) }
        let gpu = try #require(motion.cells[.gpuChartChange])
        let cpu = try #require(motion.cells[.chartChange])
        let original = cpu.frame
        #expect(gpu.frame == .plot(.settled(PlotPoint.settled(screen.gpuHistory))))
        gpu.recordDraw(gpu.frame)
        screen.gpuHistory.removeFirst()
        screen.gpuHistory.append(CPUPoint(id: 60, value: 78))
        motion.update(PanelData(screen))
        motion.tick(10)
        motion.tick(10 + Motion.transition / 2)
        guard case .plot(let plot) = gpu.frame else { Issue.record("Missing GPU frame"); return }
        let last = try #require(plot.last)
        #expect(last.alpha > 0 && last.alpha < 1)
        motion.tick(11)
        #expect(gpu.frame == .plot(.settled(PlotPoint.settled(screen.gpuHistory))))
        #expect(cpu.frame == original)
    }

    @MainActor @Test func closeCanSettleReverseOrBeSuperseded() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let crt = CRTController(now: { 0 })
        let host = PanelHost(id: "test", model: AppModel(directory: directory), clock: AnimationClock(time: { 0 }),
                             theme: Theme(), crt: crt, confirm: { _, _ in })
        var count = 0
        host.open(on: nil)
        #expect(crt.phase == .turningOn(progress: 0))
        crt.tick(CRTMath.turnOnDuration)
        #expect(crt.phase == .on)
        host.requestClose { count += 1 }
        #expect(crt.phase == .turningOff(progress: 0))
        #expect(count == 0)
        crt.tick(CRTMath.turnOffDuration)
        crt.tick(1)
        #expect(crt.phase == .off && count == 1)
        host.close()
        host.open(on: nil)
        let presentation = host.presentation
        host.requestClose { count += 1 }
        crt.tick(CRTMath.turnOffDuration / 2)
        #expect(host.isClosingCRT)
        host.open(on: nil)
        #expect(host.presentation == presentation && crt.phase == .turningOn(progress: 0))
        crt.tick(1)
        #expect(count == 1 && crt.phase == .on)
        host.requestClose { count += 1 }
        host.close()
        #expect(!host.shown && crt.phase == .off)
        crt.tick(1)
        #expect(count == 1)
        host.settings(Theme(options: DisplayOptions(reduceMotion: true)))
        host.open(on: nil)
        #expect(crt.phase == .on)
        host.requestClose { count += 1 }
        #expect(count == 2 && crt.phase == .off)
        host.close()
        host.requestClose { count += 1 }
        #expect(count == 3)
    }

    private struct Stage: View {
        let data: PanelData
        @FocusState var focus: PanelFocus?
        var body: some View {
            MacAnatomyView(data: data, selection: .constant(.cpu), focus: $focus).frame(width: 348)
        }
    }

    @MainActor @Test func renderedBlueprintsDifferInsideTheCenterColumn() throws {
        var images = Set<Data>()
        for factor in [MacFormFactor.macMini, .macBookPro, .macStudio, .iMac] {
            let data = PanelData(try PanelFixtures.screen(formFactor: factor))
            let renderer = ImageRenderer(content: Stage(data: data))
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            #expect(image.width == 348 && image.height == 196)
            // The strain gauge (26 + 4 pt) shifts the columns: 95 pt slots leave the schematic at x 125..<253.
            #expect(MacAnatomyLayout.columns(for: 348) == (26, 95))
            let center = try #require(image.cropping(to: CGRect(x: 125, y: 0, width: 128, height: 196)))
            let bitmap = NSBitmapImageRep(cgImage: center)
            let bytes = try #require(bitmap.bitmapData)
            let pixels = Data(bytes: bytes, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
            #expect(pixels.filter { $0 != 0 }.count > 5_000)
            images.insert(pixels)
        }
        #expect(images.count == 4)
    }
}

extension MacAnatomyAndCRTHostTests {
    @MainActor private func metalHost(in view: NSView) -> SwiftalHostView? {
        if let host = view as? SwiftalHostView { return host }
        for child in view.subviews {
            if let host = metalHost(in: child) { return host }
        }
        return nil
    }

    @MainActor @Test func liveMetalStageSelectsEveryPackageAndIgnoresEmptySpace() throws {
        let size = CGSize(width: 128, height: MacAnatomyLayout.stageHeight)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        var selections: [MetricID] = []
        func view(_ factor: MacFormFactor) throws -> some View {
            let data = PanelData(try PanelFixtures.screen(formFactor: factor))
            let scene = SwiftalMacSchematic(layout: MacAnatomyLayout(factor),
                readings: CutawayReadings(data.screen, strain: data.strain, options: .init()),
                selection: nil, options: .init(), phase: nil)
            return SwiftalMacStageView(scene: scene, soundEnabled: false) { selections.append($0) }
                .frame(width: size.width, height: size.height)
                .environment(\.swiftalLiveHost, true)
        }
        let container = NSHostingView(rootView: try view(.macMini))
        window.contentView = container
        container.layoutSubtreeIfNeeded()
        let host = try #require(metalHost(in: container))
        for factor in MacFormFactor.allCases {
            container.rootView = try view(factor)
            container.layoutSubtreeIfNeeded()
            #expect(metalHost(in: container) === host)
            let tap = try #require(host.metalView.onPointerTap)
            #expect(!tap(Point2D(x: 0, y: 0)))
            let layout = MacAnatomyLayout(factor)
            for id in MetricID.allCases {
                for unit in try #require(layout.components[id]) {
                    let box = unit.applying(layout.transform(in: size))
                    selections.removeAll()
                    #expect(tap(Point2D(x: Float(box.midX), y: Float(box.midY))))
                    #expect(selections == [id])
                }
            }
        }
    }

    @MainActor @Test func liveHistoryChangesPixelsWithoutLayoutOrHostReplacement() async throws {
        let screen = try PanelFixtures.screen()
        func chart(_ history: [CPUPoint]) -> some View {
            SwiftalHistoryChartView(history: history).frame(width: 324, height: S.plotHeight)
                .environment(\.swiftalLiveHost, true)
        }
        let container = NSHostingView(rootView: chart(screen.cpuHistory))
        container.frame.size = CGSize(width: 324, height: S.plotHeight)
        container.layoutSubtreeIfNeeded()
        let host = try #require(metalHost(in: container))
        await host.engine.waitUntilIdle()
        let passes = host.engine.layoutPassCount
        let scene = try #require(host.engine.latestScene)
        #expect(scene.primitives.filter { $0.kind == .sparklineSlot }.count == 1)
        #expect(scene.primitives.filter { $0.kind == .lineSegment }.count == 3)
        func pixels() throws -> Data {
            let image = try host.metalView.renderer.renderOffscreen(scene: scene)
            return try #require(image.dataProvider?.data) as Data
        }
        let cpu = try pixels()
        container.rootView = chart(screen.gpuHistory)
        container.layoutSubtreeIfNeeded()
        await host.engine.waitUntilIdle()
        #expect(metalHost(in: container) === host)
        #expect(host.engine.layoutPassCount == passes)
        #expect(try pixels() != cpu)
    }

    @MainActor @Test func livePanelStageSpinsFanByRPMAndShowsTemperatureHeatSeparately() async throws {
        let size = CGSize(width: 128, height: MacAnatomyLayout.stageHeight)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        func makeScene(rpm: Double, cpuTemp: Double, gpuTemp: Double, reduced: Bool = false) throws -> SwiftalMacSchematic {
            var screen = try PanelFixtures.screen(formFactor: .macMini)
            if var fan = screen.sample?.sensors?.fans.first {
                fan.rpm = rpm
                fan.minRPM = 1000
                fan.maxRPM = 4900
                screen.sample?.sensors?.fans = [fan]
            }
            screen.sample?.cpu.usagePercent = 100
            screen.sample?.sensors?.cpuTempCelsius = cpuTemp
            screen.sample?.sensors?.gpuTempCelsius = gpuTemp
            screen.sample?.thermalState = "nominal"
            let data = PanelData(screen)
            return SwiftalMacSchematic(
                layout: MacAnatomyLayout(.macMini),
                readings: CutawayReadings(data.screen, strain: data.strain, options: .init(reduceMotion: reduced)),
                selection: nil, options: .init(reduceMotion: reduced), phase: nil
            )
        }
        func stageView(_ scene: SwiftalMacSchematic) -> some View {
            SwiftalMacStageView(scene: scene, soundEnabled: false) { _ in }
                .frame(width: size.width, height: size.height)
                .environment(\.swiftalLiveHost, true)
        }
        func renderPixels(_ host: SwiftalHostView) throws -> Data {
            let latest = try #require(host.engine.latestScene)
            let image = try host.metalView.renderer.renderOffscreen(scene: latest)
            return try #require(image.dataProvider?.data) as Data
        }

        let spinningCool = try makeScene(rpm: 2400, cpuTemp: 42, gpuTemp: 40)
        let container = NSHostingView(rootView: stageView(spinningCool))
        window.contentView = container
        container.layoutSubtreeIfNeeded()
        let host = try #require(metalHost(in: container))
        await host.engine.waitUntilIdle()
        #expect(host.metalView.renderer.isAnimating)
        #expect(host.frameRatePolicy == .adaptive(maximum: Int(Motion.quietGutterFPS), lowPower: 0))
        let coolPixels = try renderPixels(host)

        // Hot temperature with 0 RPM stops the fan while changing thermal heat visuals.
        let stoppedHot = try makeScene(rpm: 0, cpuTemp: 92, gpuTemp: 86)
        container.rootView = stageView(stoppedHot)
        container.layoutSubtreeIfNeeded()
        await host.engine.waitUntilIdle()
        #expect(!host.metalView.renderer.isAnimating)
        #expect(host.frameRatePolicy == .onDemand)

        // Same RPM (0) at cool vs hot must render visibly different thermal heat pixels.
        let hotPixels = try renderPixels(host)
        let stoppedCool = try makeScene(rpm: 0, cpuTemp: 42, gpuTemp: 40)
        container.rootView = stageView(stoppedCool)
        container.layoutSubtreeIfNeeded()
        await host.engine.waitUntilIdle()
        let stoppedCoolPixels = try renderPixels(host)
        #expect(hotPixels != stoppedCoolPixels)
        #expect(hotPixels != coolPixels)

        container.rootView = stageView(try makeScene(rpm: 2400, cpuTemp: 42, gpuTemp: 40, reduced: true))
        container.layoutSubtreeIfNeeded()
        await host.engine.waitUntilIdle()
        #expect(!host.metalView.renderer.isAnimating)
    }

    @MainActor @Test func crtPanelStageAnimatesFanBladesContinuously() async throws {
        let size = CGSize(width: 128, height: MacAnatomyLayout.stageHeight)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        var screen = try PanelFixtures.screen(formFactor: .macMini)
        if var fan = screen.sample?.sensors?.fans.first {
            fan.rpm = 2400
            fan.minRPM = 1000
            fan.maxRPM = 4900
            screen.sample?.sensors?.fans = [fan]
        }
        let data = PanelData(screen)
        let scene = SwiftalMacSchematic(
            layout: MacAnatomyLayout(.macMini),
            readings: CutawayReadings(data.screen, strain: data.strain, options: .init()),
            selection: nil, options: .init(), phase: nil
        )
        let stage = CRTStageView(frame: .identity, screenEffect: .screen(glitch: 0, time: 0, options: .init())) {
            SwiftalMacStageView(scene: scene, soundEnabled: false) { _ in }
                .frame(width: size.width, height: size.height)
                .environment(\.swiftalLiveHost, false)
        }
        let container = NSHostingView(rootView: stage)
        container.frame = CGRect(origin: .zero, size: size)
        window.contentView = container
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        container.layoutSubtreeIfNeeded()

        func snapshot() throws -> Data {
            container.layoutSubtreeIfNeeded()
            let rep = try #require(container.bitmapImageRepForCachingDisplay(in: container.bounds))
            container.cacheDisplay(in: container.bounds, to: rep)
            let bytes = try #require(rep.bitmapData)
            return Data(bytes: bytes, count: rep.bytesPerRow * rep.pixelsHigh)
        }

        try await Task.sleep(for: .milliseconds(50))
        let first = try snapshot()
        try await Task.sleep(for: .milliseconds(160))
        let second = try snapshot()
        #expect(first != second, "CRT-composited main panel fan blades must advance across frames")
    }
}

extension MacAnatomyAndCRTHostTests {
    @Test func swiftalPanelSnapshotMatrix() throws {
        for locale in ["ko", "en"] {
            try L10n.withLocale(locale) {
                for factor in MacFormFactor.allCases {
                    let normal = try PanelFixtures.screen(formFactor: factor)
                    // Keep all three warnings without the critical pressure of the overdrive fixture.
                    var warning = try PanelFixtures.screen(warning: true)
                    warning.sample?.memory.pressure = "warning"
                    warning.sample?.disk?.availableBytes = 8 * 1024 * 1024 * 1024
                    #expect(PanelData(warning).strain.tier == .elevated)
                    for var screen in [normal, warning, try PanelFixtures.cyberpsychosisScreen()] {
                        screen.hardware = normal.hardware
                        if factor == .macBookAir { screen.sample?.sensors?.fans = [] }
                        let data = PanelData(screen)
                        for width: CGFloat in [320, 380] {
                            let state = SwiftalPanelState(data: data, size: CGSize(width: width, height: 760), pinnedPhase: 0.37)
                            let root = SwiftalMainPanelView(state: state, streams: .init(screen))
                            let viewport = Size2D(width: Float(width), height: 760)
                            try autoreleasepool {
                                let flat = try SwiftalSnapshot.render(root: root, viewport: viewport, scale: 1)
                                let crt = try SwiftalSnapshot.render(root: root, viewport: viewport, scale: 1,
                                                                    screenEffect: .cyberpunkCRT(highContrast: false))
                                #expect(flat.metrics.glyphCount > 0)
                                #expect(flat.image.dataProvider?.data as Data? != crt.image.dataProvider?.data as Data?)
                                let scene = flat.scene
                                let nodes = scene.accessibilityNodes
                                #expect(nodes.filter { $0.focusID?.hasPrefix("metric.") == true }.count == 6)
                                #expect(nodes.contains { $0.label == data.strain.accessibilityLabel })
                                #expect(nodes.contains { $0.identifier == "panel.warnings" } == !data.warnings.isEmpty)
                                #expect(nodes.contains { $0.identifier == "chart.cpu" && $0.frame.maxY <= scene.scrollViewport.maxY })
                                #expect(nodes.allSatisfy { $0.frame.x >= 0 && $0.frame.maxX <= viewport.width })
                                #expect(!scene.primitives.contains { $0.motion.isAnimated || ($0.effect?.speed ?? 0) != 0 })
                                let labels = scene.textRuns.map(\.text)
                                #expect(labels.contains("// SYSTEM  " + L10n.text("section.system")))
                                #expect(labels.contains(data.hardwareContext(.cpu)))
                                #expect(data.inspectorLines(.cpu).allSatisfy(labels.contains))
                                #expect(data.warnings.allSatisfy { labels.contains($0.text) })
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor @Test func swiftalPanelPackageSlotKeyboardAndAXActions() async throws {
        let context = try SwiftalMetalContext.shared()
        for factor in MacFormFactor.allCases {
            for width: CGFloat in [320, 380] {
                let screen = try PanelFixtures.screen(formFactor: factor)
                let state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: width, height: 600))
                let selected = Signal<[MetricID]>([])
                let quits = Signal(0)
                let actions = SwiftalPanelActions(onSelectMetric: { id in selected.update { $0.append(id) } },
                                                  onQuit: { quits.value += 1 })
                let root = SwiftalMainPanelView(state: state, actions: actions, streams: .init(screen))
                let host = try SwiftalHostView(root: root, context: context)
                host.frame.size = state.size
                host.allowsKeyboardFocus = true
                await host.engine.waitUntilIdle()
                let scene = try #require(host.engine.latestScene)
                let tap = try #require(host.metalView.onPointerTap)
                let children = try #require(host.metalView.accessibilityChildren() as? [NSAccessibilityElement])
                let layout = MacAnatomyLayout(factor)
                let columns = MacAnatomyLayout.columns(for: CGFloat(state.contentWidth))
                let left = S.panelInset + columns.gauge + MacAnatomyLayout.gaugeGap + columns.column
                let size = CGSize(width: width - S.panelInset - columns.column - left, height: MacAnatomyLayout.stageHeight)
                let top = CGFloat(scene.scrollViewport.y) + S.xs
                #expect(!tap(Point2D(x: Float(left + 1), y: Float(top + 1))))
                for id in MetricID.left + MetricID.right {
                    let key = "metric." + id.rawValue
                    let node = try #require(scene.accessibilityNodes.first { $0.identifier == key })
                    let child = try #require(children.first { $0.accessibilityIdentifier() == key })
                    #expect(child.accessibilityRole() == .button)
                    #expect(child.accessibilityLabel() == node.label)
                    #expect(node.label?.contains(state.data.label(id).name) == true)
                    #expect(node.isSelected == (id == .cpu))
                    #expect(host.engine.moveFocus())
                    #expect(host.focusedID == key)
                    #expect(host.engine.activateFocus())
                    #expect(child.accessibilityPerformPress())
                    #expect(tap(Point2D(x: node.frame.midX, y: node.frame.midY)))
                    #expect(selected.value == [id, id, id])
                    selected.value = []
                    for unit in try #require(layout.components[id]) {
                        let box = unit.applying(layout.transform(in: size))
                        #expect(tap(Point2D(x: Float(left + box.midX), y: Float(top + box.midY))))
                        #expect(selected.value == [id])
                        selected.value = []
                    }
                }
                let quit = try #require(children.first { $0.accessibilityIdentifier() == "quit" })
                #expect(quit.accessibilityPerformPress())
                #expect(quits.value == 1)
            }
        }
    }

    @MainActor @Test func swiftalPanelGPUAnimationScrollAndHistoryDoNotRelayout() async throws {
        let context = try SwiftalMetalContext.shared()
        for metric in [MetricID.cpu, .gpu] {
            var screen = try PanelFixtures.cyberpsychosisScreen()
            let state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: 320, height: 730), selectedMetric: metric)
            let streams = SwiftalPanelChartStreams(screen)
            let selected = Signal<MetricID?>(nil)
            let root = SwiftalMainPanelView(state: state, actions: .init(onSelectMetric: { selected.value = $0 }),
                                            streams: streams) {
                Swiftal.Text("PR 5").frame(width: state.contentWidth, height: 420)
            }
            let host = try SwiftalHostView(root: root, context: context)
            host.frame.size = state.size
            await host.engine.waitUntilIdle()
            let passes = host.engine.layoutPassCount
            let renderer = host.metalView.renderer
            let scene = try #require(host.engine.latestScene)
            #expect(renderer.context === context)
            #expect(host.subviews.count == 1 && host.subviews.first === host.metalView)
            #expect(scene.primitives.contains { $0.motion.isAnimated && $0.motion.pivot.x > 100 && $0.motion.pivot.y > 180 })
            let effects = Set(scene.primitives.compactMap { $0.effect?.kind })
            #expect(effects.isSuperset(of: [.grid, .shimmer, .stripes, .sparks, .scanline]))
            let slot = try #require(scene.primitives.first { $0.kind == .sparklineSlot })
            #expect(slot.streamID == (metric == .cpu ? streams.cpu.id : streams.gpu.id))
            #expect(slot.frame.maxY <= scene.scrollViewport.maxY)
            func pixels(_ time: Double, _ transition: CRTTransition? = nil, offset: Float = 0,
                        scroll: ScrollTransition? = nil) throws -> Data {
                let image = try renderer.renderOffscreen(scene: scene, transition: transition,
                                                         scrollTransition: scroll, scrollOffsetY: offset, animationClock: time)
                return try #require(image.dataProvider?.data) as Data
            }
            let initial = try pixels(0)
            #expect(try pixels(0.2) != initial)
            if metric == .cpu { screen.cpuHistory = screen.gpuHistory } else { screen.gpuHistory = screen.cpuHistory }
            streams.update(screen)
            let updated = try pixels(0)
            #expect(updated != initial)
            #expect(try pixels(0) == updated)
            for kind in [CRTTransitionKind.powerOn, .glitch, .powerOff] {
                let transition = CRTMath.transition(kind)
                host.playCRTTransition(transition)
                let mid = transition.timeline.startTime + Double(transition.timeline.duration) / 2
                #expect(try pixels(mid, transition) != pixels(mid))
                _ = try renderer.measureSubmittedFrame()
            }
            host.stopCRTTransition()
            let fixed = scene.accessibilityNodes.filter { $0.identifier == "panel.header" || $0.identifier == "quit" }
            #expect(fixed.count == 2 && fixed.allSatisfy { $0.scrollGroup == 0 })
            #expect(scene.textRuns.contains { $0.text == "PR 5" && $0.scrollGroup == 1 })
            #expect(host.scrollOverflow > 240)
            let scroll = ScrollTransition(from: 0, to: 140, timeline: GPUTimeline(startTime: 0, duration: 1))
            host.playScrollTransition(scroll)
            #expect(try pixels(0.5, scroll: scroll) == pixels(0.5, offset: 70))
            host.setScrollOffsetY(0)
            host.scrollBy(deltaY: 70)
            #expect(host.scrollOffsetY == 70)
            #expect(try pixels(0, offset: 70) != updated)
            let cpu = try #require(scene.accessibilityNodes.first { $0.identifier == "metric.cpu" })
            #expect(host.engine.handleTap(at: Point2D(x: cpu.frame.midX, y: cpu.frame.midY - 70)))
            #expect(selected.value == .cpu)
            host.setScrollOffsetY(10000)
            #expect(host.scrollOffsetY == host.scrollOverflow)
            #expect(!host.engine.handleTap(at: Point2D(x: cpu.frame.midX, y: cpu.frame.midY)))
            await host.engine.waitUntilIdle()
            #expect(host.engine.layoutPassCount == passes)
        }
    }
}

extension MacAnatomyAndCRTHostTests {
    @Test func swiftalHistoryReplacementPreservesCapacityAndHandlesMissingSamples() throws {
        var screen = try PanelFixtures.screen()
        let streams = SwiftalPanelChartStreams(screen)
        let capacity = AppModel.sparklineLength
        screen.cpuHistory = (0...capacity).map { CPUPoint(id: UInt64($0), value: Double($0)) }
        screen.gpuHistory = [CPUPoint(id: 0, value: .nan), CPUPoint(id: 1, value: 125)]
        streams.update(screen)
        let values = streams.cpu.snapshotNormalized().values
        #expect(values.count == capacity)
        #expect(values.first == 0.01)
        #expect(streams.gpu.snapshotNormalized().values == [0, 1])
        screen.cpuHistory = []
        streams.update(screen)
        #expect(streams.cpu.snapshotNormalized().values.isEmpty)
    }

    @Test func swiftalInspectorsFollowSelectionAndUnavailableTelemetry() throws {
        var screen = try PanelFixtures.screen(formFactor: .macStudio)
        screen.sample?.unavailable = ["gpu", "disk"]
        let data = PanelData(screen)
        let streams = SwiftalPanelChartStreams(screen)
        var state = SwiftalPanelState(data: data, size: CGSize(width: 320, height: 700))
        func scene() -> RenderScene {
            let root = SwiftalMainPanelView(state: state, streams: streams)
            return SwiftalEngine(root: root, viewport: Size2D(width: 320, height: 700)).buildSceneSync()
        }
        for id in MetricID.allCases {
            state.selectedMetric = id
            let current = scene()
            let inspector = try #require(current.accessibilityNodes.first { $0.identifier == "metric.inspector" })
            let label = try #require(inspector.label)
            let metric = try #require(data.display(id))
            #expect(label.contains(metric.reading))
            #expect(current.textRuns.allSatisfy { $0.frame.x >= 0 && $0.frame.maxX <= 320 })
            #expect(data.inspectorLines(id).allSatisfy { label.contains($0) })
            let context = data.hardwareContext(id)
            if !context.isEmpty { #expect(label.contains(context)) }
            let selected = try #require(current.accessibilityNodes.first { $0.isSelected && $0.role == .button })
            #expect(selected.identifier == "metric." + id.rawValue)
            #expect(selected.label?.contains(L10n.text("metric.selected")) == true)
            if !metric.available {
                #expect(selected.label?.contains(L10n.text("metric.unavailable")) == true)
            }
            #expect(current.primitives.contains { $0.kind == .sparklineSlot } == (id == .cpu || id == .gpu))
        }
        screen.sample = nil
        state.data = PanelData(screen)
        let loading = scene()
        #expect(loading.textRuns.contains { $0.text == L10n.text("metric.loading") })
        #expect(!loading.accessibilityNodes.contains { $0.identifier?.hasPrefix("metric.") == true })
    }
}
