import Foundation
import Swiftal

/// Measured progress sets a mechanical stop. A slow network cannot advance a part.
struct HistoryPlacement: Equatable, Sendable {
    enum Stage: String { case signal, open, reveal, inspect, ready, lock, inherit }
    let stage: Stage
    let spread, emergence: Float
    let compact: Bool
    let size: Size2D
    let paused: Bool

    init(_ notice: UpdateNotice, compact: Bool, size: Size2D) {
        self.compact = compact
        self.size = size
        paused = notice.phase == .offline
        if notice.isPrimingHistory {
            (stage, spread, emergence) = (.lock, 0.8, 0.78)
            return
        }
        switch notice.phase {
        case .checking: (stage, spread, emergence) = (.signal, 0.06, 0)
        case .available: (stage, spread, emergence) = (.open, 0.12, 0)
        case .downloading, .offline:
            let t = Float(notice.transferPercent) / 100
            stage = t <= 0.5 ? .open : .reveal
            spread = min(1, 0.12 + 1.76*t)
            emergence = max(0, 2*t - 1)
        case .verifying: (stage, spread, emergence) = (.inspect, 1, 1)
        case .ready: (stage, spread, emergence) = (.ready, 1, 1)
        case .installing, .restarting: (stage, spread, emergence) = (.lock, 0.8, 0.78)
        default: (stage, spread, emergence) = (.inherit, 0, 0)
        }
    }

    static func focus(in size: Size2D, compact: Bool) -> Point2D {
        Point2D(x: size.width/2, y: size.height/2 + (compact ? -11 : size.height >= 640 ? 20 : -14))
    }

    var hasRegister: Bool { !compact && size.height >= 640 }
    var center: Point2D { Self.focus(in: size, compact: compact) }
    // Short displays need clearance between the opened board and the verification stamps.
    var verticalFit: Float {
        if compact { return 1 }
        if hasRegister { return min(1, (size.height/2-190)/161) }
        return min(1, max(0.55, (size.height/2-158)/184))
    }
    var radius: Float { compact ? min(34, size.width*0.16) : min(hasRegister ? 50 : 64, size.width*0.192)*verticalFit }
    var boardSize: Size2D { Size2D(width: compact ? size.width : HistorySheet.boardWidth(size.width - 2*Float(S.panelInset)), height: HistorySheet.stageHeight) }

    var home: Point2D {
        Point2D(x: size.width-Float(S.panelInset)-boardSize.width/2,
                y: HistorySheet.stageTop+boardSize.height/2)
    }

    var magnification: Float { radius / (37.6 * HistoryGearTrain.unit(in: boardSize)) }

    func carriage(gears: Bool) -> Transform3D {
        guard stage != .inherit else { return .identity }
        let k: Float = gears ? magnification : 1
        return Transform3D(translation: SIMD3(center.x-home.x, center.y-home.y, 0),
                           scale: SIMD3(k,k,1))
    }

    // A cam opens each bank in a different part of the first half of the transfer.
    func stroke(_ lo: Float, _ hi: Float) -> Float {
        let t = min(1, max(0, (spread-lo)/(hi-lo)))
        return t*t*(3-2*t)
    }

    var linkageMount: Transform3D {
        let packed = stage == .inherit
        let k: Float = packed ? 0.28 : 1
        let d = packed && !compact ? SIMD3(home.x-center.x,home.y-center.y,0) : .zero
        return Transform3D(translation: d, scale: SIMD3(k,k,1),
                           anchor: SIMD3(center.x/size.width,center.y/size.height,0))
    }

    func transform(_ part: HistoryPart, _ rect: Rect2D) -> Transform3D {
        let w = boardSize.width, h = boardSize.height
        let mid = SIMD2(w/2, h/2)
        let origin = SIMD2(rect.midX, rect.midY)
        let sign: Float = rect.midX < mid.x ? -1 : 1
        let r = radius
        var target = origin - mid
        var scale: Float = 1, z: Float = 4, yaw: Float = 0
        switch part {
        case .socket:
            target = .zero
            z = -18
            scale = compact ? 0.62 : 0.84
        case .chip(let id):
            switch id {
            case .cpu, .gpu:
                scale = min(1, (compact ? 26 : 54*verticalFit) / rect.height)
                let dy = r + rect.height*scale/2 + (compact ? 5 : 15*verticalFit)
                target = SIMD2(0, id == .cpu ? -dy : dy)
            case .disk, .memory:
                target = SIMD2(sign * (r + rect.width/2 + (compact ? 19 : 29)), id == .memory ? r*0.24 : -r*0.42)
                yaw = id == .memory ? 0.25 : -0.47
            case .network, .battery:
                target = SIMD2(sign * w*0.255, compact ? 86 : (hasRegister ? 145 : 162)*verticalFit)
                if id == .battery { target.y -= r * (compact ? 0.22 : 0.40) }
                scale = compact ? 0.81 : verticalFit
            }
        case .pin(let i):
            target = SIMD2(sign * (r + (compact ? 8 : 14)), (Float(i%8)-3.5)*r/5)
            z = -1
            scale = compact ? 1.2 : 1.65
        case .fan:
            target.y = compact ? -86 : -(hasRegister ? 135 : 155)*verticalFit
            scale = compact ? min(0.65, 32/max(1,min(rect.height, rect.width))) : verticalFit
        case .cluster:
            target.y = compact ? -86 : -(hasRegister ? 135 : 155)*verticalFit
            scale = compact ? 0.76 : verticalFit
        }
        // Lift clear of the socket, expose the machined flank, then seat
        // the face. The ink and rotor ride the exact same pivot as the die.
        var travel = spread
        var hinge = SIMD3<Float>.zero
        if stage != .lock {
            switch part {
            case .chip(.memory), .chip(.disk):
                travel = part == .chip(.memory) ? stroke(0,0.52) : stroke(0.27,0.87)
                hinge = SIMD3(0,-sign*1.19,sign*0.16)
            case .chip(.cpu), .chip(.gpu):
                travel = part == .chip(.cpu) ? stroke(0.24,0.78) : stroke(0.46,1)
                hinge = SIMD3(part == .chip(.cpu) ? -1.08 : 1.08,0,0)
            case .chip(.network), .chip(.battery):
                travel = part == .chip(.network) ? stroke(0.14,0.59) : stroke(0.31,0.94)
                hinge = SIMD3(0.81,sign*0.46,-sign*(compact ? 0.18 : 0.45))
            case .fan, .cluster:
                travel = stroke(0.02,0.67)
                hinge = SIMD3(-0.87,0,0)
            case .pin(let i):
                let shift = Float(i%8)*0.038 + (i >= 8 ? 0.21 : 0)
                travel = stroke(shift,shift+0.51)
                hinge = SIMD3(0,0,sign*1.28)
            case .socket: break
            }
        }
        let lift = 4*travel*(1-travel)
        var delta = (mid + target - origin) * travel
        if compact && (part == .chip(.network) || part == .chip(.battery)) {
            delta.y -= 6*lift
        }
        let s = 1 + (scale-1)*travel
        let depth = z*travel + (part == .socket ? 0 : 24*lift)
        let rotation = SIMD3(0.11*travel, yaw*travel, 0) + hinge*lift
        return Transform3D(translation: SIMD3(delta.x, delta.y, depth),
                           rotationEuler: rotation, scale: SIMD3(s,s,1),
                           anchor: SIMD3(rect.midX/w, rect.midY/h, 0))
    }

    var corePose: Transform3D {
        let e = emergence
        let returning = !compact && stage == .inherit
        return Transform3D(translation: SIMD3(returning ? home.x-center.x : 0, returning ? home.y-center.y : 0, -14 + 40*e),
                           rotationEuler: SIMD3((1-e)*0.48, 0, 0),
                           scale: SIMD3(e,e,1), anchor: SIMD3(center.x/size.width, center.y/size.height, 0))
    }
}

/// A sensor refresh that leaves a stop unchanged must never restart a flight.
struct HistoryDrive: Sendable {
    static let returnDuration = 1.12
    private(set) var flights: [String: SpatialTransition] = [:]
    private var viewport: String?
    // Time belongs to the shared drive shaft. A pinion reattached after
    // changing tabs must join the live tooth, not restart at angle zero.
    private var engagedAt: Double?
    private var accumulated: Double = 0
    static let secondsPerTooth: Float = 0.34
    /// Last observed integer values per split-flap row (`"\(counterID).\(row)"`) and register row (`row`)
    /// so `HistoryDrive` drives exact signed direction, magnitude-coupled dynamics, and 75% Geneva carry.
    private var lastFlapRowValues: [String: Int] = [:]
    private var lastFlapDigits: [String: Int] = [:]
    private var lastFigureRowValues: [Int: Int64] = [:]
    private var lastFigureDigits: [String: Int] = [:]
    private var spindlePulsePhase: [String: Float] = [:]

    mutating func advance(_ scene: RenderScene, at now: Double) -> [SpatialTransition] {
        // During Main ↔ HUD Transformer flight, `HistoryTransformerView` drives synchronized
        // overdrive torque directly from `progress`. Keep `engagedAt`/`accumulated` intact so
        // live continuous rotation resumes seamlessly upon landing.
        if scene.viewports3D.contains(where: { $0.id == "his.transform.stage" }) {
            viewport = "his.transform.stage"
            return []
        }
        let exchange = scene.viewports3D.first { $0.id.hasPrefix("his.exchange.") }?.id
        let frame = scene.spatialLayers.first { $0.id.hasPrefix("his.case.") }?.id
        let board = scene.spatialLayers.first { $0.id == "his.train.shafts" || $0.id == "his.train.still" }?.id
        guard let next = exchange ?? frame ?? board else {
            flights.removeAll()
            lastFlapRowValues.removeAll()
            lastFlapDigits.removeAll()
            lastFigureRowValues.removeAll()
            lastFigureDigits.removeAll()
            spindlePulsePhase.removeAll()
            viewport = nil
            engagedAt = nil
            accumulated = 0
            return []
        }
        let still = next.hasSuffix(".still") || next.hasSuffix(".prime")
        let inheriting = next.hasSuffix(".inherit")
        let paused = next.hasSuffix(".paused")
        let press = scene.meshes3D.first { $0.id == "his.press.fly" }?.id
        let pins = scene.meshes3D.filter { $0.id.hasPrefix("his.case.pin.") || $0.id.hasPrefix("his.case.aux.") }.count
        let screws = scene.meshes3D.lazy.map(\.id)
            .filter { $0.hasPrefix("his.spindle.") || $0.hasPrefix("his.coupler.torsion.") || $0.hasPrefix("his.aux.") }
            .joined(separator: ",")
        let yokes = scene.spatialLayers.lazy.map(\.id)
            .filter { $0.hasPrefix("his.case.yoke.") || $0.hasPrefix("his.coupler.") || $0.hasPrefix("his.aux.") }
            .joined(separator: ",")
        let signature = [next, frame, board, press, String(pins), screws, yokes].compactMap { $0 }.joined(separator: "/")
        let changed = viewport != signature
        viewport = signature
        var commands: [SpatialTransition] = []
        if changed {
            let active = Set(scene.spatialLayers.map(\.id) + scene.meshes3D.map(\.id))
            flights = flights.filter { active.contains($0.key) }
            commands = transmission(scene, at: now, running: !still && !paused)
        }
        for layer in scene.spatialLayers where layer.id.hasPrefix("his.update.") && layer.id.hasSuffix(".mount") {
            let key = layer.id
            let previous = flights[key]
            let target = layer.declared
            if !changed && (paused || previous?.to == target) { continue }
            if changed && !still && !paused && previous?.to == target && previous?.timeline.repeats == false {
                continue
            }
            let links = key == "his.update.links.mount" || key == "his.update.register.mount"
            var start = previous?.transform(at: now) ?? target
            if previous == nil && !inheriting && !paused && !next.hasSuffix(".ready") {
                start = Transform3D(anchor: target.anchor)
                if key == "his.update.core.mount" { start.scale = SIMD3(0,0,1) }
                if links {
                    start = target
                    start.opacity = 0
                    if key == "his.update.register.mount" {
                        start.rotationEuler.x = -1.5
                    }
                }
                if key.hasPrefix("his.update.link.") || key.hasPrefix("his.update.leaf.") {
                    start = target
                }
                if key == "his.update.carriage.hinges.mount" {
                    start = target
                    start.scale = SIMD3(0.12,0.12,1)
                    start.opacity = 0
                }
            }
            let locking = next.hasSuffix(".lock")
            let wrist = key.hasSuffix(".wrist.mount")
            let axle = key.hasSuffix(".axle.mount")
            let pawl = key.hasSuffix(".pawl.mount")
            let seconds: Float
            var delay: Double = 0
            if links {
                seconds = inheriting ? 0.13 : 0.42
                if !inheriting && start.opacity == 0 { delay = 0.63 }
            } else if inheriting {
                seconds = wrist || pawl ? 0.29 : axle ? 0.51 : 0.76
                delay = wrist || pawl ? 0 : axle ? 0.13 : 0.30
            } else if key.hasPrefix("his.update.carriage.") {
                seconds = 0.89
                if key.hasSuffix(".hinges.mount") { delay = 0.18 }
            } else if locking {
                seconds = wrist || pawl ? 0.27 : 0.39
                delay = wrist || pawl ? 0 : 0.14
            } else {
                seconds = pawl ? 0.26 : 0.32
            }
            // The return stroke starts at the counterweight. Stagger only
            // milestones; a continuous stream of byte offsets must never
            // push the start of a flight indefinitely into the future.
            if locking || inheriting {
                if key.hasPrefix("his.update.link.0.") { delay += 0.12 }
                if key.hasPrefix("his.update.link.1.") { delay += 0.04 }
                if key.hasPrefix("his.update.link.2.") { delay += 0.08 }
                if key == "his.update.disk.mount" || key == "his.update.battery.mount" { delay -= 0.09 }
            }
            let stop = paused ? start : target
            let snap = still || paused
            let timeline = GPUTimeline(startTime: now + (snap ? 0 : delay), duration: snap ? 0 : seconds,
                                       curve: inheriting || locking || links || pawl || key.hasPrefix("his.update.carriage.") ? .easeInOut : .easeOut)
            let flight = SpatialTransition(id: key, from: start, to: stop, timeline: timeline)
            flights[key] = flight
            commands.append(flight)
        }
        commands.append(contentsOf: advanceSplitFlaps(scene, at: now, changed: changed, still: still, paused: paused))
        commands.append(contentsOf: advanceFigureDrums(scene, at: now, changed: changed, still: still, paused: paused))
        // Under Reduce Motion (`still`) or pause, snap every residual numeric reaction flight to duration 0.
        if still || paused {
            let numericPrefixes = [
                "his.fdrop.", "his.faccel.", "his.fleaf.", "his.fbot.", "his.fshd",
                "his.fpawl", "his.spindlepulse.", "his.regkick.", "his.regdetent.",
                "his.regpawl", "his.regcarry"
            ]
            let layerMap = Dictionary(uniqueKeysWithValues: scene.spatialLayers.map { ($0.id, $0.declared) })
            let meshMap = Dictionary(uniqueKeysWithValues: scene.meshes3D.map { ($0.id, $0.transform) })
            for (id, existing) in flights where existing.timeline.duration > 0 || existing.timeline.repeats {
                guard numericPrefixes.contains(where: { id.hasPrefix($0) }) else { continue }
                let stop = paused ? existing.transform(at: now) : (layerMap[id] ?? meshMap[id] ?? existing.to)
                recordFlight(SpatialTransition(
                    id: id, from: stop, to: stop,
                    timeline: GPUTimeline(startTime: now, duration: 0, curve: .linear)
                ), into: &commands)
            }
        }
        guard changed else { return commands }
        let running = !still && !paused && !inheriting && !next.hasSuffix(".lock")
        let shafts: [(String, Float, Int)] = [("his.update.gear", 1, 36), ("his.update.escapement", -1, 18)]
        for (id, direction, teeth) in shafts {
            if running && flights[id]?.timeline.repeats == true { continue }
            guard let home = scene.meshes3D.first(where: { $0.id == id })?.transform else { continue }
            let start = flights[id]?.transform(at: now) ?? home
            var end = start
            let advance: Float = running ? 2 * .pi : next.hasSuffix(".lock") ? 0.26 * 36 / Float(teeth) : 0
            end.rotationEuler.z += direction * advance
            let duration: Float = running ? Float(teeth)*0.5 : still || paused ? 0 : 0.5
            let timeline = GPUTimeline(startTime: now, duration: duration,
                                       curve: running ? .linear : .easeOut, repeats: running)
            let flight = SpatialTransition(id: id, from: start, to: end, timeline: timeline)
            flights[id] = flight
            commands.append(flight)
        }
        return commands
    }

    // The case stays powered while the install clutch disengages. Wheels
    // and racks cover one tooth in the same interval, even across updates.
    private mutating func transmission(_ scene: RenderScene, at now: Double, running: Bool) -> [SpatialTransition] {
        var commands: [SpatialTransition] = []
        let seconds = Self.secondsPerTooth
        if let start = engagedAt, !running {
            accumulated += now-start
            engagedAt = nil
        } else if running && engagedAt == nil {
            engagedAt = now
        }
        let elapsed = accumulated + (now - (engagedAt ?? now))
        func run(_ id: String, _ home: Transform3D, turns: Float = 0, teeth: Int = 1, rack: Float = 0, axis: Int = 2) {
            if running && flights[id]?.timeline.repeats == true { return }
            var from = home
            let period = Double(Float(teeth)*seconds)
            let fraction = Float(elapsed.truncatingRemainder(dividingBy:period)/period)
            from.rotationEuler[axis] += turns*2*Float.pi*fraction
            from.translation.y += rack*HistoryCase.pitch*fraction
            var end = from
            if running {
                end.rotationEuler[axis] += turns * 2 * .pi
                end.translation.y += rack * HistoryCase.pitch
            }
            let timeline = GPUTimeline(startTime: now, duration: running ? Float(teeth)*seconds : 0,
                                       curve: .linear, repeats: running)
            let flight = SpatialTransition(id: id, from: from, to: end, timeline: timeline)
            flights[id] = flight
            commands.append(flight)
        }
        func parsedTeeth(_ id: String) -> Int? {
            for token in id.split(separator: ".") where token.hasPrefix("t") {
                if let value = Int(token.dropFirst()), value > 0 { return value }
            }
            return nil
        }
        func parsedDirection(_ id: String) -> Float {
            for token in id.split(separator: ".") {
                if token == "dn" { return -1 }
                if token == "dp" { return 1 }
            }
            return 1
        }
        let auxMap = Dictionary(uniqueKeysWithValues: HistoryGearTrain.auxiliaries.map { ($0.id, $0) })
        let wheelMap = Dictionary(uniqueKeysWithValues: HistoryGearTrain.wheels.map { ($0.id, $0) })
        for instance in scene.meshes3D {
            let id = instance.id
            if id.hasPrefix("his.spindle.") {
                run(id, instance.transform, turns: 1, teeth: parsedTeeth(id) ?? HistoryCase.toothCount, axis: 0)
            } else if id.hasPrefix("his.coupler.torsion.") {
                run(id, instance.transform, turns: 1, teeth: parsedTeeth(id) ?? 12, axis: 0)
            } else if id == "his.press.fly" {
                run(id, instance.transform, turns: 1, teeth: HistoryPress.teeth)
            } else if id == HistoryPress.idler.id {
                run(id, instance.transform, turns: -1, teeth: HistoryPress.idlerTeeth)
            } else if id.hasPrefix("his.case.pin.") {
                run(id, instance.transform, turns: 1, teeth: parsedTeeth(id) ?? HistoryCase.toothCount)
            } else if id.hasPrefix("his.case.aux.") {
                run(id, instance.transform, turns: -1, teeth: parsedTeeth(id) ?? 12)
            } else if let wheel = wheelMap[id] {
                run(wheel.id, instance.transform, turns: wheel.direction, teeth: wheel.teeth)
            } else if let aux = auxMap[id] {
                switch aux.kind {
                case let .balanceRing(_, hostTeeth, direction, _, _, _, _):
                    run(id, instance.transform, turns: -direction, teeth: hostTeeth)
                case let .worm(_, _, vertical, _, teeth, direction, _):
                    run(id, instance.transform, turns: direction, teeth: teeth, axis: vertical ? 1 : 0)
                default: break
                }
            } else if id.hasPrefix("his.aux.planet."), let satRange = id.range(of: ".sat.") {
                let baseID = String(id[..<satRange.lowerBound])
                if case let .planetary(_, _, direction, _, _, _, satTeeth, _) = auxMap[baseID]?.kind {
                    run(id, instance.transform, turns: -direction * 2, teeth: satTeeth)
                }
            }
        }
        for layer in scene.spatialLayers {
            let id = layer.id
            if id.hasPrefix("his.rack.") {
                run(id, layer.declared, rack: -1)
            } else if id.hasPrefix("his.press."), let index = Int(id.suffix(1)) {
                run(id, layer.declared, turns: HistoryPress.gains[index], teeth: HistoryPress.teeth)
            } else if id.hasPrefix("his.case.yoke."), let stage = Int(id.suffix(1)),
                      (0..<3).contains(stage) {
                run(id, layer.declared, turns: HistoryPress.gains[stage], teeth: parsedTeeth(id) ?? HistoryCase.toothCount)
            } else if (id.hasPrefix("his.coupler.piston.") || id.hasPrefix("his.coupler.shuttle.")),
                      let stage = Int(id.suffix(1)), (0..<3).contains(stage) {
                let dir = parsedDirection(id)
                run(id, layer.declared, turns: dir * HistoryPress.gains[stage], teeth: parsedTeeth(id) ?? 12)
            } else if id.hasPrefix("his.aux.piston."), let stage = Int(id.suffix(1)), (0..<3).contains(stage) {
                let baseID = String(id.dropLast(2))
                if case let .piston(_, hostTeeth, direction, _, _, _, _, _) = auxMap[baseID]?.kind {
                    run(id, layer.declared, turns: direction * HistoryPress.gains[stage], teeth: hostTeeth)
                }
            } else if id.hasPrefix("his.aux.planet."), id.hasSuffix(".carrier") {
                let baseID = String(id.dropLast(".carrier".count))
                if case let .planetary(_, hostTeeth, direction, _, _, _, _, _) = auxMap[baseID]?.kind {
                    run(id, layer.declared, turns: direction, teeth: hostTeeth)
                }
            }
        }
        return commands
    }

    // MARK: - Deus Ex Numeric Change Visual Language v1.0 GPU Physics

    private static func parseFlapID(_ id: String) -> (counterID: String, row: Int, place: Int)? {
        guard id.hasPrefix("his.flap.") else { return nil }
        let body = id.dropFirst("his.flap.".count)
        guard let lastDot = body.lastIndex(of: "."),
              let place = Int(body[body.index(after: lastDot)...]) else { return nil }
        let beforePlace = body[..<lastDot]
        guard let rowDot = beforePlace.lastIndex(of: "."),
              let row = Int(beforePlace[beforePlace.index(after: rowDot)...]) else { return nil }
        let counterID = String(beforePlace[..<rowDot])
        return (counterID, row, place)
    }

    private static func parseFigureID(_ id: String) -> (row: Int, col: Int)? {
        guard id.hasPrefix("his.figure.") else { return nil }
        let parts = id.dropFirst("his.figure.".count).split(separator: ".")
        guard parts.count == 2, let row = Int(parts[0]), let col = Int(parts[1]) else { return nil }
        return (row, col)
    }

    private static func decodeFlapDigit(_ rotX: Float) -> Int {
        let raw = Int((-rotX * 5 / .pi).rounded())
        return ((raw % 10) + 10) % 10
    }

    private static func decodeFigureDigit(_ rotY: Float) -> Int {
        let raw = Int((-rotY / (.pi / 5)).rounded())
        return ((raw % 10) + 10) % 10
    }

    private static func effectiveMagnitude(oldValue: Int, newValue: Int) -> Int {
        var a = oldValue, b = newValue
        while a != b && a % 10 == b % 10 {
            a /= 10
            b /= 10
        }
        return abs(b - a)
    }

    private mutating func recordFlight(_ flight: SpatialTransition, into commands: inout [SpatialTransition]) {
        flights[flight.id] = flight
        commands.append(flight)
    }

    private mutating func advanceSplitFlaps(
        _ scene: RenderScene,
        at now: Double,
        changed: Bool,
        still: Bool,
        paused: Bool
    ) -> [SpatialTransition] {
        var commands: [SpatialTransition] = []
        let layerMap = Dictionary(uniqueKeysWithValues: scene.spatialLayers.map { ($0.id, $0.declared) })
        let meshMap = Dictionary(uniqueKeysWithValues: scene.meshes3D.map { ($0.id, $0.transform) })

        // Group `his.flap.<counterID>.<row>.<place>` by `(counterID, row)`.
        struct FlapItem {
            let id: String
            let counterID: String
            let row: Int
            let place: Int
            let digit: Int
            let target: Transform3D
        }
        var grouped: [String: [FlapItem]] = [:]
        for mesh in scene.meshes3D where mesh.id.hasPrefix("his.flap.") {
            guard let parsed = Self.parseFlapID(mesh.id) else { continue }
            let rowKey = "\(parsed.counterID).\(parsed.row)"
            let item = FlapItem(
                id: mesh.id, counterID: parsed.counterID, row: parsed.row, place: parsed.place,
                digit: Self.decodeFlapDigit(mesh.transform.rotationEuler.x), target: mesh.transform
            )
            grouped[rowKey, default: []].append(item)
        }

        let peakShadow: Float = HistoryRenderMode.increaseContrast ? 0.24 : 0.56
        var pulsedCounters: [String: HistoryNumericPhysics.Profile] = [:]

        for (rowKey, items) in grouped {
            let ordered = items.sorted { $0.place > $1.place }
            let newRowVal = ordered.reduce(0) { acc, item in
                acc > 100_000_000 ? acc : acc * 10 + item.digit
            }
            let oldRowVal = lastFlapRowValues[rowKey]
            lastFlapRowValues[rowKey] = newRowVal
            let rowMag = oldRowVal.map { Self.effectiveMagnitude(oldValue: $0, newValue: newRowVal) } ?? 0

            var rowProfile: HistoryNumericPhysics.Profile?
            var rowCounterID: String?
            var rowIdx: Int?

            for item in ordered {
                let target = item.target
                let previous = flights[item.id]
                let prevDigit = lastFlapDigits[item.id]
                lastFlapDigits[item.id] = item.digit

                if !changed && (paused || (previous?.to == target && prevDigit == item.digit)) { continue }
                let digitChanged = prevDigit != nil && prevDigit != item.digit
                let moving = !still && !paused && digitChanged
                let isTransfer = item.counterID == "update"
                let mag = max(1, rowMag > 0 ? rowMag : abs(item.digit - (prevDigit ?? item.digit)))
                let profile = HistoryNumericPhysics.profile(magnitude: mag, isTransfer: isTransfer)

                if !moving {
                    // Cold start, unchanged digit on signature refresh, Reduce Motion, or pause: snap cleanly.
                    let stop = paused ? (previous?.transform(at: now) ?? target) : target
                    recordFlight(SpatialTransition(id: item.id, from: stop, to: stop,
                                                   timeline: GPUTimeline(startTime: now, duration: 0, curve: .linear)),
                                 into: &commands)
                    for prefix in ["his.fdrop.", "his.faccel."] {
                        let lid = prefix + item.id
                        if let declared = layerMap[lid] {
                            recordFlight(SpatialTransition(id: lid, from: declared, to: declared,
                                                           timeline: GPUTimeline(startTime: now, duration: 0, curve: .linear)),
                                         into: &commands)
                        }
                    }
                    continue
                }

                rowProfile = profile
                rowCounterID = item.counterID
                rowIdx = item.row
                if let existing = pulsedCounters[item.counterID] {
                    if profile.spindlePulseRadians > existing.spindlePulseRadians {
                        pulsedCounters[item.counterID] = profile
                    }
                } else {
                    pulsedCounters[item.counterID] = profile
                }

                // Collect intermediate burst leaves (`his.fleaf.<k>.<counterID>.<row>.<place>`) + final `item.id`.
                var leafIDs: [String] = []
                for k in 0..<2 {
                    let extraID = "his.fleaf.\(k).\(item.counterID).\(item.row).\(item.place)"
                    if meshMap[extraID] != nil { leafIDs.append(extraID) }
                }
                leafIDs.append(item.id)

                let totalLeaves = leafIDs.count
                let leafDur: Float = totalLeaves == 1
                    ? profile.duration
                    : profile.duration / (1 + Float(totalLeaves - 1) * HistoryNumericPhysics.flapBurstOverlap)
                let dropDur = leafDur * HistoryNumericPhysics.flapDropFraction
                let recoilDur = leafDur * (1 - HistoryNumericPhysics.flapDropFraction)
                var finalDropEnd: Double = now + Double(dropDur)

                for (k, leafID) in leafIDs.enumerated() {
                    let isFinal = k == totalLeaves - 1
                    let leafStart = now + Double(Float(k) * leafDur * HistoryNumericPhysics.flapBurstOverlap)
                    // Only the final leaf performs the post-impact stopper recoil; intermediate burst leaves
                    // land flat at `-π` and vanish cleanly right as the succeeding leaf lands over them!
                    let recoil: Float = isFinal ? profile.flapRecoilRadians : 0
                    let span = Float.pi + recoil
                    if isFinal { finalDropEnd = leafStart + Double(dropDur) }

                    // Layer 1 (linear) + Layer 2 (easeOut) = exact ballistic gravity acceleration
                    // `-(π + recoil) * (1.5 u² - 0.5 u³)` from 0° to -(180° + recoil) at peak impact speed!
                    if let dropDeclared = layerMap["his.fdrop." + leafID] {
                        var dropFrom = dropDeclared
                        dropFrom.rotationEuler.x = 1.5 * span
                        recordFlight(SpatialTransition(
                            id: "his.fdrop." + leafID, from: dropFrom, to: dropDeclared,
                            timeline: GPUTimeline(startTime: leafStart, duration: dropDur, curve: .linear)
                        ), into: &commands)
                    }
                    if let accelDeclared = layerMap["his.faccel." + leafID] {
                        var accelFrom = accelDeclared
                        accelFrom.rotationEuler.x = -0.5 * span
                        recordFlight(SpatialTransition(
                            id: "his.faccel." + leafID, from: accelFrom, to: accelDeclared,
                            timeline: GPUTimeline(startTime: leafStart, duration: dropDur, curve: .easeOut)
                        ), into: &commands)
                    }
                    if let leafTarget = meshMap[leafID] {
                        if !isFinal {
                            // Stay opaque until the next leaf (`k + 1`) lands on the lower half, then vanish
                            // cleanly so the lower-Z succeeding leaf takes over the visible bottom face.
                            let nextLeafDropEnd = now + Double(Float(k + 1) * leafDur * HistoryNumericPhysics.flapBurstOverlap + dropDur)
                            var leafFrom = leafTarget
                            leafFrom.opacity = 1
                            var leafTo = leafTarget
                            leafTo.opacity = 0
                            recordFlight(SpatialTransition(
                                id: leafID, from: leafFrom, to: leafTo,
                                timeline: GPUTimeline(startTime: max(leafStart + Double(dropDur), nextLeafDropEnd - 0.006),
                                                      duration: 0.006, curve: .linear)
                            ), into: &commands)
                        } else {
                            var leafFrom = leafTarget
                            leafFrom.rotationEuler.x = leafTarget.rotationEuler.x - recoil
                            recordFlight(SpatialTransition(
                                id: leafID, from: leafFrom, to: leafTarget,
                                timeline: GPUTimeline(startTime: leafStart + Double(dropDur), duration: recoilDur, curve: .easeOut)
                            ), into: &commands)
                        }
                    }
                }

                // Hold old bottom half opaque until the final falling leaf lands over it.
                let botID = "his.fbot.\(item.counterID).\(item.row).\(item.place)"
                if let botDeclared = meshMap[botID] {
                    var botFrom = botDeclared
                    botFrom.opacity = 1
                    var botTo = botDeclared
                    botTo.opacity = 0
                    recordFlight(SpatialTransition(
                        id: botID, from: botFrom, to: botTo,
                        timeline: GPUTimeline(startTime: finalDropEnd, duration: 0.004, curve: .linear)
                    ), into: &commands)
                }

                // Dynamic falling shadow growing downward from the center hinge as the leaf passes overhead.
                let shdInID = "his.fshdin.\(item.counterID).\(item.row).\(item.place)"
                let shdOutID = "his.fshd.\(item.counterID).\(item.row).\(item.place)"
                if let shdInDeclared = layerMap[shdInID], let shdOutDeclared = meshMap[shdOutID] {
                    var inFrom = shdInDeclared
                    inFrom.scale.y = 0.06
                    inFrom.opacity = 0
                    var inTo = shdInDeclared
                    inTo.scale.y = 1.0
                    inTo.opacity = peakShadow
                    recordFlight(SpatialTransition(
                        id: shdInID, from: inFrom, to: inTo,
                        timeline: GPUTimeline(startTime: now + Double(profile.duration * 0.12),
                                              duration: profile.duration * 0.44, curve: .easeOut)
                    ), into: &commands)

                    var outFrom = shdOutDeclared
                    outFrom.opacity = 1
                    var outTo = shdOutDeclared
                    outTo.opacity = 0
                    recordFlight(SpatialTransition(
                        id: shdOutID, from: outFrom, to: outTo,
                        timeline: GPUTimeline(startTime: now + Double(profile.duration * 0.60),
                                              duration: profile.duration * 0.30, curve: .easeOut)
                    ), into: &commands)
                }
            }

            // Side brass detent pawl kick (`~14°` lift on release, crisp click home at stopper impact).
            if let profile = rowProfile, let counterID = rowCounterID, let row = rowIdx {
                let upID = "his.fpawlup.\(counterID).\(row)"
                let downID = "his.fpawl.\(counterID).\(row)"
                if let upDecl = layerMap[upID], let downDecl = meshMap[downID] {
                    var upFrom = upDecl
                    upFrom.rotationEuler.z = -HistoryNumericPhysics.pawlLiftRadians
                    recordFlight(SpatialTransition(
                        id: upID, from: upFrom, to: upDecl,
                        timeline: GPUTimeline(startTime: now, duration: profile.duration * 0.24, curve: .easeOut)
                    ), into: &commands)

                    var downFrom = downDecl
                    downFrom.rotationEuler.z = HistoryNumericPhysics.pawlLiftRadians
                    recordFlight(SpatialTransition(
                        id: downID, from: downFrom, to: downDecl,
                        timeline: GPUTimeline(startTime: now + Double(profile.duration * 0.78),
                                              duration: profile.duration * 0.22, curve: .easeOut)
                    ), into: &commands)
                }
            }
        }

        // Adjacent inline spindle torque pulse (`+35%..+60%` brief surge around X, zero phase jump).
        if !still && !paused {
            for (counterID, profile) in pulsedCounters {
                let prefix = "his.spindlepulse.his.spindle.\(counterID)."
                for layer in scene.spatialLayers where layer.id.hasPrefix(prefix) {
                    let prevPhase = spindlePulsePhase[layer.id] ?? 0
                    let nextPhase = prevPhase + profile.spindlePulseRadians
                    spindlePulsePhase[layer.id] = nextPhase
                    var from = layer.declared
                    from.rotationEuler.x = prevPhase
                    var to = layer.declared
                    to.rotationEuler.x = nextPhase
                    recordFlight(SpatialTransition(
                        id: layer.id, from: from, to: to,
                        timeline: GPUTimeline(startTime: now, duration: profile.duration, curve: .easeOut)
                    ), into: &commands)
                }
            }
        }
        return commands
    }

    private mutating func advanceFigureDrums(
        _ scene: RenderScene,
        at now: Double,
        changed: Bool,
        still: Bool,
        paused: Bool
    ) -> [SpatialTransition] {
        var commands: [SpatialTransition] = []
        let layerMap = Dictionary(uniqueKeysWithValues: scene.spatialLayers.map { ($0.id, $0.declared) })
        let meshMap = Dictionary(uniqueKeysWithValues: scene.meshes3D.map { ($0.id, $0.transform) })

        struct DrumItem {
            let id: String
            let row: Int
            let col: Int
            let digit: Int
            let target: Transform3D
        }
        var byRow: [Int: [DrumItem]] = [:]
        for mesh in scene.meshes3D where mesh.id.hasPrefix("his.figure.") {
            guard let parsed = Self.parseFigureID(mesh.id) else { continue }
            byRow[parsed.row, default: []].append(DrumItem(
                id: mesh.id, row: parsed.row, col: parsed.col,
                digit: Self.decodeFigureDigit(mesh.transform.rotationEuler.y),
                target: mesh.transform
            ))
        }

        var activePawlCols: [Int: (start: Double, duration: Float)] = [:]
        var activeCarryCols: [Int: (strikeTime: Double, duration: Float)] = [:]

        for row in byRow.keys.sorted() {
            let cols = byRow[row]!.sorted { $0.col < $1.col }
            let colCount = cols.count
            let newRowVal: Int64 = cols.reduce(0) { $0 * 10 + Int64($1.digit) }
            let oldRowVal = lastFigureRowValues[row]
            lastFigureRowValues[row] = newRowVal

            let rowSign: Int
            let rowMag: Int
            if let oldRowVal {
                rowSign = newRowVal > oldRowVal ? 1 : (newRowVal < oldRowVal ? -1 : 0)
                rowMag = Int(min(Int64(Int.max), abs(newRowVal - oldRowVal)))
            } else {
                rowSign = 0
                rowMag = 0
            }
            let profile = HistoryNumericPhysics.profile(magnitude: max(1, rowMag), isTransfer: false)
            let (carryDelays, carriedCols) = oldRowVal.map {
                HistoryNumericPhysics.genevaCarryDelays(
                    oldValue: $0, newValue: newRowVal, columnCount: colCount,
                    stepDuration: Double(profile.duration)
                )
            } ?? (Array(repeating: 0.0, count: colCount), [])

            for (pos, item) in cols.enumerated() {
                let target = item.target
                let previous = flights[item.id]
                let prevDigit = lastFigureDigits[item.id]
                lastFigureDigits[item.id] = item.digit

                if !changed && (paused || (previous?.to == target && prevDigit == item.digit)) { continue }
                let digitChanged = prevDigit != nil && prevDigit != item.digit
                let moving = !still && !paused && digitChanged

                if !moving {
                    let stop = paused ? (previous?.transform(at: now) ?? target) : target
                    recordFlight(SpatialTransition(id: item.id, from: stop, to: stop,
                                                   timeline: GPUTimeline(startTime: now, duration: 0, curve: .linear)),
                                 into: &commands)
                    for prefix in ["his.regkick.", "his.regdetent."] {
                        let lid = "\(prefix)\(item.row).\(item.col)"
                        if let decl = layerMap[lid] {
                            recordFlight(SpatialTransition(id: lid, from: decl, to: decl,
                                                           timeline: GPUTimeline(startTime: now, duration: 0, curve: .linear)),
                                         into: &commands)
                        }
                    }
                    continue
                }

                // Signed mechanical drum rotation (`rowSign > 0` strictly forward, `< 0` strictly reverse).
                let steps = HistoryNumericPhysics.drumSignedSteps(from: prevDigit!, to: item.digit, rowSign: rowSign)
                let delta = -Float(steps) * (.pi / 5)
                var start = target
                start.rotationEuler.y = target.rotationEuler.y - delta

                let colDelay = pos < carryDelays.count ? carryDelays[pos] : 0
                let colStart = now + colDelay
                let sweepDur = profile.duration * HistoryNumericPhysics.drumSweepFraction
                let detentDur = profile.duration * (1 - HistoryNumericPhysics.drumSweepFraction)

                recordFlight(SpatialTransition(
                    id: item.id, from: start, to: target,
                    timeline: GPUTimeline(startTime: colStart, duration: sweepDur, curve: .easeInOut)
                ), into: &commands)

                // Geneva detent overshoot (`~2°`) + crisp snap-back (`his.regkick` + `his.regdetent`).
                let stepSign: Float = steps >= 0 ? 1 : -1
                let kickID = "his.regkick.\(item.row).\(item.col)"
                let detentID = "his.regdetent.\(item.row).\(item.col)"
                if let kickDecl = layerMap[kickID], let detentDecl = layerMap[detentID] {
                    var kickFrom = kickDecl
                    kickFrom.rotationEuler.y = stepSign * profile.drumDetentRadians
                    recordFlight(SpatialTransition(
                        id: kickID, from: kickFrom, to: kickDecl,
                        timeline: GPUTimeline(startTime: colStart, duration: sweepDur, curve: .easeInOut)
                    ), into: &commands)

                    var detentFrom = detentDecl
                    detentFrom.rotationEuler.y = -stepSign * profile.drumDetentRadians
                    recordFlight(SpatialTransition(
                        id: detentID, from: detentFrom, to: detentDecl,
                        timeline: GPUTimeline(startTime: colStart + Double(sweepDur), duration: detentDur, curve: .easeOut)
                    ), into: &commands)
                }

                if let cur = activePawlCols[item.col] {
                    activePawlCols[item.col] = (min(cur.start, colStart), max(cur.duration, profile.duration))
                } else {
                    activePawlCols[item.col] = (colStart, profile.duration)
                }

                if carriedCols.contains(pos) {
                    let strikeTime = colStart + Double(profile.duration) * HistoryNumericPhysics.genevaCarryStrikeFraction
                    activeCarryCols[item.col] = (strikeTime, profile.duration * 0.55)
                }
            }
        }

        // Top brass detent pawl kick (`~14°`) per moving drum column.
        for (col, timing) in activePawlCols {
            let upID = "his.regpawlup.\(col)"
            let downID = "his.regpawl.\(col)"
            if let upDecl = layerMap[upID], let downDecl = meshMap[downID] {
                var upFrom = upDecl
                upFrom.rotationEuler.z = -HistoryNumericPhysics.pawlLiftRadians
                recordFlight(SpatialTransition(
                    id: upID, from: upFrom, to: upDecl,
                    timeline: GPUTimeline(startTime: timing.start, duration: timing.duration * 0.22, curve: .easeOut)
                ), into: &commands)

                var downFrom = downDecl
                downFrom.rotationEuler.z = HistoryNumericPhysics.pawlLiftRadians
                recordFlight(SpatialTransition(
                    id: downID, from: downFrom, to: downDecl,
                    timeline: GPUTimeline(startTime: timing.start + Double(timing.duration * 0.78),
                                          duration: timing.duration * 0.22, curve: .easeOut)
                ), into: &commands)
            }
        }

        // Rocking red carry lever (`~18°`) striking the left neighbor column at exact 75% carry instant.
        for (col, timing) in activeCarryCols {
            let upID = "his.regcarryup.\(col)"
            let downID = "his.regcarry.\(col)"
            if let upDecl = layerMap[upID], let downDecl = meshMap[downID] {
                var upFrom = upDecl
                upFrom.rotationEuler.z = HistoryNumericPhysics.carryLeverStrikeRadians
                recordFlight(SpatialTransition(
                    id: upID, from: upFrom, to: upDecl,
                    timeline: GPUTimeline(startTime: timing.strikeTime - 0.025, duration: 0.032, curve: .easeOut)
                ), into: &commands)

                var downFrom = downDecl
                downFrom.rotationEuler.z = -HistoryNumericPhysics.carryLeverStrikeRadians
                recordFlight(SpatialTransition(
                    id: downID, from: downFrom, to: downDecl,
                    timeline: GPUTimeline(startTime: timing.strikeTime + 0.012, duration: max(0.05, timing.duration * 0.65), curve: .easeOut)
                ), into: &commands)
            }
        }
        return commands
    }
}
