import AppKit
import CydeckCore
import Swiftal

/// What one Confirmation Dialog shows (ADR 0007, generalized by ADR 0009).
struct DialogContent: Equatable, Sendable {
    struct Detail: Equatable, Sendable { let label: String; let value: String }
    let title: String
    let message: String
    let details: [Detail]
    let note: String
    let destructiveLabel: String
}

/// A consent value captured at presentation: the dialog text and the action that runs after an explicit confirmation.
protocol Consent {
    var dialog: DialogContent { get }
    /// The row or action that gets focus back when the dialog closes and the Host remains open (ADR 0007).
    var focus: FocusTarget { get }
    @MainActor func confirm(_ model: AppModel)
}

struct ReplacementConsent: Consent {
    let target: AgentTarget
    let summary: String
    let fingerprint: String

    init?(target: AgentTarget, row: AppModel.AgentRow?) {
        guard row?.busy == false, case .nameConflict(let summary)? = row?.state,
              let fingerprint = row?.fingerprint, fingerprint.utf8.count == 12,
              fingerprint.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }) else { return nil }
        self.target = target
        self.summary = summary
        self.fingerprint = fingerprint
    }

    var dialog: DialogContent {
        DialogContent(title: L10n.text("replace.title", target.displayName), message: L10n.text("replace.message"),
                      details: [.init(label: L10n.text("replace.current"), value: summary), .init(label: L10n.text("replace.fingerprint"), value: fingerprint)],
                      note: L10n.text("replace.note"),
                      destructiveLabel: L10n.text("replace.confirm"))
    }

    var focus: FocusTarget { .agent(target) }

    @MainActor func confirm(_ model: AppModel) { model.perform(.replace(fingerprint: fingerprint), target) }
}

/// Pure-Swiftal Metal confirmation dialog (`SwiftalHostView` + `SwiftalMetalContext.shared()`), retiring its
/// surface to 0 retained GPU bytes on close.
@MainActor
final class ConfirmationDialog: NSObject, NSWindowDelegate {
    let content: DialogContent
    private let panel: CancelOnReturnPanel
    private let themeSignal: Signal<Theme>
    private let size: CGSize
    private var hostView: SwiftalHostView?
    private var active = false

    init(_ content: DialogContent, theme: Theme, screen: NSScreen?) {
        self.content = content
        self.themeSignal = Signal(theme)
        let size = S.fit(CGSize(width: S.dialogWidth, height: S.dialogHeight), on: screen)
        self.size = size
        panel = CancelOnReturnPanel(contentRect: CGRect(origin: .zero, size: size),
                                    styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.title = "Cydeck"
        panel.setAccessibilityLabel(content.title)
        panel.backgroundColor = NSColor(srgbRed: 9.0 / 255, green: 10.0 / 255, blue: 21.0 / 255, alpha: 1)

        let signal = themeSignal
        let cancel: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in self?.finish(.cancel) }
        }
        let confirm: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in self?.finish(.OK) }
        }
        if let context = try? SwiftalMetalContext.shared(),
           let host = try? SwiftalHostView(clearColor: Ink.ground.rgba, context: context, content: {
               SwiftalDialogView(content: content, theme: signal.value, size: size, cancel: cancel, confirm: confirm)
           }) {
            host.frame = CGRect(origin: .zero, size: size)
            host.autoresizingMask = [.width, .height]
            host.allowsKeyboardFocus = true
            host.onEscape = { [weak self] in self?.finish(.cancel) }
            host.setFocus(id: "dialog.cancel")
            panel.contentView = host
            hostView = host
        }
        panel.cancel = { [weak self] in self?.finish(.cancel) }
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: visible.midX - panel.frame.width / 2, y: visible.midY - panel.frame.height / 2))
        } else {
            panel.center()
        }
    }

    func settings(_ theme: Theme) {
        themeSignal.value = theme
        PanelTrace.event("Display options applied", "dialog")
    }

    func run() -> Bool {
        active = true
        panel.makeKeyAndOrderFront(nil)
        if let host = hostView {
            panel.makeFirstResponder(host.metalView)
            host.setFocus(id: "dialog.cancel")
        }
        let result = NSApp.runModal(for: panel)
        active = false
        panel.orderOut(nil)
        hostView?.retire()
        hostView = nil
        panel.contentView = nil
        return result == .OK
    }

    func cancel() { finish(.cancel) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel()
        return false
    }

    private func finish(_ result: NSApplication.ModalResponse) {
        guard active else { return }
        active = false
        NSApp.stopModal(withCode: result)
    }

    private final class CancelOnReturnPanel: NSPanel {
        var cancel: (() -> Void)?

        override func sendEvent(_ event: NSEvent) {
            // Return, keypad Enter, and Escape cancel irrespective of focus.
            if event.type == .keyDown, [36, 76, 53].contains(event.keyCode) {
                cancel?()
                return
            }
            super.sendEvent(event)
        }

        override func cancelOperation(_ sender: Any?) { cancel?() }
    }

    private struct SwiftalDialogView: SwiftalView {
        let content: DialogContent
        let theme: Theme
        let size: CGSize
        let cancel: @Sendable () -> Void
        let confirm: @Sendable () -> Void

        var body: some SwiftalView {
            let w = Float(size.width), h = Float(size.height)
            let inset = Float(S.dialogInset)
            let inner = max(120, w - 2 * inset)
            let detailColor = (theme.options.increaseContrast ? Ink.text : Ink.muted).rgba
            let boundary = Float(theme.boundary)
            return ZStack(alignment: .topLeading) {
                Canvas { frame, out in
                    let glass = theme.options.gutterEffects && !theme.options.increaseContrast
                    out.emit(RenderPrimitive(frame: frame, kind: .glassPanel, fill: Ink.ground.rgba,
                                             cornerRadius: 0,
                                             param0: glass ? 0.42 : 0, param1: glass ? 0.94 : 1,
                                             param2: glass ? 8 : 0, param3: glass ? 4 : 0))
                    out.chamferRect(frame, cut: Float(S.dialogChamfer), fill: .clear,
                                    border: Ink.amber.rgba, borderWidth: boundary)
                }
                .frame(width: w, height: h)
                VStack(alignment: .leading, spacing: Float(S.sectionGap)) {
                    Canvas { frame, out in
                        let hazard = GPUEffectDescriptor(kind: .stripes, parameters: SIMD4(6, 3, 0, 0), speed: 0)
                        out.effect(hazard, in: frame, color: Ink.amber.rgba)
                    }
                    .frame(width: inner, height: Float(S.hazardHeight))
                    Text(content.title)
                        .font(FontSpec(family: "Orbitron-Bold", size: 14, tracking: 0.4))
                        .foregroundColor(Ink.text.rgba)
                        .frame(width: inner, alignment: .leading)
                        .accessibility(identifier: "dialog.title", label: content.title, role: .header)
                    Text(content.message)
                        .font(FontSpec(size: 12))
                        .foregroundColor(Ink.text.rgba)
                        .frame(width: inner, alignment: .leading)
                    Swiftal.ScrollView(.vertical, id: "dialog.details") {
                        VStack(alignment: .leading, spacing: Float(S.rowGap)) {
                            for item in content.details {
                                Text(item.label + item.value)
                                    .font(FontSpec(size: 11, monospacedDigits: true))
                                    .foregroundColor(Ink.cyan.rgba)
                                    .frame(width: inner - 8, alignment: .leading)
                            }
                        }
                    }
                    .frame(width: inner, height: max(48, h - 220))
                    Text(content.note)
                        .font(FontSpec(size: 11))
                        .foregroundColor(detailColor)
                        .frame(width: inner, alignment: .leading)
                    HStack(spacing: Float(S.xxs)) {
                        Spacer()
                        dialogButton("dialog.cancel", L10n.text("action.cancel"), ink: .cyan,
                                     width: 92, boundary: boundary, action: cancel)
                        dialogButton("dialog.confirm", content.destructiveLabel, ink: .danger,
                                     width: 120, boundary: boundary, action: confirm)
                    }
                    .frame(width: inner, height: Float(S.buttonHeight))
                }
                .padding(inset)
                .frame(width: w, height: h, alignment: .topLeading)
            }
            .frame(width: w, height: h)
        }

        private func dialogButton(_ id: String, _ title: String, ink: Ink, width: Float, boundary: Float,
                                  action: @escaping @Sendable () -> Void) -> AnySwiftalView {
            AnySwiftalView(Canvas { frame, out in
                out.fitted(title, Rect2D(x: frame.x + 4, y: frame.y + 5, width: width - 8, height: 16),
                           FontSpec(size: 11, weight: .semibold), ink.rgba, alignment: .center)
            }
            .frame(width: width, height: Float(S.buttonHeight))
            .background(Ink.surface.rgba)
            .chamfer(5, border: ink.rgba, borderWidth: boundary)
            .focusable(id: id, action: action)
            .cursor(.pointingHand)
            .accessibility(identifier: id, label: title, role: .button))
        }
    }
}
