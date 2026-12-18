import AVFAudio
import Foundation
import Swiftal
import Testing
@testable import CydeckMenu

struct GravityTests {
    @Test func theReceivingWindowOwnsTheBurstAndRelaunchSeeksPastElapsedSound() throws {
        let start = 819_112_256.125
        var notice = UpdateNotice(phase: .verifying, release: nil)
        #expect(UpdateSound(notice) == nil)
        notice.phase = .ready
        notice.verifiedAt = start
        let ready = try #require(UpdateSound(notice))
        #expect(ready.cue == .absorb)
        #expect(ready.schedule(at: start + 4.25)?.offset == 4.25)
        #expect(ready.schedule(at: start + UpdateEcho.assemblyDuration) == nil)
        notice.phase = .installing
        notice.transit = .departing(commit: start + 4, release: start + 9)
        let compressed = try #require(UpdateSound(notice))
        #expect(compressed.cue == .absorb)
        #expect(compressed.schedule(at: start + 6) == nil)
        notice.phase = .complete
        notice.transit = .arriving(origin: .zero, release: start + 9)
        let arrival = try #require(UpdateSound(notice))
        #expect(arrival.cue == .burst)
        #expect(arrival.schedule(at: start + 8)?.delay == 1)
        #expect(arrival.schedule(at: start + 9.375)?.offset == 0.375)
        #expect(arrival.schedule(at: start + 9 + ParticleAttraction.burstDuration) == nil)
        notice.transit = nil
        #expect(UpdateSound(notice) == nil)
    }

    /// Use the production decoder but intercept the output before it reaches the speakers.
    private final class Sink: AVAudioPlayer {
        var scheduled = [Double]()
        var immediate = 0
        override func prepareToPlay() -> Bool { true }
        override func play(atTime time: TimeInterval) -> Bool { scheduled.append(time); return true }
        override func play() -> Bool { immediate += 1; return true }
    }

    @MainActor @Test func aVisibleUpdateHasOneSoundAndHonorsMuteAndElapsedTime() async throws {
        let id = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        defaults.set(true, forKey: CyberSoundPlayer.defaultsKey)
        let settings = CyberSoundPlayer(defaults: defaults)
        var visible = false, time = 100.0, outputs = [Sink]()
        let audio = UpdateSoundPlayer(settings: settings, visible: { visible }, now: { time }, display: { .init() }) {
            let sink = try Sink(data: $0)
            outputs.append(sink)
            return sink
        }
        let event = UpdateNotice(phase: .complete, release: nil, transit: .arriving(origin: .zero, release: 101))
        audio.setNotice(event)
        #expect(audio.delivery == nil && outputs.isEmpty)
        visible = true
        audio.refresh()
        audio.setNotice(event)
        await audio.delivery?.value
        let first = try #require(outputs.first)
        #expect(outputs.count == 1 && first.scheduled.count == 1 && first.immediate == 0)
        settings.setEnabled(false, playFeedback: false)
        audio.setNotice(event)
        #expect(outputs.count == 1 && audio.delivery == nil)
        time = 102.25
        settings.setEnabled(true, playFeedback: false)
        await audio.delivery?.value
        #expect(outputs.count == 2 && outputs.last?.immediate == 1)
        #expect(abs((outputs.last?.currentTime ?? 0) - 1.25) < 0.01)
        time = 105
        audio.refresh()
        audio.setNotice(event)
        #expect(audio.delivery == nil && outputs.count == 2)
    }

    @Test func absorptionTightensAndTheImpactSpreadsInStereo() throws {
        for cue in [UpdateSound.Cue.absorb, .burst] {
            let wav = try #require(CyberSynth.updateWave(cue))
            let decoded = try AVAudioPlayer(data: wav)
            #expect(decoded.numberOfChannels == 2)
            #expect(abs(decoded.duration - cue.duration) < 0.001)
            let samples = wav.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
            #expect(samples.count == 2 * Int(cue.duration * Double(CyberSynth.sampleRate)))
            #expect(samples.prefix(2).allSatisfy { $0 == 0 } && samples.suffix(2).allSatisfy { $0 == 0 })
            let peak = Double(samples.map { abs(Int($0)) }.max() ?? 0) / Double(Int16.max)
            #expect(peak > 0.035 && peak < 0.65)
            func energy(_ from: Double, _ to: Double) -> (power: Double, width: Double) {
                let first = Int(from * Double(CyberSynth.sampleRate))
                let end = Int(to * Double(CyberSynth.sampleRate))
                var sum = 0.0, difference = 0.0
                for i in first..<end {
                    let l = Double(samples[i * 2]), r = Double(samples[i * 2 + 1])
                    sum += l*l + r*r
                    difference += (l-r)*(l-r)
                }
                return (sum / Double(end - first), difference / max(1, sum))
            }
            if cue == .absorb {
                let first = energy(0.10 * cue.duration, 0.23 * cue.duration)
                let last = energy(0.72 * cue.duration, 0.86 * cue.duration)
                #expect(first.power > 0 && last.power > first.power * 2)
                #expect(first.width > last.width * 2)
            } else {
                #expect(energy(0.1, 0.45).width > energy(0, 0.04).width * 2)
                #expect(energy(0, 0.3).power > energy(1.6, 2.6).power * 20)
            }
            if let root = ProcessInfo.processInfo.environment["CYDECK_UPDATE_AUDIO_EXPORT"] {
                try wav.write(to: URL(fileURLWithPath: root).appendingPathComponent(cue.rawValue + ".wav"))
            }
        }
    }
}
