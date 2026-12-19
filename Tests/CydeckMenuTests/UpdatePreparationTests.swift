import Foundation
import CydeckCore
import Testing
@testable import CydeckMenu

@MainActor
struct UpdatePreparationTests {
    /// Every run has its own defaults and staging directory. No test opens an alert or replaces an app.
    @MainActor private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "cydeck.test." + UUID().uuidString
        var offer: UpdateRelease? = .init(version: "9.0.0", bytes: 100, digest: "example")
        var checks = 0
        var stages = 0
        var commits = 0
        var terminations = 0
        var failPreparation = false
        var failCommit: UpdateFailure?
        var duringLookup: (() async throws -> Void)?
        var afterVerification: (() -> Void)?
        var lastProgress: UpdateInstaller.Progress?
        var lastFolder: URL?
        var subject: SoftwareUpdate!

        var clock = 1000.0
        var display = DisplayOptions(reduceMotion: true)
        init(animated: Bool = false) throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var operations = SoftwareUpdate.Operations()
            operations.latest = { [unowned self] in
                checks += 1
                try await duringLookup?()
                return offer
            }
            operations.prepare = { [unowned self] release, report, inspect, received in
                stages += 1
                lastProgress = report
                #expect(subject.notice?.phase == .available)
                await report(.downloading(0))
                let exact = (release.bytes*55+99)/100
                if exact * 100 / release.bytes == 55 {
                    await received(exact)
                    #expect(subject.notice?.receivedBytes == exact)
                } else {
                    await report(.downloading(55))
                }
                await report(.downloading(3))
                #expect(subject.notice?.phase == .downloading(55))
                await report(.offline)
                #expect(subject.notice?.phase == .offline)
                #expect(subject.notice?.lastTransfer == 55)
                if release.bytes == 100 { #expect(subject.notice?.receivedBytes == 55) }
                await report(.downloading(0))
                #expect(subject.notice?.phase == .downloading(0))
                await report(.verifying)
                await report(.downloading(89))
                #expect(subject.notice?.phase == .verifying)
                if let duringCheck = subject.notice {
                    #expect(subject.act(duringCheck) == nil)
                }
                for check in UpdateInstaller.Check.allCases {
                    await inspect(check)
                    if UserDefaults(suiteName: suite)?.string(forKey: "panelAppearance") == PanelAppearance.his.rawValue {
                        #expect(subject.notice?.inspection == check)
                        #expect(subject.notice?.canInstall == false)
                    }
                }
                if failPreparation { throw UpdateFailure.invalid }
                let folder = root.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                lastFolder = folder
                afterVerification?()
                return UpdateInstaller.Prepared(release: release, folder: folder)
            }
            operations.commit = { [unowned self] staged, _ in
                #expect(subject.notice?.phase == .installing)
                commits += 1
                await staged.discard()
                if let failCommit { throw failCommit }
            }
            operations.terminate = { [unowned self] in terminations += 1 }
            display.reduceMotion = !animated
            subject = SoftwareUpdate(operations: operations, defaults: try #require(UserDefaults(suiteName: suite)),
                                     now: { [unowned self] in clock }, display: { [unowned self] in display })
        }

        deinit {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test func hisNeedsAnExplicitInstallButNeverWaitsForAlt() async throws {
        let f = try Fixture(animated: true)
        let defaults = try #require(UserDefaults(suiteName: f.suite))
        defaults.set(PanelAppearance.his.rawValue, forKey: "panelAppearance")
        let updates = try #require(f.subject)
        await updates.check(manual: true)
        let ready = try #require(updates.notice)
        #expect(ready.canInstall && !ready.assembling && ready.transit == nil)
        #expect(f.commits == 0)
        defaults.set(PanelAppearance.cydeck.rawValue, forKey: "panelAppearance")
        updates.refreshAssembly()
        #expect(updates.notice?.assembling == true)
        #expect(updates.act(ready) == nil)
        defaults.set(PanelAppearance.his.rawValue, forKey: "panelAppearance")
        updates.refreshAssembly()
        let current = try #require(updates.notice)
        #expect(current.canInstall && f.commits == 0 && f.stages == 1)
        let task = try #require(updates.act(current))
        #expect(updates.notice?.transit == nil)
        await task.value
        #expect(f.commits == 1 && f.terminations == 1)
    }

    @Test func assemblyNeverQueuesAnEarlyClickOrApprovesOnTimeout() async throws {
        let f = try Fixture(animated: true)
        let updates = try #require(f.subject)
        await updates.check(manual: true)
        let forming = try #require(updates.notice)
        #expect(forming.assembling && forming.ownsInput && !forming.canInstall)
        #expect(forming.detail == forming.versionLine)
        f.clock += UpdateEcho.assemblyDuration - 0.01
        #expect(updates.act(forming) == nil)
        f.clock += 0.02
        updates.refreshAssembly()
        let settled = try #require(updates.notice)
        #expect(settled.canInstall && settled.verifiedAt == forming.verifiedAt)
        #expect(updates.act(forming) == nil && f.commits == 0)
        let install = try #require(updates.act(settled))
        #expect(updates.act(settled) == nil)
        await install.value
        #expect(f.commits == 1 && f.terminations == 1)
    }

    @Test func reduceMotionChangesTheGateWithoutApprovingTheOffer() async throws {
        let f = try Fixture(animated: true)
        let updates = try #require(f.subject)
        await updates.check(manual: true)
        f.display.reduceMotion = true
        updates.refreshAssembly()
        let visible = try #require(updates.notice)
        #expect(visible.canInstall)
        f.display.reduceMotion = false
        // Even if a click races the display notification, the deadline holds.
        #expect(updates.act(visible) == nil)
        updates.refreshAssembly()
        #expect(updates.notice?.assembling == true && f.commits == 0)
        await updates.shutdown()
    }

    @Test(arguments: [UpdatePhase.current, .unavailable, .ready])
    func manualCheckDuringBackgroundLookupShowsProgressAndResult(expected: UpdatePhase) async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        if expected != .ready { f.offer = nil }
        let (started, start) = AsyncStream<Void>.makeStream()
        let (response, finish) = AsyncStream<Void>.makeStream()
        let diagnostic = "GitHub · HTTP 503 / Cydeck · DNS"
        f.duringLookup = {
            start.finish()
            for await _ in response {}
            if expected == .unavailable { throw UpdateRelease.LookupFailure(detail: diagnostic) }
        }
        let background = Task { await updates.check() }
        for await _ in started {}
        #expect(updates.notice == nil)

        // The main actor can release the lookup once the manual check suspends.
        let reply = Task { @MainActor in
            #expect(updates.notice?.phase == .checking)
            finish.finish()
        }
        await updates.check(manual: true)
        await reply.value
        await background.value
        #expect(f.checks == 1)
        #expect(f.stages == (expected == .ready ? 1 : 0))
        #expect(updates.notice?.phase == expected)
        #expect(updates.notice?.diagnostic == (expected == .unavailable ? diagnostic : nil))
        #expect(f.commits == 0 && f.terminations == 0)
        await updates.shutdown()
    }

    @Test func acceptingTheDisplayedReleaseWinsOverAPendingMetadataRefresh() async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        await updates.check()
        let ready = try #require(updates.notice)
        var commit: Task<Void, Never>?
        f.offer = .init(version: "9.0.2", bytes: 100, digest: "example")
        f.duringLookup = { commit = updates.act(ready) }
        await updates.check()
        await commit?.value
        #expect(f.commits == 1 && f.stages == 1)
        #expect(f.terminations == 1 && updates.notice == nil)
    }

    @Test func twoSurfacesShareOneCubeActionUntilConfirmed() async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        await updates.check()
        let ready = try #require(updates.notice)
        #expect(ready.phase == .ready)
        #expect(ready.verifiedAt != nil)
        #expect(ready.phase.action != nil)
        #expect(f.commits == 0)
        await updates.check()
        #expect(f.checks == 2 && f.stages == 1)
        #expect(updates.notice == ready)
        let commit = try #require(updates.act(ready))
        #expect(updates.replacing)
        #expect(updates.act(ready) == nil)
        await commit.value
        #expect(f.commits == 1 && f.terminations == 1)
        #expect(updates.notice == nil)
    }

    @Test(arguments: [2.0, 10.0])
    func releaseSignalStartsBeforeLookupButCannotAuthorizeInstallation(lookup: Double) async throws {
        let f = try Fixture(animated: true)
        let updates = try #require(f.subject)
        let start = f.clock
        f.duringLookup = {
            let pending = try #require(updates.notice)
            #expect(pending.phase == .checking && pending.signalAt == start)
            #expect(pending.verifiedAt == nil && pending.ownsInput && !pending.canInstall)
            #expect(UpdateSound(pending)?.start == start)
            #expect(updates.act(pending) == nil)
            f.clock += lookup
            updates.refreshAssembly()
            #expect(updates.notice?.motion?.limit == 0.0625)
        }
        f.afterVerification = {
            #expect(updates.notice?.phase == .verifying)
            #expect(updates.notice?.verifiedAt == nil && updates.notice?.signalAt == start)
            #expect(updates.notice?.motion?.limit == 0.80)
        }
        await updates.receiveReleaseHint("9.0.0")
        let staged = try #require(updates.notice)
        let end = start + max(0, lookup - 0.5) + UpdateEcho.assemblyDuration
        #expect(staged.verifiedAt == start + lookup)
        #expect(staged.assemblyStart == end - UpdateEcho.assemblyDuration)
        #expect(staged.assembling && !staged.canInstall)
        #expect(UpdateSound(staged)?.start == start)
        await updates.receiveReleaseHint("9.0.0")
        #expect(f.checks == 1 && f.stages == 1 && updates.notice == staged)
        f.clock = end - 0.01
        updates.refreshAssembly()
        #expect(updates.act(staged) == nil)
        f.clock = end + 0.01
        updates.refreshAssembly()
        let ready = try #require(updates.notice)
        #expect(ready.canInstall && f.commits == 0 && updates.act(staged) == nil)
        await updates.act(ready)?.value
        #expect(f.commits == 1)
    }

    @Test func failedOrWithdrawnReleaseCannotLeaveTheSignalInControl() async throws {
        for fail in [true, false] {
            let f = try Fixture(animated: true)
            let updates = try #require(f.subject)
            f.offer = nil
            f.duringLookup = {
                #expect(updates.notice?.isGathering == true)
                if fail { throw URLError(.notConnectedToInternet) }
            }
            await updates.receiveReleaseHint("9.0.0")
            #expect(updates.notice?.phase == (fail ? .unavailable : nil))
            #expect(updates.notice?.ownsInput != true && updates.notice?.signalAt == nil)
            #expect(f.stages == 0 && f.commits == 0)
            await updates.shutdown()
        }
    }

    @Test func onlyPushStartsTheDisplayBeforeMetadataReturns() async throws {
        for appearance in PanelAppearance.allCases {
            let f = try Fixture(animated: true)
            let defaults = try #require(UserDefaults(suiteName: f.suite))
            defaults.set(appearance.rawValue, forKey: "panelAppearance")
            let updates = try #require(f.subject)
            f.duringLookup = {
                if appearance == .his {
                    #expect(updates.notice?.phase == .checking)
                    #expect(updates.notice?.signalAt == f.clock)
                    #expect(updates.notice?.canInstall == false)
                } else { #expect(updates.notice == nil) }
            }
            if appearance == .his { await updates.receiveReleaseHint("9.0.0") }
            else { await updates.check() }
            let staged = try #require(updates.notice)
            #expect(staged.signalAt != nil)
            #expect(staged.canInstall == (appearance == .his))
            #expect(f.commits == 0)
            await updates.shutdown()
        }
    }

    @Test func releaseHintsPrepareOnceAndWaitForTheDisplayedCube() async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        await updates.receiveReleaseHint("1.0.0")
        await updates.receiveReleaseHint("99.0.0/other")
        await updates.receiveReleaseHint(CydeckVersion.current)
        await updates.checkIfDue()
        #expect(f.checks == 0)
        await updates.receiveReleaseHint("88.0.0")
        let ready = try #require(updates.notice)
        await updates.receiveReleaseHint("88.0.0")
        #expect(ready.phase == .ready && ready.release == f.offer)
        #expect(updates.notice == ready)
        #expect(f.checks == 1 && f.stages == 1 && f.commits == 0 && f.terminations == 0)
        await updates.act(ready)?.value
        #expect(f.commits == 1 && f.terminations == 1)
        #expect(updates.notice == nil)
    }

    @Test func togglingAutomaticChecksNeverConfirmsTheCube() async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        await updates.check()
        let ready = try #require(updates.notice)
        updates.automaticChecks = false
        await updates.receiveReleaseHint("10.0.0")
        await updates.didWake()
        #expect(f.checks == 1 && f.commits == 0)
        updates.automaticChecks = true
        await updates.check()
        #expect(updates.notice == ready && f.commits == 0 && f.stages == 1)
        await updates.act(ready)?.value
        #expect(f.commits == 1)
    }

    @Test func failedVerificationAndWithdrawalCannotBeConfirmed() async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        f.failPreparation = true
        await updates.check()
        #expect(updates.notice?.phase == .failed(.invalid))
        f.failPreparation = false
        await updates.check()
        let withdrawn = try #require(updates.notice)
        f.offer = nil
        await updates.check()
        #expect(updates.act(withdrawn) == nil)
        #expect(updates.notice == nil && f.commits == 0)
    }

    @Test func shutdownLeavesAnUnconfirmedUpdateUninstalled() async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        await updates.check()
        let ready = try #require(updates.notice)
        await updates.shutdown()
        #expect(updates.act(ready) == nil)
        #expect(f.commits == 0 && f.terminations == 0)
    }

    @Test func retryAfterFailedInstallCannotReuseAnExpiredAssemblyClock() async throws {
        let f = try Fixture(animated: true)
        let updates = try #require(f.subject)
        await updates.check()
        f.clock += UpdateEcho.assemblyDuration + 1
        updates.refreshAssembly()
        let first = try #require(updates.notice)
        f.failCommit = .restored
        await updates.act(first)?.value
        let failure = try #require(updates.notice)
        #expect(failure.phase == .failed(.restored))
        f.clock += 10
        await updates.act(failure)?.value
        let retry = try #require(updates.notice)
        #expect(retry.signalAt == f.clock && retry.verifiedAt == f.clock)
        #expect(retry.assembling && !retry.canInstall && updates.act(first) == nil)
        #expect(f.commits == 1)
    }

    @Test func retryPreparesAgainAndRejectsThePreviousClickEvenForTheSameRelease() async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        f.failPreparation = true
        await updates.check()
        let failed = try #require(updates.notice)
        #expect(failed.phase == .failed(.invalid))
        f.failPreparation = false
        await updates.act(failed)?.value
        let first = try #require(updates.notice)
        #expect(first.phase == .ready && f.commits == 0)
        f.failCommit = .restored
        await updates.act(first)?.value
        let restored = try #require(updates.notice)
        #expect(restored.phase == .failed(.restored))
        await updates.act(restored)?.value
        let second = try #require(updates.notice)
        #expect(second.phase == .ready && f.commits == 1)
        #expect(updates.act(first) == nil)
        f.failCommit = .recovery
        await updates.act(second)?.value
        let recovery = try #require(updates.notice)
        #expect(recovery.phase == .failed(.recovery))
        #expect(updates.act(recovery) == nil)
        #expect(f.terminations == 0)
    }

    @Test func refreshedAndWithdrawnOffersDiscardOldFilesAndIgnoreLateProgress() async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        await updates.check()
        let old = try #require(updates.notice)
        let progress = try #require(f.lastProgress)
        let first = try #require(f.lastFolder)
        f.offer = .init(version: "9.0.1", bytes: 100, digest: "example")
        await updates.check()
        await progress(.downloading(0))
        #expect(updates.act(old) == nil)
        #expect(updates.notice?.phase == .ready)
        #expect(updates.notice?.release == f.offer)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        let second = try #require(f.lastFolder)
        f.offer = nil
        await updates.check()
        #expect(!FileManager.default.fileExists(atPath: second.path))
        #expect(updates.notice == nil)
    }

    @Test func automaticOptOutCancelsPendingWorkAndManualPreparationSurvivesUntilQuit() async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        f.afterVerification = { updates.automaticChecks = false }
        await updates.check()
        let discarded = try #require(f.lastFolder)
        #expect(updates.notice == nil)
        #expect(!FileManager.default.fileExists(atPath: discarded.path))
        await updates.check()
        #expect(f.checks == 1)
        f.afterVerification = nil
        await updates.check(manual: true)
        let staged = try #require(f.lastFolder)
        #expect(updates.notice?.phase == .ready && f.stages == 2)
        await updates.shutdown()
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(f.commits == 0)
    }

    @Test func unsignedCandidateCannotBeExchangedAfterWaiting() async throws {
        let f = try Fixture()
        let staged = UpdateInstaller.Prepared(release: try #require(f.offer), folder: f.root.appendingPathComponent("staged"))
        try FileManager.default.createDirectory(at: staged.candidate, withIntermediateDirectories: true)
        let installed = f.root.appendingPathComponent("installed")
        try Data("unchanged".utf8).write(to: installed)
        await #expect(throws: UpdateFailure.invalid) {
            try await UpdateInstaller.commit(staged, installed: installed) {
                Issue.record("An invalid staged app must not launch.")
                return false
            }
        }
        #expect(try String(contentsOf: installed, encoding: .utf8) == "unchanged")
        #expect(!FileManager.default.fileExists(atPath: staged.folder.path))
    }
}
