import AppKit
import Combine

enum CyberSoundCue: String, CaseIterable, Equatable, Sendable {
    case crtOn, crtOff, select, toggle, success, warning

    fileprivate var duration: Double {
        switch self {
        case .crtOn: 0.240
        case .crtOff: 0.190
        case .select: 0.055
        case .toggle: 0.070
        case .success: 0.150
        case .warning: 0.180
        }
    }

    fileprivate var cooldown: Double {
        switch self {
        case .warning: 1.5
        case .crtOn, .crtOff: 0.08
        case .select, .toggle: 0.03
        case .success: 0.15
        }
    }
}

enum CyberSynth {
    static let sampleRate = 44_100

    static func render(_ cue: CyberSoundCue) -> [Double] {
        let count = Int((cue.duration * Double(sampleRate)).rounded())
        let end = Double(count - 1) / Double(sampleRate)
        return (0..<count).map { index in
            sample(cue, at: Double(index) / Double(sampleRate), end: end)
        }
    }

    static func wavData(for cue: CyberSoundCue) -> Data {
        let samples = render(cue)
        let peak = samples.reduce(0.0) { max($0, abs($1)) }
        let gain = peak > 0 ? 0.30 / peak : 0
        let pcm = samples.map { sample -> Int16 in
            let value = min(0.95, max(-0.95, sample * gain))
            return Int16((value * Double(Int16.max)).rounded()).littleEndian
        }

        let byteCount = UInt32(pcm.count * 2)
        var data = Data(capacity: 44 + Int(byteCount))
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(36 + byteCount)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1)) // Linear PCM
        append(UInt16(1)) // Mono
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))
        append(UInt16(2)) // Bytes per frame
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(byteCount)
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    private static func ramp(_ x: Double) -> Double {
        let u = min(1, max(0, x))
        return u * u * (3 - 2 * u)
    }

    private static func sample(_ cue: CyberSoundCue, at t: Double, end: Double) -> Double {
        let tau = 2 * Double.pi
        // Each layer has its own attack and release, including delayed notes.
        func envelope(_ start: Double, _ stop: Double, decay: Double) -> Double {
            ramp((t - start) / 0.003) * ramp((stop - t) / 0.008) * exp(-decay * (t - start))
        }
        func note(_ hz: Double, from start: Double, to stop: Double, decay: Double, third: Double) -> Double {
            let phase = tau * hz * (t - start)
            return envelope(start, stop, decay: decay) * (sin(phase) + third * sin(3 * phase))
        }
        // Integrate frequency to preserve phase and hit both pitch endpoints.
        func sweep(_ from: Double, _ to: Double, over length: Double) -> Double {
            tau * t * (from + 0.5 * (to - from) * t / length)
        }

        switch cue {
        case .crtOn:
            let thump = envelope(0, end, decay: 13) * sin(sweep(95, 42, over: end))
            let phase = sweep(320, 1480, over: 0.12)
            let chime = envelope(0, 0.12, decay: 7) * (sin(phase) - sin(3 * phase) / 9)
            let shimmer = note(1480, from: 0.105, to: end, decay: 22, third: 0.06)
                + note(1492, from: 0.105, to: end, decay: 24, third: 0)
            return thump + 0.55 * chime + 0.12 * shimmer
        case .crtOff:
            let rate = log(110.0 / 1320) / end
            let phase = tau * 1320 * expm1(rate * t) / rate
            let pinch = note(2100, from: end - 0.018, to: end, decay: 145, third: 0.08)
            return envelope(0, end, decay: 7) * sin(phase) + 0.28 * pinch
        case .select:
            let phase = sweep(1120, 1680, over: end)
            return envelope(0, end, decay: 65) * (sin(phase) + 0.09 * sin(3 * phase))
        case .toggle:
            return note(880, from: 0, to: 0.032, decay: 45, third: 0.12)
                + note(1320, from: 0.029, to: end, decay: 50, third: 0.08)
        case .success:
            return note(587.33, from: 0, to: 0.083, decay: 16, third: 0.04)
                + note(880, from: 0.065, to: end, decay: 18, third: 0.12)
        case .warning:
            // Keep only the lowest odd partials of a square pulse for a soft edge.
            return note(420, from: 0, to: 0.078, decay: 14, third: 0.22)
                + note(310, from: 0.094, to: end, decay: 14, third: 0.22)
        }
    }
}

@MainActor
private final class CyberSoundEngine {
    private let now: () -> Double
    private let playData: (CyberSoundCue, Data) -> Void
    private var buffers: [CyberSoundCue: Data] = [:]
    private var nextAllowed: [CyberSoundCue: Double] = [:]

    init(now: @escaping () -> Double, playData: ((CyberSoundCue, Data) -> Void)?) {
        self.now = now
        self.playData = playData ?? Self.live
    }

    private static let activePlayback = ActiveSoundRetainer()

    private static func live(_ cue: CyberSoundCue, data: Data) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        activePlayback.play(data)
    }

    private final class ActiveSoundRetainer: NSObject, NSSoundDelegate, @unchecked Sendable {
        private var playing: [ObjectIdentifier: NSSound] = [:]

        func play(_ data: Data) {
            guard let sound = NSSound(data: data) else { return }
            let key = ObjectIdentifier(sound)
            sound.delegate = self
            playing[key] = sound
            if !sound.play() { playing.removeValue(forKey: key) }
        }

        nonisolated func sound(_ sound: NSSound, didFinishPlaying flag: Bool) {
            let key = ObjectIdentifier(sound)
            DispatchQueue.main.async { self.playing.removeValue(forKey: key) }
        }
    }

    func play(_ cue: CyberSoundCue) {
        let time = now()
        if let deadline = nextAllowed[cue], time < deadline { return }
        nextAllowed[cue] = time + cue.cooldown
        if buffers[cue] == nil {
            buffers[cue] = CyberSynth.wavData(for: cue)
        }
        if let data = buffers[cue] {
            playData(cue, data)
        }
    }
}

@MainActor
final class CyberSoundPlayer: ObservableObject {
    nonisolated static let defaultsKey = "soundEffectsEnabled"
    static let shared = CyberSoundPlayer()

    @Published private(set) var isEnabled: Bool
    private let defaults: UserDefaults
    private let engine: CyberSoundEngine

    init(
        defaults: UserDefaults = .standard,
        now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
        playData: ((CyberSoundCue, Data) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.isEnabled = Self.loadEnabled(from: defaults)
        self.engine = CyberSoundEngine(now: now, playData: playData)
    }

    nonisolated static func loadEnabled(from defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) == nil || defaults.bool(forKey: defaultsKey)
    }

    func setEnabled(_ enabled: Bool, playFeedback: Bool = true) {
        let changed = isEnabled != enabled
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.defaultsKey)
        if changed && enabled && playFeedback {
            play(.toggle)
        }
    }

    func play(_ cue: CyberSoundCue) {
        guard isEnabled else { return }
        engine.play(cue)
    }
}
