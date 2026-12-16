import AppKit
import Swiftal
import Testing
@testable import CydeckMenu

struct SoftwareUpdateTests {
    private let offer = UpdateRelease(version: "1.10.0", bytes: 13_100_000, digest: "sha256:" + String(repeating: "a", count: 64))

    @Test func onlyNewStableOfficialReleasesAreOffered() throws {
        let json = """
        {"tag_name":"v1.10.0","draft":false,"prerelease":false,"assets":[
          {"name":"\(offer.fileName)","browser_download_url":"\(offer.url)","size":13100000,"digest":"\(offer.digest)"}]}
        """
        func decode(_ input: String, _ current: String = "1.9.9") throws -> UpdateRelease? {
            try UpdateRelease.decode(Data(input.utf8), current: current)
        }
        #expect(try decode(json) == offer)
        #expect(try decode(json, "1.10.0") == nil)
        #expect(try decode(json, "2.0.0") == nil)
        #expect(try decode(json.replacingOccurrences(of: "false", with: "true")) == nil)
        for tag in ["v1.10", "v1.10.0-beta", "v1.10.00", "v1.10.0/../", "v1..10.0", "v1.10.-1"] {
            #expect(try decode(json.replacingOccurrences(of: "v1.10.0", with: tag)) == nil)
        }
        for value in ["github.com", "sha256:", "Cydeck-1.10.0-universal.dmg"] {
            #expect(throws: UpdateFailure.invalid) { try decode(json.replacingOccurrences(of: value, with: "invalid")) }
        }
    }

    private func sandbox() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @Test func atomicExchangeKeepsOldAppUntilLaunchAndRollsBackOnFailure() async throws {
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at: dir) }
        let installed = dir.appendingPathComponent("Cydeck.app"), staged = dir.appendingPathComponent("staged.app")
        for (url, version) in [(installed, "old"), (staged, "new")] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            try Data(version.utf8).write(to: url.appendingPathComponent("version"))
        }
        func version(_ url: URL) -> String? { try? String(contentsOf: url.appendingPathComponent("version"), encoding: .utf8) }
        await #expect(throws: UpdateFailure.restored) {
            try await UpdateInstaller.replace(installed: installed, candidate: staged) {
                #expect(version(installed) == "new" && version(staged) == "old")
                return false
            }
        }
        #expect(version(installed) == "old" && version(staged) == "new")
        try await UpdateInstaller.replace(installed: installed, candidate: staged) { true }
        #expect(version(installed) == "new" && version(staged) == "old")
        #expect(throws: UpdateFailure.invalid) { try UpdateInstaller.verifySignature(installed, identifier: UpdateInstaller.bundleID) }
        #expect(throws: UpdateFailure.invalid) { try offer.verifyDigest(installed.appendingPathComponent("version")) }
    }

    @MainActor @Test func bothUpdateActionsAreReachableAndBusyStatesCannotInstallTwice() throws {
        for width: Float in [320, 380] {
            for alert in [false, true] {
                let size = Size2D(width: alert ? width : width - 246,
                                  height: alert ? UpdateCard.alertHeight : UpdateCard.badgeHeight)
                for phase: UpdatePhase in [.available, .ready, .downloading(64), .verifying, .installing, .restarting, .complete,
                                          .offline, .failed(.invalid), .failed(.restored)] {
                    let taps = Signal(0)
                    let close: @Sendable () -> Void = {}
                    let card = UpdateCard(notice: UpdateNotice(phase: phase, release: offer), width: size.width,
                                          install: { taps.value += 1 }, dismiss: alert ? close : nil)
                    let engine = SwiftalEngine(root: card, viewport: size)
                    let scene = engine.buildSceneSync()
                    let action = scene.accessibilityNodes.first { $0.identifier == "update.install" }
                    #expect((action != nil) == (phase.action != nil))
                    #expect(scene.accessibilityNodes.contains { $0.identifier == "update.dismiss" } == alert)
                    if let box = action?.frame {
                        #expect(box.maxX <= size.width && box.maxY <= size.height)
                        #expect(engine.handleTap(at: Point2D(x: box.x + 8, y: box.y + 10)))
                        #expect(taps.value == 1)
                    }
                }
            }
        }
    }

    @MainActor @Test func translatedCardsFitAndHeaderKeepsBodyHeight() throws {
        for width: Float in [320, 380] {
            for lang in L10n.Language.allCases {
                L10n.withLocale(lang.rawValue) {
                    for phase: UpdatePhase in [.checking, .available, .ready, .downloading(64), .offline, .verifying,
                                               .installing, .restarting, .current, .complete, .unavailable, .failed(.invalid),
                                               .failed(.restored), .failed(.install), .failed(.recovery)] {
                        for alert in [false, true] {
                            let close: @Sendable () -> Void = {}
                            let card = UpdateCard(notice: .init(phase: phase, release: offer),
                                                  width: alert ? width : width - 246, install: {}, dismiss: alert ? close : nil)
                            let size = Size2D(width: card.width, height: alert ? UpdateCard.alertHeight : UpdateCard.badgeHeight)
                            let scene = SwiftalEngine(root: card, viewport: size).buildSceneSync()
                            let status = scene.accessibilityNodes.first { $0.identifier == "update.status" }
                            #expect(status?.label?.hasPrefix(phase.title) == true)
                            for run in scene.textRuns {
                                let measured = CoreTextMeasurer.shared.measure(run.text, font: run.font).width
                                #expect(measured <= run.frame.width + 1, "\(lang) \(width) \(run.text) needs \(measured)")
                                #expect(run.frame.maxY <= size.height + 1)
                            }
                        }
                    }
                }
            }
            var screen = try PanelFixtures.screen()
            screen.overlayOptions = OverlayHUDOptions(isEnabled: true, style: .xray)
            let streams = SwiftalPanelChartStreams(screen)
            let size = Size2D(width: width, height: 760)
            var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: CGFloat(width), height: 760),
                                          anatomyMode: .implants, selectedImplant: .dock, implantBlend: 1,
                                          standalone: true, language: .ko)
            state.softwareUpdate = .init(phase: .ready, release: offer)
            let tapped = Signal<UpdateNotice?>(nil)
            let actions = SwiftalPanelActions(onUpdate: { tapped.value = $0 }, onClose: {})
            let root = SwiftalMainPanelView(state: state, actions: actions, streams: streams)
            let engine = SwiftalEngine(root: root, viewport: size)
            let scene = engine.buildSceneSync()
            let row = try #require(scene.accessibilityNodes.first { $0.identifier == "update.status" })
            let button = try #require(scene.accessibilityNodes.first { $0.identifier == "update.install" })
            let footer = try #require(scene.accessibilityNodes.first { $0.identifier == "panel.status" })
            #expect(row.frame.maxY < scene.scrollViewport.y && scene.scrollViewport.maxY <= footer.frame.y)
            let pin = try #require(scene.accessibilityNodes.first { $0.identifier == "panel.pin" })
            #expect(button.frame.maxX < pin.frame.x && button.frame.maxY <= row.frame.maxY)
            #expect(engine.handleTap(at: Point2D(x: button.frame.x + 10, y: button.frame.y + 12)))
            #expect(tapped.value == state.softwareUpdate)
            var ordinary = state
            ordinary.softwareUpdate = nil
            let base = SwiftalMainPanelView(state: ordinary, actions: actions, streams: streams)
            #expect(SwiftalEngine(root: base, viewport: size).buildSceneSync().scrollViewport == scene.scrollViewport)
            #expect(scene.primitives.filter(\.isWindowGlass).count == 1)
            if let directory = ProcessInfo.processInfo.environment["CYDECK_UPDATE_SNAPSHOTS"] {
                let snapshot = try SwiftalSnapshot.render(root: root, viewport: size, scale: 2, clearColor: .clear,
                                                         streams: [streams.cpu, streams.gpu])
                let notice = try #require(state.softwareUpdate)
                let toast = try L10n.withLocale("ko") {
                    try SwiftalSnapshot.render(root: UpdateCard(notice: notice, width: width, install: {}, dismiss: {}),
                        viewport: .init(width: width, height: UpdateCard.alertHeight), scale: 2, clearColor: .clear)
                }
                for (name, image) in [("panel", snapshot.image), ("alert", toast.image)] {
                    let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                    try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(Int(width)).png"))
                }
            }
        }
    }

    @MainActor @Test func signalOnlyLightsAfterVerificationAndHonorsReduceMotion() throws {
        var last: Float = 0
        for phase: UpdatePhase in [.available, .downloading(10), .downloading(88), .verifying, .ready] {
            let echo = try #require(UpdateEcho(phase, reduceMotion: false))
            #expect(echo.density > last)
            last = echo.density
            #expect((phase.action != nil) == (phase == .ready))
            for reduce in [false, true] {
                let card = UpdateCard(notice: .init(phase: phase, release: offer), width: 320,
                                      install: {}, dismiss: {}, options: .init(reduceMotion: reduce))
                let scene = SwiftalEngine(root: card, viewport: .init(width: 320, height: UpdateCard.alertHeight)).buildSceneSync()
                #expect(scene.primitives.contains { $0.motion.isAnimated } == !reduce)
                #expect(scene.accessibilityNodes.contains { $0.identifier == "update.install" } == (phase == .ready))
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CYDECK_UPDATE_NETWORK_TEST"] == "1"))
    func releasedImagePassesAllProductionChecks() async throws {
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at: dir) }
        let current = try await UpdateRelease.latest(current: "0.0.0")
        let release = try #require(current)
        let disk = dir.appendingPathComponent(release.fileName)
        let progress = Signal(0)
        try await release.download(to: disk) { if (1..<100).contains($0) { progress.value = $0 } }
        #expect(progress.value > 0)
        let app = try UpdateInstaller.stage(release, disk: disk, in: dir)
        #expect(FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/MacOS/CydeckMenu").path))
        print("Verified release \(release.version), \(release.bytes) bytes with intermediate progress \(progress.value)%")
    }

    /// Input must point to a packaged test copy, never the running installation. Launch another
    /// private copy and terminate only that instance once it has acknowledged the startup token.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CYDECK_UPDATE_LAUNCH_APP"] != nil))
    func packagedAppConfirmsRelaunch() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["CYDECK_UPDATE_LAUNCH_APP"])
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Cydeck.app", isDirectory: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: app)
        let probe = LaunchProbe()
        let ready = await probe.launch(app)
        try #require(ready)
        try await probe.finish()
    }

    /// Only the startup handshake decides whether to keep the new bundle. Stopping the test
    /// instance is a separate assertion after the installer commits the swap.
    @MainActor private final class LaunchProbe {
        var instance: NSRunningApplication?

        func launch(_ url: URL) async -> Bool {
            instance = await SoftwareUpdate.launchReplacement(at: url, reopenPanel: false)
            return instance?.isFinishedLaunching == true
        }

        func finish() async throws {
            let app = try #require(instance)
            print("Relaunch acknowledged by PID \(app.processIdentifier)")
            app.terminate()
            for _ in 0..<300 where !app.isTerminated { try await Task.sleep(for: .milliseconds(50)) }
            #expect(app.isTerminated)
        }
    }

    /// Exercise the complete public download → atomic replacement → relaunch pipeline against a
    /// disposable copy of a previous signed release. Never target the source or the installed app.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CYDECK_UPDATE_PRIOR"] != nil))
    func upgradeCopyOfPreviousRelease() async throws {
        let prior = try #require(ProcessInfo.processInfo.environment["CYDECK_UPDATE_PRIOR"])
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at: dir) }
        let installed = dir.appendingPathComponent("Cydeck.app", isDirectory: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: prior), to: installed)
        let info = installed.appendingPathComponent("Contents/Info.plist")
        let current = try #require(NSDictionary(contentsOf: info)?["CFBundleShortVersionString"] as? String)
        let latest = try await UpdateRelease.latest(current: current)
        let release = try #require(latest)
        let probe = LaunchProbe()
        let prepared = try await UpdateInstaller.prepare(release, installed: installed, report: { _ in })
        #expect(NSDictionary(contentsOf: info)?["CFBundleShortVersionString"] as? String == current)
        #expect(FileManager.default.fileExists(atPath: prepared.candidate.path))
        try await UpdateInstaller.commit(prepared, installed: installed) {
            await probe.launch(installed)
        }
        #expect(!FileManager.default.fileExists(atPath: prepared.folder.path))
        print("Upgrade from \(current) to \(release.version) committed")
        try await probe.finish()
        #expect(NSDictionary(contentsOf: info)?["CFBundleShortVersionString"] as? String == release.version)
        try UpdateInstaller.verifySignature(installed, identifier: UpdateInstaller.bundleID)
    }
}
