import CydeckCore
import Foundation

enum AnatomyMode: String, Equatable, Sendable, CaseIterable, Codable {
    case `internal`
    case implants
}

/// Dimensions are percentages of the chassis, independent of the panel's scale.
/// The first package in a bank carries the callout.
struct MacAnatomyLayout: Equatable {
    static let slotHeight: CGFloat = 60
    static let gap: CGFloat = 8
    static let stageHeight = 3 * slotHeight + 2 * gap

    let factor: MacFormFactor
    let historyBoard: HistoryBoard?
    var onBoard: Bool { historyBoard != nil }
    let aspect: CGFloat
    let fans: [CGRect]
    let components: [MetricID: [CGRect]]

    static let gaugeGap: CGFloat = 4

    /// Gauge and slot column widths for a stage width: 26 pt gauge at 380–440 pt, 22 pt at 320 pt.
    static func columns(for width: CGFloat) -> (gauge: CGFloat, column: CGFloat) {
        let gauge: CGFloat = width < 320 ? 22 : 26
        return (gauge, min(124, ((width - gauge - gaugeGap) * 0.30).rounded()))
    }

    /// The chassis rect inside the schematic canvas.
    func board(in size: CGSize) -> CGRect {
        if onBoard { return HistoryBoard.bounds(in: size) }
        let width = max(1, min(size.width - 18, (size.height - 26) * aspect))
        let height = width / aspect
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    func transform(in size: CGSize) -> CGAffineTransform {
        let board = board(in: size)
        return CGAffineTransform(translationX: board.minX, y: board.minY).scaledBy(x: board.width, y: board.height)
    }

    /// Callout trace from a slot card's edge to the component, in canvas points.
    func leader(_ id: MetricID, in size: CGSize) -> [CGPoint] {
        guard !onBoard else { return [] }
        let row = CGFloat((MetricID.left.firstIndex(of: id) ?? MetricID.right.firstIndex(of: id)) ?? 0)
        let h = Self.slotHeight
        let start = CGPoint(x: id.onLeft ? 0 : size.width, y: h / 2 + row * (h + Self.gap))
        let end = anchor(id).applying(transform(in: size))
        let sign: CGFloat = id.onLeft ? 1 : -1
        let length = min(abs(end.y - start.y), max(0, abs(end.x - start.x) - 8), 23)
        let elbow = CGPoint(x: start.x + 5 * sign, y: end.y + (start.y > end.y ? length : -length))
        return [start, CGPoint(x: elbow.x, y: start.y), elbow, CGPoint(x: elbow.x + sign * length, y: end.y), end]
    }

    func anchor(_ id: MetricID) -> CGPoint {
        let rect = components[id]![0]
        // Land above the storage bank so the MEM and SSD traces stay separate.
        let y = id == .memory ? rect.minY + rect.height * 0.16 : rect.midY
        return CGPoint(x: id.onLeft ? rect.minX : rect.maxX, y: y)
    }

    /// Normalized bottom I/O port bar rect along the chassis rear bezel (clear of all internal dies).
    var portBarRect: CGRect {
        CGRect(x: 0.14, y: 0.97, width: 0.72, height: 0.09)
    }

    /// Normalized chassis anchor for one of the 6 Concept B external implant slots.
    func implantAnchor(_ slot: ImplantSlotID) -> CGPoint {
        let bar = portBarRect
        let onLeft = ImplantSlotID.left.contains(slot)
        let row = CGFloat(ImplantSlotID.left.firstIndex(of: slot) ?? ImplantSlotID.right.firstIndex(of: slot) ?? 0)
        let x: CGFloat = onLeft ? bar.minX + 0.04 : bar.maxX - 0.04
        let y = bar.minY + bar.height * (0.28 + row * 0.22)
        return CGPoint(x: x, y: y)
    }

    /// Callout trace smoothly interpolated between internal die anchor (`blend = 0`) and I/O port anchor (`blend = 1`).
    func blendedLeader(metric id: MetricID, implant: ImplantSlotID, in size: CGSize, blend: Float) -> [CGPoint] {
        let row = CGFloat((MetricID.left.firstIndex(of: id) ?? MetricID.right.firstIndex(of: id)) ?? 0)
        let h = Self.slotHeight
        let start = CGPoint(x: id.onLeft ? 0 : size.width, y: h / 2 + row * (h + Self.gap))
        let t = CGFloat(max(0, min(1, blend)))
        let a = anchor(id)
        let b = implantAnchor(implant)
        let normEnd = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        let end = normEnd.applying(transform(in: size))
        let sign: CGFloat = id.onLeft ? 1 : -1
        let length = min(abs(end.y - start.y), max(0, abs(end.x - start.x) - 8), 23)
        let elbow = CGPoint(x: start.x + 5 * sign, y: end.y + (start.y > end.y ? length : -length))
        return [start, CGPoint(x: elbow.x, y: start.y), elbow, CGPoint(x: elbow.x + sign * length, y: end.y), end]
    }

    init(_ factor: MacFormFactor, historyBoard: HistoryBoard? = nil) {
        self.factor = factor
        self.historyBoard = historyBoard
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: x / 100, y: y / 100, width: w / 100, height: h / 100)
        }
        func cells(_ count: Int, top: CGFloat) -> [CGRect] {
            let step = 90 / CGFloat(count)
            return (0..<count).reversed().map { box(6 + CGFloat($0) * step, top, step - 2, 94 - top) }
        }
        if let historyBoard {
            aspect = 1.25
            fans = historyBoard.rotors
            components = historyBoard.packages
            return
        }
        switch factor {
        case .macMini:
            aspect = 1
            fans = [box(29, 4, 42, 42)]
            components = [
                .cpu: [box(27, 49, 27, 12)], .gpu: [box(27, 63, 27, 14)],
                .memory: [box(56, 49, 10, 28), box(15, 49, 10, 28)],
                .disk: [box(73, 54, 18, 23)], .network: [box(9, 84, 41, 9)],
                .battery: [box(55, 81, 35, 12)]
            ]
        case .macStudio:
            aspect = 1
            fans = [box(5, 4, 43, 43), box(52, 4, 43, 43)]
            components = [
                .cpu: [box(35, 49, 30, 13)], .gpu: [box(35, 64, 30, 15)],
                .memory: [box(67, 49, 10, 13), box(67, 64, 10, 15), box(23, 49, 10, 13), box(23, 64, 10, 15)],
                .disk: [box(82, 47, 12, 32), box(6, 47, 12, 32)],
                .network: [box(8, 85, 38, 9)], .battery: [box(50, 83, 42, 11)]
            ]
        case .macBookPro:
            aspect = 1.34
            fans = [box(4, 9, 23, 31), box(73, 9, 23, 31)]
            components = [
                .cpu: [box(32, 14, 22, 12)], .gpu: [box(32, 28, 22, 15)],
                .memory: [box(56, 14, 12, 29)], .disk: [box(72, 42, 17, 8)],
                .network: [box(4, 42, 19, 9), box(94, 40, 4, 11)], .battery: cells(6, top: 55)
            ]
        case .macBookAir:
            aspect = 1.46
            fans = []
            components = [
                .cpu: [box(27, 9, 24, 11)], .gpu: [box(27, 22, 24, 12)],
                .memory: [box(53, 9, 13, 25)], .disk: [box(71, 11, 19, 21)],
                .network: [box(4, 11, 10, 24)], .battery: cells(4, top: 39)
            ]
        case .iMac:
            aspect = 1.32
            fans = [box(4, 60, 17, 23), box(79, 60, 17, 23)]
            components = [
                .cpu: [box(26, 59, 21, 11)], .gpu: [box(26, 72, 21, 12)],
                .memory: [box(49, 59, 10, 25)], .disk: [box(63, 61, 13, 21)],
                .network: [box(12, 88, 31, 8)], .battery: [box(48, 88, 40, 8)]
            ]
        case .macPro:
            aspect = 0.62
            fans = [box(6, 7, 31, 19), box(6, 30, 31, 19), box(6, 53, 31, 19)]
            components = [
                .cpu: [box(43, 12, 26, 10)], .gpu: [box(43, 24, 26, 12)],
                .memory: [box(72, 12, 16, 24)], .disk: [box(43, 42, 44, 10)],
                .network: [box(90, 54, 6, 22)], .battery: [box(10, 81, 80, 13)]
            ]
        case .unknown:
            aspect = 0.88
            fans = []
            components = [
                .cpu: [box(23, 21, 34, 18)], .gpu: [box(23, 41, 34, 21)],
                .memory: [box(60, 21, 14, 41)], .disk: [box(79, 35, 14, 40)],
                .network: [box(6, 70, 29, 20)], .battery: [box(42, 74, 32, 16)]
            ]
        }
    }
}

extension MetricID {
    static let left: [Self] = [.cpu, .gpu, .network]
    static let right: [Self] = [.memory, .disk, .battery]
    var onLeft: Bool { Self.left.contains(self) }
    var seed: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }

    func ink(_ metric: MetricDisplay, _ fault: ComponentFault = .none) -> Ink {
        if !metric.available { return .muted }
        if fault == .critical { return .danger }
        if fault == .warning || metric.warning { return .amber }
        switch self {
        case .cpu: return .yellow
        case .gpu: return .magenta
        case .memory: return .cyan
        case .disk: return .text
        case .network: return .green
        case .battery: return .cyan
        }
    }
}

extension PanelData {
    func label(_ id: MetricID) -> (tag: String, name: String) {
        switch id {
        case .cpu: return ("CPU", L10n.text("metric.processor"))
        case .gpu: return ("GPU", L10n.text("metric.graphics"))
        case .memory: return ("MEM", L10n.text("metric.memory"))
        case .disk: return ("DISK", L10n.text("metric.disk"))
        case .network: return ("NET", L10n.text("metric.network"))
        case .battery: return metrics[id] == nil ? ("PWR", L10n.text("metric.power")) : ("BAT", L10n.text("metric.battery"))
        }
    }

    /// The fault shown on a slot: the measured fault, or the metric's own warning flag.
    func slotFault(_ id: MetricID) -> ComponentFault {
        max(fault(id), display(id)?.warning == true ? .warning : .none)
    }

    func hardwareContext(_ id: MetricID) -> String {
        let hardware = screen.hardware
        switch id {
        case .cpu: return "\(hardware.chipName) · \(hardware.coreCount) CORE"
        case .gpu: return screen.sample?.gpu?.name ?? hardware.chipName
        case .memory: return Format.bytes(hardware.memoryBytes)
        case .disk: return screen.sample?.disk?.mountPath ?? ""
        case .network: return screen.sample?.network.interfaces.joined(separator: " · ") ?? ""
        case .battery: return hardware.modelName
        }
    }
}

extension StrainTier {
    var ink: Ink {
        switch self {
        case .nominal: return .cyan
        case .elevated: return .yellow
        case .cyberpsychosis: return .danger
        }
    }
}

enum CyberpsychosisGauge {
    static let segmentCount = 20
    /// First segment of the overdrive zone (80 %).
    static let overdriveSegment = 16

    /// Lit segments for a score. Each segment covers 5 points; a score of 80 lights the first overdrive segment.
    static func litSegments(_ score: Int) -> Int {
        score <= 0 ? 0 : min(segmentCount, score / 5 + 1)
    }
}
