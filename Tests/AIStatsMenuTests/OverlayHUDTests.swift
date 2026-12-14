import AppKit
import Combine
import StatsCore
import SwiftUI
import Testing
@testable import AIStatsMenu

struct OverlayHUDTests {
    @Test func preferencesDefaultToDisabledAndRoundTrip() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = OverlayHUDOptions.load(from: defaults)
        #expect(!initial.isEnabled)
        #expect(initial.style == .xray)
        let legacy = #"{"isEnabled":true,"corner":"topLeft","offsetX":31.5,"offsetY":82,"displayID":42}"#
        defaults.set(Data(legacy.utf8), forKey: OverlayHUDOptions.defaultsKey)
        let restored = OverlayHUDOptions.load(from: defaults)
        #expect(restored == OverlayHUDOptions(isEnabled: true, corner: .topLeft, offsetX: 31.5, offsetY: 82, displayID: 42))
        #expect(initial.corner == .bottomRight)
        #expect(initial.offsetX == 0 && initial.offsetY == 0)
        #expect(initial.displayID == nil)

        var saved = restored
        saved.style = .strip
        #expect(saved.pinned(to: .bottomLeft).style == .strip)
        saved.save(to: defaults)
        #expect(OverlayHUDOptions.load(from: defaults) == saved)
        defaults.set(Data("broken".utf8), forKey: OverlayHUDOptions.defaultsKey)
        #expect(OverlayHUDOptions.load(from: defaults) == initial)
    }

    private let display = CGRect(x: -1280, y: 120, width: 1280, height: 824)
    private let size = CGSize(width: 250, height: 48)

    @Test func offsetsPointInwardOnEveryCornerOfASecondaryDisplay() {
        let inset = display.insetBy(dx: 14, dy: 14)
        let left = inset.minX + 21, right = inset.maxX - 21 - size.width
        let bottom = inset.minY + 17, top = inset.maxY - 17 - size.height
        let cases: [(OverlayCorner, CGFloat, CGFloat)] = [
            (.bottomRight, right, bottom), (.topRight, right, top),
            (.bottomLeft, left, bottom), (.topLeft, left, top)
        ]
        for (corner, x, y) in cases {
            let frame = OverlayPlacement.frame(size: size, corner: corner, offset: CGPoint(x: 21, y: 17),
                                               visibleFrame: display)
            #expect(frame == CGRect(origin: CGPoint(x: x, y: y), size: size))
        }
    }

    @Test func resizingPreservesRightAnchorAndClampsAfterDisplayShrink() {
        let offset = CGPoint(x: 123, y: 234)
        let initial = OverlayPlacement.frame(size: size, corner: .topRight, offset: offset, visibleFrame: display)
        let larger = CGSize(width: 390, height: 48)
        let grown = OverlayPlacement.frame(size: larger, corner: .topRight, offset: offset, visibleFrame: display)
        #expect(grown.maxX == initial.maxX && grown.maxY == initial.maxY)
        #expect(grown.size == larger)

        let small = CGRect(x: 0, y: 24, width: 460, height: 240)
        let inset = small.insetBy(dx: 14, dy: 14)
        let oversized = CGSize(width: 540, height: 48)
        let fitted = OverlayPlacement.frame(size: oversized, corner: .bottomRight, offset: offset, visibleFrame: small)
        #expect(inset.contains(fitted))
        #expect(fitted.width == inset.width)
        for corner in OverlayCorner.allCases {
            for delta in [offset, CGPoint(x: -100, y: -50), CGPoint(x: 5_000, y: 3_000)] {
                let frame = OverlayPlacement.frame(size: larger, corner: corner, offset: delta, visibleFrame: small)
                #expect(inset.contains(frame))
                #expect(frame.size == larger)
            }
        }
    }

    @Test func magneticSnapTreatsAxesIndependentlyAndPreservesFreePlacement() {
        let inset = display.insetBy(dx: 14, dy: 14)
        for (dx, dy) in [(16, 8), (15, 17), (96, 111)] {
            let drag = CGRect(x: inset.maxX - size.width - CGFloat(dx), y: inset.minY + CGFloat(dy),
                              width: size.width, height: size.height)
            let snap = OverlayPlacement.snapped(frame: drag, visibleFrame: display)
            #expect(snap.corner == .bottomRight)
            let restored = OverlayPlacement.frame(size: size, corner: snap.corner, offset: snap.offset,
                                                  visibleFrame: display)
            #expect(restored.maxX == (dx <= 16 ? inset.maxX : drag.maxX))
            #expect(restored.minY == (dy <= 16 ? inset.minY : drag.minY))
        }
        let outside = CGRect(x: display.minX - 5, y: display.maxY - 40, width: size.width, height: size.height)
        let snap = OverlayPlacement.snapped(frame: outside, visibleFrame: display)
        #expect(snap.corner == .topLeft)
        #expect(snap.offset == .zero)
    }

    private func project(_ screen: ScreenSnapshot, active: Bool = false, reduced: Bool = false) -> OverlayPresentation {
        OverlayPresentation(screen: screen, agentActiveRecently: active, options: DisplayOptions(reduceMotion: reduced))
    }

    @Test func chipModeFallsBackToThreeMetricsAndStillSurfacesHiddenFaults() throws {
        var screen = try PanelFixtures.screen()
        screen.menuBarOptions = MenuBarOptions(metrics: [])
        let calm = project(screen)
        #expect(calm.cells.map(\.metric) == [.cpu, .gpu, .memory])
        #expect(calm.worstFault == .none)
        #expect(calm.sparkPhase == nil)

        screen.sample?.disk?.availableBytes = 1
        let lowDisk = project(screen)
        #expect(lowDisk.cells.map(\.metric) == [.cpu, .gpu, .memory, .disk])
        #expect(lowDisk.worstFault == .critical)
        #expect(lowDisk.estimatedSize(unlocked: false).width > calm.estimatedSize(unlocked: false).width)
    }

    @Test func selectedReadingsPrecedeHiddenThermalPressureAndDiskAlerts() throws {
        var screen = try PanelFixtures.screen(warning: true)
        screen.menuBarOptions = MenuBarOptions(metrics: [.network])
        let hud = project(screen)
        let status = StatusPresentation(sample: screen.sample, options: screen.menuBarOptions).renderSpec
        #expect(hud.cells == status.items + status.hiddenAlerts)
        #expect(hud.cells.map(\.metric) == [.network, .cpu, .memory, .disk])
        #expect(hud.cells.map(\.fault) == [.none, .warning, .critical, .critical])
        #expect(hud.worstFault == .critical)
    }

    @Test func hiddenNetworkFaultShowsTheBusierDirectionWithinOneHeatBand() throws {
        var screen = try PanelFixtures.screen()
        screen.sample?.network.sentBytesPerSecond = 600_000_000
        screen.sample?.network.receivedBytesPerSecond = 100_000_000
        let hud = project(screen)
        #expect(hud.cells.last?.metric == .network)
        #expect(hud.worstFault == .warning)
        #expect(hud.showUpload)
    }

    @Test func badgeCollapsesOnlyAfterLastAgentAndRecentActivityDisappear() throws {
        var screen = try PanelFixtures.screen()
        let idle = project(screen)
        #expect(idle.agentCount == screen.agents.count)
        #expect(idle.showsAgentBadge && !idle.agentActive)
        screen.agents.removeAll()
        let recent = project(screen, active: true)
        #expect(recent.showsAgentBadge && recent.agentActive)
        let quiet = project(screen)
        #expect(!quiet.showsAgentBadge)
        let compact = quiet.estimatedSize(unlocked: false)
        #expect(compact.height == 88)
        #expect(compact.width < recent.estimatedSize(unlocked: false).width)
        #expect(compact.width < quiet.estimatedSize(unlocked: true).width)
    }

    @Test func cutawayShowsMeasuredSensorsAndStripKeepsItsSize() throws {
        var screen = try PanelFixtures.screen()
        screen.sample?.battery = nil
        let hud = project(screen)
        #expect(hud.style == .xray && hud.formFactor == .macMini)
        #expect(hud.estimatedSize(unlocked: false).height == 88)
        #expect(hud.fanRPM == 1545 && hud.fanFraction == 0.3)
        #expect(hud.pCorePercent == 15 && hud.eCorePercent == 26)
        #expect(hud.systemWatts == 22.4 && hud.topTempCelsius == 67.8)
        #expect(hud.diskThroughputActive && hud.activePorts == 3)
        #expect(!hud.swapActive && !hud.aneActive)
        #expect(hud.cutaway.components.count == 6)
        #expect(hud.telemetry == "22W · 68°C · 1.5k RPM")
        screen.sample?.sensors?.aneWatts = 0.05
        screen.sample?.sensors?.gpuTempCelsius = 72
        screen.sample?.memory.swapUsedBytes = 1
        screen.revision += 1
        let busy = project(screen)
        #expect(busy.swapActive && busy.aneActive && busy.topTempCelsius == 72)
        #expect(busy.cutaway.bladeStep != hud.cutaway.bladeStep)
        #expect(project(screen, reduced: true).cutaway.bladeStep == 0)
        screen.sample?.sensors = nil
        let fallback = project(screen)
        #expect(fallback.fanFraction == nil && fallback.fanRPM == nil && fallback.systemWatts == nil)
        #expect(fallback.telemetry == "P15 E26")
        #expect(fallback.activePorts == 1)
        screen.overlayOptions.style = .strip
        let strip = project(screen)
        #expect(strip.style == .strip)
        #expect(strip.estimatedSize(unlocked: true).height == 48)
    }

    @Test func sparksAdvanceOnlyWithRevisionAndRestUnderReducedMotion() throws {
        var screen = try PanelFixtures.screen()
        screen.sample?.memory.pressure = "warning"
        let hud = project(screen)
        #expect(hud.worstFault == .warning)
        let first = try #require(hud.sparkPhase)
        #expect(project(screen) == hud)
        #expect(project(screen, reduced: true).sparkPhase == SparkGeometry.restingPhase)
        screen.revision += 1
        let second = try #require(project(screen).sparkPhase)
        #expect(SparkGeometry.step(first) != SparkGeometry.step(second))
        #expect(project(screen, reduced: true).sparkPhase == SparkGeometry.restingPhase)
    }

    @Test func aggregateOverdriveSparksEvenWithoutIndividualFaults() throws {
        var screen = try PanelFixtures.screen()
        screen.sample?.cpu.usagePercent = 82
        screen.sample?.gpu?.usagePercent = 82
        screen.sample?.memory.usedBytes = 28_000_000_000
        let hud = project(screen)
        #expect(hud.strain.faults.isEmpty)
        #expect(hud.strain.tier == .cyberpsychosis)
        #expect(hud.sparkPhase != nil)
    }

    @MainActor @Test func panelIsFloatingNonactivatingAndClickThrough() {
        _ = NSApplication.shared
        let panel = OverlayHUDPanel()
        #expect(!panel.canBecomeKey && !panel.canBecomeMain)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.isFloatingPanel && panel.level == .floating)
        #expect(!panel.hidesOnDeactivate && !panel.canHide)
        #expect(!panel.isOpaque && !panel.hasShadow && !panel.isReleasedWhenClosed)
        #expect(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]))
        #expect(!panel.collectionBehavior.contains(.moveToActiveSpace))
        #expect(panel.ignoresMouseEvents)
    }

    @MainActor @Test func transparentCRTStageLeavesAllRoundedCornersClear() throws {
        let stage = CRTStageView(frame: CRTMath.frame(for: .on), backdrop: nil) {
            RoundedRectangle(cornerRadius: 14).fill(Ink.ground.color).frame(width: 250, height: 48)
        }
        let image = try #require(ImageRenderer(content: stage).cgImage)
        let pixels = NSBitmapImageRep(cgImage: image)
        for x in [0, image.width - 1] {
            for y in [0, image.height - 1] {
                #expect(pixels.colorAt(x: x, y: y)?.alphaComponent == 0)
            }
        }
        #expect(pixels.colorAt(x: image.width / 2, y: image.height / 2)?.alphaComponent == 1)
    }

    @MainActor @Test func statusOnlyHostNeverAcquiresActivityOrOpensProcessGate() throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        defaults.set(false, forKey: CyberSoundPlayer.defaultsKey)
        let saved = OverlayHUDOptions(isEnabled: true)
        saved.save(to: defaults)
        let sample = try #require(PanelFixtures.screen().sample)
        let gate = ProcessGeneration()
        var acquisitions = 0
        let lease = ActivityLease(acquire: {
            acquisitions += 1
            return NSObject()
        }, release: { _ in })
        let lanes = AppModel.SamplingLanes(fast: { sample }, processes: { _ in
            Issue.record("HUD opened the process sampling lane")
            return .init()
        })
        let model = AppModel(directory: directory, processGate: gate, defaults: defaults,
                             lanes: lanes, activityLease: lease)
        let host = OverlayHost(model: model, theme: Theme(options: DisplayOptions(reduceMotion: true)))
        host.restore()
        defer { host.panel.orderOut(nil) }
        if #available(macOS 26.0, *) {
            let glass = try #require(host.panel.contentView as? NSGlassEffectView)
            #expect(glass.contentView != nil)
            #expect(glass.cornerRadius == 16)
            #expect(glass.style == .regular)
            #expect(glass.tintColor?.alphaComponent == 0.56)
        } else {
            let blur = try #require(host.panel.contentView as? NSVisualEffectView)
            #expect(blur.material == .hudWindow)
            #expect(blur.blendingMode == .behindWindow)
            #expect(blur.state == .active)
        }
        #expect(model.overlayOptions == saved)
        #expect(model.overlayOptions.style == .xray)
        #expect(acquisitions == 0)
        #expect(gate.ticket() == nil)
        #expect(host.panel.ignoresMouseEvents)

        host.toggleMoveMode()
        #expect(!host.panel.ignoresMouseEvents)
        #expect(host.panel.isMovableByWindowBackground)
        host.setModalSuspended(true)
        #expect(host.panel.ignoresMouseEvents)
        host.setModalSuspended(false)
        #expect(!host.panel.ignoresMouseEvents)
        #expect(gate.ticket() == nil)

        var strip = saved
        strip.style = .strip
        model.setOverlayOptions(strip)
        #expect(project(model.screen).style == .strip)
        if #available(macOS 26.0, *) {
            #expect((host.panel.contentView as? NSGlassEffectView)?.cornerRadius == 14)
        }
        model.setOverlayOptions(saved)
        #expect(gate.ticket() == nil && acquisitions == 0)

        var updates = 0
        let status = model.statusUpdates.sink { updates += 1 }
        defer { status.cancel() }
        let moved = saved.pinned(to: .topLeft)
        model.setOverlayOptions(moved)
        #expect(updates == 1)
        #expect(OverlayHUDOptions.load(from: defaults) == moved)
        _ = project(model.screen)
        model.toggleOverlayMoveMode()
        #expect(host.panel.ignoresMouseEvents)
        host.toggleMoveMode()
        model.setOverlayOptions(OverlayHUDOptions())
        #expect(!host.panel.isVisible)
        #expect(!model.screen.overlayUnlocked)
        host.settings(Theme(options: .init(reduceMotion: true, reduceTransparency: true)))
        model.setOverlayOptions(saved)
        #expect(host.panel.ignoresMouseEvents)
        #expect(host.panel.contentView is NSHostingView<CRTStage<OverlayHUDView>>)
        #expect(gate.ticket() == nil)
        #expect(acquisitions == 0)
    }
}
