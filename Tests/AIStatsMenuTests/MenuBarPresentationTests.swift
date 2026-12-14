import AppKit
import Combine
import StatsCore
import Testing
@testable import AIStatsMenu

struct MenuBarPresentationTests {
    @Test(KoreanUI()) func preferencesRoundTripAndLegacyDecoding() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(MenuBarMetric.allCases == [.cpu, .gpu, .memory, .disk, .network])
        #expect(MenuBarOptions.load(from: defaults).summaryText == "CPU GPU MEM")

        // Corrupt JSON falls back cleanly.
        defaults.set(Data("broken".utf8), forKey: MenuBarOptions.defaultsKey)
        #expect(MenuBarOptions.load(from: defaults) == MenuBarOptions())

        // Legacy payload containing old `style` key decodes metrics cleanly.
        let legacyJSON = #"{"style":"bars","metrics":["network","disk","memory","memory","cpu"]}"#
        defaults.set(Data(legacyJSON.utf8), forKey: MenuBarOptions.defaultsKey)
        let expected = MenuBarOptions(metrics: [.cpu, .memory, .disk, .network])
        #expect(MenuBarOptions.load(from: defaults) == expected)

        // Round-trip save/load preserves canonical order.
        let unsorted = MenuBarOptions(metrics: [.network, .disk, .cpu])
        unsorted.save(to: defaults)
        #expect(MenuBarOptions.load(from: defaults) == MenuBarOptions(metrics: [.cpu, .disk, .network]))

        // Turning all 5 metrics off is allowed and switches summary to live chip icon mode.
        let empty = MenuBarOptions(metrics: []).normalized()
        #expect(empty.metrics.isEmpty)
        #expect(empty.summaryText == "칩 아이콘")
        #expect(empty.canToggle(.cpu))
        #expect(empty.toggling(.disk).metrics == [.disk])
        #expect(empty.toggling(.disk).toggling(.disk).metrics.isEmpty)
    }

    @MainActor @Test func modelPublishesAndPersistsImmediately() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let gate = ProcessGeneration()
        MenuBarOptions(metrics: []).save(to: defaults)
        let model = AppModel(directory: directory, processGate: gate, defaults: defaults)
        #expect(model.menuBarOptions.metrics.isEmpty)
        _ = gate.setExposed("test", true)

        var published: [MenuBarOptions] = []
        var updates = 0
        let screen = model.screenUpdates.sink { published.append($0.menuBarOptions) }
        let status = model.statusUpdates.sink { updates += 1 }
        defer { screen.cancel(); status.cancel() }

        let expected = MenuBarOptions(metrics: [.cpu, .disk])
        model.setMenuBarOptions(MenuBarOptions(metrics: [.disk, .cpu]))
        model.setMenuBarOptions(expected) // duplicate should not re-publish
        #expect(model.menuBarOptions == expected)
        #expect(MenuBarOptions.load(from: defaults) == expected)
        #expect(published == [expected])
        #expect(updates == 1)
    }

    @MainActor @Test func alwaysVisibleAcrossAllMetricSelections() throws {
        var sample = try #require(PanelFixtures.screen().sample)
        sample.gpu = nil
        sample.unavailable = ["cpu", "memory", "disk", "network"]

        for metrics: [MenuBarMetric] in [[], [.gpu], [.disk], MenuBarMetric.allCases] {
            let options = MenuBarOptions(metrics: metrics)
            for input in [nil, sample] {
                let status = StatusPresentation(sample: input, options: options)
                #expect(status.title.isEmpty)
                let image = try #require(status.image)
                #expect(image.size.height == 16)
                #expect(image.size.width >= 16)
                if input == nil { #expect(status.tooltip == "AIStats") }
                _ = try rgbaPixels(status)
            }
        }
        let legacy = StatusPresentation(title: "", tooltip: "", glyphs: .init(activity: false, warning: false))
        #expect(legacy.image?.size == NSSize(width: 16, height: 16))
    }

    @Test func holdsRoutineReadingsButSurfacesAlertsImmediately() throws {
        let sample = try #require(PanelFixtures.screen().sample)
        var calmBump = sample
        calmBump.cpu.usagePercent = 52 // still nominal, no fault change

        let options = MenuBarOptions(metrics: [.cpu, .memory, .disk])
        let initial = StatusPresentation(sample: nil, options: options)
        let first = StatusPresentation(sample: sample, options: options)
        #expect(first.holdingTitle(of: initial, writtenAt: 0, now: 0.1) == first)

        let next = StatusPresentation(sample: calmBump, options: options)
        let held = next.holdingTitle(of: first, writtenAt: 10, now: 12)
        #expect(held.renderSpec == first.renderSpec)
        #expect(held.readingSignature == first.readingSignature)
        #expect(held.tooltip.contains("CPU 52%"))
        #expect(next.holdingTitle(of: first, writtenAt: 10, now: 14) == next)

        // Sudden critical MEM pressure bypasses throttling immediately.
        var criticalMem = sample
        criticalMem.memory.pressure = "critical"
        let alert = StatusPresentation(sample: criticalMem, options: options)
        #expect(alert.holdingTitle(of: first, writtenAt: 10, now: 11) == alert)

        // Agent activity, contrast, appearance, and option changes update immediately.
        for change in [
            StatusPresentation(sample: calmBump, options: options, glyphs: .init(activity: true, warning: false)),
            StatusPresentation(sample: calmBump, options: options, increaseContrast: true),
            StatusPresentation(sample: calmBump, options: options, isDarkAppearance: false),
            StatusPresentation(sample: calmBump, options: options.toggling(.network))
        ] {
            let applied = change.holdingTitle(of: first, writtenAt: 10, now: 12)
            #expect(applied.imageKey != first.imageKey)
        }
    }

    @Test(KoreanUI()) func semanticReadingsAndHiddenAlertSurfacing() throws {
        var sample = try #require(PanelFixtures.screen().sample)
        let status = StatusPresentation(
            sample: sample,
            options: MenuBarOptions(metrics: [.cpu, .gpu, .memory, .disk]),
            glyphs: .init(activity: true, warning: false),
            agentCount: 2
        )
        #expect(status.accessibilityLabel.contains("CPU 23%"))
        #expect(status.accessibilityLabel.contains("GPU 46%"))
        #expect(status.accessibilityLabel.contains("MEM 61%"))
        #expect(status.accessibilityLabel.contains("DISK 여유 104 GB"))
        #expect(status.accessibilityLabel.contains("에이전트가 조회 중"))
        #expect(status.tooltip.contains("에이전트 2개 연결됨"))

        // Hidden low disk (<10 GiB) auto-surfaces when user shows CPU+MEM only.
        let warningSample = try #require(PanelFixtures.screen(warning: true).sample)
        let partial = StatusPresentation(sample: warningSample, options: MenuBarOptions(metrics: [.cpu, .memory]))
        #expect(partial.renderSpec.hiddenAlerts.map(\.metric) == [.disk])
        #expect(partial.accessibilityLabel.contains("DISK 여유"))

        // In 0-metric live chip mode, hiddenAlerts stays empty and chip icon stays 16pt wide.
        let chipOnly = StatusPresentation(sample: warningSample, options: MenuBarOptions(metrics: []))
        #expect(chipOnly.renderSpec.hiddenAlerts.isEmpty)
        #expect(chipOnly.image?.size == NSSize(width: 16, height: 16))

        // Network segments and unavailable GPU formatting.
        sample.network.receivedBytesPerSecond = 1_200_000
        sample.network.sentBytesPerSecond = 84_000
        sample.gpu = nil
        let netAndMissing = StatusPresentation(sample: sample, options: MenuBarOptions(metrics: [.gpu, .network]))
        #expect(netAndMissing.renderSpec.items[1].segments == 4)
        #expect(netAndMissing.renderSpec.items[1].secondarySegments == 2)
        #expect(netAndMissing.accessibilityLabel.contains("GPU 측정 불가"))
    }

    @Test func footerTextContrast() {
        func luminance(_ ink: Ink, opacity: Double = 1) -> Double {
            func channel(_ value: Double, over background: Double) -> Double {
                let c = value * opacity + background * (1 - opacity)
                return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            let rgb = ink.rgb, base = Ink.ground.rgb
            return 0.2126 * channel(rgb.red, over: base.red)
                + 0.7152 * channel(rgb.green, over: base.green)
                + 0.0722 * channel(rgb.blue, over: base.blue)
        }
        for (foreground, background) in [(Ink.text, Ink.track), (.cyan, .ground), (.muted, .surface)] {
            #expect((luminance(foreground) + 0.05) / (luminance(background) + 0.05) >= 4.5)
        }
        #expect((luminance(.text, opacity: 0.5) + 0.05) / (luminance(.ground) + 0.05) >= 4.5)
    }

    @MainActor @Test func pixelBitmapTemplateNormalAndColorEmissionOnFaults() throws {
        let normalSample = try #require(PanelFixtures.screen().sample)
        let warningSample = try #require(PanelFixtures.screen(warning: true).sample)
        let options = MenuBarOptions(metrics: MenuBarMetric.allCases)

        // Normal state is pure monochrome template (`isTemplate == true`).
        let normal = StatusPresentation(sample: normalSample, options: options)
        let normalImg = try #require(normal.image)
        #expect(normalImg.isTemplate)
        #expect(normalImg.size.height == 16)
        let normalPixels = try rgbaPixels(normal)

        // Increase Contrast alters template pixel alpha weights.
        let highContrast = StatusPresentation(sample: normalSample, options: options, increaseContrast: true)
        #expect(try rgbaPixels(highContrast) != normalPixels)

        // Agent activity enables selective color emission (`isTemplate == false`) with cyan pixels.
        let active = StatusPresentation(sample: normalSample, options: options, glyphs: .init(activity: true, warning: false))
        #expect(try #require(active.image).isTemplate == false)
        let activeRGBA = try rgbaPixels(active)
        #expect(hasCyanPixel(activeRGBA))

        // Critical memory pressure + low disk triggers red overdrive + inverted fault badges (`isTemplate == false`).
        let criticalDark = StatusPresentation(sample: warningSample, options: options, isDarkAppearance: true)
        let criticalLight = StatusPresentation(sample: warningSample, options: options, isDarkAppearance: false)
        #expect(try #require(criticalDark.image).isTemplate == false)
        #expect(try #require(criticalLight.image).isTemplate == false)
        let darkRGBA = try rgbaPixels(criticalDark)
        let lightRGBA = try rgbaPixels(criticalLight)
        #expect(hasRedPixel(darkRGBA))
        #expect(hasRedPixel(lightRGBA))
        #expect(darkRGBA != lightRGBA)

        // Live chip icon (0 metrics) changes pixels with load and emits red/spark pixels on critical.
        let chipNormal = StatusPresentation(sample: normalSample, options: MenuBarOptions(metrics: []))
        let chipCritical = StatusPresentation(sample: warningSample, options: MenuBarOptions(metrics: []))
        #expect(try #require(chipNormal.image).isTemplate)
        #expect(try #require(chipCritical.image).isTemplate == false)
        #expect(hasRedPixel(try rgbaPixels(chipCritical)))
        #expect(try rgbaPixels(chipNormal) != rgbaPixels(chipCritical))
    }

    @MainActor private func rgbaPixels(_ status: StatusPresentation) throws -> Data {
        let image = try #require(status.image)
        #expect(image.size.height == 16)
        let width = Int(image.size.width * 2), height = Int(image.size.height * 2)
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: width * 4, bitsPerPixel: 32
        ))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .none
        context.cgContext.scaleBy(x: 2, y: 2)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        let bytes = try #require(bitmap.bitmapData)
        let data = Data(bytes: bytes, count: width * height * 4)
        var transparentCount = 0
        var opaqueCount = 0
        for i in stride(from: 3, to: data.count, by: 4) {
            if data[i] == 0 { transparentCount += 1 }
            if data[i] > 200 { opaqueCount += 1 }
        }
        #expect(transparentCount > 0)
        #expect(opaqueCount > 0)
        return data
    }

    private func hasRedPixel(_ rgba: Data) -> Bool {
        for i in stride(from: 0, to: rgba.count, by: 4) {
            if rgba[i + 3] > 200 && rgba[i] > 180 && rgba[i + 1] < 90 && rgba[i + 2] < 110 {
                return true
            }
        }
        return false
    }

    private func hasCyanPixel(_ rgba: Data) -> Bool {
        for i in stride(from: 0, to: rgba.count, by: 4) {
            if rgba[i + 3] > 200 && rgba[i] < 100 && rgba[i + 1] > 100 && rgba[i + 2] > 120 {
                return true
            }
        }
        return false
    }
}
