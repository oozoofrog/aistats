import Combine
import Metal
import struct Swiftal.CRTScreenEffect
import struct Swiftal.CRTTransition
import enum Swiftal.CRTTransitionKind
import struct Swiftal.GPUTimeline
import SwiftUI

enum CRTPhase: Equatable {
    case off
    case turningOn(progress: Double)
    case on
    case turningOff(progress: Double)
}

struct CRTFrame: Equatable {
    var scaleX = 1.0
    var scaleY = 1.0
    var contentOpacity = 1.0
    var flashOpacity = 0.0
    var beamWidthFraction = 1.0
    var beamHeight: CGFloat = 4
    var beamOpacity = 0.0
    var dotOpacity = 0.0
    var scanlineOpacity = 0.0

    static let identity = CRTFrame()
    static let dark = CRTFrame(contentOpacity: 0)

    var isIdentity: Bool {
        scaleX == 1 && scaleY == 1 && contentOpacity == 1 && !hasPhosphor
    }

    fileprivate var hasPhosphor: Bool {
        flashOpacity > 0 || beamOpacity > 0 || dotOpacity > 0 || scanlineOpacity > 0
    }
}

enum CRTMath {
    static let turnOnDuration = 0.28
    static let turnOffDuration = 0.22
    static let fps = 120.0
    static let launchDuration = 0.55

    // Swiftal has one CRT timeline per surface. The clock-driven screen glitch
    // overlaps ignition, then the GPU fades it for the rest of the launch.
    static func transition(_ kind: CRTTransitionKind) -> CRTTransition {
        let duration: Double
        switch kind {
        case .powerOn: duration = turnOnDuration
        case .powerOff: duration = turnOffDuration
        case .glitch: duration = launchDuration - turnOnDuration
        }
        return CRTTransition(kind: kind, timeline: GPUTimeline(duration: Float(duration)))
    }

    static func launchGlitch(progress: Double) -> Float {
        let p = MotionMath.clamp(progress)
        // Three sync losses, with the second peak just as the raster expands.
        let pulse = pow(max(0, cos(p * 6 * .pi)), 4)
        return Float((1 - p * p * (3 - 2 * p)) * (0.28 + 0.72 * pulse))
    }

    static func frame(for phase: CRTPhase, reduceMotion: Bool = false) -> CRTFrame {
        switch phase {
        case .off: return .dark
        case .on: return .identity
        case .turningOn(let progress):
            let p = MotionMath.clamp(progress)
            return reduceMotion ? CRTFrame(contentOpacity: p) : ignition(p)
        case .turningOff(let progress):
            let p = MotionMath.clamp(progress)
            return reduceMotion ? CRTFrame(contentOpacity: 1 - p) : collapse(p)
        }
    }

    private static func ignition(_ p: Double) -> CRTFrame {
        let mix = MotionMath.mix
        if p < 0.28 {
            let t = p / 0.28
            return CRTFrame(scaleX: mix(0.12, 1, t), scaleY: 0.012,
                            contentOpacity: 0.35 * t, flashOpacity: mix(0.2, 0.45, t),
                            beamWidthFraction: mix(0.04, 1, t), beamOpacity: mix(0.85, 1, t),
                            dotOpacity: 1 - t, scanlineOpacity: 0.35 * t)
        }
        if p < 0.82 {
            let t = (p - 0.28) / (0.82 - 0.28)
            let expansion = 1 - pow(1 - t, 3)
            return CRTFrame(scaleY: mix(0.012, 1, expansion), contentOpacity: mix(0.35, 1, t),
                            flashOpacity: mix(0.45, 0.08, t), beamOpacity: 0.9 * (1 - t),
                            scanlineOpacity: mix(0.35, 0.12, t))
        }
        guard p < 1 else { return .identity }
        let remaining = (1 - p) / (1 - 0.82)
        return CRTFrame(flashOpacity: 0.08 * remaining, scanlineOpacity: 0.12 * remaining)
    }

    private static func collapse(_ p: Double) -> CRTFrame {
        let mix = MotionMath.mix
        if p < 0.55 {
            let t = p / 0.55
            let contraction = t * t * (3 - 2 * t)
            return CRTFrame(scaleY: mix(1, 0.012, contraction), contentOpacity: mix(1, 0.45, t),
                            flashOpacity: 0.55 * t, beamOpacity: t,
                            dotOpacity: 0.2 * t, scanlineOpacity: 0.32 * t)
        }
        if p < 0.88 {
            let t = (p - 0.55) / (0.88 - 0.55)
            return CRTFrame(scaleX: mix(1, 0.03, t), scaleY: 0.012,
                            contentOpacity: 0.45 * (1 - t), flashOpacity: mix(0.55, 0.25, t),
                            beamWidthFraction: mix(1, 0.04, t), beamOpacity: mix(1, 0.2, t),
                            dotOpacity: mix(0.2, 1, t), scanlineOpacity: 0.32 * (1 - t))
        }
        guard p < 1 else { return .dark }
        let remaining = (1 - p) / (1 - 0.88)
        return CRTFrame(scaleX: 0.03, scaleY: 0.012, contentOpacity: 0,
                        flashOpacity: 0.25 * remaining, beamWidthFraction: 0.04, dotOpacity: remaining)
    }
}

enum CRTPanelShader {
    static let curvature: Float = 0.028
    static let library: ShaderLibrary? = {
        var bundle = PanelFonts.shared.bundle
        #if SWIFT_PACKAGE
        // SwiftPM's test runner locates resources via its module override.
        // Avoid Bundle.module's fatal error in an app missing its resource bundle.
        if bundle == nil, Bundle(for: CRTScreenDriver.self).bundleURL.pathExtension == "xctest" {
            bundle = Bundle.module
        }
        #endif
        guard let url = bundle?.url(forResource: "CRTPanel", withExtension: "metallib", subdirectory: "Fonts"),
              let device = MTLCreateSystemDefaultDevice(),
              let metal = try? device.makeLibrary(URL: url),
              metal.functionNames.contains("crtPanel") else { return nil }
        return ShaderLibrary(url: url)
    }()

    static func shader(library: ShaderLibrary, size: CGSize, effect: CRTScreenEffect) -> Shader {
        library.crtPanel(.float2(size), .float(effect.curvature),
            .float(effect.scanlineIntensity), .float(effect.grilleIntensity),
            .float(effect.chromaticAberration), .float(effect.vignette), .float(effect.bloom),
            .float(effect.glitchIntensity), .float(effect.time))
    }
}

extension CRTScreenEffect {
    static func overlay(options: DisplayOptions, launching: Bool, overdrive: Bool) -> Self {
        let glitch: Float = options.reduceMotion ? 0 : launching ? 1 : overdrive ? 0.22 : 0
        var effect = screen(glitch: glitch, time: 0, options: options, curvature: 0)
        effect.clockDriven = glitch > 0
        return effect
    }

    static func screen(glitch: Float, time: Float, options: DisplayOptions,
                       curvature: Float = CRTPanelShader.curvature) -> Self {
        var effect = cyberpunkCRT(glitch: glitch, time: time, reduceMotion: options.reduceMotion,
                                  highContrast: options.increaseContrast)
        effect.curvature = curvature * (options.increaseContrast ? 0.5 : 1)
        return effect
    }
}

/// One burst per visible window. Only the compositing stage observes the launch clock.
@MainActor
final class CRTScreenDriver: ObservableObject {
    private let curvature: Float

    init(curvature: Float = CRTPanelShader.curvature) {
        self.curvature = curvature
    }

    private let epoch = ProcessInfo.processInfo.systemUptime
    private var timer: Timer?
    private var start = 0.0
    private var enabled = false
    private var options = DisplayOptions()
    private var overdrive = false
    @Published private(set) var effect = CRTScreenEffect.off
    var isLaunching: Bool { timer != nil }

    deinit { timer?.invalidate() }

    func configure(enabled: Bool, options: DisplayOptions, overdrive: Bool, launch: Bool = false) {
        self.enabled = enabled
        self.options = options
        self.overdrive = overdrive
        if !enabled || options.reduceMotion {
            stop()
            return
        }
        if launch {
            timer?.invalidate()
            start = ProcessInfo.processInfo.systemUptime - epoch
            let timer = Timer(timeInterval: 1 / CRTMath.fps, repeats: true) { [weak self] fired in
                MainActor.assumeIsolated {
                    guard let self, self.timer === fired else { return }
                    self.tick()
                }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        overdrive = false
        tick()
    }

    func spark() {
        if overdrive && !isLaunching { tick() }
    }

    private func tick() {
        let time = ProcessInfo.processInfo.systemUptime - epoch
        let progress = (time - start) / CRTMath.launchDuration
        if isLaunching && progress >= 1 {
            timer?.invalidate()
            timer = nil
        }
        let glitch = max(isLaunching ? CRTMath.launchGlitch(progress: progress) : 0, overdrive ? 0.22 : 0)
        let next: CRTScreenEffect = enabled
            ? .screen(glitch: glitch, time: glitch > 0 ? Float(time) : 0, options: options, curvature: curvature)
            : .off
        guard effect != next else { return }
        effect = next
    }
}

@MainActor
final class CRTController: ObservableObject {
    @Published private(set) var phase: CRTPhase = .on
    var frame: CRTFrame { CRTMath.frame(for: phase, reduceMotion: reduceMotion) }
    var isClosing: Bool {
        if case .turningOff = phase { return true }
        return false
    }

    var reduceMotion = false {
        didSet {
            guard reduceMotion else { return }
            switch phase {
            case .turningOn: snapOpen()
            case .turningOff: snapClosed()
            case .on, .off: break
            }
        }
    }

    private let now: () -> Double
    private let automaticallySchedules: Bool
    private var started = 0.0
    private var timer: Timer?
    private var completions: [@MainActor () -> Void] = []

    init(now: (() -> Double)? = nil, automaticallySchedules: Bool? = nil) {
        self.now = now ?? { ProcessInfo.processInfo.systemUptime }
        self.automaticallySchedules = automaticallySchedules ?? (now == nil)
    }

    deinit { timer?.invalidate() }

    func playTurnOn() {
        completions.removeAll()
        if reduceMotion { snapOpen() }
        else { start(.turningOn(progress: 0)) }
    }

    func playTurnOff(completion: @escaping @MainActor () -> Void) {
        completions.append(completion)
        guard !isClosing else { return }
        if reduceMotion || phase == .off { snapClosed() }
        else { start(.turningOff(progress: 0)) }
    }

    func snapOpen() {
        stop()
        completions.removeAll()
        phase = .on
    }

    func snapClosed() {
        stop()
        let pending = completions
        completions.removeAll()
        phase = .off
        // A callback may start another cycle with its own completions.
        for completion in pending { completion() }
    }

    func tick(_ time: Double) {
        let elapsed = max(0, time - started)
        switch phase {
        case .turningOn:
            if time >= started + CRTMath.turnOnDuration { snapOpen() }
            else { phase = .turningOn(progress: elapsed / CRTMath.turnOnDuration) }
        case .turningOff:
            if time >= started + CRTMath.turnOffDuration { snapClosed() }
            else { phase = .turningOff(progress: elapsed / CRTMath.turnOffDuration) }
        case .on, .off: break
        }
    }

    private func start(_ next: CRTPhase) {
        stop()
        started = now()
        phase = next
        guard automaticallySchedules else { return }
        let timer = Timer(timeInterval: 1 / CRTMath.fps, repeats: true) { [weak self] fired in
            MainActor.assumeIsolated {
                guard let self, self.timer === fired else { return }
                self.tick(self.now())
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }
}

struct CRTStage<Content: View>: View {
    @ObservedObject var controller: CRTController
    @ObservedObject var screenDriver = CRTScreenDriver()
    var scroll: PanelScroll? = nil
    var backdrop: Color? = Ink.ground.color
    @ViewBuilder let content: Content

    var body: some View {
        CRTStageView(frame: controller.frame, screenEffect: screenDriver.effect, scroll: scroll, backdrop: backdrop) { content }
    }
}

struct CRTStageView<Content: View>: View {
    let frame: CRTFrame
    var screenEffect = CRTScreenEffect.off
    var scroll: PanelScroll? = nil
    var backdrop: Color? = Ink.ground.color
    @ViewBuilder let content: Content

    var body: some View {
        let raster = content
            .scaleEffect(x: frame.scaleX, y: frame.scaleY, anchor: .center)
            .opacity(frame.contentOpacity)
            .background {
                backdrop?.allowsHitTesting(false).accessibilityHidden(true)
            }
            .overlay {
                if frame.hasPhosphor {
                    Canvas { context, size in
                        frame.draw(in: &context, size: size)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .clipped()
        // Even a disabled layerEffect can exclude AppKit views from the hierarchy.
        if screenEffect.enabled, let library = CRTPanelShader.library {
            let screen = raster
                .environment(\.panelCRTActive, true)
                .compositingGroup()
                .visualEffect { view, proxy in
                    view.layerEffect(CRTPanelShader.shader(library: library, size: proxy.size, effect: screenEffect),
                                     maxSampleOffset: CGSize(width: 28, height: 14))
                }
            if let scroll {
                ScrollingCRTPanel(scroll: scroll, content: screen)
            } else {
                screen
            }
        } else {
            raster
        }
    }
}

private extension CRTFrame {
    func draw(in context: inout GraphicsContext, size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let cyan = Ink.cyan.color
        func centered(_ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        }

        let raster = centered(size.width * scaleX, size.height * scaleY)
        if scanlineOpacity > 0 {
            var lines = Path()
            for y in stride(from: raster.minY, to: raster.maxY, by: S.scanlineStep) {
                lines.addRect(CGRect(x: raster.minX, y: y, width: raster.width, height: S.scanlineStroke))
            }
            context.fill(lines, with: .color(Ink.ground.color.opacity(scanlineOpacity)))
        }
        if flashOpacity > 0 {
            let bloom = Gradient(colors: [.white.opacity(flashOpacity), cyan.opacity(flashOpacity * 0.5),
                                          cyan.opacity(0)])
            context.fill(Path(raster), with: .radialGradient(bloom, center: center, startRadius: 0,
                                                            endRadius: max(raster.width, raster.height) * 0.6))
        }
        if beamOpacity > 0 {
            let width = size.width * beamWidthFraction
            let halo = centered(width, beamHeight * 6)
            let glow = Gradient(colors: [cyan.opacity(0), cyan.opacity(beamOpacity), cyan.opacity(0)])
            context.fill(Path(halo), with: .linearGradient(glow, startPoint: CGPoint(x: center.x, y: halo.minY),
                                                          endPoint: CGPoint(x: center.x, y: halo.maxY)))
            context.fill(Path(centered(width, beamHeight)), with: .color(.white.opacity(beamOpacity)))
        }
        if dotOpacity > 0 {
            let dot = Gradient(colors: [.white.opacity(dotOpacity), cyan.opacity(dotOpacity), cyan.opacity(0)])
            let radius = beamHeight * 3
            context.fill(Path(ellipseIn: centered(radius * 2, radius * 2)),
                         with: .radialGradient(dot, center: center, startRadius: 2, endRadius: radius))
        }
    }
}
