import class Swiftal.SwiftalHostView
import struct Swiftal.Point2D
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
