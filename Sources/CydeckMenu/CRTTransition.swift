import Combine
import struct Swiftal.CRTScreenEffect
import struct Swiftal.CRTTransition
import enum Swiftal.CRTTransitionKind
import struct Swiftal.GPUTimeline
import enum Swiftal.GPUMotionClock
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
    // 25 fps CRT footage: cold raster lock takes 16 frames, phosphor decay takes 11.
    static let turnOnDuration = 16.0 / 25
    static let turnOffDuration = 11.0 / 25
    static let fps = 120.0
    static let launchDuration = turnOnDuration
    /// One smooth Gaussian phosphor flash. Callers rate-limit it with `CRTImpactLimiter`.
    static let impactDuration = 0.25

    static func transition(_ kind: CRTTransitionKind) -> CRTTransition {
        let duration: Double
        switch kind {
        case .powerOn: duration = turnOnDuration
        case .powerOff: duration = turnOffDuration
        case .glitch: duration = 0.27
        case .impact: duration = impactDuration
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

/// WCAG 2.3.1 flash budget: at most one `.impact` per `Motion.impactCooldown` seconds (≤ 0.5 Hz),
/// and only on escalation edges into `.critical` faults or the cyberpsychosis tier.
struct CRTImpactLimiter: Equatable, Codable {
    static let cooldown = Motion.impactCooldown
    private(set) var lastFire: Double?

    static func isEscalation(from previous: (fault: ComponentFault, tier: StrainTier),
                             to next: (fault: ComponentFault, tier: StrainTier)) -> Bool {
        (next.fault == .critical && previous.fault < .critical)
            || (next.tier == .cyberpsychosis && previous.tier < .cyberpsychosis)
    }

    /// Returns `true` and stamps `now` when an escalation may flash.
    mutating func admit(escalating: Bool, at now: Double) -> Bool {
        guard escalating, now.isFinite else { return false }
        if let lastFire, now - lastFire < Self.cooldown { return false }
        lastFire = now
        return true
    }
}

/// Direction 3 strain bands for the full-screen CRT. Numeric readouts never sit inside `tearRect`.
enum CRTStrainBand: Int, Comparable {
    case calm, tier2, tier3

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    init(_ strain: SystemStrain?) {
        guard let strain else { self = .calm; return }
        if strain.tier == .cyberpsychosis { self = .tier3 }
        else if strain.score >= 70 || strain.faults.values.contains(.critical) { self = .tier2 }
        else { self = .calm }
    }
}

extension CRTScreenEffect {
    static let sandevistanPeak: Float = 0.85

    static func overlay(options: DisplayOptions, launching: Bool, overdrive: Bool,
                        strain: SystemStrain? = nil, tearRect: SIMD4<Float> = .zero, sandevistan: Float = 0,
                        ice: ICEShieldLevel = .standard) -> Self {
        panel(options: options, launching: launching, overdrive: overdrive, curvature: 0,
              strain: strain, tearRect: tearRect, sandevistan: sandevistan, ice: ice)
    }

    /// `strain == nil` keeps the legacy global burst. With a strain the tear, chromatic split and
    /// block-mosh are confined to `tearRect` (the cutaway schematic); a zero `tearRect` disables the
    /// strain glitch entirely so slot digits and inspector numbers never shear.
    ///
    /// The heartbeat `fury` edge vignette and the Blackwall corner bleed follow the multi-device cascade
    /// (`OverloadVFX`): fury from systemic overload (3 faulted devices), Blackwall at total meltdown (4+), both
    /// scaled by the ICE Shield and dropped entirely under Reduce Motion, Increase Contrast or `.seal`.
    static func panel(options: DisplayOptions, launching: Bool, overdrive: Bool, curvature: Float = 0.028,
                      strain: SystemStrain? = nil, tearRect: SIMD4<Float> = .zero, sandevistan: Float = 0,
                      ice: ICEShieldLevel = .standard) -> Self {
        guard let strain else {
            let glitch: Float = options.reduceMotion ? 0 : launching ? 1 : overdrive ? 0.22 : 0
            var effect = screen(glitch: glitch, time: 0, options: options, curvature: curvature)
            effect.clockDriven = glitch > 0
            return effect
        }
        let band = CRTStrainBand(strain)
        let vfx = OverloadVFX(strain, ice: ice, options: options)
        let validTear = tearRect.z > tearRect.x && tearRect.w > tearRect.y
        var glitch: Float = 0
        switch band {
        case .calm: break
        case .tier2: glitch = validTear ? 0.28 : 0
        case .tier3: glitch = validTear ? 0.45 : 0
        }
        glitch = min(1, glitch * ice.multiplier)
        var fury = vfx.fury
        var blackwall = vfx.blackwall
        // The CRT power-on burst stays global for its 0.28 s ignition only.
        if launching { glitch = 1 }
        var trail = min(sandevistanPeak, max(0, sandevistan.isFinite ? sandevistan : 0))
        if options.reduceMotion {
            glitch = 0
            trail = 0
            blackwall = 0
            fury = 0
        }
        if options.increaseContrast {
            fury = 0
            blackwall = 0
            trail = 0
            glitch = 0
        }
        var effect = screen(glitch: glitch, time: 0, options: options, curvature: curvature)
        effect.strain = Float(min(100, max(0, strain.score))) / 100
        effect.furyVignette = fury
        effect.blackwall = blackwall
        effect.sandevistan = trail
        effect.tearRect = launching || glitch == 0 ? .zero : tearRect
        if !launching && glitch > 0 { effect.chromaticAberration = 0.0022 }
        effect.reduceMotion = options.reduceMotion
        effect.clockDriven = !options.reduceMotion && (glitch > 0 || fury > 0 || blackwall > 0 || trail > 0)
        return effect
    }

    static func screen(glitch: Float, time: Float, options: DisplayOptions,
                       curvature: Float = 0.028) -> Self {
        var effect = cyberpunkCRT(glitch: glitch, time: time, reduceMotion: options.reduceMotion,
                                  highContrast: options.increaseContrast)
        effect.curvature = curvature * (options.increaseContrast ? 0.5 : 1)
        return effect
    }
}

// SwiftUI overlay comparison fixtures still need a flat, static screen effect.
@MainActor
final class CRTScreenDriver {
    private let curvature: Float
    private(set) var effect = CRTScreenEffect.off

    init(curvature: Float) { self.curvature = curvature }

    func configure(enabled: Bool, options: DisplayOptions, overdrive: Bool) {
        effect = enabled ? .panel(options: options, launching: false, overdrive: overdrive, curvature: curvature) : .off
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
        self.now = now ?? GPUMotionClock.now
        self.automaticallySchedules = automaticallySchedules ?? (now == nil)
    }

    deinit { timer?.invalidate() }

    func playTurnOn() {
        completions.removeAll()
        if reduceMotion { snapOpen() }
        else { start(.turningOn(progress: 0)) }
    }

    func playTurnOff(startedAt: Double? = nil, completion: @escaping @MainActor () -> Void) {
        completions.append(completion)
        guard !isClosing else { return }
        if reduceMotion || phase == .off { snapClosed() }
        else { start(.turningOff(progress: 0), startedAt: startedAt) }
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

    private func start(_ next: CRTPhase, startedAt: Double? = nil) {
        stop()
        let time = now()
        started = startedAt ?? time
        phase = next
        if startedAt != nil {
            tick(time)
            guard isClosing else { return }
        }
        guard automaticallySchedules else { return }
        // The renderer owns intermediate frames. Only the lifecycle deadline needs a callback.
        let duration = isClosing ? CRTMath.turnOffDuration : CRTMath.turnOnDuration
        let timer = Timer(timeInterval: max(0, started + duration - time), repeats: false) { [weak self] fired in
            MainActor.assumeIsolated {
                guard let self, self.timer === fired else { return }
                self.tick(self.started + duration)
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

/// SwiftUI baseline used exclusively for overlay comparisons.
struct CRTStageView<Content: View>: View {
    let frame: CRTFrame
    var backdrop: Color? = Ink.ground.color
    @ViewBuilder let content: Content

    var body: some View {
        content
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
