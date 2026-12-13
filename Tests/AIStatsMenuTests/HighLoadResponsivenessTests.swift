import Foundation
import os
import StatsCore
import Testing
@testable import AIStatsMenu

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(condition())
}

private func fixtureRegistration(_ home: URL) -> AppModel.RegistrationOperations {
    let environment = RegistrationEnvironment(home: home, variables: [:], cliSearchPaths: [], appSearchPaths: [])
    return .init(AgentRegistrar(binaryPath: "/fixtures/aistats", environment: environment))
}

/// A gate a lane blocks on until the test opens it; once open it never blocks again.
private final class Valve: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen = false

    func wait() {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(5)
        while !isOpen, condition.wait(until: deadline) {}
    }

    func open() {
        condition.lock()
        isOpen = true
        condition.broadcast()
        condition.unlock()
    }
}

private final class LeaseLog: @unchecked Sendable {
    let state = OSAllocatedUnfairLock(initialState: (acquired: 0, released: 0))
    var acquired: Int { state.withLock { $0.acquired } }
    var released: Int { state.withLock { $0.released } }

    var lease: ActivityLease {
        ActivityLease(acquire: { [state] in
            state.withLock { $0.acquired += 1 }
            return NSObject()
        }, release: { [state] _ in
            state.withLock { $0.released += 1 }
        })
    }
}

private func inertLease() -> ActivityLease {
    ActivityLease(acquire: { NSObject() }, release: { _ in })
}

// MARK: Single-flight lanes

@Test @MainActor func rapidRefreshesCoalesceBehindABlockedFastSample() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let sample = try #require(try PanelFixtures.screen().sample)
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let valve = Valve()
    defer { valve.open() }
    let lanes = AppModel.SamplingLanes(fast: {
        calls.withLock { $0 += 1 }
        valve.wait()
        return sample
    }, processes: { _ in .init() })
    let model = AppModel(directory: directory, registration: fixtureRegistration(directory), lanes: lanes,
                         activityLease: inertLease())

    // `init` started the first pass, which is now blocked as if the CPU were pinned.
    try await waitUntil { calls.withLock { $0 } == 1 }
    for _ in 0..<8 { model.refresh() }
    try await Task.sleep(for: .milliseconds(150))
    #expect(calls.withLock { $0 } == 1, "ticks never stack on the sampler queue while a pass is in flight")
    #expect(model.screen.sample == nil)

    valve.open()
    try await waitUntil { calls.withLock { $0 } == 2 && model.screen.sample != nil }
    try await Task.sleep(for: .milliseconds(150))
    #expect(calls.withLock { $0 } == 2, "8 ticks collapse into the active pass plus one coalesced pass")
    #expect(model.screen.cpuHistory.count >= 2)
}

@Test @MainActor func fastTelemetryPublishesWhileProcessScanIsStalled() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let sample = try #require(try PanelFixtures.screen().sample)
    let top = Array((sample.topProcesses ?? []).prefix(2))
    try #require(top.count == 2)
    let fastCalls = OSAllocatedUnfairLock(initialState: 0)
    let scans = OSAllocatedUnfairLock(initialState: [UInt64]())
    let valve = Valve()
    defer { valve.open() }
    let lanes = AppModel.SamplingLanes(fast: {
        fastCalls.withLock { $0 += 1 }
        return sample
    }, processes: { request in
        scans.withLock { $0.append(request.generation) }
        valve.wait()
        var result = AppModel.ProcessScanResult()
        result.fresh = true
        result.top = top
        return result
    })
    let gate = ProcessGeneration()
    let model = AppModel(directory: directory, registration: fixtureRegistration(directory), processGate: gate,
                         lanes: lanes, activityLease: inertLease())
    var published = 0
    let subscription = model.screenUpdates.sink { if $0.sample != nil { published += 1 } }
    defer { subscription.cancel() }

    #expect(model.setExposed("window", exposed: true))
    try await waitUntil { scans.withLock { $0.count } == 1 }
    let stalledFast = fastCalls.withLock { $0 }
    for _ in 0..<4 {
        let before = model.screen.revision
        model.refresh()
        try await waitUntil { model.screen.revision > before && model.screen.sample != nil }
    }
    #expect(fastCalls.withLock { $0 } > stalledFast, "fast telemetry keeps sampling behind a stalled scan")
    #expect(published >= 4, "the HUD keeps publishing while the process scan is stalled")
    #expect(model.screen.topProcesses.isEmpty)
    #expect(scans.withLock { $0.count } == 1, "overlapping ticks never start a second scan")

    // Re-exposing resets the backoff, but the stalled scan stays single-flight: one rescan once it finishes.
    model.setExposed("window", exposed: false)
    #expect(model.setExposed("window", exposed: true))
    model.refresh()
    #expect(scans.withLock { $0.count } == 1)

    valve.open()
    try await waitUntil { scans.withLock { $0.count } == 2 && model.screen.topProcesses.count == 2 }
    let generations = scans.withLock { $0 }
    #expect(generations[0] != generations[1], "the stale scan is discarded; the rescan uses the new generation")
    #expect(model.screen.topProcesses.map(\.pid) == top.map(\.pid))
}

// MARK: Activity lease

@Test @MainActor func exposedActivityLeaseFollowsFirstAndLastExposure() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let sample = try #require(try PanelFixtures.screen().sample)
    let log = LeaseLog()
    let lanes = AppModel.SamplingLanes(fast: { sample }, processes: { _ in .init() })
    var model: AppModel? = AppModel(directory: directory, registration: fixtureRegistration(directory), lanes: lanes,
                                    activityLease: log.lease)
    #expect(log.acquired == 0, "hidden: no latency-critical activity")

    model?.setExposed("popover", exposed: true)
    #expect(log.acquired == 1 && log.released == 0)
    model?.setExposed("window", exposed: true)
    #expect(log.acquired == 1, "a second Host does not take a second lease")
    model?.setExposed("popover", exposed: false)
    #expect(log.released == 0, "still exposed through the window")
    model?.setExposed("window", exposed: false)
    #expect(log.acquired == 1 && log.released == 1)
    model?.setExposed("window", exposed: false)
    #expect(log.released == 1, "no double release")

    model?.setExposed("window", exposed: true)
    #expect(log.acquired == 2)
    weak var released = model
    model = nil
    try await waitUntil { released == nil }
    #expect(log.released == 2, "deinit ends a lease still held")
}

// MARK: HighLoadPolicy

@Test func heavyScanIntervalBacksOffWithLoad() {
    typealias P = HighLoadPolicy
    #expect(P.scanInterval(cpuPercent: nil, lastScanDuration: nil) == 2)
    #expect(P.scanInterval(cpuPercent: 40, lastScanDuration: 0.02) == 2)
    #expect(P.scanInterval(cpuPercent: 84.9, lastScanDuration: 0.149) == 2)
    #expect(P.scanInterval(cpuPercent: 85, lastScanDuration: 0.02) == 4)
    #expect(P.scanInterval(cpuPercent: 30, lastScanDuration: 0.15) == 4)
    #expect(P.scanInterval(cpuPercent: 94.9, lastScanDuration: 0.349) == 4)
    #expect(P.scanInterval(cpuPercent: 95, lastScanDuration: 0.02) == 6)
    #expect(P.scanInterval(cpuPercent: 10, lastScanDuration: 0.35) == 6)
    #expect(P.scanInterval(cpuPercent: 100, lastScanDuration: 3) == 6)
    for interval in [P.normalScanInterval, P.highLoadScanInterval, P.saturatedScanInterval] {
        #expect(interval < SystemSampler.maxProcessInterval, "process CPU must stay fresh across scans")
        #expect(interval - P.dueSlack >= SystemSampler.minProcessInterval)
    }

    var policy = HighLoadPolicy()
    #expect(policy.isDue(at: 100, cpuPercent: 99))
    policy.began(at: 100)
    policy.finished(duration: 0.4)
    #expect(policy.scanInterval(cpuPercent: 20) == 6, "a slow scan alone backs off")
    #expect(!policy.isDue(at: 104, cpuPercent: 20))
    #expect(policy.isDue(at: 106, cpuPercent: 20))
    policy.began(at: 106)
    policy.finished(duration: 0.01)
    #expect(!policy.isDue(at: 107, cpuPercent: 20))
    #expect(policy.isDue(at: 107.98, cpuPercent: 20), "a 2 s tick that fires slightly early still scans")
    #expect(!policy.isDue(at: 109, cpuPercent: 96))
    policy.reset()
    #expect(policy.isDue(at: 106.1, cpuPercent: 99), "exposure resets the backoff")
}

@Test func saturationHysteresisEntersAt95AndLeavesBelow88() {
    var s = HighLoadPolicy.Saturation()
    func step(_ cpu: Double?, _ thermal: String = "nominal") -> (changed: Bool, saturated: Bool) {
        let changed = s.update(cpuPercent: cpu, thermalState: thermal)
        return (changed, s.isSaturated)
    }
    #expect(step(94.9) == (false, false))
    #expect(step(95) == (true, true), "enters at 95 %")
    #expect(step(90) == (false, true), "stays shed at 90 %")
    #expect(step(88) == (false, true))
    #expect(step(nil) == (false, true), "a missing reading keeps the state")
    #expect(step(87.9) == (true, false), "leaves below 88 %")
    #expect(step(92, "serious") == (false, false), "no re-entry below 95 %")
    #expect(step(20, "critical") == (true, true), "critical thermal enters at any CPU")
    #expect(step(20, "critical") == (false, true), "and holds while critical")
    #expect(step(20, "fair") == (true, false))
    #expect(HighLoadPolicy.Saturation.shedLoops == [.grid, .shimmer, .chartScan])
}

// MARK: Ambient-loop shedding

@Test @MainActor func saturationShedsAmbientLoopsButKeepsSparkAndHazard() throws {
    var time = 10.0
    let motion = HostMotion(host: "shed", clock: AnimationClock(time: { time }))
    let token = Exposure()
    defer {
        token.invalidate()
        motion.pause(closing: true)
    }
    var screen = try PanelFixtures.cyberpsychosisScreen()
    screen.sample?.thermalState = "serious"
    func data(cpu: Double, thermal: String = "serious") -> PanelData {
        var next = screen
        next.sample?.cpu.usagePercent = cpu
        next.sample?.thermalState = thermal
        return PanelData(next)
    }
    let ambient: [EffectID] = [.grid, .shimmer, .chartScan]
    let kept: [EffectID] = [.spark, .hazard]

    motion.expose(token, data: data(cpu: 60))
    #expect(!motion.isShedding)
    for id in ambient + kept {
        let cell = try #require(motion.cells[id])
        #expect(cell.loopSeed != nil, "\(id.traceName) runs at 60 % CPU")
        cell.recordDraw(cell.frame)
    }

    motion.update(data(cpu: 96))
    #expect(motion.isShedding)
    for id in ambient {
        let cell = try #require(motion.cells[id])
        #expect(cell.loopSeed == nil && cell.frame == .none, "\(id.traceName) is shed at 96 %")
    }
    for id in kept { #expect(motion.cells[id]?.loopSeed != nil, "\(id.traceName) stays alive at 96 %") }
    time += 0.3
    #expect(motion.nextDeadline(at: time) != nil)
    motion.tick(time)
    #expect(motion.cells[.spark]?.frame.phase != nil && motion.cells[.spark]?.frame.phase != 0)
    #expect(motion.cells[.hazard]?.frame.phase != nil)
    for id in ambient { #expect(motion.cells[id]?.frame == EffectFrame.none) }

    motion.update(data(cpu: 90))
    #expect(motion.isShedding, "hysteresis: 90 % stays shed")
    for id in ambient { #expect(motion.cells[id]?.loopSeed == nil) }

    motion.update(data(cpu: 87))
    #expect(!motion.isShedding)
    for id in ambient + kept {
        #expect(motion.cells[id]?.loopSeed != nil, "\(id.traceName) resumes below 88 %")
    }
    for id in ambient {
        let cell = try #require(motion.cells[id])
        cell.recordDraw(cell.frame)
    }
    time += 0.5
    motion.tick(time)
    for id in ambient { #expect(motion.cells[id]?.frame.phase != nil, "\(id.traceName) animates again") }

    motion.update(data(cpu: 40, thermal: "critical"))
    #expect(motion.isShedding, "critical thermal sheds at any CPU")
    for id in ambient { #expect(motion.cells[id]?.loopSeed == nil) }
    for id in kept { #expect(motion.cells[id]?.loopSeed != nil) }
}

@Test @MainActor func reducedMotionDoesNotResumeShedLoops() throws {
    let motion = HostMotion(host: "shed-reduced", clock: AnimationClock(time: { 10 }))
    let token = Exposure()
    defer {
        token.invalidate()
        motion.pause(closing: true)
    }
    var screen = try PanelFixtures.screen()
    screen.sample?.cpu.usagePercent = 99
    motion.expose(token, data: PanelData(screen))
    #expect(motion.isShedding)
    motion.settings(DisplayOptions(reduceMotion: true))
    screen.sample?.cpu.usagePercent = 20
    motion.update(PanelData(screen))
    #expect(!motion.isShedding)
    for id: EffectID in [.grid, .shimmer, .chartScan] { #expect(motion.cells[id]?.loopSeed == nil) }
}
