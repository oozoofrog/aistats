import Foundation
import os
import Testing
@testable import AIStatsMenu

struct CyberSoundTests {
    private func stereoSamples(_ wav: Data) -> [Int] {
        stride(from: 44, to: wav.count, by: 2).map { offset in
            let bits = UInt16(wav[offset]) | (UInt16(wav[offset + 1]) << 8)
            return Int(Int16(bitPattern: bits))
        }
    }

    @Test func waveHeadersAndSignal() throws {
        var prefixes = Set<Data>()
        for cue in CyberSoundCue.allCases {
            let wav = CyberSynth.wavData(for: cue)
            #expect(wav == CyberSynth.wavData(for: cue))
            let frames = Int((cue.duration * Double(CyberSynth.sampleRate)).rounded())
            let expectedBytes = frames * CyberSynth.channels * 2
            try #require(wav.count == 44 + expectedBytes)

            func size(at offset: Int) -> Int {
                Int(wav.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) })
            }
            #expect(String(decoding: wav[0..<4], as: UTF8.self) == "RIFF")
            #expect(size(at: 4) == wav.count - 8)
            #expect(String(decoding: wav[8..<16], as: UTF8.self) == "WAVEfmt ")
            #expect(size(at: 16) == 16)
            #expect(Array(wav[20..<24]) == [1, 0, 2, 0]) // Linear PCM, 2 channels (stereo)
            #expect(size(at: 24) == 44_100)
            #expect(size(at: 28) == 44_100 * 4)
            #expect(Array(wav[32..<36]) == [4, 0, 16, 0]) // blockAlign=4, 16-bit
            #expect(String(decoding: wav[36..<40], as: UTF8.self) == "data")
            #expect(size(at: 40) == expectedBytes)

            let pcm = stereoSamples(wav)
            #expect(pcm.first == 0)
            #expect(pcm.last == 0)
            let peak = try #require(pcm.map(abs).max())
            let scale = Double(Int16.max)
            #expect((0.38...0.56).contains(Double(peak) / scale))
            let energy = pcm.reduce(0.0) { $0 + Double($1 * $1) }
            #expect(sqrt(energy / Double(pcm.count)) / scale > 0.015)

            // Every cue must have a distinct waveform.
            prefixes.insert(wav.subdata(in: 44..<(44 + min(4096, expectedBytes))))
        }
        #expect(prefixes.count == CyberSoundCue.allCases.count)
    }

    @Test func finiteSamplesAndSmoothEdges() throws {
        for cue in CyberSoundCue.allCases {
            let signal = CyberSynth.render(cue)
            try #require(signal.count > 200)
            #expect(signal.allSatisfy { $0.isFinite })
            let peak = try #require(signal.map(abs).max())
            // First 0.3 ms and last 1.5 ms stay smoothly tapered below peak.
            #expect(signal.prefix(13).allSatisfy { abs($0) < 0.25 * peak })
            #expect(signal.suffix(66).allSatisfy { abs($0) < 0.15 * peak })
        }
    }

    @Test func darkSpectralProfileAndDoublePulseWarning() throws {
        func bandEnergy(_ signal: [Double], hz: Double) -> Double {
            let w0 = 2.0 * Double.pi * hz / Double(CyberSynth.sampleRate)
            var re = 0.0, im = 0.0
            for (i, s) in signal.enumerated() where i % 2 == 0 {
                re += s * cos(w0 * Double(i))
                im += s * sin(w0 * Double(i))
            }
            return hypot(re, im)
        }

        // CRT On must carry heavy analog sub/low-mid weight (<180 Hz) over bright high mids.
        let on = CyberSynth.render(.crtOn)
        let onSub = bandEnergy(on, hz: 55) + bandEnergy(on, hz: 82) + bandEnergy(on, hz: 123)
        let onToyMid = bandEnergy(on, hz: 1500)
        #expect(onSub > onToyMid * 3.0)

        // Select must carry heavy low-mid switch thump (90-140 Hz) + warm matte mechanical transient.
        let sel = CyberSynth.render(.select)
        #expect(bandEnergy(sel, hz: 105) + bandEnergy(sel, hz: 135) > 1.0)
        #expect(bandEnergy(sel, hz: 1750) > 0.05)

        // Warning must have a distinct dip between its two heavy stutter pulses (~126-152ms).
        let warn = CyberSynth.render(.warning)
        func rms(_ slice: ArraySlice<Double>) -> Double {
            sqrt(slice.reduce(0.0) { $0 + $1 * $1 } / Double(slice.count))
        }
        let pulse1 = rms(warn[441..<4500])
        let valley = rms(warn[5650..<6650])
        let pulse2 = rms(warn[7200..<11500])
        #expect(pulse1 > valley * 1.8)
        #expect(pulse2 > valley * 1.8)
    }

    @MainActor
    private func withDefaults(_ test: (UserDefaults) async throws -> Void) async throws {
        let suite = "CyberSoundTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await test(defaults)
    }

    @Test @MainActor func persistenceMuteAndFeedback() async throws {
        try await withDefaults { defaults in
            var played: [CyberSoundCue] = []
            var clockReads = 0
            let player = CyberSoundPlayer(defaults: defaults, now: {
                clockReads += 1
                return 0
            }, playData: { cue, _ in played.append(cue) })
            #expect(defaults.object(forKey: "soundEffectsEnabled") == nil)
            #expect(player.isEnabled)
            player.setEnabled(false)
            #expect(!player.isEnabled)
            #expect(!CyberSoundPlayer.loadEnabled(from: defaults))
            for cue in CyberSoundCue.allCases { player.play(cue) }
            #expect(clockReads == 0)
            #expect(played.isEmpty)

            player.setEnabled(true, playFeedback: false)
            #expect(played.isEmpty)
            #expect(defaults.object(forKey: "soundEffectsEnabled") as? Bool == true)
            #expect(CyberSoundPlayer.loadEnabled(from: defaults))
            player.setEnabled(false)
            player.setEnabled(true)
            player.setEnabled(true)
            #expect(player.isEnabled)
            await player.waitForPlayback()
            #expect(played == [.toggle])
        }
    }

    @Test @MainActor func firstUseSynthesizesOncePerCueOffMainThread() async throws {
        try await withDefaults { defaults in
            let counts = OSAllocatedUnfairLock(initialState: [CyberSoundCue: Int]())
            var time = 0.0
            var played: [CyberSoundCue] = []
            let player = CyberSoundPlayer(defaults: defaults, now: { time }, synthesize: { cue in
                #expect(!Thread.isMainThread)
                counts.withLock { $0[cue, default: 0] += 1 }
                return CyberSynth.wavData(for: cue)
            }, playData: { cue, _ in played.append(cue) })
            let cues = CyberSoundCue.allCases
            for cue in cues { player.play(cue) }
            time = 2
            for cue in cues { player.play(cue) }
            #expect(played.isEmpty)
            await player.waitForPlayback()
            #expect(played == cues + cues)
            for cue in cues { #expect(counts.withLock { $0[cue] } == 1) }
        }
    }

    @Test @MainActor func muteInvalidatesPendingPlaybackEvenAfterReenable() async throws {
        try await withDefaults { defaults in
            var played: [CyberSoundCue] = []
            let player = CyberSoundPlayer(defaults: defaults, playData: { cue, _ in played.append(cue) })
            player.play(.select)
            player.setEnabled(false)
            player.setEnabled(true, playFeedback: false)
            player.play(.crtOn)
            await player.waitForPlayback()
            #expect(played == [.crtOn])
        }
    }

    @Test @MainActor func perCueCooldownAndPlaybackData() async throws {
        try await withDefaults { defaults in
            var time = 0.0
            var played: [CyberSoundCue] = []
            let player = CyberSoundPlayer(defaults: defaults, now: { time }, playData: { cue, data in
                #expect(data == CyberSynth.wavData(for: cue))
                played.append(cue)
            })
            let cues = CyberSoundCue.allCases
            for cue in cues { player.play(cue) }
            #expect(played.isEmpty)
            await player.waitForPlayback()
            #expect(played == cues)
            played.removeAll()
            for cue in cues { player.play(cue) }
            await player.waitForPlayback()
            #expect(played.isEmpty)
            for (deadline, group) in [(0.03, [CyberSoundCue.select, .toggle]), (0.08, [.crtOn, .crtOff]),
                                      (0.15, [.success]), (1.5, [.warning])] {
                time = deadline - 0.001
                for cue in group { player.play(cue) }
                await player.waitForPlayback()
                #expect(played.isEmpty)
                time = deadline
                for cue in group { player.play(cue) }
                await player.waitForPlayback()
                #expect(played == group)
                played.removeAll()
            }
        }
    }
}
