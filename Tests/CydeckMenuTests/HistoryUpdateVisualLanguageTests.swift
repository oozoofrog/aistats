import AppKit
import CydeckCore
import Foundation
import simd
import Swiftal
import Testing
@testable import CydeckMenu

/// 100% compliance verification suite for `docs/design/DEUS_EX_UPDATE_VISUAL_LANGUAGE.md` (v1.0):
/// - A1: 1:1 Quadrant Guide-Rail Outer Slide Docking (`scale == .one`, zero free-flight tumble)
/// - A2: 7-Leaf Brass Iris Opening + Rear Lead-Screw Z-Lift Cartridge Elevator (`z: -48 → +24`, `scale == .one`)
/// - A3: Full Mechanical 4-Arm Check-Bolt Recoil (`2.0°`) + `offline` Emergency Brake Ratchet Pawl (`14°` + `1.5°` recoil)
@MainActor
struct HistoryUpdateVisualLanguageTests {
    private let release = UpdateRelease(
        version: "1.16.0",
        bytes: 24_806_400,
        digest: "sha256:" + String(repeating: "a9c4e21b", count: 8)
    )

    private func panelScene(
        _ phase: UpdatePhase?,
        check: UpdateInstaller.Check? = nil,
        reduced: Bool = false,
        contrast: Bool = false,
        width: CGFloat = 320,
        language: L10n.Language = .ko,
        clearColor: ColorRGBA = .clear
    ) throws -> RenderScene {
        let (screen, window) = try PanelFixtures.historyRecording()
        let streams = SwiftalPanelChartStreams(screen)
        var notice = phase.map { UpdateNotice(phase: $0, release: $0 == .checking ? nil : release, signalAt: 1) }
        notice?.inspection = check
        if case .downloading(let n) = phase {
            notice?.receivedBytes = (release.bytes * Int64(n) + 99) / 100
        }
        if phase == .complete { notice?.transit = .arriving(origin: .zero, release: 1) }
        if phase == .offline { notice?.lastTransfer = 66 }
        let options = DisplayOptions(reduceMotion: reduced, increaseContrast: contrast)
        var state = SwiftalPanelState(
            data: PanelData(screen),
            size: CGSize(width: width, height: 760),
            stratum: .system,
            history: HistoryDisplay(window: window, pinned: 14, activity: PanelFixtures.historyActivity(window)),
            softwareUpdate: notice,
            language: language
        )
        state.theme = Theme(options: options)
        var bank = FanRotorBank()
        bank.update(fanCount: state.historyBoard?.fanCount ?? 0, readings: state.readings, allowMotion: !reduced, at: 0)
        state.fanRotors = bank.rotors
        return L10n.withLocale(language.rawValue) {
            SwiftalEngine(
                root: SwiftalMainPanelView(state: state, streams: streams),
                viewport: Size2D(width: Float(width), height: 760),
                scale: 2,
                clearColor: clearColor
            ).buildSceneSync()
        }
    }

    private func hudScene(
        _ phase: UpdatePhase,
        check: UpdateInstaller.Check? = nil,
        reduced: Bool = false,
        contrast: Bool = false,
        clearColor: ColorRGBA = .clear
    ) throws -> RenderScene {
        var screen = try PanelFixtures.screen()
        screen.panelAppearance = .his
        let options = DisplayOptions(reduceMotion: reduced, increaseContrast: contrast)
        let hud = OverlayPresentation(screen: screen, agentActiveRecently: false, options: options, panelWidth: 320)
        var notice = UpdateNotice(phase: phase, release: phase == .checking ? nil : release, signalAt: 1)
        notice.inspection = check
        if case .downloading(let n) = phase {
            notice.receivedBytes = (release.bytes * Int64(n) + 99) / 100
        }
        if phase == .complete { notice.transit = .arriving(origin: .zero, release: 1) }
        if phase == .offline { notice.lastTransfer = 66 }
        var bank = FanRotorBank()
        bank.update(fanCount: hud.historyBoard?.fanCount ?? 0, readings: hud.cutaway, allowMotion: !reduced, at: 0)
        let state = SwiftalOverlayState(
            presentation: hud,
            theme: Theme(options: options),
            fanRotors: bank.rotors,
            update: notice,
            language: .ko
        )
        return L10n.withLocale("ko") {
            SwiftalEngine(
                root: SwiftalOverlayHUDView(state: state),
                viewport: state.viewport,
                scale: 2,
                clearColor: clearColor
            ).buildSceneSync()
        }
    }

    /// Verifies A1 (1:1 Quadrant Rail Slide Docking, zero shrinking/free-flight) and
    /// A2 (7-Leaf Iris Opening + Rear Lead-Screw Z-Lift Cartridge Elevator `z: -48 → +24`, `scale == .one`).
    @Test func a1AndA2RigidRailDockingAndRearZLiftElevator() throws {
        let phases: [UpdatePhase] = [
            .checking, .available, .downloading(20), .downloading(50),
            .downloading(75), .downloading(100), .offline, .verifying,
            .ready, .installing, .restarting, .complete
        ]
        for compact in [false, true] {
            let size = compact ? Size2D(width: 244, height: 248) : Size2D(width: 320, height: 760)
            let sampleRect = Rect2D(x: 42, y: 64, width: 58, height: 42)
            for phase in phases {
                var notice = UpdateNotice(phase: phase, release: release, signalAt: 1)
                if phase == .offline { notice.lastTransfer = 66 }
                let pose = HistoryPlacement(notice, compact: compact, size: size)
                // Zero scaling anywhere across carriage, linkage, cartridge, and every chip/pin/fan/cluster!
                #expect(pose.carriage(gears: true).scale == .one)
                #expect(pose.carriage(gears: false).scale == .one)
                #expect(pose.linkageMount.scale == .one)
                #expect(pose.corePose.scale == .one)
                for part in [HistoryPart.socket, .chip(.cpu), .chip(.gpu), .chip(.memory), .chip(.disk),
                             .chip(.network), .chip(.battery), .fan(0), .cluster(0), .pin(0), .pin(12)] {
                    let xf = pose.transform(part, sampleRect)
                    #expect(xf.scale == .one)
                    #expect(xf.opacity == 1)
                    // No mid-air parabolic Z pop-up or wild tumbling!
                    #expect(xf.translation.z <= 5)
                    #expect(abs(xf.rotationEuler.x) < 0.001 && abs(xf.rotationEuler.z) < 0.001)
                }
            }

            // A2 Z-lift monotonic ascent across 50% → 75% → 100%, then firm seating on `.installing`.
            let p50 = HistoryPlacement(UpdateNotice(phase: .downloading(50), release: release), compact: compact, size: size)
            let p75 = HistoryPlacement(UpdateNotice(phase: .downloading(75), release: release), compact: compact, size: size)
            let p100 = HistoryPlacement(UpdateNotice(phase: .downloading(100), release: release), compact: compact, size: size)
            let pLock = HistoryPlacement(UpdateNotice(phase: .installing, release: release), compact: compact, size: size)
            #expect(p50.corePose.translation.z == HistoryPlacement.cartridgeStowedZ)
            #expect(p75.corePose.translation.z > p50.corePose.translation.z)
            #expect(p100.corePose.translation.z == HistoryPlacement.cartridgeRaisedZ)
            #expect(p50.corePose.depthBrightness < p75.corePose.depthBrightness && p75.corePose.depthBrightness < p100.corePose.depthBrightness)
            #expect(pLock.corePose.translation.z == HistoryPlacement.cartridgeSeatedZ)
        }

        // Verify visible service bay rails, lift posts, brake pawl, and solid shutter (opacity == 1) in real scenes.
        let s60 = try panelScene(.downloading(60))
        let meshIDs = Set(s60.meshes3D.map(\.id))
        #expect(meshIDs.contains("his.update.rails"))
        #expect(meshIDs.contains("his.update.liftposts"))
        #expect(meshIDs.contains("his.brake.mesh"))
        let camLayer = try #require(s60.spatialLayers.first { $0.id == "his.update.cam.mount" })
        #expect(camLayer.declared.opacity == 1 && camLayer.declared.scale == .one)

        // Verify directional Metal lighting (`isUnlit == false`) on cartridge + Increase Contrast emissive floor.
        let litCart = HistoryMechanism.cartridge(.zero, 28, contrast: false)
        let hcCart = HistoryMechanism.cartridge(.zero, 28, contrast: true)
        #expect(litCart.vertices.allSatisfy { !$0.isUnlit })
        #expect((hcCart.vertices.first?.emissive ?? 0) > (litCart.vertices.first?.emissive ?? 0))
    }

    /// Verifies A3 (4-step verification bolt ballistic recoil `2.0°`, `offline` emergency brake pawl `14°`
    /// slam + `1.5°` counter-recoil, Reduce Motion instant snap, and transparent outer 2px edges).
    @Test func a3CheckBoltRecoilOfflineBrakePawlAndInvariants() throws {
        var drive = HistoryDrive()
        let s70 = try panelScene(.downloading(70))
        _ = drive.advance(s70, at: 1.0)
        // Brake disengaged (`-14°`) during active download.
        let brakeOpen = try #require(drive.flights["his.brake.pawl"])
        #expect(abs(brakeOpen.to.rotationEuler.z - (-HistoryPlacement.brakeEngageRadians)) < 0.001)

        // Entering `.offline`: brake pawl slams `14°` to `0` + `1.5°` counter-recoil on `his.brake.kick`!
        let sOff = try panelScene(.offline)
        _ = drive.advance(sOff, at: 2.0)
        let brakeSlam = try #require(drive.flights["his.brake.pawl"])
        let brakeKick = try #require(drive.flights["his.brake.kick"])
        #expect(abs(brakeSlam.to.rotationEuler.z) < 0.001 && brakeSlam.timeline.duration > 0.05)
        #expect(abs(brakeKick.from.rotationEuler.z + HistoryPlacement.brakeRecoilRadians) < 0.001)
        #expect(abs(brakeKick.to.rotationEuler.z) < 0.0001)

        // Resuming download lifts the brake pawl back `-14°`.
        let s85 = try panelScene(.downloading(85))
        _ = drive.advance(s85, at: 3.0)
        #expect(abs((drive.flights["his.brake.pawl"]?.to.rotationEuler.z ?? 0) + HistoryPlacement.brakeEngageRadians) < 0.001)

        // Verification checks: passing from `.digest` → `.signature` seats pawl 0 and fires `2.0°` recoil!
        _ = drive.advance(try panelScene(.verifying, check: .digest), at: 4.0)
        _ = drive.advance(try panelScene(.verifying, check: .signature), at: 5.0)
        let recoil0 = try #require(drive.flights["his.pawlrecoil.0"])
        #expect(abs(abs(recoil0.from.rotationEuler.z) - HistoryPlacement.checkBoltRecoilRadians) < 0.001)
        #expect(abs(recoil0.to.rotationEuler.z) < 0.0001 && recoil0.timeline.duration > 0.05)

        // Reduce Motion snaps brake & recoil immediately (`duration == 0`).
        _ = drive.advance(try panelScene(.offline, reduced: true), at: 6.0)
        #expect(drive.flights.values.allSatisfy { !$0.timeline.repeats && $0.timeline.duration == 0 })

        // Outer 2px transparency check across key phases on BOTH Main (`320pt`/`380pt`) and Compact HUD.
        let renderer = try MetalBackgroundRenderer()
        for width in [CGFloat(320), 380] {
            for phase in [UpdatePhase.available, .downloading(72), .offline, .verifying, .ready, .installing] {
                let scene = try panelScene(phase, check: phase == .verifying ? .bundle : nil, width: width, clearColor: .clear)
                let bmp = NSBitmapImageRep(cgImage: try renderer.renderOffscreen(scene: scene, animationClock: 2.0))
                for y in stride(from: 10, to: bmp.pixelsHigh - 10, by: 36) {
                    for x in [2, bmp.pixelsWide - 3] {
                        #expect(bmp.colorAt(x: x, y: y)?.alphaComponent == 0)
                    }
                }
            }
        }
        for phase in [UpdatePhase.available, .downloading(72), .offline, .ready] {
            let scene = try hudScene(phase, clearColor: .clear)
            let bmp = NSBitmapImageRep(cgImage: try renderer.renderOffscreen(scene: scene, animationClock: 2.0))
            for y in stride(from: 10, to: bmp.pixelsHigh - 10, by: 24) {
                for x in [2, bmp.pixelsWide - 3] {
                    #expect(bmp.colorAt(x: x, y: y)?.alphaComponent == 0)
                }
            }
        }
    }

    /// Optional deterministic Metal capture for RemoteDebug review (`CYDECK_HIS_UPDATE_MAIN_MOVIE`,
    /// `CYDECK_HIS_UPDATE_HUD_MOVIE`, `CYDECK_HIS_UPDATE_STORYBOARD`).
    @Test func renderUpdateServiceBayMedia() throws {
        let env = ProcessInfo.processInfo.environment
        let mainDir = env["CYDECK_HIS_UPDATE_MAIN_MOVIE"]
        let hudDir = env["CYDECK_HIS_UPDATE_HUD_MOVIE"]
        let boardDir = env["CYDECK_HIS_UPDATE_STORYBOARD"]
        guard mainDir != nil || hudDir != nil || boardDir != nil else { return }

        let renderer = try MetalBackgroundRenderer()
        let bg = RGB(hex: 0x020307).rgba

        // Timeline (~14.5s @ 24fps = 348 frames):
        //   0..23:   Live Main Board rest (or checking on HUD)
        //   24..47:  checking → available (Phase 1: Service Bay opening + 1:1 quadrant rail slide docking)
        //   48..107: downloading 0% → 66% (Phase 2a: 7-leaf iris opening + 9-col register + early Z-lift)
        //   108..143: offline pause (Phase 2-Pause: 14° emergency brake ratchet pawl slam + 1.5° recoil!)
        //   144..185: downloading 67% → 100% (Phase 2b: brake release + full Z-lift to z = +24)
        //   186..245: verifying 4 checks (Phase 3: SHA-256 → DMG → Cydeck.app → Gatekeeper 4-arm bolt recoil + keys)
        //   246..281: ready (Phase 4: cartridge prime + 36T/18T idle spin)
        //   282..311: installing → restarting (Phase 5a: cartridge seated z=-14 + iris seal)
        //   312..347: complete → live board (Phase 5b: rail return + live clockwork handoff)
        func stepSpec(frame: Int) -> (UpdatePhase?, UpdateInstaller.Check?) {
            switch frame {
            case 0..<24: return (nil, nil)
            case 24..<36: return (.checking, nil)
            case 36..<48: return (.available, nil)
            case 48..<108:
                let pct = (frame - 48) * 66 / 59
                return (.downloading(pct), nil)
            case 108..<144: return (.offline, nil)
            case 144..<186:
                let pct = 67 + (frame - 144) * 33 / 41
                return (.downloading(pct), nil)
            case 186..<246:
                let idx = min(3, (frame - 186) / 15)
                return (.verifying, UpdateInstaller.Check.allCases[idx])
            case 246..<282: return (.ready, nil)
            case 282..<298: return (.installing, nil)
            case 298..<312: return (.restarting, nil)
            case 312..<334: return (.complete, nil)
            default: return (nil, nil)
            }
        }

        if let mainDir {
            HistoryNumericMemory.reset()
            var drive = HistoryDrive()
            var lastKey = ""
            var currentScene = try panelScene(nil, clearColor: bg)
            _ = drive.advance(currentScene, at: 0)
            for frame in 0..<348 {
                let time = Double(frame) / 24.0
                let (phase, check) = stepSpec(frame: frame)
                let key = "\(String(describing: phase)):\(String(describing: check))"
                if key != lastKey {
                    lastKey = key
                    currentScene = try HistoryNumericMemory.$clockOverride.withValue(time) {
                        try panelScene(phase, check: check, clearColor: bg)
                    }
                    _ = drive.advance(currentScene, at: time)
                }
                try autoreleasepool {
                    let img = try renderer.renderOffscreen(
                        scene: currentScene,
                        animationClock: time,
                        spatialTransitions: Array(drive.flights.values)
                    )
                    let png = try #require(NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: mainDir).appendingPathComponent(String(format: "%04d.png", frame)))
                }
            }
        }

        if let hudDir {
            HistoryNumericMemory.reset()
            var drive = HistoryDrive()
            var lastKey = ""
            var currentScene = try hudScene(.checking, clearColor: bg)
            _ = drive.advance(currentScene, at: 0)
            for frame in 24..<336 {
                let outIdx = frame - 24
                let time = Double(outIdx) / 24.0
                let (phaseOpt, check) = stepSpec(frame: frame)
                let phase = phaseOpt ?? .complete
                let key = "\(phase):\(String(describing: check))"
                if key != lastKey {
                    lastKey = key
                    currentScene = try HistoryNumericMemory.$clockOverride.withValue(time) {
                        try hudScene(phase, check: check, clearColor: bg)
                    }
                    _ = drive.advance(currentScene, at: time)
                }
                try autoreleasepool {
                    let img = try renderer.renderOffscreen(
                        scene: currentScene,
                        animationClock: time,
                        spatialTransitions: Array(drive.flights.values)
                    )
                    let png = try #require(NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: hudDir).appendingPathComponent(String(format: "%04d.png", outIdx)))
                }
            }
        }

        // Export 6-keyframe visual inspection strip covering all 6 phases of Update Service Bay v1.0.
        if let boardDir {
            let shots: [(String, UpdatePhase, UpdateInstaller.Check?)] = [
                ("0-dock", .available, nil),
                ("1-iris", .downloading(45), nil),
                ("2-brake", .offline, nil),
                ("3-zlift", .downloading(92), nil),
                ("4-verify", .verifying, .bundle),
                ("5-lock", .installing, nil),
            ]
            HistoryNumericMemory.reset()
            var drive = HistoryDrive()
            var t = 1.0
            for (name, phase, check) in shots {
                let s = try HistoryNumericMemory.$clockOverride.withValue(t) {
                    try panelScene(phase, check: check, clearColor: bg)
                }
                _ = drive.advance(s, at: t)
                let sampleT = t + 0.45
                let img = try renderer.renderOffscreen(scene: s, animationClock: sampleT,
                                                       spatialTransitions: Array(drive.flights.values))
                let png = try #require(NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: boardDir).appendingPathComponent("main-\(name).png"))
                t += 2.0
            }
        }
    }
}
