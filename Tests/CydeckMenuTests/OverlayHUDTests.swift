import AppKit
import Combine
import os
import CydeckCore
import SwiftUI
import Swiftal
import Testing
@testable import CydeckMenu

// SwiftPM can run without a visible desktop. Exercise the real Metal view
// with deterministic AppKit occlusion notifications.
private final class TestHUDPanel: OverlayHUDPanel {
    var exposed = true {
        didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) }
    }
    override var occlusionState: NSWindow.OcclusionState { exposed ? .visible : [] }
}

private final class TestStandaloneWindow: NSWindow {
    var minimized = false
    override var isMiniaturized: Bool { minimized }
}

struct OverlayHUDTests {
    @MainActor @Test func crtPreferencePersistsAndPublishesToHUD() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let model = AppModel(directory: directory, defaults: defaults)
        #expect(model.crtEffectEnabled && model.screen.crtEffectEnabled)
        #expect(try !PanelFixtures.screen().crtEffectEnabled)
        var changes = 0
        let token = model.statusUpdates.sink { changes += 1 }
        model.setCRTEffectEnabled(false)
        model.setCRTEffectEnabled(false)
        #expect(changes == 1)
        #expect(defaults.object(forKey: "crtEffectEnabled") as? Bool == false)
        let restored = AppModel(directory: directory, defaults: defaults)
        #expect(!restored.crtEffectEnabled && !restored.screen.crtEffectEnabled)
        restored.setCRTEffectEnabled(true)
        #expect(defaults.bool(forKey: "crtEffectEnabled"))
        token.cancel()
    }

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

    @Test func mainPanelFitsBesideEveryCornerAndFallsBackVerticallyThenToCenter() {
        let panel = CGSize(width: 380, height: 500)
        for screen in [CGRect(x: 0, y: 40, width: 1440, height: 900), display] {
            func place(_ hud: CGRect, in bounds: CGRect) -> CGRect {
                let origin = OverlayPanelPlacement.windowOrigin(for: panel, anchoredNear: hud, visibleFrame: bounds)
                let frame = CGRect(origin: origin, size: panel)
                #expect(bounds.contains(frame))
                return frame
            }
            for corner in OverlayCorner.allCases {
                let hud = OverlayPlacement.frame(size: size, corner: corner, offset: .zero, visibleFrame: screen)
                let frame = place(hud, in: screen)
                switch corner {
                case .bottomLeft, .topLeft: #expect(frame.minX == hud.maxX + 10)
                case .bottomRight, .topRight: #expect(frame.maxX == hud.minX - 10)
                }
            }
            let middle = CGRect(x: screen.midX - 125, y: screen.midY, width: 250, height: 48)
            #expect(place(middle, in: screen).minX == middle.maxX + 10)
            let narrow = CGRect(x: screen.minX, y: screen.minY, width: 480, height: screen.height)
            let bottom = CGRect(origin: narrow.origin, size: size)
            let top = bottom.offsetBy(dx: narrow.width - size.width, dy: narrow.height - size.height)
            #expect(place(bottom, in: narrow).minY == bottom.maxY + 10)
            #expect(place(top, in: narrow).maxY == top.minY - 10)
            let center = place(bottom.offsetBy(dx: 20, dy: 390), in: narrow)
            #expect(center.midX == narrow.midX && center.midY == narrow.midY)
        }
    }

    @MainActor @Test func standaloneOnlyReanchorsOnFirstOpenAndAfterClose() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main)
        let bounds = screen.visibleFrame
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let model = AppModel(directory: directory, defaults: defaults)
        let host = PanelHost(id: "window", model: model, theme: Theme(options: .init(reduceMotion: true)),
                             confirm: { _, _ in })
        let window = TestStandaloneWindow(contentViewController: host.controller)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(host.size)
        defer {
            window.orderOut(nil)
            host.close()
        }
        let hud = CGRect(origin: bounds.origin, size: size)
        host.openStandalone(window, anchoredNear: hud, on: screen)
        let first = window.frame
        #expect(bounds.contains(first))
        #expect(first.origin == OverlayPanelPlacement.windowOrigin(for: first.size, anchoredNear: hud, visibleFrame: bounds))
        let moved = NSPoint(x: bounds.maxX - first.width - 1, y: bounds.minY + 1)
        window.setFrameOrigin(moved)
        window.orderFrontRegardless()
        let positioned = window.frame
        host.openStandalone(window, anchoredNear: hud, on: screen)
        #expect(window.frame == positioned)
        window.orderOut(nil)
        window.minimized = true
        host.openStandalone(window, anchoredNear: hud, on: screen)
        #expect(window.frame == positioned && host.presentation == 1)
        window.minimized = false
        host.close()
        host.window = nil
        host.openStandalone(window, anchoredNear: hud, on: screen)
        #expect(host.window === window && host.presentation == 2)
        #expect(window.frame == first)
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

    @Test func fixtureSparksAdvanceOnlyWithRevisionAndRestUnderReducedMotion() throws {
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
        let state = SwiftalOverlayState(presentation: hud, theme: Theme(), unlocked: false)
        let engine = SwiftalEngine(root: SwiftalOverlayHUDView(state: state), viewport: state.viewport)
        // Direction 3: the HUD rim sparks take the blazing `.ember` path.
        #expect(engine.buildSceneSync().primitives.contains { $0.effect?.kind == .ember })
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
            SwiftUI.RoundedRectangle(cornerRadius: 14).fill(Ink.ground.color).frame(width: 250, height: 48)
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

    @MainActor @Test func statusOnlyHostNeverAcquiresActivityOrOpensProcessGate() async throws {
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
        let metal = try #require(host.hostingView)
        #expect(metal.allowsWindowDrag && metal.acceptsFirstMouseClick)
        #expect(metal.metalView.acceptsFirstMouse(for: nil))
        defer { host.panel.orderOut(nil) }
        if #available(macOS 26.0, *) {
            let glass = try #require(host.panel.contentView as? NSGlassEffectView)
            #expect(glass.contentView === metal)
            #expect(glass.layer?.masksToBounds == true)
            #expect(metal.layer?.masksToBounds == true)
            #expect(metal.layer?.cornerRadius == 16)
            #expect(glass.cornerRadius == 16)
            #expect(glass.style == .clear)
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
        #expect(metal.layer?.cornerRadius == 14)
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
        #expect(host.hostingView == nil && host.panel.contentView == nil)
        #expect(metal.window == nil && metal.animationSuspended)
        host.settings(Theme(options: .init(reduceMotion: true, reduceTransparency: true)))
        model.setOverlayOptions(saved)
        #expect(host.panel.ignoresMouseEvents)
        #expect(host.panel.contentView is SwiftalHostView)
        let replacement = try #require(host.hostingView)
        #expect(replacement !== metal)
        #expect(host.panel.contentView === replacement)
        #expect(replacement.engine.buildSceneSync().clearColor == Ink.ground.rgba)
        host.settings(Theme(options: .init(reduceMotion: true)))
        model.setOverlayOptions(strip)
        #expect(host.hostingView === replacement)
        #expect(replacement.engine.buildSceneSync().clearColor == .clear)
        host.toggleMoveMode()
        await replacement.engine.waitUntilIdle()
        let button = try #require(replacement.engine.latestScene?.hitRegions.first?.frame)
        let view = replacement.metalView
        let point = NSPoint(x: CGFloat(button.midX), y: view.bounds.maxY - CGFloat(button.midY))
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(point, to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: host.panel.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        #expect(view.acceptsFirstMouse(for: click))
        view.mouseDown(with: click)
        await Task.yield()
        #expect(!model.screen.overlayUnlocked)
        #expect(host.panel.ignoresMouseEvents)
        #expect(gate.ticket() == nil)
        #expect(acquisitions == 0)
    }

    @MainActor @Test func hoverSceneOnlyAddsTheOpenPanelControl() throws {
        for style in OverlayStyle.allCases {
            var screen = try PanelFixtures.screen()
            screen.overlayOptions.style = style
            var state = SwiftalOverlayState(presentation: project(screen), theme: Theme(), unlocked: false)
            let viewport = state.viewport
            let taps = Signal(0)
            func scene() -> SwiftalEngine {
                let view = SwiftalOverlayHUDView(state: state, onLock: {}, onOpenPanel: { taps.value += 1 })
                return SwiftalEngine(root: view, viewport: state.viewport)
            }
            let rest = scene().buildSceneSync()
            #expect(rest.hitRegions.isEmpty)
            #expect(!rest.textRuns.contains { $0.text == "↗" })
            state.hovered = true
            let engine = scene()
            let hover = engine.buildSceneSync()
            #expect(state.viewport == viewport)
            #expect(hover.textRuns.filter { $0.text != "↗" }.map(\.frame) == rest.textRuns.map(\.frame))
            #expect(hover.accessibilityNodes.contains {
                $0.identifier == "cydeck.overlay.openPanel" && $0.role == .button && $0.label == L10n.text("hud.openPanel")
            })
            let hit = try #require(hover.hitRegions.first?.frame)
            #expect(hit.width == 22 && hit.height == 22 && hit.maxX == viewport.width - 5 && hit.y == 5)
            #expect(engine.handleTap(at: Point2D(x: hit.midX, y: hit.midY)))
            #expect(taps.value == 1)
        }
    }

    @Test func morphFrameAnchorsOverHUDCornerAndTransformMapsEndpoints() {
        let panelSize = CGSize(width: 380, height: 500)
        let bounds = CGRect(x: 0, y: 40, width: 1440, height: 900)
        let hudSize = CGSize(width: 280, height: 88)
        for corner in OverlayCorner.allCases {
            let hud = OverlayPlacement.frame(size: hudSize, corner: corner, offset: .zero, visibleFrame: bounds)
            let panel = OverlayPanelPlacement.morphFrame(for: panelSize, over: hud, corner: corner, visibleFrame: bounds)
            #expect(bounds.contains(panel))
            #expect(panel.contains(hud))
            switch corner {
            case .bottomRight:
                #expect(panel.maxX == hud.maxX && panel.minY == hud.minY)
            case .topRight:
                #expect(panel.maxX == hud.maxX && panel.maxY == hud.maxY)
            case .bottomLeft:
                #expect(panel.minX == hud.minX && panel.minY == hud.minY)
            case .topLeft:
                #expect(panel.minX == hud.minX && panel.maxY == hud.maxY)
            }
            for anchor in [CGPoint.zero, CGPoint(x: 0.5, y: 0.5)] {
                let t = OverlayPanelPlacement.morphTransform(from: hud, to: panel, anchorPoint: anchor)
                let ax = anchor.x * panel.width, ay = anchor.y * panel.height
                func map(_ p: CGPoint) -> CGPoint {
                    let dx = p.x - ax, dy = p.y - ay
                    let rx = t.m11 * dx + t.m21 * dy + t.m41 + ax
                    let ry = t.m12 * dx + t.m22 * dy + t.m42 + ay
                    return CGPoint(x: panel.minX + rx, y: panel.minY + ry)
                }
                let lo = map(.zero)
                let hi = map(CGPoint(x: panel.width, y: panel.height))
                #expect(abs(lo.x - hud.minX) < 1e-3 && abs(lo.y - hud.minY) < 1e-3)
                #expect(abs(hi.x - hud.maxX) < 1e-3 && abs(hi.y - hud.maxY) < 1e-3)
            }
        }
    }

    @MainActor @Test func hoverBloomChargeAndSharedElementMorphTransition() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        defaults.set(false, forKey: CyberSoundPlayer.defaultsKey)
        let model = AppModel(directory: directory, defaults: defaults)
        let panel = TestHUDPanel()
        let host = OverlayHost(model: model, theme: Theme(), panel: panel)
        #expect(host.hoverDwellDuration == .milliseconds(500))
        host.hoverDwellDuration = .milliseconds(45)
        var pressedButtons = 0
        host.pointerButtons = { pressedButtons }
        defer { panel.orderOut(nil) }
        var calls: [(CGRect, CGRect, OverlayCorner, NSScreen)] = []
        host.onOpenPanel = { calls.append(($0, $1, $2, $3)) }

        for style in OverlayStyle.allCases {
            let options = OverlayHUDOptions(isEnabled: true, style: style)
            model.setOverlayOptions(options)
            let hud = try #require(host.hostingView)
            await hud.engine.waitUntilIdle()
            let frame = panel.frame
            let screen = try #require(panel.screen)
            let passes = hud.engine.layoutPassCount
            let body = NSPoint(x: frame.midX, y: frame.midY)
            let outside = NSPoint(x: frame.maxX + 1, y: frame.midY)

            // Outside: idle, click-through.
            host.handlePointerLocation(outside)
            #expect(host.isMonitoringPointer && !host.hovered && panel.ignoresMouseEvents && host.bloomScale == 1)

            // Pressed mouse button must never start hover charge.
            pressedButtons = 1
            host.handlePointerLocation(body)
            #expect(!host.hovered)
            pressedButtons = 0

            // Brief hover begins in-place bloom charge, stays click-through, and cancels on early exit.
            host.handlePointerLocation(body)
            #expect(host.hovered && panel.ignoresMouseEvents)
            #expect(hud.engine.layoutPassCount == passes)
            host.handlePointerLocation(outside)
            #expect(!host.hovered && panel.ignoresMouseEvents)
            try await Task.sleep(for: .milliseconds(70))
            #expect(calls.isEmpty)

            // Sustained hover completes charge and triggers seamless shared-element morph.
            host.handlePointerLocation(body)
            #expect(host.hovered && panel.ignoresMouseEvents)
            for _ in 0..<40 where calls.isEmpty {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(calls.count == 1)
            #expect(calls.first?.1 == frame && calls.first?.2 == options.corner && calls.first?.3 === screen)
            #expect(!host.hovered && panel.ignoresMouseEvents)
            #expect(model.overlayOptions == options && OverlayHUDOptions.load(from: defaults) == options)
            #expect(hud.engine.layoutPassCount == passes)

            // Suppressing HUD hides it without altering preferences; restoring with requireExit blocks immediate loop.
            host.setSuppressedForPanel(true, animated: false)
            #expect(host.suppressedForPanel && !panel.isVisible && !host.isMonitoringPointer && host.bloomScale == 1)
            #expect(model.overlayOptions.isEnabled)
            host.setSuppressedForPanel(false, animated: false, requireExit: true)
            #expect(!host.suppressedForPanel && panel.isVisible && host.isMonitoringPointer && panel.frame == frame)
            host.handlePointerLocation(body)
            #expect(!host.hovered)
            host.handlePointerLocation(outside)
            host.handlePointerLocation(body)
            #expect(host.hovered)

            // Modal, occlusion, move mode and disable cancel an active hover charge cleanly.
            host.setModalSuspended(true)
            #expect(!host.isMonitoringPointer && !host.hovered)
            host.setModalSuspended(false)
            host.handlePointerLocation(body)
            panel.exposed = false
            #expect(!host.isMonitoringPointer && !host.hovered)
            panel.exposed = true
            host.handlePointerLocation(body)
            #expect(host.hovered)
            host.toggleMoveMode()
            #expect(!host.isMonitoringPointer && !host.hovered && panel.isMovableByWindowBackground)
            host.toggleMoveMode()
            #expect(host.isMonitoringPointer && panel.ignoresMouseEvents)
            host.settings(Theme(options: .init(reduceMotion: true)))
            model.setOverlayOptions(OverlayHUDOptions())
            #expect(!host.isMonitoringPointer && !host.hovered && panel.ignoresMouseEvents)
            host.settings(Theme())
            calls.removeAll()
        }

        // Verify shared-element morph renders smoothly across progress (0→1)
        // matching live Main Panel slot destinations extracted from RenderScene.
        let sampleScreen = try PanelFixtures.screen()
        let panelData = PanelData(sampleScreen)
        let panelSize = CGSize(width: S.panelWidth, height: S.panelHeight)
        let panelStreams = SwiftalPanelChartStreams(sampleScreen)
        let mainView = SwiftalMainPanelView(state: SwiftalPanelState(data: panelData, size: panelSize, standalone: true),
                                            streams: panelStreams)
        let mainScene = SwiftalEngine(root: mainView, viewport: Size2D(width: Float(panelSize.width), height: Float(panelSize.height)))
            .buildSceneSync()
        let targets = MorphTargets.extract(from: mainScene, panelSize: panelSize)
        #expect(targets.metricRects.count == MetricID.allCases.count)
        #expect(targets.schematicRect.width > 60 && targets.gaugeRect.height > 100)

        let hudPres = project(sampleScreen)
        let hudSize = hudPres.estimatedSize(unlocked: false)
        let screenBounds = CGRect(x: 0, y: 40, width: 1440, height: 900)
        let hudFrame = OverlayPlacement.frame(size: hudSize, corner: .bottomRight, offset: .zero, visibleFrame: screenBounds)
        let bloomedFrame = HUDElementGeometry.bloomedScreenFrame(hudFrame, corner: .bottomRight, scale: 1.07, visibleFrame: screenBounds)
        #expect(bloomedFrame.width > hudFrame.width && bloomedFrame.height > hudFrame.height)
        #expect(abs(bloomedFrame.maxX - hudFrame.maxX) < 0.5 && abs(bloomedFrame.minY - hudFrame.minY) < 0.5)

        let panelFrame = OverlayPanelPlacement.morphFrame(for: panelSize, over: hudFrame, corner: .bottomRight, visibleFrame: screenBounds)
        let hudRect = HUDElementGeometry.hudRectInPanel(hudFrame: bloomedFrame, panelFrame: panelFrame)

        var morphState = SwiftalMorphState(hud: hudPres, panel: panelData, theme: Theme(), corner: .bottomRight,
                                           hudRectInPanel: hudRect, targets: targets, fanRotors: [],
                                           selectedMetric: .cpu, progress: 0)
        let atStart = try SwiftalSnapshot.render(root: SwiftalMorphView(state: morphState),
                                                 viewport: targets.panelSize, clearColor: .clear)
        morphState.progress = 0.5
        let atMid = try SwiftalSnapshot.render(root: SwiftalMorphView(state: morphState),
                                               viewport: targets.panelSize, clearColor: .clear)
        morphState.progress = 1
        let atEnd = try SwiftalSnapshot.render(root: SwiftalMorphView(state: morphState),
                                               viewport: targets.panelSize, clearColor: .clear)
        #expect(atStart.metrics.primitiveCount > 0 && atMid.metrics.primitiveCount > 0 && atEnd.metrics.primitiveCount > 0)
        #expect(atEnd.metrics.glyphCount > atStart.metrics.glyphCount)
        let startData = try #require(atStart.image.dataProvider?.data) as Data
        let midData = try #require(atMid.image.dataProvider?.data) as Data
        let endData = try #require(atEnd.image.dataProvider?.data) as Data
        #expect(startData != midData && midData != endData)
    }

    @MainActor @Test func swiftalHUDUsesBundledFontsClearCornersAndLockHitRegion() throws {
        // SwiftPM runs tests from an xctest bundle beside the app resource bundle.
        if PanelFonts.shared.bundle == nil {
            let directory = Bundle(for: OverlayHost.self).bundleURL.deletingLastPathComponent()
            let bundle = try #require(Bundle(url: directory.appendingPathComponent("Cydeck_CydeckMenu.bundle")))
            _ = PanelFonts(bundle: bundle)
        }
        for style in OverlayStyle.allCases {
            var screen = try PanelFixtures.screen()
            screen.overlayOptions.style = style
            let p = OverlayPresentation(screen: screen, agentActiveRecently: true, options: .init())
            let state = SwiftalOverlayState(presentation: p, theme: Theme(), unlocked: true)
            let taps = Signal(0)
            let view = SwiftalOverlayHUDView(state: state) { taps.value += 1 }
            let result = try SwiftalSnapshot.render(root: view, viewport: state.viewport, clearColor: .clear)
            #expect(result.metrics.glyphCount > 0)
            let pixels = NSBitmapImageRep(cgImage: result.image)
            for x in [0, result.image.width - 1] {
                for y in [0, result.image.height - 1] {
                    #expect(pixels.colorAt(x: x, y: y)?.alphaComponent == 0)
                }
            }
            let driver = CRTScreenDriver(curvature: 0)
            driver.configure(enabled: true, options: .init(), overdrive: false)
            let flat = try SwiftalSnapshot.render(root: view, viewport: state.viewport, clearColor: .clear,
                                                  screenEffect: driver.effect).image
            let capsule = NSBitmapImageRep(cgImage: flat)
            for x in [1, flat.width - 2] {
                #expect((capsule.colorAt(x: x, y: flat.height / 2)?.alphaComponent ?? 0) > 0.7)
                #expect(capsule.colorAt(x: x, y: 1)?.alphaComponent == 0)
            }
            let fonts = result.scene.textRuns.map { $0.font }
            #expect(fonts.contains { $0.family == "Orbitron-Bold" && $0.size == 9 && $0.tracking == 0.7 })
            #expect(fonts.contains { $0.family == "JetBrainsMono-Bold" && $0.size == 14 })
            for name in ["Orbitron-Bold", "JetBrainsMono-Bold"] {
                #expect(NSFont(name: name, size: 10)?.fontName == name)
            }
            let engine = SwiftalEngine(root: view, viewport: state.viewport)
            let scene = engine.buildSceneSync()
            let button = try #require(scene.hitRegions.first?.frame)
            #expect(button.width == 40 && button.height == 26)
            #expect(button.midY == (style == .xray ? 63 : 24))
            #expect(!engine.handleTap(at: Point2D(x: 10, y: 10)))
            #expect(engine.handleTap(at: Point2D(x: button.midX, y: button.midY)))
            #expect(taps.value == 1)
        }
    }

    @MainActor @Test func swiftalCRTChangesGPUFramesWithoutLayout() async throws {
        let p = OverlayPresentation(screen: try PanelFixtures.cyberpsychosisScreen(),
                                    agentActiveRecently: true, options: .init())
        let state = SwiftalOverlayState(presentation: p, theme: Theme(), unlocked: false)
        let host = try SwiftalHostView(root: SwiftalOverlayHUDView(state: state), clearColor: .clear)
        host.frame.size = p.estimatedSize(unlocked: false)
        await host.engine.waitUntilIdle()
        let passes = host.engine.layoutPassCount
        let renderer = host.metalView.renderer
        let context = try SwiftalMetalContext.shared()
        #expect(renderer.context === context)
        #expect(context.resourceSnapshot().usedPrecompiledLibrary)
        let scene = try #require(host.engine.latestScene)
        #expect(scene.primitives.contains { $0.effect?.kind == .ember })
        func pixels(_ time: Double, _ transition: CRTTransition? = nil) throws -> Data {
            let image = try renderer.renderOffscreen(scene: scene, transition: transition, animationClock: time)
            return try #require(image.dataProvider?.data) as Data
        }
        let baseline = try pixels(0)
        #expect(try pixels(0.2) != baseline)
        for kind in [CRTTransitionKind.powerOn, .glitch, .powerOff] {
            let transition = CRTMath.transition(kind)
            host.playCRTTransition(transition)
            let start = transition.timeline.startTime
            let mid = start + Double(transition.timeline.duration) * 0.5
            #expect(try pixels(mid, transition) != pixels(mid))
            _ = try renderer.measureSubmittedFrame()
        }
        host.stopCRTTransition()
        var pinned = state
        pinned.sparkPhaseOverride = 0.37
        let fixture = SwiftalEngine(root: SwiftalOverlayHUDView(state: pinned), viewport: pinned.viewport)
        #expect(!fixture.buildSceneSync().primitives.contains { $0.effect?.kind.isAdditiveVFX == true || $0.effect?.kind == .sparks })
        await host.engine.waitUntilIdle()
        #expect(host.engine.layoutPassCount == passes)
    }

    @MainActor @Test func overlayMotionContinuesAtSaturationWithoutTimersOrLayout() async throws {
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
        OverlayHUDOptions(isEnabled: true, style: .xray).save(to: defaults)

        var calmSample = try #require(try PanelFixtures.screen().sample)
        calmSample.cpu.usagePercent = 30
        var saturatedSample = calmSample
        saturatedSample.cpu.usagePercent = 100
        let calm = calmSample
        let saturated = saturatedSample
        let current = OSAllocatedUnfairLock(initialState: calm)
        let lanes = AppModel.SamplingLanes(fast: { current.withLock { $0 } }, processes: { _ in .init() })
        let model = AppModel(directory: directory, defaults: defaults, lanes: lanes,
                             activityLease: ActivityLease(acquire: { NSObject() }, release: { _ in }))
        let panel = TestHUDPanel()
        let host = OverlayHost(model: model, theme: Theme(), panel: panel)
        for _ in 0..<40 where model.screen.sample == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        host.restore()
        defer { host.panel.orderOut(nil) }

        let view = try #require(host.hostingView)
        await view.engine.waitUntilIdle()
        #expect(!host.isSparkTimerRunning)
        #expect(view.metalView.renderer.isAnimating)

        current.withLock { $0 = saturated }
        model.refresh()
        for _ in 0..<80 where model.screen.sample?.cpu.usagePercent != 100 || !host.isMotionRunning {
            try await Task.sleep(for: .milliseconds(10))
        }
        await view.engine.waitUntilIdle()
        #expect(model.screen.sample?.cpu.usagePercent == 100)
        let scene = try #require(view.engine.latestScene)
        #expect(scene.primitives.contains { $0.motion.isAnimated })
        #expect(scene.primitives.contains { $0.effect?.kind == .ember })
        #expect(host.isMotionRunning && !host.isSparkTimerRunning)
        let passes = view.engine.layoutPassCount
        let revision = model.screen.revision
        model.refresh()
        for _ in 0..<80 where model.screen.revision == revision {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.screen.revision != revision)
        try await Task.sleep(for: .milliseconds(120))
        await view.engine.waitUntilIdle()
        #expect(view.engine.layoutPassCount == passes)

        panel.exposed = false
        #expect(!host.isMotionRunning && view.animationSuspended)
        panel.exposed = true
        #expect(host.isMotionRunning)

        let saved = model.overlayOptions
        model.setOverlayOptions(OverlayHUDOptions())
        #expect(host.transition == .powerOff && host.panel.isVisible)
        model.setOverlayOptions(saved)
        #expect(host.transition == .powerOn)
        await view.engine.waitUntilIdle()
        let reopened = view.engine.layoutPassCount
        try await Task.sleep(for: .milliseconds(360))
        #expect(host.panel.isVisible && host.transition == .glitch)
        #expect(host.hostingView === view && view.window === panel)
        #expect(view.engine.layoutPassCount == reopened)
        #expect(!host.isSparkTimerRunning)
        let live = view.resourceSnapshot()
        #expect(live.intermediateTextureBytes > 0 && live.geometryBufferBytes > 0 && live.glyphBufferBytes > 0)
        model.setOverlayOptions(OverlayHUDOptions())
        #expect(host.isMotionRunning && host.transition == .powerOff)
        try await Task.sleep(for: .milliseconds(300))
        #expect(view.engine.layoutPassCount == reopened)
        #expect(!host.panel.isVisible && !host.isMotionRunning)

        #expect(host.hostingView == nil && panel.contentView == nil && !host.isMonitoringPointer)
        try await waitForPurge(view)
        model.setOverlayOptions(saved)
        let replacement = try #require(host.hostingView)
        #expect(replacement !== view && replacement.window === panel)
        host.settings(Theme(options: .init(reduceMotion: true)))
        await replacement.engine.waitUntilIdle()
        #expect(host.transition == nil && !host.isMotionRunning)
        #expect(!replacement.metalView.renderer.isAnimating)
        #expect(!host.isSparkTimerRunning)
        host.settings(Theme())
        model.setOverlayOptions(OverlayHUDOptions())
        #expect(host.transition == .powerOff)
        host.settings(Theme(options: .init(reduceMotion: true)))
        #expect(host.transition == nil && !host.panel.isVisible)
    }

    @Test func fanSpinFollowsRPMOnlyAndHeatFollowsTemperature() throws {
        var screen = try PanelFixtures.screen(formFactor: .macStudio)
        let template = try #require(screen.sample?.sensors?.fans.first)
        func fan(_ rpm: Double, min: Double = 1000, max: Double = 4900) -> Snapshot.HardwareSensors.Fan {
            var copy = template
            copy.rpm = rpm
            copy.minRPM = min
            copy.maxRPM = max
            return copy
        }
        screen.sample?.sensors?.fans = [fan(0, min: 0, max: 5000), fan(0, min: 0, max: 5000)]
        screen.sample?.sensors?.cpuTempCelsius = 94
        screen.sample?.sensors?.gpuTempCelsius = 88
        screen.sample?.thermalState = "critical"
        let stoppedHot = CutawayReadings(screen, strain: SystemStrain(screen.sample), options: .init())
        #expect(!stoppedHot.hasSpinningFan)
        #expect(stoppedHot.fanRate(at: 0) == 0)
        #expect(stoppedHot.fanRate(at: 1) == 0)
        #expect(stoppedHot.thermalHeat >= 0.95)

        screen.sample?.sensors?.fans = [fan(1200), fan(3800)]
        screen.sample?.sensors?.cpuTempCelsius = 42
        screen.sample?.sensors?.gpuTempCelsius = 40
        screen.sample?.thermalState = "nominal"
        let spinningCool = CutawayReadings(screen, strain: SystemStrain(screen.sample), options: .init())
        #expect(spinningCool.hasSpinningFan)
        let slowRate = spinningCool.fanRate(at: 0)
        let fastRate = spinningCool.fanRate(at: 1)
        #expect(slowRate > 0 && fastRate > slowRate)
        #expect(fastRate < 30.0 / 38.0, "19-blade rate must remain strictly below 30 FPS Nyquist")
        #expect(spinningCool.thermalHeat == 0)

        // Changing temperature without changing RPM must not change fan speed.
        screen.sample?.sensors?.cpuTempCelsius = 91
        let spinningHot = CutawayReadings(screen, strain: SystemStrain(screen.sample), options: .init())
        #expect(spinningHot.fanRate(at: 0) == slowRate)
        #expect(spinningHot.fanRate(at: 1) == fastRate)
        #expect(spinningHot.thermalHeat > 0.85)

        var bank = FanRotorBank()
        bank.update(fanCount: 2, readings: spinningCool, allowMotion: true, at: 10)
        #expect(bank.rotors.count == 2 && bank.isSpinning)
        let angleBefore = bank.rotors[0].radians(at: 12.5)
        screen.sample?.sensors?.fans[0].rpm = 4500
        let ramped = CutawayReadings(screen, strain: SystemStrain(screen.sample), options: .init())
        bank.update(fanCount: 2, readings: ramped, allowMotion: true, at: 12.5)
        let angleAfter = bank.rotors[0].radians(at: 12.5)
        #expect(abs(angleBefore - angleAfter) < 1e-4, "rebasing RPM keeps fan phase continuous")
        bank.freeze(at: 13.0)
        #expect(!bank.isSpinning)
    }
}
