import AppKit
import AVFAudio
import Combine
import Swiftal

/// Sound is a function of the same persisted timestamps as the Metal scene.
/// The outgoing process never schedules the incoming process's burst.
struct UpdateSound: Equatable, Sendable {
    enum Cue: String, Sendable {
        case absorb, burst
        var duration: Double {
            switch self {
            case .absorb: UpdateEcho.assemblyDuration
            case .burst: ParticleAttraction.burstDuration
            }
        }
    }

    let cue: Cue
    let start: Double

    init?(_ notice: UpdateNotice) {
        switch notice.transit {
        case .arriving(_, let release):
            cue = .burst
            start = release
        case .departing(let commit, _):
            guard let onset = notice.signalAt ?? notice.verifiedAt else { return nil }
            cue = .absorb
            // A click during infall compresses the remaining motion into the closing swell.
            start = min(onset, commit + ParticleAttraction.compressionDuration - cue.duration)
        case nil:
            guard notice.isGathering || notice.phase == .ready,
                  let onset = notice.signalAt ?? notice.verifiedAt else { return nil }
            cue = .absorb
            start = onset
        }
    }

    func schedule(at time: Double) -> (delay: Double, offset: Double)? {
        guard time < start + cue.duration else { return nil }
        return (max(0, start - time), max(0, time - start))
    }
}

/// One mixer input follows each update across the HUD and main panel.
@MainActor
final class UpdateSoundPlayer: NSObject, AVAudioPlayerDelegate {
    private let visible: () -> Bool
    private let now: () -> Double
    private let display: () -> DisplayOptions
    private let makePlayer: (Data) throws -> AVAudioPlayer
    private var observers = Set<AnyCancellable>()
    private var enabled = false
    private var asleep = false
    private var effect: UpdateSound?
    private var active: UpdateSound?
    private var player: AVAudioPlayer?
    private var synthesis: Task<Data?, Never>?
    private(set) var delivery: Task<Void, Never>?

    init(settings: CyberSoundPlayer, visible: @escaping () -> Bool,
         now: @escaping () -> Double = GPUMotionClock.now,
         display: @escaping () -> DisplayOptions = { .current },
         makePlayer: @escaping (Data) throws -> AVAudioPlayer = { try AVAudioPlayer(data: $0) }) {
        self.visible = visible
        self.now = now
        self.display = display
        self.makePlayer = makePlayer
        super.init()
        settings.$isEnabled.removeDuplicates().sink { [weak self] value in
            self?.enabled = value
            self?.refresh()
        }.store(in: &observers)
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)
            .sink { [weak self] _ in self?.refresh() }.store(in: &observers)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] note in
                self?.asleep = note.name == NSWorkspace.screensDidSleepNotification
                self?.refresh()
            }.store(in: &observers)
        }
        DisplayOptions.observeChanges { [weak self] in self?.refresh() }.store(in: &observers)
    }

    func setNotice(_ notice: UpdateNotice?) {
        effect = notice.flatMap(UpdateSound.init)
        refresh()
    }

    func refresh() {
        let desired = effect.flatMap { track -> UpdateSound? in
            guard enabled, !asleep, track.schedule(at: now()) != nil, visible() else { return nil }
            let options = display()
            return options.gutterEffects && !options.reduceMotion ? track : nil
        }
        guard active != desired else { return }
        active = desired
        synthesis?.cancel()
        synthesis = nil
        delivery?.cancel()
        delivery = nil
        if let previous = player {
            player = nil
            previous.setVolume(0, fadeDuration: 0.035)
            Task {
                try? await Task.sleep(for: .milliseconds(40))
                previous.stop()
            }
        }
        guard let desired else { return }
        let work = Task.detached(priority: .userInitiated) { CyberSynth.updateWave(desired.cue) }
        synthesis = work
        delivery = Task { [weak self] in
            let data = await work.value
            guard !Task.isCancelled, let self, self.active == desired else { return }
            self.synthesis = nil
            guard let data, let output = try? self.makePlayer(data), output.prepareToPlay(),
                  let timing = desired.schedule(at: self.now()) else { return }
            output.currentTime = timing.offset
            output.delegate = self
            if timing.offset > 0.01 { output.volume = 0 }
            let playing = timing.delay > 0 ? output.play(atTime: output.deviceCurrentTime + timing.delay) : output.play()
            guard playing else { return }
            if timing.offset > 0.01 { output.setVolume(1, fadeDuration: 0.045) }
            self.player = output
            self.delivery = nil
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let key = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == key else { return }
            self.player = nil
        }
    }
}
