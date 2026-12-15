import AppKit
import CydeckCore
import Swiftal
import Testing
@testable import CydeckMenu

/// Live 2× `SwiftalSnapshot` PNGs of the real panel for visual review. Opt-in: set
/// `CYDECK_25D_SNAPSHOT_DIR` to an output directory (the PNGs are review artifacts, never committed).
@MainActor
@Suite struct SpatialSnapshotTests {
    private static let directory = ProcessInfo.processInfo.environment["CYDECK_25D_SNAPSHOT_DIR"]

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

        // One bezel through the HUD → Panel morph: backdrop, hidden-shared-elements panel, morph layer, masked
        // to the morph container exactly like the live `CAShapeLayer` aperture mask.
        let panelData = PanelData(screen)
        let panelSize = CGSize(width: S.panelWidth, height: S.panelHeight)
        let targets = MorphTargets.extract(from: SwiftalEngine(root: SwiftalMainPanelView(
            state: SwiftalPanelState(data: panelData, size: panelSize, bezelless: true), streams: streams),
                                                               viewport: size).buildSceneSync(), panelSize: panelSize)
        let hud = OverlayPresentation(screen: screen, agentActiveRecently: true, options: .init())
        let hudSize = hud.estimatedSize(unlocked: false)
        let bloom: Float = 1.07
        let hudRect = Rect2D(x: size.width - Float(hudSize.width) * bloom - 6, y: size.height - Float(hudSize.height) * bloom - 6,
                             width: Float(hudSize.width) * bloom, height: Float(hudSize.height) * bloom)
        for (progress, name) in [(Float(0.25), "07_morph_bezel_025.png"), (0.75, "08_morph_bezel_075.png")] {
            var panel = SwiftalPanelState(data: panelData, size: panelSize, bezelless: true, language: .en)
            panel.pinnedPhase = 0.35
            panel.hideSharedElements = true
            let morph = SwiftalMorphState(hud: hud, panel: panelData, theme: Theme(), corner: .bottomRight,
                                          hudRectInPanel: hudRect, targets: targets, fanRotors: [], progress: progress,
                                          handoffBloomScale: bloom)
            let root = ZStack(alignment: .topLeading) {
                SwiftalMorphBackdrop(state: morph)
                SwiftalMainPanelView(state: panel, streams: streams)
                SwiftalMorphView(state: morph)
            }
            let image = try SwiftalSnapshot.render(root: root, viewport: size, scale: 2, clearColor: .clear,
                                                   streams: [streams.cpu, streams.gpu]).image
            try write(masked(image, morph.containerRect()), name)
        }
    }

    /// Applies the morph's rounded container mask (top-left points → 2× pixels) over a dark backdrop.
    private func masked(_ image: CGImage, _ container: (rect: Rect2D, cornerRadius: Float)) throws -> CGImage {
        let w = image.width, h = image.height
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 0.02, green: 0.03, blue: 0.05, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let s = CGFloat(w) / CGFloat(S.panelWidth)
        let r = container.rect
        let rect = CGRect(x: CGFloat(r.x) * s, y: CGFloat(h) - CGFloat(r.maxY) * s,
                          width: CGFloat(r.width) * s, height: CGFloat(r.height) * s)
        let radius = CGFloat(container.cornerRadius) * s
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.clip()
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return try #require(ctx.makeImage())
    }
}
