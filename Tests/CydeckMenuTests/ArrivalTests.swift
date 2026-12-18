import AppKit
import Swiftal
import Testing
@testable import CydeckMenu

@MainActor struct ArrivalTests {
    @Test(arguments: [320, 380])
    func onlyThePrismCrossesToTheReceivingProcess(width: Int) async throws {
        let screen = try PanelFixtures.screen()
        let streams = SwiftalPanelChartStreams(screen)
        let center = Point2D(x: Float(width / 2), y: 210)
        let size = Size2D(width: Float(width), height: 760)
        var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: width, height: 760),
                                      standalone: true, language: .ko)
        let release = 820_000_123.25
        state.softwareUpdate = UpdateNotice(phase: .complete, release: nil,
                                            transit: .arriving(origin: center, release: release))
        let root = SwiftalMainPanelView(state: state, streams: streams)
        let host = SwiftalEngine(root: root, viewport: size, scale: 1, clearColor: .clear)
        let scene = host.buildSceneSync()
        let renderer = try MetalBackgroundRenderer()
        func frame(_ offset: Double) throws -> CGImage {
            try renderer.renderOffscreen(scene: scene, animationClock: release + offset)
        }
        func glow(_ image: CGImage, _ dx: Range<Int>, _ dy: Range<Int>, cyan: Bool) -> Int {
            let data = image.dataProvider!.data!
            return withExtendedLifetime(data) {
                let bytes = CFDataGetBytePtr(data)!
                var count = 0
                for y in dy {
                    for x in dx {
                        let i = (210 + y) * image.bytesPerRow + (width / 2 + x) * 4
                        let red = Int(bytes[i+2]), blue = Int(bytes[i])
                        if cyan ? blue > red + 40 : red > blue + 35 { count += 1 }
                    }
                }
                return count
            }
        }
        let early = try frame(-0.64), held = try frame(-0.025)
        let core = -55..<55
        #expect(glow(early, core, -46..<33, cyan: true) > 20)
        #expect(glow(held, core, -46..<33, cyan: true) > 20)
        // Only the departing renderer owns the model. A second pair of
        // hands in the receiving process would reverse the release gesture.
        for image in [early, held] {
            #expect(glow(image, -86..<86, 40..<102, cyan: true) == 0)
            #expect(glow(image, -75..<75, -150 ..< -48, cyan: false) == 0)
        }
        let before = try frame(-4)
        #expect(glow(before, core, -46..<33, cyan: true) == 0)
        let mid = try frame(0.52)
        let fresh = try MetalBackgroundRenderer()
        let resumed = try fresh.renderOffscreen(scene: scene, animationClock: release + 0.52)
        #expect(CFEqual(mid.dataProvider!.data!, resumed.dataProvider!.data!))
        var ordinary = scene
        ordinary.particleAttraction = nil
        let still = CRTScreenEffect(enabled: false, reduceMotion: true)
        let reduced = try renderer.renderOffscreen(scene: scene, screenEffect: still, animationClock: release - 0.15)
        let staticTarget = try renderer.renderOffscreen(scene: ordinary, screenEffect: still, animationClock: release - 0.15)
        #expect(CFEqual(reduced.dataProvider!.data!, staticTarget.dataProvider!.data!))
        for offset in [ParticleAttraction.burstDuration, 86_400] {
            let target = try renderer.renderOffscreen(scene: ordinary, animationClock: release + offset)
            #expect(try CFEqual(frame(offset).dataProvider!.data!, target.dataProvider!.data!))
        }
        #expect(host.layoutPassCount == 1)
        await fresh.releaseResources(.allRecreatable)
        #expect(fresh.resourceSnapshot().geometryBufferBytes == 0)
    }
}
