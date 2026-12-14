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
    private lazy var renderer = try? MetalBackgroundRenderer(context: SwiftalMetalContext.shared())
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
    // Retain the SwiftUI caller’s argument until the main panel migration.
    var sheddingMotion: Bool = false
    let onSelect: (MetricID) -> Void

    @Environment(\.swiftalLiveHost) private var live
    @Environment(\.fixtureRender) private var fixtureRender
    @StateObject private var fanState = FanSpinState()

    private var shouldOverlayBlades: Bool {
        !live && !fixtureRender && !scene.options.reduceMotion && !fanState.lowPower
            && !scene.layout.fans.isEmpty && scene.readings.hasSpinningFan
    }

    private var staticScene: SwiftalMacSchematic {
        var copy = scene
        if shouldOverlayBlades { copy.omitFanBlades = true }
        return copy
    }

    private var fanSyncKey: FanSyncKey {
        FanSyncKey(fanCount: scene.layout.fans.count, fans: scene.readings.fans, allowMotion: shouldOverlayBlades)
    }

    var body: some View {
        ZStack {
            PanelSurface(input: staticScene, host: Live(stage: self), tap: { select(at: $0, in: $1) }) { staticScene }
            if shouldOverlayBlades {
                FanBladesCanvas(ticker: fanState.ticker, fanState: fanState, scene: scene)
                    .onAppear { fanState.ticker.setRunning(true) }
                    .onDisappear { fanState.ticker.setRunning(false) }
            }
        }
        .onAppear {
            fanState.sync(fanCount: scene.layout.fans.count, readings: scene.readings, allowMotion: shouldOverlayBlades)
        }
        .onChange(of: fanSyncKey) { _, _ in
            fanState.sync(fanCount: scene.layout.fans.count, readings: scene.readings, allowMotion: shouldOverlayBlades)
        }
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

    private struct FanSyncKey: Equatable {
        let fanCount: Int
        let fans: [CutawayReadings.FanReading]
        let allowMotion: Bool
    }

    @MainActor
    private final class FanTicker: ObservableObject {
        @Published private(set) var now: Double = GPUMotionClock.now()
        private nonisolated(unsafe) var timer: Timer?

        deinit { timer?.invalidate() }

        func setRunning(_ running: Bool) {
            guard running else {
                timer?.invalidate()
                timer = nil
                return
            }
            guard timer == nil else { return }
            now = GPUMotionClock.now()
            let timer = Timer(timeInterval: 1 / Motion.quietGutterFPS, repeats: true) { [weak self] fired in
                MainActor.assumeIsolated {
                    guard let self, self.timer === fired else { return }
                    self.now = GPUMotionClock.now()
                }
            }
            timer.tolerance = 0.002
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private struct FanBladesCanvas: View {
        @ObservedObject var ticker: FanTicker
        let fanState: FanSpinState
        let scene: SwiftalMacSchematic

        var body: some View {
            let now = ticker.now
            let rotors = fanState.currentRotors(
                fanCount: scene.layout.fans.count,
                readings: scene.readings,
                allowMotion: true,
                at: now
            )
            Canvas { context, size in
                let transform = scene.layout.transform(in: size)
                for (index, unit) in scene.layout.fans.enumerated() {
                    let box = unit.applying(transform)
                    let r = min(box.width, box.height) / 2
                    let rotor = index < rotors.count ? rotors[index] : rotors.first
                    let spin = CGFloat(rotor?.radians(at: now) ?? (Double(scene.readings.bladeStep) * .pi / 60))
                    let color = SwiftalMacSchematic.fanBladeColor(readings: scene.readings, fanIndex: index).color
                    var path = Path()
                    for i in 0..<19 {
                        let angle = CGFloat(i) * 2 * .pi / 19 + spin
                        let c = cos(angle), s = sin(angle)
                        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                            CGPoint(x: box.midX + r * (x * c - y * s),
                                    y: box.midY + r * (x * s + y * c))
                        }
                        path.move(to: pt(0.28, 0))
                        path.addLine(to: pt(0.595, 0.105))
                        path.addLine(to: pt(0.74, 0.42))
                    }
                    context.stroke(path, with: .color(color),
                                   style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @MainActor
    private final class FanSpinState: ObservableObject {
        @Published private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let ticker = FanTicker()
        private var bank = FanRotorBank()
        private nonisolated(unsafe) var observer: NSObjectProtocol?

        init() {
            observer = NotificationCenter.default.addObserver(
                forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                }
            }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }

        func sync(fanCount: Int, readings: CutawayReadings, allowMotion: Bool,
                  at now: Double = GPUMotionClock.now()) {
            bank.update(fanCount: fanCount, readings: readings, allowMotion: allowMotion, at: now)
            if !allowMotion || !bank.isSpinning {
                ticker.setRunning(false)
            }
        }

        func currentRotors(fanCount: Int, readings: CutawayReadings, allowMotion: Bool,
                           at now: Double) -> [GPURotor] {
            if bank.rotors.count != fanCount {
                bank.update(fanCount: fanCount, readings: readings, allowMotion: allowMotion, at: now)
            }
            return bank.rotors
        }
    }

    private struct Live: NSViewRepresentable {
        let stage: SwiftalMacStageView

        @MainActor
        final class Coordinator {
            let signal: Signal<SwiftalMacSchematic>
            var bank = FanRotorBank()

            init(_ initial: SwiftalMacSchematic) {
                signal = Signal(initial)
            }
        }

        func makeCoordinator() -> Coordinator {
            let coordinator = Coordinator(stage.scene)
            let allowMotion = !stage.scene.options.reduceMotion
                && !ProcessInfo.processInfo.isLowPowerModeEnabled
            coordinator.bank.update(fanCount: stage.scene.layout.fans.count,
                                    readings: stage.scene.readings,
                                    allowMotion: allowMotion)
            var animated = stage.scene
            animated.fanRotors = coordinator.bank.rotors
            coordinator.signal.value = animated
            return coordinator
        }

        func makeNSView(context: Context) -> NSView {
            let signal = context.coordinator.signal
            do {
                let host = try SwiftalHostView(clearColor: .clear, context: SwiftalMetalContext.shared()) { signal.value }
                configure(host, coordinator: context.coordinator)
                return host
            } catch {
                NSLog("Swiftal schematic unavailable: %@", String(describing: error))
                return NSView()
            }
        }

        func updateNSView(_ view: NSView, context: Context) {
            let coordinator = context.coordinator
            let allowMotion = !stage.scene.options.reduceMotion
                && !ProcessInfo.processInfo.isLowPowerModeEnabled
            coordinator.bank.update(fanCount: stage.scene.layout.fans.count,
                                    readings: stage.scene.readings,
                                    allowMotion: allowMotion)
            var animated = stage.scene
            animated.fanRotors = stage.scene.options.reduceMotion ? [] : coordinator.bank.rotors
            if coordinator.signal.peek() != animated { coordinator.signal.value = animated }
            guard let host = view as? SwiftalHostView else { return }
            configure(host, coordinator: coordinator)
            host.metalView.onPointerTap = { [weak host, stage] point in
                guard let host else { return false }
                return stage.select(at: CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)), in: host.bounds.size)
            }
        }

        private func configure(_ host: SwiftalHostView, coordinator: Coordinator) {
            let spins = !stage.scene.options.reduceMotion && coordinator.bank.isSpinning
            host.animationSuspended = !spins
            host.frameRatePolicy = spins
                ? .adaptive(maximum: Int(Motion.quietGutterFPS), lowPower: 0)
                : .onDemand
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
                return try SwiftalHostView(root: context.coordinator.chart, clearColor: .clear, context: SwiftalMetalContext.shared())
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
