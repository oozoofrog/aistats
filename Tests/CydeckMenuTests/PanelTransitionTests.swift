import AppKit
import Combine
import CydeckCore
import Swiftal
import Testing
@testable import CydeckMenu

private func transitionDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor
private func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !condition(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(condition(), sourceLocation: sourceLocation)
}

/// Test clock shared by the host under test and the assertions.
@MainActor
private final class ManualClock {
    var now = 1_000.0
}

// The 11 screen transitions: one shared, short-lived interpolation task per panel host.
extension PanelLifecycleTests {
    @Test func timelineEasesMonotonicallyAndLandsExactlyOnTargets() {
        var timeline = PanelTransitionTimeline()
        #expect(timeline.isIdle && timeline.sandevistan(at: 0) == 0)
        for channel in PanelTransitionChannel.allCases {
            timeline.start(channel, from: 0, to: 2, at: 10)
        }
        var last: Float = -1
        for step in 0...10 {
            let value = timeline.value(.implantBlend, at: 10 + Double(step) * Motion.implantBlend / 10) ?? -1
            #expect(value >= last)
            last = value
        }
        #expect(timeline.sandevistan(at: 10 + Motion.processTab / 2) > 0.8)
        #expect(timeline.sandevistan(at: 10 + Motion.processTab / 2) <= CRTScreenEffect.sandevistanPeak)
        let durations = PanelTransitionChannel.allCases.map(\.duration)
        // INTERNAL ↔ IMPLANTS is the one choreographed (fold → recess → bus) transition: 0.42–0.52 s quintic.
        #expect(PanelTransitionChannel.allCases.filter { $0 != .implantBlend }.map(\.duration).allSatisfy { (0.18...0.28).contains($0) })
        #expect((0.42...0.52).contains(PanelTransitionChannel.implantBlend.duration))
        let early = timeline.removeFinished(at: 10 + 0.28)
        #expect(!early.contains(.implantBlend) && !timeline.isIdle)
        let finished = early + timeline.removeFinished(at: 10 + (durations.max() ?? 0))
        #expect(Set(finished) == Set(PanelTransitionChannel.allCases) && timeline.isIdle)
        #expect(PanelTransitionTimeline.Track(from: 0, to: 2, start: 0, duration: 0.2).value(at: 0.2) == 2)
    }

    @Test func allElevenTransitionsSettleExactlyAndStopTheSharedTask() async throws {
        _ = PanelFonts.shared
        let directory = try transitionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "cydeck.tests.transitions.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let clock = ManualClock()
        let model = AppModel(directory: directory)
        let panel = PanelHost(id: "transitions", model: model, theme: Theme(),
                              starRepository: { completion in Task { @MainActor in completion(.starredViaAPI) } },
                              starDefaults: defaults, clock: { clock.now }, confirm: { _, _ in })
        // This transition needs a SCAN → TRACE edge even if the last panel closed on TRACE.
        panel.processController.state.value = SwiftalProcessPanelState(tab: .scan)
        let processes = try PanelFixtures.processScreen()
        var calm = try PanelFixtures.screen()
        calm.tree = processes.tree
        calm.crtEffectEnabled = true
        try #require(PanelData(calm).strain.tier == .nominal && PanelData(calm).warnings.isEmpty)
        let source = CurrentValueSubject<ScreenSnapshot, Never>(calm)
        panel.open(on: nil)
        panel.crt.snapOpen()
        panel.attachExposedContent(from: source.eraseToAnyPublisher())
        defer {
            panel.processController.update { $0.tab = .scan }
            panel.close()
        }
        #expect(panel.isExposed && panel.currentTransitions.isSettled && !panel.isTransitionTaskRunning)

        // 1 · 5 · 8 + Direction 3: warnings, telemetry, orphan card, escalation into cyberpsychosis.
        var stressed = try PanelFixtures.cyberpsychosisScreen()
        stressed.tree = calm.tree
        stressed.orphans = processes.orphans
        stressed.crtEffectEnabled = true
        source.send(stressed)
        let applied = try #require(panel.appliedData)
        try #require(!applied.warnings.isEmpty)
        var t = panel.currentTransitions
        // Hardware warnings never animate a banner in (rail dot + inspector cause line, 0 pt layout shift).
        #expect(t.orphanReveal == 0 && t.tierScramble == 0)
        #expect(!t.smoothedFractions.isEmpty && t.smoothedStrain != nil)
        #expect(t.empEpoch == clock.now && panel.lastImpactTime == clock.now)
        #expect(panel.isTransitionTaskRunning)

        // 2 · 3 · 4: mode pill, slot selection pulse, inspector morph.
        panel.setAnatomyMode(.implants)
        #expect(panel.currentImplantBlend == 0)
        panel.selectImplant(.optics)
        t = panel.currentTransitions
        #expect(t.selectionPulse == 0 && t.previousImplant == .dock && t.inspectorTransition == 0 && t.inspectorColor != nil)

        // 6 · 7: process tab slide and TRACE disclosure.
        panel.processController.update { $0.tab = .trace }
        try await eventually { panel.currentTransitions.processTabPosition != nil }
        #expect(panel.currentTransitions.processTabReveal < 1)
        panel.processController.update { $0.expanded.insert("fixture.node") }
        try await eventually { panel.currentTransitions.traceReveal < 1 }
        #expect(panel.currentTransitions.traceRevealParent == "fixture.node")

        // 9 · 10: settings drawer and star morph + neon sweep.
        panel.toggleSettings()
        #expect(panel.currentTransitions.settingsReveal == 0 && !panel.currentTransitions.settingsClosing)
        panel.triggerGitHubStar()
        try await eventually { panel.gitHubStarState == .starred }
        t = panel.currentTransitions
        #expect(t.starBlend == 0 && t.starFromColor != nil && t.starFlashEpoch == clock.now)

        // Midway every channel is between its endpoints, and Sandevistan trails the mode / tab moves.
        #expect(panel.stepTransitions(at: clock.now + 0.1))
        let mid = panel.currentTransitions
        #expect(panel.currentImplantBlend > 0 && panel.currentImplantBlend < 1)
        #expect(mid.sandevistan > 0 && mid.sandevistan <= CRTScreenEffect.sandevistanPeak)
        #expect(mid.orphanReveal > 0 && mid.orphanReveal < 1 && mid.settingsReveal > 0 && mid.settingsReveal < 1)

        // Every target settles to its exact end state, and the shared task stops by itself.
        clock.now += 1
        try await eventually { !panel.isTransitionTaskRunning }
        let settled = panel.currentTransitions
        #expect(panel.currentImplantBlend == 1)
        #expect(settled.isInterpolationSettled, "\(settled)")
        #expect(settled.selectionPulse == 1 && settled.inspectorTransition == 1)
        #expect(settled.smoothedFractions.isEmpty && settled.smoothedStrain == nil)
        #expect(settled.processTabPosition == nil && settled.processTabReveal == 1 && settled.traceReveal == 1)
        #expect(settled.orphanReveal == 1 && settled.settingsReveal == 1 && settled.starBlend == 1)
        #expect(settled.tierScramble == 1 && settled.sandevistan == 0)
        #expect(settled.empEpoch != nil && settled.starFlashEpoch != nil, "GPU one-shots expire on the GPU")

        // Zero steady-state timers: identical samples start nothing and leave layout untouched.
        let host = try #require(panel.swiftalHostView)
        await host.engine.waitUntilIdle()
        let passes = host.engine.layoutPassCount
        source.send(stressed)
        try await Task.sleep(for: .milliseconds(80))
        await host.engine.waitUntilIdle()
        #expect(!panel.isTransitionTaskRunning && host.engine.layoutPassCount == passes)

        // Clearing the warnings removes no banner and shifts nothing: anatomy, inspector and SCAN keep their Y.
        func frames(_ scene: RenderScene?) -> [String: Float] {
            Dictionary((scene?.accessibilityNodes ?? []).compactMap { node -> (String, Float)? in
                guard let id = node.identifier, ["inspector.cause", "panel.mode.internal", "glance.heading"].contains(id)
                    || id.hasPrefix("metric.") else { return nil }
                return (id, node.frame.y)
            }, uniquingKeysWith: { a, _ in a })
        }
        // Back on the INTERNAL Z0 body (CFG closed) so the anatomy, inspector and SCAN are mounted.
        panel.toggleSettings()
        panel.setAnatomyMode(.internal, animated: false)
        clock.now += 1
        try await eventually { !panel.isTransitionTaskRunning }
        await host.engine.waitUntilIdle()
        let warned = frames(host.engine.latestScene)
        #expect(warned["metric.inspector"] != nil && warned["inspector.cause"] != nil)
        #expect(host.engine.latestScene?.accessibilityNodes.contains {
            $0.identifier == "panel.warnings" || $0.identifier == "panel.warningBar" } == false)
        source.send(calm)
        clock.now += 1
        try await eventually { !panel.isTransitionTaskRunning }
        await host.engine.waitUntilIdle()
        #expect(frames(host.engine.latestScene) == warned)
    }

    @Test func reduceMotionSnapsEveryTransitionAndSkipsImpactAndEMP() async throws {
        let directory = try transitionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = ManualClock()
        let model = AppModel(directory: directory)
        let panel = PanelHost(id: "reduced", model: model, theme: Theme(options: .init(reduceMotion: true)),
                              clock: { clock.now }, confirm: { _, _ in })
        let source = CurrentValueSubject<ScreenSnapshot, Never>(try PanelFixtures.screen())
        panel.open(on: nil)
        panel.crt.snapOpen()
        panel.attachExposedContent(from: source.eraseToAnyPublisher())
        defer {
            panel.processController.update { $0.tab = .scan }
            panel.close()
        }
        var stressed = try PanelFixtures.cyberpsychosisScreen()
        stressed.crtEffectEnabled = true
        source.send(stressed)
        panel.setAnatomyMode(.implants)
        panel.selectImplant(.optics)
        panel.toggleSettings()
        panel.processController.update { $0.tab = .orphan }
        try await Task.sleep(for: .milliseconds(30))
        #expect(panel.currentImplantBlend == 1)
        #expect(panel.currentTransitions == .settled, "\(panel.currentTransitions)")
        #expect(!panel.isTransitionTaskRunning)
        #expect(panel.lastImpactTime == nil && panel.currentEmpEpoch == nil && panel.impactCount == 0)
    }

    @Test func detachCancelsTheTransitionTaskImmediately() async throws {
        let directory = try transitionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = ManualClock()
        let model = AppModel(directory: directory)
        let panel = PanelHost(id: "detach", model: model, theme: Theme(), clock: { clock.now }, confirm: { _, _ in })
        let source = CurrentValueSubject<ScreenSnapshot, Never>(try PanelFixtures.screen())
        panel.open(on: nil)
        panel.crt.snapOpen()
        panel.attachExposedContent(from: source.eraseToAnyPublisher())
        panel.setAnatomyMode(.implants)
        panel.toggleSettings()
        #expect(panel.isTransitionTaskRunning && panel.currentImplantBlend == 0)
        panel.close()
        #expect(!panel.isTransitionTaskRunning)
        #expect(panel.currentTransitions == .settled && panel.currentImplantBlend == 1)
        #expect(panel.swiftalHostView == nil && panel.appliedData == nil)
        // Hidden hosts never start a task: changes snap.
        panel.setAnatomyMode(.internal)
        #expect(!panel.isTransitionTaskRunning && panel.currentImplantBlend == 0)
    }

    @Test func impactFlashAndEMPAreRateLimitedOnEscalationEdges() async throws {
        let directory = try transitionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = ManualClock()
        let model = AppModel(directory: directory)
        let panel = PanelHost(id: "impact", model: model, theme: Theme(), clock: { clock.now }, confirm: { _, _ in })
        var calm = try PanelFixtures.screen()
        calm.crtEffectEnabled = true
        var critical = try PanelFixtures.cyberpsychosisScreen()
        critical.crtEffectEnabled = true
        let source = CurrentValueSubject<ScreenSnapshot, Never>(calm)
        panel.open(on: nil)
        panel.crt.snapOpen()
        panel.attachExposedContent(from: source.eraseToAnyPublisher())
        defer { panel.close() }
        #expect(panel.lastImpactTime == nil)
        source.send(critical)
        let first = clock.now
        #expect(panel.lastImpactTime == first && panel.currentEmpEpoch == first)
        // Holding critical is not an edge.
        clock.now += 3
        source.send(critical)
        #expect(panel.lastImpactTime == first)
        // A fresh edge inside the 2 s cooldown cannot flash again.
        source.send(calm)
        clock.now += 0.5
        source.send(critical)
        let second = clock.now
        #expect(panel.lastImpactTime == second, "3.5 s after the first flash")
        source.send(calm)
        clock.now += 1.9
        source.send(critical)
        #expect(panel.lastImpactTime == second && panel.currentEmpEpoch == second, "1.9 s < cooldown")
        source.send(calm)
        clock.now += 0.2
        source.send(critical)
        #expect(panel.lastImpactTime == clock.now)
    }
}

extension ProcessModuleTests {
    @Test func processTabPillSlidesAndOrphanCardRevealsWithPulse() throws {
        _ = PanelFonts.shared
        let screen = try PanelFixtures.processScreen()
        func scene(_ edit: (inout SwiftalPanelState) -> Void) -> RenderScene {
            var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: 380, height: 1400), stratum: .processes)
            edit(&state)
            return SwiftalEngine(root: SwiftalMainPanelView(state: state, streams: .init(screen)),
                                 viewport: Size2D(width: 380, height: 1400)).buildSceneSync()
        }
        func pills(_ scene: RenderScene) -> [RenderPrimitive] {
            scene.primitives.filter { $0.kind == .chamferRect && $0.fill == Ink.yellow.rgba && $0.frame.height == 24 }
        }
        let resting = try #require(pills(scene { _ in }).first)
        let sliding = try #require(pills(scene { $0.transitions.processTabPosition = 1.5 }).first)
        // The tabs are pinned `Z1` chrome spanning the full content width.
        let width = (380 - 2 * Float(S.panelInset) - 6) / 3
        #expect(abs((sliding.frame.x - resting.frame.x) - 1.5 * (width + 3)) < 0.01)
        let tabs = scene { _ in }.accessibilityNodes.filter { $0.identifier?.hasPrefix("process.tab.") == true }
        #expect(tabs.count == 3 && tabs.filter(\.isSelected).count == 1)
        // ORPHAN danger card: fury pulse accent along its edge, revealed with a fade + slide.
        let settled = scene { _ in }
        #expect(settled.primitives.contains { $0.effect?.kind == .pulse && $0.fill == Ink.fury.rgba })
        let card = try #require(settled.accessibilityNodes.first { $0.identifier == "orphan.card" })
        let revealing = scene { $0.transitions.orphanReveal = 0.5 }
        let moved = try #require(revealing.accessibilityNodes.first { $0.identifier == "orphan.card" })
        #expect(moved.frame.y > card.frame.y && moved.frame.height == card.frame.height)
        let contrast = scene { $0.theme = Theme(options: .init(increaseContrast: true)) }
        #expect(!contrast.primitives.contains { $0.effect?.kind == .pulse && $0.fill == Ink.fury.rgba })
    }
}

extension MacAnatomyAndCRTHostTests {
    @Test func modeBarPillGlidesWhileBothRadioTargetsStayAccessible() throws {
        _ = PanelFonts.shared
        let screen = try PanelFixtures.screen(warning: true)
        func scene(_ blend: Float, _ edit: (inout SwiftalPanelState) -> Void = { _ in }) -> RenderScene {
            var state = SwiftalPanelState(data: PanelData(screen), size: CGSize(width: 380, height: 760),
                                          anatomyMode: blend >= 0.5 ? .implants : .internal, implantBlend: blend)
            edit(&state)
            return SwiftalEngine(root: SwiftalMainPanelView(state: state, streams: .init(screen)),
                                 viewport: Size2D(width: 380, height: 760)).buildSceneSync()
        }
        func pill(_ scene: RenderScene) -> RenderPrimitive? {
            guard let bar = scene.accessibilityNodes.first(where: { $0.identifier == "panel.mode.internal" })
            else { return nil }
            let barY = Float(bar.frame.y)
            return scene.primitives.first { (p: RenderPrimitive) -> Bool in
                guard p.kind == .chamferRect, p.frame.height == 24, p.borderWidth == 1.5 else { return false }
                let dy: Float = abs(Float(p.frame.y) - barY)
                return dy < 0.5 && p.fill.a == 1 && p.fill == p.borderColor
            }
        }
        let start = try #require(pill(scene(0)))
        let middle = try #require(pill(scene(0.5)))
        let end = try #require(pill(scene(1)))
        #expect(start.fill == Ink.cyan.rgba && end.fill == Ink.magenta.rgba)
        #expect(middle.frame.x > start.frame.x && middle.frame.x < end.frame.x)
        #expect(abs(middle.fill.r - (Ink.cyan.rgba.r + Ink.magenta.rgba.r) / 2) < 0.01)
        for blend: Float in [0, 0.5, 1] {
            let nodes = scene(blend).accessibilityNodes
            let internalMode = try #require(nodes.first { $0.identifier == "panel.mode.internal" })
            let implants = try #require(nodes.first { $0.identifier == "panel.mode.implants" })
            #expect(internalMode.role == .radioButton && implants.role == .radioButton)
            #expect(internalMode.isSelected == (blend < 0.5) && implants.isSelected == (blend >= 0.5))
        }

        // No warning banner anywhere on Z0: the alerts live on the rail dot and the inspector cause line.
        #expect(!scene(0).accessibilityNodes.contains { $0.identifier == "panel.warnings" || $0.identifier == "panel.warningBar" })
        #expect(scene(0).accessibilityNodes.contains { $0.identifier == "inspector.cause" })

        // Inspector morph keeps a constant card height while its content settles.
        let settledInspector = try #require(scene(0).accessibilityNodes.first { $0.identifier == "metric.inspector" })
        let morphing = try #require(scene(0) {
            $0.transitions.inspectorTransition = 0.4
            $0.transitions.inspectorColor = Ink.magenta.rgba
        }.accessibilityNodes.first { $0.identifier == "metric.inspector" })
        #expect(morphing.frame == settledInspector.frame)

        // Selection pulse: a crisp energy dot travels along the selected leader.
        let pulse = scene(0) {
            $0.transitions.selectionPulse = 0.5
            $0.transitions.previousMetric = .gpu
        }
        let dots = pulse.primitives.filter { $0.kind == .circle && abs($0.frame.width - 4.4) < 0.01 }
        #expect(dots.count == 1)
        #expect(!scene(0).primitives.contains { $0.kind == .circle && abs($0.frame.width - 4.4) < 0.01 })
    }
}
