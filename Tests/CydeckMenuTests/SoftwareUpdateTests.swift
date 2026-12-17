import AppKit
import simd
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
                    // Only the alert contains a cube. A plain header badge cannot install.
                    #expect((action != nil) == (phase == .ready ? alert : phase.action != nil))
                    if phase == .ready {
                        _ = engine.handleTap(at: Point2D(x: 2, y: 2))
                        #expect(taps.value == 0)
                    }
                    #expect(scene.accessibilityNodes.contains { $0.identifier == "update.dismiss" } == (alert && !card.notice.ownsInput))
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
            var ordinary = state
            ordinary.softwareUpdate = nil
            let base = SwiftalMainPanelView(state: ordinary, actions: actions, streams: streams)
            let baseline = SwiftalEngine(root: base, viewport: size).buildSceneSync()
            let row = try #require(baseline.accessibilityNodes.first { $0.identifier == "panel.header" })
            let button = try #require(scene.accessibilityNodes.first { $0.identifier == "update.install" })
            let footer = try #require(baseline.accessibilityNodes.first { $0.identifier == "panel.status" })
            #expect(row.frame.maxY < scene.scrollViewport.y && scene.scrollViewport.maxY <= footer.frame.y)
            let pin = try #require(baseline.accessibilityNodes.first { $0.identifier == "panel.pin" })
            let core = try #require(baseline.accessibilityNodes.first { $0.identifier == "anatomy.core" })
            #expect(button.frame.maxX < pin.frame.x && button.frame.y > row.frame.maxY)
            #expect(abs(button.frame.midX - core.frame.midX) < 1)
            #expect(button.frame.width >= 30 && button.frame.height >= 30)
            #expect(scene.accessibilityNodes.compactMap(\.focusID) == ["update.install"])
            #expect(scene.hitRegions.count == 1)
            #expect(scene.scrollRegions.allSatisfy { $0.maxOffset == .zero })
            #expect(button.help?.contains(offer.version) == true)
            #expect(engine.handleTap(at: Point2D(x: button.frame.x + 10, y: button.frame.y + 12)))
            #expect(tapped.value == state.softwareUpdate)
            #expect(baseline.scrollViewport == scene.scrollViewport)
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
        for phase: UpdatePhase in [.available, .downloading(10), .downloading(99), .downloading(100), .verifying, .ready] {
            let echo = try #require(UpdateEcho(phase, reduceMotion: false))
            #expect(echo.density > last)
            last = echo.density
            #expect((phase.action != nil) == (phase == .ready))
            for reduce in [false, true] {
                let card = UpdateCard(notice: .init(phase: phase, release: offer), width: 320,
                                      install: {}, dismiss: {}, options: .init(reduceMotion: reduce))
                let scene = SwiftalEngine(root: card, viewport: .init(width: 320, height: UpdateCard.alertHeight)).buildSceneSync()
                let package = phase == .downloading(100) || phase == .verifying || phase == .ready
                #expect(scene.spatialLayers.contains { $0.id == "update.cube" } == package)
                #expect(scene.primitives.contains { $0.motion.isAnimated } == !reduce)
                #expect(scene.accessibilityNodes.contains { $0.identifier == "update.install" } == (phase == .ready))
                if phase == .ready {
                    if reduce { #expect(scene.particleAttraction == nil) }
                    else { #expect(scene.particleAttraction?.protectedRegion == Rect2D.zero) }
                }
            }
        }
    }

    @MainActor @Test func onlyTheVerifiedCubeCanInstallAndItOwnsItsHitArea() throws {
        let screen = try PanelFixtures.screen()
        let streams = SwiftalPanelChartStreams(screen)
        let taps = Signal<[UpdateNotice]>([])
        let behind = Signal(0)
        let actions = SwiftalPanelActions(onSelectMetric: { _ in behind.value += 1 },
                                          onSelectAnatomyMode: { _ in behind.value += 1 },
                                          onUpdate: { taps.value.append($0) })
        for width: Float in [320, 380] {
            for mode in AnatomyMode.allCases {
                let size = Size2D(width: width, height: 760)
                var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: CGFloat(width), height: 760),
                                              anatomyMode: mode, implantBlend: mode == .implants ? 1 : 0, language: .ko)
                func panel() -> SwiftalEngine {
                    let root = SwiftalMainPanelView(state: state, actions: actions, streams: streams)
                    return SwiftalEngine(root: root, viewport: size)
                }
                let baseline = panel().buildSceneSync()
                let header = try #require(baseline.accessibilityNodes.first { $0.identifier == "panel.header" })
                func headerText(_ scene: RenderScene) -> [String] {
                    scene.textRuns.filter { $0.frame.maxY <= header.frame.maxY }.map(\.text)
                }
                let ready = UpdateNotice(phase: .ready, release: offer, attemptID: UUID())
                state.softwareUpdate = ready
                let engine = panel()
                let scene = engine.buildSceneSync()
                let button = try #require(scene.accessibilityNodes.first { $0.identifier == "update.install" })
                #expect(scene.particleAttraction?.protectedRegion == Rect2D.zero)
                #expect(headerText(scene) == headerText(baseline))
                #expect(!scene.accessibilityNodes.contains { $0.identifier == "panel.header" })
                #expect(button.help?.contains(ready.versionLine) == true)
                let point = Point2D(x: button.frame.x + button.frame.width / 2, y: button.frame.y + button.frame.height / 2)
                #expect(button.label == "설치·재실행")
                #expect(engine.hitRegion(at: point)?.cursor == .pointingHand)
                taps.value = []
                for phase: UpdatePhase in [.available, .downloading(63), .downloading(100), .verifying] {
                    state.softwareUpdate = .init(phase: phase, release: offer)
                    let preview = panel()
                    let frame = preview.buildSceneSync()
                    #expect(!frame.accessibilityNodes.contains { $0.identifier == "update.install" })
                    #expect(headerText(frame) == headerText(baseline))
                    if case .downloading = phase {
                        #expect(frame.hitRegions.isEmpty)
                        let accessible = frame.accessibilityNodes.first { $0.identifier == "update.status" }
                        #expect(accessible?.label?.contains("%") == true)
                    }
                    if phase == .downloading(100) || phase == .verifying { _ = preview.handleTap(at: point) }
                    #expect(taps.value.isEmpty && behind.value == 0)
                }
                #expect(engine.handleTap(at: point))
                #expect(taps.value == [ready] && behind.value == 0)
                taps.value = []
                engine.setFocus(id: "update.install")
                #expect(engine.activateFocus())
                #expect(taps.value == [ready] && behind.value == 0)
            }
        }
    }

    @MainActor @Test func signalRemainsCenteredWhenAnatomyIsUnavailable() throws {
        for width: Float in [320, 380] {
            for (tab, settings) in [(PanelStratum.processes, false), (.agents, false), (.system, true), (.system, false)] {
                var screen = try PanelFixtures.screen()
                screen.overlayOptions = OverlayHUDOptions(isEnabled: true, style: .xray)
                if tab == .system && !settings { screen.sample = nil }
                let size = Size2D(width: width, height: 760)
                let streams = SwiftalPanelChartStreams(screen)
                var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: CGFloat(width), height: 760),
                                              stratum: tab, showSettingsSheet: settings, standalone: true, language: .ko)
                let taps = Signal<[UpdateNotice]>([])
                let settingsTaps = Signal(0)
                let actions = SwiftalPanelActions(onUpdate: { taps.value.append($0) }, onClose: {},
                                                  onToggleSettings: { settingsTaps.value += 1 })
                func panel() -> SwiftalEngine {
                    SwiftalEngine(root: SwiftalMainPanelView(state: state, actions: actions, streams: streams), viewport: size)
                }
                let baseline = panel().buildSceneSync()
                let pin = try #require(baseline.accessibilityNodes.first { $0.identifier == "panel.pin" })
                for phase: UpdatePhase in [.downloading(96), .verifying, .ready] {
                    let notice = UpdateNotice(phase: phase, release: offer, attemptID: UUID(),
                                              verifiedAt: phase == .ready ? 255.5 : nil)
                    state.softwareUpdate = notice
                    let engine = panel()
                    let scene = engine.buildSceneSync()
                    #expect(scene.scrollViewport == baseline.scrollViewport)
                    let flow = try #require(scene.particleAttraction)
                    #expect(flow.pulseStart == notice.verifiedAt)
                    #expect((flow.playback == .orbit(commit: nil, release: nil)) == (phase == .ready))
                    #expect(flow.protectedRegion == .zero)
                    #expect((flow.strength == 1) == (phase == .ready))
                    #expect(abs(flow.center.x - width / 2) < 0.1 && abs(flow.center.y - 380) < 0.1)
                    #expect(!scene.accessibilityNodes.contains { $0.identifier == "panel.pin" })
                    #expect(scene.spatialLayers.contains { $0.id == "update.cube" } == (phase != .downloading(96)))
                    let buttons = scene.accessibilityNodes.filter { $0.identifier == "update.install" }
                    #expect(buttons.count == (phase == .ready ? 1 : 0))
                    let header = try #require(baseline.accessibilityNodes.first { $0.identifier == "panel.header" })
                    if phase != .ready {
                        #expect(scene.hitRegions.isEmpty)
                        let current = try #require(scene.accessibilityNodes.first { $0.identifier == "update.status" })
                        #expect(current.label?.contains(offer.version) == true)
                    }
                    let labels = scene.textRuns.filter { $0.frame.maxY <= header.frame.maxY }.map(\.text)
                    #expect(!labels.contains("설치 준비 완료") && !labels.contains { $0.contains("96%") })
                    if let button = buttons.first {
                        let f = button.frame
                        #expect(f.width >= 44 && f.height >= 44 && f.maxX < pin.frame.x)
                        let toggle = try #require(baseline.accessibilityNodes.first { $0.identifier == PanelFocus.menuBarToggle.id })
                        #expect(!engine.handleTap(at: Point2D(x: toggle.frame.midX, y: toggle.frame.midY)))
                        #expect(settingsTaps.value == 0 && taps.value.isEmpty)
                        #expect(abs(f.midX - size.width / 2) < 0.1 && abs(f.midY - size.height / 2) < 0.1)
                        #expect(engine.handleTap(at: Point2D(x: f.x + 6, y: f.midY)))
                        #expect(taps.value == [notice])
                    } else {
                        _ = engine.handleTap(at: Point2D(x: pin.frame.x - 18, y: pin.frame.midY))
                        #expect(taps.value.isEmpty)
                    }
                }
            }
        }
    }

    @MainActor @Test(arguments: PanelAppearance.allCases)
    func updateExclusivelyOwnsEverySurface(_ appearance: PanelAppearance) throws {
        var screen = try PanelFixtures.screen()
        screen.panelAppearance = appearance
        let streams = SwiftalPanelChartStreams(screen)
        for width: CGFloat in [320, 380] {
            let options = DisplayOptions(reduceMotion: width == 320, increaseContrast: width == 380)
            let theme = Theme(options: options)
            for phase: UpdatePhase in [.available, .downloading(90), .offline, .verifying, .ready] {
                let notice = UpdateNotice(phase: phase, release: offer)
                func check(_ engine: SwiftalEngine) throws {
                    let scene = engine.buildSceneSync()
                    #expect(scene.accessibilityNodes.contains { $0.identifier == "update.status" })
                    #expect(scene.hitRegions.count == (phase == .ready ? 1 : 0))
                    #expect(!engine.handleTap(at: Point2D(x: 2, y: 2)))
                    let buttons = scene.accessibilityNodes.compactMap(\.focusID)
                    if phase == .ready {
                        #expect(buttons == ["update.install"])
                        let cube = try #require(scene.spatialLayers.first { $0.id == "update.cube" })
                        #expect(engine.handleTap(at: Point2D(x: cube.frame.midX, y: cube.frame.midY)))
                    } else {
                        #expect(buttons.isEmpty)
                    }
                }
                for style in OverlayStyle.allCases {
                    screen.overlayOptions.style = style
                    let presentation = OverlayPresentation(screen: screen, agentActiveRecently: true,
                                                           options: options, panelWidth: width)
                    let hud = SwiftalOverlayState(presentation: presentation, theme: theme, update: notice)
                    try check(SwiftalEngine(root: SwiftalOverlayHUDView(state: hud), viewport: hud.viewport))
                }
                for (tab, settings) in [(PanelStratum.system, false), (.processes, false), (.agents, false), (.system, true)] {
                    let state = SwiftalPanelState(data: PanelData(screen), theme: theme, size: .init(width: width, height: 760),
                                                  stratum: tab, showSettingsSheet: settings, softwareUpdate: notice)
                    let root = SwiftalMainPanelView(state: state, streams: streams)
                    try check(SwiftalEngine(root: root, viewport: .init(width: Float(width), height: 760)))
                }
            }
        }
    }

    @Test func handoffKeepsTheCubeAtItsScreenPositionAcrossDisplayOrigins() throws {
        let source = CGRect(x: -1040, y: 675, width: 380, height: 210)
        let request = UpdateHandoff(frame: source, focus: Point2D(x: 190, y: 105))
        let decoded = try #require(UpdateHandoff(arguments: ["CydeckMenu"] + request.arguments))
        #expect(request == decoded && !decoded.isHUD)
        let hud = UpdateHandoff(frame: source, focus: Point2D(x: 47, y: 35), hud: true)
        #expect(UpdateHandoff(arguments: hud.arguments) == hud)
        let receipt = try JSONEncoder().encode(hud)
        #expect(try JSONDecoder().decode(UpdateHandoff.self, from: receipt).isHUD)
        let legacy = try JSONEncoder().encode(request)
        #expect(try !JSONDecoder().decode(UpdateHandoff.self, from: legacy).isHUD)
        let bounds = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let placement = decoded.placement(size: CGSize(width: 320, height: 760), in: bounds)
        #expect(bounds.contains(placement.frame))
        #expect(placement.frame.minX + CGFloat(placement.focus.x) == request.cube.x)
        #expect(placement.frame.maxY - CGFloat(placement.focus.y) == request.cube.y)
        #expect(UpdateHandoff(arguments: [UpdateHandoff.flag,"0","nan","0","0"]) == nil)
        #expect(UpdateHandoff(arguments: [UpdateHandoff.flag,"0"]) == nil)
    }

    @MainActor @Test func updateHasOneMovingFocusUntilTheNewSceneArrives() throws {
        let screen = try PanelFixtures.screen()
        let streams = SwiftalPanelChartStreams(screen)
        let size = Size2D(width: 380, height: 760)
        var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: 380, height: 760),
                                      standalone: true, language: .ko)
        func scene(_ phase: UpdatePhase, _ transit: UpdateTransit? = nil) -> RenderScene {
            state.softwareUpdate = UpdateNotice(phase: phase, release: offer, verifiedAt: 12, transit: transit)
            let view = SwiftalMainPanelView(state: state, streams: streams)
            return SwiftalEngine(root: view, viewport: size).buildSceneSync()
        }
        let ready = scene(.ready)
        let center = try #require(ready.particleAttraction?.center)
        for phase: UpdatePhase in [.installing, .restarting] {
            let departing = scene(phase, .departing(commit: 13, release: 16))
            let flow = try #require(departing.particleAttraction)
            #expect(flow.playback == .orbit(commit: 13, release: 16))
            #expect(flow.center == center && flow.pulseStart == 12 && flow.focalDiameter > 0)
            #expect(departing.spatialLayers.contains { $0.id == "update.cube" })
            #expect(!departing.accessibilityNodes.contains { $0.identifier == "update.install" })
            #expect(departing.accessibilityNodes.contains { $0.identifier == "update.status" })
        }
        let receiving = scene(.complete, .arriving(origin: center, release: 16))
        #expect(receiving.particleAttraction?.playback == .burst)
        #expect(receiving.particleAttraction?.pulseStart == 16 && receiving.particleAttraction?.center == center)
        #expect(!receiving.spatialLayers.contains { $0.id == "update.cube" })
        #expect(receiving.hitRegions.isEmpty)
        for phase: UpdatePhase in [.complete, .failed(.restored)] {
            let recovered = scene(phase)
            #expect(recovered.particleAttraction == nil)
            #expect(recovered.accessibilityNodes.contains { $0.identifier == "panel.header" })
        }
    }

    @Test func supportingHandStaysJoinedThroughExpansionAndReversal() {
        let wrist = UpdateRig.wrist, elbow = UpdateRig.elbow
        let tip = wrist + UpdateRig.restingHand.act([13.5, -3.4, 0])
        let panel = UpdatePose(focus: Point2D(x: 190, y: 300), spread: 260, side: 50, turn: -0.19)
        for xray in [true, false] {
            let hud = UpdatePose.compact(xray: xray, bounds: Rect2D(width: 292, height: xray ? 88 : 48))
            var previous = UpdateRig(hud).skin(tip, wristWeight: 1)
            #expect(previous.x > 0)
            for step in 0...32 {
                let t = Float(step) / 32
                let rig = UpdateRig(hud.toward(panel, at: t))
                let reverse = UpdateRig(panel.toward(hud, at: 1 - t))
                let root = rig.skin(wrist, wristWeight: 1)
                #expect(simd_distance(rig.forearm(wrist), root) < 0.001)
                #expect(simd_distance(rig.upperArm(elbow), rig.forearm(elbow)) < 0.001)
                #expect(abs(simd_distance(root, rig.upperArm(elbow)) - simd_distance(wrist, elbow)) < 0.001)
                let fingertip = rig.skin(tip, wristWeight: 1)
                #expect(simd_distance(fingertip, reverse.skin(tip, wristWeight: 1)) < 0.001)
                #expect(simd_distance(fingertip, previous) < 1)
                previous = fingertip
            }
        }
    }

    @MainActor @Test func cubeTurnsWithoutLayoutAndFreezesUnderReduceMotion() throws {
        let renderer = try MetalBackgroundRenderer()
        let size = Size2D(width: 320, height: UpdateCard.alertHeight)
        for reduce in [false, true] {
            let card = UpdateCard(notice: .init(phase: .ready, release: offer), width: size.width,
                                  install: {}, dismiss: {}, options: .init(reduceMotion: reduce))
            let engine = SwiftalEngine(root: card, consumer: renderer, viewport: size, scale: 2)
            let scene = engine.buildSceneSync()
            let button = try #require(scene.accessibilityNodes.first { $0.identifier == "update.install" })
            let f = button.frame
            #expect(abs(f.midX - size.width / 2) < 0.1 && abs(f.midY - size.height / 2) < 0.1)
            let cube = try #require(scene.spatialLayers.first { $0.id == "update.cube" })
            let dots = scene.primitives.filter { $0.scrollGroup == cube.groupId }
            #expect(!dots.isEmpty)
            #expect(dots.allSatisfy { dot in
                dot.isSpinningPoint && dot.motion.isAnimated == !reduce &&
                    hypot(dot.param0 - dot.param2, dot.param1 - dot.param3) < 0.1
            })
            #expect(Set(dots.map(\.motion.pivot)).count == 1)
            #expect(Set(dots.map(\.cornerRadius)).count > 4)
            let left = try #require(dots.map(\.param0).min())
            let right = try #require(dots.map(\.param0).max())
            #expect(right - left < f.width / 3)
            let crop = CGRect(x: CGFloat(f.x * 2), y: CGFloat(f.y * 2),
                              width: CGFloat(f.width * 2), height: CGFloat(f.height * 2))
            func box(at time: Double) throws -> Data {
                let image = try renderer.renderOffscreen(scene: scene, animationClock: time)
                let pixels = try #require(image.cropping(to: crop)?.dataProvider?.data)
                return pixels as Data
            }
            let start = try box(at: 0)
            let turned = try box(at: 0.4)
            #expect((start == turned) == reduce)
            let wrapped = try box(at: GPUMotionClock.wrapPeriod + 22)
            let waiting = try box(at: 22)
            #expect(wrapped == waiting)
            let spinning = try box(at: 22.45)
            #expect((waiting == spinning) == reduce)
            #expect(engine.layoutPassCount == 1)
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
        // Simulate a kill after the first third was flushed. GitHub may use either
        // a partial response or a full response via the signed redirect.
        let partial = try FileHandle(forWritingTo: disk)
        try partial.truncate(atOffset: UInt64(release.bytes / 3))
        try partial.close()
        let resumed = Signal(-1)
        try await release.download(to: disk) { value in
            if resumed.peek() < 0 { resumed.value = value }
        }
        #expect(resumed.peek() == 33)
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

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CYDECK_UPDATE_HANDOFF_APP"] != nil))
    func replacementPresentsTheBurstBeforeConfirmingLaunch() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["CYDECK_UPDATE_HANDOFF_APP"])
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Cydeck.app", isDirectory: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: app)
        let probe = LaunchProbe()
        // Opt in on a Mac with its compact HUD enabled. Never change the user's defaults.
        let hud = ProcessInfo.processInfo.environment["CYDECK_UPDATE_HANDOFF_HUD"] == "1"
        try probe.requestHandoff(to: app, hud: hud)
        let ready = await probe.launch(app)
        try #require(ready)
        try await probe.finish()
    }

    /// Only the startup handshake decides whether to keep the new bundle. Stopping the test
    /// instance is a separate assertion after the installer commits the swap.
    @MainActor private final class LaunchProbe {
        private var instance: NSRunningApplication?
        private var handoff: UpdateHandoff?
        private var storage: UpdateStorage?
        private var releases: [Double] = []

        func requestHandoff(to app: URL, hud: Bool = false) throws {
            let screen = try #require(NSScreen.main?.visibleFrame)
            let frame = CGRect(x: screen.maxX - 400, y: screen.maxY - 760, width: 380, height: 760)
            handoff = UpdateHandoff(frame: frame, focus: Point2D(x: 190, y: 210), hud: hud)
            let live = try #require(UpdateStorage.live(installed: app.resolvingSymlinksInPath()))
            storage = live
        }

        func launch(_ url: URL) async -> Bool {
            instance = await SoftwareUpdate.launchReplacement(at: url, reopenPanel: handoff.map { !$0.isHUD } ?? false,
                handoff: handoff) { self.releases.append($0) }
            if let handoff, let storage, instance != nil {
                let confirmed = GPUMotionClock.now()
                let arrival = storage.load()
                #expect(releases.count == 1)
                if let release = releases.first { #expect(confirmed >= release + 0.65) }
                #expect(arrival?.burstAt != nil && arrival?.geometry == handoff)
                if handoff.isHUD { #expect(MotionJournal(storage).load()?.mode == .compact) }
            }
            return instance?.isFinishedLaunching == true
        }

        func finish() async throws {
            let app = try #require(instance)
            defer { if let storage { try? FileManager.default.removeItem(at: storage.root) } }
            if let storage {
                for _ in 0..<90 {
                    if storage.load()?.burstAt == nil { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                let receipt = storage.load()
                #expect(receipt?.burstAt == nil && receipt?.phase == .complete)
                if handoff?.isHUD == true { #expect(MotionJournal(storage).load()?.mode == .compact) }
                print("Handoff received \(releases.count) release signal(s), final state \(String(describing: receipt?.phase))")
            }
            print("Relaunch acknowledged by PID \(app.processIdentifier)")
            app.terminate()
            for _ in 0..<300 where !app.isTerminated { try await Task.sleep(for: .milliseconds(50)) }
            #expect(app.isTerminated)
        }
    }

    /// Wait past the former 12-second timer on a disposable signed app before activating its cube.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CYDECK_UPDATE_PRIOR"] != nil))
    func signedReleaseWaitsForCubeActivation() async throws {
        let prior = try #require(ProcessInfo.processInfo.environment["CYDECK_UPDATE_PRIOR"])
        let dir = try sandbox()
        defer { try? FileManager.default.removeItem(at: dir) }
        let installed = dir.appendingPathComponent("Cydeck.app")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: prior), to: installed)
        let info = installed.appendingPathComponent("Contents/Info.plist")
        let current = try #require(NSDictionary(contentsOf: info)?["CFBundleShortVersionString"] as? String)
        let probe = LaunchProbe()
        let storage = UpdateStorage(root: dir.appendingPathComponent("continuity"))
        var operations = SoftwareUpdate.Operations()
        operations.latest = { try await UpdateRelease.latest(current: current) }
        operations.prepare = { release, report in
            try await UpdateInstaller.prepare(release, installed: installed, storage: storage, report: report)
        }
        operations.commit = { prepared, _ in
            try await UpdateInstaller.commit(prepared, installed: installed) { await probe.launch(installed) }
        }
        var finished = false
        operations.terminate = { finished = true }
        let suite = "cydeck-update-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let subject = SoftwareUpdate(operations: operations, defaults: defaults, storage: storage)
        await subject.check()
        let target = try #require(subject.notice?.release?.version)
        let ready = try #require(subject.notice)
        #expect(ready.phase == .ready)
        subject.hideAlert()
        try await Task.sleep(for: .seconds(15))
        #expect(!finished)
        #expect(NSDictionary(contentsOf: info)?["CFBundleShortVersionString"] as? String == current)
        if finished {
            try await probe.finish()
            return
        }
        #expect(subject.notice == ready)
        #expect(storage.load()?.approval == nil)
        print("No exchange before cube activation after 15 seconds on \(current)")
        let install = try #require(subject.act(ready))
        #expect(subject.act(ready) == nil)
        await install.value
        #expect(finished)
        try await probe.finish()
        #expect(NSDictionary(contentsOf: info)?["CFBundleShortVersionString"] as? String == target)
        try UpdateInstaller.verifySignature(installed, identifier: UpdateInstaller.bundleID)
        print("Cube-confirmed installation from \(current) to \(target) verified")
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
        if ProcessInfo.processInfo.environment["CYDECK_UPDATE_HANDOFF_APP"] != nil {
            try probe.requestHandoff(to: installed)
        }
        let storage = UpdateStorage(root: dir.appendingPathComponent("continuity"))
        let first = try await UpdateInstaller.prepare(release, installed: installed, storage: storage, report: { _ in })
        let prepared = try await UpdateInstaller.prepare(release, installed: installed, storage: storage) {
            #expect($0 == .verifying)
        }
        #expect(first.candidate == prepared.candidate)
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
