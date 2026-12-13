import AppKit
import Combine
import StatsCore
import Testing
@testable import AIStatsMenu

struct MenuBarPresentationTests {
    @Test func preferencesRoundTrip() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(MenuBarOptions.load(from: defaults).summaryText == "스택 · CPU GPU MEM")
        defaults.set(Data("broken".utf8), forKey: MenuBarOptions.defaultsKey)
        #expect(MenuBarOptions.load(from: defaults) == MenuBarOptions())
        let options = MenuBarOptions(style: .bars, metrics: [.network, .memory, .memory, .cpu])
        let expected = MenuBarOptions(style: .bars, metrics: [.cpu, .memory, .network])
        defaults.set(try JSONEncoder().encode(options), forKey: MenuBarOptions.defaultsKey)
        #expect(MenuBarOptions.load(from: defaults) == expected)
        options.save(to: defaults)
        #expect(MenuBarOptions.load(from: defaults) == expected)
        for style in MenuBarStyle.allCases {
            let empty = MenuBarOptions(style: style, metrics: []).normalized()
            if style == .icon {
                #expect(empty.metrics.isEmpty)
                #expect(empty.summaryText == "아이콘")
                #expect(!empty.canToggle(.cpu))
            } else {
                #expect(empty.metrics == [.cpu])
                #expect(!empty.canToggle(.cpu))
                #expect(empty.toggling(.cpu) == empty)
                #expect(empty.toggling(.network).toggling(.cpu).metrics == [.network])
            }
        }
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
        MenuBarOptions(style: .icon).save(to: defaults)
        let model = AppModel(directory: directory, processGate: gate, defaults: defaults)
        #expect(model.menuBarOptions.style == .icon)
        _ = gate.setExposed("test", true)
        var published: [MenuBarOptions] = []
        var updates = 0
        let screen = model.screenUpdates.sink { published.append($0.menuBarOptions) }
        let status = model.statusUpdates.sink { updates += 1 }
        defer { screen.cancel(); status.cancel() }
        let expected = MenuBarOptions(style: .bars, metrics: [.cpu])
        model.setMenuBarOptions(.init(style: .bars, metrics: []))
        model.setMenuBarOptions(expected)
        #expect(model.menuBarOptions == expected)
        #expect(MenuBarOptions.load(from: defaults) == expected)
        #expect(published == [expected])
        #expect(updates == 1)
    }

    @MainActor @Test func alwaysVisible() throws {
        var sample = try #require(PanelFixtures.screen().sample)
        sample.gpu = nil
        sample.unavailable = ["cpu", "memory", "network"]
        for style in MenuBarStyle.allCases {
            for metrics: [MenuBarMetric] in [[], [.gpu], MenuBarMetric.allCases] {
                let options = MenuBarOptions(style: style, metrics: metrics)
                for input in [nil, sample] {
                    let status = StatusPresentation(sample: input, options: options)
                    #expect(!status.title.isEmpty || status.image != nil)
                    #expect(status.renderSpec.items.allSatisfy { !$0.available && $0.valueText == "—" })
                    if input == nil { #expect(status.tooltip == "AIStats") }
                    if status.title.isEmpty { _ = try pixels(status) }
                }
            }
        }
        let legacy = StatusPresentation(title: "", tooltip: "", glyphs: .init(activity: false, warning: false))
        #expect(legacy.image?.size == NSSize(width: 16, height: 16))
    }

    @Test func holdsOnlyReadings() throws {
        let sample = try #require(PanelFixtures.screen().sample)
        var high = sample
        high.cpu.usagePercent = 98
        for style in MenuBarStyle.allCases {
            let options = MenuBarOptions(style: style)
            let initial = StatusPresentation(sample: nil, options: options)
            let first = StatusPresentation(sample: sample, options: options)
            #expect(first.holdingTitle(of: initial, writtenAt: 0, now: 0.1) == first)
            let next = StatusPresentation(sample: high, options: options)
            let held = next.holdingTitle(of: first, writtenAt: 10, now: 12)
            #expect(held.title == first.title)
            #expect(held.renderSpec == first.renderSpec)
            #expect(held.readingSignature == first.readingSignature)
            #expect(held.tooltip.contains("CPU 98%"))
            #expect(next.holdingTitle(of: first, writtenAt: 10, now: 14) == next)
            let active = StatusPresentation(sample: high, options: options, glyphs: .init(activity: true, warning: true))
            let live = active.holdingTitle(of: first, writtenAt: 10, now: 12)
            #expect(live.glyphs == active.glyphs)
            #expect(live.imageKey != first.imageKey)
            #expect(live.readingSignature == first.readingSignature)
            for change in [
                StatusPresentation(sample: high, options: options, increaseContrast: true),
                StatusPresentation(sample: high, options: options.toggling(.network)),
                StatusPresentation(sample: high, options: .init(style: style == .bars ? .text : .bars))
            ] {
                #expect(change.holdingTitle(of: first, writtenAt: 10, now: 12) == change)
            }
        }
    }

    @Test func semanticReadings() throws {
        var sample = try #require(PanelFixtures.screen().sample)
        for style in [MenuBarStyle.icon, .bars] {
            let status = StatusPresentation(sample: sample, options: .init(style: style),
                                            glyphs: .init(activity: true, warning: true), agentCount: 2)
            #expect(status.accessibilityLabel == "AIStats · CPU 23% · GPU 46% · MEM 61% · 에이전트가 조회 중 · 시스템 경고")
            #expect(status.tooltip == "AIStats · CPU 23% · GPU 46% · MEM 61% · 에이전트 2개 연결됨")
        }
        let network = StatusPresentation(sample: sample, options: .init(style: .text, metrics: [.network]))
        #expect(network.title == "↓1.2M ↑84K")
        #expect(network.renderSpec.items.first?.segments == 4)
        #expect(network.renderSpec.items.first?.secondarySegments == 2)
        sample.network.receivedBytesPerSecond = 0
        sample.network.sentBytesPerSecond = 240000
        sample.cpu.usagePercent = 110
        sample.gpu = nil
        let text = StatusPresentation(sample: sample, options: .init(style: .text, metrics: MenuBarMetric.allCases))
        #expect(text.title == "CPU 100% · GPU — · MEM 61% · ↓0B ↑240K")
        #expect(text.accessibilityLabel.contains("GPU 측정 불가"))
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
        // KeyToggle dims disabled labels to half opacity on the panel ground.
        #expect((luminance(.text, opacity: 0.5) + 0.05) / (luminance(.ground) + 0.05) >= 4.5)
    }

    @MainActor @Test func retinaArtwork() throws {
        var sample = try #require(PanelFixtures.screen().sample)
        sample.cpu.usagePercent = 9
        var high = sample
        high.cpu.usagePercent = 100
        var images = Set<Data>()
        for style in [MenuBarStyle.icon, .bars, .stacked] {
            let options = MenuBarOptions(style: style, metrics: MenuBarMetric.allCases)
            let low = StatusPresentation(sample: sample, options: options)
            let full = StatusPresentation(sample: high, options: options)
            let bitmap = try pixels(low)
            images.insert(bitmap)
            #expect(low.image?.size == full.image?.size)
            let other = try pixels(full)
            #expect((bitmap == other) == (style == .icon))
            if style != .icon {
                let contrast = StatusPresentation(sample: sample, options: options, increaseContrast: true)
                let darker = try pixels(contrast)
                #expect(darker != bitmap)
            }
        }
        #expect(images.count == 3)
        let options = MenuBarOptions(style: .bars)
        let before = StatusPresentation(sample: sample, options: options)
        sample.cpu.usagePercent = 10
        #expect(before.imageKey == StatusPresentation(sample: sample, options: options).imageKey)
    }

    @MainActor private func pixels(_ status: StatusPresentation) throws -> Data {
        let image = try #require(status.image)
        #expect(image.isTemplate && image.size.height <= 18)
        let width = Int(image.size.width * 2), height = Int(image.size.height * 2)
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: width * 4, bitsPerPixel: 32))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: 2, y: 2)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        let bytes = try #require(bitmap.bitmapData)
        let alpha = Data(stride(from: 3, to: width * height * 4, by: 4).map { bytes[$0] })
        #expect(alpha.contains(0))
        #expect(alpha.contains { $0 > 200 })
        return alpha
    }
}
