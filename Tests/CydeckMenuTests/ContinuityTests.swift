import AppKit
import CydeckCore
import Swiftal
import Testing
@testable import CydeckMenu

@MainActor
@Suite(.serialized)
struct ContinuityTests {
    private final class Window: CydeckDeckPanel {
        override var occlusionState: NSWindow.OcclusionState { .visible }
    }

    @MainActor private final class Fixture {
        let id = UUID().uuidString
        let storage: UpdateStorage
        let defaults: UserDefaults
        let release = UpdateRelease(version: "9.0.0", bytes: 100, digest: "sha256:" + String(repeating: "a", count: 64))
        var time = 812_345_678.25
        var checks = 0
        var stages = 0
        var validations = 0
        var commits = 0
        var invalid = false
        var exhaustRetries = false

        init() throws {
            storage = UpdateStorage(root: FileManager.default.temporaryDirectory.appendingPathComponent(id))
            try UpdateStorage.directory(storage.root)
            defaults = try #require(UserDefaults(suiteName: id))
        }

        func controller(animated: Bool = false) -> SoftwareUpdate {
            var ops = SoftwareUpdate.Operations()
            ops.latest = { [self] in checks += 1; return release }
            ops.prepare = { [self] release, report, _, _ in
                stages += 1
                await report(.downloading(storage.downloaded(release)))
                if exhaustRetries {
                    await report(.offline)
                    await report(.downloading(storage.downloaded(release)))
                    throw URLError(.networkConnectionLost)
                }
                await report(.verifying)
                let candidate = UpdateInstaller.Prepared(release: release, folder: try storage.workspace(for: release))
                try UpdateStorage.directory(candidate.candidate)
                return candidate
            }
            ops.revalidate = { [self] _ in
                validations += 1
                if invalid { throw UpdateFailure.invalid }
            }
            ops.commit = { [self] _, _ in try Task.checkCancellation(); commits += 1 }
            ops.terminate = {}
            return SoftwareUpdate(operations: ops, defaults: defaults, storage: storage, now: { [self] in time },
                                  display: { .init(reduceMotion: !animated) })
        }

        func seed(_ phase: UpdatePhase, expired: Bool = false, burst: Double? = nil, installed: Bool = false) throws {
            let geometry = UpdateHandoff(frame: CGRect(x: 20, y: 30, width: 380, height: 760), focus: .zero)
            let current = UpdateRelease(version: CydeckVersion.current, bytes: release.bytes, digest: release.digest)
            try storage.save(.init(version: installed ? "1.0.0" : CydeckVersion.current,
                                   phase: phase, offer: installed ? current : release,
                                   verifiedAt: phase == .installing ? time - 40 : nil, changedAt: time - 2,
                                   expiresAt: expired ? time - 1 : nil, burstAt: burst, geometry: geometry,
                                   manual: true))
        }

        deinit {
            UserDefaults.standard.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: storage.root)
        }
    }

    @Test func restoredAssemblyEnablesInputOnceAtItsOriginalDeadline() async throws {
        let f = try Fixture()
        let original = f.controller(animated: true)
        await original.check(manual: true)
        let start = f.time
        await original.shutdown()
        f.time += UpdateEcho.assemblyDuration - 0.04
        let restored = f.controller(animated: true)
        let validation = restored.restoreSavedState()
        let pending = try #require(restored.notice)
        #expect(pending.phase == .verifying && restored.act(pending) == nil)
        #expect(f.storage.load()?.phase == .ready)
        await validation?.value
        let forming = try #require(restored.notice)
        #expect(forming.assembling && forming.verifiedAt == start)
        f.time += 0.05
        for _ in 0..<100 {
            if restored.notice?.canInstall == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(restored.notice?.canInstall == true)
        #expect(restored.act(forming) == nil && f.commits == 0)
        #expect(f.storage.load()?.approval == nil)
        await restored.shutdown()
    }

    @Test func resumedTransferKeepsSignalTimeWithoutSkippingVerification() async throws {
        let f = try Fixture()
        try f.seed(.downloading(25))
        var receipt = try #require(f.storage.load())
        receipt.signalAt = f.time - 12
        try f.storage.save(receipt)
        let next = f.controller(animated: true)
        let task = try #require(next.restoreSavedState())
        let pending = try #require(next.notice)
        #expect(pending.signalAt == receipt.signalAt && pending.motion?.limit == UpdateMotion.limit(for: pending.phase))
        #expect(pending.verifiedAt == nil && next.act(pending) == nil)
        await task.value
        let staged = try #require(next.notice)
        #expect(staged.verifiedAt == f.time && staged.assembling)
        #expect(staged.assemblyStart == f.time - UpdateMotion.limit(for: pending.phase) * UpdateEcho.assemblyDuration)
        #expect(f.commits == 0)
        await next.shutdown()
    }

    @Test func resumeUsesDownloadedBytesAfterStaleJournalEntry() async throws {
        let f = try Fixture()
        try f.seed(.downloading(0))
        var receipt = try #require(f.storage.load())
        receipt.signalAt = f.time - 100
        receipt.motion = UpdateMotion(origin: f.time - 99, limit: 0.1)
        try f.storage.save(receipt)
        let file = try f.storage.workspace(for: f.release).appendingPathComponent(f.release.fileName)
        try Data(repeating: 0, count: 70).write(to: file)
        let updates = f.controller(animated: true)
        let task = try #require(updates.restoreSavedState())
        let pending = try #require(updates.notice)
        #expect(pending.phase == .downloading(70))
        let clock = try #require(pending.motion)
        #expect(clock.limit > 0.46 && clock.limit < 0.80)
        #expect(abs((f.time - clock.origin) / UpdateEcho.assemblyDuration - clock.limit) < 0.0001)
        #expect(updates.act(pending) == nil)
        await task.value
        #expect(updates.notice?.assembling == true && f.commits == 0)
        await updates.shutdown()
    }

    @Test func verifiedOfferSurvivesKillQuitAndRebootWithoutReplayingOrInstalling() async throws {
        let f = try Fixture()
        let original = f.controller()
        await original.check(manual: true)
        let ready = try #require(original.notice)
        #expect(ready.verifiedAt == f.time)
        // No shutdown callback before constructing a fresh process.
        f.time += 8.5
        let relaunched = f.controller()
        await relaunched.restoreSavedState()?.value
        #expect(relaunched.notice?.verifiedAt == ready.verifiedAt)
        #expect(relaunched.act(ready) == nil)
        await relaunched.shutdown()
        f.time += 86_400
        let rebooted = f.controller()
        await rebooted.restoreSavedState()?.value
        let orbit = try #require(rebooted.notice)
        #expect(orbit.phase == .ready && orbit.verifiedAt == ready.verifiedAt)
        #expect(f.checks == 1 && f.stages == 1 && f.validations == 2 && f.commits == 0)
        await rebooted.checkIfDue()
        f.time += 86_400
        await rebooted.checkIfDue()
        #expect(rebooted.notice == orbit && f.commits == 0 && f.checks == 3)
        #expect(f.storage.load()?.approval == nil)
        await rebooted.act(orbit)?.value
        #expect(f.commits == 1)
    }

    @Test func interruptedSwapReconcilesTheAppVersionAndRejectsChangedStaging() async throws {
        let f = try Fixture()
        let first = f.controller()
        await first.check()
        try f.seed(.installing)
        let retry = f.controller()
        await retry.restoreSavedState()?.value
        #expect(retry.notice?.phase == .ready && retry.notice?.verifiedAt == f.time - 40)
        f.invalid = true
        let tampered = f.controller()
        await tampered.restoreSavedState()?.value
        #expect(tampered.notice?.phase == .failed(.invalid))
        #expect(f.storage.staged(for: f.release) == nil)
        try f.seed(.restarting, installed: true)
        let installed = f.controller()
        await installed.restoreSavedState()?.value
        #expect(installed.notice?.phase == .complete && installed.notice?.transit == nil)
        #expect(f.commits == 0 && f.stages == 1)
        await installed.shutdown()
    }

    @Test func onlyARecordedClickForThisStagedBundleCanResumeAnInterruptedExchange() async throws {
        let f = try Fixture()
        let first = f.controller()
        await first.check()
        let ready = try #require(first.notice)
        let task = try #require(first.act(ready))
        let pending = try #require(f.storage.load())
        #expect(pending.phase == .installing && pending.approval?.time == f.time)
        task.cancel()
        await task.value
        #expect(f.commits == 0)
        // Recreate the durable state as it stood before the cancelled actor could run cleanup.
        try f.storage.save(pending)
        f.time += 30
        let relaunch = f.controller()
        await relaunch.restoreSavedState()?.value
        #expect(f.commits == 1)
        // A newly staged application cannot inherit the previous click.
        let staged = try #require(f.storage.staged(for: f.release))
        await staged.discard()
        try UpdateStorage.directory(staged.candidate)
        let next = f.controller()
        await next.restoreSavedState()?.value
        #expect(next.notice?.phase == .ready && f.commits == 1)
    }

    @Test func restoredPowerOffFinishesAtItsOriginalDeadlineOnlyOnce() {
        var time = 819_114_000.5
        let crt = CRTController(now: { time })
        var completions = 0
        crt.playTurnOff(startedAt: time - 0.25) { completions += 1 }
        #expect(crt.isClosing)
        time += 0.2
        crt.tick(time)
        crt.tick(time + 1)
        #expect(crt.phase == .off && completions == 1)
    }

    @Test func arrivalUsesItsOriginalDeadlineEvenAcrossMultipleDeaths() throws {
        let f = try Fixture()
        let release = f.time - 1
        try f.seed(.complete, burst: release)
        var windows = 0
        let partial = f.controller()
        let task = partial.restoreSavedState { _ in windows += 1; return .zero }
        #expect(partial.notice?.transit == .arriving(origin: .zero, release: release))
        task?.cancel()
        f.time = release + ParticleAttraction.burstDuration + 1
        let done = f.controller()
        done.restoreSavedState { _ in windows += 1; return .zero }
        #expect(done.notice?.phase == .complete && done.notice?.transit == nil)
        #expect(f.storage.load()?.expiresAt == release + ParticleAttraction.burstDuration + 12)
        f.time += 12
        let expired = f.controller()
        expired.restoreSavedState { _ in windows += 1; return .zero }
        #expect(expired.notice == nil && f.storage.load() == nil && windows == 1)
    }

    @Test func staleMessagesExpireButRecoveryErrorsStayActionless() throws {
        let f = try Fixture()
        for phase in [UpdatePhase.current, .complete, .unavailable] {
            try f.seed(phase, expired: true)
            let next = f.controller()
            next.restoreSavedState()
            #expect(next.notice == nil && f.storage.load() == nil)
        }
        try f.seed(.failed(.recovery), expired: true)
        let next = f.controller()
        next.restoreSavedState()
        #expect(next.notice?.phase == .failed(.recovery) && next.notice?.phase.action == nil)
    }

    @Test(arguments: [false, true])
    func exhaustedDownloadOffersManualRetryAndKeepsPartialBytes(restoring: Bool) async throws {
        let f = try Fixture()
        let file = try f.storage.workspace(for: f.release).appendingPathComponent(f.release.fileName)
        try Data(repeating: 42, count: 38).write(to: file)
        let updates = f.controller()
        updates.automaticChecks = false
        f.exhaustRetries = true
        if restoring {
            try f.seed(.offline)
            await updates.restoreSavedState()?.value
        } else {
            await updates.check(manual: true)
        }
        let stopped = try #require(updates.notice)
        #expect(stopped.phase == .unavailable)
        #expect(!stopped.phase.busy && stopped.phase.action != nil)
        #expect(f.storage.downloaded(f.release) == 38)
        f.exhaustRetries = false
        await updates.act(stopped)?.value
        #expect(updates.notice?.phase == .ready)
        #expect(f.stages == 2 && f.commits == 0 && !updates.replacing)
        await updates.shutdown()
    }

    @Test func transferResumesFromRealBytesAndNeverConvertsTimeToProgress() async throws {
        let f = try Fixture()
        let file = try f.storage.workspace(for: f.release).appendingPathComponent(f.release.fileName)
        try Data(repeating: 42, count: 38).write(to: file)
        for phase in [UpdatePhase.downloading(91), .offline, .verifying, .available] {
            try f.seed(phase)
            f.time += 86_400
            let next = f.controller()
            let task = next.restoreSavedState()
            #expect(next.notice?.phase == .downloading(38))
            await task?.value
            #expect(next.notice?.phase == .ready)
            await next.shutdown()
        }
        #expect(f.stages == 4 && f.commits == 0 && f.checks == 0)
        func response(_ status: Int, _ range: String, _ length: Int) throws -> Int64 {
            let http = try #require(HTTPURLResponse(url: f.release.url, statusCode: status, httpVersion: nil,
                headerFields: ["Content-Range": range, "Content-Length": String(length)]))
            return try UpdateRelease.responseOffset(http, start: 38, size: 100)
        }
        #expect(try response(206, "bytes 38-99/100", 62) == 38)
        #expect(try response(200, "", 100) == 0)
        #expect(throws: UpdateFailure.invalid) { try response(206, "bytes 37-99/100", 62) }
        #expect(throws: UpdateFailure.invalid) { try response(200, "", 101) }
    }

    @Test func corruptStateAndFileLinksCannotSupplyAnInstaller() throws {
        let f = try Fixture()
        try Data("broken".utf8).write(to: f.storage.root.appendingPathComponent("update-v1.json"))
        #expect(f.storage.load() == nil)
        let bad = UpdateRelease(version: "../../x", bytes: 100, digest: "../../stage")
        #expect(throws: UpdateFailure.invalid) { try f.storage.workspace(for: bad) }
        let file = f.storage.root.appendingPathComponent("data")
        try Data([42, 43]).write(to: file)
        let link = f.storage.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: (any Error).self) { try UpdateRelease.openPartial(link, limit: 1) }
        #expect(try Data(contentsOf: file) == Data([42, 43]))
    }

    @Test func persistentClockIncludesSleepAndKeepsSubframePrecisionAtReboot() throws {
        let start = ContinuousClock.now
        let wall = Date(timeIntervalSinceReferenceDate: 812_345_599.875)
        let first = GPUMotionClock.PersistentTimeline(wall: wall, start: start)
        let elapsed = 86_400.375
        let reboot = GPUMotionClock.PersistentTimeline(wall: wall.addingTimeInterval(elapsed), start: start)
        let a = first.time(at: start.advanced(by: .seconds(elapsed)))
        let b = reboot.time(at: start)
        #expect(a == b)
        #expect(GPUMotionClock.wrapped(a) == GPUMotionClock.wrapped(b))
        let fan = GPURotor(rate: GPUMotionClock.quantize(rate: 0.4375), phase: 0.375)
        let restored = try JSONDecoder().decode(GPURotor.self, from: JSONEncoder().encode(fan))
        #expect(fan.cycles(at: a) == restored.cycles(at: b))
        #expect(fan.cycles(at: a) != restored.cycles(at: reboot.time(at: start.advanced(by: .milliseconds(8)))))
    }

    @Test func allPanelChannelsAdvanceWithoutFramesAndSettleAfterTheirDeadlines() throws {
        _ = NSApplication.shared
        let f = try Fixture()
        let model = AppModel(directory: f.storage.root, defaults: f.defaults)
        let panel = PanelHost(id: f.id, model: model, theme: Theme(options: .init(reduceMotion: false)), confirm: { _, _ in })
        var saved = panel.motionSnapshot()
        saved.anatomy = .implants
        saved.stratum = .agents
        saved.metric = .memory
        saved.values.empEpoch = f.time
        saved.values.starFlashEpoch = f.time
        saved.boot = f.time
        for channel in PanelTransitionChannel.allCases {
            saved.channels.start(channel, from: 0, to: 1, at: f.time, duration: 0.25)
        }
        let half = f.time + 0.125
        panel.restoreMotion(saved, at: half, expanded: true)
        #expect(panel.currentImplantBlend == 0.5)
        #expect(panel.currentTransitions.stratumReveal == 0.5)
        #expect(panel.currentEmpEpoch == f.time)
        panel.restoreMotion(saved, at: f.time + 3600, expanded: true)
        #expect(panel.currentImplantBlend == 1 && panel.currentTransitions.stratumReveal == 1)
        #expect(panel.currentEmpEpoch == nil && panel.motionSnapshot().boot == nil)
        #expect(panel.currentTransitions.starFlashEpoch == nil)
        #expect(panel.motionSnapshot().channels.isIdle && !panel.isTransitionTaskRunning)
        #expect(panel.selectedMetric == .memory && panel.stratum == .agents)
    }

    @Test func coldDeckResolvesFlightAndDoesNotReigniteACompletedCRT() throws {
        _ = NSApplication.shared
        let f = try Fixture()
        let model = AppModel(directory: f.storage.root, defaults: f.defaults)
        let theme = Theme(options: .init(reduceMotion: false))
        let original = DeckHost(model: model, theme: theme, window: Window())
        original.enableContinuity(f.storage)
        original.restore()
        original.openFromMenuBar(under: CGRect(x: 320, y: 700, width: 30, height: 24), screen: NSScreen.main)
        original.panel.selectMetric(.memory)
        original.panel.selectStratum(.agents)
        original.flushMotion()
        let journal = MotionJournal(f.storage)
        let saved = try #require(journal.load())
        #expect(saved.mode == .expanded && saved.panel.metric == .memory && saved.panel.stratum == .agents)
        original.enableContinuity(nil)
        original.window.orderOut(nil)
        let past = GPUMotionClock.now() - 30
        var effect = CRTMath.transition(.powerOn)
        effect.timeline.startTime = past
        let state = DeckMotion(mode: .expanding, frame: saved.frame, flightStart: past, flightScale: 1,
                               bloom: nil, resize: nil, crt: effect, panel: saved.panel)
        #expect(state.destination(at: past + 0.02, hud: true, motion: true) == .expanding)
        #expect(state.destination(at: past + 3, hud: true, motion: true) == .expanded)
        journal.save(state)
        journal.flush()
        let next = DeckHost(model: model, theme: theme, window: Window())
        next.enableContinuity(f.storage)
        next.restore()
        #expect(next.mode == .expanded && next.expansion == 1 && !next.isFlightRunning)
        #expect(next.panel.activeCRT == nil && next.panel.crt.phase == .on)
        #expect(next.panel.selectedMetric == .memory && next.panel.stratum == .agents)
        next.flushMotion()
        next.enableContinuity(nil)
        next.window.orderOut(nil)
    }
}
