import AppKit
import Swiftal

/// The same notice and action drive the menu-bar alert and the persistent footer.
struct UpdateCard: SwiftalView {
    static let rowHeight: Float = 54
    static let alertHeight: Float = 214
    let notice: UpdateNotice
    let width: Float
    let install: @Sendable () -> Void
    var dismiss: (@Sendable () -> Void)? = nil

    var language = L10n.language

    private var alert: Bool { dismiss != nil }
    private var height: Float { alert ? Self.alertHeight : Self.rowHeight - 4 }
    private var color: ColorRGBA {
        switch notice.phase {
        case .current, .complete: Ink.green.rgba
        case .failed, .offline, .unavailable: Ink.danger.rgba
        case .available: Ink.yellow.rgba
        default: Ink.cyan.rgba
        }
    }

    var body: some SwiftalView {
        L10n.withLocale(language.rawValue) { content }
    }

    private var content: some SwiftalView {
        let actionWidth: Float = alert ? 128 : width < 300 ? 92 : 104
        return ZStack(alignment: .topLeading) {
            Canvas { frame, out in
                L10n.withLocale(language.rawValue) { draw(&out, frame: frame, actionWidth: actionWidth) }
            }
            .frame(width: width, height: height)
            .accessibility(identifier: "update.status", label: notice.phase.title + " · " + notice.detail, role: .staticText)
            if let dismiss {
                Canvas { frame, out in
                    out.label("×", frame, FontSpec(size: 19, weight: .bold), Ink.muted.rgba)
                }
                .frame(width: 32, height: 32)
                .focusable(id: "update.dismiss", action: dismiss)
                .cursor(.pointingHand)
                .accessibility(identifier: "update.dismiss", label: L10n.text("action.close"), role: .button)
                .padding(EdgeInsets(top: 3, leading: width - 39))
            }
            if let action = notice.phase.action {
                Canvas { frame, out in
                    out.chamferRect(frame, cut: 6, fill: color)
                    let label = (notice.phase == .available ? "↑ " : "") + action
                    out.fitted(label, Rect2D(x: frame.x+5, y: frame.y+8, width: frame.width-10, height: 17),
                               FontSpec(size: alert ? 14 : 12, weight: .bold), Ink.ground.rgba, alignment: .center)
                }
                .frame(width: actionWidth, height: 34)
                .focusable(id: "update.install", action: install)
                .cursor(.pointingHand)
                .accessibility(identifier: "update.install", label: action, role: .button)
                .padding(EdgeInsets(top: alert ? height - 50 : 8, leading: width - actionWidth - (alert ? 16 : 9)))
            }
        }.frame(width: width, height: height)
    }

    private func draw(_ out: inout PrimitiveEmitter, frame f: Rect2D, actionWidth: Float) {
        let phase = notice.phase
        let ink = color
        func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> Rect2D {
            Rect2D(x: f.x + x, y: f.y + y, width: w, height: h)
        }
        let mono = FontSpec(family: "JetBrainsMono-Bold", size: 11)
        if alert {
            out.chamferRect(f, cut: 12, fill: Ink.ground.rgba, border: ink.opacity(0.8), borderWidth: 1)
            out.roundedRect(rect(13, 1, 110, 2), fill: ink)
            for i in 0..<5 {
                let x = f.x + 16 + Float(i * 6)
                out.line(from: Point2D(x: x, y: f.y + 24), to: Point2D(x: x + 5, y: f.y + 15), color: ink, width: 3)
            }
            out.fitted("CYDECK", rect(54, 12, 68, 16), FontSpec(family: "Orbitron-Black", size: 11, tracking: 1), ink)
            out.fitted("/ UPDATE", rect(130, 12, 92, 16), mono, Ink.muted.rgba)
            out.chamferRect(rect(22, 55, 48, 48), cut: 8, fill: ink.opacity(0.08), border: ink, borderWidth: 2, glow: 3)
            for i in 0..<5 {
                let p = Float(i * 6)
                for y: Float in [50, 103] { out.roundedRect(rect(33 + p, y, 2, 5), fill: ink) }
                for x: Float in [17, 70] { out.roundedRect(rect(x, 66 + p, 5, 2), fill: ink) }
            }
            let icon: String
            switch phase {
            case .available: icon = "↑"
            case .downloading: icon = "↓"
            case .complete, .current: icon = "✓"
            case .failed, .unavailable, .offline: icon = "!"
            default: icon = "↻"
            }
            out.label(icon, rect(23, 59, 46, 39), FontSpec(size: 30, weight: .bold), ink)
            out.fitted(phase.title, rect(90, 53, width - 106, 24), FontSpec(size: 18, weight: .bold), Ink.text.rgba)
            out.fitted(notice.versionLine, rect(90, 84, width - 106, 16), mono, ink)
            let hint = phase.busy && phase != .offline ? L10n.text("update.automatic") : notice.detail
            if hint != notice.versionLine {
                out.fitted(hint, rect(16, 122, width - 32, 18), FontSpec(size: 13), Ink.text.rgba)
            }
            out.roundedRect(rect(16, 151, width - 32, 1), fill: Ink.track.rgba)
            if !phase.busy {
                let status = phase == .available ? notice.downloadSize : phase.title
                out.fitted(status, rect(16, 173, width - (phase.action == nil ? 32 : actionWidth + 42), 17), mono, ink)
            }
        } else {
            out.roundedRect(f, fill: Ink.surface.rgba)
            out.roundedRect(rect(0, 0, 3, height), fill: ink)
            if !phase.busy {
                let space = width - 24 - (phase.action == nil ? 0 : actionWidth + 6)
                let label = phase == .available ? "v" + (notice.release?.version ?? "") + " · " + notice.downloadSize : phase.title
                out.fitted(label, rect(12, 6, space, 18), FontSpec(size: 13, weight: .bold), ink)
                out.fitted(notice.detail, rect(12, 27, space, 16), FontSpec(size: 10.5), Ink.text.rgba)
            }
        }
        guard phase.busy else { return }
        let y: Float = alert ? 163 : 7
        let pad: Float = alert ? 16 : 12
        let w = width - 2 * pad
        let fraction: Float
        let right: String
        switch phase {
        case .downloading(let n): fraction = Float(n) / 100; right = notice.detail
        case .verifying: fraction = 0.5; right = "02 / 04"
        case .installing: fraction = 0.75; right = "03 / 04"
        case .restarting: fraction = 1; right = "04 / 04"
        default: fraction = 0; right = L10n.text("update.autoRetry")
        }
        out.fitted(phase.title, rect(pad, y, w * 0.44, 17), FontSpec(size: 12, weight: .bold), ink)
        out.fitted(right, rect(pad + w * 0.45, y, w * 0.55, 17), mono, Ink.text.rgba, alignment: .trailing)
        for i in 0..<32 {
            let bar = rect(pad + Float(i) * w / 32, y + 25, w / 32 - 2, 9)
            out.roundedRect(bar, fill: Float(i + 1) <= fraction * 32 ? ink : Ink.track.rgba)
        }
    }
}

@MainActor
final class UpdateAlert {
    private var window: NSPanel?
    private var state: Signal<UpdateNotice>?
    var install: (() -> Void)?
    var isVisible: Bool { window?.isVisible == true }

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
        let act: @Sendable () -> Void = { [weak self] in Task { @MainActor in self?.install?() } }
        let close: @Sendable () -> Void = { [weak self] in Task { @MainActor in self?.close() } }
        guard let host = try? SwiftalHostView(clearColor: .clear, context: SwiftalMetalContext.shared(), content: {
            UpdateCard(notice: signal.value, width: Float(size.width), install: act, dismiss: close)
        }) else { return }
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.setAccessibilityIdentifier("cydeck.update")
        host.frame = CGRect(origin: .zero, size: size)
        host.acceptsFirstMouseClick = true
        host.allowsKeyboardFocus = true
        host.frameRatePolicy = .onDemand
        host.onEscape = close
        panel.contentView = host
        state = signal
        window = panel
        panel.orderFrontRegardless()
    }

    func close() {
        window?.orderOut(nil)
        (window?.contentView as? SwiftalHostView)?.retire()
        window?.contentView = nil
        window = nil
        state = nil
    }
}
