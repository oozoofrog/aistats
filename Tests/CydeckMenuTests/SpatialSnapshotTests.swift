import AppKit
import CydeckCore
import Swiftal
import Testing
@testable import CydeckMenu

/// Live 2× `SwiftalSnapshot` PNGs of the real panel for visual review. Opt-in: set
/// `CYDECK_25D_SNAPSHOT_DIR` to an output directory (the PNGs are review artifacts, never committed).
@MainActor
@Suite struct SpatialSnapshotTests {
    nonisolated private static let directory = ProcessInfo.processInfo.environment["CYDECK_25D_SNAPSHOT_DIR"]

    private func write(_ image: CGImage, _ name: String) throws {
        let directory = try #require(Self.directory)
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
    }

    private func panelState(_ screen: ScreenSnapshot, blend: Float, streams: SwiftalPanelChartStreams) -> SwiftalPanelState {
        var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: S.panelWidth, height: S.panelHeight),
                                      anatomyMode: blend >= 0.5 ? .implants : .internal, selectedImplant: .dock,
                                      implantBlend: blend, bezelless: true, language: .en)
        state.pinnedPhase = 0.35
        if blend > 0, blend < 1 {
            state.transitions.inspectorHeights = SwiftalMacAnatomySection.inspectorHeights(state: state, streams: streams)
        }
        return state
    }

    private var size: Size2D { Size2D(width: Float(S.panelWidth), height: Float(S.panelHeight)) }

    @Test(.enabled(if: directory != nil)) func renderLiveSpatialSnapshots() throws {
        let screen = try PanelFixtures.screen(formFactor: .macBookPro, chipName: "Apple M4 Max",
                                              modelIdentifier: "Mac16,6")
        let streams = SwiftalPanelChartStreams(screen)
        func render(_ blend: Float, cameras: [String: Camera3D] = [:]) throws -> CGImage {
            let root = SwiftalMainPanelView(state: panelState(screen, blend: blend, streams: streams), streams: streams)
            return try SwiftalSnapshot.render(root: root, viewport: size, scale: 2, clearColor: Ink.ground.rgba,
                                              streams: [streams.cpu, streams.gpu], cameras: cameras).image
        }
        try write(render(0), "01_internal_rest.png")
        try write(render(0.22), "02_fold_into_cores_022.png")
        try write(render(0.42), "03_fold_dock_042.png")
        try write(render(1), "04_implants_settled.png")
        let offset = SIMD2<Float>(32, -22)
        let geo = AnatomyStageGeometry(layout: MacAnatomyLayout(.macBookPro),
                                       width: Float(S.panelWidth - 2 * S.panelInset))
        let distance = PanelSpatial.distance(panelHeight: size.height)
        try write(render(1, cameras: [
            PanelSpatial.viewportID: PanelSpatial.panelCamera(size).withParallax(offset),
            PanelSpatial.stageViewportID: PanelSpatial.nestedCamera(geo.size, distance: distance).withParallax(offset),
        ]), "05_implants_parallax.png")

        // TRACE tab mid-elevation (`process.content` rising from z = -22), scrolled to the process module.
        var process = try PanelFixtures.processScreen()
        process.sample?.battery = nil
        let processStreams = SwiftalPanelChartStreams(process)
        var trace = panelState(process, blend: 0, streams: processStreams)
        trace.stratum = .processes
        trace.processState.tab = .trace
        if let tree = process.tree, let node = tree.nodes[4821] {
            trace.processState.reveal(4821, token: node.startToken, in: tree)
        }
        trace.transitions.processTabReveal = 0.55
        let traceRoot = SwiftalMainPanelView(state: trace, streams: processStreams)
        let scene = SwiftalEngine(root: traceRoot, viewport: size).buildSceneSync()
        let heading = try #require(scene.accessibilityNodes.first { $0.identifier == "process.heading" })
        try write(SwiftalSnapshot.render(root: traceRoot, viewport: size, scale: 2, clearColor: Ink.ground.rgba,
                                         streams: [processStreams.cpu, processStreams.gpu],
                                         scrollOffsetY: max(0, heading.frame.y - 60)).image, "06_trace_origin_tab.png")

        // One deck view through the HUD → Panel flight: a single bezel, the hidden-shared-elements panel clipped to
        // it and the shared components above (no window swap, no layer mask).
        let panelData = PanelData(screen)
        let panelSize = CGSize(width: S.panelWidth, height: S.panelHeight)
        let targets = MorphTargets.extract(from: SwiftalEngine(root: SwiftalMainPanelView(
            state: SwiftalPanelState(data: panelData, size: panelSize, bezelless: true), streams: streams),
                                                               viewport: size).buildSceneSync(), panelSize: panelSize)
        let hud = OverlayPresentation(screen: screen, agentActiveRecently: true, options: .init())
        let hudSize = hud.estimatedSize()
        let hudRect = Rect2D(x: size.width - Float(hudSize.width) - 6, y: size.height - Float(hudSize.height) - 6,
                             width: Float(hudSize.width), height: Float(hudSize.height))
        let hudState = SwiftalOverlayState(presentation: hud, theme: Theme(), sparkPhaseOverride: hud.sparkPhase)
        for (progress, name) in [(Float(0.25), "07_morph_bezel_025.png"), (0.75, "08_morph_bezel_075.png")] {
            var panel = SwiftalPanelState(data: panelData, size: panelSize, bezelless: true, language: .en)
            panel.pinnedPhase = 0.35
            panel.hideSharedElements = true
            let layer = SwiftalDeckLayer(expansion: progress, hud: hudState, hudRectInPanel: hudRect, corner: .bottomRight,
                                         targets: targets)
            let root = SwiftalDeckView(layer: layer, panel: SwiftalMainPanelView(state: panel, streams: streams))
            try write(SwiftalSnapshot.render(root: root, viewport: size, scale: 2, clearColor: PanelFixtures.deckBackdrop,
                                             streams: [streams.cpu, streams.gpu]).image, name)
        }
    }
}
