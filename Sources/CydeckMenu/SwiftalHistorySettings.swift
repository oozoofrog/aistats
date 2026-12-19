import Foundation
import Swiftal

extension HistorySheet {
    static func inkColor(_ color: Ink) -> ColorRGBA {
        switch color {
        case .text: ink
        case .muted: detail
        case .danger, .magenta, .amber, .fury, .voidRed: cursor
        default: teal
        }
    }

    /// Each switch has a brass pivot and a two-position lever.
    static func control(_ id: String, _ title: String, _ width: Float, label: String, value: String? = nil,
                        help: String?, role: AccessibilityRole, selected: Bool, enabled: Bool,
                        options: DisplayOptions, height: Float = 34, destructive: Bool = false,
                        adjust: (@Sendable (Int) -> Void)? = nil,
                        action: @escaping @Sendable () -> Void) -> AnySwiftalView {
        let check = role == .checkBox
        let color = !enabled ? detail : destructive || (selected && !check) ? cursor : selected || role == .button ? teal : ink
        return AnySwiftalView(HistoryReadout(id,width,height) { f, out in
            let left: Float = check ? 20 : 0
            if check {
                let base = Point2D(x:f.x+7,y:f.midY)
                let stop = Point2D(x:base.x+4,y:base.y+(selected ? -6 : 6))
                HistoryChassis.journal(&out,base,5)
                HistoryChassis.rod(&out,base,stop,gauge:3.8)
                out.circle(Rect2D(x:stop.x-3,y:stop.y-3,width:6,height:6),
                           fill:selected ? RGB(hex:0x72F7AF).rgba : HistoryChassis.copper)
            } else if role == .radioButton {
                out.line(from: .init(x: f.x, y: f.maxY - 2), to: .init(x: f.maxX, y: f.maxY - 2),
                         color: selected ? color : rule, width: selected ? 2.5 : 1, glow: 0)
            }
            let text = Rect2D(x: f.x + left, y: f.y, width: f.width - left, height: f.height)
            out.sheetText(title, text, FontSpec(size: 12, weight: selected ? .bold : .medium), color,
                          alignment: check ? .leading : .center)
        }.frame(width: width, height: height)
            .onTap { if enabled { action() } }
            .focusable(id: id, action: enabled ? action : nil, onAdjust: enabled ? adjust : nil)
            .cursor(enabled ? .pointingHand : .arrow)
            .accessibility(identifier: id, label: label, value: value, help: help, role: role,
                           isSelected: selected, isEnabled: enabled)
            .proximityFocus(id: id, ink: teal, cut: 0, options: options))
    }
}

extension SwiftalMainPanelView {
    var historySettings: AnySwiftalView {
        let width = state.contentWidth
        let title = L10n.text("settings.title")
        let options = state.data.screen.menuBarOptions
        return AnySwiftalView(VStack(spacing: 0) {
            HStack(spacing: 0) {
                if let notice = state.softwareUpdate {
                    UpdateStatus(notice: notice, width: width - 70, history: true, language: state.language,
                                 perform: { actions.onUpdate(notice) })
                } else {
                    HistoryReadout("settings.title",width-70,56) { f,out in
                        out.sheetText(title,f,FontSpec(size:21,weight:.bold),HistorySheet.ink)
                    }
                        .frame(width: width - 70, alignment: .leading)
                        .accessibility(identifier: "history.settings", label: title, role: .header)
                }
                sheetAction(PanelFocus.menuBarToggle.id, L10n.text("settings.done"), 70, size: 14,
                            action: actions.onToggleSettings)
            }.frame(width: width, height: 56)
            Swiftal.ScrollView(.vertical, id: PanelStratum.settingsScrollRegion) {
                VStack(alignment: .leading, spacing: 12) {
                    themeChoice
                    settingsDrawer(options)
                    footer
                }.padding(horizontal: Float(S.panelInset), vertical: 8)
            }.frame(width: Float(state.size.width), height: Float(state.size.height) - 56)
        })
    }

    func settingsHeading(_ key: String) -> some SwiftalView {
        let title = L10n.text(key)
        return HistoryReadout(key,state.contentWidth,30) { f, out in
            out.line(from: .init(x: f.x, y: f.y + 1), to: .init(x: f.maxX, y: f.y + 1),
                     color: HistorySheet.rule, width: 1, glow: 0)
            let box = Rect2D(x: f.x, y: f.y + 6, width: f.width, height: f.height - 6)
            out.sheetText(title, box, FontSpec(size: 14, weight: .bold), HistorySheet.ink)
        }.frame(width: state.contentWidth, height: 30)
            .accessibility(identifier: key, label: title, role: .header)
    }
}
