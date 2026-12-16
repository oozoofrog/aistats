import AppKit
import Combine
import Foundation

enum CyberSoundCue: String, CaseIterable, Equatable, Sendable {
    case crtOn, crtOff, select, toggle, success, warning

    var duration: Double {
        switch self {
        case .crtOn: 0.460
        case .crtOff: 0.360
        case .select: 0.085
        case .toggle: 0.165
        case .success: 0.400
        case .warning: 0.380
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

/// Heavy Lo-Fi Analog Synth × Cyberpunk 2077 procedural UI synthesizer.
/// Combines detuned poly-saw/pulse analog oscillators, 4-pole cascaded resonant low-pass
/// filtering, asymmetric tape saturation, subtle pitch wow/drift, lo-fi DAC decimation,
/// warm tape-hiss mechanical transients, and a dark low-passed stereo tape chamber.
enum CyberSynth {
    static let sampleRate = 44_100
    static let channels = 2

    /// Renders stereo interleaved `[L0, R0, L1, R1, ...]` normalized float samples in `-1...1`.
    static func renderStereo(_ cue: CyberSoundCue) -> [Double] {
        let frames = Int((cue.duration * Double(sampleRate)).rounded())
        let dt = 1.0 / Double(sampleRate)
        var left = [Double](repeating: 0, count: frames)
        var right = [Double](repeating: 0, count: frames)

        switch cue {
        case .crtOn:
            synthesizeCRTOn(&left, &right, frames: frames, dt: dt)
        case .crtOff:
            synthesizeCRTOff(&left, &right, frames: frames, dt: dt)
        case .select:
            synthesizeSelect(&left, &right, frames: frames, dt: dt)
        case .toggle:
            synthesizeToggle(&left, &right, frames: frames, dt: dt)
        case .success:
            synthesizeSuccess(&left, &right, frames: frames, dt: dt)
        case .warning:
            synthesizeWarning(&left, &right, frames: frames, dt: dt)
        }

        // Remove any DC offset introduced by asymmetric analog tape saturation.
        removeDC(&left)
        removeDC(&right)

        // Smooth edge fades (0.8 ms attack guard, 8 ms release guard) for zero click artifacts.
        let attackFrames = max(1, Int(0.0008 * Double(sampleRate)))
        let releaseFrames = max(1, Int(0.008 * Double(sampleRate)))
        for i in 0..<frames {
            var env = 1.0
            if i < attackFrames {
                let u = Double(i) / Double(attackFrames)
                env *= u * u * (3 - 2 * u)
            }
            let rem = frames - 1 - i
            if rem < releaseFrames {
                let u = Double(rem) / Double(releaseFrames)
                env *= u * u * (3 - 2 * u)
            }
            left[i] *= env
            right[i] *= env
        }
        left[0] = 0; right[0] = 0
        left[frames - 1] = 0; right[frames - 1] = 0

        var out = [Double](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            out[i * 2] = left[i]
            out[i * 2 + 1] = right[i]
        }
        return out
    }

    /// Mono fold-down for tests and spectral inspection.
    static func render(_ cue: CyberSoundCue) -> [Double] {
        let stereo = renderStereo(cue)
        let frames = stereo.count / 2
        return (0..<frames).map { 0.5 * (stereo[$0 * 2] + stereo[$0 * 2 + 1]) }
    }

    /// Deterministic 44.1 kHz, 16-bit stereo PCM WAV with authoritative UI presence.
    static func wavData(for cue: CyberSoundCue) -> Data {
        let samples = renderStereo(cue)
        let peak = samples.reduce(0.0) { max($0, abs($1)) }
        let targetPeak: Double = switch cue {
        case .select: 0.42
        case .toggle: 0.45
        case .crtOn, .crtOff, .success, .warning: 0.52
        }
        let gain = peak > 0 ? targetPeak / peak : 0
        let pcm = samples.map { sample -> Int16 in
            let value = min(0.95, max(-0.95, sample * gain))
            return Int16((value * Double(Int16.max)).rounded()).littleEndian
        }

        return wave(pcm)
    }

    private static func wave(_ pcm: [Int16]) -> Data {
        let byteCount = UInt32(pcm.count * 2)
        let blockAlign = UInt16(channels * 2)
        let byteRate = UInt32(sampleRate * Int(blockAlign))
        var data = Data(capacity: 44 + Int(byteCount))
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(36 + byteCount)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1)) // Linear PCM
        append(UInt16(channels)) // Stereo
        append(UInt32(sampleRate))
        append(byteRate)
        append(blockAlign)
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(byteCount)
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    /// Long cues stream straight into interleaved PCM. They are generated only for
    /// a visible update, separately from the cache of short UI clicks.
    static func updateWave(_ cue: UpdateSound.Cue) -> Data? {
        let sr = Double(sampleRate)
        let frames = Int((cue.duration * sr).rounded())
        var samples = [Int16](repeating: 0, count: frames * 2)
        var noise = Noise(seed: cue == .absorb ? 0xA57C : 0xC01D)
        var wind = SVF(), stereo = SVF(), rumble = SVF()
        var phase = 0.0, spin = 0.0
        let tau = 2 * Double.pi
        for i in 0..<frames {
            if i % 4096 == 0 && Task.isCancelled { return nil }
            let time = Double(i) / sr
            let u = time / cue.duration
            let mid: Double, side: Double
            let n = noise.next(), diffuse = noise.next()
            switch cue {
            case .absorb:
                // A low turbulent intake with a tightening pitch and narrowing stereo field.
                let pull = smoothstep(u)
                let env = smoothstep(time / 1.3) * smoothstep((1-u)/0.105) * (0.027 + 0.050*pull)
                spin += tau * (0.22 + 1.6*u*u) / sr
                phase += tau * (46 + 27*pull + 0.65*sin(spin)) / sr
                let air = wind.step(n, cutoff: 290 + 610*pull, q: 1.7).bp
                let space = stereo.step(diffuse, cutoff: 770 + 520*pull, q: 1.3).bp
                let bass = rumble.step(n, cutoff: 85 + 52*pull, q: 1.4).bp
                let sweep = 0.66 + 0.34*cos(spin)
                let body = 0.44*sin(phase) + 0.21*sin(2.01*phase) + 0.13*sin(3*phase + 0.5*sin(spin))
                mid = env * (body*(0.73 + 0.27*sweep) + 2.6*bass + (1.25 + sweep)*air)
                side = env * (1 - 0.88*pull) * (space + 0.72*air*sin(spin))
            case .burst:
                // A centered pressure transient, then a wide, rapidly darkening spray.
                phase += tau * (43 + 151*exp(-17*time)) / sr
                let tail = exp(-1.95*time)
                let shell = exp(-5.3*time)
                let edge = exp(-27*time)
                let cutoff = 380 + 3700*exp(-6*time)
                let crack = wind.step(n, cutoff: cutoff, q: 0.88).bp
                let spray = stereo.step(diffuse, cutoff: cutoff*1.18, q: 1.1).bp
                let low = rumble.step(n, cutoff: 128 + 150*shell, q: 1.25).bp
                let env = smoothstep(time/0.003) * smoothstep((1-u)/0.28)
                let punch = (0.25*sin(phase) + 0.072*sin(phase*2.01))*exp(-6.7*time)
                let body = (0.7*low + 0.16*crack)*tail + (0.25*crack + 0.08*n)*edge
                mid = env * tanh(punch + body)
                side = env * 0.31*spray*tail*smoothstep(time/0.115)
            }
            let fade = smoothstep(Double(frames - 1 - i) / 160)
            samples[2*i] = Int16(clamping: Int((mid+side)*fade*32767)).littleEndian
            samples[2*i+1] = Int16(clamping: Int((mid-side)*fade*32767)).littleEndian
        }
        return wave(samples)
    }

    // MARK: - Analog & Lo-Fi DSP Building Blocks

    private struct Noise {
        private var state: UInt64
        init(seed: UInt64) { self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }

        mutating func next() -> Double {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z = z ^ (z >> 31)
            return Double(Int64(bitPattern: z)) / Double(Int64.max)
        }
    }

    /// 2-pole State-Variable Filter.
    private struct SVF {
        var low = 0.0
        var band = 0.0

        mutating func step(_ input: Double, cutoff: Double, q: Double, sr: Double = Double(CyberSynth.sampleRate)) -> (lp: Double, bp: Double, hp: Double) {
            let clamped = min(sr * 0.40, max(25.0, cutoff))
            let f = 2.0 * sin(Double.pi * clamped / sr)
            let damp = min(2.0, max(0.10, 1.0 / max(0.5, q)))
            let high = input - low - damp * band
            band += f * high
            low += f * band
            return (low, band, high)
        }
    }

    /// Cascaded 4-pole warm analog ladder low-pass filter (Moog/Prophet character).
    private struct LadderLP {
        private var stage1 = SVF()
        private var stage2 = SVF()

        mutating func process(_ input: Double, cutoff: Double, q: Double) -> Double {
            let mid = stage1.step(input, cutoff: cutoff, q: max(0.65, q * 0.72)).lp
            return stage2.step(mid, cutoff: cutoff, q: q).lp
        }
    }

    /// Dark lo-fi stereo tape chamber: low-passed feedback reflections darken naturally like magnetic tape.
    private struct DarkTapeChamber {
        private var bufL: [Double]
        private var bufR: [Double]
        private var lpL = SVF()
        private var lpR = SVF()
        private var idx = 0

        init(size: Int = 4096) {
            bufL = [Double](repeating: 0, count: size)
            bufR = [Double](repeating: 0, count: size)
        }

        mutating func process(_ inL: Double, _ inR: Double, wet: Double, feedback: Double, toneCutoff: Double = 1450.0) -> (Double, Double) {
            let n = bufL.count
            // Dark room + dub-tape taps (7ms, 19ms, 37ms L / 10ms, 24ms, 43ms R)
            let tapL = 0.48 * bufL[(idx + n - 311) % n] + 0.34 * bufL[(idx + n - 839) % n] + 0.18 * bufL[(idx + n - 1637) % n]
            let tapR = 0.48 * bufR[(idx + n - 443) % n] + 0.34 * bufR[(idx + n - 1061) % n] + 0.18 * bufR[(idx + n - 1889) % n]
            let darkL = lpL.step(tapL, cutoff: toneCutoff, q: 0.75).lp
            let darkR = lpR.step(tapR, cutoff: toneCutoff, q: 0.75).lp
            bufL[idx] = inL + feedback * (0.76 * darkL + 0.24 * darkR)
            bufR[idx] = inR + feedback * (0.76 * darkR + 0.24 * darkL)
            idx = (idx + 1) % n
            return (inL + wet * darkL, inR + wet * darkR)
        }
    }

    /// Band-limited warm analog sawtooth approximation (rich low/mid harmonics, zero digital harshness).
    private static func warmSaw(_ phase: Double) -> Double {
        sin(phase)
            + 0.50 * sin(2.0 * phase)
            + 0.33 * sin(3.0 * phase)
            + 0.24 * sin(4.0 * phase)
            + 0.17 * sin(5.0 * phase)
            + 0.12 * sin(6.0 * phase)
    }

    /// Warm analog sub-pulse wave (fat hollow odd+even weight).
    private static func warmPulse(_ phase: Double) -> Double {
        sin(phase) + 0.42 * sin(2.0 * phase) + 0.30 * sin(3.0 * phase) + 0.16 * sin(5.0 * phase)
    }

    /// Asymmetric magnetic tape saturation: adds warm 2nd harmonic body and soft-limits peaks.
    private static func tapeDrive(_ x: Double, drive: Double) -> Double {
        let driven = (x + 0.09 * x * x) * drive
        return tanh(driven) / tanh(drive)
    }

    /// Gentle lo-fi DAC bit-depth warmth (quantizes softly without harsh buzzing).
    private static func lofiQuantize(_ x: Double, bits: Double) -> Double {
        let steps = pow(2.0, bits)
        return (x * steps).rounded() / steps
    }

    private static func smoothstep(_ x: Double) -> Double {
        let u = min(1.0, max(0.0, x))
        return u * u * (3.0 - 2.0 * u)
    }

    private static func removeDC(_ buffer: inout [Double]) {
        guard !buffer.isEmpty else { return }
        let mean = buffer.reduce(0, +) / Double(buffer.count)
        for i in buffer.indices { buffer[i] -= mean }
    }

    // MARK: - Heavy Lo-Fi Analog Synth × Cyberpunk Cues

    /// Heavy Analog CRT / Cyberdeck Ignition (460ms):
    /// Massive Moog sub drop (96 -> 43 Hz) + detuned dark E-minor-5th analog saw synth swell
    /// through a 4-pole resonant ladder filter + dusty tape hiss & dark stereo dub chamber.
    private static func synthesizeCRTOn(_ L: inout [Double], _ R: inout [Double], frames: Int, dt: Double) {
        let tau = 2.0 * Double.pi
        var noise = Noise(seed: 0x2077_1001)
        var subLP = LadderLP()
        var synthLPL = LadderLP()
        var synthLPR = LadderLP()
        var dustBP = SVF()
        var chamber = DarkTapeChamber()

        var subP = 0.0
        var s1L = 0.0, s1R = 0.0 // E2 (82.4 Hz) detuned stereo
        var s2L = 0.0, s2R = 0.0 // B2 (123.5 Hz) fifth
        var s3 = 0.0             // E3 (164.8 Hz) octave
        var heldDust = 0.0

        for i in 0..<frames {
            let t = Double(i) * dt
            if i % 3 == 0 { heldDust = noise.next() } // ~14.7 kHz lo-fi tape texture

            // Subtle analog tape pitch wow/drift.
            let wow = 1.0 + 0.004 * sin(tau * 5.2 * t) - 0.012 * exp(-t / 0.055)

            // 1. Massive Moog sub-bass drop (96 -> 43 Hz).
            let subFreq = (43.0 + 54.0 * exp(-t / 0.042)) * wow
            subP += tau * subFreq * dt
            let subEnv = smoothstep(t / 0.009) * exp(-t / 0.21)
            let sub = subLP.process(tapeDrive(warmPulse(subP) * subEnv, drive: 2.5), cutoff: 175.0, q: 1.0)

            // 2. Detuned dark analog poly-saw swell (E2 + B2 + E3) through 4-pole ladder filter.
            s1L += tau * (82.41 * 0.995 * wow) * dt
            s1R += tau * (82.41 * 1.006 * wow) * dt
            s2L += tau * (123.47 * 1.004 * wow) * dt
            s2R += tau * (123.47 * 0.994 * wow) * dt
            s3  += tau * (164.81 * wow) * dt

            let swellEnv = smoothstep((t - 0.012) / 0.045) * exp(-max(0, t - 0.04) / 0.185)
            let cutoff = 210.0 + 1120.0 * smoothstep(t / 0.065) * exp(-t / 0.16)
            let rawL = (0.50 * warmSaw(s1L) + 0.34 * warmSaw(s2L) + 0.22 * warmSaw(s3)) * swellEnv
            let rawR = (0.50 * warmSaw(s1R) + 0.34 * warmSaw(s2R) + 0.22 * warmSaw(s3)) * swellEnv
            let synthL = synthLPL.process(tapeDrive(rawL, drive: 2.2), cutoff: cutoff, q: 2.3)
            let synthR = synthLPR.process(tapeDrive(rawR, drive: 2.2), cutoff: cutoff, q: 2.3)

            // 3. Heavy mechanical CRT relay thump + lo-fi warm static burst at onset.
            let knock = sin(tau * (115.0 - 30.0 * min(1, t / 0.02)) * t) * smoothstep(t / 0.001) * exp(-t / 0.016)
            let dust = dustBP.step(heldDust, cutoff: 1950.0, q: 1.3).bp * (0.28 * exp(-t / 0.022) + 0.045 * exp(-t / 0.22))

            let dryL = tapeDrive(0.76 * sub + 0.56 * synthL + 0.30 * knock + 0.26 * dust, drive: 1.45)
            let dryR = tapeDrive(0.76 * sub + 0.56 * synthR + 0.30 * knock - 0.22 * dust, drive: 1.45)
            let (wetL, wetR) = chamber.process(dryL, dryR, wet: 0.30, feedback: 0.42, toneCutoff: 1300.0)
            L[i] = wetL
            R[i] = wetR
        }
    }

    /// Analog Tape Power-Down / CRT Voltage Drain (360ms):
    /// Pitch-sagging detuned synth chord collapsing from 146 Hz down to 36 Hz as a 4-pole
    /// ladder filter slams shut, ending with a weighty vintage mechanical relay clunk.
    private static func synthesizeCRTOff(_ L: inout [Double], _ R: inout [Double], frames: Int, dt: Double) {
        let tau = 2.0 * Double.pi
        var noise = Noise(seed: 0x2077_1002)
        var lpL = LadderLP()
        var lpR = LadderLP()
        var dustBP = SVF()
        var chamber = DarkTapeChamber()

        var p1L = 0.0, p1R = 0.0, p2 = 0.0, subP = 0.0
        var heldDust = 0.0

        for i in 0..<frames {
            let t = Double(i) * dt
            if i % 4 == 0 { heldDust = noise.next() }
            let sag = pow(max(0.0, 1.0 - t / 0.28), 1.85) // tape-stop pitch collapse

            let baseFreq = 36.0 + 112.0 * sag
            subP += tau * (baseFreq * 0.5) * dt
            p1L += tau * (baseFreq * 0.994) * dt
            p1R += tau * (baseFreq * 1.006) * dt
            p2  += tau * (baseFreq * 1.498) * dt

            let bodyEnv = smoothstep(t / 0.005) * exp(-t / 0.145)
            let cutoff = 95.0 + 1180.0 * pow(sag, 1.5)
            let rawL = (0.55 * warmPulse(subP) + 0.48 * warmSaw(p1L) + 0.28 * warmSaw(p2)) * bodyEnv
            let rawR = (0.55 * warmPulse(subP) + 0.48 * warmSaw(p1R) + 0.28 * warmSaw(p2)) * bodyEnv
            let filtL = lpL.process(tapeDrive(rawL, drive: 2.3), cutoff: cutoff, q: 2.6)
            let filtR = lpR.process(tapeDrive(rawR, drive: 2.3), cutoff: cutoff, q: 2.6)

            // Warm dusty tape hiss + heavy mechanical deck shut-off clunk at 220ms.
            let dust = dustBP.step(heldDust, cutoff: 1450.0, q: 1.2).bp * (0.20 * exp(-t / 0.025) + 0.04 * exp(-t / 0.18))
            let tEnd = t - 0.215
            let clunk = tEnd >= 0
                ? (sin(tau * (108.0 - 34.0 * min(1, tEnd / 0.018)) * tEnd) * exp(-tEnd / 0.017)
                   + 0.35 * dustBP.step(heldDust, cutoff: 1200.0, q: 1.4).bp * exp(-tEnd / 0.006))
                : 0.0

            let dryL = tapeDrive(0.84 * filtL + 0.22 * dust + 0.42 * clunk, drive: 1.4)
            let dryR = tapeDrive(0.84 * filtR - 0.18 * dust + 0.40 * clunk, drive: 1.4)
            let (wetL, wetR) = chamber.process(dryL, dryR, wet: 0.24, feedback: 0.34, toneCutoff: 1050.0)
            L[i] = wetL
            R[i] = wetR
        }
    }

    /// Heavy Lo-Fi Hardware Switch / Implant Slot Click (85ms):
    /// Chunky saturated low-mid mechanical thump (128 -> 66 Hz) + lo-fi DAC-crushed dark synth
    /// transient (low-passed <= 2.4 kHz). Zero high-pitched toy chirp.
    private static func synthesizeSelect(_ L: inout [Double], _ R: inout [Double], frames: Int, dt: Double) {
        let tau = 2.0 * Double.pi
        var noise = Noise(seed: 0x2077_1003)
        var bodyLP = LadderLP()
        var clickBP = SVF()

        var bodyP = 0.0
        var synthP = 0.0
        var heldN = 0.0

        for i in 0..<frames {
            let t = Double(i) * dt
            if i % 3 == 0 { heldN = noise.next() } // vintage 14.7 kHz sampler crunch

            // 1. Heavy industrial switch body (132 -> 64 Hz).
            bodyP += tau * (64.0 + 68.0 * exp(-t / 0.013)) * dt
            let bodyEnv = smoothstep(t / 0.0012) * exp(-t / 0.025)
            let body = bodyLP.process(tapeDrive(warmPulse(bodyP) * bodyEnv, drive: 2.3), cutoff: 340.0, q: 1.1)

            // 2. Warm lo-fi dark synth transient (320 -> 180 Hz, quantized to 9-bit warmth).
            synthP += tau * (180.0 + 160.0 * exp(-t / 0.009)) * dt
            let synthRaw = lofiQuantize(warmSaw(synthP) * exp(-t / 0.016), bits: 8.5)

            // 3. Muted matte mechanical key contact click (1.75 kHz bandpass, 5ms).
            let click = clickBP.step(heldN, cutoff: 1750.0, q: 1.9).bp * exp(-t / 0.0065)

            L[i] = tapeDrive(0.84 * body + 0.28 * synthRaw + 0.34 * click, drive: 1.4)
            R[i] = tapeDrive(0.84 * body + 0.25 * synthRaw + 0.30 * click, drive: 1.4)
        }
    }

    /// Heavy Analog Solenoid Relay + Lo-Fi Synth Latch (165ms):
    /// Weighty mechanical pre-click followed by a dark detuned A2+E3 analog synth lock stab
    /// through a closing resonant filter.
    private static func synthesizeToggle(_ L: inout [Double], _ R: inout [Double], frames: Int, dt: Double) {
        let tau = 2.0 * Double.pi
        var noise = Noise(seed: 0x2077_1004)
        var stabLPL = LadderLP()
        var stabLPR = LadderLP()
        var clickBP = SVF()
        var chamber = DarkTapeChamber()

        var preP = 0.0
        var aL = 0.0, aR = 0.0, eP = 0.0
        var heldN = 0.0

        for i in 0..<frames {
            let t = Double(i) * dt
            if i % 3 == 0 { heldN = noise.next() }

            // Step 1: Chunky mechanical pre-knock (0..34ms).
            preP += tau * (74.0 + 52.0 * exp(-t / 0.010)) * dt
            let pre = sin(preP) * smoothstep(t / 0.001) * exp(-t / 0.016)
            let preClick = clickBP.step(heldN, cutoff: 1650.0, q: 1.8).bp * exp(-t / 0.007)

            // Step 2: Heavy detuned analog synth lock stab at 32ms (A2 110 Hz + E3 164.8 Hz + Sub 55 Hz).
            let t2 = t - 0.032
            var sL = 0.0, sR = 0.0
            if t2 >= 0 {
                let env2 = smoothstep(t2 / 0.002) * exp(-t2 / 0.052)
                aL += tau * (110.0 * 0.995) * dt
                aR += tau * (110.0 * 1.006) * dt
                eP += tau * 164.81 * dt
                let sub2 = sin(aL * 0.5) * env2
                let cutoff = 230.0 + 1350.0 * exp(-t2 / 0.032)
                let rawL = (0.55 * sub2 + 0.50 * warmSaw(aL) * env2 + 0.34 * warmSaw(eP) * env2)
                let rawR = (0.55 * sub2 + 0.50 * warmSaw(aR) * env2 + 0.34 * warmSaw(eP) * env2)
                sL = stabLPL.process(tapeDrive(rawL, drive: 2.3), cutoff: cutoff, q: 2.0)
                sR = stabLPR.process(tapeDrive(rawR, drive: 2.3), cutoff: cutoff, q: 2.0)
            }

            let dryL = tapeDrive(0.42 * pre + 0.30 * preClick + 0.84 * sL, drive: 1.4)
            let dryR = tapeDrive(0.42 * pre + 0.26 * preClick + 0.84 * sR, drive: 1.4)
            let (wetL, wetR) = chamber.process(dryL, dryR, wet: 0.22, feedback: 0.32, toneCutoff: 1200.0)
            L[i] = wetL
            R[i] = wetR
        }
    }

    /// Dark Lo-Fi Blade Runner / Cyberpunk Synth Confirmation (400ms):
    /// Deep 55 Hz (A1) warm analog sub + two moody detuned minor-9th tape-saturated synth chords
    /// bathed in a dark low-passed stereo tape chamber.
    private static func synthesizeSuccess(_ L: inout [Double], _ R: inout [Double], frames: Int, dt: Double) {
        let tau = 2.0 * Double.pi
        var noise = Noise(seed: 0x2077_1005)
        var subLP = LadderLP()
        var padLPL = LadderLP()
        var padLPR = LadderLP()
        var dustBP = SVF()
        var chamber = DarkTapeChamber()

        var subP = 0.0
        var c1L = 0.0, c1R = 0.0, c1Fifth = 0.0
        var c2L = 0.0, c2R = 0.0, c2TopL = 0.0, c2TopR = 0.0
        var heldDust = 0.0

        for i in 0..<frames {
            let t = Double(i) * dt
            if i % 4 == 0 { heldDust = noise.next() }
            let wow = 1.0 + 0.0035 * sin(tau * 4.4 * t)

            // 1. Deep warm A1 (55 Hz) analog sub bed.
            subP += tau * (55.0 * wow) * dt
            let subEnv = smoothstep(t / 0.010) * exp(-t / 0.19)
            let sub = subLP.process(tapeDrive(warmPulse(subP) * subEnv, drive: 2.1), cutoff: 160.0, q: 0.9)

            // 2. Chord 1 at 0ms: dark A2 (110 Hz) + E3 (164.8 Hz) analog saw pad.
            c1L += tau * (110.0 * 0.994 * wow) * dt
            c1R += tau * (110.0 * 1.006 * wow) * dt
            c1Fifth += tau * (164.81 * wow) * dt
            let env1 = smoothstep(t / 0.008) * exp(-t / 0.095)

            // 3. Chord 2 at 72ms: warm Cyberpunk minor-9th resolve (D3 146.8 + A3 220 + C4 261.6 + E4 329.6).
            let t2 = t - 0.072
            var ch2L = 0.0, ch2R = 0.0
            if t2 >= 0 {
                let env2 = smoothstep(t2 / 0.010) * exp(-t2 / 0.145)
                c2L += tau * (146.83 * 0.995 * wow) * dt
                c2R += tau * (146.83 * 1.005 * wow) * dt
                c2TopL += tau * (261.63 * 0.996 * wow) * dt
                c2TopR += tau * (329.63 * 1.004 * wow) * dt
                ch2L = (0.48 * warmSaw(c2L) + 0.34 * warmSaw(c2TopL) + 0.22 * sin(c2TopR)) * env2
                ch2R = (0.48 * warmSaw(c2R) + 0.34 * warmSaw(c2TopR) + 0.22 * sin(c2TopL)) * env2
            }

            let cutoff = 320.0 + 1280.0 * exp(-max(0, t - 0.05) / 0.14)
            let padRawL = (0.48 * warmSaw(c1L) + 0.30 * warmSaw(c1Fifth)) * env1 + ch2L
            let padRawR = (0.48 * warmSaw(c1R) + 0.30 * warmSaw(c1Fifth)) * env1 + ch2R
            let padL = padLPL.process(tapeDrive(padRawL, drive: 2.0), cutoff: cutoff, q: 1.9)
            let padR = padLPR.process(tapeDrive(padRawR, drive: 2.0), cutoff: cutoff, q: 1.9)

            let dust = dustBP.step(heldDust, cutoff: 1800.0, q: 1.1).bp * 0.06 * exp(-t / 0.22)
            let dryL = tapeDrive(0.72 * sub + 0.64 * padL + dust, drive: 1.35)
            let dryR = tapeDrive(0.72 * sub + 0.64 * padR - dust, drive: 1.35)
            let (wetL, wetR) = chamber.process(dryL, dryR, wet: 0.34, feedback: 0.44, toneCutoff: 1350.0)
            L[i] = wetL
            R[i] = wetR
        }
    }

    /// Heavy Industrial Cyberware Overload / Relic Glitch Warning (380ms):
    /// Double-stutter overdriven D2+G#2 tritone sub-saw bass + lo-fi 4.4 kHz crushed static
    /// through a snarling resonant low-mid filter and dark tape chamber.
    private static func synthesizeWarning(_ L: inout [Double], _ R: inout [Double], frames: Int, dt: Double) {
        let tau = 2.0 * Double.pi
        var noise = Noise(seed: 0x2077_1006)
        var bassLPL = LadderLP()
        var bassLPR = LadderLP()
        var gritBP = SVF()
        var chamber = DarkTapeChamber()

        var subP = 0.0
        var saw1L = 0.0, saw1R = 0.0
        var tritoneP = 0.0
        var heldNoise = 0.0
        var heldMixL = 0.0, heldMixR = 0.0

        for i in 0..<frames {
            let t = Double(i) * dt
            if i % 10 == 0 { heldNoise = noise.next() } // harsh 4.4 kHz lo-fi crunch

            // Double heavy industrial stutter: pulse 1 (0..124ms), dark gap (124..156ms), pulse 2 (156..365ms).
            let gate1 = t < 0.124 ? smoothstep(t / 0.0025) * smoothstep((0.124 - t) / 0.007) * exp(-t / 0.095) : 0.0
            let t2 = t - 0.156
            let gate2 = t2 >= 0 ? smoothstep(t2 / 0.0025) * exp(-t2 / 0.115) : 0.0
            let gate = gate1 + 0.96 * gate2
            let localT = t < 0.156 ? t : t2
            let shift = t < 0.156 ? 1.0 : 0.891 // drops a whole step on 2nd hit for ominous weight

            // 1. Subterranean D2 (73.4 Hz) + tritone G#2 (103.8 Hz) overdriven analog saw bass.
            let base = (73.42 * shift) * (1.0 + 0.25 * exp(-max(0, localT) / 0.018))
            subP += tau * (base * 0.5) * dt
            saw1L += tau * (base * 0.992) * dt
            saw1R += tau * (base * 1.009) * dt
            tritoneP += tau * (base * 1.414) * dt

            let cutoff = 240.0 + 980.0 * exp(-max(0, localT) / 0.048)
            let rawL = (0.68 * warmPulse(subP) + 0.52 * warmSaw(saw1L) + 0.44 * warmSaw(tritoneP)) * gate
            let rawR = (0.68 * warmPulse(subP) + 0.52 * warmSaw(saw1R) + 0.44 * warmSaw(tritoneP)) * gate
            let bassL = bassLPL.process(tapeDrive(rawL, drive: 3.1), cutoff: cutoff, q: 2.4)
            let bassR = bassLPR.process(tapeDrive(rawR, drive: 3.1), cutoff: cutoff, q: 2.4)

            // 2. Lo-fi bit-crushed Relic distortion layer blended with grit static.
            if i % 6 == 0 {
                heldMixL = lofiQuantize(bassL, bits: 4.5)
                heldMixR = lofiQuantize(bassR, bits: 4.5)
            }
            let grit = gritBP.step(heldNoise, cutoff: 1350.0, q: 1.8).bp * exp(-max(0, localT) / 0.036) * gate

            let dryL = tapeDrive(0.76 * bassL + 0.26 * heldMixL + 0.38 * grit, drive: 1.6)
            let dryR = tapeDrive(0.76 * bassR + 0.26 * heldMixR - 0.38 * grit, drive: 1.6)
            let (wetL, wetR) = chamber.process(dryL, dryR, wet: 0.22, feedback: 0.30, toneCutoff: 1100.0)
            L[i] = wetL
            R[i] = wetR
        }
    }
}

@MainActor
private final class CyberSoundEngine {
    private let now: () -> Double
    private let playData: (CyberSoundCue, Data) -> Void
    private let synthesize: @Sendable (CyberSoundCue) -> Data
    // MainActor serializes admission and cache misses. Only the DSP leaves the actor.
    private var buffers: [CyberSoundCue: Task<Data, Never>] = [:]
    private(set) var delivery: Task<Void, Never>?
    private var muteGeneration: UInt64 = 0
    private var nextAllowed: [CyberSoundCue: Double] = [:]

    init(now: @escaping () -> Double, synthesize: @escaping @Sendable (CyberSoundCue) -> Data,
         playData: ((CyberSoundCue, Data) -> Void)?) {
        self.synthesize = synthesize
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
        let buffer = buffers[cue] ?? Task.detached(priority: .userInitiated) { [synthesize] in
            synthesize(cue)
        }
        buffers[cue] = buffer
        // Different cues finish synthesis at different times. Preserve input order.
        delivery = Task { [weak self, previous = delivery, muteGeneration] in
            await previous?.value
            let data = await buffer.value
            guard let self, self.muteGeneration == muteGeneration else { return }
            self.playData(cue, data)
        }
    }

    func mute() {
        muteGeneration &+= 1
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
        synthesize: @escaping @Sendable (CyberSoundCue) -> Data = { CyberSynth.wavData(for: $0) },
        playData: ((CyberSoundCue, Data) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.isEnabled = Self.loadEnabled(from: defaults)
        self.engine = CyberSoundEngine(now: now, synthesize: synthesize, playData: playData)
    }

    nonisolated static func loadEnabled(from defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) == nil || defaults.bool(forKey: defaultsKey)
    }

    func setEnabled(_ enabled: Bool, playFeedback: Bool = true) {
        let changed = isEnabled != enabled
        if !enabled { engine.mute() }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.defaultsKey)
        if changed && enabled && playFeedback {
            play(.toggle)
        }
    }

    func waitForPlayback() async { await engine.delivery?.value }

    func play(_ cue: CyberSoundCue) {
        guard isEnabled else { return }
        engine.play(cue)
    }
}
