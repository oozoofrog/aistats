import AppKit
import Swiftal
import Testing
@testable import CydeckMenu

@MainActor
struct UpdateSignalTests {
    private let start = 250.0

    @Test func aTransferPauseCannotSpendTheTimeForUnseenStages() {
        let start = 1_000.0
        var timeline = UpdateMotion(origin: start, limit: UpdateMotion.limit(for: .checking))
        func position(_ time: Double) -> Double {
            min(timeline.limit, (time - timeline.origin) / UpdateEcho.assemblyDuration)
        }
        #expect(position(start + 160) == 0.0625)
        timeline.advance(to: .downloading(49), at: start + 160)
        #expect(position(start + 160) == 0.0625)
        let before = position(start + 180)
        #expect(before < 0.44)
        timeline.advance(to: .downloading(84), at: start + 180)
        #expect(abs(position(start + 180) - before) < 0.0001)
        timeline.advance(to: .offline, at: start + 181)
        let held = position(start + 181)
        #expect(held > 0.46 && held < 0.8)
        #expect(position(start + 300) == held)
        timeline.advance(to: .downloading(0), at: start + 300)
        #expect(position(start + 301) == held)
        timeline.advance(to: .verifying, at: start + 330)
        #expect(abs(position(start + 330) - held) < 0.0001)
        #expect(position(start + 500) == 0.8)
        timeline.advance(to: .ready, at: start + 500)
        #expect(position(start + 501.59) < 1)
        #expect(position(start + 501.61) == 1)
    }

    @Test func panelAndHUDGatherBeforeVerification() throws {
        let renderer = try MetalBackgroundRenderer()
        let screen = try PanelFixtures.screen()
        let streams = SwiftalPanelChartStreams(screen)
        let offer = UpdateRelease(version: "9.0.0", bytes: 14_000_000, digest: "test")
        func check(_ label: String, make: (UpdateNotice) -> SwiftalEngine) throws {
            let hint = UpdateNotice(phase: .checking, release: nil, signalAt: start)
            let download = UpdateNotice(phase: .downloading(53), release: offer, signalAt: start)
            let waiting = UpdateNotice(phase: .verifying, release: offer, signalAt: start)
            let forming = UpdateNotice(phase: .ready, release: offer, verifiedAt: start + 10,
                                       signalAt: start, assembling: true)
            var ready = forming
            ready.assembling = false
            let checking = make(hint).buildSceneSync()
            let busy = make(download).buildSceneSync()
            let sealed = make(waiting).buildSceneSync()
            let launching = make(forming).buildSceneSync()
            let final = make(ready).buildSceneSync()
            for scene in [checking, busy, sealed, launching] {
                #expect(scene.hitRegions.isEmpty)
                #expect(!scene.accessibilityNodes.contains { $0.identifier == "update.install" })
            }
            let early = make(UpdateNotice(phase: .downloading(49), release: offer, signalAt: start)).buildSceneSync()
            let half = make(UpdateNotice(phase: .downloading(50), release: offer, signalAt: start)).buildSceneSync()
            let before = try #require(early.particleAttraction?.timing.absorptionLimit)
            let contact = try #require(half.particleAttraction?.timing.absorptionLimit)
            #expect(before < contact)
            #expect(contact < (busy.particleAttraction?.timing.absorptionLimit ?? 0))
            #expect(half.hitRegions.isEmpty)
            for scene in [checking, busy, sealed] {
                let flow = try #require(scene.particleAttraction)
                let transition = try #require(flow.prismTransition)
                #expect(transition.depthCrossing != nil && !transition.contactWake)
                #expect(flow.pulseStart == start)
                #expect(scene.meshes3D.contains { $0.id == UpdateRelief.meshID })
                #expect(!scene.spatialLayers.contains { $0.id == "update.cube" })
            }
            #expect(busy.textRuns.contains { $0.text.contains("53%") })
            #expect(sealed.particleAttraction?.isAnimating(at: start + 10) == true)
            #expect(launching.particleAttraction?.pulseStart == forming.assemblyStart)
            #expect(final.accessibilityNodes.contains { $0.identifier == "update.install" })

            func shot(_ scene: RenderScene, _ t: Double, _ name: String) throws -> Data {
                let frame = try renderer.renderOffscreen(scene: scene, streams: [streams.cpu, streams.gpu],
                                                         animationClock: start + t)
                if let path = ProcessInfo.processInfo.environment["CYDECK_SIGNAL_SHOTS"] {
                    let png = try #require(NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(label)-\(name).png"))
                }
                return try #require(frame.dataProvider?.data) as Data
            }
            func coverage(_ data: Data) -> Int {
                stride(from: 3, to: data.count, by: 4).reduce(0) { $0 + Int(data[$1]) }
            }
            let first = try shot(checking, 0, "0")
            let incoming = try shot(checking, 1, "1")
            let mid = try shot(busy, 2.5, "2")
            let atContact = try shot(busy, 5, "3")
            let recoil = make(UpdateNotice(phase: .downloading(79), release: offer, signalAt: start)).buildSceneSync()
            let late = try shot(recoil, 5.35, "recoil")
            let held = try shot(sealed, 9, "4")
            let breathing = try shot(sealed, 9.5, "pulse")
            #expect(held != breathing)
            let resumed = try shot(launching, 10, "5")
            _ = try shot(launching, 10.75, "6")
            let settled = try shot(final, 12, "7")
            // The first effect bends existing pixels, including their alpha.
            #expect(incoming != first && coverage(incoming) > coverage(first) * 9 / 10)
            #expect(coverage(mid) < coverage(first))
            // At first contact the two red pads add pixels, especially on a
            // short HUD. Measure vacancy only after the raster has recoiled.
            #expect(atContact != mid)
            #expect(coverage(late) < coverage(atContact) && coverage(late) < coverage(mid))
            #expect(coverage(held) > 0 && coverage(resumed) > 0)
            #expect(coverage(settled) > coverage(resumed))

            let focus = try #require(final.particleAttraction?.center)
            let click = start + 12
            let release = start + 14.6
            var accepted = ready
            accepted.phase = .installing
            accepted.transit = .departing(commit: click, release: nil)
            var departing = accepted
            departing.phase = .restarting
            departing.transit = .departing(commit: click, release: release)
            let installing = make(accepted).buildSceneSync()
            let returning = make(departing).buildSceneSync()
            let receiving = make(UpdateNotice(phase: .complete, release: offer,
                                             transit: .arriving(origin: focus, release: release))).buildSceneSync()
            for scene in [installing, returning, receiving] {
                #expect(scene.hitRegions.isEmpty)
                #expect(scene.particleAttraction?.center == focus)
                #expect(!scene.accessibilityNodes.contains { $0.identifier == "update.install" })
            }
            let taken = try shot(installing, 12.52, "taken")
            let receding = try shot(returning, 13.95, "return")
            let withdrawn = try shot(returning, 14.61, "gone")
            #expect(coverage(taken) > coverage(receding) && coverage(receding) > coverage(withdrawn))
            #expect(coverage(withdrawn) == 0)
            let pen = try shot(receiving, 14.7, "pen")
            let opening = try shot(receiving, 16.4, "opening")
            let restored = try shot(receiving, 17.81, "restored")
            #expect(coverage(pen) < coverage(opening) && coverage(opening) < coverage(restored))
            var normal = receiving
            normal.particleAttraction = nil
            #expect(try restored == shot(normal, 17.81, "live"))

            let light = try #require(receiving.particleAttraction?.prismTransition?.rayField)
            #expect(light.tilePixels == 4)
            #expect(light == UpdateEcho.writingLight(in: receiving.viewport))
            let effect: CRTScreenEffect = label.hasPrefix("panel")
                ? .panel(options: .init(), launching: false, overdrive: false)
                : .overlay(options: .init(), launching: false, overdrive: false)
            // Compare simultaneous live frames, including moving rotors and
            // curved panel edges. Even a dim wash outside the core must fail.
            func differences(at t: Double) throws -> SIMD2<Int> {
                func raster(_ scene: RenderScene) throws -> CGImage {
                    try renderer.renderOffscreen(scene: scene, streams: [streams.cpu, streams.gpu],
                                                 screenEffect: effect, animationClock: release+t)
                }
                let target = try raster(normal), actual = try raster(receiving)
                let a = try #require(actual.dataProvider?.data)
                let b = try #require(target.dataProvider?.data)
                let x0 = Int(focus.x * receiving.scale), y0 = Int(focus.y * receiving.scale)
                return withExtendedLifetime((a,b)) {
                    let lhs = CFDataGetBytePtr(a)!, rhs = CFDataGetBytePtr(b)!
                    var delta = SIMD2<Int>.zero
                    for y in 0..<actual.height {
                        let row = lhs + y * actual.bytesPerRow
                        let other = rhs + y * target.bytesPerRow
                        if memcmp(row, other, actual.width * 4) == 0 { continue }
                        for x in 0..<actual.width where memcmp(row+4*x, other+4*x, 4) != 0 {
                            delta.x = max(delta.x, abs(x-x0))
                            delta.y = max(delta.y, abs(y-y0))
                        }
                    }
                    return delta
                }
            }
            let line = try differences(at: 2.78)
            let point = try differences(at: 3.01)
            #expect(line.x > 2*line.y && line.x < 64 && line.y < 16)
            #expect(point.x > 0 && point.x <= 16 && point.y <= 16)
            #expect(try differences(at: 3.19) == .zero)
            #expect(try differences(at: 3.2) == .zero)

            // The backdrop belongs to the writer. In the app the unpainted region stays clear.
            func capture(_ path: String, _ id: String, frames: Int,
                         paint: (Int, CGContext, CGRect) throws -> Void) throws {
                let width = Int(final.viewport.width * 2), height = Int(final.viewport.height * 2)
                let name = "\(id)-\(width)x\(height).bgra"
                let file = URL(fileURLWithPath: path).appendingPathComponent(name)
                try Data().write(to: file)
                let writer = try FileHandle(forWritingTo: file)
                defer { try? writer.close() }
                let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                let canvas = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                    bytesPerRow: width*4, space: CGColorSpaceCreateDeviceRGB(),
                                                    bitmapInfo: flags))
                let box = CGRect(x: 0, y: 0, width: width, height: height)
                let buffer = try #require(canvas.data)
                for i in 0..<frames {
                    try autoreleasepool {
                        canvas.setFillColor(red: 2/255, green: 3/255, blue: 7/255, alpha: 1)
                        canvas.fill(box)
                        try paint(i, canvas, box)
                        try writer.write(contentsOf: Data(bytesNoCopy: buffer, count: width*height*4, deallocator: .none))
                    }
                }
            }

            if let path = ProcessInfo.processInfo.environment["CYDECK_RAY_FILM"] {
                let compare = ProcessInfo.processInfo.environment["CYDECK_COMPARE_PENS"] != nil
                let pens: [ParticleAttraction.PrismTransition.Drawing?] = compare ? [nil, .scan, .refraction, .resonance] : [nil]
                for pen in pens {
                    var scene = receiving
                    if let pen {
                        scene.particleAttraction?.prismTransition?.rayField = nil
                        scene.particleAttraction?.prismTransition?.drawing = pen
                    }
                    let name = pen.map { String(describing: $0) } ?? "tiles"
                    try capture(path, "\(label)-\(name)", frames: 240) { i, canvas, box in
                        let frame = try renderer.renderOffscreen(scene: scene, streams: [streams.cpu, streams.gpu],
                                                                 screenEffect: effect,
                                                                 animationClock: release - 0.45 + Double(i)/60)
                        canvas.draw(frame, in: box)
                    }
                }
            }

            // Optional film of the two real Metal scenes. Only the updater
            // events and present times are supplied by the test fixture.
            if let path = ProcessInfo.processInfo.environment["CYDECK_FOLD_FILM"], label != "panel-380" {
                let receiver = try MetalBackgroundRenderer()
                var timeline = UpdateMotion(origin: start, limit: 0.0625)
                var last = hint
                var live = checking
                try capture(path, label, frames: 18 * 30) { i, canvas, box in
                    let t = Double(i)/30
                    let now = start + t
                    if t >= 0.5 && t < 12 {
                        let phase: UpdatePhase = t < 7 ? .downloading(Int((t-0.5)*100/6.5))
                            : t < 8.3 ? .verifying : .ready
                        if phase != last.phase {
                            timeline.advance(to: phase, at: now)
                        }
                        let next = UpdateNotice(phase: phase, release: offer,
                                                verifiedAt: phase == .ready ? start+8.3 : nil,
                                                signalAt: start, motion: timeline,
                                                assembling: phase == .ready && now < timeline.origin + UpdateEcho.assemblyDuration)
                        if next != last { live = make(next).buildSceneSync(); last = next }
                    } else if t >= 12 {
                        live = t < 13.05 ? installing : returning
                    }
                    if t < 14.6 {
                        let old = try renderer.renderOffscreen(scene: live, streams: [streams.cpu, streams.gpu],
                                                               animationClock: now)
                        canvas.draw(old, in: box)
                    }
                    if t >= 13.05 {
                        let new = try receiver.renderOffscreen(scene: receiving, streams: [streams.cpu, streams.gpu],
                                                              animationClock: now)
                        canvas.draw(new, in: box)
                    }
                }
            }

        }
        for width: CGFloat in [320, 380] {
            try check("panel-\(Int(width))") { notice in
                let state = SwiftalPanelState(data: PanelData(screen), size: .init(width: width, height: 760),
                                              standalone: true, softwareUpdate: notice, language: .ko)
                let root = SwiftalMainPanelView(state: state, streams: streams)
                return SwiftalEngine(root: root, viewport: .init(width: Float(width), height: 760), scale: 2, clearColor: .clear)
            }
        }
        for style in OverlayStyle.allCases {
            var sample = screen
            sample.overlayOptions.style = style
            let presentation = OverlayPresentation(screen: sample, agentActiveRecently: true, options: .init())
            try check(style.rawValue) { notice in
                let state = SwiftalOverlayState(presentation: presentation, theme: Theme(), update: notice)
                return SwiftalEngine(root: SwiftalOverlayHUDView(state: state), viewport: state.viewport, scale: 2, clearColor: .clear)
            }
        }
    }
}
