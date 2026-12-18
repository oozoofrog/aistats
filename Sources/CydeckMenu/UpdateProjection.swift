import Foundation
import Swiftal

extension UpdateEcho {
    private static let figureRadius: Float = 40

    /// Feed the underlying screen into the same point that owns the
    /// package. Swiftal resolves its live scroll and projection on the GPU clock.
    func attract(_ out: inout PrimitiveEmitter, pose: UpdatePose, size: Size2D, pulse: Double? = nil, gain: Float = 1,
                 intake: UpdateNotice? = nil, readout: Rect2D? = nil) {
        guard ready, !reduceMotion, !leaving else { return }
        var flow = Self.inward(pose: pose, pulse: pulse ?? -Self.assemblyDuration, gain: gain,
                                entering: intake != nil)
        flow.foregroundMeshID = UpdateRelief.meshID
        flow.orbitLight = .init(ambient: UpdateRelief.crimson, emission: UpdateRelief.blue)
        flow.orbitLight?.prism = UpdateCube.prism(pose)
        if let intake {
            flow.timing.absorptionLimit = min(0.8, intake.motion?.limit ?? UpdateMotion.limit(for: intake.phase))
        } else if case .departing(let commit, let release) = transit {
            flow.playback = .orbit(commit: commit, release: release)
        } else {
            UpdateRelief.configureHold(&flow, pose: pose, size: size)
        }
        if let readout { flow.protectedRegion = readout }
        out.attractParticles(flow)
    }

    static func inward(pose: UpdatePose, pulse: Double, gain: Float = 1, entering: Bool = false) -> ParticleAttraction {
        // In the HUD keep a tight sink around the package. A narrow strip
        // follows both palms so neither the rim nor the gauges stick.
        let radius = pose.spread * SwiftalSharedComponents.lerp(0.03, Self.figureRadius / 150, pose.expansion)
        var flow = ParticleAttraction(center: pose.focus, protectedRadius: radius, strength: gain,
                                      pulseStart: pulse)
        flow.timing.absorption = assemblyDuration
        // The palm and full panel share the same plane through a morph.
        flow.vortex = .init(inclination: 1.04, roll: -0.24, turns: 1.36)
        flow.timing.compression = 0.5
        flow.prismTransition = UpdateRelief.transition(pose, entering: entering)
        flow.playback = .orbit(commit: nil, release: nil)
        flow.focalDiameter = pose.cubeDiameter
        if pose.expansion < 1 {
            flow.protectedSegment = SIMD4(-0.13, 0.10, 0.13, 0.10) * (pose.spread * (1 - pose.expansion))
        }
        return flow
    }
}

/// Render the same depth-tested relief during transfer, with no install node.
struct UpdateIntake: SwiftalView {
    let notice: UpdateNotice
    let pose: UpdatePose
    let size: Size2D
    var language = L10n.language
    var inFlight = false

    static func readout(_ size: Size2D) -> Rect2D {
        let compact = size.height < 120
        let width = compact ? max(52, min(126, size.width / 2 - 32)) : min(167, size.width - 24)
        let x = compact ? size.width - width - 8 : (size.width - width) / 2
        let y = compact ? (size.height - UpdateStatus.height) / 2 : size.height - 46
        return Rect2D(x: x, y: y, width: width, height: UpdateStatus.height)
    }

    var body: some SwiftalView {
        let slot = Self.readout(size)
        return ZStack(alignment: .topLeading) {
            if !inFlight {
                UpdateStatus(notice: notice, width: slot.width, language: language, perform: {})
                    .padding(EdgeInsets(top: slot.y, leading: slot.x))
            }
            if let echo = UpdateEcho(.ready, reduceMotion: false) {
                UpdateArtwork(echo: echo, pose: pose, size: size, animated: true,
                              pulse: notice.motion?.origin ?? notice.signalAt,
                              intake: notice, readout: inFlight ? nil : slot)
            }
        }.frame(width: size.width, height: size.height)
    }
}
