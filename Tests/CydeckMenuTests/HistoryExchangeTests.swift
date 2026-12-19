import AppKit
import simd
import Testing
import Swiftal
@testable import CydeckMenu

@MainActor
struct HistoryExchangeTests {
    let release = UpdateRelease(version: "9.2.1", bytes: 23_114_001, digest: "sha256:" + String(repeating: "d1e59fcd", count: 8))

    @Test(arguments: [CGFloat(320), 380])
    func metalExchange(width: CGFloat) throws {
        var screen = try PanelFixtures.screen()
        screen.panelAppearance = .his
        let charts = SwiftalPanelChartStreams(screen)
        let path = ProcessInfo.processInfo.environment["CYDECK_EXCHANGE_SHOTS"]
        let hud = OverlayPresentation(screen: screen, agentActiveRecently: false, options: .init(), panelWidth: width)
        let renderer = try MetalBackgroundRenderer()
        let phases: [UpdatePhase] = [.checking, .downloading(30), .downloading(80), .verifying, .ready, .installing, .complete]
        for (i, phase) in phases.enumerated() {
            var notice = UpdateNotice(phase: phase, release: release, signalAt: 1)
            if case .downloading(let n) = phase { notice.receivedBytes = (release.bytes*Int64(n)+99)/100 }
            if phase == .verifying { notice.inspection = .signature }
            if phase == .complete { notice.transit = .arriving(origin: .zero, release: 1) }
            func render<V: SwiftalView>(_ view: V, size: Size2D, name: String) throws {
                let engine = SwiftalEngine(root: view, viewport: size, scale: 2, clearColor: RGB(hex: 0x020307).rgba)
                let scene = engine.buildSceneSync()
                let meshes = scene.meshes3D
                #expect(Set(meshes.map(\.id)).count == meshes.count)
                #expect(scene.particleAttraction == nil)
                let ids = Set(meshes.map(\.id))
                for metric in MetricID.allCases {
                    let id = "his.update." + metric.rawValue
                    #expect(meshes.contains { $0.id == id && $0.layerID == id + ".mount" })
                }
                #expect(ids.contains("his.update.fan.0"))
                #expect(ids.contains("his.update.cluster.0") && ids.contains("his.update.cluster.1"))
                #expect(ids.isSuperset(of: ["his.update.gear", "his.update.escapement", "his.update.brass"]))
                #expect(ids.filter { $0.hasPrefix("his.update.pin.") }.count == 16)
                #expect(scene.accessibilityNodes.compactMap(\.focusID) == (phase == .ready ? ["update.install"] : []))
                let image = try renderer.renderOffscreen(scene: scene, animationClock: 5)
                if let path {
                    let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                    try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name)-\(Int(width))-\(i).png"))
                }
            }
            let state = SwiftalPanelState(data: PanelData(screen), size: .init(width: width, height: 760),
                                          softwareUpdate: notice, language: width == 320 ? .ko : .en)
            try render(SwiftalMainPanelView(state: state, streams: charts), size: Size2D(width: Float(width),height: 760), name: "panel")
            let compact = SwiftalOverlayState(presentation: hud, theme: Theme(), update: notice, language: state.language)
            try render(SwiftalOverlayHUDView(state: compact), size: compact.viewport, name: "hud")
        }
    }
}

extension HistoryExchangeTests {
    private func hudScene(_ phase: UpdatePhase, reduced: Bool = false, check: UpdateInstaller.Check? = nil,
                          prime: Bool = false) throws -> RenderScene {
        var screen = try PanelFixtures.screen()
        screen.panelAppearance = .his
        let options = DisplayOptions(reduceMotion: reduced)
        let hud = OverlayPresentation(screen: screen, agentActiveRecently: false, options: options, panelWidth: 320)
        var notice = UpdateNotice(phase: phase, release: release, signalAt: 1)
        notice.inspection = check
        if phase == .complete { notice.transit = .arriving(origin: .zero, release: prime ? .greatestFiniteMagnitude : 1) }
        if phase == .offline { notice.lastTransfer = 68 }
        var bank = FanRotorBank()
        bank.update(fanCount: hud.historyBoard?.fanCount ?? 0, readings: hud.cutaway, allowMotion: !reduced, at: 0)
        let state = SwiftalOverlayState(presentation: hud, theme: Theme(options: options),
                                        fanRotors: bank.rotors, update: notice, language: .ko)
        return L10n.withLocale("ko") {
            SwiftalEngine(root: SwiftalOverlayHUDView(state: state), viewport: state.viewport, scale: 2,
                          clearColor: RGB(hex: 0x020307).rgba).buildSceneSync()
        }
    }

    @Test func driveHoldsAtMeasuredStopsAndResumesFromTheDisplayedPose() throws {
        var drive = HistoryDrive()
        let core = "his.update.core.mount"
        let first = try hudScene(.downloading(50))
        _ = drive.advance(first, at: 0)
        // v1.0 Update Service Bay: 1:1 scale ALWAYS (`scale == .one`); cartridge starts recessed at `z = -48`.
        #expect(drive.flights[core]?.to.scale == .one)
        #expect(abs((drive.flights[core]?.to.translation.z ?? 0) - HistoryPlacement.cartridgeStowedZ) < 0.001)
        #expect(drive.advance(first, at: 0.1).isEmpty)
        _ = drive.advance(try hudScene(.downloading(68)), at: 1)
        let flight = try #require(drive.flights[core])
        let expectedZ = HistoryPlacement.cartridgeStowedZ
            + (HistoryPlacement.cartridgeRaisedZ - HistoryPlacement.cartridgeStowedZ) * 0.36
        #expect(flight.to.scale == .one)
        #expect(abs(flight.to.translation.z - expectedZ) < 0.01)
        let frozen = flight.transform(at: 1.1)
        _ = drive.advance(try hudScene(.offline), at: 1.1)
        #expect(drive.flights[core]?.transform(at: 20) == frozen)
        _ = drive.advance(try hudScene(.downloading(75)), at: 21)
        #expect(drive.flights[core]?.from == frozen)
        _ = drive.advance(try hudScene(.verifying), at: 22)
        let gear = drive.flights["his.update.gear"]
        #expect(gear?.timeline.repeats == true)
        let ready = try hudScene(.ready)
        _ = drive.advance(ready, at: 23)
        #expect(drive.flights["his.update.gear"]?.timeline.startTime == gear?.timeline.startTime)
        #expect(drive.advance(ready, at: 24).isEmpty)
        _ = drive.advance(try hudScene(.ready, reduced: true), at: 25)
        #expect(drive.flights.values.allSatisfy { !$0.timeline.repeats && $0.timeline.duration == 0 })
        _ = drive.advance(try hudScene(.complete, prime: true), at: 26)
        let lock = drive.flights[core]?.to
        _ = drive.advance(try hudScene(.complete), at: 27)
        #expect(drive.flights[core]?.from == lock)
        let settled = try #require(drive.flights[core]?.transform(at: 27 + HistoryDrive.returnDuration))
        #expect(settled.scale == .one)
        #expect(abs(settled.translation.z - HistoryPlacement.cartridgeStowedZ) < 0.001)
    }

    // Optional deterministic Metal capture. The clock advances without invoking the installer.
    @Test func renderExchangeSequence() throws {
        guard let path = ProcessInfo.processInfo.environment["CYDECK_HIS_MOVIE"] else { return }
        let renderer = try MetalBackgroundRenderer()
        var drive = HistoryDrive()
        var scene = try hudScene(.checking)
        let stops: [Int: UpdatePhase] = [0: .checking, 12: .available, 108: .verifying, 144: .ready,
                                         192: .installing, 216: .restarting, 234: .complete]
        for frame in 0..<276 {
            let time = Double(frame)/24
            if (18...105).contains(frame), frame % 3 == 0 {
                scene = try hudScene(.downloading((frame-18)*100/87))
            } else if (108..<144).contains(frame), frame % 9 == 0 {
                scene = try hudScene(.verifying, check: UpdateInstaller.Check.allCases[(frame-108)/9])
            } else if let phase = stops[frame] {
                scene = try hudScene(phase)
            }
            _ = drive.advance(scene, at: time)
            try autoreleasepool {
                let image = try renderer.renderOffscreen(scene: scene, animationClock: time,
                                                         spatialTransitions: Array(drive.flights.values))
                let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(String(format: "%04d.png", frame)))
            }
        }
    }
}

extension HistoryExchangeTests {
    private func panelScene(_ phase: UpdatePhase?, bytes: Int64? = nil, check: UpdateInstaller.Check? = nil,
                            reduced: Bool = false, pinned: Int = 14, tab: PanelStratum = .system) throws -> RenderScene {
        let (screen, window) = try PanelFixtures.historyRecording()
        let streams = SwiftalPanelChartStreams(screen)
        var notice = phase.map { UpdateNotice(phase: $0, release: $0 == .checking ? nil : release, signalAt: 1) }
        notice?.inspection = check
        if case .downloading(let n) = phase { notice?.receivedBytes = bytes ?? ((release.bytes*Int64(n)+99)/100) }
        if phase == .complete { notice?.transit = .arriving(origin: .zero, release: 1) }
        if phase == .offline { notice?.lastTransfer = 75 }
        var state = SwiftalPanelState(data: PanelData(screen), size: .init(width: 320, height: 760),
                                      stratum: tab, history: HistoryDisplay(window: window, pinned: pinned,
                                          activity: PanelFixtures.historyActivity(window)),
                                      softwareUpdate: notice, language: .ko)
        state.theme = Theme(options: DisplayOptions(reduceMotion: reduced))
        var bank = FanRotorBank()
        bank.update(fanCount: state.historyBoard?.fanCount ?? 0, readings: state.readings, allowMotion: !reduced, at: 0)
        state.fanRotors = bank.rotors
        return SwiftalEngine(root: SwiftalMainPanelView(state: state, streams: streams),
                             viewport: .init(width: 320, height: 760), scale: 2,
                             clearColor: RGB(hex: 0x020307).rgba).buildSceneSync()
    }

    @Test func shaftPitchAndToothPhaseSurviveStopsAndRestarts() throws {
        let wheels = HistoryGearTrain.wheels
        var drive = HistoryDrive()
        let rest = try panelScene(nil)
        #expect(rest.meshes3D.filter { $0.id.hasPrefix("his.figure.") }.count == 9)
        let difference = try #require(rest.accessibilityNodes.first { $0.identifier == "history.difference" }?.label)
        #expect(difference.contains("69%") && difference.contains("82%") && difference.contains("13"))
        #expect(!drive.advance(rest, at: 0).isEmpty)
        #expect(wheels.count >= 15)
        for i in wheels.indices {
            let wheel = wheels[i]
            for other in wheels.prefix(i) {
                let delta = wheel.center - other.center
                let d = hypot(delta.x, delta.y)
                if wheel.parent == other.id {
                    #expect(abs(d - Float(wheel.teeth + other.teeth)) < 0.001)
                } else {
                    #expect(d > Float(wheel.teeth + other.teeth) + 3.2)
                }
            }
        }
        func angle(_ wheel: HistoryGearTrain.Wheel, _ time: Double) throws -> Float {
            let flight = try #require(drive.flights[wheel.id])
            return flight.transform(at: time).rotationEuler.z + wheel.phase
        }
        for (phase, start) in [(UpdatePhase.checking, 1.0), (.downloading(75), 2), (.offline, 5.3),
                               (.downloading(88), 7), (.ready, 26.4), (.installing, 37), (.complete, 39)] {
            let scene = try panelScene(phase)
            _ = drive.advance(scene, at: start)
            #expect(drive.advance(scene, at: start+0.01).isEmpty)
            for w in wheels {
                guard let name = w.parent else { continue }
                let parent = try #require(wheels.first { $0.id == name })
                let axis = w.center - parent.center
                let t = atan2(axis.y, axis.x)
                for time in [start, start+0.18, start+0.85] {
                    let a = try (t-angle(parent,time))*Float(parent.teeth)
                    let b = try (t + .pi-angle(w,time))*Float(w.teeth)
                    let error = (a+b-Float.pi).remainder(dividingBy: 2 * .pi)
                    #expect(abs(error) < 0.001)
                }
            }
            if phase == .offline {
                #expect(drive.flights.values.allSatisfy { !$0.timeline.repeats })
            }
        }
        #expect(drive.flights["his.update.register.mount"]?.transform(at: 39.2).opacity == 0)
        _ = drive.advance(rest, at: 41)
        #expect(drive.flights["his.train.drive"]?.timeline.repeats == true)
        _ = drive.advance(try panelScene(.ready, reduced: true), at: 42)
        #expect(drive.flights.values.allSatisfy { !$0.timeline.repeats && $0.timeline.duration == 0 })
    }

    @Test func openRackStaysInPitchAcrossCountChanges() throws {
        var drive = HistoryDrive()
        let scene = try panelScene(nil,pinned:13)
        _ = drive.advance(scene,at:0)
        #expect(drive.advance(scene,at:0.1).isEmpty)
        let rack = try #require(drive.flights["his.rack.0"])
        let pinion = try #require(drive.flights["his.case.pin.0.0"])
        for t in [0.07,0.61,5.41] {
            let travel = rack.transform(at:t).translation.y
            let arc = pinion.transform(at:t).rotationEuler.z * HistoryCase.radius
            #expect(abs((arc+travel).remainder(dividingBy:HistoryCase.pitch)) < 0.001)
        }
        #expect(drive.flights["his.press.0"]?.timeline.repeats == true)
        let changed = drive.advance(try panelScene(nil),at:1)
        #expect(changed.contains { $0.id.hasPrefix("his.flap.record.") && $0.from != $0.to })
        _ = drive.advance(try panelScene(.checking),at:2)
        #expect(drive.flights["his.rack.0"] == rack)
        _ = drive.advance(try panelScene(nil,reduced:true),at:3)
        #expect(drive.flights.values.allSatisfy { !$0.timeline.repeats && $0.timeline.duration == 0 })
    }

    @Test func desktopShowsThroughTheMechanismAndOuterEdges() throws {
        let renderer = try MetalBackgroundRenderer()
        for phase: UpdatePhase? in [nil,.checking,.downloading(60),.ready,.complete] {
            var scene = try panelScene(phase)
            scene.clearColor = .clear
            let bitmap = NSBitmapImageRep(cgImage:try renderer.renderOffscreen(scene:scene,animationClock:2))
            var open = 0, samples = 0
            for y in stride(from:10,to:bitmap.pixelsHigh-10,by:25) {
                for x in [2,bitmap.pixelsWide-3] {
                    #expect(bitmap.colorAt(x:x,y:y)?.alphaComponent == 0,
                            "phase=\(String(describing: phase)) x=\(x) y=\(y)")
                }
                for x in stride(from:48,to:bitmap.pixelsWide-48,by:23) {
                    samples += 1
                    if bitmap.colorAt(x:x,y:y)?.alphaComponent == 0 { open += 1 }
                }
            }
            #expect(open > samples/4 && open < samples*9/10)
        }
    }

    @Test func pinionsAndScrewShaftRecoverTheMechanicalPhaseAfterChangingTabs() throws {
        var drive = HistoryDrive()
        _ = drive.advance(try panelScene(nil),at:0)
        _ = drive.advance(try panelScene(nil,tab:.agents),at:1.5)
        _ = drive.advance(try panelScene(nil),at:3.82)
        let input = try #require(drive.flights[HistoryPress.input.id])
        let idler = try #require(drive.flights[HistoryPress.idler.id])
        let fly = try #require(drive.flights[HistoryPress.fly.id])
        let screw = try #require(drive.flights.values.first { $0.id.hasPrefix("his.spindle.record.") })
        for t in [3.82,4.02,8.5,12.7] {
            let a = input.transform(at:t).rotationEuler.z
            let b = idler.transform(at:t).rotationEuler.z
            let c = fly.transform(at:t).rotationEuler.z
            let turn = 2*Float.pi
            #expect(abs((a*10+b*10).remainder(dividingBy:turn)) < 0.001)
            #expect(abs((b*10+c*22).remainder(dividingBy:turn)) < 0.001)
            #expect(abs((screw.transform(at:t).rotationEuler.x-a).remainder(dividingBy:turn)) < 0.001)
        }
    }

    @Test func toothClearanceAndContactThroughOnePitch() throws {
        let drivers = HistoryGearTrain.wheels + [HistoryPress.input,HistoryPress.idler,HistoryPress.fly]
        for gear in drivers {
            let r = Float(gear.teeth)
            let contour = HistoryTooth.profile(gear.teeth)
            #expect(zip(contour,contour.dropFirst()).allSatisfy { $0.x <= $1.x })
            let crest = try #require(contour.first { $0.y == r+HistoryTooth.tip })
            #expect(2 * abs(crest.x) * crest.y > 0.4)
            guard let parent = drivers.first(where:{ $0.id == gear.parent }) else { continue }
            let p = Float(parent.teeth)
            let angle = HistoryTooth.pressure
            func reach(_ n: Float) -> Float {
                let base = n*cos(angle), tip = n+HistoryTooth.tip
                return sqrt(tip*tip-base*base) - n*sin(angle)
            }
            let contact = (reach(r)+reach(p))/(2*Float.pi*cos(angle))
            #expect(contact > 1)
            #expect(reach(p) < r*sin(angle) && reach(r) < p*sin(angle))
        }
        #expect(HistoryTooth.root > HistoryTooth.tip)
    }

    @Test func panelClockworkMovie() throws {
        guard let path = ProcessInfo.processInfo.environment["CYDECK_HIS_PANEL_MOVIE"] else { return }
        let renderer = try MetalBackgroundRenderer()
        var drive = HistoryDrive()
        var scene = try panelScene(nil,pinned:13)
        let stages: [Int: UpdatePhase] = [48: .checking, 74: .available, 216: .ready,
                                          288: .installing, 315: .restarting, 336: .complete]
        for output in 0..<552 {
            let time = Double(output)/24
            let frame = output - 144
            switch output {
            case 36,168: scene = try panelScene(nil)
            case 72: scene = try panelScene(nil,tab:.processes)
            case 120: scene = try panelScene(nil,tab:.agents)
            default: break
            }
            if (81...177).contains(frame), frame % 3 == 0 {
                scene = try panelScene(.downloading((frame-81)*100/96))
            } else if (180..<216).contains(frame), frame % 9 == 0 {
                scene = try panelScene(.verifying, check: UpdateInstaller.Check.allCases[(frame-180)/9])
            } else if let phase = stages[frame] {
                scene = try panelScene(phase)
            } else if frame == 363 { scene = try panelScene(nil) }
            _ = drive.advance(scene, at: time)
            try autoreleasepool {
                let image = try renderer.renderOffscreen(scene: scene, animationClock: time,
                                                         spatialTransitions: Array(drive.flights.values))
                let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(String(format: "%04d.png", output)))
            }
        }
    }
}

extension HistoryExchangeTests {
    @Test func mechanicalByteSumAndCarry() throws {
        let exact = HistoryRegister(total: 100_000_000, received: 99_999_999)
        #expect(exact.columns.map(\.total) == [1,0,0,0,0,0,0,0,0])
        #expect(exact.columns.map(\.carry) == [false,true,true,true,true,true,true,true,true])
        for count: Int64 in [0,1,9,10,99,999,98_765_432,255_999_999,256_000_000] {
            let ledger = HistoryRegister(total: 256_000_000, received: count)
            let received = ledger.columns.compactMap(\.received).reduce(0) { 10*$0+$1 }
            let left = ledger.columns.compactMap(\.left).reduce(0) { 10*$0+$1 }
            let total = ledger.columns.compactMap(\.total).reduce(0) { 10*$0+$1 }
            #expect(received == Int(count) && left == 256_000_000-Int(count) && total == 256_000_000)
        }
        let unknown = HistoryRegister(UpdateNotice(phase: .downloading(37), release: release))
        #expect(unknown.columns.allSatisfy { $0.received == nil && $0.left == nil && $0.total != nil })
        #expect(HistoryRegister(total: 100, received: 101).received == nil)
        let scene = try panelScene(.downloading(30))
        #expect(scene.meshes3D.filter { $0.id.hasPrefix("his.figure.") }.count == 27)
        let status = try #require(scene.accessibilityNodes.first { $0.identifier == "update.bytes" })
        let label = try #require(status.label)
        #expect(label.contains("6934201 B") && label.contains("16179800 B") && label.contains("23114001 B"))
    }

    @Test func decimalCarryTakesOneStepAndKeepsTheLegacyChoice() throws {
        #expect(PanelAppearance(rawValue: "his")?.title == "Deus Ex")
        let early = try panelScene(.downloading(0), bytes: 999)
        let late = try panelScene(.downloading(0), bytes: 1000)
        var drive = HistoryDrive()
        _ = drive.advance(early, at: 0)
        _ = drive.advance(late, at: 1)
        for gear in drive.flights.values where gear.id.hasPrefix("his.figure.") {
            #expect(abs(gear.from.rotationEuler.y-gear.to.rotationEuler.y) <= Float.pi+0.001)
        }
        let units = try #require(drive.flights["his.figure.0.8"])
        let hundreds = try #require(drive.flights["his.figure.0.6"])
        #expect(abs(units.to.rotationEuler.y - units.from.rotationEuler.y + Float.pi/5) < 0.0001)
        #expect(units.timeline.startTime < hundreds.timeline.startTime)
        #expect(drive.advance(late, at: 1.1).isEmpty)
    }
}

extension HistoryExchangeTests {
    @Test func independentHingesAndShutterFollowTheMeasuredStroke() throws {
        let pinions = (0..<4).map(HistoryGearTrain.branch)
        #expect(Set(pinions.map(\.teeth)).count == 4)
        let widths = zip(HistoryShutter.seams,HistoryShutter.seams.dropFirst()).map { $1-$0 }
        #expect(Set(widths).count == 7)
        #expect(abs(widths.reduce(0,+) - 2*Float.pi) < 0.0001)
        for compact in [false,true] {
            var drive = HistoryDrive()
            func run(_ phase: UpdatePhase, at time: Double) throws {
                let scene = try compact ? hudScene(phase) : panelScene(phase)
                _ = drive.advance(scene, at: time)
            }
            try run(.downloading(0), at: 0)
            let start = drive.flights
            try run(.downloading(9), at: 1)
            let shaft = "his.update.link.0.axle.mount"
            let fork = "his.update.link.1.axle.mount"
            #expect(drive.flights[shaft]?.to != start[shaft]?.to)
            #expect(drive.flights[fork]?.to == start[fork]?.to)
            try run(.downloading(50), at: 2)
            for i in 0..<7 {
                let leaf = try #require(drive.flights["his.update.leaf.\(i).mount"])
                #expect(abs(leaf.to.rotationEuler.y) < 0.001)
            }
            try run(.downloading(60), at: 3)
            let left = try #require(drive.flights["his.update.leaf.0.mount"])
            let last = try #require(drive.flights["his.update.leaf.6.mount"])
            #expect(left.to.rotationEuler.y < -0.4)
            #expect(last.to.rotationEuler.y == 0)
            let live = drive.flights
            try run(.offline, at: 3.1)
            for (id, flight) in live where id.hasPrefix("his.update.") {
                #expect(drive.flights[id]?.transform(at: 18) == flight.transform(at: 3.1))
            }
            try run(.downloading(90), at: 19)
            #expect(drive.flights[left.id]?.from == left.transform(at: 3.1))
        }
    }

    @Test func eachPawlWaitsForItsCheckAndFoldsBeforeTheCarriage() throws {
        var drive = HistoryDrive()
        for (n, check) in UpdateInstaller.Check.allCases.enumerated() {
            let scene = try panelScene(.verifying,check: check)
            _ = drive.advance(scene, at: Double(n))
            let pawls = drive.flights.values.filter { $0.id.hasSuffix(".pawl.mount") }
            #expect(pawls.count == 4)
            #expect(pawls.filter { $0.to.rotationEuler.y == 0 }.count == n)
            #expect(!scene.accessibilityNodes.contains { $0.focusID == "update.install" })
        }
        _ = drive.advance(try panelScene(.ready), at: 4)
        let seated = drive.flights.values.filter { $0.id.hasSuffix(".pawl.mount") && $0.to.rotationEuler.y == 0 }
        #expect(seated.count == 4)
        _ = drive.advance(try panelScene(.installing), at: 5)
        let wrists = drive.flights.values.filter { $0.id.hasSuffix(".wrist.mount") }
        #expect(Set(wrists.map { $0.timeline.startTime }).count == 4)
        _ = drive.advance(try panelScene(.complete), at: 7)
        let board = try #require(drive.flights["his.update.carriage.board.mount"])
        for flight in drive.flights.values {
            if flight.id.hasSuffix(".pawl.mount") {
                #expect(flight.timeline.startTime < board.timeline.startTime)
            }
            if flight.timeline.repeats {
                #expect(flight.id.hasPrefix("his.train.") || flight.id.hasPrefix("his.case.pin.") || flight.id.hasPrefix("his.case.aux.")
                        || flight.id.hasPrefix("his.case.yoke.") || flight.id.hasPrefix("his.rack.")
                        || flight.id.hasPrefix("his.spindle.update.") || flight.id.hasPrefix("his.coupler.")
                        || flight.id.hasPrefix("his.aux."))
            } else {
                #expect(flight.transform(at: 7 + HistoryDrive.returnDuration) == flight.to)
            }
        }
    }

    @Test func randomizedSeedsMaintainKinematicsClearanceAndVariety() throws {
        var wheelSignatureSet: Set<String> = []
        var styleFamilyCounts: Set<Int> = []
        var paletteCounts: Set<HistoryMetalPalette> = []
        var auxKindsSeen: Set<String> = []

        for seed: UInt64 in 1...60 {
            let plan = HistoryWorksPlan(seed: seed &* 0x9E3779B97F4A7C15 ^ 0xA24BAED4963EE407)
            let wheels = plan.wheels
            #expect(wheels.count >= 15 && wheels.count <= 22)

            // 1. Exact pitch-circle tangency, non-overlapping clearance, and safe board bounds.
            for i in wheels.indices {
                let w = wheels[i]
                let outer = Float(w.teeth) + HistoryTooth.tip
                #expect(abs(w.center.x) + outer <= HistoryWorksPlan.maxExtentX + 0.01)
                #expect(abs(w.center.y) + outer <= HistoryWorksPlan.maxExtentY + 0.01)
                styleFamilyCounts.insert(w.style.familyTag)
                if let p = w.palette { paletteCounts.insert(p) }
                for other in wheels.prefix(i) {
                    let d = hypot(w.center.x - other.center.x, w.center.y - other.center.y)
                    if w.parent == other.id {
                        #expect(abs(d - Float(w.teeth + other.teeth)) < 0.001)
                    } else {
                        #expect(d > Float(w.teeth + other.teeth) + 3.2)
                    }
                }
            }

            // 2. Four distinct primary branch pinion tooth counts.
            let branchPinions = plan.branchIndices.map { wheels[$0] }
            #expect(branchPinions.count == 4)
            #expect(Set(branchPinions.map(\.teeth)).count == 4)

            // 3. Seven strictly distinct shutter leaf widths summing to 2π.
            let widths = zip(plan.shutterSeams, plan.shutterSeams.dropFirst()).map { $1 - $0 }
            #expect(Set(widths).count == 7)
            #expect(abs(widths.reduce(0, +) - 2 * Float.pi) < 0.0001)

            // 4. Every plan includes diverse wheel styles and multiple non-gear auxiliary mechanisms.
            #expect(Set(wheels.map(\.style.familyTag)).count >= 4)
            #expect(plan.auxiliaries.count >= 4)
            for aux in plan.auxiliaries {
                switch aux.kind {
                case .piston: auxKindsSeen.insert("piston")
                case .planetary: auxKindsSeen.insert("planetary")
                case .balanceRing: auxKindsSeen.insert("balance")
                case .worm: auxKindsSeen.insert("worm")
                }
            }

            // 5. Rack spine varies pinion teeth, styles, and attachments while keeping locked stations at 10T.
            let stations = plan.rackStations(ys: [67, 101, 140, 232, 324, HistoryPress.level, 403, 445, 500, 560, 620, 680],
                                             exchange: false, auxiliary: false, width: 320)
            #expect(stations[0].teeth == HistoryCase.toothCount)
            #expect(stations[5].teeth == HistoryCase.toothCount)
            #expect(Set(stations.map(\.teeth)).count >= 3)
            #expect(Set(stations.map(\.style.familyTag)).count >= 3)

            let sig = wheels.map { "\($0.teeth):\(Int($0.center.x.rounded())):\($0.style.familyTag)" }.joined(separator: "|")
            wheelSignatureSet.insert(sig)
        }

        // Cross-seed stochasticity & full mechanical vocabulary coverage.
        #expect(wheelSignatureSet.count == 60)
        #expect(styleFamilyCounts.count == 7)
        #expect(paletteCounts.count == HistoryMetalPalette.allCases.count)
        #expect(auxKindsSeen == ["piston", "planetary", "balance", "worm"])
    }

    @Test(arguments: [CGFloat(320), 380])
    func transformerEndpointsStaggeredBeatsAndOverdriveMesh(width: CGFloat) throws {
        let (screen, window) = try PanelFixtures.historyRecording()
        let streams = SwiftalPanelChartStreams(screen)
        let panelSize = CGSize(width: width, height: 760)
        let viewport = Size2D(width: Float(width), height: 760)
        let state = SwiftalPanelState(
            data: PanelData(screen), size: panelSize, stratum: .system,
            history: HistoryDisplay(window: window, pinned: 14, activity: PanelFixtures.historyActivity(window)),
            language: width == 320 ? .ko : .en
        )
        let hudPres = OverlayPresentation(screen: screen, agentActiveRecently: false, options: .init(), panelWidth: width)
        let hudState = SwiftalOverlayState(presentation: hudPres, theme: Theme(), language: state.language)
        let hudRect = Rect2D(x: viewport.width - Float(S.panelInset) - state.historyWidth,
                             y: viewport.height - HistorySheet.stageHeight - 16,
                             width: state.historyWidth, height: HistorySheet.stageHeight)
        let panelView = SwiftalMainPanelView(state: state, streams: streams)
        let targets = MorphTargets.extract(from: nil, panelSize: panelSize)

        // 1. Exact endpoint identity (t == 0 matches HUD, t == 1 matches Main Panel) & approved v2 default (`S2`, `2.20s / 2.00s`).
        #expect(HistoryTransformerVariant().shellStyle == .hingedFlap)
        let variantS1 = HistoryTransformerVariant(shellStyle: .splitShutter)
        let variantS2 = HistoryTransformerVariant(shellStyle: .hingedFlap)
        #expect(variantS1.expandDuration == 2.20 && variantS1.collapseDuration == 2.00)
        #expect(variantS2.expandDuration == 2.20 && variantS2.collapseDuration == 2.00)

        let pose0 = HistoryTransformerPose(progress: 0, panelSize: viewport, hudRect: hudRect,
                                           historyWidth: state.historyWidth, hasAnatomy: true,
                                           isCollapsing: true, variant: variantS1)
        let pose1 = HistoryTransformerPose(progress: 1, panelSize: viewport, hudRect: hudRect,
                                           historyWidth: state.historyWidth, hasAnatomy: true,
                                           isCollapsing: false, variant: variantS1)
        #expect(pose0.pawlOpen == 0 && pose1.pawlOpen == 0)
        #expect(pose1.drumTumble == 0)
        #expect(pose0.boardFrame == hudRect)
        #expect(abs(pose0.gearTrainScale - 0.81) < 0.001)
        #expect(!pose0.outerCassettesMounted && pose1.outerCassettesMounted)
        #expect(pose1.boardFrame == pose1.boardDestination)
        #expect(abs(pose1.gearTrainScale - 1.0) < 0.001)
        #expect(pose1.carriageTransform.translation == .zero && pose1.carriageTransform.rotationEuler == .zero)
        #expect(pose1.titleWingTransform.rotationEuler == .zero && pose1.titleWingTransform.opacity == 1)
        #expect(pose1.stripWingTransform.rotationEuler == .zero && pose1.stripWingTransform.opacity == 1)
        #expect(pose1.pressWingTransform.rotationEuler == .zero && pose1.pressWingTransform.opacity == 1)
        #expect(pose1.spanWingTransform.rotationEuler == .zero && pose1.spanWingTransform.opacity == 1)
        #expect(pose1.engineWingTransform.rotationEuler == .zero && pose1.engineWingTransform.opacity == 1)
        #expect(pose1.footerWingTransform.rotationEuler == .zero && pose1.footerWingTransform.opacity == 1)
        let sampleRect = Rect2D(x: 40, y: 60, width: 60, height: 50)
        for part in [HistoryPart.socket, .chip(.cpu), .chip(.gpu), .chip(.memory), .chip(.disk),
                     .chip(.network), .chip(.battery), .fan(0), .cluster(0), .pin(3)] {
            #expect(pose0.partTransform(part, sampleRect) == .identity)
            #expect(pose1.partTransform(part, sampleRect) == .identity)
        }

        // 2. Banned v1 anti-pattern enforcement: NEVER shrink (`scale == .one`) and NEVER fade mid-air
        //    (`opacity == 1`) across Stages 1–3 for BOTH S1 (`splitShutter`) and S2 (`hingedFlap`).
        for variant in [variantS1, variantS2] {
            for c in [Float(0.00), 0.14, 0.22, 0.36, 0.52, 0.66, 0.78] {
                let p = HistoryTransformerPose(progress: 1 - c, panelSize: viewport, hudRect: hudRect,
                                               historyWidth: state.historyWidth, hasAnatomy: true,
                                               isCollapsing: true, variant: variant)
                let transforms: [Transform3D] = [
                    p.modeKeyTransform(index: 0), p.modeKeyTransform(index: 1), p.modeKeyTransform(index: 2),
                    p.titleWingTransform, p.settingsDialTransform, p.stripWingTransform, p.stampWingTransform,
                    p.pressWingTransform, p.memoryPlateTransform,
                    p.spanKeyTransform(index: 0), p.spanKeyTransform(index: 1), p.spanKeyTransform(index: 2),
                    p.recordRowTransform(rowIndex: 0, engineTop: p.engineTop, readingHeight: p.readingH).transform,
                    p.recordRowTransform(rowIndex: 3, engineTop: p.engineTop, readingHeight: p.readingH).transform,
                    p.recordRowTransform(rowIndex: 6, engineTop: p.engineTop, readingHeight: p.readingH).transform,
                    p.differenceCageTransform(engineTop: p.engineTop, readingHeight: p.readingH),
                    p.footerKeyTransform(index: 0), p.footerKeyTransform(index: 1),
                ]
                for xf in transforms {
                    #expect(xf.scale == .one)
                    #expect(xf.opacity == 1)
                }
            }
        }

        // 3. Stage 1 Outer-Shell-First & S1 vs S2 mechanical distinction (`c = 0.20`).
        let s1Stage1 = HistoryTransformerPose(progress: 0.80, panelSize: viewport, hudRect: hudRect,
                                              historyWidth: state.historyWidth, hasAnatomy: true,
                                              isCollapsing: true, variant: variantS1)
        let s2Stage1 = HistoryTransformerPose(progress: 0.80, panelSize: viewport, hudRect: hudRect,
                                              historyWidth: state.historyWidth, hasAnatomy: true,
                                              isCollapsing: true, variant: variantS2)
        #expect(s1Stage1.shellOpen > 0.85 && s2Stage1.shellOpen > 0.85)
        #expect(s1Stage1.partTransform(.chip(.cpu), sampleRect).translation.z > 30)
        // No vertical stacking yet while outer skin is opening in Stage 1!
        #expect(s1Stage1.footerKeyTransform(index: 0).translation.y == 0)
        #expect(s1Stage1.recordRowTransform(rowIndex: 6, engineTop: s1Stage1.engineTop, readingHeight: s1Stage1.readingH).transform.translation.y == 0)
        #expect(s1Stage1.titleWingTransform.translation.y == 0)
        // S1 uses low-profile louver + pocket slide; S2 uses full ~86° hinged hatch flip (`rotX > 1.2`, `dx == 0`).
        let s1Row2 = s1Stage1.recordRowTransform(rowIndex: 2, engineTop: s1Stage1.engineTop, readingHeight: s1Stage1.readingH).transform
        let s2Row2 = s2Stage1.recordRowTransform(rowIndex: 2, engineTop: s2Stage1.engineTop, readingHeight: s2Stage1.readingH).transform
        #expect(abs(s1Row2.rotationEuler.x) < 0.75 && abs(s1Row2.translation.x) > 3.0)
        #expect(abs(s2Row2.rotationEuler.x) > 1.2 && s2Row2.translation.x == 0)

        // 4. Stage 2 Outside-In Layer-by-Layer Telescoping Stacking (`c = 0.36` & `c = 0.56`) + zero-slip gears.
        let stage2Early = HistoryTransformerPose(progress: 0.64, panelSize: viewport, hudRect: hudRect,
                                                 historyWidth: state.historyWidth, hasAnatomy: true,
                                                 isCollapsing: true, variant: variantS1)
        let row6Early = stage2Early.recordRowTransform(rowIndex: 6, engineTop: stage2Early.engineTop, readingHeight: stage2Early.readingH).transform
        let row0Early = stage2Early.recordRowTransform(rowIndex: 0, engineTop: stage2Early.engineTop, readingHeight: stage2Early.readingH).transform
        // Outermost bottom rows (`footer`, `row 6`) have already moved upward while inner `row 0` is still anchored!
        #expect(stage2Early.footerKeyTransform(index: 0).translation.y < -40)
        #expect(row6Early.translation.y < -5)
        #expect(row0Early.translation.y == 0)

        let stage2Late = HistoryTransformerPose(progress: 0.44, panelSize: viewport, hudRect: hudRect,
                                                historyWidth: state.historyWidth, hasAnatomy: true,
                                                isCollapsing: true, variant: variantS1)
        let row6Late = stage2Late.recordRowTransform(rowIndex: 6, engineTop: stage2Late.engineTop, readingHeight: stage2Late.readingH).transform
        let row4Late = stage2Late.recordRowTransform(rowIndex: 4, engineTop: stage2Late.engineTop, readingHeight: stage2Late.readingH).transform
        let row2Late = stage2Late.recordRowTransform(rowIndex: 2, engineTop: stage2Late.engineTop, readingHeight: stage2Late.readingH).transform
        // Strict stepped `-Z` drawer stacking order (outermost rows tuck deepest behind rows above).
        #expect(row6Late.translation.z < row4Late.translation.z && row4Late.translation.z < row2Late.translation.z)
        // Zero-slip involute gear ratio check across the randomized train.
        let byID = Dictionary(uniqueKeysWithValues: stage2Late.works.wheels.map { ($0.id, $0) })
        for wheel in stage2Late.works.wheels {
            guard let pid = wheel.parent, let parent = byID[pid] else { continue }
            let dParent = parent.direction * stage2Late.torqueTeeth * 2 * .pi / Float(parent.teeth)
            let dChild = wheel.direction * stage2Late.torqueTeeth * 2 * .pi / Float(wheel.teeth)
            #expect(abs(dParent * Float(parent.teeth) + dChild * Float(wheel.teeth)) < 0.0001)
        }

        // 5. Unified perspective Metal rendering + revealed internal skeleton + transparent outer 2px edges.
        let renderer = try MetalBackgroundRenderer()
        let shotDir = ProcessInfo.processInfo.environment["CYDECK_TRANSFORM_SHOTS"]
        for variant in [variantS1, variantS2] {
            for (idx, c) in [Float(0.0), 0.20, 0.38, 0.56, 0.74, 1.0].enumerated() {
                let t = 1 - c
                let layer = SwiftalDeckLayer(expansion: t, hud: hudState, hudRectInPanel: hudRect,
                                             corner: .bottomRight, targets: targets,
                                             isCollapsing: true, transformVariant: variant)
                let deck = SwiftalDeckView(layer: layer, panel: panelView)
                let scene = SwiftalEngine(root: deck, viewport: viewport, scale: 2, clearColor: .clear).buildSceneSync()
                #expect(scene.viewports3D.map(\.id) == ["his.transform.stage"])
                #expect(!scene.viewports3D[0].camera.orthographic)
                #expect(Set(scene.meshes3D.map(\.id)).count == scene.meshes3D.count)
                if c == 0.20 {
                    #expect(scene.meshes3D.contains { $0.id == "his.xf.skeleton.mesh" })
                }
                let image = try renderer.renderOffscreen(scene: scene, animationClock: Double(t))
                let bitmap = NSBitmapImageRep(cgImage: image)
                for y in stride(from: 10, to: bitmap.pixelsHigh - 10, by: 30) {
                    for x in [2, bitmap.pixelsWide - 3] {
                        #expect(bitmap.colorAt(x: x, y: y)?.alphaComponent == 0,
                                "v=\(variant.shellStyle.rawValue) c=\(c) x=\(x) y=\(y)")
                    }
                }
                if let shotDir, width == 320, variant == variantS1 {
                    let png = try #require(bitmap.representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: shotDir).appendingPathComponent("xf-\(idx).png"))
                }
            }
        }

        // 6. Non-SYS strata (`.processes`, `.agents`) also transform cleanly without nested viewports.
        for tab in [PanelStratum.processes, .agents] {
            var alt = state
            alt.stratum = tab
            let layer = SwiftalDeckLayer(expansion: 0.45, hud: hudState, hudRectInPanel: hudRect,
                                         corner: .bottomRight, targets: targets,
                                         isCollapsing: false, transformVariant: variantS1)
            let deck = SwiftalDeckView(layer: layer, panel: SwiftalMainPanelView(state: alt, streams: streams))
            let scene = SwiftalEngine(root: deck, viewport: viewport, scale: 2, clearColor: .clear).buildSceneSync()
            #expect(scene.viewports3D.map(\.id) == ["his.transform.stage"])
            #expect(Set(scene.meshes3D.map(\.id)).count == scene.meshes3D.count)
        }
    }

    /// Deterministic Metal capture of the v2 4-stage outside-in Transformer (`S1 splitShutter` / `S2 hingedFlap`):
    /// Main Panel rest → real-time Collapse (`2.00s`) → HUD rest → real-time Expand (`2.20s`) → Main rest
    /// → `0.40×` slow-motion Collapse (`5.0s`) → HUD rest → `0.40×` slow-motion Expand (`5.5s`) → Main rest.
    @Test func renderTransformerMovie() throws {
        guard let path = ProcessInfo.processInfo.environment["CYDECK_HIS_TRANSFORM_MOVIE"] else { return }
        let variant = HistoryTransformerVariant.active
        let (screen, window) = try PanelFixtures.historyRecording()
        let streams = SwiftalPanelChartStreams(screen)
        let panelSize = CGSize(width: 320, height: 760)
        let viewport = Size2D(width: 320, height: 760)
        let state = SwiftalPanelState(
            data: PanelData(screen), size: panelSize, stratum: .system,
            history: HistoryDisplay(window: window, pinned: 14, activity: PanelFixtures.historyActivity(window)),
            language: .ko
        )
        var bank = FanRotorBank()
        bank.update(fanCount: state.historyBoard?.fanCount ?? 0, readings: state.readings, allowMotion: true, at: 0)
        var liveState = state
        liveState.fanRotors = bank.rotors
        let hudPres = OverlayPresentation(screen: screen, agentActiveRecently: false, options: .init(), panelWidth: 320)
        let hudState = SwiftalOverlayState(presentation: hudPres, theme: Theme(), fanRotors: bank.rotors, language: .ko)
        let hudRect = Rect2D(x: viewport.width - Float(S.panelInset) - liveState.historyWidth,
                             y: viewport.height - HistorySheet.stageHeight - 16,
                             width: liveState.historyWidth, height: HistorySheet.stageHeight)
        let panelView = SwiftalMainPanelView(state: liveState, streams: streams)
        let targets = MorphTargets.extract(from: nil, panelSize: panelSize)
        let bg = RGB(hex: 0x020307).rgba
        let renderer = try MetalBackgroundRenderer()
        var drive = HistoryDrive()

        let fps = 24.0
        let rtCollapse = max(2, Int((variant.collapseDuration * fps).rounded())) // 48 frames (2.00s)
        let rtExpand = max(2, Int((variant.expandDuration * fps).rounded()))     // 53 frames (2.20s)
        let slowCollapse = max(2, Int(((variant.collapseDuration / 0.40) * fps).rounded())) // 120 frames (5.00s)
        let slowExpand = max(2, Int(((variant.expandDuration / 0.40) * fps).rounded()))     // 132 frames (5.50s)

        // Lead with Main → HUD stowing sequence (the user's primary review focus), followed by Expand,
        // then 0.40× slow-motion Collapse & Expand for close mechanical inspection (~18.9s @ 24fps).
        enum FrameKind { case hud, panel, flight(progress: Float, collapsing: Bool) }
        var schedule: [FrameKind] = []
        schedule.append(contentsOf: repeatElement(.panel, count: 24))
        for i in 0..<rtCollapse { schedule.append(.flight(progress: 1 - Float(i) / Float(rtCollapse - 1), collapsing: true)) }
        schedule.append(contentsOf: repeatElement(.hud, count: 24))
        for i in 0..<rtExpand { schedule.append(.flight(progress: Float(i) / Float(rtExpand - 1), collapsing: false)) }
        schedule.append(contentsOf: repeatElement(.panel, count: 24))
        for i in 0..<slowCollapse { schedule.append(.flight(progress: 1 - Float(i) / Float(slowCollapse - 1), collapsing: true)) }
        schedule.append(contentsOf: repeatElement(.hud, count: 18))
        for i in 0..<slowExpand { schedule.append(.flight(progress: Float(i) / Float(slowExpand - 1), collapsing: false)) }
        schedule.append(contentsOf: repeatElement(.panel, count: 24))

        let settledPanelScene = SwiftalEngine(root: panelView, viewport: viewport, scale: 2, clearColor: bg).buildSceneSync()
        let settledHUDView = ZStack(alignment: .topLeading) {
            SwiftalOverlayHUDView(state: hudState)
                .padding(EdgeInsets(top: hudRect.y, leading: hudRect.x))
        }.frame(width: viewport.width, height: viewport.height)
        let settledHUDScene = SwiftalEngine(root: settledHUDView, viewport: viewport, scale: 2, clearColor: bg).buildSceneSync()

        for (frame, kind) in schedule.enumerated() {
            let time = Double(frame) / fps
            let scene: RenderScene
            let inFlight: Bool
            switch kind {
            case .flight(let t, let collapsing):
                let layer = SwiftalDeckLayer(expansion: t, hud: hudState, hudRectInPanel: hudRect,
                                             corner: .bottomRight, targets: targets,
                                             isCollapsing: collapsing, transformVariant: variant)
                let deck = SwiftalDeckView(layer: layer, panel: panelView)
                scene = SwiftalEngine(root: deck, viewport: viewport, scale: 2, clearColor: bg).buildSceneSync()
                inFlight = true
            case .panel:
                scene = settledPanelScene
                inFlight = false
            case .hud:
                scene = settledHUDScene
                inFlight = false
            }
            _ = drive.advance(scene, at: time)
            try autoreleasepool {
                let transitions = inFlight ? [] : Array(drive.flights.values)
                let image = try renderer.renderOffscreen(scene: scene, animationClock: time,
                                                         spatialTransitions: transitions)
                let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(String(format: "%04d.png", frame)))
            }
        }

        // 8-keyframe collapse storyboard dump for side-by-side S1 vs S2 visual inspection.
        if let compareDir = ProcessInfo.processInfo.environment["CYDECK_HIS_COMPARE_FRAMES"] {
            let collapseSamples: [Float] = [0.00, 0.14, 0.24, 0.36, 0.50, 0.64, 0.76, 1.00]
            for (idx, c) in collapseSamples.enumerated() {
                let progress = 1 - c
                let layer = SwiftalDeckLayer(expansion: progress, hud: hudState, hudRectInPanel: hudRect,
                                             corner: .bottomRight, targets: targets,
                                             isCollapsing: true, transformVariant: variant)
                let deck = SwiftalDeckView(layer: layer, panel: panelView)
                let scene = SwiftalEngine(root: deck, viewport: viewport, scale: 2, clearColor: bg).buildSceneSync()
                let image = try renderer.renderOffscreen(scene: scene, animationClock: Double(c))
                let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                let name = "\(variant.shellStyle.rawValue)-c\(idx).png"
                try png.write(to: URL(fileURLWithPath: compareDir).appendingPathComponent(name))
            }
        }
    }
}
