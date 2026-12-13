import AppKit
import StatsCore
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
                  "loadAverage1m": 3.12,"loadAverage5m": 2.01,"loadAverage15m": 1.99},
          "gpu": {"usagePercent": 46.2, "rendererPercent": 41.0, "tilerPercent": 12.5,
                  "memoryInUseBytes": 4294967296, "memoryAllocatedBytes": 8589934592, "name": "Apple M4 Pro"},
          "memory": {"totalBytes": 34359738368,"usedBytes": 20959440486,"appBytes": 1000000,"wiredBytes": 900000,
                     "compressedBytes": 10000,"cachedBytes": 20000,"swapUsedBytes": 0,
                     "pressure": "\(warning ? "critical" : "normal")"},
          "disk": {"mountPath": "/", "totalBytes": 499000000000, "availableBytes": \(warning ? 5000000000 : 112000000000)},
          "network": {"receivedBytesPerSecond": 1200000,"sentBytesPerSecond": 84000,
                      "receivedTotalBytes": 5200000000,"sentTotalBytes": 510000000,"interfaces": ["en0"]},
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

    @MainActor
    static func render(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try renderMenuBar(to: directory)
        let fixtures: [(name: String, warning: Bool, width: CGFloat, frame: Double?, options: DisplayOptions)] = [
            ("normal", false, S.panelWidth, nil, .init()),
            ("menubar-expanded", false, S.panelWidth, nil, .init()),
            ("menubar-expanded-narrow", false, 320, nil, .init(increaseContrast: true)),
            ("warning", true, S.panelWidth, nil, .init()),
            ("narrow-accessible", true, 320, nil, .init(reduceMotion: true, increaseContrast: true, reduceTransparency: true)),
            ("narrow-actions", true, 320, nil, .init(reduceMotion: true, increaseContrast: true)),
            ("boot-start", false, S.panelWidth, 0, .init()),
            ("boot-mid", false, S.panelWidth, 0.18, .init()),
            ("boot-end", false, S.panelWidth, 0.36, .init()),
            ("chart-wrap-before", false, S.panelWidth, 3.999, .init()),
            ("chart-wrap-after", false, S.panelWidth, 4.034, .init()),
            ("gpu-selected", false, S.panelWidth, nil, .init()),
            ("macbook-pro", false, S.panelWidth, nil, .init()),
            ("mac-studio", false, S.panelWidth, nil, .init()),
            ("crt-on-mid", false, S.panelWidth, nil, .init()),
            ("crt-off-mid", false, S.panelWidth, nil, .init()),
        ]
        for fixture in fixtures {
            var snapshot: ScreenSnapshot
            switch fixture.name {
            case "macbook-pro":
                snapshot = try screen(formFactor: .macBookPro, modelIdentifier: "Mac16,7")
            case "mac-studio":
                snapshot = try screen(formFactor: .macStudio, chipName: "Apple M4 Max", modelIdentifier: "Mac16,9")
            default:
                // The shared telemetry test input includes a battery. Desktop renders use AC.
                snapshot = try screen(warning: fixture.warning)
                snapshot.sample?.battery = nil
            }
            let expanded = fixture.name.hasPrefix("menubar-expanded")
            if expanded { snapshot.menuBarOptions.metrics = MenuBarMetric.allCases }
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
            let spy = RegistrationSpy()
            let content = PanelContent(data: data, theme: Theme(options: fixture.options),
                                       size: CGSize(width: fixture.width, height: S.panelHeight),
                                       decoration: DecorationContext(host: "fixture", exposure: exposure, usesCanvas: true), cells: host.cells,
                                       perform: spy.perform, refreshRegistrations: spy.refresh, confirm: spy.confirm)
            let offset: CGFloat = fixture.name == "narrow-actions" ? 540 : 0
            let phase: CRTPhase
            switch fixture.name {
            case "crt-on-mid": phase = .turningOn(progress: 0.42)
            case "crt-off-mid": phase = .turningOff(progress: 0.58)
            default: phase = .on
            }
            let renderer = ImageRenderer(content: CRTStageView(frame: CRTMath.frame(for: phase)) {
                PanelView(content: content, fixtureScrollOffset: offset,
                          initialSelectedMetric: fixture.name == "gpu-selected" ? .gpu : .cpu, showMenuBarOptions: expanded)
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
    private static func renderMenuBar(to directory: URL) throws {
        let sample = try screen().sample
        var missing = sample
        missing?.gpu = nil
        let states = ["Normal", "Agent active", "Warning", "GPU unavailable"]
        let rows = states.indices.map { index in
            MenuBarStyle.allCases.map { style in
                StatusPresentation(sample: index == 3 ? missing : sample,
                                   options: MenuBarOptions(style: style, metrics: MenuBarMetric.allCases),
                                   glyphs: StatusGlyphs(activity: index == 1, warning: index == 2))
            }
        }
        let sheet = VStack(spacing: 0) {
            ForEach([false, true], id: \.self) { dark in
                Grid(alignment: .leading, horizontalSpacing: 30, verticalSpacing: 0) {
                    GridRow {
                        Text(dark ? "DARK" : "LIGHT")
                        ForEach(MenuBarStyle.allCases, id: \.self) { style in
                            Text(style.rawValue.uppercased())
                        }
                    }
                    .font(.system(size: 10, weight: .bold)).tracking(1).opacity(0.7)
                    .frame(height: 32)
                    ForEach(states.indices, id: \.self) { row in
                        GridRow {
                            Text(states[row]).font(.system(size: 12, weight: .medium))
                            ForEach(rows[row].indices, id: \.self) { column in
                                let status = rows[row][column]
                                HStack(spacing: 4) {
                                    if let image = status.image {
                                        Image(nsImage: image).renderingMode(.template)
                                    }
                                    if !status.title.isEmpty { Text(status.title).font(Font(S.statusFont)) }
                                }
                            }
                        }
                        .frame(height: 32)
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 12)
                .foregroundStyle(dark ? Color.white : Color.black)
                .background(Color(white: dark ? 0.12 : 0.95))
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
        for cue in [CyberSoundCue.crtOn, .select, .crtOff] {
            try CyberSynth.wavData(for: cue).write(to: directory.appendingPathComponent("\(cue.rawValue).wav"), options: .atomic)
        }
        // 30 fps × 6.5 s = 195 frames:
        // 0..2: dark, 3..14: CRT on, 15..59: Mac mini CPU, 60..104: Mac mini GPU,
        // 105..144: MacBook Pro, 145..179: Mac Studio, 180..190: CRT off, 191..194: dark
        let specs: [(form: MacFormFactor, chip: String, id: String, metric: MetricID, battery: Bool)] = [
            (.macMini, "Apple M4 Pro", "Mac16,11", .cpu, false),
            (.macMini, "Apple M4 Pro", "Mac16,11", .gpu, false),
            (.macBookPro, "Apple M4 Pro", "Mac16,7", .cpu, true),
            (.macStudio, "Apple M4 Max", "Mac16,9", .gpu, false),
        ]
        let views: [AnyView] = try specs.map { spec in
            var snap = try screen(formFactor: spec.form, chipName: spec.chip, modelIdentifier: spec.id)
            if !spec.battery { snap.sample?.battery = nil }
            let data = PanelData(snap)
            let exposure = Exposure()
            let host = HostMotion(host: "demo", clock: AnimationClock(time: { 0 }))
            host.expose(exposure, data: data)
            let content = PanelContent(data: data, theme: Theme(), size: CGSize(width: S.panelWidth, height: S.panelHeight),
                                       decoration: DecorationContext(host: "demo", exposure: exposure, usesCanvas: true),
                                       cells: host.cells, perform: { _, _ in }, refreshRegistrations: {}, confirm: { _ in })
            return AnyView(PanelView(content: content, fixtureScrollOffset: 0, initialSelectedMetric: spec.metric)
                .environment(\.locale, Locale(identifier: "ko_KR")))
        }
        for i in 0..<195 {
            let phase: CRTPhase
            let scene: Int
            switch i {
            case 0..<3: phase = .off; scene = 0
            case 3..<15: phase = .turningOn(progress: Double(i - 3) / 11.0); scene = 0
            case 15..<60: phase = .on; scene = 0
            case 60..<105: phase = .on; scene = 1
            case 105..<145: phase = .on; scene = 2
            case 145..<180: phase = .on; scene = 3
            case 180..<191: phase = .turningOff(progress: Double(i - 180) / 10.0); scene = 3
            default: phase = .off; scene = 3
            }
            let renderer = ImageRenderer(content: CRTStageView(frame: CRTMath.frame(for: phase)) { views[scene] })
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
