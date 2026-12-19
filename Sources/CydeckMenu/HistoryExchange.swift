import CydeckCore
import Foundation
import Swiftal

extension UpdateNotice {
    var isPrimingHistory: Bool {
        if case .arriving(_, .greatestFiniteMagnitude) = transit { return true }
        return false
    }

    var transferPercent: Int {
        switch phase {
        case .downloading(let n): min(100, max(0, n))
        case .offline: lastTransfer ?? 0
        case .available, .checking: 0
        default: 100
        }
    }
}

/// The main assembly and HUD share a camera and input plane. The desktop
/// remains visible through the mechanism at every stage.
struct HistoryExchange: SwiftalView {
    let notice: UpdateNotice
    let size: Size2D
    let compact: Bool
    let schematic: SwiftalMacSchematic
    let language: L10n.Language
    let install: @Sendable () -> Void

    private var pose: HistoryPlacement { .init(notice, compact: compact, size: size) }

    var body: some SwiftalView {
        L10n.withLocale(language.rawValue) {
            HistoryRenderMode.$increaseContrast.withValue(schematic.options.increaseContrast) {
                instrument
            }
        }
    }

    private var instrument: AnySwiftalView {
        let p = pose
        let mode: String
        if notice.isPrimingHistory { mode = "prime" }
        else if schematic.options.reduceMotion { mode = "still" }
        else { mode = p.paused ? "paused" : p.stage.rawValue }
        let stage = p.boardSize
        let offset = EdgeInsets(top: p.center.y - stage.height/2, leading: p.center.x - stage.width/2)
        var camera = Camera3D.standard2D(viewport: size)
        camera.orthographic = true
        let title = notice.canInstall ? L10n.text("update.installAction") : notice.phase.title
        let label: String
        switch notice.phase {
        case .downloading: label = "\(title)  \(notice.transferPercent)%"
        case .ready: label = L10n.text("update.coreHint")
        case .offline: label = L10n.text("update.autoRetry")
        default: label = title
        }
        let summary = [label, notice.versionLine, notice.inspection?.name].compactMap { $0 }.joined(separator: ", ")
        return AnySwiftalView(Viewport3D(id: "his.exchange." + mode, camera: camera, depthBuffer: .automatic) {
            Surface3D(id: "his.instrument", transform: Transform3D(opacity: notice.isPrimingHistory ? 0 : 1)) {
                ZStack(alignment: .topLeading) {
                    Surface3D(id: "his.sheet", transform: Transform3D(translation: SIMD3(0,0,-60))) {
                        HistoryCounter(id:"update",size:size,exposed:!compact) { out in
                            let bounds = out.bounds
                            L10n.withLocale(language.rawValue) { drawing(&out, bounds, label) }
                        }
                    }
                    .accessibility(identifier: "update.status", label: summary, role: .staticText)
                    if compact {
                        HistoryGearTrain(size: stage, compact: true).padding(offset)
                        HistoryServiceBayRails(pose: p, contrast: schematic.options.increaseContrast)
                        HistoryParts(scene: schematic, size: stage, exchange: p).padding(offset)
                    } else {
                        HistoryCase(size: size, reduced: schematic.options.reduceMotion, exchange: true)
                        HistoryCouplings(pose: p, progress: Float(notice.transferPercent)/100)
                        HistoryServiceBayRails(pose: p, contrast: schematic.options.increaseContrast)
                        carriage(p)
                        if p.hasRegister {
                            Surface3D(id: "his.update.register.mount", transform: p.registerPose) {
                                HistoryFigureBank(notice: notice, size: size, language: language)
                            }.frame(width: size.width, height: size.height)
                        }
                    }
                    Surface3D(id: "his.update.carriage.hinges.mount", transform: p.linkageMount) {
                        ZStack(alignment: .topLeading) {
                            HistoryShutter(pose: p)
                            ForEach(0..<4, id: \.self) { index in
                                HistoryLinkage(pose: p, notice: notice, index: index)
                            }
                            HistoryBrakePawl(pose: p, contrast: schematic.options.increaseContrast)
                        }.frame(width: size.width, height: size.height)
                    }.frame(width: size.width, height: size.height)
                    HistoryCartridge(pose: p, notice: notice, contrast: schematic.options.increaseContrast)
                    if notice.canInstall {
                        let side = max(44, 1.76 * p.radius)
                        Canvas { _, _ in }.frame(width: side, height: side)
                            .focusable(id: "update.install", action: install)
                            .cursor(.pointingHand)
                            .accessibility(identifier: "update.install", label: title, help: notice.versionLine, role: .button)
                            .padding(EdgeInsets(top: p.center.y - side/2, leading: p.center.x - side/2))
                    }
                }.frame(width: size.width, height: size.height)
            }.frame(width: size.width, height: size.height)
        }.frame(width: size.width, height: size.height))
    }

    // Both planes leave the same seats as the live board. Only the train
    // magnifies, so the readouts stay legible at the edges of their travel.
    private func carriage(_ p: HistoryPlacement) -> some SwiftalView {
        let stage = p.boardSize
        let origin = EdgeInsets(top: p.home.y-stage.height/2, leading: p.home.x-stage.width/2)
        return ZStack(alignment: .topLeading) {
            Surface3D(id: "his.update.carriage.train.mount", transform: p.carriage(gears: true)) {
                HistoryGearTrain(size: stage, railSpan: p.stage == .inherit ? stage.width - 12 : size.width - 42, railScale: 1)
            }.frame(width: stage.width, height: stage.height)
            Surface3D(id: "his.update.carriage.board.mount", transform: p.carriage(gears: false)) {
                HistoryParts(scene: schematic, size: stage, exchange: p)
            }.frame(width: stage.width, height: stage.height)
        }.frame(width: stage.width, height: stage.height).padding(origin)
    }

    private func drawing(_ out: inout PrimitiveEmitter, _ f: Rect2D, _ title: String) {
        typealias Paper = HistorySheet
        let p = pose
        let cx = f.x+p.center.x, cy = f.y+p.center.y
        let ink = Paper.ink, rule = Paper.rule
        let accent = notice.phase == .offline ? Paper.cursor : Paper.teal
        let margin: Float = compact ? 8 : 21
        let left = f.x + margin, width = f.width - 2*margin
        func box(_ y: Float, _ height: Float) -> Rect2D {
            Rect2D(x: left, y: y, width: width, height: height)
        }
        func text(_ string: String, _ rect: Rect2D, _ size: Float, _ color: ColorRGBA, _ alignment: TextAlignment = .leading) {
            out.sheetText(string, rect, FontSpec(size: size, weight: .bold, monospacedDigits: true), color, alignment: alignment)
        }
        if !compact {
            let shaft = left + width*0.28
            HistoryChassis.rod(&out,.init(x:shaft,y:f.y+22),.init(x:shaft,y:f.y+120),gauge:4)
            HistoryChassis.rod(&out,.init(x:shaft,y:f.maxY-166),.init(x:shaft,y:f.maxY-33),gauge:4)
            text(PanelAppearance.his.title + "    /    CYDECK", box(f.y+18,18), 11, accent)
            text(notice.phase.title, box(f.y+39,36), 24, ink)
            text(notice.versionLine, box(f.y+78,22), 14, Paper.detail)
            out.roundedRect(box(f.y+108,1), fill: ink)
            let base = f.maxY-161
            out.roundedRect(box(base,1), fill: ink)
            let info = notice.release.map { "DMG    /    " + String(format: "%.1f MB", Double($0.bytes)/1e6) }
            text(info ?? "Cydeck", box(base+7,18), 11, Paper.detail)
            text("\(notice.transferPercent)%", box(base+7,18), 12, accent, .trailing)
            let checks = UpdateInstaller.Check.allCases
            let pitch = width / Float(checks.count)
            let activeIdx = notice.inspection.flatMap { checks.firstIndex(of: $0) }
            for (i, check) in checks.enumerated() {
                let active = notice.inspection == check
                let sealed = notice.canInstall || p.stage == .lock || p.stage == .inherit
                let passed = sealed || (p.stage == .inspect && activeIdx.map { i < $0 } ?? false)
                let depressed = active || passed
                let x = left + Float(i)*pitch
                let frame = Rect2D(x: x, y: base + 40 + (depressed ? 2 : 0), width: pitch - 2, height: 24)
                HistoryChassis.key(&out, frame, depressed: depressed)
                let labelColor = active ? HistoryMechanism.ivory : passed ? Paper.teal : Paper.detail
                text(check.name, frame, 10, labelColor, .center)
            }
            if let digest = notice.release?.digest, digest.hasPrefix("sha256:") {
                text(String(digest.dropFirst(7).prefix(12)) + " ··· " + digest.suffix(12), box(base+71,16), 11, Paper.detail, .center)
            }
        }
        let y = compact ? f.maxY - 24 : f.maxY - 54
        let caption = compact ? box(y,21) : box(y,32)
        if compact { out.chamferRect(caption, cut: 3, fill: ink) }
        let status = notice.inspection.map { title + " · " + $0.name } ?? title
        text(status, caption, compact ? 11 : 14, compact ? (notice.canInstall ? HistoryMechanism.ivory : Paper.paper) : accent, .center)
        let track = box(compact ? y-4 : f.maxY-130, 3)
        out.roundedRect(track, fill: rule)
        if notice.transferPercent > 0 {
            out.roundedRect(Rect2D(x: left, y: track.y, width: width*Float(notice.transferPercent)/100, height: 3), fill: accent)
        }
        let r = p.radius
        guard p.spread > 0.12 else { return }
        for i in 0..<60 {
            let angle = Float(i)*Float.pi/30
            let v = SIMD2(cos(angle),sin(angle))
            let tick: Float = i.isMultiple(of: 5) ? 6 : 2
            let a = r+2, b = a+(compact ? tick*0.55 : tick)
            out.line(from: Point2D(x: cx+v.x*a,y: cy+v.y*a), to: Point2D(x: cx+v.x*b,y: cy+v.y*b),
                     color: compact ? HistoryMechanism.brass : Paper.detail, width: 1, glow: 0)
        }
        for sign: Float in [-1,1] {
            for i in -1...1 {
                let x = cx+sign*(r+10), end = cx+sign*width*0.38
                let dy = Float(i)*r*0.5
                out.line(from: Point2D(x: x,y: cy+dy), to: Point2D(x: end,y: cy+dy), color: rule, width: 1, glow: 0)
            }
        }
    }
}

extension UpdateInstaller.Check {
    var name: String {
        switch self {
        case .digest: "SHA-256"
        case .signature: "DMG"
        case .bundle: "Cydeck.app"
        case .gatekeeper: "Gatekeeper"
        }
    }
}

private struct HistoryServiceBayRails: SwiftalView {
    let pose: HistoryPlacement
    let contrast: Bool

    var body: some SwiftalView {
        let size = pose.size
        let stowed = pose.stage == .inherit
        let transform = Transform3D(
            translation: SIMD3(0, 0, stowed ? -54 : 0),
            scale: .one,
            opacity: stowed ? 0 : 1
        )
        return Surface3D(id: "his.update.rails.mount", transform: transform) {
            Scene3D(id: "his.update.rails") { f in
                HistoryMechanism.serviceBayRails(
                    center: Point2D(x: f.x + pose.center.x, y: f.y + pose.center.y),
                    boardSize: pose.boardSize,
                    radius: pose.radius,
                    compact: pose.compact,
                    contrast: contrast
                )
            }.frame(width: size.width, height: size.height)
        }.frame(width: size.width, height: size.height)
    }
}

private struct HistoryBrakePawl: SwiftalView {
    let pose: HistoryPlacement
    let contrast: Bool

    var body: some SwiftalView {
        let size = pose.size
        let c = pose.center
        let r = pose.radius
        let pivot = Point2D(x: c.x + r * 1.06, y: c.y - r * 0.56)
        let anchor = SIMD3(pivot.x / max(1, size.width), pivot.y / max(1, size.height), 0)
        let stowed = pose.stage == .inherit
        let engaged = pose.paused
        let pawlAngle: Float = engaged ? 0 : -HistoryPlacement.brakeEngageRadians
        return Surface3D(id: "his.brake.kick", transform: Transform3D(anchor: anchor)) {
            Surface3D(id: "his.brake.pawl", transform: Transform3D(
                translation: SIMD3(0, 0, stowed ? -44 : 14),
                rotationEuler: SIMD3(0, 0, pawlAngle),
                scale: .one,
                anchor: anchor,
                opacity: stowed ? 0 : 1
            )) {
                Scene3D(id: "his.brake.mesh") { f in
                    HistoryMechanism.brakePawl(
                        at: Point2D(x: f.x + pivot.x, y: f.y + pivot.y),
                        radius: r,
                        engaged: engaged,
                        contrast: contrast
                    )
                }.frame(width: size.width, height: size.height)
            }.frame(width: size.width, height: size.height)
        }.frame(width: size.width, height: size.height)
    }
}

private struct HistoryCartridge: SwiftalView {
    let pose: HistoryPlacement
    let notice: UpdateNotice
    let contrast: Bool

    var body: some SwiftalView {
        let r = pose.radius
        let c = pose.center
        let size = pose.size
        let version = notice.release?.version ?? CydeckVersion.current
        return Surface3D(id: "his.update.core.mount", transform: pose.corePose) {
            ZStack(alignment: .topLeading) {
                Scene3D(id: "his.update.liftposts") { f in
                    HistoryMechanism.liftPosts(Point2D(x: f.x + c.x, y: f.y + c.y), radius: r, contrast: contrast)
                }.frame(width: size.width, height: size.height)
                Scene3D(id: "his.update.gear") { _ in
                    HistoryMechanism.wheel(center: c, radius: r, teeth: 36)
                }
                Scene3D(id: "his.update.escapement", transform: Transform3D(translation: SIMD3(0,0,2))) { _ in
                    HistoryMechanism.wheel(center: c, radius: r*0.63, teeth: 18)
                }
                Surface3D(id: "his.update.focus", transform: Transform3D(anchor: SIMD3(c.x/size.width,c.y/size.height,0))) {
                    ZStack(alignment: .topLeading) {
                        Scene3D(id: "his.update.brass", transform: Transform3D(translation: SIMD3(0,0,6))) { _ in
                            HistoryMechanism.cartridge(c, r*0.51, contrast: contrast)
                        }
                        Surface3D(id: "his.update.engraving", transform: Transform3D(translation: SIMD3(0,0,7))) {
                            Canvas(size: size) { _, out in
                                let gold = HistoryMechanism.ivory
                                let text = Rect2D(x: c.x-r*0.48, y: c.y-9, width: r*0.96, height: 18)
                                out.sheetText(version, text, FontSpec(size: r*0.21, weight: .bold, monospacedDigits: true),
                                              gold, alignment: .center)
                                for sign: Float in [-1,1] {
                                    let y = c.y+sign*r*0.31
                                    out.roundedRect(Rect2D(x: c.x-r*0.19,y: y,width: r*0.38,height: 1), fill: gold)
                                }
                            }
                        }
                    }.frame(width: size.width, height: size.height)
                }
            }.frame(width: size.width, height: size.height)
        }.frame(width: size.width, height: size.height)
    }
}
