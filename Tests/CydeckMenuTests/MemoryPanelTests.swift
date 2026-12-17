import AppKit
@_spi(Fixtures) import CydeckCore
import Swiftal
import Testing
@testable import CydeckMenu

@MainActor @Suite(.serialized) struct MemoryPanelTests {
    private func fixture() throws -> ScreenSnapshot {
        var screen = try PanelFixtures.screen()
        screen.sample?.memory.pressure = "warning"
        let now = try #require(screen.sample?.timestamp)
        func row(_ pid: Int32, _ parent: Int32, _ name: String, _ mib: UInt64?) -> ProcessTree.FixtureProcess {
            .init(pid: pid, ppid: parent, name: name, started: now.addingTimeInterval(Double(pid) - 900),
                  cpuPercent: 1, memoryBytes: mib.map { $0 * 1_048_576 })
        }
        screen.tree = ProcessTree(fixture: [
            row(20, 1, "Terminal", 16), row(21, 20, "swift-frontend", 3904),
            row(22, 20, "SourceKitService", 768), row(23, 1, "Xcode", 768),
            row(24, 1, "unknown", nil)
        ], sessions: [], at: now)
        return screen
    }

    @Test func ranksIndividualMemoryAndRejectsMissingStatus() throws {
        var screen = try fixture()
        #expect(screen.memoryLeaders.map(\.pid) == [21, 22, 23])
        #expect(screen.liveMemoryPressure == .warning && screen.canRequestMemoryReliefNotification)
        screen.sample?.unavailable = ["memoryPressure"]
        #expect(screen.liveMemoryPressure == nil && !screen.canRequestMemoryReliefNotification)
        screen.sample?.unavailable = nil
        screen.sample?.memory.pressure = "unknown"
        #expect(screen.liveMemoryPressure == nil && !screen.canRequestMemoryReliefNotification)
        screen.tree = nil
        #expect(screen.memoryLeaders.isEmpty)
        screen.sample?.unavailable = ["memory", "swap"]
        #expect(screen.memoryReadout == nil)
        screen.sample?.unavailable = ["memory"]
        let swap = try #require(screen.sample?.memory.swapUsedBytes)
        #expect(screen.memoryReadout == L10n.text("memory.swap", Format.bytes(swap)))
    }

    @Test func waitPrefixRequiresAUserCommand() throws {
        #expect(MemoryWait.prefix(executable: nil) == "cydeck wait memory_pressure_normal --timeout 55 && ")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Cydeck's test \(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("cydeck"),
                                                    withDestinationURL: URL(fileURLWithPath: "/usr/bin/true"))
        let command = MemoryWait.prefix(executable: dir.appendingPathComponent("CydeckMenu"))
        #expect(command.contains("Cydeck'\\''s test"))
        #expect(command.hasSuffix("/cydeck' wait memory_pressure_normal --timeout 55 && "))
        #expect(!command.contains("\n"))
    }

    @Test(arguments: [CGFloat(320), 380], [L10n.Language.en, .ko])
    func memoryDetailsFit(width: CGFloat, language: L10n.Language) throws {
        var screen = try fixture()
        screen.panelAppearance = .his
        for relief in [MemoryReliefState.idle, .armed, .denied, .failed, .requesting, .delivering, .notified] {
            screen.memoryRelief = relief
            screen.sample?.memory.pressure = relief == .idle ? "normal" : "warning"
            let size = CGSize(width: width, height: 760)
            let state = SwiftalPanelState(data: PanelData(screen), size: size,
                                          memoryPanel: .details, canGoBack: true, pinnedPhase: 0, language: language)
            let root = SwiftalMainPanelView(state: state, streams: SwiftalPanelChartStreams(screen))
            let viewport = Size2D(width: Float(width), height: 760)
            let scene = SwiftalEngine(root: root, viewport: viewport).buildSceneSync()
            #expect(scene.scrollOverflow == 0)
            let ids = scene.accessibilityNodes.compactMap(\.identifier)
            #expect(ids.filter { $0.hasPrefix("history.memory.task.") }.count == 3)
            #expect(ids.contains("history.memory.orphans") && ids.contains("history.memory.copy"))
            #expect(!ids.contains("history.plot") && !ids.contains("history.summary"))
            let notify = try #require(scene.accessibilityNodes.first { $0.identifier == "history.memory.notify" })
            #expect(notify.isEnabled == (relief != .idle))
            for run in scene.textRuns where run.frame.y > 350 && run.frame.y < 705 {
                let w = CoreTextMeasurer.shared.measure(run.text, font: run.font).width
                #expect(w <= run.frame.width + 0.5, "\(run.text) \(w) in \(run.frame.width)")
                #expect(run.frame.x >= 0 && run.frame.maxX <= Float(width))
            }
            if relief == .armed, let directory = ProcessInfo.processInfo.environment["CYDECK_HISTORY_SNAPSHOTS"] {
                let result = try SwiftalSnapshot.render(root: root, viewport: viewport, scale: 2, clearColor: Ink.ground.rgba)
                let png = try #require(NSBitmapImageRep(cgImage: result.image).representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(language.rawValue)-\(Int(width))-memory.png"))
            }
        }
    }
}
