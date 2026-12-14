import AppKit
@_spi(Fixtures) import StatsCore
import SwiftUI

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
            {"pid": 1, "name": "프로세스 이름이 긴 Fixture", "cpuPercent": 132.5, "memoryBytes": 976000000},
            {"pid": 2, "name": "WindowServer", "cpuPercent": 12.3, "memoryBytes": 561000000},
            {"pid": 3, "name": "AIStatsMenu", "cpuPercent": 5.0, "memoryBytes": 120000000}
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
            agents: [
                .init(name: "Claude Code", pid: 1, client: "claude-code", connectedAt: now, lastSeen: now),
                .init(name: "Codex", pid: 2, client: "codex", connectedAt: now, lastSeen: now),
                .init(name: "테스트 클라이언트", pid: 3, client: nil, connectedAt: now, lastSeen: now),
            ],
            recentCalls: [
                .init(date: now, agent: "claude-code", tool: "diagnose_system"),
                .init(date: now.addingTimeInterval(-5), agent: "codex", tool: "get_system_stats"),
            ],
            registrations: [
                .claudeCode: .init(state: .installed),
                .codex: .init(state: .pathUpdateNeeded(registered: "/fixtures/previous/aistats")),
                .antigravity: .init(state: .notInstalled),
                .claudeDesktop: .init(state: .nameConflict(registered: "command=/fixtures/foreign args=[] env={TOKEN: …}"),
                                      fingerprint: "0123456789ab"),
                .cursor: .init(state: .checkFailed("fixture diagnostic"), message: "설정을 읽지 못해 바꾸지 않았습니다",
                               messageIsError: true, messageDetail: "fixture diagnostic"),
            ]
        )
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
         {"pid": 3, "name": "AIStatsMenu", "cpuPercent": 5.0, "memoryBytes": 120000000}]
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
            P(pid: 401, ppid: 400, name: "aistats", started: at(6900), cpuPercent: 0.4, memoryBytes: 18 * mib),
            P(pid: 4821, ppid: 400, name: "node", started: at(3600), cpuPercent: 132.5, memoryBytes: 1229 * mib, diskBytesPerSecond: 2_400_000),
            P(pid: 4822, ppid: 4821, name: "esbuild", started: at(3500), cpuPercent: 6.2, memoryBytes: 82 * mib),
            P(pid: 500, ppid: 311, name: "codex", started: at(6000), cpuPercent: 3.0, memoryBytes: 260 * mib),
            P(pid: 501, ppid: 500, name: "aistats", started: at(5900), cpuPercent: 0.2, memoryBytes: 17 * mib),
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
            .init(pid: 7311, name: "node", message: "SIGTERM을 보내는 중…", isError: false),
            .init(pid: 7002, name: "python3", message: OrphanTermination.Outcome.stillRunning.message, isError: true),
        ]
        return snapshot
    }

    /// Scrolls the process fixtures so the module starts near the top of the viewport.
    static let processOffset: CGFloat = 412

    /// Spark phase pinned for fault fixtures, so their arcs are the same in every render.
    static let sparkPhase = 0.37

    @MainActor
    static func render(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try renderMenuBar(to: directory)
        try renderOverlay(to: directory)
        let fixtures: [(name: String, warning: Bool, width: CGFloat, frame: Double?, options: DisplayOptions)] = [
            ("normal", false, S.panelWidth, nil, .init()),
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
        let offsets: [String: CGFloat] = [
            "narrow-actions": 540,
            "processes-scan": processOffset, "processes-trace": processOffset,
            "processes-orphans": processOffset, "processes-narrow-accessible": processOffset,
            "processes-narrow-orphans": processOffset,
        ]
        for fixture in fixtures {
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
            let expanded = fixture.name.hasPrefix("menubar-expanded")
            if expanded {
                snapshot.menuBarOptions.metrics = MenuBarMetric.allCases
                snapshot.overlayOptions.isEnabled = true
            }
            let data = PanelData(snapshot)
            let exposure = Exposure()
            let clock = AnimationClock(time: { 0 })
            let host = HostMotion(host: "fixture", clock: clock)
            host.settings(fixture.options)
            if fixture.frame != nil { host.opened() }
            host.expose(exposure, data: data)
            if let time = fixture.frame {
                // Timed snapshots advance from a simulated first draw at fixture time zero.
                for cell in host.cells.values { cell.recordDraw(cell.frame) }
                if time >= 4 { host.tick(3.94) }
                host.tick(time)
            }
            if fixture.name == "warning" || fixture.name == "cyberpsychosis" {
                // The seeded loop starts at phase 0; pin a mid-period frame with visible arcs.
                host.cells[.spark]?.set(.phase(sparkPhase))
            }
            let spy = RegistrationSpy()
            let content = PanelContent(data: data, theme: Theme(options: fixture.options),
                                       size: CGSize(width: fixture.width, height: S.panelHeight),
                                       decoration: DecorationContext(host: "fixture", exposure: exposure, usesCanvas: true), cells: host.cells,
                                       perform: spy.perform, refreshRegistrations: spy.refresh, confirm: spy.confirm)
            let offset = offsets[fixture.name] ?? 0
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
            let renderer = ImageRenderer(content: CRTStageView(frame: CRTMath.frame(for: phase)) {
                PanelView(content: content, fixtureScrollOffset: offset,
                          initialSelectedMetric: selected,
                          showMenuBarOptions: expanded, processPin: pins[fixture.name] ?? .init(tab: .scan))
            }
                .environment(\.locale, Locale(identifier: "ko_KR")))
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let file = directory.appendingPathComponent(fixture.name + ".png")
            try png.write(to: file, options: .atomic)
            print(file.path)
            precondition(spy.calls == 0)
            exposure.invalidate()
            host.pause(closing: true)
        }
    }

    @MainActor
    static func renderOverlay(to directory: URL) throws {
        _ = PanelFonts.shared
        var agents = try screen()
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
        let light = Color(white: 0.95)
        let dark = Ink.ground.color

        func row(_ title: String, _ screen: ScreenSnapshot, background: Color = Ink.surface.color,
                 active: Bool = false, unlocked: Bool = false, options: DisplayOptions = .init()) -> some View {
            let presentation = OverlayPresentation(screen: screen, agentActiveRecently: active, options: options)
            return HStack {
                Text(title).font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(background == light ? dark : Ink.muted.color)
                Spacer()
                OverlayHUDView(presentation: presentation, theme: Theme(options: options),
                               isUnlocked: unlocked, fixtureBackdrop: true, onLock: {})
            }
            .padding(.horizontal, 24)
            .frame(width: 584, height: screen.overlayOptions.style == .xray ? 112 : 80)
            .background(background)
        }

        let sheet = VStack(spacing: 0) {
            row("X-RAY / LIGHT", calm, background: light)
            row("X-RAY / DARK", calm, background: dark)
            row("X-RAY / MACBOOK PRO", laptop)
            row("X-RAY / AGENT + ANE", agents, active: true)
            row("X-RAY / WARNING + SWAP", warning, background: dark)
            row("X-RAY / OVERDRIVE", overload)
            row("X-RAY / MOVE MODE", agents, background: dark, unlocked: true)
            row("X-RAY / HIGH CONTRAST", accessible, background: light,
                options: .init(reduceMotion: true, increaseContrast: true, reduceTransparency: true))
            row("STRIP / COMPACT", strip, background: dark)
        }
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let file = directory.appendingPathComponent("overlay-modes.png")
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
    static func renderDemoFrames(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for cue in [CyberSoundCue.crtOn, .select, .toggle, .warning, .crtOff] {
            try CyberSynth.wavData(for: cue).write(to: directory.appendingPathComponent("\(cue.rawValue).wav"), options: .atomic)
        }
        // 30 fps × 8.0 s = 240 frames:
        // 0..2: dark, 3..14: CRT on, 15..44: Mac mini CPU, 45..74: Mac mini GPU,
        // 75..104: MacBook Pro, 105..134: Mac Studio,
        // 135..150: Cascade 1 (CPU sparks), 151..166: Cascade 2 (+GPU),
        // 167..182: Cascade 3 (+MEM), 183..198: Cascade 4 (+DISK),
        // 199..220: Cascade 5 (+NET all 5 sparking),
        // 221..232: CRT off, 233..239: dark
        struct DemoScene {
            let host: HostMotion
            let view: AnyView
        }

        func makeScene(_ snapshot: ScreenSnapshot, metric: MetricID) -> DemoScene {
            let data = PanelData(snapshot)
            let exposure = Exposure()
            let host = HostMotion(host: "demo", clock: AnimationClock(time: { 0 }))
            host.expose(exposure, data: data)
            let content = PanelContent(data: data, theme: Theme(), size: CGSize(width: S.panelWidth, height: S.panelHeight),
                                       decoration: DecorationContext(host: "demo", exposure: exposure, usesCanvas: true),
                                       cells: host.cells, perform: { _, _ in }, refreshRegistrations: {}, confirm: { _ in })
            let view = AnyView(PanelView(content: content, fixtureScrollOffset: 0, initialSelectedMetric: metric,
                                         processPin: .init(tab: .scan))
                .environment(\.locale, Locale(identifier: "ko_KR")))
            return DemoScene(host: host, view: view)
        }

        let baseSpecs: [(form: MacFormFactor, chip: String, id: String, metric: MetricID, battery: Bool)] = [
            (.macMini, "Apple M4 Pro", "Mac16,11", .cpu, false),
            (.macMini, "Apple M4 Pro", "Mac16,11", .gpu, false),
            (.macBookPro, "Apple M4 Pro", "Mac16,7", .cpu, true),
            (.macStudio, "Apple M4 Max", "Mac16,9", .gpu, false),
        ]
        var scenes: [DemoScene] = try baseSpecs.map { spec in
            var snap = try screen(formFactor: spec.form, chipName: spec.chip, modelIdentifier: spec.id)
            if !spec.battery { snap.sample?.battery = nil }
            return makeScene(snap, metric: spec.metric)
        }

        // 5-stage sequential overload cascade on Mac mini: CPU -> GPU -> MEM -> DISK -> NET
        var cascade = try screen(formFactor: .macMini, chipName: "Apple M4 Pro", modelIdentifier: "Mac16,11")
        cascade.sample?.battery = nil

        // Stage 1 (index 4): CPU critical sparks
        cascade.sample?.cpu.usagePercent = 96.4
        scenes.append(makeScene(cascade, metric: .cpu))

        // Stage 2 (index 5): CPU + GPU critical sparks
        cascade.sample?.gpu?.usagePercent = 95.8
        scenes.append(makeScene(cascade, metric: .gpu))

        // Stage 3 (index 6): CPU + GPU + MEM critical sparks
        cascade.sample?.memory.usedBytes = 32_298_154_065 // 94%
        cascade.sample?.memory.pressure = "critical"
        scenes.append(makeScene(cascade, metric: .memory))

        // Stage 4 (index 7): CPU + GPU + MEM + DISK critical sparks
        cascade.sample?.disk?.availableBytes = 4_294_967_296 // 4.0 GiB
        scenes.append(makeScene(cascade, metric: .disk))

        // Stage 5 (index 8): CPU + GPU + MEM + DISK + NET all 5 sparking
        cascade.sample?.network.receivedBytesPerSecond = 960_000_000 // 960 MB/s
        cascade.sample?.network.sentBytesPerSecond = 180_000_000     // 180 MB/s
        scenes.append(makeScene(cascade, metric: .network))

        for i in 0..<240 {
            let phase: CRTPhase
            let sceneIndex: Int
            switch i {
            case 0..<3: phase = .off; sceneIndex = 0
            case 3..<15: phase = .turningOn(progress: Double(i - 3) / 11.0); sceneIndex = 0
            case 15..<45: phase = .on; sceneIndex = 0
            case 45..<75: phase = .on; sceneIndex = 1
            case 75..<105: phase = .on; sceneIndex = 2
            case 105..<135: phase = .on; sceneIndex = 3
            case 135..<151: phase = .on; sceneIndex = 4
            case 151..<167: phase = .on; sceneIndex = 5
            case 167..<183: phase = .on; sceneIndex = 6
            case 183..<199: phase = .on; sceneIndex = 7
            case 199..<221: phase = .on; sceneIndex = 8
            case 221..<233: phase = .turningOff(progress: Double(i - 221) / 11.0); sceneIndex = 8
            default: phase = .off; sceneIndex = 8
            }
            if sceneIndex >= 4 {
                // Live crackling spark phase (~15 fps quantized steps) during the 5-stage cascade.
                let sparkPhase = (Double(i - 135) / 26.0).truncatingRemainder(dividingBy: 1.0)
                scenes[sceneIndex].host.cells[.spark]?.set(.phase(sparkPhase))
            }
            let renderer = ImageRenderer(content: CRTStageView(frame: CRTMath.frame(for: phase)) { scenes[sceneIndex].view })
            renderer.scale = 2
            guard let cg = renderer.cgImage,
                  let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let name = String(format: "frame_%04d.png", i)
            try png.write(to: directory.appendingPathComponent(name), options: .atomic)
        }
    }

    private final class RegistrationSpy {
        private(set) var calls = 0
        func perform(_ action: AppModel.Action, _ target: AgentTarget) { calls += 1 }
        func refresh() { calls += 1 }
        func confirm(_ target: AgentTarget) { calls += 1 }
    }
}
