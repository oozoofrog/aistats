import CydeckCore
import Foundation

/// The scales a process reading is drawn against: the CPU slot's core count, physical memory and the slot faults.
struct ProcessScale {
    var logicalCores = 0
    var memoryTotal: UInt64 = 0
    var strain = SystemStrain(nil)

    init(logicalCores: Int = 0, memoryTotal: UInt64 = 0, strain: SystemStrain = SystemStrain(nil)) {
        self.logicalCores = logicalCores
        self.memoryTotal = memoryTotal
        self.strain = strain
    }

    init(_ data: PanelData) {
        let sampleTotal = data.screen.sample?.memory.totalBytes ?? 0
        self.init(logicalCores: data.screen.sample?.cpu.logicalCores ?? 0,
                  memoryTotal: sampleTotal > 0 ? sampleTotal : data.screen.hardware.memoryBytes,
                  strain: data.strain)
    }
}

/// A request to show one process in the TRACE tree. Each request is new, so the same pid can be asked twice.
struct TraceRequest: Equatable {
    let id = UUID()
    let pid: Int32
    let startToken: String?
}

enum ProcessTab: String, CaseIterable, Codable {
    case scan, trace, orphan

    var title: String {
        switch self {
        case .scan: return L10n.text("process.scan")
        case .trace: return L10n.text("process.trace")
        case .orphan: return "ORPHAN"
        }
    }
}

enum ProcessModule {
    /// Fixture state, so a render does not depend on stored defaults.
    struct Pin {
        var tab: ProcessTab
        var metric = OriginMetric.cpu
        var tracePid: Int32?
        var alerts: Bool?
    }
    static func isShown(_ screen: ScreenSnapshot) -> Bool {
        !screen.topProcesses.isEmpty || screen.tree != nil || screen.orphans != nil
    }
}
