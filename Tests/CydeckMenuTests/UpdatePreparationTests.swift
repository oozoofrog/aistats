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

        init(installGate: AsyncStream<Void>? = nil) throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var operations = SoftwareUpdate.Operations()
            if let installGate {
                operations.waitForInstall = { for await _ in installGate { break } }
            }
            operations.latest = { [unowned self] in
                checks += 1
                try await duringLookup?()
                return offer
            }
            operations.prepare = { [unowned self] release, report in
                stages += 1
                lastProgress = report
                #expect(subject.notice?.phase == .available)
                await report(.downloading(0))
                await report(.downloading(55))
                await report(.downloading(3))
                #expect(subject.notice?.phase == .downloading(55))
                await report(.offline)
                #expect(subject.notice?.phase == .offline)
                await report(.downloading(0))
                #expect(subject.notice?.phase == .downloading(0))
                await report(.verifying)
                await report(.downloading(89))
                #expect(subject.notice?.phase == .verifying)
                if let duringCheck = subject.notice {
                    #expect(subject.act(duringCheck) == nil)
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
            subject = SoftwareUpdate(operations: operations, defaults: try #require(UserDefaults(suiteName: suite)))
        }

        deinit {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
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
        #expect((updates.scheduledInstall != nil) == (expected == .ready))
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

    @Test func twoSurfacesShareOneActionDuringTheGracePeriod() async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        await updates.check()
        let ready = try #require(updates.notice)
        #expect(ready.phase == .ready)
        #expect(ready.verifiedAt != nil)
        #expect(ready.phase.action != nil)
        #expect(f.commits == 0)
        updates.hideAlert()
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

    @Test func aHintOnlyTriggersOneAuthoritativeCheckAndOneInstall() async throws {
        let (stream, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish() }
        let f = try Fixture(installGate: stream)
        let updates = try #require(f.subject)
        await updates.receiveReleaseHint("1.0.0")
        await updates.receiveReleaseHint("99.0.0/other")
        await updates.receiveReleaseHint(CydeckVersion.current)
        await updates.checkIfDue()
        #expect(f.checks == 0)
        await updates.receiveReleaseHint("88.0.0")
        let task = try #require(updates.scheduledInstall)
        await updates.receiveReleaseHint("88.0.0")
        #expect(updates.notice?.release == f.offer)
        #expect(f.commits == 0)
        gate.yield()
        await task.value
        #expect(f.checks == 1 && f.stages == 1)
        #expect(f.commits == 1 && f.terminations == 1)
        #expect(updates.notice == nil)
    }

    @Test func disabledChecksCancelAutoInstallButKeepManualInstallAvailable() async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        await updates.check()
        let pending = try #require(updates.scheduledInstall)
        #expect(updates.notice?.automaticInstall == true)
        updates.automaticChecks = false
        await pending.value
        await updates.receiveReleaseHint("10.0.0")
        await updates.didWake()
        #expect(f.checks == 1 && f.commits == 0 && updates.scheduledInstall == nil)
        let notice = try #require(updates.notice)
        #expect(!notice.automaticInstall)
        await updates.act(notice)?.value
        #expect(f.commits == 1)
    }

    @Test func failedVerificationAndWithdrawalNeverAutoInstall() async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        f.failPreparation = true
        await updates.check()
        #expect(updates.scheduledInstall == nil)
        f.failPreparation = false
        await updates.check()
        let pending = try #require(updates.scheduledInstall)
        f.offer = nil
        await updates.check()
        await pending.value
        #expect(updates.scheduledInstall == nil && f.commits == 0)
    }

    @Test func shutdownCancelsInstallationDuringTheGracePeriod() async throws {
        let f = try Fixture()
        let updates = try #require(f.subject)
        await updates.check()
        let pending = try #require(updates.scheduledInstall)
        await updates.shutdown()
        await pending.value
        #expect(f.commits == 0 && f.terminations == 0)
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
