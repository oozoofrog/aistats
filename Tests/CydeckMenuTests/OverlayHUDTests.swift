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
private final class TestHUDPanel: CydeckDeckPanel {
    var exposed = true {
        didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) }
    }
    override var occlusionState: NSWindow.OcclusionState { exposed ? .visible : [] }
}

@MainActor
private func waitUntil(seconds: Double = 3, sourceLocation: SourceLocation = #_sourceLocation,
                       _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while !condition(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(condition(), sourceLocation: sourceLocation)
}

/// Isolated defaults + model with a fixed sample (no live sampling drift between assertions).
@MainActor
private struct DeckFixture {
    let suite = UUID().uuidString
    let defaults: UserDefaults
    let directory: URL
    let model: AppModel

    init(options: OverlayHUDOptions, gate: ProcessGeneration = ProcessGeneration(),
         lease: ActivityLease = ActivityLease(acquire: { NSObject() }, release: { _ in }),
         screen: ScreenSnapshot? = nil) throws {
        _ = NSApplication.shared
        defaults = try #require(UserDefaults(suiteName: suite))
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defaults.set(false, forKey: CyberSoundPlayer.defaultsKey)
        options.save(to: defaults)
        let sample = try #require((screen ?? PanelFixtures.screen()).sample)
        model = AppModel(directory: directory, processGate: gate, defaults: defaults,
                         lanes: .init(fast: { sample }, processes: { _ in .init() }), activityLease: lease)
    }

    func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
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
        #expect(initial.surfaceLock == .auto)
        let legacy = #"{"isEnabled":true,"corner":"topLeft","offsetX":31.5,"offsetY":82,"displayID":42}"#
        defaults.set(Data(legacy.utf8), forKey: OverlayHUDOptions.defaultsKey)
        let restored = OverlayHUDOptions.load(from: defaults)
        #expect(restored == OverlayHUDOptions(isEnabled: true, corner: .topLeft, offsetX: 31.5, offsetY: 82, displayID: 42))
        #expect(restored.surfaceLock == .auto)
        #expect(initial.corner == .bottomRight)
        #expect(initial.offsetX == 0 && initial.offsetY == 0)
        #expect(initial.displayID == nil)

        var saved = restored
        saved.style = .strip
        saved.surfaceLock = .panel
        #expect(saved.pinned(to: .bottomLeft).style == .strip)
        #expect(saved.pinned(to: .bottomLeft).surfaceLock == .panel)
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

    @Test func expandedDeckCoversItsHUDCornerInsideEveryDisplay() {
        let panel = CGSize(width: 380, height: 500)
        for screen in [CGRect(x: 0, y: 40, width: 1440, height: 900), display] {
            for corner in OverlayCorner.allCases {
                for offset in [CGPoint.zero, CGPoint(x: 120, y: 60)] {
                    let hud = OverlayPlacement.frame(size: size, corner: corner, offset: offset, visibleFrame: screen)
                    let frame = OverlayPanelPlacement.morphFrame(for: panel, over: hud, corner: corner, visibleFrame: screen)
                    // The one window grows from the HUD: always on screen, and the HUD sits inside it (the flight
                    // never leaves the window).
                    #expect(screen.contains(frame) && frame.contains(hud))
                }
            }
            // A display shorter than the panel clamps the panel to the visible frame.
            let short = CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: 420)
            let hud = OverlayPlacement.frame(size: size, corner: .topLeft, offset: .zero, visibleFrame: short)
            let frame = OverlayPanelPlacement.morphFrame(for: panel, over: hud, corner: .topLeft, visibleFrame: short)
            #expect(short.contains(frame) && frame.height == short.height)
        }
    }

    @Test func hudFrameInvertsTheMorphFrameAndFollowsAMovedDeck() {
        let bounds = CGRect(x: 0, y: 40, width: 1440, height: 900)
        let hudSize = CGSize(width: 260, height: 88)
        let panelSize = CGSize(width: 380, height: 760)
        for corner in OverlayCorner.allCases {
            let hud = OverlayPlacement.frame(size: hudSize, corner: corner, offset: CGPoint(x: 40, y: 30), visibleFrame: bounds)
            let deck = OverlayPanelPlacement.morphFrame(for: panelSize, over: hud, corner: corner, visibleFrame: bounds)
            #expect(OverlayPanelPlacement.hudFrame(for: hudSize, anchoredIn: deck, corner: corner, visibleFrame: bounds) == hud)
            // A deck dragged partly off-screen collapses into a HUD that stays fully inside the visible frame.
            let moved = deck.offsetBy(dx: -2000, dy: 3000)
            let landed = OverlayPanelPlacement.hudFrame(for: hudSize, anchoredIn: moved, corner: corner, visibleFrame: bounds)
            #expect(bounds.contains(landed) && landed.size == hudSize)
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
        #expect(lowDisk.estimatedSize().width > calm.estimatedSize().width)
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
        let compact = quiet.estimatedSize()
        #expect(compact.height == 88)
        #expect(compact.width < recent.estimatedSize().width)
    }

    @Test func cutawayShowsMeasuredSensorsAndStripKeepsItsSize() throws {
        var screen = try PanelFixtures.screen()
        screen.sample?.battery = nil
        let hud = project(screen)
        #expect(hud.style == .xray && hud.formFactor == .macMini)
        #expect(hud.estimatedSize().height == 88)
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
        #expect(strip.estimatedSize().height == 48)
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
        let state = SwiftalOverlayState(presentation: hud, theme: Theme())
        let engine = SwiftalEngine(root: SwiftalOverlayHUDView(state: state), viewport: state.viewport)
        // Direction 3: the HUD rim sparks take the blazing `.ember` path.
        #expect(engine.buildSceneSync().primitives.contains { $0.effect?.kind == .ember })
    }

    @MainActor @Test func deckPanelIsFloatingNonactivatingAndAlwaysInteractive() {
        _ = NSApplication.shared
        let panel = CydeckDeckPanel()
        #expect(panel.styleMask == [.borderless, .nonactivatingPanel])
        #expect(panel.isFloatingPanel && panel.level == .floating)
        #expect(!panel.hidesOnDeactivate && !panel.canHide)
        #expect(!panel.isOpaque && panel.backgroundColor == .clear && !panel.isReleasedWhenClosed)
        #expect(panel.collectionBehavior == [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary])
        // The compact HUD always takes the mouse (click expands, drag moves); there is no click-through mode.
        #expect(!panel.ignoresMouseEvents)
        // Key only once more than half open, and never main.
        for (expansion, key) in [(Float(0), false), (0.5, false), (0.51, true), (1, true)] {
            panel.expansion = expansion
            #expect(panel.canBecomeKey == key && !panel.canBecomeMain)
        }
    }

    @Test func pointerGestureSeparatesClickFromDragAtFourPoints() {
        let frame = CGRect(x: 100, y: 100, width: 260, height: 88)
        var click = HUDPointerGesture(at: CGPoint(x: 150, y: 140), frame: frame)
        #expect(click.move(to: CGPoint(x: 152, y: 142)) == nil)
        #expect(click.end(at: CGPoint(x: 152.5, y: 142.5)) == .click)
        var drag = HUDPointerGesture(at: CGPoint(x: 150, y: 140), frame: frame)
        #expect(drag.move(to: CGPoint(x: 154, y: 140)) == frame.offsetBy(dx: 4, dy: 0))
        // Once dragging, coming back within 4 pt is still a drag (never a surprise expand).
        #expect(drag.end(at: CGPoint(x: 151, y: 140)) == .drag(frame.offsetBy(dx: 1, dy: 0)))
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

    @MainActor @Test func compactDeckNeverAcquiresActivityOrOpensProcessGate() async throws {
        let gate = ProcessGeneration()
        var acquisitions = 0
        let lease = ActivityLease(acquire: {
            acquisitions += 1
            return NSObject()
        }, release: { _ in })
        let saved = OverlayHUDOptions(isEnabled: true)
        let fixture = try DeckFixture(options: saved, gate: gate, lease: lease)
        defer { fixture.tearDown() }
        let model = fixture.model
        let window = TestHUDPanel()
        let deck = DeckHost(model: model, theme: Theme(options: DisplayOptions(reduceMotion: true)), window: window)
        deck.restore()
        defer { deck.hide(); window.orderOut(nil) }

        #expect(deck.mode == .compact && window.isVisible && window.expansion == 0 && !window.canBecomeKey)
        let metal = try #require(deck.hostingView)
        #expect(metal.window === window && metal.acceptsFirstMouseClick && metal.metalView.acceptsFirstMouse(for: nil))
        #expect(!window.ignoresMouseEvents)
        #expect(!deck.panel.shown && !deck.panel.isExposed && deck.panel.appliedData == nil)
        #expect(window.frame.size == deck.presentation?.estimatedSize(),
                "\(window.frame) \(String(describing: deck.presentation?.estimatedSize()))")
        // Pure Swiftal Metal only: no AppKit NSGlassEffectView or NSVisualEffectView sibling under the host view.
        let subviews = try #require(window.contentView?.subviews)
        #expect(subviews == [deck.panel.controller.view])
        #expect(!subviews.contains { $0 is NSVisualEffectView })
        if #available(macOS 26.0, *) {
            #expect(!subviews.contains { $0 is NSGlassEffectView })
        }
        let initialGlass = try #require(metal.engine.buildSceneSync().primitives.first { $0.kind == .glassPanel })
        #expect(initialGlass.isWindowGlass && initialGlass.glassProfile == .macOSClear)
        #expect(initialGlass.cornerRadius == 16 && initialGlass.param0 > 0 && initialGlass.param1 < 1)
        #expect(initialGlass.param2 > 0 && initialGlass.param3 > 0 && initialGlass.requiresBackdrop)
        #expect(metal.layer?.masksToBounds == true && metal.layer?.cornerRadius == 16)
        #expect(model.overlayOptions == saved && acquisitions == 0 && gate.ticket() == nil)

        // The compact deck has no panel root. A live update must reach it
        // without acquiring panel activity or exposing the open-panel action.
        let hudFrame = window.frame
        deck.panel.softwareUpdate = .init(phase: .ready, release: nil)
        let notified = metal.engine.buildSceneSync()
        #expect(notified.spatialLayers.contains { $0.id == "update.cube" })
        #expect(notified.hitRegions.count == 1 && window.frame == hudFrame)
        #expect(notified.accessibilityNodes.contains { $0.identifier == "update.install" })
        deck.panel.softwareUpdate = nil
        #expect(!metal.engine.buildSceneSync().spatialLayers.contains { $0.id == "update.cube" })
        #expect(acquisitions == 0 && gate.ticket() == nil)

        var strip = saved
        strip.style = .strip
        model.setOverlayOptions(strip)
        #expect(project(model.screen).style == .strip)
        #expect(metal.layer?.cornerRadius == 14 && window.frame.height == 48)
        let stripGlass = try #require(metal.engine.buildSceneSync().primitives.first { $0.kind == .glassPanel })
        #expect(stripGlass.cornerRadius == 14 && stripGlass.param0 > 0)
        model.setOverlayOptions(saved)
        #expect(gate.ticket() == nil && acquisitions == 0)

        var updates = 0
        let status = model.statusUpdates.sink { updates += 1 }
        defer { status.cancel() }
        let moved = saved.pinned(to: .topLeft)
        model.setOverlayOptions(moved)
        #expect(updates == 1)
        #expect(OverlayHUDOptions.load(from: fixture.defaults) == moved)
        let visible = try #require(window.screen?.visibleFrame)
        #expect(window.frame.minX == visible.minX + 14 && window.frame.maxY == visible.maxY - 14)

        // HUD off: the deck hides and retires its one host view.
        model.setOverlayOptions(OverlayHUDOptions())
        #expect(deck.mode == .hidden && !window.isVisible)
        #expect(deck.hostingView == nil && metal.window == nil && metal.animationSuspended)
        deck.settings(Theme(options: .init(reduceMotion: true, reduceTransparency: true)))
        model.setOverlayOptions(saved)
        let replacement = try #require(deck.hostingView)
        #expect(replacement !== metal && replacement.window === window)
        let opaqueScene = replacement.engine.buildSceneSync()
        #expect(opaqueScene.clearColor == Ink.ground.rgba)
        #expect(!opaqueScene.primitives.contains { $0.isWindowGlass })
        #expect(opaqueScene.primitives.contains {
            $0.kind == .roundedRect && $0.cornerRadius == 16 && $0.fill.a == 1 && !$0.requiresBackdrop
        })
        deck.settings(Theme(options: .init(reduceMotion: true)))
        model.setOverlayOptions(strip)
        #expect(deck.hostingView === replacement)
        let clearScene = replacement.engine.buildSceneSync()
        #expect(clearScene.clearColor == .clear)
        let clearGlass = try #require(clearScene.primitives.first { $0.kind == .glassPanel })
        #expect(clearGlass.cornerRadius == 14 && clearGlass.param0 > 0 && clearGlass.param1 < 1 && clearGlass.requiresBackdrop)
        #expect(gate.ticket() == nil && acquisitions == 0)
    }

    @MainActor @Test func hudIsOneOpenPanelButtonWithoutLockGripOrHoverChrome() throws {
        for style in OverlayStyle.allCases {
            var screen = try PanelFixtures.screen()
            screen.overlayOptions.style = style
            let state = SwiftalOverlayState(presentation: project(screen), theme: Theme())
            let taps = Signal(0)
            let engine = SwiftalEngine(root: SwiftalOverlayHUDView(state: state, onOpenPanel: { taps.value += 1 }),
                                       viewport: state.viewport)
            let scene = engine.buildSceneSync()
            #expect(!scene.textRuns.contains { $0.text == "↗" || $0.text == "Lock" || $0.text.contains("⠿") })
            #expect(scene.hitRegions.count == 1)
            let hit = try #require(scene.hitRegions.first?.frame)
            #expect(hit.x == 0 && hit.y == 0 && hit.width == state.viewport.width && hit.height == state.viewport.height)
            let node = try #require(scene.accessibilityNodes.first { $0.identifier == SwiftalOverlayHUDView.accessibilityID })
            #expect(node.role == .button && node.help == L10n.text("hud.help"))
            #expect(node.label?.hasPrefix(L10n.text("hud.label")) == true)
            #expect(engine.handleTap(at: Point2D(x: 10, y: 10)))
            #expect(taps.value == 1)

            var signal = state
            signal.update = .init(phase: .ready, release: nil, verifiedAt: 255.5)
            let installs = Signal(0)
            let updated = SwiftalOverlayHUDView(state: signal, onOpenPanel: { taps.value += 1 },
                                                onUpdate: { _ in installs.value += 1 })
            let notified = SwiftalEngine(root: updated, viewport: signal.viewport)
            let preview = notified.buildSceneSync()
            #expect(preview.hitRegions.count == 1 && preview.hitRegions.first?.frame != hit)
            #expect(preview.textRuns.map(\.text) == scene.textRuns.map(\.text))
            #expect(preview.spatialLayers.contains { $0.id == "update.cube" })
            #expect(preview.accessibilityNodes.compactMap(\.focusID) == ["update.install"])
            let center = Point2D(x: state.viewport.width / 2, y: style == .xray ? 35 : 18)
            let cube = try #require(preview.spatialLayers.first { $0.id == "update.cube" })
            let attraction = try #require(preview.particleAttraction)
            #expect(attraction.center == center)
            #expect(attraction.strength == 1 && attraction.pulseStart == signal.update?.verifiedAt)
            #expect(attraction.playback == .orbit(commit: nil, release: nil))
            #expect(attraction.protectedBottomInset == 0 && attraction.protectedRegion == .zero)
            #expect(attraction.protectedSegment.x < 0 && attraction.protectedSegment.z > 0)
            #expect(abs(cube.frame.midX - center.x) < 0.1 && abs(cube.frame.midY - center.y) < 0.1)
            #expect(!notified.handleTap(at: Point2D(x: state.viewport.width - 8, y: 10)))
            #expect(notified.handleTap(at: center))
            #expect(taps.value == 1 && installs.value == 1)
        }
    }

    @MainActor @Test(arguments: PanelAppearance.allCases)
    func updateFollowsOneReversiblePathAndOnlyInstallsAtRest(_ appearance: PanelAppearance) throws {
        for style in OverlayStyle.allCases {
            var screen = try PanelFixtures.screen()
            screen.panelAppearance = appearance
            screen.overlayOptions.style = style
            let hud = SwiftalOverlayState(presentation: project(screen), theme: Theme(), update: .init(phase: .ready, release: nil))
            let viewport = Size2D(width: 380, height: 760)
            let rect = Rect2D(x: viewport.width - hud.viewport.width, y: viewport.height - hud.viewport.height,
                              width: hud.viewport.width, height: hud.viewport.height)
            let streams = SwiftalPanelChartStreams(screen)
            var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: 380, height: 760))
            state.softwareUpdate = UpdateNotice(phase: .ready, verifiedAt: 0)
            func panel() -> SwiftalMainPanelView { SwiftalMainPanelView(state: state, streams: streams) }
            let settled = SwiftalEngine(root: panel(), viewport: viewport).buildSceneSync()
            let hit = try #require(settled.accessibilityNodes.first { $0.identifier == "update.install" })
            let targets = MorphTargets.extract(from: settled, panelSize: state.size)
            state.hideSharedElements = true
            var mid: Rect2D?
            for t: Float in [0, 0.25, 0.5, 0.75, 1, 0.5] {
                let layer = SwiftalDeckLayer(expansion: t, hud: hud, hudRectInPanel: rect, targets: targets)
                let root = SwiftalDeckView(layer: layer, panel: panel())
                let scene = SwiftalEngine(root: root, viewport: viewport).buildSceneSync()
                let cubes = scene.spatialLayers.filter { $0.id == "update.cube" }
                if appearance == .his {
                    #expect(cubes.isEmpty && scene.particleAttraction == nil)
                    #expect(scene.hitRegions.isEmpty)
                    continue
                }
                #expect(cubes.count == 1)
                #expect(!scene.accessibilityNodes.contains { $0.identifier == "update.install" })
                let box = try #require(cubes.first?.frame)
                #expect(scene.hitRegions.isEmpty)
                let start = Point2D(x: rect.x + hud.updatePose.focus.x, y: rect.y + hud.updatePose.focus.y)
                #expect(abs(box.midX - (start.x + (hit.frame.midX - start.x) * t)) < 0.1)
                if t == 0 { #expect(abs(box.midY - start.y) < 0.1) }
                if t == 1 { #expect(abs(box.midY - hit.frame.midY) < 0.1) }
                if t == 0.5 {
                    if let mid { #expect(mid == box) }
                    mid = box
                }
            }
            if appearance == .his { continue }
            state.hideSharedElements = false
            state.transitions.updateFrom = state.updatePose()
            state.stratum = .processes
            state.transitions.stratumReveal = 0.5
            let turning = SwiftalEngine(root: panel(), viewport: viewport).buildSceneSync()
            let cube = try #require(turning.spatialLayers.first { $0.id == "update.cube" })
            #expect(cube.frame.midY == hit.frame.midY && hit.frame.midY == viewport.height / 2)
            #expect(!turning.accessibilityNodes.contains { $0.identifier == "update.install" })
            let interrupted = state.updatePose()
            state.transitions.updateFrom = interrupted
            state.transitions.settingsReveal = 0
            state.showSettingsSheet = true
            #expect(state.updatePose() == interrupted)
        }
    }

    @MainActor @Test func staticCompactHandStaysLeftOfMetricCells() throws {
        for style in OverlayStyle.allCases {
            for count in 1...MenuBarMetric.allCases.count {
                for badge in [false, true] {
                    var screen = try PanelFixtures.screen()
                    if !badge { screen.agents = [] }
                    screen.menuBarOptions = MenuBarOptions(metrics: Array(MenuBarMetric.allCases.prefix(count)))
                    screen.overlayOptions.style = style
                    let state = SwiftalOverlayState(presentation: project(screen), theme: Theme(options: .init(reduceMotion: true)), update: .init(phase: .ready, release: nil))
                    let scene = SwiftalEngine(root: SwiftalOverlayHUDView(state: state), viewport: state.viewport).buildSceneSync()
                    let cube = try #require(scene.spatialLayers.first { $0.id == "update.cube" })
                    let tags = state.presentation.cells.map { $0.metric.tag }
                    let metrics = scene.textRuns.filter { run in run.frame.maxY <= 21 && tags.contains { run.text.hasPrefix($0) } }
                    if style == .strip {
                        // Static strips replace the single metrics row with the update status.
                        let status = try #require(scene.spatialLayers.first { $0.id == "update.readout" })
                        #expect(metrics.isEmpty && status.frame.x >= cube.frame.maxX)
                    } else {
                        #expect(metrics.count == count)
                    }
                    for run in metrics {
                        #expect(run.frame.x >= cube.frame.maxX)
                        #expect(run.frame.width >= 30, "\(style) \(count) \(badge) \(run.text) \(run.frame)")
                    }
                }
            }
        }
    }

    @Test func morphFrameAnchorsOverHUDCornerAndInvertsToTheHUDFrame() {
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
            #expect(OverlayPanelPlacement.hudFrame(for: hudSize, anchoredIn: panel, corner: corner, visibleFrame: bounds) == hud)
        }
    }

    @MainActor @Test func hisDeviceFollowsPointerInHUD() async throws {
        let fixture = try DeckFixture(options: OverlayHUDOptions(isEnabled: true, style: .xray))
        defer { fixture.tearDown() }
        let model = fixture.model
        model.setPanelAppearance(.his)
        try await waitUntil { model.screen.sample != nil }
        let window = TestHUDPanel()
        let deck = DeckHost(model: model, theme: Theme(), window: window)
        deck.restore()
        defer { deck.hide(); window.orderOut(nil) }
        let hudHost = try #require(deck.hostingView)
        let frame = window.frame
        let id = PanelSpatial.coreLayer
        let hud = try #require(hudHost.engine.buildSceneSync().spatialLayers.first { $0.id == id })
        #expect(hud.declared.rotationEuler == .zero)
        deck.handlePointerMoved(CGPoint(x: frame.maxX - 8, y: frame.maxY - 8))
        try await waitUntil { (hudHost.spatialTransform(forLayer: id)?.translation.x ?? 0) > 1 }
        let raised = try #require(hudHost.spatialTransform(forLayer: id))
        #expect(raised.translation.y < 0)
        #expect(raised.rotationEuler.x > hud.declared.rotationEuler.x)
        #expect(raised.rotationEuler.y > hud.declared.rotationEuler.y)
        deck.handlePointerMoved(CGPoint(x: frame.minX - 10, y: frame.minY))
        try await waitUntil { hudHost.spatialTransform(forLayer: id) == hud.declared }
    }

    @MainActor @Test func hisPanelPullResistsAndTracksSensorHitsWithoutLayout() async throws {
        let fixture = try DeckFixture(options: .init(isEnabled: false))
        defer { fixture.tearDown() }
        fixture.model.setPanelAppearance(.his)
        let panel = PanelHost(id: "his-pull", model: fixture.model, theme: Theme(), confirm: { _, _ in })
        panel.open(on: nil, suppressCRTTransition: true)
        defer { panel.close() }
        // Freeze telemetry so only pointer motion can affect the layout count.
        var screen = try PanelFixtures.screen()
        screen.panelAppearance = .his
        panel.attachExposedContent(from: Just(screen).eraseToAnyPublisher())
        let host = try #require(panel.swiftalHostView)
        let id = PanelSpatial.coreLayer
        await host.engine.waitUntilIdle()
        let scene = host.engine.buildSceneSync()
        let board = try #require(scene.spatialLayers.first { $0.id == id && $0.viewportID == HistoryBoard.viewportID })
        let passes = host.engine.layoutPassCount
        #expect(board.declared.rotationEuler == .zero)
        let center = CGPoint(x: CGFloat(board.frame.midX), y: CGFloat(board.frame.midY))
        let radius = CGFloat(min(board.frame.width, board.frame.height)) / 2
        func follow(_ point: CGPoint) async throws -> Transform3D {
            panel.pointerMoved(point)
            let target = HistoryBoard.pulledPose(from: board.declared,
                toward: Point2D(x: Float(point.x), y: Float(point.y)), in: board.frame)
            try await waitUntil { host.spatialTransform(forLayer: id) == target }
            return try #require(host.spatialTransform(forLayer: id))
        }

        var previousPull: Float = 0
        var lastPullStep = Float.infinity
        var previous: Float = 0
        var lastStep = Float.infinity
        for step in 1...4 {
            let pose = try await follow(CGPoint(x: center.x + radius * CGFloat(step) / 4, y: center.y))
            let pullStep = pose.translation.x - previousPull
            #expect(pullStep > 0 && pullStep < lastPullStep)
            #expect(abs(pose.translation.y) < 0.00001)
            previousPull = pose.translation.x
            lastPullStep = pullStep
            let normal = pose.modelMatrix(frame: board.frame).columns.2
            let degrees = atan2(normal.x, normal.z) * 180 / Float.pi
            let increment = degrees - previous
            #expect(abs(normal.y) < 0.00001)
            #expect(increment > 0 && increment < lastStep)
            previous = degrees
            lastStep = increment
        }
        #expect(abs(previous - 35) < 0.001)
        let diagonal = try await follow(CGPoint(x: center.x + radius * 0.8, y: center.y - radius * 0.8))
        #expect(diagonal.translation.x > 0 && abs(diagonal.translation.x + diagonal.translation.y) < 0.0001)
        let pull = hypot(diagonal.translation.x, diagonal.translation.y)
        #expect(pull > previousPull && pull < 10)
        let normal = diagonal.modelMatrix(frame: board.frame).columns.2
        #expect(normal.x > 0 && abs(normal.x + normal.y) < 0.00001)
        #expect(abs(acos(normal.z) * 180 / Float.pi - 35) < 0.001)
        let front = try await follow(center)
        #expect(front.translation == .zero)
        #expect(abs(front.rotationEuler.x) < 0.00001 && abs(front.rotationEuler.y) < 0.00001)
        let point = CGPoint(x: CGFloat(board.frame.x + 20), y: CGFloat(board.frame.maxY - 20))
        let tilted = try await follow(point)
        #expect(tilted.translation.x < 0 && tilted.translation.y > 0)
        #expect(tilted.rotationEuler.x < board.declared.rotationEuler.x)
        #expect(tilted.rotationEuler.y < board.declared.rotationEuler.y)
        if let directory = ProcessInfo.processInfo.environment["CYDECK_HISTORY_SNAPSHOTS"] {
            let image = try host.metalView.renderer.renderOffscreen(scene: scene, spatialTransforms: [id: tilted])
            let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("his-tilt.png"))
        }
        let spaces = host.engine.currentSpaces()
        for metric in MetricID.allCases {
            let node = try #require(scene.accessibilityNodes.first { $0.identifier == "metric." + metric.rawValue })
            let center = spaces[Int(node.scrollGroup)].toView(Point2D(x: node.frame.midX, y: node.frame.midY))
            #expect(host.engine.hitRegion(at: center)?.nodeID == node.id)
        }
        #expect(host.engine.layoutPassCount == passes)
        panel.pointerMoved(nil)
        try await waitUntil { host.spatialTransform(forLayer: id) == board.declared }
        panel.settings(Theme(options: .init(reduceMotion: true)))
        panel.pointerMoved(point)
        #expect(host.spatialTransform(forLayer: id) == board.declared)
    }

    @MainActor @Test func hisTransitionCarriesOneDeviceAndNoStandardPanel() async throws {
        let fixture = try DeckFixture(options: OverlayHUDOptions(isEnabled: true, style: .xray))
        defer { fixture.tearDown() }
        let model = fixture.model
        model.setPanelAppearance(.his)
        try await waitUntil { model.screen.sample != nil }
        let window = TestHUDPanel()
        let deck = DeckHost(model: model, theme: Theme(), window: window)
        deck.restore()
        defer { deck.hide(); window.orderOut(nil) }
        let host = try #require(deck.hostingView)
        let frame = window.frame
        deck.expand()
        #expect(deck.isFlightRunning)
        func checkBoard() throws {
            let scene = host.engine.buildSceneSync()
            let spinning = scene.primitives.map(\.motion).filter(\.isAnimated)
            #expect(spinning.allSatisfy { $0.rate < 0 })
            if deck.panel.currentFanRotors.contains(where: \.isSpinning) { #expect(!spinning.isEmpty) }
            #expect(scene.meshes3D.filter { $0.id == HistoryBoard.meshID }.count == 1)
            #expect(!scene.accessibilityNodes.contains { $0.identifier == "panel.header" })
            #expect(!scene.textRuns.contains { $0.text == "CYDECK" })
            _ = try host.metalView.renderer.renderOffscreen(scene: scene, screenEffect: .off)
        }
        try checkBoard()
        deck.advanceFlight(to: CACurrentMediaTime() + Motion.deckExpand * 0.5)
        try checkBoard()
        deck.completeFlight()
        try checkBoard()
        deck.collapse(manual: true)
        #expect(deck.isFlightRunning)
        try checkBoard()
        deck.completeFlight()
        #expect(deck.mode == .compact && deck.hostingView === host && window.frame == frame)
        try checkBoard()
    }

    @MainActor @Test func historyHUDReturnsToPinnedActivityWithoutOpeningTheProcessGateWhileCompact() async throws {
        let fixture = try DeckFixture(options: OverlayHUDOptions(isEnabled: true, style: .strip))
        defer { fixture.tearDown() }
        let model = fixture.model
        model.setPanelAppearance(.his)
        try await waitUntil { model.screen.sample != nil }
        let window = TestHUDPanel()
        let deck = DeckHost(model: model, theme: Theme(options: .init(reduceMotion: true)), window: window)
        deck.restore()
        defer { deck.hide(); window.orderOut(nil) }
        let host = try #require(deck.hostingView)
        let frame = window.frame
        #expect(deck.mode == .compact && deck.panel.appearance == .his)
        #expect(frame.height == CGFloat(HistorySheet.stageHeight))
        deck.expand()
        try await waitUntil { deck.mode == .expanded }
        #expect(deck.panel.stratum == .system)
        deck.panel.historyAction(.step(-2))
        deck.panel.selectStratum(.agents)
        let frozen = try #require(deck.panel.inspection)
        deck.collapse(manual: true)
        try await waitUntil { deck.mode == .compact }
        #expect(deck.hostingView === host && !deck.panel.isExposed && window.frame == frame)
        #expect(deck.panel.deck.hud?.presentation.historyBoard != nil)
        deck.expand()
        try await waitUntil { deck.mode == .expanded }
        #expect(deck.panel.stratum == .agents && deck.panel.inspection == frozen)
        deck.panel.historyAction(.live)
        #expect(deck.panel.appearance == .his && deck.panel.inspection == nil)
        deck.panel.selectStratum(.system, animated: false)
        deck.collapse(manual: true)
        try await waitUntil { deck.mode == .compact }
        #expect(deck.panel.deck.hud?.presentation.historyBoard != nil)
        #expect(window.frame.height == CGFloat(HistorySheet.stageHeight))
    }

    @MainActor @Test func switchingThemesPreservesTheOfferAndChangesOnlyTheInstallTarget() async throws {
        let fixture = try DeckFixture(options: .init(isEnabled: true, style: .strip))
        defer { fixture.tearDown() }
        let model = fixture.model
        model.setPanelAppearance(.his)
        try await waitUntil { model.screen.sample != nil }
        let window = TestHUDPanel()
        let deck = DeckHost(model: model, theme: Theme(), window: window)
        defer { deck.panel.softwareUpdate = nil; window.orderOut(nil); deck.hide() }
        deck.restore()
        let host = try #require(deck.hostingView)
        let ready = UpdateNotice(phase: .ready, release: nil, attemptID: UUID())
        deck.panel.softwareUpdate = ready
        for appearance: PanelAppearance in [.his, .cydeck, .his] {
            model.setPanelAppearance(appearance)
            await host.engine.waitUntilIdle()
            let scene = host.engine.buildSceneSync()
            #expect(deck.panel.softwareUpdate == ready)
            #expect(window.updateOwnsInput)
            #expect(scene.meshes3D.contains { $0.id == "his.update.brass" } == (appearance == .his))
            #expect(scene.spatialLayers.contains { $0.id == "update.cube" } == (appearance == .cydeck))
            #expect(scene.accessibilityNodes.filter { $0.identifier == "update.install" }.count == 1)
            #expect(deck.mode == .compact)
        }
    }

    @MainActor @Test(arguments: [false, true])
    func historyHandoffReassemblesTheSameBoard(hud: Bool) async throws {
        let fixture = try DeckFixture(options: .init(isEnabled: hud, style: .strip))
        defer { fixture.tearDown() }
        fixture.model.setPanelAppearance(.his)
        try await waitUntil { fixture.model.screen.sample != nil }
        let storage = UpdateStorage(root: fixture.directory)
        let original = DeckHost(model: fixture.model, theme: Theme(), window: TestHUDPanel())
        original.enableContinuity(storage)
        original.restore()
        original.panel.softwareUpdate = .init(phase: .ready, release: nil)
        try await waitUntil { original.window.isVisible && original.hostingView != nil }
        let frame = original.window.frame
        let focus = HistoryPlacement.focus(in: Size2D(width: Float(frame.width), height: Float(frame.height)), compact: hud)
        let request = UpdateHandoff(frame: frame, focus: focus, hud: hud, his: true)
        #expect(UpdateHandoff(arguments: request.arguments) == request)
        #expect(try JSONDecoder().decode(UpdateHandoff.self, from: JSONEncoder().encode(request)) == request)
        original.panel.beforeReplacement?()
        let board = try #require(MotionJournal(storage).load()?.panel.board)
        original.enableContinuity(nil)
        original.panel.softwareUpdate = nil
        original.hide()
        try await waitUntil { original.mode == .hidden && original.hostingView == nil }
        let deck = DeckHost(model: fixture.model, theme: Theme(), window: TestHUDPanel())
        defer {
            deck.window.orderOut(nil)
            deck.panel.softwareUpdate = nil
            deck.hide()
            deck.flushMotion()
        }
        deck.enableContinuity(storage)
        #expect(deck.restoreUpdate(request) == focus)
        #expect(deck.panel.inheritedBoard == board)
        #expect(deck.mode == (hud ? .compact : .expanded))
        let engine = try #require(deck.hostingView?.engine)
        let prime = engine.buildSceneSync()
        #expect(prime.viewports3D.contains { $0.id == "his.exchange.prime" })
        #expect(prime.hitRegions.isEmpty && prime.particleAttraction == nil)
        deck.panel.softwareUpdate = .init(phase: .complete, release: nil, transit: .arriving(origin: focus, release: 1))
        #expect(engine.buildSceneSync().viewports3D.contains { $0.id == "his.exchange.inherit" })
        deck.panel.softwareUpdate = .init(phase: .complete, release: nil)
        #expect(engine.buildSceneSync().meshes3D.contains { $0.id == HistoryBoard.meshID })
        deck.panel.softwareUpdate = nil
        deck.hide()
        try await waitUntil { deck.mode == .hidden && deck.hostingView == nil }
    }

    @MainActor @Test(arguments: PanelAppearance.allCases)
    func updateRestoresCompactSurfaceWithoutOpeningPanel(_ appearance: PanelAppearance) throws {
        let options = OverlayHUDOptions(isEnabled: true, corner: .topLeft, offsetX: 35, offsetY: 15, style: .strip)
        let fixture = try DeckFixture(options: options)
        defer { fixture.tearDown() }
        fixture.model.setPanelAppearance(appearance)
        let original = DeckHost(model: fixture.model, theme: Theme(), window: TestHUDPanel())
        original.restore()
        let frame = original.window.frame
        let focus = try #require(original.panel.deck.hud?.updatePose.focus)
        let request = UpdateHandoff(frame: frame, focus: focus, hud: true)
        original.hide()
        for display in [DisplayOptions(), .init(reduceMotion: true), .init(increaseContrast: true)] {
            let deck = DeckHost(model: fixture.model, theme: Theme(options: display), window: TestHUDPanel())
            defer { deck.hide() }
            let arrival = deck.restoreUpdate(request)
            if appearance == .cydeck && !display.reduceMotion && display.gutterEffects {
                #expect(arrival == focus)
                let scene = try #require(deck.hostingView?.engine.buildSceneSync())
                #expect(scene.hitRegions.isEmpty && scene.particleAttraction != nil)
                deck.toggle(statusItemFrame: nil, screen: nil)
            } else {
                #expect(arrival == nil)
                #expect(deck.hostingView?.engine.buildSceneSync().particleAttraction == nil)
                deck.restore()
            }
            #expect(deck.mode == .compact && deck.window.frame == frame)
            #expect(!deck.panel.isExposed && !deck.isFlightRunning)
            deck.panel.softwareUpdate = .init(phase: .complete, release: nil)
            let restored = try #require(deck.hostingView?.engine.buildSceneSync())
            #expect(restored.accessibilityNodes.contains { $0.identifier == SwiftalOverlayHUDView.accessibilityID })
        }
    }

    @MainActor @Test(arguments: PanelAppearance.allCases, [false, true])
    func updatesUseTheExistingWindowAndFocusOnlyTheVerifiedTarget(_ appearance: PanelAppearance, hud: Bool) async throws {
        let fixture = try DeckFixture(options: .init(isEnabled: hud, style: .strip))
        defer { fixture.tearDown() }
        fixture.model.setPanelAppearance(appearance)
        try await waitUntil { fixture.model.screen.sample != nil }
        let window = TestHUDPanel()
        let deck = DeckHost(model: fixture.model, theme: Theme(), window: window)
        deck.currentPointer = { CGPoint(x: -8000, y: -8000) }
        defer { deck.panel.softwareUpdate = nil; window.orderOut(nil); deck.hide() }
        deck.restore()
        #expect(deck.mode == (hud ? .compact : .hidden))
        deck.panel.softwareUpdate = .init(phase: .verifying, release: nil)
        try await waitUntil { window.isVisible && deck.hostingView != nil }
        let host = try #require(deck.hostingView)
        await host.engine.waitUntilIdle()
        let preview = host.engine.buildSceneSync()
        #expect(!preview.spatialLayers.contains { $0.id == "update.cube" })
        #expect(!preview.meshes3D.contains { $0.id == UpdateRelief.meshID })
        let point = CGPoint(x: window.frame.width / 2, y: window.frame.height / 2)
        let tracker = try #require(host.trackingAreas.compactMap { $0.owner as? PanelParallaxTracker }.first)
        func hover(_ p: CGPoint) throws {
            let local = CGPoint(x: p.x, y: host.isFlipped ? p.y : host.bounds.height - p.y)
            let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: host.convert(local, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0))
            tracker.mouseMoved(with: event)
        }
        try hover(point)
        #expect(!deck.panel.installFocused)
        #expect(preview.hitRegions.isEmpty)
        deck.panel.softwareUpdate = .init(phase: .ready, release: nil)
        await host.engine.waitUntilIdle()
        let frame = window.frame
        let ready = try #require(host.engine.latestScene)
        let button = try #require(ready.accessibilityNodes.first { $0.identifier == "update.install" })
        let inside = Point2D(x: button.frame.midX, y: button.frame.midY)
        #expect(host.engine.hitRegion(at: inside)?.cursor == .pointingHand)
        if appearance == .his {
            try hover(CGPoint(x: CGFloat(inside.x), y: CGFloat(inside.y)))
            #expect(deck.panel.installFocused && window.updateOwnsInput)
            try await waitUntil { host.spatialTransform(forLayer: "his.update.focus")?.scale.x == 1.13 }
            #expect(host.engine.latestScene?.hitRegions.first?.frame == ready.hitRegions.first?.frame)
            #expect(ready.particleAttraction == nil)
            #expect(!ready.spatialLayers.contains { $0.id == "update.cube" })
            var actions: [UpdateNotice] = []
            deck.panel.onUpdate = { actions.append($0) }
            let point = CGPoint(x: frame.minX + CGFloat(inside.x), y: frame.maxY - CGFloat(inside.y))
            deck.pointerLocation = { _ in point }
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: point),
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                window.sendEvent(event)
            }
            try await waitUntil { !actions.isEmpty }
            #expect(actions.map(\.phase) == [.ready])
            #expect(deck.mode == (hud ? .compact : .expanded))
            #expect(window.frame == frame)
            return
        }
        let passes = host.engine.layoutPassCount
        try hover(CGPoint(x: CGFloat(button.frame.x) + 2, y: CGFloat(button.frame.midY)))
        #expect(deck.panel.installFocused)
        #expect(NSCursor.current == .pointingHand)
        await host.engine.waitUntilIdle()
        #expect(host.engine.layoutPassCount == passes)
        try await waitUntil {
            host.engine.spatialTransform(forLayer: "update.cube")?.scale.x == 1.3 &&
            host.engine.spatialTransform(forLayer: "update.glow")?.opacity == 1
        }
        #expect(host.engine.latestScene?.hitRegions.first?.frame == ready.hitRegions.first?.frame)
        if let directory = ProcessInfo.processInfo.environment["CYDECK_UPDATE_SNAPSHOTS"] {
            let cubeTransform = try #require(host.engine.spatialTransform(forLayer: "update.cube"))
            let glowTransform = try #require(host.engine.spatialTransform(forLayer: "update.glow"))
            for (name, scene) in [("verifying", preview), ("ready", ready), ("hover", ready)] {
                let transforms = name == "hover" ? ["update.cube": cubeTransform, "update.glow": glowTransform] : [:]
                let image = try host.metalView.renderer.renderOffscreen(scene: scene, animationClock: 22,
                                                                         spatialTransforms: transforms)
                let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                let surface = hud ? "hud" : "main"
                try data.write(to: URL(fileURLWithPath: directory)
                    .appendingPathComponent("\(appearance)-\(surface)-\(name).png"))
            }
        }
        try hover(CGPoint(x: 2, y: 2))
        #expect(!deck.panel.installFocused)
        try await waitUntil {
            host.engine.spatialTransform(forLayer: "update.cube")?.scale.x == 1 &&
            host.engine.spatialTransform(forLayer: "update.glow")?.opacity == 0
        }
        deck.settings(Theme(options: .init(reduceMotion: true)))
        let still = host.engine.buildSceneSync()
        let stillButton = try #require(still.accessibilityNodes.first { $0.identifier == "update.install" })
        try hover(CGPoint(x: CGFloat(stillButton.frame.midX), y: CGFloat(stillButton.frame.midY)))
        #expect(host.engine.spatialTransform(forLayer: "update.cube")?.scale.x == 1)
        #expect(host.engine.spatialTransform(forLayer: "update.glow")?.opacity == 1)

        // Exaggerate curvature only in the test. A display point just past the
        // right edge of the flat HUD target now lands on the rendered cube.
        if hud && appearance == .cydeck {
            host.setScreenEffect(.init(curvature: 0.1))
            var actions: [UpdateNotice] = []
            deck.panel.onUpdate = { actions.append($0) }
            func click(_ p: CGPoint) throws {
                let screen = CGPoint(x: frame.minX + p.x, y: frame.maxY - p.y)
                deck.pointerLocation = { _ in screen }
                for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                    let event = try #require(NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: screen),
                        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                    window.sendEvent(event)
                }
            }
            let miss = CGPoint(x: CGFloat(stillButton.frame.x) + 1, y: CGFloat(stillButton.frame.midY))
            try hover(miss)
            #expect(!deck.panel.installFocused)
            try click(miss)
            let hit = CGPoint(x: CGFloat(stillButton.frame.maxX) + 1, y: CGFloat(stillButton.frame.midY))
            try hover(hit)
            #expect(deck.panel.installFocused)
            try click(hit)
            try await waitUntil { !actions.isEmpty }
            #expect(actions.map(\.phase) == [.ready])
        }
        deck.panel.softwareUpdate = .init(phase: .installing, release: nil)
        #expect(!deck.panel.installFocused)
        #expect(window.frame == frame, "\(window.frame) vs \(frame)")
        #expect(deck.mode == (hud ? .compact : .expanded))
        #expect(host.window === window)
    }

    @MainActor @Test(arguments: PanelAppearance.allCases)
    func inlineStatusAndRetryStayInTheCompactDeck(_ appearance: PanelAppearance) async throws {
        let fixture = try DeckFixture(options: .init(isEnabled: true, style: .strip))
        defer { fixture.tearDown() }
        fixture.model.setPanelAppearance(appearance)
        try await waitUntil { fixture.model.screen.sample != nil }
        let window = TestHUDPanel()
        let deck = DeckHost(model: fixture.model, theme: Theme(options: .init(reduceMotion: true)), window: window)
        deck.restore()
        defer { deck.panel.softwareUpdate = nil; window.orderOut(nil); deck.hide() }
        let host = try #require(deck.hostingView)
        let original = window.frame
        deck.presentUpdate()
        deck.panel.softwareUpdate = .init(phase: .checking, release: nil)
        #expect(host.engine.buildSceneSync().accessibilityNodes.contains { $0.identifier == "update.status" })
        deck.panel.softwareUpdate = .init(phase: .downloading(45), release: nil)
        let downloading = host.engine.buildSceneSync()
        if appearance == .his {
            #expect(downloading.accessibilityNodes.contains { $0.identifier == "update.status" && $0.label?.contains("45%") == true })
            let wheels = downloading.meshes3D.filter { $0.id.hasPrefix("his.flap.update.") }
            #expect(wheels.map { Int(round(-$0.transform.rotationEuler.x * 5 / .pi)) } == [4,5])
        } else {
            #expect(downloading.textRuns.contains { $0.text.contains("45%") })
        }
        #expect(downloading.hitRegions.isEmpty)
        let failure = UpdateNotice(phase: .unavailable, release: nil)
        deck.panel.softwareUpdate = failure
        let scene = host.engine.buildSceneSync()
        let retry = try #require(scene.accessibilityNodes.first { $0.identifier == "update.retry" })
        var requests: [UpdateNotice] = []
        deck.panel.onUpdate = { requests.append($0) }
        let point = CGPoint(x: original.minX + CGFloat(retry.frame.midX), y: original.maxY - CGFloat(retry.frame.midY))
        deck.pointerLocation = { _ in point }
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: point),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            window.sendEvent(event)
        }
        try await waitUntil { requests.count == 1 }
        #expect(requests == [failure])
        #expect(deck.mode == .compact && window.frame == original && host.window === window)
    }

    @MainActor @Test func clickExpandsInPlaceDragMovesAndCollapseLandsOnTheHUDFrame() async throws {
        let fixture = try DeckFixture(options: OverlayHUDOptions(isEnabled: true, style: .xray))
        defer { fixture.tearDown() }
        let model = fixture.model
        let window = TestHUDPanel()
        let deck = DeckHost(model: model, theme: Theme(options: .init(reduceMotion: true)), window: window)
        var pointer = CGPoint.zero
        deck.pointerLocation = { _ in pointer }
        deck.restore()
        defer { deck.hide(); window.orderOut(nil) }
        let visible = try #require(window.screen?.visibleFrame)
        let hudFrame = window.frame
        let host = try #require(deck.hostingView)
        func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
            pointer = point
            let event = try #require(NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: point),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            window.sendEvent(event)
        }

        // A press travelling < 4 pt is a click: the SAME window expands in place to the panel frame.
        let mid = CGPoint(x: hudFrame.midX, y: hudFrame.midY)
        // An update takes ownership even halfway through a press, with motion disabled.
        var installs = 0
        deck.panel.onUpdate = { _ in installs += 1 }
        try send(.leftMouseDown, mid)
        deck.panel.softwareUpdate = .init(phase: .downloading(95), release: nil)
        try send(.leftMouseUp, mid)
        #expect(host.engine.buildSceneSync().hitRegions.isEmpty)
        #expect(!window.isMovableByWindowBackground)
        deck.handlePointerMoved(mid)
        deck.toggle(statusItemFrame: nil, screen: nil)
        #expect(window.frame == hudFrame && deck.mode == .compact)
        try send(.leftMouseDown, mid)
        deck.panel.softwareUpdate = .init(phase: .ready, release: nil)
        let scene = host.engine.buildSceneSync()
        let box = try #require(scene.accessibilityNodes.first { $0.identifier == "update.install" }?.frame)
        let cube = CGPoint(x: hudFrame.minX + CGFloat(box.midX), y: hudFrame.maxY - CGFloat(box.midY))
        try send(.leftMouseUp, cube)
        try send(.leftMouseDown, mid)
        try send(.leftMouseUp, mid)
        try send(.leftMouseDown, cube)
        try send(.leftMouseDragged, mid)
        try send(.leftMouseUp, cube)
        await Task.yield()
        #expect(installs == 0 && deck.mode == .compact && window.frame == hudFrame)
        try send(.leftMouseDown, cube)
        try send(.leftMouseUp, cube)
        try await waitUntil { installs == 1 }
        #expect(deck.mode == .compact && window.frame == hudFrame)
        deck.panel.softwareUpdate = nil
        #expect(window.isMovableByWindowBackground)
        try send(.leftMouseDown, mid)
        try send(.leftMouseDragged, CGPoint(x: mid.x + 2, y: mid.y + 2))
        #expect(window.frame == hudFrame && deck.mode == .compact)
        try send(.leftMouseUp, CGPoint(x: mid.x + 3, y: mid.y))
        let panelFrame = OverlayPanelPlacement.morphFrame(for: deck.panel.size, over: hudFrame, corner: .bottomRight,
                                                          visibleFrame: visible)
        #expect(deck.mode == .expanded && deck.expansion == 1 && window.canBecomeKey)
        #expect(window.frame == panelFrame && window.hasShadow)
        #expect(deck.panel.isExposed && deck.hostingView === host && host.window === window)
        #expect(deck.panel.stratum == .system && !deck.panel.isSettingsSheetOpen)

        // × / Esc / ⌘W (performClose) collapse to the exact HUD frame with the same host view.
        deck.panel.selectStratum(.processes, animated: false)
        window.performClose(nil)
        try await waitUntil { deck.mode == .compact }
        #expect(window.frame == hudFrame && window.expansion == 0 && !window.canBecomeKey && window.hasShadow,
                "\(window.frame) vs \(hudFrame) e=\(window.expansion) key=\(window.canBecomeKey) shadow=\(window.hasShadow)")
        #expect(!deck.panel.isExposed && deck.hostingView === host && deck.panel.stratum == .system)

        // Drag ≥ 4 pt moves the window, then snaps magnetically and persists the offset.
        try send(.leftMouseDown, mid)
        try send(.leftMouseDragged, CGPoint(x: mid.x - 5, y: mid.y))
        #expect(window.frame.origin == CGPoint(x: hudFrame.minX - 5, y: hudFrame.minY))
        let target = CGPoint(x: mid.x - 120, y: mid.y + 90)
        try send(.leftMouseDragged, target)
        try send(.leftMouseUp, target)
        #expect(deck.mode == .compact)
        let snap = OverlayPlacement.snapped(frame: hudFrame.offsetBy(dx: -120, dy: 90), visibleFrame: visible)
        #expect(model.overlayOptions.corner == snap.corner)
        #expect(model.overlayOptions.offsetX == Double(snap.offset.x) && model.overlayOptions.offsetY == Double(snap.offset.y))
        #expect(OverlayHUDOptions.load(from: fixture.defaults) == model.overlayOptions)
        let placed = OverlayPlacement.frame(size: hudFrame.size, corner: snap.corner, offset: snap.offset, visibleFrame: visible)
        #expect(window.frame == placed)

        // Status item: compact ↔ expanded in place.
        deck.toggle(statusItemFrame: nil, screen: nil)
        #expect(deck.mode == .expanded)
        // Moving the expanded deck moves the HUD it collapses into (same corner, snapped and persisted).
        window.setFrameOrigin(CGPoint(x: window.frame.minX - 200, y: window.frame.minY + 10))
        let movedDeck = window.frame
        deck.toggle(statusItemFrame: nil, screen: nil)
        #expect(deck.mode == .compact)
        let anchored = OverlayPanelPlacement.hudFrame(for: hudFrame.size, anchoredIn: movedDeck, corner: snap.corner,
                                                      visibleFrame: visible)
        let resnap = OverlayPlacement.snapped(frame: anchored, visibleFrame: visible)
        #expect(window.frame == OverlayPlacement.frame(size: hudFrame.size, corner: resnap.corner, offset: resnap.offset,
                                                       visibleFrame: visible))
        #expect(model.overlayOptions.corner == resnap.corner && OverlayHUDOptions.load(from: fixture.defaults) == model.overlayOptions)

        // A consent dialog suspends the deck: clicks never expand it.
        deck.setModalSuspended(true)
        let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
        try send(.leftMouseDown, center)
        try send(.leftMouseUp, center)
        #expect(deck.mode == .compact)
        deck.setModalSuspended(false)
    }

    @MainActor @Test func dissolvingDeckDropsItsWindowShadowUntilTheOfferClears() throws {
        let fixture = try DeckFixture(options: OverlayHUDOptions(isEnabled: true, style: .xray))
        defer { fixture.tearDown() }
        let window = TestHUDPanel()
        let deck = DeckHost(model: fixture.model, theme: Theme(), window: window)
        deck.restore()
        defer { deck.hide(); window.orderOut(nil) }
        deck.panel.softwareUpdate = UpdateNotice(phase: .ready, verifiedAt: 0)
        #expect(!window.hasShadow)
        deck.expand()
        deck.completeFlight()
        #expect(!window.hasShadow)
        deck.panel.softwareUpdate = nil
        #expect(window.hasShadow)
    }

    @MainActor @Test func animatedFlightKeepsOneWindowFrameAndHandsOffWithoutShadowThrash() async throws {
        let fixture = try DeckFixture(options: OverlayHUDOptions(isEnabled: true, style: .xray))
        defer { fixture.tearDown() }
        let window = TestHUDPanel()
        let deck = DeckHost(model: fixture.model, theme: Theme(), window: window)
        deck.restore()
        defer { deck.hide(); window.orderOut(nil) }
        let hudFrame = window.frame
        let host = try #require(deck.hostingView)
        deck.expand()
        #expect(deck.mode == .expanding && deck.isFlightRunning)
        // The frame changes once, to the panel frame, before the first flight frame; no shadow during flight.
        let panelFrame = window.frame
        #expect(panelFrame.size == deck.panel.size && panelFrame.contains(hudFrame) && !window.hasShadow,
                "\(panelFrame) \(deck.panel.size) hud=\(hudFrame) shadow=\(window.hasShadow)")
        #expect(deck.panel.deck.isFlying && deck.panel.deck.expansion == 0)
        let scene = host.engine.latestScene
        #expect(scene?.viewport.width == Float(panelFrame.width))
        for time in [0.08, 0.16, 0.24] {
            deck.advanceFlight(to: CACurrentMediaTime() + time - Motion.deckExpand)
            #expect(window.frame == panelFrame && !window.hasShadow)
        }
        deck.completeFlight()
        #expect(deck.mode == .expanded && deck.expansion == 1 && window.hasShadow && window.frame == panelFrame)
        #expect(!deck.panel.deck.isFlying && deck.hostingView === host)
        deck.collapse()
        try await waitUntil { deck.isFlightRunning || deck.mode == .compact }
        #expect(window.frame == panelFrame && !window.hasShadow)
        deck.completeFlight()
        #expect(deck.mode == .compact && window.frame == hudFrame && window.hasShadow && deck.hostingView === host,
                "\(deck.mode) \(window.frame) vs \(hudFrame)")
    }

    @MainActor @Test func sharedElementFlightRendersBetweenLiveEndpoints() throws {
        let sampleScreen = try PanelFixtures.screen()
        let panelData = PanelData(sampleScreen)
        let panelSize = CGSize(width: S.panelWidth, height: S.panelHeight)
        let panelStreams = SwiftalPanelChartStreams(sampleScreen)
        let viewport = Size2D(width: Float(panelSize.width), height: Float(panelSize.height))
        let mainView = SwiftalMainPanelView(state: SwiftalPanelState(data: panelData, size: panelSize, standalone: true),
                                            streams: panelStreams)
        let mainScene = SwiftalEngine(root: mainView, viewport: viewport).buildSceneSync()
        let targets = MorphTargets.extract(from: mainScene, panelSize: panelSize)
        #expect(targets.metricRects.count == MetricID.allCases.count)
        #expect(targets.schematicRect.width > 60 && targets.gaugeRect.height > 100)

        let hudPres = project(sampleScreen)
        let hudSize = hudPres.estimatedSize()
        let screenBounds = CGRect(x: 0, y: 40, width: 1440, height: 900)
        let hudFrame = OverlayPlacement.frame(size: hudSize, corner: .bottomRight, offset: .zero, visibleFrame: screenBounds)
        let panelFrame = OverlayPanelPlacement.morphFrame(for: panelSize, over: hudFrame, corner: .bottomRight, visibleFrame: screenBounds)
        let hudRect = HUDElementGeometry.hudRectInPanel(hudFrame: hudFrame, panelFrame: panelFrame)

        var morphState = SwiftalMorphState(hud: hudPres, panel: panelData, theme: Theme(), corner: .bottomRight,
                                           hudRectInPanel: hudRect, targets: targets, fanRotors: [],
                                           selectedMetric: .cpu, progress: 0)
        // The single bezel starts on the HUD rect and ends on the panel bounds (radius HUD → 12).
        #expect(morphState.bezel().rect == hudRect && morphState.bezel().cornerRadius == 16)
        #expect(morphState.bezel(at: 1).rect == morphState.panelBounds && morphState.bezel(at: 1).cornerRadius == 12)
        // Non-shared chrome stays hidden until 0.58 (after moving cards clear the mode buttons) and is fully in at 0.94.
        #expect(morphState.chromeAlpha(at: 0.58) == 0 && morphState.chromeAlpha(at: 0.94) == 1)
        let atStart = try SwiftalSnapshot.render(root: SwiftalMorphView(state: morphState), viewport: targets.panelSize, clearColor: .clear)
        morphState.progress = 0.5
        let atMid = try SwiftalSnapshot.render(root: SwiftalMorphView(state: morphState), viewport: targets.panelSize, clearColor: .clear)
        morphState.progress = 1
        let atEnd = try SwiftalSnapshot.render(root: SwiftalMorphView(state: morphState), viewport: targets.panelSize, clearColor: .clear)
        #expect(atStart.metrics.primitiveCount > 0 && atMid.metrics.primitiveCount > 0 && atEnd.metrics.primitiveCount > 0)
        #expect(atEnd.metrics.glyphCount > atStart.metrics.glyphCount)
        let startData = try #require(atStart.image.dataProvider?.data) as Data
        let midData = try #require(atMid.image.dataProvider?.data) as Data
        let endData = try #require(atEnd.image.dataProvider?.data) as Data
        #expect(startData != midData && midData != endData)

        // The one deck view is exactly the HUD at 0 and exactly the panel at 1.
        let hudState = SwiftalOverlayState(presentation: hudPres, theme: Theme())
        let compact = SwiftalEngine(root: SwiftalDeckView(layer: SwiftalDeckLayer(expansion: 0, hud: hudState), panel: nil),
                                    viewport: hudState.viewport).buildSceneSync()
        let hudOnly = SwiftalEngine(root: SwiftalOverlayHUDView(state: hudState), viewport: hudState.viewport).buildSceneSync()
        #expect(compact.textRuns.map(\.text) == hudOnly.textRuns.map(\.text))
        #expect(compact.textRuns.map(\.frame) == hudOnly.textRuns.map(\.frame))
        let settled = SwiftalEngine(root: SwiftalDeckView(layer: SwiftalDeckLayer(), panel: mainView), viewport: viewport)
            .buildSceneSync()
        #expect(settled.textRuns.map(\.text) == mainScene.textRuns.map(\.text))
        #expect(settled.textRuns.map(\.frame) == mainScene.textRuns.map(\.frame))
        #expect(settled.accessibilityNodes.map(\.identifier) == mainScene.accessibilityNodes.map(\.identifier))
    }

    @MainActor @Test func hundredMenuBarCyclesWithHUDOffRetainZeroGPUBytes() async throws {
        try await SharedGPUBaseline.exclusive {
            let fixture = try DeckFixture(options: OverlayHUDOptions())
            defer { fixture.tearDown() }
            let window = TestHUDPanel()
            let deck = DeckHost(model: fixture.model, theme: Theme(options: .init(reduceMotion: true)), window: window)
            deck.restore()
            defer { deck.hide(); window.orderOut(nil) }
            #expect(deck.mode == .hidden && deck.hostingView == nil && !window.isVisible)
            let context = try SwiftalMetalContext.shared()
            func bytes(_ s: MetalResourceSnapshot) -> [Int] {
                [s.activeRendererCount, s.atlasBytes, s.depthTextureBytes, s.meshBufferBytes]
            }
            // Parallel suites may still be releasing their own surfaces: wait for the whole context to go idle.
            try await waitUntil(seconds: 15) { bytes(context.resourceSnapshot()) == [0, 0, 0, 0] }
            for _ in 0..<100 {
                // Yield between synchronous open/close bursts so timing-sensitive parallel suites keep their turns.
                try await Task.sleep(for: .milliseconds(10))
                weak var retired: SwiftalHostView?
                try autoreleasepool {
                    deck.toggle(statusItemFrame: nil, screen: nil)
                    #expect(deck.mode == .expanded && deck.origin == .menuBar && window.isVisible && deck.expansion == 1)
                    let host = try #require(deck.hostingView)
                    retired = host
                    #expect(deck.panel.isExposed && host.window === window)
                    _ = host.engine.buildSceneSync()
                    deck.toggle(statusItemFrame: nil, screen: nil)
                    #expect(deck.mode == .hidden && !window.isVisible && deck.hostingView == nil && !deck.panel.isExposed)
                }
                try await waitUntil(seconds: 10) { retired == nil && bytes(context.resourceSnapshot()) == [0, 0, 0, 0] }
            }
            let settled = context.resourceSnapshot()
            #expect(settled.activeRendererCount == 0 && settled.depthTextureBytes == 0)
            #expect(settled.meshBufferBytes == 0 && settled.atlasBytes == 0)
            print("100 hidden-deck cycles with the HUD off: renderers \(settled.activeRendererCount), depth "
                  + "\(settled.depthTextureBytes) B, mesh \(settled.meshBufferBytes) B, atlas \(settled.atlasBytes) B")
        }
    }

    @MainActor @Test func swiftalHUDUsesBundledFontsClearCornersAndOneOpenPanelHitRegion() throws {
        // SwiftPM runs tests from an xctest bundle beside the app resource bundle.
        if PanelFonts.shared.bundle == nil {
            let directory = Bundle(for: DeckHost.self).bundleURL.deletingLastPathComponent()
            let bundle = try #require(Bundle(url: directory.appendingPathComponent("Cydeck_CydeckMenu.bundle")))
            _ = PanelFonts(bundle: bundle)
        }
        for style in OverlayStyle.allCases {
            var screen = try PanelFixtures.screen()
            screen.overlayOptions.style = style
            let p = OverlayPresentation(screen: screen, agentActiveRecently: true, options: .init())
            let state = SwiftalOverlayState(presentation: p, theme: Theme())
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
            #expect(scene.hitRegions.count == 1 && button.width == state.viewport.width && button.height == state.viewport.height)
            #expect(engine.handleTap(at: Point2D(x: 10, y: 10)))
            #expect(engine.handleTap(at: Point2D(x: button.midX, y: button.midY)))
            #expect(taps.value == 2)
        }
    }

    @MainActor @Test func swiftalCRTChangesGPUFramesWithoutLayout() async throws {
        let p = OverlayPresentation(screen: try PanelFixtures.cyberpsychosisScreen(),
                                    agentActiveRecently: true, options: .init())
        let state = SwiftalOverlayState(presentation: p, theme: Theme())
        let host = try SwiftalHostView(root: SwiftalOverlayHUDView(state: state), clearColor: .clear)
        host.frame.size = p.estimatedSize()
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
        let host = DeckHost(model: model, theme: Theme(), window: panel)
        for _ in 0..<40 where model.screen.sample == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        host.restore()
        defer { host.hide(); panel.orderOut(nil) }

        let view = try #require(host.hostingView)
        await view.engine.waitUntilIdle()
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
        #expect(host.isMotionRunning)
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
        #expect(host.transition == .powerOff && panel.isVisible)
        model.setOverlayOptions(saved)
        #expect(host.transition == .powerOn)
        await view.engine.waitUntilIdle()
        let reopened = view.engine.layoutPassCount
        try await Task.sleep(for: .seconds(CRTMath.turnOnDuration / 2))
        #expect(panel.isVisible && host.transition == .powerOn)
        for _ in 0..<100 where host.transition == .powerOn {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(panel.isVisible && host.transition == nil)
        #expect(host.hostingView === view && view.window === panel)
        #expect(view.engine.layoutPassCount == reopened)
        let live = view.resourceSnapshot()
        #expect(live.intermediateTextureBytes > 0 && live.geometryBufferBytes > 0 && live.glyphBufferBytes > 0)
        model.setOverlayOptions(OverlayHUDOptions())
        #expect(host.isMotionRunning && host.transition == .powerOff)
        for _ in 0..<100 where panel.isVisible {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(view.engine.layoutPassCount == reopened)
        #expect(!panel.isVisible && !host.isMotionRunning)

        #expect(host.hostingView == nil && host.mode == .hidden)
        try await waitForPurge(view)
        model.setOverlayOptions(saved)
        let replacement = try #require(host.hostingView)
        #expect(replacement !== view && replacement.window === panel)
        host.settings(Theme(options: .init(reduceMotion: true)))
        await replacement.engine.waitUntilIdle()
        #expect(host.transition == nil && !host.isMotionRunning)
        #expect(!replacement.metalView.renderer.isAnimating)
        host.settings(Theme())
        model.setOverlayOptions(OverlayHUDOptions())
        #expect(host.transition == .powerOff)
        host.settings(Theme(options: .init(reduceMotion: true)))
        #expect(host.transition == nil && !panel.isVisible && host.hostingView == nil)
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
        #expect(bank.rotors.count == 2 && bank.rotors.allSatisfy { $0.rate < 0 })
        let angleBefore = bank.rotors[0].radians(at: 12.5)
        screen.sample?.sensors?.fans[0].rpm = 4500
        let ramped = CutawayReadings(screen, strain: SystemStrain(screen.sample), options: .init())
        bank.update(fanCount: 2, readings: ramped, allowMotion: true, at: 12.5)
        let angleAfter = bank.rotors[0].radians(at: 12.5)
        #expect(abs(angleBefore - angleAfter) < 1e-4, "rebasing RPM keeps fan phase continuous")
        bank.freeze(at: 13.0)
        #expect(!bank.isSpinning)
    }

    @MainActor @Test func hoverExpandAndAutoCollapseRespectSurfaceLock() async throws {
        let fixture = try DeckFixture(options: OverlayHUDOptions(isEnabled: true, style: .xray, surfaceLock: .auto))
        defer { fixture.tearDown() }
        let window = TestHUDPanel()
        let deck = DeckHost(model: fixture.model, theme: Theme(options: .init(reduceMotion: true)), window: window)
        var pointer = CGPoint(x: -5000, y: -5000)
        var buttons = 0
        deck.currentPointer = { pointer }
        deck.pointerButtons = { buttons }
        deck.hoverExpandDelay = .milliseconds(45)
        deck.autoCollapseDelay = .milliseconds(55)
        deck.restore()
        defer { deck.hide(); window.orderOut(nil) }
        #expect(deck.mode == .compact)

        let hudCenter = CGPoint(x: window.frame.midX, y: window.frame.midY)
        let outside = CGPoint(x: window.frame.minX - 600, y: window.frame.minY - 600)

        // 1. Leaving before hoverExpandDelay cancels hover-expand.
        pointer = hudCenter
        deck.handlePointerMoved(pointer)
        #expect(deck.isHoverExpandPending)
        pointer = outside
        deck.handlePointerMoved(pointer)
        #expect(!deck.isHoverExpandPending)
        try await Task.sleep(for: .milliseconds(70))
        #expect(deck.mode == .compact)

        // 2. Pressing a mouse button over the HUD does not hover-expand.
        buttons = 1
        pointer = hudCenter
        deck.handlePointerMoved(pointer)
        #expect(!deck.isHoverExpandPending)
        buttons = 0

        // A pending hover is cancelled immediately, even before the cube is visible.
        var takeovers = 0
        deck.onUpdateTakeover = { takeovers += 1 }
        deck.handlePointerMoved(pointer)
        #expect(deck.isHoverExpandPending)
        deck.panel.softwareUpdate = .init(phase: .available, release: nil)
        deck.handlePointerMoved(pointer)
        #expect(!deck.isHoverExpandPending && takeovers == 1)
        deck.panel.softwareUpdate = nil

        // 3. Steady hover in `.auto` expands the unified deck.
        deck.handlePointerMoved(pointer)
        #expect(deck.isHoverExpandPending)
        try await waitUntil { deck.mode == .expanded }
        #expect(!deck.isAutoCollapsePending)

        // 4. Moving outside starts auto-collapse; re-entering cancels it.
        pointer = outside
        deck.handlePointerMoved(pointer)
        #expect(deck.isAutoCollapsePending)
        pointer = CGPoint(x: window.frame.midX, y: window.frame.midY)
        deck.handlePointerMoved(pointer)
        #expect(!deck.isAutoCollapsePending)
        try await Task.sleep(for: .milliseconds(80))
        #expect(deck.mode == .expanded)

        pointer = outside
        deck.handlePointerMoved(pointer)
        #expect(deck.isAutoCollapsePending)
        deck.panel.softwareUpdate = .init(phase: .verifying, release: nil)
        deck.panel.softwareUpdate = .init(phase: .ready, release: nil)
        window.performClose(nil)
        deck.panel.handleEscape()
        deck.toggle(statusItemFrame: nil, screen: nil)
        deck.handlePointerMoved(pointer)
        #expect(!deck.isAutoCollapsePending && deck.mode == .expanded && takeovers == 2)
        deck.panel.softwareUpdate = nil

        // 5. Open CFG sheet suppresses auto-collapse even when pointer leaves.
        deck.panel.toggleSettings()
        #expect(deck.panel.isSettingsSheetOpen)
        pointer = outside
        deck.handlePointerMoved(pointer)
        #expect(!deck.isAutoCollapsePending)
        try await Task.sleep(for: .milliseconds(80))
        #expect(deck.mode == .expanded)
        deck.panel.toggleSettings()
        #expect(!deck.panel.isSettingsSheetOpen)

        // 6. Moving outside with CFG closed auto-collapses back to the compact HUD.
        deck.handlePointerMoved(pointer)
        #expect(deck.isAutoCollapsePending)
        try await waitUntil { deck.mode == .compact }

        // 7. Manual collapse requires pointer exit before hover can re-expand.
        pointer = CGPoint(x: window.frame.midX, y: window.frame.midY)
        deck.expand()
        #expect(deck.mode == .expanded)
        deck.collapse(manual: true)
        #expect(deck.mode == .compact)
        deck.handlePointerMoved(pointer)
        #expect(!deck.isHoverExpandPending)
        try await Task.sleep(for: .milliseconds(70))
        #expect(deck.mode == .compact)
        pointer = outside
        deck.handlePointerMoved(pointer)
        pointer = CGPoint(x: window.frame.midX, y: window.frame.midY)
        deck.handlePointerMoved(pointer)
        try await waitUntil { deck.mode == .expanded }

        // 8. `.panel` lock pins the deck open (no auto-collapse on pointer leave).
        var opts = fixture.model.overlayOptions
        opts.surfaceLock = .panel
        fixture.model.setOverlayOptions(opts)
        pointer = outside
        deck.handlePointerMoved(pointer)
        #expect(!deck.isAutoCollapsePending)
        try await Task.sleep(for: .milliseconds(80))
        #expect(deck.mode == .expanded)

        // 9. `.hud` lock blocks hover-expand, but manual expand still auto-collapses when pointer leaves.
        deck.collapse(manual: true)
        #expect(deck.mode == .compact)
        opts.surfaceLock = .hud
        fixture.model.setOverlayOptions(opts)
        pointer = outside
        deck.handlePointerMoved(pointer)
        pointer = CGPoint(x: window.frame.midX, y: window.frame.midY)
        deck.handlePointerMoved(pointer)
        #expect(!deck.isHoverExpandPending)
        try await Task.sleep(for: .milliseconds(70))
        #expect(deck.mode == .compact)
        deck.expand()
        #expect(deck.mode == .expanded)
        pointer = outside
        deck.handlePointerMoved(pointer)
        try await waitUntil { deck.mode == .compact }

        // 10. Switching from `.hud` to `.panel` expands immediately.
        opts.surfaceLock = .panel
        fixture.model.setOverlayOptions(opts)
        #expect(deck.mode == .expanded)
    }

    @MainActor @Test func panelLockRestoresExpandedAndQuickPinTogglesSurfaceLock() async throws {
        let fixture = try DeckFixture(options: OverlayHUDOptions(isEnabled: true, style: .xray, surfaceLock: .panel))
        defer { fixture.tearDown() }
        let window = TestHUDPanel()
        let deck = DeckHost(model: fixture.model, theme: Theme(options: .init(reduceMotion: true)), window: window)
        deck.restore()
        defer { deck.hide(); window.orderOut(nil) }
        #expect(deck.mode == .expanded && deck.expansion == 1)

        // Live header quick-pin button toggles `.panel` -> `.auto` -> `.panel`.
        let host = try #require(deck.hostingView)
        func pressPin() async throws {
            await host.engine.waitUntilIdle()
            let children = try #require(host.metalView.accessibilityChildren() as? [NSAccessibilityElement])
            let element = try #require(children.first { $0.accessibilityIdentifier() == "panel.pin" })
            try #require(element.accessibilityPerformPress())
        }
        let pinnedScene = host.engine.buildSceneSync()
        let pinNode = try #require(pinnedScene.accessibilityNodes.first { $0.identifier == "panel.pin" })
        #expect(pinNode.isSelected)
        try await pressPin()
        try await waitUntil { fixture.model.overlayOptions.surfaceLock == .auto }
        await host.engine.waitUntilIdle()
        let unpinnedScene = host.engine.buildSceneSync()
        let unpinnedNode = try #require(unpinnedScene.accessibilityNodes.first { $0.identifier == "panel.pin" })
        #expect(!unpinnedNode.isSelected)
        try await pressPin()
        try await waitUntil { fixture.model.overlayOptions.surfaceLock == .panel }

        // When HUD is disabled, `panel.pin` is hidden.
        var disabled = try PanelFixtures.screen()
        disabled.overlayOptions.isEnabled = false
        let actions = SwiftalPanelActions(onClose: {})
        let noHudState = SwiftalPanelState(data: PanelData(disabled), size: CGSize(width: S.panelWidth, height: S.panelHeight),
                                           standalone: true)
        let noHudScene = SwiftalEngine(root: SwiftalMainPanelView(state: noHudState, actions: actions, streams: .init(disabled)),
                                       viewport: .init(width: Float(S.panelWidth), height: Float(S.panelHeight))).buildSceneSync()
        #expect(!noHudScene.accessibilityNodes.contains { $0.identifier == "panel.pin" })
    }

    @MainActor @Test func hoverBloomSwellsWithoutLayoutAndHandsOffSmoothlyWithoutDoubleEasing() async throws {
        // 1. Single easing & zero-jump landing clip & collapse frame-0 isFlying.
        let sampleScreen = try PanelFixtures.screen()
        let panelData = PanelData(sampleScreen)
        let panelSize = CGSize(width: S.panelWidth, height: S.panelHeight)
        let targets = MorphTargets.extract(from: nil, panelSize: panelSize)
        let hudPres = project(sampleScreen)
        let hudRect = Rect2D(x: 130, y: 672, width: 250, height: 88)
        let morph = SwiftalMorphState(hud: hudPres, panel: panelData, theme: Theme(), corner: .bottomRight,
                                      hudRectInPanel: hudRect, targets: targets, fanRotors: [])
        #expect(SwiftalMorphState.geometry(0.5) == 0.5, "geometry must stay linear in expansion (no double easing)")
        #expect(morph.panelClip(at: 1) == morph.panelBounds, "panel clip must converge to exact panel bounds at landing")
        let collapseStart = SwiftalDeckLayer(expansion: 1, hud: SwiftalOverlayState(presentation: hudPres, theme: Theme()),
                                             hudRectInPanel: hudRect, corner: .bottomRight, targets: targets)
        #expect(collapseStart.isFlying, "collapse frame 0 (expansion == 1) must enter flight immediately")

        // 2. Live hover-bloom swells anchored on the corner with zero Swiftal layout passes, springs back on exit,
        //    and hands off from the swollen rect directly into the unified bezel flight.
        let fixture = try DeckFixture(options: OverlayHUDOptions(isEnabled: true, style: .xray, surfaceLock: .auto))
        defer { fixture.tearDown() }
        try await waitUntil { fixture.model.screen.sample != nil }
        let window = TestHUDPanel()
        let deck = DeckHost(model: fixture.model, theme: Theme(), window: window)
        var pointer = CGPoint(x: -5000, y: -5000)
        deck.currentPointer = { pointer }
        deck.pointerButtons = { 0 }
        deck.hoverExpandDelay = .milliseconds(500)
        deck.restore()
        defer { deck.hide(); window.orderOut(nil) }
        let host = try #require(deck.hostingView)
        await host.engine.waitUntilIdle()
        let restFrame = window.frame
        let layoutBefore = host.engine.layoutPassCount

        pointer = CGPoint(x: restFrame.midX, y: restFrame.midY)
        deck.handlePointerMoved(pointer)
        #expect(deck.isHoverExpandPending && deck.isBloomAnimating)
        let bloomStart = CACurrentMediaTime()
        for dt in [0.1, 0.25, 0.4, 0.5] {
            deck.advanceBloom(to: bloomStart + dt)
        }
        await host.engine.waitUntilIdle()
        #expect(abs(deck.bloomScale - DeckHost.maxBloomScale) < 1e-4)
        #expect(window.frame.width > restFrame.width + 10)
        #expect(abs(window.frame.maxX - restFrame.maxX) < 1 && abs(window.frame.minY - restFrame.minY) < 1)
        #expect(host.engine.layoutPassCount == layoutBefore, "hover bloom must cost zero layout passes")

        // Leaving early cancels dwell and animates bloom smoothly back to 1.0x.
        pointer = CGPoint(x: restFrame.minX - 400, y: restFrame.minY - 400)
        deck.handlePointerMoved(pointer)
        #expect(!deck.isHoverExpandPending && deck.isBloomAnimating)
        deck.advanceBloom(to: CACurrentMediaTime() + 0.2)
        #expect(deck.bloomScale == 1 && window.frame == restFrame && !deck.isBloomAnimating)

        // Hover again to full bloom and expand: `hudRectInPanel` uses the rest HUD rect while `host.layer` carries
        // the corner-anchored 1.07x scale across the resize boundary (zero 1-frame unscale flash), settling to 1.0x.
        pointer = CGPoint(x: restFrame.midX, y: restFrame.midY)
        deck.handlePointerMoved(pointer)
        deck.advanceBloom(to: CACurrentMediaTime() + 0.5)
        let swollenScale = deck.bloomScale
        deck.expand()
        #expect(deck.mode == .expanding && deck.panel.deck.isFlying && deck.bloomScale == 1)
        #expect(abs(CGFloat(deck.panel.deck.hudRectInPanel.width) - restFrame.width) < 1)
        #expect(abs((host.layer?.transform.m11 ?? 0) - swollenScale) < 1e-4)
        deck.completeFlight()
        #expect(deck.mode == .expanded)
        #expect(CATransform3DIsIdentity(host.layer?.transform ?? CATransform3DIdentity))

        // Collapse enters flight immediately at expansion == 1 with isFlying == true.
        deck.collapse()
        try await waitUntil { deck.isFlightRunning }
        #expect(deck.panel.deck.isFlying)
        deck.completeFlight()
        #expect(deck.mode == .compact && window.frame == restFrame)

        // P0: Metal layer contentsGravity stays corner-pinned (never `.resize`) to eliminate 1-frame resize stretch/squash.
        #expect(host.metalView.layer?.contentsGravity == .bottomRight)
        #expect(host.metalView.layer?.masksToBounds == true)

        // P1: Edge-safe clip excludes the footer band on topRight until the bezel covers it, and converges at t = 1.
        let topRightHUD = Rect2D(x: 52, y: 0, width: 328, height: 88)
        let topRightMorph = SwiftalMorphState(hud: hudPres, panel: panelData, theme: Theme(), corner: .topRight,
                                              hudRectInPanel: topRightHUD, targets: targets, fanRotors: [])
        let midClip = topRightMorph.panelClip(at: 0.75)
        let footerTop = Float(panelSize.height) - Float(S.sectionGap + S.buttonHeight + S.panelInset)
        #expect(midClip.maxY <= footerTop + 0.5, "footer must never be horizontally sliced mid-flight")
        #expect(topRightMorph.panelClip(at: 1) == topRightMorph.panelBounds)

        // P1: Cross-board NET flight arcs cleanly below the schematic midpoint while crossing center.
        let netStart = Rect2D(x: 320, y: 8, width: 46, height: 38)
        let netTarget = try #require(targets.metricRects[.network])
        let netMid = SwiftalMorphView.cardFlightRect(start: netStart, target: netTarget, row: 2,
                                                     schematic: targets.schematicRect, t: 0.52)
        #expect(netMid.midY > targets.schematicRect.maxY, "NET must arc cleanly below the schematic board")
    }
}
