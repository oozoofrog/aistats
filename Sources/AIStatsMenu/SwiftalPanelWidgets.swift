import StatsCore
import SwiftUI
import Swiftal

private enum LiveHostKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    @Entry var panelCRTActive = false

    // ImageRenderer skips NSViewRepresentable. Only an interactive panel opts in.
    var swiftalLiveHost: Bool {
        get { self[LiveHostKey.self] }
        set { self[LiveHostKey.self] = newValue }
    }
}

// SwiftUI cannot sample an embedded CAMetalLayer. Keep the Metal pipelines and
// the last unfiltered image across shader ticks, rebuilding only for new inputs.
@MainActor
private final class SurfaceCache<Input: Equatable>: ObservableObject {
    private lazy var renderer = try? MetalBackgroundRenderer()
    private var last: (Input, CGSize, CGImage)?

    func image<Root: SwiftalView>(input: Input, size: CGSize, root: () -> Root) -> CGImage? {
        if let last, last.0 == input, last.1 == size { return last.2 }
        guard size.width > 0, size.height > 0, let renderer else { return nil }
        let viewport = Size2D(width: Float(size.width), height: Float(size.height))
        let engine = SwiftalEngine(root: root(), consumer: renderer, viewport: viewport, scale: 2, clearColor: .clear)
        let scene = engine.buildSceneSync(viewport: viewport, scale: 2, clearColor: .clear)
        guard let image = try? renderer.renderOffscreen(scene: scene) else { return nil }
        last = (input, size, image)
        return image
    }
}

private struct PanelSurface<Input: Equatable, Live: View, Root: SwiftalView>: View {
    @Environment(\.swiftalLiveHost) private var live
    @StateObject private var cache = SurfaceCache<Input>()
    let input: Input
    let host: Live
    var tap: ((CGPoint, CGSize) -> Void)?
    let snapshot: () -> Root

    var body: some View {
        GeometryReader { proxy in
            if live {
                host
            } else if let image = cache.image(input: input, size: proxy.size, root: snapshot) {
                Image(decorative: image, scale: 2).resizable()
                    .contentShape(Rectangle())
                    .onTapGesture { point in tap?(point, proxy.size) }
            }
        }
    }
}

struct SwiftalMacStageView: View {
    let scene: SwiftalMacSchematic
    let soundEnabled: Bool
    let onSelect: (MetricID) -> Void

    var body: some View {
        PanelSurface(input: scene, host: Live(stage: self), tap: { select(at: $0, in: $1) }) { scene }
    }

    @discardableResult
    func select(at point: CGPoint, in size: CGSize) -> Bool {
        let unit = point.applying(scene.layout.transform(in: size).inverted())
        guard let id = MetricID.allCases.first(where: { id in
            scene.readings.components[id] != nil && scene.layout.components[id]?.contains { $0.contains(unit) } == true
        }) else { return false }
        if id != scene.selection {
            onSelect(id)
            if soundEnabled { CyberSoundPlayer.shared.play(.select) }
        }
        return true
    }

    private struct Live: NSViewRepresentable {
        let stage: SwiftalMacStageView

        func makeCoordinator() -> Signal<SwiftalMacSchematic> { Signal(stage.scene) }

        func makeNSView(context: Context) -> NSView {
            let signal = context.coordinator
            do {
                return try SwiftalHostView(clearColor: .clear) { signal.value }
            } catch {
                NSLog("Swiftal schematic unavailable: %@", String(describing: error))
                return NSView()
            }
        }

        func updateNSView(_ view: NSView, context: Context) {
            if context.coordinator.peek() != stage.scene { context.coordinator.value = stage.scene }
            guard let host = view as? SwiftalHostView else { return }
            host.metalView.onPointerTap = { [weak host, stage] point in
                guard let host else { return false }
                return stage.select(at: CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)), in: host.bounds.size)
            }
        }
    }
}

struct SwiftalHistoryChartView: View {
    let history: [CPUPoint]
    // The renderer retains registered streams. Reuse one across telemetry updates.
    @StateObject private var series = Series([])

    var body: some View {
        PanelSurface(input: history, host: Live(history: history)) {
            series.update(history)
            return series.chart
        }
            .allowsHitTesting(false)
    }

    private final class Series: ObservableObject {
        let chart = Chart(stream: GPURingStream(capacity: AppModel.sparklineLength, maxValue: 100))
        private var previous: [CPUPoint] = []

        init(_ history: [CPUPoint]) { update(history) }

        func update(_ history: [CPUPoint]) {
            guard previous != history else { return }
            chart.stream.replace(with: history.lazy.map { $0.value.isFinite ? Float($0.value) : 0 })
            previous = history
        }
    }

    private struct Chart: SwiftalView {
        let stream: GPURingStream

        var body: some SwiftalView {
            Swiftal.ZStack {
                Swiftal.Canvas { frame, out in
                    for i in 1...3 {
                        let y = frame.y + frame.height * Float(i) / 4
                        out.line(from: Point2D(x: frame.x, y: y), to: Point2D(x: frame.x + frame.width, y: y),
                                 color: Ink.muted.rgba.opacity(0.25), width: 0.5, glow: 0)
                    }
                }
                Sparkline(stream: stream, color: Ink.magenta.rgba, strokeWidth: Float(S.traceStroke),
                          fillAlpha: Float(FX.chartAreaAlpha), reservesCapacity: true)
                    .padding(vertical: Float(S.traceStroke / 2))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private struct Live: NSViewRepresentable {
        let history: [CPUPoint]
        func makeCoordinator() -> Series { Series(history) }

        func makeNSView(context: Context) -> NSView {
            do {
                return try SwiftalHostView(root: context.coordinator.chart, clearColor: .clear)
            } catch {
                NSLog("Swiftal chart unavailable: %@", String(describing: error))
                return NSView()
            }
        }

        func updateNSView(_ view: NSView, context: Context) {
            context.coordinator.update(history)
        }
    }
}
