import AppKit
import Combine
import Swiftal

/// Keep retries and status in the badge. A verified package owns the install action
/// whenever the alert or system view can show the signal.
struct UpdateCard: SwiftalView {
    static let badgeHeight: Float = 24
    static let alertHeight: Float = 210
    let notice: UpdateNotice
    let width: Float
    let install: @Sendable () -> Void
    var dismiss: (@Sendable () -> Void)? = nil
    var language = L10n.language
    var options = DisplayOptions()

    private var signalWidth: Float { min(166, width * 0.446) }

    private var alert: Bool { dismiss != nil }
    private var height: Float { alert ? Self.alertHeight : Self.badgeHeight }
    private var color: ColorRGBA {
        switch notice.phase {
        case .current, .complete: Ink.green.rgba
        case .failed, .offline, .unavailable: Ink.danger.rgba
        case .ready: Ink.yellow.rgba
        default: Ink.cyan.rgba
        }
    }

    var body: some SwiftalView {
        L10n.withLocale(language.rawValue) {
            if alert {
                return AnySwiftalView(Viewport3D(id: "update.alert", depthBuffer: .off) { content })
            }
            return AnySwiftalView(content)
        }
    }

    private var content: some SwiftalView {
        let status = notice.spokenStatus
        let actionWidth = alert ? min(167, width - 155) : width
        let actionHeight: Float = alert ? 32 : Self.badgeHeight
        return ZStack(alignment: .topLeading) {
            Canvas { frame, out in
                L10n.withLocale(language.rawValue) {
                    if alert { drawAlert(&out, frame) }
                    else if notice.phase.action == nil { drawBadge(&out, frame) }
                }
            }
            .frame(width: width, height: height)
            .accessibility(identifier: "update.status", label: status, role: .staticText)
            if let dismiss {
                Canvas { frame, out in
                    out.label("×", frame, FontSpec(size: 19, weight: .bold), Ink.muted.rgba)
                }
                .frame(width: 32, height: 32)
                .focusable(id: "update.dismiss", action: dismiss)
                .cursor(.pointingHand)
                .accessibility(identifier: "update.dismiss", label: L10n.text("action.close"), role: .button)
                .inert(notice.holdsScreen(options))
                .padding(EdgeInsets(top: 10, leading: width - 39))
            }
            if alert, let echo = UpdateEcho(notice.phase, reduceMotion: options.reduceMotion, transit: notice.transit) {
                let pose = UpdatePose(focus: Point2D(x: width / 2, y: height / 2), spread: signalWidth * 1.16,
                                      side: signalWidth * UpdateEcho.package.width / 150)
                UpdateSignal(echo: echo, pose: pose, size: Size2D(width: width, height: height), options: options,
                             animated: !options.reduceMotion, install: install, language: language, pulse: notice.verifiedAt,
                             versionLine: notice.versionLine, automaticInstall: notice.automaticInstall)
            }
            if !(alert && notice.phase == .ready), let action = notice.phase.action {
                Canvas { frame, out in
                    L10n.withLocale(language.rawValue) { drawAction(&out, frame, action) }
                }
                .frame(width: actionWidth, height: actionHeight)
                .focusable(id: "update.install", action: install)
                .cursor(.pointingHand)
                .accessibility(identifier: "update.install", label: action, help: status, role: .button)
                .proximityFocus(id: "update.install", ink: Ink.cyan.rgba, cut: 4, options: options)
                .padding(EdgeInsets(top: alert ? 10 : 0, leading: alert ? width - actionWidth - 46 : 0))
            }
        }.frame(width: width, height: height)
    }

    private func drawAction(_ out: inout PrimitiveEmitter, _ frame: Rect2D, _ action: String) {
        let ready = notice.phase == .ready
        let ink = alert ? Ink.ground.rgba : color
        out.chamferRect(frame, cut: 4, fill: alert ? color : Ink.ground.rgba)
        if !options.reduceMotion && !options.increaseContrast && ready {
            out.effect(.init(kind: .shimmer, speed: 0.48), in: frame,
                       color: (alert ? Ink.text : Ink.cyan).rgba.opacity(0.28), cornerRadius: 5)
        }
        let font = FontSpec(size: alert ? 13 : 11.5, weight: .bold)
        let chevron = ready && CoreTextMeasurer.shared.measure(action, font: font).width + 23 <= frame.width
        let inset: Float = chevron ? 18 : 3
        if chevron {
            let x = frame.x + 11, y = frame.y + frame.height / 2
            for offset: Float in [-2, 2] {
                let mid = Point2D(x: x, y: y + offset - 1.5)
                for d: Float in [-4, 4] {
                    out.line(from: Point2D(x: x + d, y: y + offset + 1.5), to: mid,
                             color: alert ? ink : Ink.cyan.rgba, width: 1.45, glow: 0)
                }
            }
        }
        let detailFont = FontSpec(size: 8.5)
        let retryDetail = !ready && !alert && CoreTextMeasurer.shared.measure(notice.phase.title, font: detailFont).width <= frame.width - 6
        if retryDetail {
            out.fitted(notice.phase.title, Rect2D(x: frame.x + 3, y: frame.y, width: frame.width - 6, height: 11),
                       detailFont, Ink.text.rgba, alignment: .center)
        }
        fitBadge(&out, action, Rect2D(x: frame.x + inset, y: frame.y + (retryDetail ? 10 : 0),
                                  width: frame.width - inset - 3, height: frame.height - (retryDetail ? 10 : 0)),
                   font, ink)
    }

    /// Use the second line for long translations in the 74 pt model slot.
    private func fitBadge(_ out: inout PrimitiveEmitter, _ label: String, _ box: Rect2D,
                          _ font: FontSpec, _ ink: ColorRGBA) {
        let measurer = CoreTextMeasurer.shared
        if measurer.measure(label, font: font).width <= box.width {
            out.label(label, box, font, ink)
            return
        }
        var small = font
        small.size = 9
        if box.height >= 20, measurer.measure(label, font: small).width > box.width {
            let chars = Array(label)
            let gaps = chars.indices.filter { chars[$0].isWhitespace }
            let candidates = gaps.isEmpty ? Array(chars.indices.dropFirst()) : gaps
            if let cut = candidates.min(by: { abs($0 * 2 - chars.count) < abs($1 * 2 - chars.count) }) {
                let lines = [String(chars[..<cut]), String(chars[cut...].drop(while: { $0.isWhitespace }))]
                for (index, line) in lines.enumerated() {
                    var row = box
                    row.height /= 2
                    row.y += Float(index) * row.height
                    out.fitted(line, row, small, ink, alignment: .center)
                }
                return
            }
        }
        out.label(label, box, fitting(label, font, width: box.width), ink)
    }

    private func fitting(_ label: String, _ font: FontSpec, width: Float) -> FontSpec {
        var fitted = font
        while fitted.size > 8 && CoreTextMeasurer.shared.measure(label, font: fitted).width > width {
            fitted.size -= 0.5
        }
        return fitted
    }

    private func drawBadge(_ out: inout PrimitiveEmitter, _ f: Rect2D) {
        out.chamferRect(f, cut: 4, fill: Ink.ground.rgba)
        fitBadge(&out, notice.phase.title, Rect2D(x: f.x + 3, y: f.y, width: f.width - 6, height: f.height - 2),
                   FontSpec(size: 11, weight: .bold), color)
    }

    private func drawAlert(_ out: inout PrimitiveEmitter, _ f: Rect2D) {
        let phase = notice.phase
        func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> Rect2D {
            Rect2D(x: f.x + x, y: f.y + y, width: w, height: h)
        }
        let mono = FontSpec(family: "JetBrainsMono-Bold", size: 11)
        out.chamferRect(f, cut: 12, fill: Ink.ground.rgba, border: color.opacity(0.8), borderWidth: 1)
        out.roundedRect(rect(13, 1, 90, 2), fill: color)
        out.fitted("CYDECK", rect(16, 15, 84, 21), FontSpec(family: "Orbitron-Black", size: 13, tracking: 1), color)
        let hasSignal = UpdateEcho(phase, reduceMotion: options.reduceMotion, transit: notice.transit) != nil
        if hasSignal {
            let line = notice.versionLine + (notice.release == nil ? "" : "  ·  " + notice.downloadSize)
            out.fitted(line, rect(99, 15, width - 144, 21), mono, Ink.muted.rgba, alignment: .center)
        } else {
            let done = phase == .complete || phase == .current
            let symbol = done ? "✓" : phase == .checking || phase == .restarting ? "↻" : "!"
            out.circle(rect(37, 77, 56, 56), fill: color, ringWidth: 1.5)
            out.label(symbol, rect(37, 77, 56, 56), FontSpec(size: 25, weight: .bold), color)
            let space = width - 144
            let titleFont = fitting(phase.title, FontSpec(size: 18, weight: .bold), width: space)
            out.fitted(phase.title, rect(128, 69, space, 24), titleFont, Ink.text.rgba)
            out.fitted(notice.versionLine, rect(128, 98, space, 17), mono, color)
            if notice.release != nil {
                out.fitted(notice.downloadSize, rect(128, 120, space, 16), mono, Ink.muted.rgba)
            }
        }
        out.roundedRect(rect(16, 164, width - 32, 1), fill: Ink.track.rgba)
        if case .downloading(let percent) = phase {
            let space = width - 32
            let textWidth = min(space * 0.66, CoreTextMeasurer.shared.measure(notice.detail, font: mono).width + 4)
            let progressWidth = space - textWidth - 10
            for i in 0..<16 {
                out.roundedRect(rect(16 + Float(i) * progressWidth / 16, 182, progressWidth / 16 - 2, 8),
                                fill: i * 100 < 16 * percent ? color : Ink.track.rgba)
            }
            out.fitted(notice.detail, rect(width - textWidth - 16, 177, textWidth, 18), mono, Ink.text.rgba)
        } else if hasSignal {
            out.fitted(phase.action ?? phase.title, rect(16, 173, width - 32, 24),
                       FontSpec(size: 14, weight: .bold), color, alignment: .center)
        } else {
            let hint = notice.detail == notice.versionLine ? L10n.text("update.source") : notice.detail
            out.fitted(hint, rect(16, 176, width - 32, 19), FontSpec(size: 12), Ink.text.rgba)
        }
    }
}

@MainActor
final class UpdateAlert {
    var onDismiss: (() -> Void)?
    private var window: NSPanel?
    private var state: Signal<UpdateNotice>?
    private var displayChanges: AnyCancellable?
    var install: ((UpdateNotice) -> Void)?
    var isVisible: Bool { window?.isVisible == true }
    var isExposed: Bool { isVisible && window?.occlusionState.contains(.visible) == true }
    var visibleFrame: CGRect? { isVisible ? window?.frame : nil }

    func show(_ notice: UpdateNotice, under anchor: CGRect?, avoiding deck: CGRect?) {
        if let state { state.value = notice; return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor?.origin ?? .zero) }) ?? NSScreen.main
        else { return }
        let visible = screen.visibleFrame.insetBy(dx: 10, dy: 10)
        let size = CGSize(width: min(380, visible.width), height: CGFloat(UpdateCard.alertHeight))
        var x = (anchor?.midX ?? visible.maxX) - size.width / 2
        if let deck {
            x = deck.minX - size.width - 10 >= visible.minX ? deck.minX - size.width - 10 : deck.maxX + 10
        }
        let frame = CGRect(x: max(visible.minX, min(x, visible.maxX - size.width)), y: visible.maxY - size.height,
                           width: size.width, height: size.height)
        let signal = Signal(notice)
        let options = Signal(DisplayOptions.current)
        let commit: @Sendable (UpdateNotice) -> Void = { [weak self] displayed in
            Task { @MainActor in self?.install?(displayed) }
        }
        let close: @Sendable () -> Void = { [weak self] in Task { @MainActor in self?.onDismiss?() ?? self?.close() } }
        guard let host = try? SwiftalHostView(clearColor: .clear, context: SwiftalMetalContext.shared(), content: {
            let displayed = signal.value
            UpdateCard(notice: displayed, width: Float(size.width), install: { commit(displayed) }, dismiss: close, options: options.value)
        }) else { return }
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.setAccessibilityIdentifier("cydeck.update")
        host.frame = CGRect(origin: .zero, size: size)
        host.acceptsFirstMouseClick = true
        host.allowsKeyboardFocus = true
        host.frameRatePolicy = options.value.reduceMotion ? .onDemand : .adaptive(maximum: 30, lowPower: 15)
        displayChanges = DisplayOptions.observeChanges { [weak host] in
            let latest = DisplayOptions.current
            options.value = latest
            host?.frameRatePolicy = latest.reduceMotion ? .onDemand : .adaptive(maximum: 30, lowPower: 15)
        }
        host.onEscape = close
        panel.contentView = host
        state = signal
        window = panel
        panel.orderFrontRegardless()
    }

    func close() {
        displayChanges = nil
        window?.orderOut(nil)
        (window?.contentView as? SwiftalHostView)?.retire()
        window?.contentView = nil
        window = nil
        state = nil
    }
}
