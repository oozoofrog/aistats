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
                let size = Size2D(width: alert ? width : width - 2 * Float(S.panelInset),
                                  height: alert ? UpdateCard.alertHeight : UpdateCard.rowHeight)
                for phase: UpdatePhase in [.available, .downloading(64), .verifying, .installing, .restarting, .complete,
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

    @MainActor @Test func translatedCardsFitAndFooterStaysBelowViewport() throws {
        for width: Float in [320, 380] {
            for lang in L10n.Language.allCases {
                L10n.withLocale(lang.rawValue) {
                    for phase: UpdatePhase in [.available, .downloading(64), .offline, .verifying, .failed(.invalid),
                                               .failed(.restored), .failed(.install), .complete, .unavailable] {
                        let card = UpdateCard(notice: .init(phase: phase, release: offer),
                                              width: width - 2 * Float(S.panelInset), install: {})
                        let scene = SwiftalEngine(root: card, viewport: .init(width: card.width, height: UpdateCard.rowHeight)).buildSceneSync()
                        #expect(scene.accessibilityNodes.first { $0.identifier == "update.status" }?.label?.hasPrefix(phase.title) == true)
                        for run in scene.textRuns {
                            let measured = CoreTextMeasurer.shared.measure(run.text, font: run.font).width
                            #expect(measured <= run.frame.width + 1, "\(lang) \(width) \(run.text) needs \(measured)")
                        }
                    }
                }
            }
            let screen = try PanelFixtures.screen()
            let streams = SwiftalPanelChartStreams(screen)
            let size = Size2D(width: width, height: 760)
            var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: CGFloat(width), height: 760),
                                          standalone: true, language: .ko)
            state.softwareUpdate = .init(phase: .available, release: offer)
            let root = SwiftalMainPanelView(state: state, streams: streams)
            let scene = SwiftalEngine(root: root, viewport: size).buildSceneSync()
            let row = try #require(scene.accessibilityNodes.first { $0.identifier == "update.status" })
            let button = try #require(scene.accessibilityNodes.first { $0.identifier == "update.install" })
            let footer = try #require(scene.accessibilityNodes.first { $0.identifier == "panel.status" })
            #expect(row.frame.y >= scene.scrollViewport.maxY && row.frame.maxY <= footer.frame.y)
            #expect(button.frame.maxX <= width && button.frame.maxY <= row.frame.maxY)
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
        try await UpdateInstaller.install(release, installed: installed, report: { _ in }) {
            await probe.launch(installed)
        }
        print("Upgrade from \(current) to \(release.version) committed")
        try await probe.finish()
        #expect(NSDictionary(contentsOf: info)?["CFBundleShortVersionString"] as? String == release.version)
        try UpdateInstaller.verifySignature(installed, identifier: UpdateInstaller.bundleID)
    }
}
