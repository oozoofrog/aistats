import AppKit
import SwiftUI

typealias S = Theme.Size
typealias FX = Theme.Effect
typealias Ink = Theme.Ink

struct Chamfer: InsettableShape {
    var cut: CGFloat
    var insetAmount: CGFloat = 0

    static func vertices(in rect: CGRect, cut: CGFloat) -> [CGPoint] {
        let c = min(max(0, cut), rect.width / 2, rect.height / 2)
        return [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX - c, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY + c),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.minX + c, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY - c),
        ]
    }

    func path(in rect: CGRect) -> Path {
        let inner = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard inner.width > 0, inner.height > 0 else { return Path() }
        return polygon(Self.vertices(in: inner, cut: cut - insetAmount * (2 - sqrt(2))))
    }

    func inset(by amount: CGFloat) -> Self {
        Self(cut: cut, insetAmount: insetAmount + amount)
    }
}

private func polygon(_ vertices: [CGPoint]) -> Path {
    var path = Path()
    path.addLines(vertices)
    path.closeSubpath()
    return path
}

// The native confirmation dialog retains its static hazard stripe.
struct StaticArtwork: View {
    enum Artwork { case hazard }
    let artwork: Artwork
    let decoration: Never?

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Ink.ground.color))
            let repeatWidth = S.hazardBar * 2
            let start = -repeatWidth - S.hazardHeight
            var stripes = Path()
            for x in stride(from: start, through: size.width + repeatWidth, by: repeatWidth) {
                stripes.move(to: CGPoint(x: x, y: 0))
                stripes.addLine(to: CGPoint(x: x + S.hazardBar, y: 0))
                stripes.addLine(to: CGPoint(x: x + S.hazardBar - size.height, y: size.height))
                stripes.addLine(to: CGPoint(x: x - size.height, y: size.height))
                stripes.closeSubpath()
            }
            context.fill(stripes, with: .color(Ink.amber.color.opacity(FX.hazardAlpha)))
        }.clipped().accessibilityHidden(true)
    }
}

struct CardSurface: View {
    var cut = S.cardChamfer
    var outline = Ink.muted
    var opacity = FX.neutralOutline
    var glow = false
    @Environment(\.panelTheme) private var theme

    var body: some View {
        let shape = Chamfer(cut: cut)
        let color = theme.options.increaseContrast ? Ink.focus.color : outline.color.opacity(opacity)
        shape.fill(Ink.surface.color)
            .overlay {
                if glow, theme.options.gutterEffects {
                    shape.strokeBorder(outline.color, lineWidth: S.baseStroke)
                        .blur(radius: FX.outlineGlowRadius)
                        .opacity(FX.outlineGlowAlpha)
                        .mask(shape.stroke(lineWidth: FX.outlineGlowRadius * 2))
                }
                shape.strokeBorder(color, lineWidth: theme.boundary)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Discrete heat slots for one process reading. Static: no frame cell, no animation, safe under Reduce Motion.
/// A nil fraction draws a dashed track, which means "not measured", never zero.
struct HeatBar: View, Equatable {
    let fraction: Double?
    var ink = Ink.cyan
    var slots = 12
    @Environment(\.panelTheme) private var theme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.fraction == rhs.fraction && lhs.ink == rhs.ink && lhs.slots == rhs.slots
    }

    /// 0...1 fill of one slot. A measured nonzero fraction always lights part of the first slot.
    nonisolated static func fill(_ fraction: Double, slot: Int, of slots: Int) -> Double {
        guard slots > 0, fraction.isFinite else { return 0 }
        let lit = min(1, max(0, fraction)) * Double(slots)
        let value = min(1, max(0, lit - Double(slot)))
        return slot == 0 && fraction > 0 ? max(value, 0.25) : value
    }

    var body: some View {
        let contrast = theme.options.increaseContrast
        let detail = theme.detail
        Canvas { context, size in
            guard slots > 0, size.width > 0, size.height > 0 else { return }
            let rect = CGRect(origin: .zero, size: size)
            guard let fraction else {
                context.stroke(Path(rect.insetBy(dx: S.baseStroke / 2, dy: S.baseStroke / 2)), with: .color(detail),
                               style: StrokeStyle(lineWidth: S.baseStroke, dash: [S.xs, S.slotGap]))
                return
            }
            let gap = size.width >= CGFloat(slots) * 3 ? S.slotGap : 1
            let width = max(0, (size.width - CGFloat(slots - 1) * gap) / CGFloat(slots))
            var track = Path()
            var lit = Path()
            for i in 0..<slots {
                let slot = CGRect(x: CGFloat(i) * (width + gap), y: 0, width: width, height: size.height)
                track.addRect(slot)
                let fill = width * Self.fill(fraction, slot: i, of: slots)
                if fill > 0 { lit.addRect(CGRect(x: slot.minX, y: 0, width: fill, height: slot.height)) }
            }
            context.fill(track, with: .color(Ink.track.color))
            context.fill(lit, with: .color(ink.color))
            if contrast, !lit.isEmpty {
                context.stroke(lit, with: .color(Ink.text.color), lineWidth: S.baseStroke)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum PanelButtonKind {
    case primary, secondary, destructive

    var background: Ink {
        switch self {
        case .primary: return .yellow
        case .secondary: return .surface
        case .destructive: return .danger
        }
    }
}

struct PanelButtonStyle: ButtonStyle {
    var kind = PanelButtonKind.secondary
    var focused = false
    /// The resting outline of a `.secondary` button, for example `.danger` on a row action that only opens a dialog.
    var outline: Ink?

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, kind: kind, focused: focused, restingOutline: outline)
    }

    private struct Chrome: View {
        let configuration: Configuration
        let kind: PanelButtonKind
        let focused: Bool
        let restingOutline: Ink?
        @Environment(\.panelTheme) private var theme
        @State private var hovering = false

        var body: some View {
            let shape = Chamfer(cut: S.smallChamfer)
            let button = configuration.label
                .font(Theme.TypeRole.heading.font)
                .foregroundStyle((kind == .secondary ? Ink.text : .ground).color)
                .padding(.horizontal, S.md)
                .frame(minWidth: S.buttonWidth, minHeight: S.buttonHeight)
                .background { shape.fill(kind.background.color) }
                .overlay { shape.strokeBorder(outline.color, lineWidth: width).allowsHitTesting(false).accessibilityHidden(true) }
                .contentShape(shape)
                .onHover { hovering = $0 }
            button
                .padding(S.focusGap + S.focusStroke)
                .background {
                    if focused {
                        let outer = Chamfer(cut: S.smallChamfer + (S.focusGap + S.focusStroke) * (2 - sqrt(2)))
                        ZStack {
                            outer.fill(Ink.ground.color)
                            outer.strokeBorder(Ink.focus.color, lineWidth: S.focusStroke)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
        }

        private var outline: Ink {
            if theme.options.increaseContrast { return .focus }
            if configuration.isPressed || hovering { return kind == .secondary ? .cyan : .ground }
            return kind == .secondary ? restingOutline ?? .muted : kind.background
        }

        private var width: CGFloat {
            configuration.isPressed || theme.options.increaseContrast ? S.contrastStroke : S.baseStroke
        }
    }
}
