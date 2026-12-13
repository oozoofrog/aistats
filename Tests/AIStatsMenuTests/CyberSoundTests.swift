import Foundation
import Testing
@testable import AIStatsMenu

struct CyberSoundTests {
    private func samples(_ wav: Data) -> [Int] {
        stride(from: 44, to: wav.count, by: 2).map { offset in
            let bits = UInt16(wav[offset]) | (UInt16(wav[offset + 1]) << 8)
            return Int(Int16(bitPattern: bits))
        }
    }

    @Test func waveHeadersAndSignal() throws {
        let durations: [CyberSoundCue: Double] = [
            .crtOn: 0.240, .crtOff: 0.190, .select: 0.055,
            .toggle: 0.070, .success: 0.150, .warning: 0.180,
        ]
        #expect(Set(CyberSoundCue.allCases) == Set(durations.keys))
        var prefixes = Set<Data>()
        for (cue, duration) in durations {
            let wav = CyberSynth.wavData(for: cue)
            #expect(wav == CyberSynth.wavData(for: cue))
            let count = Int((duration * 44_100).rounded())
            try #require(wav.count == 44 + count * 2)
            func size(at offset: Int) -> Int {
                Int(wav.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) })
            }
            #expect(String(decoding: wav[0..<4], as: UTF8.self) == "RIFF")
            #expect(size(at: 4) == wav.count - 8)
            #expect(String(decoding: wav[8..<16], as: UTF8.self) == "WAVEfmt ")
            #expect(size(at: 16) == 16)
            #expect(Array(wav[20..<24]) == [1, 0, 1, 0])
            #expect(size(at: 24) == 44_100)
            #expect(size(at: 28) == 88_200)
            #expect(Array(wav[32..<36]) == [2, 0, 16, 0])
            #expect(String(decoding: wav[36..<40], as: UTF8.self) == "data")
            #expect(size(at: 40) == count * 2)

            let pcm = samples(wav)
            #expect(pcm.first == 0)
            #expect(pcm.last == 0)
            let peak = try #require(pcm.map(abs).max())
            let scale = Double(Int16.max)
            #expect((0.24...0.36).contains(Double(peak) / scale))
            let energy = pcm.reduce(0.0) { $0 + Double($1 * $1) }
            #expect(sqrt(energy / Double(count)) / scale > 0.01)
            // Compare equal-length audio so header and duration differences cannot pass this check.
            prefixes.insert(wav.subdata(in: 44..<(44 + 4096)))
        }
        #expect(prefixes.count == 6)
    }

    @Test func finiteSamplesAndSmoothEdges() throws {
        for cue in CyberSoundCue.allCases {
            let signal = CyberSynth.render(cue)
            try #require(signal.count > 88)
            #expect(signal.allSatisfy { $0.isFinite })
            let peak = try #require(signal.map(abs).max())
            // The first 0.5 ms and last 1.5 ms should still be well below peak.
            #expect(signal.prefix(22).allSatisfy { abs($0) < 0.1 * peak })
            #expect(signal.suffix(66).allSatisfy { abs($0) < 0.1 * peak })
        }
    }

    @Test func pitchContoursAndWarningGap() {
        func crossings(_ cue: CyberSoundCue, _ start: Int, _ stop: Int) -> Int {
            let pcm = samples(CyberSynth.wavData(for: cue))
            let window = pcm[(start * 441 / 10)..<(stop * 441 / 10)]
            return zip(window, window.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
        }
        // Positive zero crossings per 20 ms, away from note transitions.
        #expect(crossings(.crtOff, 5, 25) > crossings(.crtOff, 135, 155))
        #expect(crossings(.select, 4, 24) < crossings(.select, 30, 50))
        #expect((17...18).contains(crossings(.toggle, 5, 25)))
        #expect((26...27).contains(crossings(.toggle, 35, 55)))
        #expect((11...12).contains(crossings(.success, 10, 30)))
        #expect((17...18).contains(crossings(.success, 95, 115)))
        #expect((8...9).contains(crossings(.warning, 10, 30)))
        #expect((6...7).contains(crossings(.warning, 110, 130)))
        let warning = samples(CyberSynth.wavData(for: .warning))
        #expect(warning[3528..<3969].allSatisfy { $0 == 0 })
    }

    @MainActor
    private func withDefaults(_ test: (UserDefaults) throws -> Void) throws {
        let suite = "CyberSoundTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try test(defaults)
    }

    @Test @MainActor func persistenceMuteAndFeedback() throws {
        try withDefaults { defaults in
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
            #expect(played == [.toggle])
        }
    }

    @Test @MainActor func perCueCooldownAndPlaybackData() throws {
        try withDefaults { defaults in
            var time = 0.0
            var played: [CyberSoundCue] = []
            let player = CyberSoundPlayer(defaults: defaults, now: { time }) { cue, data in
                #expect(data == CyberSynth.wavData(for: cue))
                played.append(cue)
            }
            let cues = CyberSoundCue.allCases
            for cue in cues { player.play(cue) }
            #expect(played == cues)
            played.removeAll()
            for cue in cues { player.play(cue) }
            #expect(played.isEmpty)
            for (deadline, group) in [(0.03, [CyberSoundCue.select, .toggle]), (0.08, [.crtOn, .crtOff]),
                                      (0.15, [.success]), (1.5, [.warning])] {
                time = deadline - 0.001
                for cue in group { player.play(cue) }
                #expect(played.isEmpty)
                time = deadline
                for cue in group { player.play(cue) }
                #expect(played == group)
                played.removeAll()
            }
        }
    }
}
