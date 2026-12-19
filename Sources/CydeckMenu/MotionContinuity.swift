import Foundation
import os
import CydeckCore
import Swiftal

/// Only the inputs to the animation are durable. No frames, device identifiers,
/// process rows, window handles or GPU resources cross a process boundary.
struct PanelMotion: Codable, Sendable {
    var stratum: PanelStratum
    var settings: Bool
    var metric: MetricID
    var anatomy: AnatomyMode
    var implant: ImplantSlotID
    var tab: ProcessTab
    var scroll: [PanelStratum: Float]
    var settingsScroll: Float
    var board: HistoryBoard?
    var rotors: FanRotorBank
    var cameraReturns: [CameraTransition]
    var boot: Double?
    var results: [AgentTarget: Double]
    var tier: Double?
    var impact: CRTImpactLimiter
    var blend: Float
    var channels: PanelTransitionTimeline
    var values: SwiftalPanelTransitions
    var telemetryFrom, telemetryTo: [MetricID: Float]
    var strainFrom, strainTo: Float
}

struct DeckMotion: Codable, Sendable {
    struct Bloom: Codable, Sendable {
        var start, duration: Double
        var from, to: CGFloat
    }
    struct Resize: Codable, Sendable {
        var start: Double
        var from: CGRect
    }
    let mode: DeckHost.Mode
    let frame: CGRect
    let flightStart: Double?
    let flightScale: CGFloat
    let bloom: Bloom?
    let resize: Resize?
    let crt: CRTTransition?
    let panel: PanelMotion

    func activeCRT(at time: Double) -> CRTTransition? {
        guard let crt, crt.timeline.startTime <= time,
              time < crt.timeline.startTime + Double(crt.timeline.duration),
              crt.timeline.duration <= 1, !crt.timeline.repeats else { return nil }
        return crt
    }

    /// A collapse from another stratum first returns to SYS before flying to the HUD.
    var flightEpoch: Double? {
        if let flightStart { return flightStart }
        guard mode == .collapsing, let track = panel.channels.tracks[.stratum] else { return nil }
        return track.start + track.duration
    }

    func destination(at time: Double, hud: Bool, motion: Bool) -> DeckHost.Mode {
        if crt?.kind == .powerOff && !hud && (!motion || activeCRT(at: time) == nil) { return .hidden }
        switch mode {
        case .expanding:
            if motion, hud, let start = flightEpoch, time < start + Motion.deckExpand { return .expanding }
            return .expanded
        case .collapsing:
            guard hud else { return activeCRT(at: time)?.kind == .powerOff && motion ? .collapsing : .hidden }
            if motion, let start = flightEpoch, time < start + Motion.deckCollapse { return .collapsing }
            return .compact
        case .compact: return hud || (motion && activeCRT(at: time)?.kind == .powerOff) ? .compact : .hidden
        case .hidden: return hud ? .compact : .hidden
        case .expanded: return .expanded
        }
    }
}

/// Serialize writes off the presentation thread, in the same order as the input events.
final class MotionJournal: Sendable {
    private let queue = DispatchQueue(label: "com.oozoofrog.cydeck.motion-store", qos: .utility)
    // A burst of wheel or drag events only needs the most recent complete snapshot.
    private let pending = OSAllocatedUnfairLock<DeckMotion?>(initialState: nil)
    private let root: URL
    private let url: URL

    init(_ storage: UpdateStorage) {
        root = storage.root
        url = root.appendingPathComponent("motion-v1.json")
    }

    func save(_ state: DeckMotion) {
        let schedule = pending.withLock { next in
            let idle = next == nil
            next = state
            return idle
        }
        guard schedule else { return }
        queue.async { [pending, root, url] in
            guard let state = pending.withLock({ value in
                defer { value = nil }
                return value
            }) else { return }
            do {
                try UpdateStorage.directory(root)
                let data = try JSONEncoder().encode(state)
                try data.write(to: url, options: .atomic)
            } catch { NSLog("Cydeck could not persist motion state: %@", error.localizedDescription) }
        }
    }

    func flush() { queue.sync {} }

    func load() -> DeckMotion? {
        flush()
        guard let data = try? Data(contentsOf: url), data.count <= 65_536,
              let state = try? JSONDecoder().decode(DeckMotion.self, from: data),
              (0...32).contains(state.panel.board?.fanCount ?? 0),
              state.panel.rotors.rotors.count <= 32, state.panel.cameraReturns.count <= 16,
              state.panel.channels.tracks.values.allSatisfy({ (0...5).contains($0.duration) }),
              [state.frame.minX, state.frame.minY, state.frame.width, state.frame.height]
                .allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }) else { return nil }
        return state
    }
}
