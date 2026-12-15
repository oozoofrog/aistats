import AppKit
import simd
import Combine
import CydeckCore
import Swiftal
import Testing
@testable import CydeckMenu

/// 2.5D optical depth (`Viewport3D` / `Surface3D` / camera parallax only, zero `Mesh3D`), the INTERNAL ↔
/// IMPLANTS target-core fold / aperture choreography, and the single HUD ↔ Panel bezel.
@MainActor
@Suite struct SpatialDepthTests {
    private static let widths: [CGFloat] = [320, 380]
    private static let samples: [Float] = stride(from: 0, through: 1, by: 0.01).map { Float($0) }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition(), sourceLocation: sourceLocation)
    }

    private static func near(_ a: Rect2D, _ b: Rect2D, _ tolerance: Float = 0.01) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    private static func overlaps(_ a: Rect2D, _ b: Rect2D, tolerance: Float = 0.25) -> Bool {
        a.x + tolerance < b.maxX && b.x + tolerance < a.maxX && a.y + tolerance < b.maxY && b.y + tolerance < a.maxY
    }

    private func state(_ screen: ScreenSnapshot, width: CGFloat = S.panelWidth, blend: Float = 0,
                       options: DisplayOptions = .init()) -> SwiftalPanelState {
        var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: width, height: S.panelHeight),
                                      anatomyMode: blend >= 0.5 ? .implants : .internal, selectedImplant: .dock,
                                      implantBlend: blend, bezelless: true)
        state.theme = Theme(options: options)
        state.pinnedPhase = 0
        return state
    }

    // MARK: Choreography

    @Test func choreographyHitsTheSpecifiedDepthsTimingAndReduceMotionSnap() {
        #expect((0.42...0.52).contains(Motion.implantBlend))
        #expect(PanelTransitionChannel.implantBlend.duration == Motion.implantBlend)
        let rest = AnatomyChoreography(0), docked = AnatomyChoreography(1)
        #expect(rest.coreZ == -12 && docked.coreZ == -86)
        #expect(rest.coreBrightness == 1 && abs(docked.coreBrightness - 0.64) < 1e-6)
        #expect(rest.coreScale == 1 && abs(docked.coreScale - 0.94) < 1e-6)
        #expect(AnatomyChoreography(0.22).internalContent == 0 && AnatomyChoreography(0.45).fold == 1)
        for t in Self.samples {
            let p = AnatomyChoreography(t)
            if t < 0.34 || t > 0.50 { #expect(p.seatLock == 0) }
            if t < 0.06 { #expect(p.recess == 0) }
            if t < 0.36 { #expect(p.bus == 0) }
            // The folding cards are gone before the implant cards start to expand.
            #expect(p.cardFrame == 0 || p.implantExpand == 0)
        }
        // Parallax per depth at the ±32 pt limit (D = 917.4 pt for the 760 pt panel at 45°).
        let d = PanelSpatial.distance(panelHeight: Float(S.panelHeight))
        #expect(abs(d - 917.4) < 0.5)
        #expect(abs(PanelSpatial.parallaxShift(z: PanelSpatial.gridZ, offset: 32, distance: d) - 1.2) < 0.1)
        #expect(abs(PanelSpatial.parallaxShift(z: -12, offset: 32, distance: d) - 0.41) < 0.05)
        #expect(abs(PanelSpatial.parallaxShift(z: -86, offset: 32, distance: d) - 2.74) < 0.1)
        // Process tab elevation lands exactly on identity.
        #expect(PanelSpatial.processTransform(reveal: 1) == .identity)
        let hidden = PanelSpatial.processTransform(reveal: 0)
        #expect(hidden.translation.z == PanelSpatial.processZ && hidden.depthBrightness == PanelSpatial.processBrightness)
    }

    @Test func targetCoreFoldStartsOnEachSlotLandsOnItsOwnDieAndNeverOverlaps() {
        for formFactor in MacFormFactor.allCases {
            let layout = MacAnatomyLayout(formFactor)
            for width in Self.widths {
                let geo = AnatomyStageGeometry(layout: layout, width: Float(width - 2 * S.panelInset))
                let ids = MetricID.left + MetricID.right
                let start = AnatomyChoreography(0.0001)
                for id in ids {
                    let die = geo.die(id)
                    guard die.width > 0 else { continue }
                    // Pixel-exact start: the folding card, projected by the recessing plane, covers its slot.
                    #expect(Self.near(geo.project(geo.foldRect(id, start), k: start.coreScale), geo.slot(id), 0.05),
                            "\(formFactor) \(width) \(id)")
                    #expect(Self.near(geo.foldRect(id, AnatomyChoreography(AnatomyChoreography.foldEnd)), die),
                            "\(formFactor) \(width) \(id)")
                }
                for t in Self.samples where t > 0 && t < 0.52 {
                    let p = AnatomyChoreography(t)
                    let rects = ids.filter { geo.die($0).width > 0 }.map { geo.foldRect($0, p) }
                    for i in rects.indices {
                        for j in rects.indices where j > i {
                            #expect(!Self.overlaps(rects[i], rects[j]), "\(formFactor) \(width) t=\(t) \(i)/\(j)")
                        }
                    }
                }
                // The aperture always surrounds the recessed chassis inside the cutaway column.
                for t in Self.samples {
                    let r = geo.aperture(k: AnatomyChoreography(t).coreScale)
                    #expect(r.x >= geo.schematic.x - 3 && r.maxX <= geo.schematic.maxX + 3)
                }
                // Each bus lane leaves the slot's inner edge and ends on its own port LED.
                for slot in ImplantSlotID.left + ImplantSlotID.right {
                    let route = geo.busRoute(slot, k: 0.94)
                    let led = geo.project(geo.led(slot), k: 0.94)
                    #expect(route.count >= 3)
                    #expect(abs((route.last ?? .zero).x - led.x) < 0.01)
                    for (a, b) in zip(route, route.dropFirst()) {
                        let d = simd_abs(b - a)
                        // Orthogonal runs or 45° chamfers only.
                        #expect(d.x < 0.01 || d.y < 0.01 || abs(d.x - d.y) < 0.01, "\(formFactor) \(width) \(slot)")
                    }
                }
            }
        }
    }

    // MARK: Scene structure

    @Test func spatialPanelUsesOnlyViewportsSurfacesAndCamerasWithZeroMeshes() throws {
        let screen = try PanelFixtures.processScreen()
        for blend: Float in [0, 0.22, 0.42, 1] {
            var state = state(screen, blend: blend)
            // The process plane exists only while a tab rises (settled it is flat scroll content).
            state.transitions.processTabReveal = blend == 1 ? 1 : 0.5
            let scene = SwiftalEngine(root: SwiftalMainPanelView(state: state, streams: .init(screen)),
                                      viewport: Size2D(width: Float(state.size.width), height: Float(state.size.height)))
                .buildSceneSync()
            #expect(scene.meshes3D.isEmpty)
            #expect(Set(scene.viewports3D.map(\.id)) == [PanelSpatial.viewportID, PanelSpatial.stageViewportID])
            #expect(scene.viewports3D.allSatisfy { $0.depthBuffer == .automatic })
            let layers = Set(scene.spatialLayers.map(\.id))
            #expect(layers.isSuperset(of: [PanelSpatial.gridLayer, PanelSpatial.coreLayer]))
            // Z0 is the only mounted stratum: no process plane, no rising stratum plane at rest.
            #expect(!layers.contains(PanelSpatial.processLayer) && !layers.contains(PanelSpatial.stratumLayer))
            // The process tab body rises on `Z1 PROC` (which mounts no anatomy stage viewport).
            state.stratum = .processes
            let process = SwiftalEngine(root: SwiftalMainPanelView(state: state, streams: .init(screen)),
                                        viewport: Size2D(width: Float(state.size.width), height: Float(state.size.height)))
                .buildSceneSync()
            #expect(process.meshes3D.isEmpty)
            #expect(Set(process.viewports3D.map(\.id)) == [PanelSpatial.viewportID])
            let processLayers = Set(process.spatialLayers.map(\.id))
            #expect(processLayers.contains(PanelSpatial.processLayer) == (blend != 1))
            #expect(!processLayers.contains(PanelSpatial.coreLayer))
        }
    }

    @Test func seatLockPulseIsOmittedUnderReduceMotionAndFlatUnderIncreaseContrast() throws {
        let screen = try PanelFixtures.screen(formFactor: .macBookPro)
        let displayed = MetricID.allCases.filter { PanelData(screen).display($0) != nil }.count
        func outlines(_ options: DisplayOptions) -> [RenderPrimitive] {
            let state = state(screen, blend: 0.42, options: options)
            let scene = SwiftalEngine(root: SwiftalMainPanelView(state: state, streams: .init(screen)),
                                      viewport: Size2D(width: Float(state.size.width), height: Float(state.size.height)))
                .buildSceneSync()
            return scene.primitives.filter { $0.kind == .roundedRect && $0.cornerRadius == 1 && $0.fill.a == 0 && $0.borderWidth > 0 }
        }
        let normal = outlines(.init()), reduced = outlines(.init(reduceMotion: true))
        #expect(normal.count - reduced.count == displayed)
        #expect(normal.filter { $0.borderWidth == 1 }.count - reduced.filter { $0.borderWidth == 1 }.count == displayed)
        let contrast = outlines(.init(increaseContrast: true))
        #expect(contrast.filter { $0.borderWidth == 2 && $0.borderColor == Ink.text.rgba }.count == displayed)
    }

    // MARK: Aperture

    @Test func recessedCoreApertureClicksBackToInternalWithAccessibleHelp() async throws {
        let context = try SwiftalMetalContext.shared()
        let screen = try PanelFixtures.screen(formFactor: .macMini)
        for language in ["en", "ko"] {
            let toggled = Signal<[AnatomyMode]>([])
            let actions = SwiftalPanelActions(onSelectAnatomyMode: { mode in toggled.update { $0.append(mode) } })
            var implants = state(screen, blend: 1)
            implants.language = L10n.Language(language)
            let host = try SwiftalHostView(root: SwiftalMainPanelView(state: implants, actions: actions,
                                                                      streams: .init(screen)), context: context)
            host.frame.size = implants.size
            await host.engine.waitUntilIdle()
            let scene = try #require(host.engine.latestScene)
            let core = try #require(scene.accessibilityNodes.first { $0.identifier == "anatomy.core" })
            #expect(core.role == .button)
            #expect(core.label == L10n.withLocale(language) { L10n.text("anatomy.coreReturn") })
            #expect(core.help == L10n.withLocale(language) { L10n.text("anatomy.coreReturnHelp") })
            let center = Point2D(x: core.frame.midX, y: core.frame.midY)
            #expect(host.engine.hitRegion(at: center)?.cursor == .pointingHand)
            #expect(host.engine.handleTap(at: center))
            #expect(toggled.value == [.internal])
            // INTERNAL has no aperture target.
            let internalScene = SwiftalEngine(root: SwiftalMainPanelView(state: state(screen), streams: .init(screen)),
                                              viewport: Size2D(width: Float(S.panelWidth), height: Float(S.panelHeight)))
                .buildSceneSync()
            #expect(!internalScene.accessibilityNodes.contains { $0.identifier == "anatomy.core" })
        }
    }

    @Test func returnReticleFitsInEnglishAndKoreanAt320And380() throws {
        for language in ["en", "ko"] {
            let title = L10n.withLocale(language) { L10n.text("anatomy.coreReturn") }
            #expect(!title.isEmpty && title != "anatomy.coreReturn")
            for formFactor in MacFormFactor.allCases {
                for width in Self.widths {
                    let geo = AnatomyStageGeometry(layout: MacAnatomyLayout(formFactor), width: Float(width - 2 * S.panelInset))
                    let aperture = geo.aperture(k: PanelSpatial.coreScale.implants)
                    let box = SwiftalMacAnatomySection.reticleBox(geo: geo, aperture: aperture)
                    let font = SwiftalMacAnatomySection.reticleFont(title, width: box.width)
                    let measured = CoreTextMeasurer.shared.measure(title, font: font).width
                    #expect(font.size >= 5.5 && measured <= box.width + 0.5, "\(language) \(width) \(formFactor)")
                    #expect(box.y >= 0 && box.maxY <= aperture.y, "\(language) \(width) \(formFactor)")
                }
            }
        }
    }

    // MARK: Hover parallax

    @Test func hoverParallaxMovesOnlyCamerasAndKeepsHitTestingScrollAndMorphTargets() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(directory: directory)
        let panel = PanelHost(id: "parallax", model: model, theme: Theme(), confirm: { _, _ in })
        // Warnings give `Z0 SYS` scroll room (it fits a 760 pt panel without them).
        let source = CurrentValueSubject<ScreenSnapshot, Never>(try PanelFixtures.screen(warning: true))
        panel.open(on: nil)
        panel.crt.snapOpen()
        panel.attachExposedContent(from: source.eraseToAnyPublisher())
        defer { panel.close() }
        let host = try #require(panel.swiftalHostView)
        await host.engine.waitUntilIdle()
        let scene = try #require(host.engine.latestScene)
        try #require(scene.scrollOverflow >= 40)
        let cpu = try #require(scene.accessibilityNodes.first { $0.identifier == "metric.cpu" })
        let probe = Point2D(x: cpu.frame.midX, y: cpu.frame.midY)
        let restingHit = host.engine.hitRegion(at: probe)?.nodeID
        let targets = panel.extractMorphTargets()

        let corner = CGPoint(x: panel.size.width, y: 0)
        panel.pointerMoved(corner)
        // `extractMorphTargets` builds a scene synchronously (one pass of its own); measure passes after it.
        #expect(panel.extractMorphTargets() == targets)
        await host.engine.waitUntilIdle()
        let passes = host.engine.layoutPassCount
        let expected = PanelSpatial.parallaxOffset(pointer: corner, in: panel.size)
        #expect(simd_length(expected) > 30 && abs(expected.x) <= 32 && abs(expected.y) <= 32)
        for id in PanelSpatial.parallaxViewports {
            #expect(host.camera(forViewport: id)?.parallaxOffset == expected, "\(id)")
        }
        // Focal UI is pixel-locked: hit-testing, scrolling and the morph handoff targets are unchanged.
        #expect(host.engine.hitRegion(at: probe)?.nodeID == restingHit && restingHit != nil)
        host.scrollBy(deltaY: 40)
        #expect(host.engine.hitRegion(at: Point2D(x: probe.x, y: probe.y - 40))?.nodeID == restingHit)
        host.setScrollOffsetY(0)
        await host.engine.waitUntilIdle()
        #expect(host.engine.layoutPassCount == passes)

        // Exit flies back to zero on the GPU.
        panel.pointerMoved(nil)
        #expect(panel.parallaxOffset == .zero)
        try await eventually { host.camera(forViewport: PanelSpatial.viewportID)?.parallaxOffset == .zero }
        #expect(host.camera(forViewport: PanelSpatial.stageViewportID)?.parallaxOffset == .zero)
        await host.engine.waitUntilIdle()
        #expect(host.engine.layoutPassCount == passes)

        // Hidden (morph handoff) and Reduce Motion reset immediately and ignore the pointer.
        panel.pointerMoved(corner)
        panel.setHideSharedElements(true)
        #expect(host.camera(forViewport: PanelSpatial.viewportID)?.parallaxOffset == .zero)
        panel.pointerMoved(corner)
        #expect(host.camera(forViewport: PanelSpatial.viewportID)?.parallaxOffset == .zero)
        panel.setHideSharedElements(false)
        panel.pointerMoved(corner)
        panel.settings(Theme(options: .init(reduceMotion: true)))
        #expect(host.camera(forViewport: PanelSpatial.viewportID)?.parallaxOffset == .zero)
        panel.pointerMoved(corner)
        for id in PanelSpatial.parallaxViewports {
            #expect(host.camera(forViewport: id)?.parallaxOffset == .zero)
        }
    }

    @Test func risingProcessTabStaysClickableAndLandsOnItsFlatLayout() throws {
        let screen = try PanelFixtures.processScreen()
        let size = Size2D(width: Float(S.panelWidth), height: Float(S.panelHeight))
        func scene(_ reveal: Float) -> RenderScene {
            var s = state(screen)
            s.stratum = .processes
            s.transitions.processTabReveal = reveal
            return SwiftalEngine(root: SwiftalMainPanelView(state: s, streams: .init(screen)), viewport: size).buildSceneSync()
        }
        let settled = scene(1), rising = scene(0.5)
        #expect(!settled.spatialLayers.contains { $0.id == PanelSpatial.processLayer })
        let layer = try #require(rising.spatialLayers.first { $0.id == PanelSpatial.processLayer })
        // Same layout either way: the elevation is a GPU placement, never a relayout of the rows.
        let rows = settled.accessibilityNodes.filter { $0.identifier?.range(of: #"^process\.\d+\."#, options: .regularExpression) != nil }
        let risingRows = rising.accessibilityNodes.filter { $0.identifier?.range(of: #"^process\.\d+\."#, options: .regularExpression) != nil }
        #expect(!rows.isEmpty && rows.map(\.frame) == risingRows.map(\.frame))
        let row = try #require(risingRows.first)
        #expect(rising.spaceChain(row.scrollGroup).contains(layer.groupId))
        let engine = SwiftalEngine(root: SwiftalMainPanelView(state: {
            var s = state(screen)
            s.stratum = .processes
            s.transitions.processTabReveal = 0.5
            return s
        }(), streams: .init(screen)), viewport: size)
        _ = engine.buildSceneSync()
        #expect(engine.hitRegion(at: Point2D(x: row.frame.midX, y: row.frame.midY))?.nodeID == row.id)
    }

    // MARK: Inspector

    @Test func inspectorMorphsInPlaceWithoutAHeightJump() throws {
        let screen = try PanelFixtures.screen(formFactor: .macBookPro)
        let streams = SwiftalPanelChartStreams(screen)
        var base = state(screen)
        let heights = try #require(SwiftalMacAnatomySection.inspectorHeights(state: base, streams: streams))
        base.transitions.inspectorHeights = heights
        func height(_ blend: Float) throws -> Float {
            var s = base
            s.implantBlend = blend
            s.anatomyMode = blend >= 0.5 ? .implants : .internal
            if blend <= 0 || blend >= 1 { s.transitions.inspectorHeights = nil }
            let scene = SwiftalEngine(root: SwiftalMainPanelView(state: s, streams: streams),
                                      viewport: Size2D(width: Float(s.size.width), height: Float(s.size.height)))
                .buildSceneSync()
            return try #require(scene.accessibilityNodes.first { $0.identifier == "metric.inspector" }).frame.height
        }
        let (h0, h1, hStart, hEnd) = (try height(0), try height(1), try height(0.001), try height(0.999))
        #expect(abs(h0 - heights.x) < 0.01 && abs(h1 - heights.y) < 0.01)
        #expect(abs(hStart - heights.x) < 0.5 && abs(hEnd - heights.y) < 0.5)
        var last = try height(0)
        for t: Float in stride(from: 0.05, through: 0.95, by: 0.05).map({ Float($0) }) {
            let h = try height(t)
            #expect(abs(h - last) <= abs(heights.y - heights.x) * 0.2 + 0.5, "t=\(t)")
            last = h
        }
    }

    // MARK: Single HUD ↔ Panel bezel

    private func morphState(bloom: Float) throws -> SwiftalMorphState {
        let screen = try PanelFixtures.screen()
        let panelData = PanelData(screen)
        let panelSize = CGSize(width: S.panelWidth, height: S.panelHeight)
        let main = SwiftalMainPanelView(state: SwiftalPanelState(data: panelData, size: panelSize, standalone: true),
                                        streams: .init(screen))
        let targets = MorphTargets.extract(from: SwiftalEngine(root: main, viewport: Size2D(width: Float(panelSize.width),
                                                                                            height: Float(panelSize.height))).buildSceneSync(),
                                           panelSize: panelSize)
        let hud = OverlayPresentation(screen: screen, agentActiveRecently: false, options: .init())
        let size = hud.estimatedSize(unlocked: false)
        let hudRect = Rect2D(x: Float(panelSize.width - size.width * CGFloat(bloom)) - 4,
                             y: Float(panelSize.height - size.height * CGFloat(bloom)) - 4,
                             width: Float(size.width) * bloom, height: Float(size.height) * bloom)
        return SwiftalMorphState(hud: hud, panel: panelData, theme: Theme(), corner: .bottomRight, hudRectInPanel: hudRect,
                                 targets: targets, fanRotors: [], progress: 0, handoffBloomScale: bloom)
    }

    private static func brackets(_ style: SwiftalBezelFrame.Style) -> [RenderPrimitive] {
        var out = PrimitiveEmitter(bounds: style.rect)
        SwiftalBezelFrame.drawBrackets(&out, style)
        return out.primitives
    }

    private static func contains(_ primitives: [RenderPrimitive], _ expected: [RenderPrimitive]) -> Bool {
        expected.allSatisfy { e in
            primitives.contains { $0.kind == e.kind && $0.fill == e.fill && near($0.frame, e.frame, 0.001) }
        }
    }

    @Test func bezelEndpointsAreTheBloomedHUDAndTheRestingPanel() throws {
        let morph = try morphState(bloom: 1.07)
        let hud = SwiftalBezelFrame.hud(rect: morph.hudRectInPanel, presentation: morph.hud, theme: morph.theme,
                                        bloomScale: 1.07)
        let panel = SwiftalBezelFrame.panel(rect: morph.panelBounds, strain: morph.panel.strain, theme: morph.theme)
        #expect(morph.bezel(at: 0) == hud && morph.bezel(at: 1) == panel)
        #expect(abs(hud.cornerRadius - Float(morph.hud.style.cornerRadius) * 1.07) < 1e-4)
        #expect(hud.bracketInset == 7.5 * 1.07 && hud.bracketArm == 5 * 1.07)
        #expect(panel.cornerRadius == 12 && panel.bracketInset == 9 && panel.bracketArm == 7 && panel.fill == Ink.ground.rgba)
        var lastRadius = hud.cornerRadius
        for t in Self.samples {
            let style = morph.bezel(at: t)
            // The brackets never disappear and the radius moves monotonically between the endpoints.
            #expect(style.bracketArm >= 5 && style.bracketWidth >= 1 && style.rim.a > 0.3)
            #expect((style.cornerRadius - lastRadius) * (panel.cornerRadius - hud.cornerRadius) >= -1e-4)
            lastRadius = style.cornerRadius
            // Backdrop under the panel + veil over it composite to exactly the interpolated fill.
            let layers = morph.fillLayers(at: t)
            #expect(abs(1 - (1 - layers.backdrop) * (1 - layers.veil) - style.fill.a) < 1e-4, "t=\(t)")
        }
        // The morph draws exactly the bloomed HUD rim and brackets at t = 0 and the panel's at t = 1.
        for (t, style) in [(Float(0), hud), (1, panel)] {
            var state = morph
            state.progress = t
            let scene = SwiftalEngine(root: SwiftalMorphView(state: state), viewport: morph.targets.panelSize).buildSceneSync()
            #expect(scene.primitives.contains {
                $0.kind == .roundedRect && Self.near($0.frame, style.rect, 0.001) && $0.borderColor == style.rim
                    && abs($0.borderWidth - style.borderWidth) < 1e-4 && abs($0.cornerRadius - style.cornerRadius) < 1e-4
            }, "t=\(t)")
            #expect(Self.contains(scene.primitives, Self.brackets(style)), "t=\(t)")
        }
    }

    @Test func hudBackdropIsTheSharedBezel() throws {
        for style in OverlayStyle.allCases {
            var screen = try PanelFixtures.screen()
            screen.overlayOptions.style = style
            for unlocked in [false, true] {
                let p = OverlayPresentation(screen: screen, agentActiveRecently: true, options: .init())
                let state = SwiftalOverlayState(presentation: p, theme: Theme(), unlocked: unlocked)
                let scene = SwiftalEngine(root: SwiftalOverlayHUDView(state: state) {}, viewport: state.viewport).buildSceneSync()
                let backdrop = try #require(scene.primitives.first { $0.kind == .roundedRect && $0.borderWidth > 0 })
                let expected = SwiftalBezelFrame.hud(rect: backdrop.frame, presentation: p, theme: Theme(), unlocked: unlocked)
                #expect(backdrop.fill == expected.fill && backdrop.borderColor == expected.rim)
                #expect(backdrop.cornerRadius == expected.cornerRadius && backdrop.borderWidth == expected.borderWidth)
                #expect(Self.contains(scene.primitives, Self.brackets(expected)), "\(style) \(unlocked)")
            }
        }
        // Rim colour rules shared by both surfaces.
        #expect(SwiftalBezelFrame.rimColor(worstFault: .critical, options: .init()) == ColorRGBA(r: 1, g: 0.19, b: 0.32))
        #expect(SwiftalBezelFrame.rimColor(worstFault: .warning, options: .init()) == Ink.amber.rgba)
        #expect(SwiftalBezelFrame.rimColor(worstFault: .critical, unlocked: true, options: .init()) == Ink.yellow.rgba)
        #expect(SwiftalBezelFrame.rimColor(worstFault: .none, agentActive: true, options: .init()) == Ink.cyan.rgba)
        #expect(SwiftalBezelFrame.rimColor(worstFault: .none, options: .init()) == Ink.cyan.rgba.opacity(0.35))
        #expect(SwiftalBezelFrame.rimColor(worstFault: .critical, options: .init(increaseContrast: true)) == Ink.focus.rgba)
    }

    @Test func hiddenSharedElementsLeaveThePanelWithoutItsOwnBezel() throws {
        let screen = try PanelFixtures.cyberpsychosisScreen()
        let size = Size2D(width: Float(S.panelWidth), height: Float(S.panelHeight))
        let bounds = Rect2D(x: 0, y: 0, width: size.width, height: size.height)
        for hidden in [false, true] {
            var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: S.panelWidth, height: S.panelHeight),
                                          standalone: true)
            state.hideSharedElements = hidden
            let scene = SwiftalEngine(root: SwiftalMainPanelView(state: state, streams: .init(screen)), viewport: size)
                .buildSceneSync()
            let style = SwiftalBezelFrame.panel(rect: bounds, strain: state.data.strain, theme: state.theme)
            let borders = scene.primitives.filter { $0.kind == .roundedRect && $0.borderWidth > 0 && Self.near($0.frame, bounds) }
            #expect(borders.count == (hidden ? 0 : 1))
            #expect(!hidden || !scene.primitives.contains { $0.kind == .roundedRect && Self.near($0.frame, bounds) })
            #expect(Self.contains(scene.primitives, Self.brackets(style)) == !hidden)
            if !hidden { #expect(borders.first?.borderColor == SwiftalBezelFrame.criticalRim) }
        }
    }

    @Test func recessedImplantsCoreKeepsInternalDieStatusesVisible() throws {
        let docked = AnatomyChoreography(1)
        #expect(docked.dieAlpha == 1)
        #expect(docked.matrixAlpha == 0)
        let screen = try PanelFixtures.screen()
        let size = Size2D(width: Float(S.panelWidth), height: Float(S.panelHeight))
        let scene = SwiftalEngine(root: SwiftalMainPanelView(state: state(screen, blend: 1), streams: .init(screen)),
                                  viewport: size).buildSceneSync()
        let texts = Set(scene.textRuns.map(\.text))
        #expect(!texts.contains("I / O MATRIX"))
        #expect(texts.contains("GPU"))
        #expect(texts.contains("SSD"))
        #expect(scene.textRuns.contains { $0.text.hasPrefix("C ") })
        #expect(scene.textRuns.contains { $0.text.hasPrefix("G ") })
        #expect(scene.textRuns.contains { $0.text.hasPrefix("M ") })
    }
}
