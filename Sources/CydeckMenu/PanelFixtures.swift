import AppKit
@_spi(Fixtures) import CydeckCore
import SwiftUI
import struct Swiftal.CRTScreenEffect
import struct Swiftal.CRTTransition
import struct Swiftal.GPUTimeline
import struct Swiftal.GPURotor
import struct Swiftal.SwiftalPerformanceDelta
import enum Swiftal.SwiftalSnapshot
import protocol Swiftal.SwiftalView
import class Swiftal.SwiftalHostView
import class Swiftal.SwiftalEngine
import class Swiftal.SwiftalMetalContext
import class Swiftal.Signal
import struct Swiftal.Size2D
import struct Swiftal.Rect2D
import struct Swiftal.ColorRGBA

enum PanelFixtures {
    static func screen(warning: Bool = false, formFactor: MacFormFactor = .macMini,
                       chipName: String = "Apple M4 Pro", modelIdentifier: String = "Mac16,11") throws -> ScreenSnapshot {
        var hardware = MacHardware.current()
        hardware.formFactor = formFactor
        hardware.modelIdentifier = modelIdentifier
        hardware.chipName = chipName
        hardware.coreCount = 12
        hardware.memoryBytes = 34_359_738_368
        switch formFactor {
        case .macMini: hardware.modelName = "Mac mini"
        case .macStudio: hardware.modelName = "Mac Studio"
        case .macBookPro: hardware.modelName = "MacBook Pro"
        case .macBookAir: hardware.modelName = "MacBook Air"
        case .iMac: hardware.modelName = "iMac"
        case .macPro: hardware.modelName = "Mac Pro"
        case .unknown: hardware.modelName = "Mac"
        }
        let json = """
        {
          "timestamp": 650000000, "sampleIntervalSeconds": 2,
          "cpu": {"usagePercent": 23.4,"userPercent": 18,"systemPercent": 5.4,"logicalCores": 12,
                  "pCorePercent": 15, "eCorePercent": 26, "pCoreCount": 8, "eCoreCount": 4,
                  "loadAverage1m": 3.12,"loadAverage5m": 2.01,"loadAverage15m": 1.99},
          "gpu": {"usagePercent": 46.2, "rendererPercent": 41.0, "tilerPercent": 12.5,
                  "memoryInUseBytes": 4294967296, "memoryAllocatedBytes": 8589934592, "name": "Apple M4 Pro"},
          "memory": {"totalBytes": 34359738368,"usedBytes": 20959440486,"appBytes": 1000000,"wiredBytes": 3087007744,
                     "compressedBytes": 734003200,"cachedBytes": 20000,"swapUsedBytes": \(warning ? 2147483648 : 0),
                     "pressure": "\(warning ? "critical" : "normal")"},
          "disk": {"mountPath": "/", "totalBytes": 499000000000,
                   "readBytesPerSecond": 78328627, "writeBytesPerSecond": 9751757,
                   "availableBytes": \(warning ? 5000000000 : 112000000000)},
          "network": {"receivedBytesPerSecond": 1200000,"sentBytesPerSecond": 84000,
                      "receivedTotalBytes": 5200000000,"sentTotalBytes": 510000000,"interfaces": ["en0"]},
          "sensors": {
            "fans": [{"rpm": 1545, "minRPM": 1000, "maxRPM": 5150}],
            "cpuTempCelsius": 67.8, "gpuTempCelsius": 61.3, "ssdTempCelsius": 55.6,
            "systemWatts": 22.4, "cpuWatts": 12.4, "gpuWatts": 4.2, "aneWatts": 0.01,
            "dramWatts": 1.7, "activeExternalPorts": 3
          },
          "battery": {"percent": 82,"isCharging": false,"powerSource": "Battery Power"},
          "uptimeSeconds": 5000,"thermalState": "\(warning ? "serious" : "nominal")",
          "topProcesses": [
            {"pid": 1, "name": "\(L10n.text("fixture.process"))", "cpuPercent": 132.5, "memoryBytes": 976000000},
            {"pid": 2, "name": "WindowServer", "cpuPercent": 12.3, "memoryBytes": 561000000},
            {"pid": 3, "name": "CydeckMenu", "cpuPercent": 5.0, "memoryBytes": 120000000}
          ]
        }
        """
        var sample = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
        sample.gpu?.name = chipName
        if formFactor == .macBookAir { sample.sensors?.fans = [] }
        if [.macBookPro, .macStudio, .iMac].contains(formFactor), var second = sample.sensors?.fans.first {
            second.rpm = 1610
            sample.sensors?.fans.append(second)
        }
        if warning {
            sample.sensors?.cpuTempCelsius = 88.6
            sample.sensors?.fans[0].rpm = 3612
        }
        if formFactor != .macBookPro && formFactor != .macBookAir && formFactor != .macMini {
            sample.battery = nil
        }
        let now = sample.timestamp
        return ScreenSnapshot(
            sample: sample,
            hardware: hardware,
            gpuHistory: (0..<60).map { CPUPoint(id: UInt64($0), value: 42 + 21 * sin(Double($0) * 0.33) + Double($0 % 5) * 3) },
            cpuHistory: (0..<60).map { CPUPoint(id: UInt64($0), value: 26 + 15 * sin(Double($0) * 0.64) + Double($0 % 7) * 2) },
            topProcesses: sample.topProcesses ?? [],
            externalDevices: fixtureExternalDevices(at: now),
            agents: [
                .init(name: "Claude Code", pid: 1, client: "claude-code", connectedAt: now, lastSeen: now),
                .init(name: "Codex", pid: 2, client: "codex", connectedAt: now, lastSeen: now),
                .init(name: L10n.text("fixture.client"), pid: 3, client: nil, connectedAt: now, lastSeen: now),
            ],
            recentCalls: [
                .init(date: now, agent: "claude-code", tool: "diagnose_system"),
                .init(date: now.addingTimeInterval(-5), agent: "codex", tool: "get_system_stats"),
            ],
            registrations: [
                .claudeCode: .init(state: .installed),
                .codex: .init(state: .pathUpdateNeeded(registered: "/fixtures/previous/cydeck")),
                .antigravity: .init(state: .notInstalled),
                .claudeDesktop: .init(state: .nameConflict(registered: "command=/fixtures/foreign args=[] env={TOKEN: …}"),
                                      fingerprint: "0123456789ab"),
                .cursor: .init(state: .checkFailed("fixture diagnostic"), message: L10n.text("agent.unreadable"),
                               messageIsError: true, messageDetail: "fixture diagnostic"),
            ],
            crtEffectEnabled: false
        )
    }

    static func fixtureExternalDevices(at now: Date) -> ExternalDeviceReport {
        ExternalDeviceProbe.assemble(.init(
            thunderbolt: [.init(depth: 1, name: nil, vendor: nil)],
            usb: [
                .init(name: "UGREEN TBT5 Docking Station 10-in-1", vendor: "UGREEN", speedCode: 5),
                .init(name: "USB3.1 Hub", vendor: "VIA Labs", speedCode: 5),
                .init(name: "RTL9210B-CG", vendor: "Realtek", speedCode: 3),
                .init(name: "Apple iPad", vendor: "Apple Inc.", speedCode: 3),
                .init(name: "AX88179A", vendor: "ASIX", speedCode: 3),
                .init(name: "USB PnP Audio Device", vendor: nil, speedCode: 1),
            ],
            volumes: [
                .init(name: "eyemac", path: "/", totalBytes: 2_000_000_000_000, availableBytes: 1_118_000_000_000),
                .init(name: "medias", path: "/Volumes/medias", totalBytes: 525_000_000_000, availableBytes: 406_000_000_000),
                .init(name: "datas", path: "/Volumes/datas", totalBytes: 480_000_000_000, availableBytes: 357_000_000_000),
            ],
            displays: [.init(name: "LS32D80xU", width: 3840, height: 2160, refreshHz: 60)],
            audio: [.init(name: "USB PnP Audio Device", transport: "USB")]
        ), now: now)
    }

    static func macBookProScreen() throws -> ScreenSnapshot {
        var laptop = try screen(formFactor: .macBookPro, modelIdentifier: "Mac16,7")
        laptop.sample?.sensors?.systemWatts = 34.6
        laptop.sample?.sensors?.aneWatts = 0.8
        return laptop
    }

    /// Every component past its fault threshold: CPU 92 %, GPU 88 %, MEM 94 % under critical pressure,
    /// critical thermal state and 4 GiB of free disk. Desktop power (no battery).
    static func cyberpsychosisScreen() throws -> ScreenSnapshot {
        var snapshot = try screen(warning: true)
        snapshot.sample?.cpu.usagePercent = 92
        snapshot.sample?.cpu.pCorePercent = 98
        snapshot.sample?.cpu.eCorePercent = 80
        snapshot.sample?.sensors?.cpuTempCelsius = 99.1
        snapshot.sample?.sensors?.gpuTempCelsius = 94.3
        snapshot.sample?.sensors?.fans[0].rpm = 4980
        snapshot.sample?.sensors?.systemWatts = 91.2
        snapshot.sample?.sensors?.cpuWatts = 44.8
        snapshot.sample?.sensors?.gpuWatts = 31.5
        snapshot.sample?.sensors?.aneWatts = 3.6
        snapshot.sample?.disk?.writeBytesPerSecond = 368_000_000
        snapshot.sample?.gpu?.usagePercent = 88
        if let total = snapshot.sample?.memory.totalBytes {
            snapshot.sample?.memory.usedBytes = UInt64(Double(total) * 0.94)
        }
        snapshot.sample?.memory.pressure = "critical"
        snapshot.sample?.thermalState = "critical"
        snapshot.sample?.disk?.availableBytes = 4 * 1024 * 1024 * 1024
        snapshot.sample?.battery = nil
        return snapshot
    }

    /// The process module fixtures: a critical CPU slot whose top row is the culprit, an origin tree with two
    /// agent sessions under one host app, two orphans and a pending plus a failed termination.
    static func processScreen() throws -> ScreenSnapshot {
        var snapshot = try screen()
        snapshot.sample?.battery = nil
        snapshot.sample?.cpu.usagePercent = 97
        let top = """
        [{"pid": 4821, "name": "node", "cpuPercent": 132.5, "memoryBytes": 1288490188, "startToken": "649996400"},
         {"pid": 5102, "name": "swift-frontend", "cpuPercent": 88.0, "memoryBytes": 734003200, "startToken": "649999100"},
         {"pid": 88, "name": "WindowServer", "cpuPercent": 12.3, "memoryBytes": 561000000},
         {"pid": 3, "name": "CydeckMenu", "cpuPercent": 5.0, "memoryBytes": 120000000}]
        """
        snapshot.topProcesses = try JSONDecoder().decode([ProcessUsage].self, from: Data(top.utf8))
        let now = snapshot.sample?.timestamp ?? Date(timeIntervalSince1970: 650_000_000)
        func at(_ secondsAgo: Double) -> Date { now.addingTimeInterval(-secondsAgo) }
        typealias P = ProcessTree.FixtureProcess
        let mib: UInt64 = 1_048_576
        snapshot.tree = ProcessTree(fixture: [
            P(pid: 300, ppid: 1, name: "iTerm2", started: at(9000), cpuPercent: 2.1, memoryBytes: 310 * mib),
            P(pid: 310, ppid: 300, name: "zsh", started: at(8000), cpuPercent: 0, memoryBytes: 4 * mib),
            P(pid: 311, ppid: 300, name: "zsh", started: at(7900), cpuPercent: 0, memoryBytes: 4 * mib),
            P(pid: 400, ppid: 310, name: "claude", started: at(7000), cpuPercent: 9.4, memoryBytes: 420 * mib),
            P(pid: 401, ppid: 400, name: "cydeck", started: at(6900), cpuPercent: 0.4, memoryBytes: 18 * mib),
            P(pid: 4821, ppid: 400, name: "node", started: at(3600), cpuPercent: 132.5, memoryBytes: 1229 * mib, diskBytesPerSecond: 2_400_000),
            P(pid: 4822, ppid: 4821, name: "esbuild", started: at(3500), cpuPercent: 6.2, memoryBytes: 82 * mib),
            P(pid: 500, ppid: 311, name: "codex", started: at(6000), cpuPercent: 3.0, memoryBytes: 260 * mib),
            P(pid: 501, ppid: 500, name: "cydeck", started: at(5900), cpuPercent: 0.2, memoryBytes: 17 * mib),
            P(pid: 5100, ppid: 500, name: "swift-build", started: at(900), cpuPercent: 4.0, memoryBytes: 140 * mib),
            P(pid: 5101, ppid: 5100, name: "swift-frontend", started: at(400), cpuPercent: 41.0, memoryBytes: 512 * mib),
            P(pid: 5102, ppid: 5100, name: "swift-frontend", started: at(300), cpuPercent: 88.0, memoryBytes: 700 * mib),
            P(pid: 600, ppid: 1, name: "Xcode", started: at(20000), cpuPercent: 1.2, memoryBytes: 900 * mib),
            P(pid: 601, ppid: 600, name: "SourceKitService", started: at(19000), cpuPercent: 0.8, memoryBytes: 610 * mib),
            P(pid: 700, ppid: 1, name: "Slack", started: at(30000), cpuPercent: 0.5, memoryBytes: 380 * mib),
        ], sessions: [(serverPid: 401, agentPid: 400, name: "claude-code"), (serverPid: 501, agentPid: 500, name: "codex")], at: now)
        let ended = LineageIdentity(pid: 90, startToken: "649990000")
        snapshot.orphans = OrphanReport(observedAt: now, coverageSince: at(2 * 86400), coverageGaps: 1, processes: [
            .init(pid: 7311, startToken: "649995000", name: "node", memoryBytes: 412 * mib, cpuSeconds: 12.4, startedAt: at(5000),
                  session: "claude-7f3a", endedAt: at(240), endedAfter: nil, agent: ended),
            .init(pid: 7420, startToken: "649996000", name: "vite", memoryBytes: 188 * mib, cpuSeconds: 95.2, startedAt: at(4000),
                  session: "codex-12bc", endedAt: nil, endedAfter: at(1800), agent: ended),
        ])
        snapshot.terminations = [
            .init(pid: 7311, name: "node", message: L10n.text("termination.sending"), isError: false),
            .init(pid: 7002, name: "python3", message: OrphanTermination.Outcome.stillRunning.message, isError: true),
        ]
        return snapshot
    }

    /// Scrolls the `Z1` TRACE fixture so the revealed row and its origin inspector are in view.
    static let processOffset: CGFloat = 300

    /// Spark phase pinned for fault fixtures, so their arcs are the same in every render.
    static let sparkPhase = 0.37
    private static let glitchProgress = 1.0 / 3

    @MainActor
    static func render(to directory: URL, language: L10n.Language? = nil) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try L10n.withLocale(language?.rawValue ?? "ko") {
            try renderMenuBar(to: directory)
            try renderOverlay(to: directory)
            try renderOverlay(to: directory, swiftal: true)
            try renderOverlay(to: directory, swiftal: true, glitch: true)
            try renderPanels(to: directory)
        }
        guard language == nil else { return }
        try L10n.withLocale("en") {
            try renderOverlay(to: directory, swiftal: true, filename: "swiftal-overlay-en.png")
            try renderPanels(to: directory, englishPreview: true)
        }
    }

    @MainActor
    private static func renderPanels(to directory: URL, englishPreview: Bool = false) throws {
        typealias Fixture = (name: String, warning: Bool, width: CGFloat, frame: Double?, options: DisplayOptions)
        let fixtures: [Fixture] = [
            ("normal", false, S.panelWidth, nil, .init()),
            ("implants", false, S.panelWidth, nil, .init()),
            ("implants-narrow", false, 320, nil, .init()),
            ("menubar-expanded", false, S.panelWidth, nil, .init()),
            ("menubar-expanded-narrow", false, 320, nil, .init(increaseContrast: true)),
            ("warning", true, S.panelWidth, nil, .init()),
            ("cyberpsychosis", true, S.panelWidth, nil, .init()),
            ("narrow-accessible", true, 320, nil, .init(reduceMotion: true, increaseContrast: true, reduceTransparency: true)),
            ("narrow-actions", true, 320, nil, .init(reduceMotion: true, increaseContrast: true)),
            ("boot-start", false, S.panelWidth, 0, .init()),
            ("boot-mid", false, S.panelWidth, 0.18, .init()),
            ("boot-end", false, S.panelWidth, 0.36, .init()),
            ("chart-wrap-before", false, S.panelWidth, 3.999, .init()),
            ("chart-wrap-after", false, S.panelWidth, 4.034, .init()),
            ("gpu-selected", false, S.panelWidth, nil, .init()),
            ("disk-selected", false, 320, nil, .init()),
            ("network-selected", false, 320, nil, .init()),
            ("power-selected", false, 320, nil, .init()),
            ("battery-selected", false, 320, nil, .init()),
            ("macbook-pro", false, S.panelWidth, nil, .init()),
            ("mac-studio", false, S.panelWidth, nil, .init()),
            ("crt-mode", false, S.panelWidth, nil, .init()),
            ("crt-launch-glitch", false, S.panelWidth, nil, .init()),
            ("crt-on-mid", false, S.panelWidth, nil, .init()),
            ("crt-off-mid", false, S.panelWidth, nil, .init()),
            ("processes-scan", false, S.panelWidth, nil, .init()),
            ("processes-trace", false, S.panelWidth, nil, .init()),
            ("processes-orphans", false, S.panelWidth, nil, .init()),
            ("processes-narrow-accessible", false, 320, nil, .init(reduceMotion: true, increaseContrast: true, reduceTransparency: true)),
            ("processes-narrow-orphans", false, 320, nil, .init(reduceMotion: true, increaseContrast: true, reduceTransparency: true)),
        ]
        let pins: [String: ProcessModule.Pin] = [
            "processes-trace": .init(tab: .trace, tracePid: 4821),
            "processes-orphans": .init(tab: .orphan),
            "processes-narrow-accessible": .init(tab: .trace, tracePid: 4821, alerts: true),
            "processes-narrow-orphans": .init(tab: .orphan),
        ]
        // Strata start at their own top; only the long TRACE tree is scrolled to its origin inspector.
        let offsets: [String: CGFloat] = ["processes-trace": processOffset]
        let english = L10n.language == .en
        let panels = englishPreview ? fixtures.filter {
            ["normal", "implants", "implants-narrow", "cyberpsychosis", "processes-scan", "menubar-expanded-narrow",
             "processes-narrow-accessible", "processes-narrow-orphans", "narrow-actions"].contains($0.name)
        } : fixtures
        for fixture in panels {
            let widths: [CGFloat] = english && ["normal", "warning", "cyberpsychosis", "processes-scan"].contains(fixture.name) ? [fixture.width, 320] : [fixture.width]
            for width in widths {
                let suffix = (width == fixture.width ? "" : "-narrow") + (englishPreview ? "-en" : "")
                try draw(fixture, width: width, suffix: suffix)
            }
        }

        func draw(_ fixture: Fixture, width: CGFloat, suffix: String) throws {
            var snapshot: ScreenSnapshot
            switch fixture.name {
            case "macbook-pro", "battery-selected":
                snapshot = try macBookProScreen()
            case "mac-studio":
                snapshot = try screen(formFactor: .macStudio, chipName: "Apple M4 Max", modelIdentifier: "Mac16,9")
            case "cyberpsychosis":
                snapshot = try cyberpsychosisScreen()
            case let name where name.hasPrefix("processes-"):
                snapshot = try processScreen()
            default:
                // The shared telemetry test input includes a battery. Desktop renders use AC.
                snapshot = try screen(warning: fixture.warning)
                snapshot.sample?.battery = nil
            }
            snapshot.crtEffectEnabled = fixture.name == "crt-mode" || fixture.name == "crt-launch-glitch"
            let expanded = fixture.name.hasPrefix("menubar-expanded")
            if expanded {
                snapshot.menuBarOptions.metrics = MenuBarMetric.allCases
                snapshot.overlayOptions.isEnabled = true
            }
            let data = PanelData(snapshot)
            let phase: CRTPhase
            switch fixture.name {
            case "crt-on-mid": phase = .turningOn(progress: 0.42)
            case "crt-off-mid": phase = .turningOff(progress: 0.58)
            default: phase = .on
            }
            let selected: MetricID
            switch fixture.name {
            case "gpu-selected": selected = .gpu
            case "disk-selected": selected = .disk
            case "power-selected", "battery-selected": selected = .battery
            case "network-selected": selected = .network
            case "cyberpsychosis": selected = .memory
            default: selected = .cpu
            }
            let progress = fixture.name == "crt-launch-glitch" ? glitchProgress : 1
            let effect: CRTScreenEffect = snapshot.crtEffectEnabled ? .screen(
                glitch: CRTMath.launchGlitch(progress: progress), time: Float(progress * CRTMath.launchDuration),
                options: fixture.options) : .off
            let isImplants = fixture.name.hasPrefix("implants")
            var state = SwiftalPanelState(data: data, theme: Theme(options: fixture.options),
                                          size: CGSize(width: width, height: S.panelHeight), selectedMetric: selected,
                                          anatomyMode: isImplants ? .implants : .internal,
                                          selectedImplant: .dock,
                                          implantBlend: isImplants ? 1 : 0,
                                          showSettingsSheet: expanded, pinnedBoot: fixture.frame, pinnedPhase: sparkPhase)
            // Each fixture renders its own stratum at rest (the CFG sheet for the expanded settings).
            if fixture.name.hasPrefix("processes-") { state.stratum = .processes }
            if fixture.name == "narrow-actions" { state.stratum = .agents }
            if let pin = pins[fixture.name] {
                state.processState.tab = pin.tab
                state.processState.metric = pin.metric
                state.processState.alerts = pin.alerts ?? false
                if let pid = pin.tracePid {
                    state.processState.reveal(pid, token: snapshot.tree?.nodes[pid]?.startToken, in: snapshot.tree)
                }
            }
            if let time = fixture.frame { state.pinnedPhase = time.truncatingRemainder(dividingBy: Motion.chart) / Motion.chart }
            let offset = Float(offsets[fixture.name] ?? 0)
            let image = try renderPanel(state, phase: phase, effect: effect, offset: offset)
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let file = directory.appendingPathComponent(fixture.name + suffix + ".png")
            try png.write(to: file, options: .atomic)
            print(file.path)
        }
    }

    /// Desktop-like backdrop for the unified deck snapshots, so the transparent deck window edge stays visible.
    static let deckBackdrop = ColorRGBA(r: 0.10, g: 0.11, b: 0.14, a: 1)

    /// One deck view at fixed expansions (`--render-unified DIR`): the compact HUD (X-Ray, Minimal), two flight
    /// frames, the settled panels and the update artwork in both themes. 2× Retina.
    @MainActor
    static func renderUnifiedSnapshots(to directory: URL) throws {
        _ = PanelFonts.shared
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var overload = try cyberpsychosisScreen()
        overload.revision = 6
        overload.overlayOptions = OverlayHUDOptions(isEnabled: true, style: .xray)
        var minimal = overload
        minimal.overlayOptions.style = .strip
        var proc = try processScreen()
        proc.sample?.thermalState = "critical"
        proc.sample?.memory.pressure = "warning"
        let size = CGSize(width: S.panelWidth, height: S.panelHeight)
        let panelViewport = Size2D(width: Float(size.width), height: Float(size.height))

        func write(_ image: CGImage, _ name: String) throws {
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let file = directory.appendingPathComponent(name)
            try png.write(to: file, options: .atomic)
            print(file.path)
        }
        func hudState(_ screen: ScreenSnapshot) -> SwiftalOverlayState {
            let presentation = OverlayPresentation(screen: screen, agentActiveRecently: true, options: .init())
            return SwiftalOverlayState(presentation: presentation, theme: Theme(), sparkPhaseOverride: presentation.sparkPhase)
        }
        func panelState(_ screen: ScreenSnapshot, stratum: PanelStratum = .system) -> SwiftalPanelState {
            var state = SwiftalPanelState(data: PanelData(screen), size: size)
            state.standalone = true
            state.bezelless = true
            state.stratum = stratum
            return state
        }
        func panelView(_ state: SwiftalPanelState, streams: SwiftalPanelChartStreams) -> SwiftalMainPanelView {
            var actions = SwiftalPanelActions()
            actions.onClose = {}
            return SwiftalMainPanelView(state: state, actions: actions, streams: streams)
        }
        func render(_ layer: SwiftalDeckLayer, panel: SwiftalMainPanelView?, viewport: Size2D,
                    streams: SwiftalPanelChartStreams?) throws -> CGImage {
            try SwiftalSnapshot.render(root: SwiftalDeckView(layer: layer, panel: panel), viewport: viewport, scale: 2,
                                       clearColor: deckBackdrop, streams: streams.map { [$0.cpu, $0.gpu] } ?? []).image
        }

        for (screen, name) in [(overload, "01_hud_xray_rest.png"), (minimal, "02_hud_minimal_rest.png")] {
            let hud = hudState(screen)
            try write(render(SwiftalDeckLayer(expansion: 0, hud: hud), panel: nil, viewport: hud.viewport, streams: nil), name)
        }

        let streams = SwiftalPanelChartStreams(overload)
        let z0 = panelState(overload)
        let targets = MorphTargets.extract(from: SwiftalEngine(root: panelView(z0, streams: streams), viewport: panelViewport)
            .buildSceneSync(), panelSize: size)
        let hud = hudState(overload)
        let hudSize = hud.presentation.estimatedSize()
        let hudRect = Rect2D(x: Float(size.width - hudSize.width), y: Float(size.height - hudSize.height),
                             width: Float(hudSize.width), height: Float(hudSize.height))
        var flying = z0
        flying.hideSharedElements = true
        for (expansion, name) in [(Float(0.35), "03_morph_035.png"), (0.75, "04_morph_075.png")] {
            let layer = SwiftalDeckLayer(expansion: expansion, hud: hud, hudRectInPanel: hudRect, corner: .bottomRight,
                                         targets: targets)
            try write(render(layer, panel: panelView(flying, streams: streams), viewport: panelViewport, streams: streams), name)
        }
        try write(render(SwiftalDeckLayer(), panel: panelView(z0, streams: streams), viewport: panelViewport,
                         streams: streams), "05_panel_z0_overload_no_banner.png")
        let procStreams = SwiftalPanelChartStreams(proc)
        try write(render(SwiftalDeckLayer(), panel: panelView(panelState(proc, stratum: .processes), streams: procStreams),
                         viewport: panelViewport, streams: procStreams), "06_panel_z1_proc_no_banner.png")

        // Exercise the model and shaders shipped in the app without touching the updater.
        let start: Double = 250
        let ready = UpdateNotice(phase: .ready, release: nil, verifiedAt: start)
        for appearance in PanelAppearance.allCases {
            var sample = try screen()
            sample.panelAppearance = appearance
            let charts = SwiftalPanelChartStreams(sample)
            func capture<Root: SwiftalView>(_ root: Root, _ viewport: Size2D, _ label: String) throws {
                let frame = try SwiftalSnapshot.render(root: root, viewport: viewport, scale: 2,
                    clearColor: .clear, streams: [charts.cpu, charts.gpu], animationClock: start + 24)
                let hasAlt = frame.scene.meshes3D.contains { $0.id == UpdateRelief.meshID && !$0.mesh.isEmpty }
                guard hasAlt == appearance.usesAltUpdates,
                      frame.scene.accessibilityNodes.contains(where: { $0.identifier == "update.install" }),
                      appearance.usesAltUpdates || frame.scene.particleAttraction == nil else {
                    throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: UpdateModel.url?.path ?? "Alt.glb"])
                }
                try write(frame.image, "update_\(appearance.rawValue)_\(label).png")
            }
            for width: Float in [320, 380] {
                let panel = SwiftalPanelState(data: PanelData(sample), size: CGSize(width: CGFloat(width), height: 760),
                                              standalone: true, softwareUpdate: ready)
                try capture(panelView(panel, streams: charts), Size2D(width: width, height: 760), "panel\(Int(width))")
            }
            for style in OverlayStyle.allCases {
                sample.overlayOptions.style = style
                let presentation = OverlayPresentation(screen: sample, agentActiveRecently: true, options: .init(), panelWidth: 320)
                let hud = SwiftalOverlayState(presentation: presentation, theme: Theme(), update: ready)
                try capture(SwiftalOverlayHUDView(state: hud), hud.viewport, style.rawValue)
            }
        }
    }

    static func renderPanel(_ state: SwiftalPanelState, phase: CRTPhase = .on, effect: CRTScreenEffect = .off,
                            offset: Float = 0, animationClock: Double = 0, scale: Float = 2,
                            transition: CRTTransition? = nil) throws -> CGImage {
        let streams = SwiftalPanelChartStreams(state.data.screen)
        let root = SwiftalMainPanelView(state: state, streams: streams)
        return try SwiftalSnapshot.render(root: root, viewport: .init(width: Float(state.size.width), height: Float(state.size.height)),
                                          scale: scale, clearColor: Ink.ground.rgba, streams: [streams.cpu, streams.gpu],
                                          crtEnvelope: CRTMath.frame(for: phase).envelope, screenEffect: effect,
                                          transition: transition,
                                          scrollOffsetY: offset, animationClock: animationClock).image
    }

    @MainActor
    static func renderOverlay(to directory: URL, swiftal: Bool = false, glitch: Bool = false, filename: String? = nil) throws {
        _ = PanelFonts.shared
        var agents = try screen()
        agents.crtEffectEnabled = glitch
        agents.sample?.battery = nil
        var calm = agents
        agents.sample?.sensors?.aneWatts = 1.2
        var laptop = try macBookProScreen()
        laptop.agents = []
        var strip = calm
        strip.overlayOptions.style = .strip
        calm.agents = []
        var warning = calm
        warning.sample?.memory.pressure = "warning"
        warning.sample?.memory.swapUsedBytes = 1_610_612_736
        warning.revision = 4
        var overload = try cyberpsychosisScreen()
        overload.revision = 6
        var accessible = agents
        accessible.menuBarOptions = MenuBarOptions(metrics: MenuBarMetric.allCases)
        let studio = try screen(formFactor: .macStudio)
        let desktop = try screen(formFactor: .iMac)
        var hotStrip = overload
        hotStrip.overlayOptions.style = .strip
        let light = Color(white: 0.95)
        let dark = Ink.ground.color

        func row(_ title: String, _ screen: ScreenSnapshot, background: Color = Ink.surface.color,
                 active: Bool = false, width: CGFloat? = nil, options: DisplayOptions = .init()) throws -> AnyView {
            let presentation = OverlayPresentation(screen: screen, agentActiveRecently: active, options: options)
            let image: CGImage?
            if swiftal {
                let state = SwiftalOverlayState(presentation: presentation, theme: Theme(options: options), availableWidth: width,
                                                sparkPhaseOverride: presentation.sparkPhase)
                image = try SwiftalSnapshot.render(root: SwiftalOverlayHUDView(state: state),
                                                   viewport: state.viewport, clearColor: .clear,
                                                   screenEffect: screen.crtEffectEnabled ? .screen(
                                                       glitch: CRTMath.launchGlitch(progress: glitchProgress),
                                                       time: Float(glitchProgress * CRTMath.launchDuration),
                                                       options: options, curvature: 0) : .off).image
            } else {
                image = nil
            }
            return AnyView(HStack {
                Text(title).font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(background == light ? dark : Ink.muted.color)
                Spacer()
                if let image {
                    Image(decorative: image, scale: 2)
                } else {
                    OverlayHUDView(presentation: presentation, theme: Theme(options: options), fixtureBackdrop: true)
                }
            }
            .padding(.horizontal, 24)
            .frame(width: 584, height: screen.overlayOptions.style == .xray ? 112 : 80)
            .background(background))
        }

        let rows = try glitch ? [
            row("X-RAY / SYNC", agents, background: dark, active: true),
            row("STRIP / SYNC", strip, background: dark)
        ] : [
            row("X-RAY / LIGHT", calm, background: light),
            row("X-RAY / DARK", calm, background: dark),
            row("X-RAY / MACBOOK PRO", laptop),
            row("X-RAY / MAC STUDIO", studio),
            row("X-RAY / IMAC", desktop),
            row("X-RAY / AGENT + ANE", agents, active: true),
            row("X-RAY / WARNING + SWAP", warning, background: dark),
            row("X-RAY / OVERDRIVE", overload),
            row("X-RAY / HIGH CONTRAST", accessible, background: light,
                options: .init(reduceMotion: true, increaseContrast: true, reduceTransparency: true)),
            row("STRIP / COMPACT", strip, background: dark),
            row("STRIP / HOT", hotStrip),
            row("STRIP / 320 PT", hotStrip, width: 320)
        ]
        let sheet = VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { rows[$0] }
        }
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let name = swiftal ? "swiftal-overlay-modes.png" : "overlay-modes.png"
        let file = directory.appendingPathComponent(filename ?? (glitch ? "swiftal-overlay-crt-glitch.png" : name))
        try png.write(to: file, options: .atomic)
        print(file.path)
    }

    @MainActor
    private static func renderMenuBar(to directory: URL) throws {
        let normalSample = try screen().sample
        let warningSample = try screen(warning: true).sample
        let cyberSample = try cyberpsychosisScreen().sample
        var memWarnSample = normalSample
        memWarnSample?.memory.pressure = "warning"
        var missingGPU = normalSample
        missingGPU?.gpu = nil

        struct RowSpec {
            let label: String
            let sample: Snapshot?
            let options: MenuBarOptions
            let activity: Bool
        }

        let specs: [RowSpec] = [
            RowSpec(label: "Default (CPU GPU MEM)", sample: normalSample, options: MenuBarOptions(), activity: false),
            RowSpec(label: "All 5 (CPU GPU MEM DISK NET)", sample: normalSample, options: MenuBarOptions(metrics: MenuBarMetric.allCases), activity: false),
            RowSpec(label: "Agent active", sample: normalSample, options: MenuBarOptions(), activity: true),
            RowSpec(label: "MEM warning", sample: memWarnSample, options: MenuBarOptions(metrics: MenuBarMetric.allCases), activity: false),
            RowSpec(label: "MEM critical + Low disk (OVR)", sample: warningSample, options: MenuBarOptions(metrics: MenuBarMetric.allCases), activity: false),
            RowSpec(label: "Full Cyberpsychosis (OVR 91)", sample: cyberSample, options: MenuBarOptions(metrics: MenuBarMetric.allCases), activity: true),
            RowSpec(label: "Hidden DISK alert (CPU MEM only)", sample: warningSample, options: MenuBarOptions(metrics: [.cpu, .memory]), activity: false),
            RowSpec(label: "All off — Live chip (Normal)", sample: normalSample, options: MenuBarOptions(metrics: []), activity: false),
            RowSpec(label: "All off — Live chip (Critical + Agent)", sample: cyberSample, options: MenuBarOptions(metrics: []), activity: true),
            RowSpec(label: "GPU unavailable", sample: missingGPU, options: MenuBarOptions(metrics: [.cpu, .gpu, .memory, .disk]), activity: false),
        ]

        let sheet = VStack(spacing: 0) {
            ForEach([true, false], id: \.self) { dark in
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 0) {
                    GridRow {
                        Text(dark ? "DARK MENU BAR" : "LIGHT MENU BAR")
                        Text("PIXEL HUD (1X)")
                        Text("PIXEL HUD (2X MAGNIFIED)")
                    }
                    .font(.system(size: 10, weight: .bold)).tracking(1).opacity(0.7)
                    .frame(height: 28)
                    ForEach(specs.indices, id: \.self) { row in
                        let spec = specs[row]
                        let status = StatusPresentation(
                            sample: spec.sample,
                            options: spec.options,
                            glyphs: StatusGlyphs(activity: spec.activity, warning: false),
                            isDarkAppearance: dark
                        )
                        GridRow {
                            Text(spec.label).font(.system(size: 11, weight: .medium))
                            if let image = status.image {
                                Image(nsImage: image)
                                    .renderingMode(image.isTemplate ? .template : .original)
                                Image(nsImage: image)
                                    .interpolation(.none)
                                    .renderingMode(image.isTemplate ? .template : .original)
                                    .resizable()
                                    .frame(width: image.size.width * 2, height: image.size.height * 2)
                            }
                        }
                        .frame(height: 40)
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 14)
                .foregroundStyle(dark ? Color.white : Color.black)
                .background(Color(white: dark ? 0.11 : 0.94))
            }
        }
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let file = directory.appendingPathComponent("menubar-modes.png")
        try png.write(to: file, options: .atomic)
        print(file.path)
    }

    @MainActor
    static func renderDemoFrames(to directory: URL, language: L10n.Language = .en) throws {
        try L10n.withLocale(language.rawValue) { try renderShowcaseDemo(to: directory, language: language) }
    }

    @MainActor
    private static func renderShowcaseDemo(to directory: URL, language: L10n.Language) throws {
        _ = PanelFonts.shared
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for cue in [CyberSoundCue.crtOn, .select, .toggle, .warning, .crtOff] {
            try CyberSynth.wavData(for: cue).write(to: directory.appendingPathComponent("\(cue.rawValue).wav"), options: .atomic)
        }
        // 30 fps × 13.0 s = 390 frames @ 2x Retina (760×1520 px):
        //   0..2:   dark
        //   3..17:  CRT beam ignition + launch glitch + wordmark decode (Mac mini INTERNAL CPU)
        //   18..59: Mac mini INTERNAL (CPU -> GPU, live spinning GPU fan + scanline)
        //   60..67: Smooth 0.26s crossfade INTERNAL -> IMPLANTS (6)
        //   68..141: Ripperdoc Implants Bay (TB5 DOCK -> OPTICS -> STORAGE, I/O Matrix + 5-LED port bar)
        //   142..149: Smooth 0.26s crossfade IMPLANTS -> INTERNAL
        //   150..185: Multi-Mac form factors (MacBook Pro -> Mac Studio)
        //   186..305: 5-stage blazing Cyberpsychosis overheat cascade (CPU -> +GPU -> +MEM/SWAP -> +DISK -> +NET ALL 5 OVR!)
        //             Direction 3: perimeter .ember, forked .arc bolts (+ cross-die bridges), GPU .jitterOutline,
        //             Kiroshi magenta slot ghosts, one EMP .shockwave + rate-limited .impact per escalation edge,
        //             Fury vignette, Blackwall rim, schematic-only tearRect glitch, Sandevistan trail on mode/tab moves
        //   306..371: Smooth GPU scroll down to Process Module (SCAN culprit -> TRACE tree -> ORPHAN danger) & Agents, then scroll back up
        //   372..385: CRT beam collapse + phosphor afterglow
        //   386..389: dark
        func makeState(_ snapshot: ScreenSnapshot, metric: MetricID,
                       anatomyMode: AnatomyMode = .internal,
                       selectedImplant: ImplantSlotID = .dock,
                       implantBlend: Float = 0,
                       processTab: ProcessTab = .scan) -> SwiftalPanelState {
            var st = SwiftalPanelState(data: PanelData(snapshot),
                                       size: CGSize(width: S.panelWidth, height: S.panelHeight),
                                       selectedMetric: metric,
                                       anatomyMode: anatomyMode,
                                       selectedImplant: selectedImplant,
                                       implantBlend: implantBlend,
                                       bezelless: true,
                                       language: language)
            st.processState.tab = processTab
            // Live GPU clock, so the blazing procedural VFX path renders (pinned states use static CPU arcs).
            if processTab == .trace, let tree = snapshot.tree, let node = tree.nodes[4821] {
                st.processState.reveal(4821, token: node.startToken, in: tree)
            }
            return st
        }

        var mini = try screen(formFactor: .macMini, chipName: "Apple M4 Pro", modelIdentifier: "Mac16,11")
        mini.sample?.battery = nil
        var procBase = try processScreen()
        procBase.sample?.battery = nil
        let mbp = try macBookProScreen()
        var studio = try screen(formFactor: .macStudio, chipName: "Apple M4 Max", modelIdentifier: "Mac16,9")
        studio.sample?.battery = nil

        // 5-stage sequential overheat & overload cascade on Mac mini: CPU -> GPU -> MEM -> DISK -> NET
        var cascade1 = procBase
        cascade1.sample?.cpu.usagePercent = 96.4
        cascade1.sample?.thermalState = "critical"
        cascade1.sample?.sensors?.cpuTempCelsius = 99.4
        cascade1.sample?.sensors?.systemWatts = 58.0
        cascade1.sample?.sensors?.fans[0].rpm = 3800

        var cascade2 = cascade1
        cascade2.sample?.gpu?.usagePercent = 95.8
        cascade2.sample?.sensors?.gpuTempCelsius = 96.2
        cascade2.sample?.sensors?.systemWatts = 79.0
        cascade2.sample?.sensors?.fans[0].rpm = 4600

        var cascade3 = cascade2
        cascade3.sample?.memory.usedBytes = 32_298_154_065 // 94%
        cascade3.sample?.memory.swapUsedBytes = 2_147_483_648 // 2.0 GB swap
        cascade3.sample?.memory.pressure = "critical"

        var cascade4 = cascade3
        cascade4.sample?.disk?.availableBytes = 4_294_967_296 // 4.0 GiB
        cascade4.sample?.sensors?.ssdTempCelsius = 74.5

        var cascade5 = cascade4
        cascade5.sample?.network.receivedBytesPerSecond = 960_000_000 // 960 MB/s
        cascade5.sample?.network.sentBytesPerSecond = 180_000_000     // 180 MB/s
        cascade5.sample?.sensors?.systemWatts = 94.0
        cascade5.sample?.sensors?.fans[0].rpm = 5150

        let totalFrames = 390
        for i in 0..<totalFrames {
            try autoreleasepool {
                let clock = Double(i) / 30.0
                let phase: CRTPhase
                var scrollY: Float = 0
                var state: SwiftalPanelState
                var glitch: Float = 0

                switch i {
                case 0..<3:
                    phase = .off
                    state = makeState(mini, metric: .cpu)
                case 3..<18:
                    phase = .turningOn(progress: Double(i - 3) / 14.0)
                    state = makeState(mini, metric: .cpu)
                    state.pinnedBoot = Double(i - 3) / 30.0
                    glitch = CRTMath.launchGlitch(progress: Double(i - 3) / 15.0)
                case 18..<39:
                    phase = .on
                    state = makeState(mini, metric: .cpu)
                    if i < 25 { glitch = CRTMath.launchGlitch(progress: Double(i - 3) / 22.0) }
                case 39..<60:
                    phase = .on
                    state = makeState(mini, metric: .gpu)
                case 60..<68:
                    phase = .on
                    let u = Float(i - 60) / 7.0
                    let blend = 1 - pow(1 - u, 3)
                    state = makeState(mini, metric: .cpu, anatomyMode: .implants, selectedImplant: .dock, implantBlend: blend)
                case 68..<93:
                    phase = .on
                    state = makeState(mini, metric: .cpu, anatomyMode: .implants, selectedImplant: .dock, implantBlend: 1)
                case 93..<118:
                    phase = .on
                    state = makeState(mini, metric: .gpu, anatomyMode: .implants, selectedImplant: .optics, implantBlend: 1)
                case 118..<142:
                    phase = .on
                    state = makeState(mini, metric: .memory, anatomyMode: .implants, selectedImplant: .storage, implantBlend: 1)
                case 142..<150:
                    phase = .on
                    let u = Float(i - 142) / 7.0
                    let blend = 1 - (1 - pow(1 - u, 3))
                    state = makeState(mini, metric: .cpu, anatomyMode: .internal, selectedImplant: .storage, implantBlend: blend)
                case 150..<168:
                    phase = .on
                    state = makeState(mbp, metric: .cpu)
                case 168..<186:
                    phase = .on
                    state = makeState(studio, metric: .gpu)
                case 186..<208:
                    phase = .on
                    state = makeState(cascade1, metric: .cpu)
                case 208..<230:
                    phase = .on
                    state = makeState(cascade2, metric: .gpu)
                case 230..<252:
                    phase = .on
                    state = makeState(cascade3, metric: .memory)
                    if i % 15 < 3 { glitch = 0.22 }
                case 252..<274:
                    phase = .on
                    state = makeState(cascade4, metric: .disk)
                    if i % 13 < 3 { glitch = 0.28 }
                case 274..<306:
                    phase = .on
                    state = makeState(cascade5, metric: .network)
                    if i % 9 < 3 { glitch = 0.36 }
                case 306..<372:
                    phase = .on
                    let sub = i - 306
                    let tab: ProcessTab = sub < 28 ? .scan : sub < 50 ? .trace : .orphan
                    state = makeState(cascade5, metric: .cpu, processTab: tab)
                    if sub < 14 {
                        let u = Float(sub) / 14.0
                        scrollY = 340 * (u < 0.5 ? 2 * u * u : 1 - pow(-2 * u + 2, 2) / 2)
                    } else if sub < 56 {
                        scrollY = 340
                    } else {
                        let u = Float(sub - 56) / 15.0
                        scrollY = 340 * (1 - (u < 0.5 ? 2 * u * u : 1 - pow(-2 * u + 2, 2) / 2))
                    }
                    if i % 15 < 2 { glitch = 0.18 }
                case 372..<386:
                    phase = .turningOff(progress: Double(i - 372) / 13.0)
                    state = makeState(cascade5, metric: .network)
                default:
                    phase = .off
                    state = makeState(cascade5, metric: .network)
                }

                // Direction 3: escalation edges stamp a one-shot EMP shockwave and a 0.25 s impact flash
                // (stages are 22 frames ≈ 0.73 s apart; only 186 and 252, 2.2 s apart, may flash: ≤ 1 per 2 s).
                var impact: CRTTransition?
                var sandevistan: Float = 0
                let stageStarts = [186, 208, 230, 252, 274]
                if let start = stageStarts.last(where: { $0 <= i }), i < 306 {
                    let epoch = Double(start) / 30.0
                    state.transitions.empEpoch = epoch
                    if [186, 252].contains(start), clock - epoch < CRTMath.impactDuration {
                        impact = CRTTransition(kind: .impact,
                                               timeline: GPUTimeline(startTime: epoch, duration: Float(CRTMath.impactDuration)))
                    }
                    let t = Float(i - start) / 7.5
                    if t < 1 { sandevistan = CRTScreenEffect.sandevistanPeak * sin(t * .pi) }
                }
                // Sandevistan hue trail on the INTERNAL <-> IMPLANTS morphs and the process tab switches.
                if (60..<68).contains(i) || (142..<150).contains(i) {
                    let u = Float((i - 60) % 82) / 7.0
                    sandevistan = CRTScreenEffect.sandevistanPeak * sin(min(1, u) * .pi)
                }
                if (306..<372).contains(i) {
                    let sub = i - 306
                    for edge in [28, 50] where (edge..<edge + 6).contains(sub) {
                        let u = Float(sub - edge) / 5.0
                        state.transitions.processTabPosition = Float(edge == 28 ? 0 : 1) + min(1, u)
                        state.transitions.processTabReveal = min(1, u)
                        sandevistan = CRTScreenEffect.sandevistanPeak * sin(min(1, u) * .pi)
                    }
                }
                // Selection pulse along the leader when the inspected metric changes.
                for edge in [39, 208, 230, 252, 274] where (edge..<edge + 6).contains(i) {
                    state.transitions.selectionPulse = Float(i - edge) / 6.0
                    state.transitions.inspectorTransition = Float(i - edge) / 6.0
                    state.transitions.inspectorColor = Ink.cyan.rgba
                }

                // Drive live GPU fan rotors smoothly from the continuous animation clock.
                let layout = MacAnatomyLayout(state.data.screen.hardware.formFactor)
                let readings = state.readings
                state.fanRotors = layout.fans.indices.map { idx in
                    GPURotor(rate: Float(readings.rotorRate(at: idx)))
                }

                var screenEffect = CRTScreenEffect.screen(glitch: glitch, time: Float(clock), options: .init())
                if case .on = phase, CRTStrainBand(state.data.strain) > .calm {
                    // Localized Direction 3 CRT: the tear stays inside the schematic, never over digits.
                    let probe = SwiftalEngine(root: SwiftalMainPanelView(state: state, streams: .init(state.data.screen)),
                                              viewport: .init(width: Float(state.size.width), height: Float(state.size.height)))
                    let tear = PanelHost.schematicTearRect(scene: probe.buildSceneSync(), size: state.size,
                                                           scrollOffset: scrollY)
                    screenEffect = .panel(options: .init(), launching: false, overdrive: true,
                                          strain: state.data.strain, tearRect: tear, sandevistan: sandevistan)
                    screenEffect.time = Float(clock)
                } else if sandevistan > 0 {
                    screenEffect.sandevistan = sandevistan
                    screenEffect.clockDriven = true
                }
                let cg = try renderPanel(state, phase: phase, effect: screenEffect,
                                         offset: scrollY, animationClock: clock, scale: 2, transition: impact)
                guard let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let name = String(format: "frame_%04d.png", i)
                try png.write(to: directory.appendingPathComponent(name), options: .atomic)
            }
        }
    }

}

// Count actual AppKit layout calls, independently of the 2x image renders.
@MainActor
private struct OverlayBenchmarkStage: View {
    @ObservedObject var controller: CRTController
    let hud: OverlayHUDView

    var body: some View {
        CRTStageView(frame: controller.frame, backdrop: nil) { hud }
    }
}

@MainActor
private final class BenchmarkHostingView: NSHostingView<OverlayBenchmarkStage> {
    private(set) var passes = 0
    override func layout() {
        passes += 1
        super.layout()
    }
}

extension PanelFixtures {
    @MainActor static func benchmarkOverlay() async throws {
        _ = PanelFonts.shared
        var normal = try screen()
        normal.sample?.battery = nil
        normal.agents = []
        var busy = try screen(formFactor: .macStudio)
        busy.sample?.sensors?.aneWatts = 1.2
        busy.sample?.memory.swapUsedBytes = 1_610_612_736
        busy.sample?.cpu.usagePercent = 68
        var warning = try macBookProScreen()
        warning.sample?.memory.pressure = "warning"
        let samples = [normal, busy, warning, try cyberpsychosisScreen()]
        let states = (0..<60).map { i -> SwiftalOverlayState in
            var sample = samples[i % 4]
            sample.revision = UInt64(i)
            sample.overlayOptions.style = (i / 4).isMultiple(of: 2) ? .xray : .strip
            let p = OverlayPresentation(screen: sample, agentActiveRecently: i % 4 == 1, options: .init())
            return SwiftalOverlayState(presentation: p, theme: Theme(), sparkPhaseOverride: p.sparkPhase)
        }

        let signal = Signal(states[0])
        let metal = try SwiftalHostView(clearColor: .clear, context: SwiftalMetalContext.shared()) { SwiftalOverlayHUDView(state: signal.value) }
        enum BenchmarkError: Error { case invalidLayout(Int), emptyMetalFrame, invalidSwiftUIImage }
        let controller = CRTController(now: { 0 })
        func stage(_ state: SwiftalOverlayState) -> OverlayBenchmarkStage {
            let hud = OverlayHUDView(presentation: state.presentation, theme: state.theme, fixtureBackdrop: false)
            return OverlayBenchmarkStage(controller: controller, hud: hud)
        }
        let host = BenchmarkHostingView(rootView: stage(states[0]))
        host.sizingOptions = []

        struct Times {
            var count = 0
            var submit = 0.0, layout = 0.0, encode = 0.0, gpu = 0.0, swiftUI = 0.0
            var metalPasses = 0, hostPasses = 0

            func printRows(_ name: String) {
                func mean(_ ms: Double) -> String {
                    String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), ms / Double(count))
                }
                print("| \(name) | Swiftal | \(count) | \(mean(submit)) | \(mean(layout)) | \(mean(encode)) | \(mean(gpu)) | \(metalPasses) |")
                print("| \(name) | SwiftUI | \(count) | \(mean(swiftUI)) | — | — | — | \(hostPasses) |")
            }
        }

        func frame(_ state: SwiftalOverlayState, phase: CRTPhase? = nil, into times: inout Times) async throws {
            let size = state.presentation.estimatedSize()
            let before = metal.engine.layoutPassCount
            let start = CACurrentMediaTime()
            if let phase {
                metal.setCRTEnvelope(CRTMath.frame(for: phase).envelope)
            } else {
                metal.engine.withBatchedUpdates {
                    if metal.engine.viewport != state.viewport { metal.engine.setViewport(state.viewport, scale: 2) }
                    signal.value = state
                }
            }
            times.submit += (CACurrentMediaTime() - start) * 1000
            await metal.engine.waitUntilIdle()
            let passes = metal.engine.layoutPassCount - before
            guard passes == (phase == nil ? 1 : 0), let scene = metal.engine.latestScene,
                  scene.viewport == state.viewport, scene.scale == 2 else { throw BenchmarkError.invalidLayout(passes) }
            times.metalPasses += passes
            if passes > 0 { times.layout += scene.layoutDurationUs / 1000 }
            let metrics = try metal.metalView.renderer.measureSubmittedFrame()
            guard metrics.glyphCount > 0, metrics.primitiveCount > 0 else { throw BenchmarkError.emptyMetalFrame }
            times.encode += metrics.cpuEncodeMS
            times.gpu += metrics.gpuMS

            let prior = host.passes
            let begin = CACurrentMediaTime()
            try autoreleasepool {
                switch phase {
                case .turningOn(let progress): controller.tick(progress * CRTMath.turnOnDuration)
                case .turningOff(let progress): controller.tick(progress * CRTMath.turnOffDuration)
                default:
                    host.frame.size = size
                    host.rootView = stage(state)
                }
                host.layoutSubtreeIfNeeded()
                let renderer = ImageRenderer(content: host.rootView)
                renderer.scale = 2
                guard let image = renderer.cgImage, image.width == Int(size.width * 2),
                      image.height == Int(size.height * 2) else { throw BenchmarkError.invalidSwiftUIImage }
            }
            times.swiftUI += (CACurrentMediaTime() - begin) * 1000
            times.hostPasses += host.passes - prior
            times.count += 1
        }

        var warm = Times(), updates = Times(), transitions = Times()
        await metal.engine.waitUntilIdle()
        for state in states.prefix(8) { try await frame(state, into: &warm) }
        for state in states { try await frame(state, into: &updates) }
        for (state, frames, opening) in [(states[3], 17, true), (states[7], 13, false)] {
            try await frame(state, into: &warm)
            if opening { controller.playTurnOn() } else { controller.playTurnOff {} }
            for i in 1...frames {
                let p = Double(i) / Double(frames)
                try await frame(state, phase: opening ? .turningOn(progress: p) : .turningOff(progress: p),
                                into: &transitions)
            }
        }
        // Steady-state zero-layout GPU fan animation (1 scene submit + 60 GPU-only frames).
        var rotorState = states[0]
        rotorState.fanRotors = [GPURotor().rebased(rate: -0.45, at: 0)]
        metal.engine.withBatchedUpdates {
            if metal.engine.viewport != rotorState.viewport { metal.engine.setViewport(rotorState.viewport, scale: 2) }
            signal.value = rotorState
        }
        await metal.engine.waitUntilIdle()
        for i in 0..<3 { _ = try metal.metalView.renderer.measureSubmittedFrame(animationClock: Double(i) / 60.0) }
        let snapBefore = metal.performanceSnapshot()
        let gpuBeforePasses = metal.engine.layoutPassCount
        var gpuEncode = 0.0, gpuTime = 0.0
        for i in 1...60 {
            let m = try metal.metalView.renderer.measureSubmittedFrame(animationClock: Double(i) / 60.0)
            guard m.animatedPrimitiveCount > 0, m.glyphCount > 0 else { throw BenchmarkError.emptyMetalFrame }
            gpuEncode += m.cpuEncodeMS
            gpuTime += m.gpuMS
        }
        let snapAfter = metal.performanceSnapshot()
        let gpuPasses = metal.engine.layoutPassCount - gpuBeforePasses
        let gpuDelta = SwiftalPerformanceDelta.between(snapBefore, snapAfter)

        print("| Workload | Renderer | Frames | Main ms/frame | BG layout ms/frame | Encode ms/frame | GPU ms/frame | Layout passes |")
        print("|---|---|---:|---:|---:|---:|---:|---:|")
        updates.printRows("HUD")
        transitions.printRows("CRT")
        let gpuEncodeStr = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), gpuEncode / 60)
        let gpuTimeStr = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), gpuTime / 60)
        print("| GPU-Motion | Swiftal | 60 | 0.0000 | 0.0000 | \(gpuEncodeStr) | \(gpuTimeStr) | \(gpuPasses) |")
        print("Swiftal observability: \(gpuDelta.summary)")
    }
}

// Used only by the SwiftUI overlay comparison fixtures and benchmark.
extension OverlayHUDView {
    struct MacSchematicCanvas: View {
        let layout: MacAnatomyLayout
        let readings: CutawayReadings
        let selection: MetricID?
        var miniature: Bool = false
        let options: DisplayOptions

        var body: some View {
            Canvas { context, size in
                let board = layout.board(in: size)
                let transform = layout.transform(in: size)
                chassis(&context, board)
                if readings.swapActive { swapBus(&context, transform) }
                for fan in layout.fans { blower(&context, fan.applying(transform)) }
                for id in MetricID.allCases {
                    guard let metric = readings.components[id], let bank = layout.components[id] else { continue }
                    for (index, rect) in bank.enumerated() {
                        package(&context, rect.applying(transform), id, metric, stencil: index == 0)
                    }
                }
                guard !miniature else { return }
                for id in MetricID.left + MetricID.right {
                    guard let metric = readings.components[id] else { continue }
                    var points = layout.leader(id, in: size)
                    // A critical component shorts its trace: the kink is static, its spark node animates.
                    if readings.faults[id] == .critical, let kinked = SparkGeometry.kink(points) { points = kinked.points }
                    leader(&context, points, ink: id.ink(metric, readings.faults[id] ?? .none), active: selection == id)
                }
            }
        }

        private func chassis(_ context: inout GraphicsContext, _ board: CGRect) {
            let edge = options.increaseContrast ? Ink.text.color : Ink.blue.color
            let wire = edge.opacity(0.52)
            let radius: CGFloat = [.macMini, .macStudio].contains(layout.factor) ? board.width * 0.15 : 4
            let shell = Path(roundedRect: board, cornerRadius: radius)
            context.fill(shell, with: .color(Ink.surface.color.opacity(miniature && options.gutterEffects ? 0.52 : 1)))
            context.stroke(shell, with: .color(edge), lineWidth: options.increaseContrast ? 2 : 1)
            context.stroke(Path(roundedRect: board.insetBy(dx: 3, dy: 3), cornerRadius: max(1, radius - 2)),
                           with: .color(wire), lineWidth: 0.6)
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: board.minX + x * board.width, y: board.minY + y * board.height,
                       width: w * board.width, height: h * board.height)
            }
            var traces = Path()
            for i in 0..<5 {
                let d = CGFloat(i) * 0.025
                traces.move(to: rect(0.09 + d, 0.17, 0, 0).origin)
                traces.addLine(to: rect(0.09 + d, 0.38 - d, 0, 0).origin)
                traces.addLine(to: rect(0.42 + d, 0.71 - d, 0, 0).origin)
                traces.addLine(to: rect(0.88, 0.71 - d, 0, 0).origin)
                traces.addRect(rect(0.78, 0.09 + d, 0.09, 0.01))
            }
            for x in [0.08, 0.92] {
                for y in [0.08, 0.92] {
                    traces.addEllipse(in: rect(x, y, 0, 0).insetBy(dx: -1.5, dy: -1.5))
                }
            }
            context.stroke(traces, with: .color(wire), lineWidth: 0.65)
            switch layout.factor {
            case .macBookAir, .macBookPro:
                context.fill(Path(rect(0.15, -0.04, 0.7, 0.04)), with: .color(edge))
                if layout.factor == .macBookAir {
                    context.fill(Path(rect(0.18, 0.06, 0.75, 0.30)), with: .color(Ink.track.color))
                } else {
                    let pipe = Path(roundedRect: rect(0.13, 0.07, 0.74, 0.18), cornerRadius: 5)
                    context.stroke(pipe, with: .color(Ink.amber.color), lineWidth: 2)
                }
            case .iMac:
                let display = Path(rect(0.04, 0.04, 0.92, 0.49))
                context.fill(display, with: .color(Ink.ground.color))
                context.stroke(display, with: .color(wire))
                context.stroke(Path(rect(0.4, 1, 0.2, 0.12)), with: .color(edge))
                context.fill(Path(rect(0.32, 1.12, 0.36, 0.02)), with: .color(edge))
            case .macPro:
                for x in [0.09, 0.76] {
                    context.stroke(Path(rect(x, -0.05, 0.15, 0.05)), with: .color(edge), lineWidth: 2)
                    context.fill(Path(rect(x, 1, 0.15, 0.04)), with: .color(edge))
                }
                for index in 0..<5 {
                    context.stroke(Path(rect(0.43, 0.56 + CGFloat(index) * 0.045, 0.42, 0.02)), with: .color(wire))
                }
            default: break
            }
            let soc = layout.components[.cpu]![0].union(layout.components[.gpu]![0])
            let frame = rect(soc.minX, soc.minY, soc.width, soc.height).insetBy(dx: -1.5, dy: -1.5)
            context.stroke(Path(frame), with: .color(Ink.text.color.opacity(0.8)), lineWidth: 0.6)
        }

        private func swapBus(_ context: inout GraphicsContext, _ transform: CGAffineTransform) {
            let mem = layout.components[.memory]![0].applying(transform)
            let disk = layout.components[.disk]![0].applying(transform)
            let start = CGPoint(x: mem.midX, y: mem.midY)
            let end = CGPoint(x: disk.midX, y: disk.midY)
            let bend = disk.minY > mem.maxY ? max(mem.maxY + 3, disk.minY - 4) : min(mem.minY, disk.minY) - 4
            var bus = Path()
            bus.addLines([start, CGPoint(x: start.x, y: bend), CGPoint(x: end.x, y: bend), end])
            let light = GraphicsContext.Shading.linearGradient(Gradient(colors: [Ink.magenta.color, Ink.amber.color]),
                                                               startPoint: start, endPoint: end)
            if options.gutterEffects {
                var glow = context
                glow.addFilter(.blur(radius: 2))
                glow.stroke(bus, with: light, lineWidth: 5)
            }
            context.stroke(bus, with: light, lineWidth: 2)
        }

        private func blower(_ context: inout GraphicsContext, _ box: CGRect) {
            var fan = context
            fan.translateBy(x: box.midX, y: box.midY)
            let r = min(box.width, box.height) / 2
            func ring(_ radius: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))
            }
            fan.fill(ring(r), with: .color(Ink.ground.color))
            let speed = readings.fanFraction ?? 0
            let heat: Ink
            switch readings.thermalState {
            case "critical": heat = .danger
            case "serious", "fair": heat = .amber
            default: heat = .cyan
            }
            let light = Ink.muted.rgb.toward(heat.rgb, by: 0.3 + speed * 0.7).color
            if speed > 0 && options.gutterEffects {
                fan.addFilter(.shadow(color: heat.color.opacity(speed), radius: 2))
            }
            fan.stroke(ring(r), with: .color(light), lineWidth: 1 + speed * 1.5)
            fan.stroke(ring(r * 0.82), with: .color(light.opacity(0.6)))
            fan.stroke(ring(r * 0.22), with: .color(Ink.cyan.color))
            var vane = Path()
            vane.move(to: CGPoint(x: r * 0.28, y: 0))
            vane.addQuadCurve(to: CGPoint(x: r * 0.74, y: r * 0.42),
                              control: CGPoint(x: r * 0.68, y: 0))
            fan.rotate(by: .degrees(Double(readings.bladeStep) * 3))
            for _ in 0..<19 {
                fan.stroke(vane, with: .color(light), lineWidth: miniature ? 1.3 : 0.85)
                fan.rotate(by: .degrees(360 / 19))
            }
        }

        private func package(_ context: inout GraphicsContext, _ rect: CGRect, _ id: MetricID,
                             _ metric: MetricDisplay, stencil: Bool) {
            let active = id == selection
            let fault = readings.faults[id] ?? .none
            let ink = id.ink(metric, fault).color
            let outline = options.increaseContrast && metric.available && fault != .critical ? Ink.text.color : ink
            let shape = Path(roundedRect: rect, cornerRadius: 1)
            let level = max(0, min(1, metric.fraction ?? 0))
            context.fill(shape, with: .color(Ink.ground.color))
            let busy = id == .disk && readings.diskThroughputActive
            if (active || busy || (miniature && level > 0)) && options.gutterEffects {
                var glow = context
                glow.addFilter(.blur(radius: 3))
                glow.stroke(shape, with: .color(ink), lineWidth: 3)
            }
            context.fill(shape, with: .color(ink.opacity(0.09 + level * (miniature ? 0.48 : 0.21))))
            context.stroke(shape, with: .color(outline),
                           style: StrokeStyle(lineWidth: active || options.increaseContrast || miniature || fault == .critical ? 2 : 1,
                                              dash: metric.available ? [] : [2, 2]))
            if active {
                var ticks = Path()
                for x: CGFloat in [-1, 1] {
                    for y: CGFloat in [-1, 1] {
                        let p = CGPoint(x: rect.midX + x * (rect.width / 2 + 2), y: rect.midY + y * (rect.height / 2 + 2))
                        ticks.move(to: CGPoint(x: p.x - x * 3, y: p.y))
                        ticks.addLine(to: p)
                        ticks.addLine(to: CGPoint(x: p.x, y: p.y - y * 3))
                    }
                }
                context.stroke(ticks, with: .color(Ink.text.color), lineWidth: 1.3)
            }
            guard stencil else {
                let cap = CGRect(x: rect.minX + 2, y: rect.minY + 2, width: max(1, rect.width - 4), height: 2)
                context.fill(Path(cap), with: .color(ink.opacity(0.65)))
                return
            }
            switch id {
            case .cpu:
                if let p = readings.pCorePercent, let e = readings.eCorePercent {
                    let split = rect.divided(atDistance: rect.width * 0.58, from: .minXEdge)
                    for (box, value, tag, color) in [(split.slice, p, "P", ink), (split.remainder, e, "E", Ink.cyan.color)] {
                        let die = box.insetBy(dx: 0.8, dy: 0.8)
                        context.fill(Path(die), with: .color(Ink.ground.color))
                        let intensity = 0.2 + min(1, value / 100) * 0.65
                        context.fill(Path(die), with: .color(color.opacity(intensity)))
                        stencilText(&context, tag, die, dark: value >= 60 && options.gutterEffects)
                    }
                } else {
                    stencilText(&context, "CPU", rect)
                }
            case .gpu:
                let (ane, gpu) = rect.divided(atDistance: rect.width * 0.36, from: .maxXEdge)
                let block = Path(ane.insetBy(dx: 0.7, dy: 0.7))
                var neural = context
                if readings.aneActive && options.gutterEffects {
                    neural.addFilter(.shadow(color: Ink.magenta.color, radius: 3))
                }
                neural.fill(block, with: .color(readings.aneActive ? Ink.magenta.color : Ink.track.color))
                neural.stroke(block, with: .color(readings.aneActive ? .white : Ink.muted.color), lineWidth: 0.8)
                stencilText(&context, "ANE", ane, dark: readings.aneActive)
                stencilText(&context, "GPU", gpu)
            case .network:
                let horizontal = rect.width > rect.height
                let count = min(6, max(1, Int(max(rect.width, rect.height) / 5)))
                var leds = context
                if options.gutterEffects { leds.addFilter(.shadow(color: ink, radius: 1.5)) }
                for i in 0..<count {
                    let t = (CGFloat(i) + 0.5) / CGFloat(count)
                    let point = CGPoint(x: horizontal ? rect.minX + t * rect.width : rect.midX,
                                        y: horizontal ? rect.midY : rect.minY + t * rect.height)
                    let dot = CGRect(origin: point, size: .zero).insetBy(dx: -1.6, dy: -1.6)
                    leds.fill(Path(ellipseIn: dot), with: .color(i < readings.activePorts ? ink : Ink.track.color))
                }
            case .disk: stencilText(&context, "SSD", rect)
            case .memory: stencilText(&context, "MEM", rect)
            case .battery: stencilText(&context, readings.hasBattery ? "BAT" : "PWR", rect)
            }
        }

        private func stencilText(_ context: inout GraphicsContext, _ tag: String, _ rect: CGRect, dark: Bool = false) {
            guard !miniature else { return }
            var lettering = context
            lettering.translateBy(x: rect.midX, y: rect.midY)
            if tag.count > 1 && rect.height > rect.width { lettering.rotate(by: .degrees(-90)) }
            let size = min(7, min(rect.width, rect.height) - 1, (max(rect.width, rect.height) - 1) / (0.64 * CGFloat(tag.count)))
            guard size >= 4.5 else { return }
            let text = Text(verbatim: tag).font(.system(size: size, weight: .bold, design: .monospaced))
                .foregroundColor(dark ? Ink.ground.color : Ink.text.color)
            lettering.draw(text, at: .zero)
        }

        private func leader(_ context: inout GraphicsContext, _ points: [CGPoint], ink: Ink, active: Bool) {
            guard let end = points.last else { return }
            var path = Path()
            path.addLines(points)
            context.stroke(path, with: .color(Ink.ground.color), lineWidth: 3)
            context.stroke(path, with: .color(ink.color), lineWidth: active ? 2 : 1)
            let dot = Path(ellipseIn: CGRect(origin: end, size: .zero).insetBy(dx: -2, dy: -2))
            context.fill(dot, with: .color(ink.color))
            context.stroke(dot, with: .color(Ink.ground.color))
        }
    }

    /// Electric arcs, hot particles, chromatic ghosts and short-circuit nodes over stressed components.
    struct SparkCanvas: View {
        let layout: MacAnatomyLayout
        let readings: CutawayReadings
        var miniature: Bool = false
        let phase: Double
        let options: DisplayOptions

        var body: some View {
            Canvas { context, size in
                let transform = layout.transform(in: size)
                let step = SparkGeometry.step(phase)
                for id in MetricID.allCases {
                    guard let fault = readings.faults[id], let bank = layout.components[id] else { continue }
                    for (index, unit) in bank.enumerated() {
                        let rect = unit.applying(transform)
                        if !options.reduceMotion, !options.increaseContrast {
                            let offset = FX.chromaticOffset * ((step + index) % 2 == 0 ? 1 : -1)
                            let outline = Path(roundedRect: rect, cornerRadius: 1)
                            context.stroke(outline.offsetBy(dx: offset, dy: 0), with: .color(Ink.cyan.color.opacity(0.6)), lineWidth: 0.8)
                            context.stroke(outline.offsetBy(dx: -offset, dy: 0), with: .color(Ink.danger.color.opacity(0.6)), lineWidth: 0.8)
                        }
                        let sparks = SparkGeometry(rect: rect, fault: fault, phase: phase, seed: id.seed * 16 + index)
                        for (k, arc) in sparks.arcs.enumerated() { bolt(&context, arc, fault: fault, index: k) }
                        for (j, dash) in sparks.dashes.enumerated() {
                            var path = Path()
                            path.move(to: dash.from)
                            path.addLine(to: dash.to)
                            let ink: Ink = options.increaseContrast ? .text
                                : fault == .warning ? .yellow : [Ink.text, .danger, .cyan][j % 3]
                            context.stroke(path, with: .color(ink.color), lineWidth: FX.sparkDash)
                        }
                    }
                    if !miniature, fault == .critical, let kink = SparkGeometry.kink(layout.leader(id, in: size)) {
                        node(&context, kink.node, rays: SparkGeometry.node(at: kink.node, phase: phase, seed: id.seed))
                    }
                }
            }
        }

        private func bolt(_ context: inout GraphicsContext, _ points: [CGPoint], fault: ComponentFault, index: Int) {
            var path = Path()
            path.addLines(points)
            let style = StrokeStyle(lineWidth: FX.sparkStroke, lineCap: .round, lineJoin: .miter)
            if options.increaseContrast {
                context.stroke(path, with: .color(Ink.text.color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                return
            }
            let ink: Ink = fault == .warning ? .amber : [Ink.cyan, .danger, .text][index % 3]
            if options.gutterEffects {
                var glow = context
                glow.addFilter(.blur(radius: FX.sparkGlowRadius))
                glow.stroke(path, with: .color(ink.color.opacity(0.9)), lineWidth: FX.sparkGlowStroke)
            }
            context.stroke(path, with: .color(ink.color), style: style)
            context.stroke(path, with: .color(.white.opacity(0.95)), lineWidth: FX.sparkCore)
        }

        private func node(_ context: inout GraphicsContext, _ center: CGPoint, rays: [SparkGeometry.Dash]) {
            let dot = Path(ellipseIn: CGRect(x: center.x - 1.6, y: center.y - 1.6, width: 3.2, height: 3.2))
            if options.gutterEffects {
                var glow = context
                glow.addFilter(.blur(radius: FX.sparkGlowRadius))
                glow.fill(Path(ellipseIn: CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7)),
                          with: .color(Ink.danger.color))
            }
            var lines = Path()
            for ray in rays {
                lines.move(to: ray.from)
                lines.addLine(to: ray.to)
            }
            context.stroke(lines, with: .color(Ink.text.color), lineWidth: 1)
            context.fill(dot, with: .color(Ink.text.color))
        }
    }
}
