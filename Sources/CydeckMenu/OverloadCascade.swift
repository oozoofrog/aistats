import Foundation
import Swiftal

/// CFG `ICE Shield` (`ICE 완충`): how much raw hardware-overload feedback the deck's ICE lets through. It scales
/// only decorative VFX (sparks, arcs, fury, Blackwall, impact). Telemetry is never filtered: fault colors,
/// numbers, the `PSY` gauge, the `Z0 SYS` score and the inspector cause line stay exact at every level.
enum ICEShieldLevel: String, CaseIterable, Codable, Sendable {
    case seal, damp, standard, raw

    static let defaultsKey = "iceShield"

    /// VFX gain: `.seal` 0, `.damp` 0.5, `.standard` 1, `.raw` 1.65.
    var multiplier: Float {
        switch self {
        case .seal: 0
        case .damp: 0.5
        case .standard: 1
        case .raw: 1.65
        }
    }

    /// Segment title (`SEAL` · `DAMP` · `STD` · `RAW` / `차단` · `완충` · `표준` · `직결`).
    var title: String { L10n.text("ice." + rawValue) }

    static func load(from defaults: UserDefaults) -> Self {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .standard
    }

    func save(to defaults: UserDefaults) { defaults.set(rawValue, forKey: Self.defaultsKey) }
}

/// Four-stage multi-device cascade over the five measured internal devices (`CPU · GPU · MEM · DISK · NET`).
/// The stage is the number of simultaneously faulted devices (capped at 4); critical severity raises the gain
/// inside a stage, never the stage itself.
struct OverloadCascade: Equatable, Sendable {
    static let devices: [MetricID] = [.cpu, .gpu, .memory, .disk, .network]

    /// Faulted devices in device order.
    let faulted: [MetricID]
    /// `0` calm · `1` localized fault · `2` dual cascade · `3` systemic overload · `4` total meltdown.
    let stage: Int
    let critical: Bool

    init(faults: [MetricID: ComponentFault]) {
        faulted = Self.devices.filter { (faults[$0] ?? .none) != .none }
        stage = min(4, faulted.count)
        critical = faulted.contains { faults[$0] == .critical }
    }

    init(_ strain: SystemStrain) { self.init(faults: strain.faults) }

    /// Die-to-die bridge bolts: one for a dual cascade, a chain for systemic overload, every pair at meltdown.
    var bridges: [(MetricID, MetricID)] {
        switch stage {
        case 2: return [(faulted[0], faulted[1])]
        case 3: return [(faulted[0], faulted[1]), (faulted[1], faulted[2])]
        case 4...:
            return faulted.indices.flatMap { i in faulted.indices.filter { $0 > i }.map { (faulted[i], faulted[$0]) } }
        default: return []
        }
    }
}

/// The resolved overload VFX budget for one frame: cascade stage × ICE Shield, with Reduce Motion and Increase
/// Contrast always applied on top. Every value is non-decreasing in the stage and in the ICE level.
struct OverloadVFX: Equatable, Sendable {
    let cascade: OverloadCascade
    let ice: ICEShieldLevel
    let options: DisplayOptions

    init(_ cascade: OverloadCascade, ice: ICEShieldLevel, options: DisplayOptions) {
        self.cascade = cascade
        self.ice = ice
        self.options = options
    }

    init(_ strain: SystemStrain, ice: ICEShieldLevel, options: DisplayOptions) {
        self.init(OverloadCascade(strain), ice: ice, options: options)
    }

    var stage: Int { cascade.stage }
    /// `0` when sealed or under Increase Contrast (no glow, embers, arcs or vignette at all).
    var gain: Float { options.increaseContrast ? 0 : ice.multiplier }
    /// Moving VFX (sparks, arcs, heartbeat, pulse) only without Reduce Motion.
    var kinetic: Bool { gain > 0 && !options.reduceMotion }

    /// Per-stage intensity ramp for die embers and bolts (critical severity adds 5 % from a dual cascade up).
    /// `.standard` stays below the 8-bit `2.0` ceiling at meltdown so `.raw` still reads brighter.
    var stageGain: Float {
        let ramp: [Float] = [0, 1, 1.06, 1.12, 1.18]
        return ramp[stage] * (cascade.critical && stage >= 2 ? 1.05 : 1)
    }

    /// Additive VFX intensity (`0..<2`, 8-bit on the GPU).
    func intensity(_ base: Float) -> Float { min(1.99, base * stageGain * gain) }

    /// Outer-bezel corner L-bracket embers (dual cascade and up).
    var cornerEmbers: Int { kinetic && stage >= 2 ? 4 : 0 }
    /// Top / corner rim crackle bolts (systemic overload and up).
    var rimArcs: Int { kinetic && stage >= 3 ? (stage >= 4 ? 3 : 2) : 0 }
    /// Die bridge bolts (dual cascade and up).
    var bridgeArcs: Int { kinetic ? cascade.bridges.count : 0 }
    /// Heartbeat edge vignette (systemic overload and up).
    var fury: Float {
        guard kinetic else { return 0 }
        let base: Float = stage >= 4 ? 0.95 : stage == 3 ? 0.55 : 0
        return min(1, base * ice.multiplier)
    }
    /// Blackwall corner bleed (total meltdown only).
    var blackwall: Float { kinetic && stage >= 4 ? min(1, 0.85 * ice.multiplier) : 0 }
    /// Rate-limited `.impact` + EMP shockwave on the escalation edge into total meltdown.
    var impact: Bool { kinetic && stage >= 4 }

    /// Static `z = -36` grid heat `0...1` (a color, so it survives Reduce Motion and `.seal`).
    static func gridHeat(stage: Int, load: DeckLoad) -> Float {
        // 0.5 is pure amber; overload (0.85) is mostly deep crimson; meltdown / cyberpsychosis is fully crimson.
        let byStage: [Float] = [0, 0, 0.5, 0.85, 1]
        let byLoad: [Float] = [0, 0.5, 0.85, 1]
        return max(byStage[min(4, max(0, stage))], byLoad[load.rawValue])
    }
}

/// The semantic load ladder of the bezel rim and the `Z0 SYS` rail readout (score and worst severity).
enum DeckLoad: Int, Comparable, Sendable {
    case normal, elevated, overload, cyberpsychosis

    static let cyberpsychosisScore = 90

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    init(score: Int, worst: ComponentFault) {
        if score >= Self.cyberpsychosisScore { self = .cyberpsychosis }
        else if score >= SystemStrain.overdriveScore || worst == .critical { self = .overload }
        else if score >= SystemStrain.elevatedScore || worst == .warning { self = .elevated }
        else { self = .normal }
    }

    init(_ strain: SystemStrain, alerts: ComponentFault = .none) {
        self.init(score: strain.score, worst: max(strain.faults.values.max() ?? .none, alerts))
    }

    /// Rim / rail ink: calm cyan (35 %), amber, crimson `#FF3052`.
    var ink: ColorRGBA {
        switch self {
        case .normal: Ink.cyan.rgba.opacity(0.35)
        case .elevated: Ink.amber.rgba
        case .overload, .cyberpsychosis: SwiftalBezelFrame.criticalRim
        }
    }

    /// `Z0` rail tag: `SYS`, or `OVR` in cyberpsychosis.
    func railTag(_ stratum: PanelStratum) -> String { self == .cyberpsychosis ? "OVR" : stratum.tag }

    /// Numeric strain readout beside the tag from overload up (`SYS 84`, `OVR 96`).
    func readout(score: Int) -> String? { self >= .overload ? "\(min(100, max(0, score)))" : nil }
}

/// Deep crimson of the hottest `z = -36` grid (restrained; never the bright critical rim).
extension DeckLoad {
    static let deepCrimson = ColorRGBA(r: 0.72, g: 0.07, b: 0.16)

    /// Cyan → amber → deep crimson at `heat` `0...1`.
    static func heatInk(_ heat: Float) -> ColorRGBA {
        let h = SwiftalSharedComponents.clamp01(heat)
        return h < 0.5 ? SwiftalSharedComponents.lerpColor(Ink.cyan.rgba, Ink.amber.rgba, h * 2)
            : SwiftalSharedComponents.lerpColor(Ink.amber.rgba, deepCrimson, (h - 0.5) * 2)
    }
}
