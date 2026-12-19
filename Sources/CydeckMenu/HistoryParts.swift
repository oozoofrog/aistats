import Foundation
import Swiftal

/// A component keeps one local frame for its solid, ink, live measurement and rotor.
/// Only the mounting transform changes when the board opens.
enum HistoryPart: Hashable, Sendable {
    case socket, chip(MetricID), fan(Int), cluster(Int), pin(Int)

    var key: String {
        switch self {
        case .socket: "board"
        case .chip(let id): id.rawValue
        case .fan(let i): "fan.\(i)"
        case .cluster(let i): "cluster.\(i)"
        case .pin(let i): "pin.\(i)"
        }
    }
}

extension HistoryBoard {
    var parts: [HistoryPart] {
        [.socket] + (0..<16).map(HistoryPart.pin) + MetricID.allCases.map(HistoryPart.chip)
            + rotors.indices.map(HistoryPart.fan) + clusters.indices.map(HistoryPart.cluster)
    }
}

struct HistoryParts: SwiftalView {
    let scene: SwiftalMacSchematic
    let size: Size2D
    var exchange: HistoryPlacement? = nil
    var idPrefix: String? = nil
    var transformPose: (@Sendable (HistoryPart, Rect2D) -> Transform3D)? = nil

    var body: some SwiftalView {
        let area = CGSize(width: CGFloat(size.width), height: CGFloat(size.height))
        let board = scene.layout.historyBoard
        let map = scene.layout.transform(in: area)
        return ZStack(alignment: .topLeading) {
            ForEach(board?.parts ?? [], id: \.self) { part in
                HistoryComponent(part: part, scene: scene, size: size, map: map,
                                 exchange: exchange, idPrefix: idPrefix, transformPose: transformPose)
            }
        }.frame(width: size.width, height: size.height)
    }
}

private struct HistoryComponent: SwiftalView {
    let part: HistoryPart
    let scene: SwiftalMacSchematic
    let size: Size2D
    let map: CGAffineTransform
    let exchange: HistoryPlacement?
    let idPrefix: String?
    let transformPose: (@Sendable (HistoryPart, Rect2D) -> Transform3D)?

    var id: String { (idPrefix ?? (exchange == nil ? "history." : "his.update.")) + part.key }

    func package(_ key: MetricID) -> CGRect {
        scene.layout.components[key]?.first?.applying(map) ?? .zero
    }

    var box: CGRect {
        switch part {
        case .chip(let key): return package(key)
        case .socket: return package(.cpu).union(package(.gpu))
        case .fan(let i): return scene.layout.fans[i].applying(map)
        case .cluster(let i): return scene.layout.historyBoard?.clusters[i].applying(map) ?? .zero
        case .pin(let i):
            let cpu = package(.cpu), side = package(.memory)
            let y = side.minY + (CGFloat(i % 8) + 0.5) * side.height / 8
            return CGRect(x: i < 8 ? side.maxX : cpu.maxX, y: y, width: cpu.minX - side.maxX, height: 1.7)
        }
    }

    var body: some SwiftalView {
        let face = Rect2D(box)
        let content = ZStack(alignment: .topLeading) {
            Scene3D(id: id) { frame in
                solid(Rect2D(x: face.x + frame.x, y: face.y + frame.y, width: face.width, height: face.height))
            }.frame(width: size.width, height: size.height)
            switch part {
            case .pin, .socket: EmptyView()
            default:
                HistoryCounter(id: part.key,size: size) { legends(&$0) }
            }
        }.frame(width: size.width, height: size.height)
        if case .socket = part, exchange == nil, transformPose == nil { return AnySwiftalView(content) }
        let pose = transformPose?(part, face) ?? exchange?.transform(part, face) ?? .identity
        return AnySwiftalView(Surface3D(id: id + ".mount", transform: pose) { content }
            .frame(width: size.width, height: size.height))
    }

    private func solid(_ box: Rect2D) -> Mesh3D {
        var mesh = Mesh3D()
        let rail = HistorySheet.rule, steel = HistorySheet.detail
        switch part {
        case .socket:
            if exchange != nil {
                // Contacts stay on the recessed socket as each die lifts away.
                let d = min(box.width, box.height)
                let bed = Rect2D(x: box.midX-d/2, y: box.midY-d/2, width: d, height: d)
                mesh.block(bed, cut: d*0.19, bottom: -17, top: -13, face: HistoryMechanism.bronze,
                           wall: steel, rim: HistoryMechanism.brass)
                mesh.block(bed.expanded(-2), cut: d*0.18, bottom: -14, top: -12,
                           face: HistoryMechanism.enamel, wall: rail, rim: rail)
                let pitch = d/10
                for i in -3...3 {
                    for j in -3...3 where abs(i)+abs(j) <= 5 {
                        let pin = Rect2D(x: box.midX+(Float(i)-0.2)*pitch, y: box.midY+(Float(j)-0.2)*pitch,
                                         width: pitch*0.4, height: pitch*0.4)
                        mesh.append(.extrudedDie(rect: pin, baseZ: -12, height: 1,
                                                 topColor: HistoryMechanism.brass, sideColor: steel))
                    }
                }
                break
            }
            // The support lies inside the two die footprints.
            for id in [MetricID.cpu, .gpu] {
                let r = Rect2D(package(id))
                let inner = Rect2D(x: box.x, y: box.y + r.y - Float(self.box.minY), width: r.width, height: r.height)
                mesh.block(inner, cut: 4, bottom: -16, top: -12, face: steel, wall: steel, rim: rail)
                mesh.block(inner.expanded(-6), cut: 2, bottom: -20, top: -16, face: steel, wall: steel, rim: rail)
            }
        case .chip(let key):
            let reading = scene.readings.components[key]
            let active = key == scene.selection
            let accent = active || (scene.readings.faults[key] ?? .none) != .none
                ? RGB(hex: 0xFF9F62).rgba : RGB(hex: 0x87D1BB).rgba
            let side = active ? HistorySheet.cursor : HistorySheet.teal
            let fill = active ? RGB(hex: 0x80301C).rgba : HistorySheet.ink
            mesh.block(box.expanded(2), cut: 4, bottom: -12, top: -8, face: steel, wall: steel, rim: rail)
            mesh.block(box, cut: 3, bottom: -8, top: -0.35, face: fill, wall: side, rim: side)
            let level = Float(min(1, max(0, reading?.fraction ?? 0)))
            if level > 0, reading?.available == true {
                let band = Rect2D(x: box.x + 5, y: box.maxY - 0.6, width: (box.width - 10)*level, height: 1.2)
                mesh.append(.extrudedDie(rect: band, baseZ: -7, height: 4,
                                         topColor: accent, sideColor: accent, emissive: 0.85))
            }
        case .fan:
            let d = min(box.width, box.height)
            let mount = Rect2D(x: box.midX - d/2, y: box.midY - d/2, width: d, height: d)
            mesh.block(mount, cut: d*0.24, bottom: -18, top: -0.4, face: Ink.track.rgba, wall: steel, rim: rail)
        case .pin(let i):
            mesh.append(.extrudedDie(rect: box, baseZ: -11.8, height: 2.3,
                                     topColor: i.isMultiple(of: 2) ? HistoryMechanism.brass : rail, sideColor: steel))
        case .cluster:
            let meter = Rect2D(x: box.x-1, y: box.y+1, width: box.width+2, height: box.height-2)
            mesh.block(meter, cut: 3, bottom: -6, top: -0.5, face: HistorySheet.paper, wall: steel, rim: rail)
        }
        return mesh
    }

    private func legends(_ out: inout PrimitiveEmitter) {
        switch part {
        case .chip(let key):
            scene.packages(&out, transform: map, miniature: false, scale: 1, only: key)
        case .fan(let i):
            scene.fanAssembly(&out, box.insetBy(dx: 2, dy: 2), index: i, scale: 1)
        case .cluster(let i):
            if let board = scene.layout.historyBoard {
                scene.clusterMeters(&out, board: board, transform: map, only: i, traces: exchange == nil)
            }
        case .socket, .pin: break
        }
    }
}
