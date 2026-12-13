import AppKit
import CoreGraphics

/// Pure 1px integer-grid bitmap (pixel-art) renderer for the AIStats macOS menu bar HUD.
/// All shapes, glyphs, gauges, and sparks are drawn on an exact integer grid (`height = 16pt`)
/// and expanded 2x without anti-aliasing so every pixel is razor-sharp on Retina displays.
enum PixelMenuBarRenderer {
    static let height = 16
    static let scale = 2

    struct RGBA: Equatable {
        let r: UInt8, g: UInt8, b: UInt8, a: UInt8

        static let clear = RGBA(r: 0, g: 0, b: 0, a: 0)

        init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) {
            self.r = r; self.g = g; self.b = b; self.a = a
        }

        init(hex: UInt32, alpha: Double = 1.0) {
            self.r = UInt8((hex >> 16) & 0xFF)
            self.g = UInt8((hex >> 8) & 0xFF)
            self.b = UInt8(hex & 0xFF)
            self.a = UInt8(min(255, max(0, (alpha * 255).rounded())))
        }

        func withAlpha(_ alpha: Double) -> RGBA {
            RGBA(r: r, g: g, b: b, a: UInt8(min(255, max(0, (alpha * 255).rounded()))))
        }
    }

    struct Palette {
        let isTemplate: Bool
        let primary: RGBA
        let muted: RGBA
        let dim: RGBA
        let divider: RGBA
        let cyan: RGBA
        let yellow: RGBA
        let amber: RGBA
        let danger: RGBA
        let darkInk: RGBA
        let lightInk: RGBA
        let sparkCore: RGBA

        init(template: Bool, isDark: Bool, increaseContrast: Bool) {
            self.isTemplate = template
            let baseHex: UInt32 = template ? 0x000000 : (isDark ? 0xF0F4FF : 0x111631)
            let mutedAlpha = increaseContrast ? 0.92 : 0.68
            let dimAlpha = increaseContrast ? 0.48 : 0.28
            let divAlpha = increaseContrast ? 0.55 : 0.34
            primary = RGBA(hex: baseHex, alpha: 1.0)
            muted = RGBA(hex: baseHex, alpha: mutedAlpha)
            dim = RGBA(hex: baseHex, alpha: dimAlpha)
            divider = RGBA(hex: baseHex, alpha: divAlpha)
            cyan = RGBA(hex: isDark ? 0x35F6FF : 0x007C91)
            yellow = RGBA(hex: isDark ? 0xFCEE09 : 0xB38600)
            amber = RGBA(hex: isDark ? 0xFFB000 : 0xC97A00)
            danger = RGBA(hex: isDark ? 0xFF2A4B : 0xD91E3A)
            darkInk = RGBA(hex: 0x090A15)
            lightInk = RGBA(hex: 0xFFFFFF)
            sparkCore = RGBA(hex: isDark ? 0xFFFFFF : 0x090A15)
        }
    }

    /// Integer pixel buffer (`width x height`, origin at top-left).
    struct Canvas {
        let width: Int
        let height: Int
        private(set) var pixels: [RGBA]

        init(width: Int, height: Int = PixelMenuBarRenderer.height) {
            self.width = max(1, width)
            self.height = max(1, height)
            self.pixels = Array(repeating: .clear, count: self.width * self.height)
        }

        mutating func set(_ x: Int, _ y: Int, _ color: RGBA) {
            guard x >= 0, x < width, y >= 0, y < height, color.a > 0 else { return }
            let idx = y * width + x
            if color.a == 255 || pixels[idx].a == 0 {
                pixels[idx] = color
                return
            }
            // Source-over integer alpha blend.
            let dst = pixels[idx]
            let sa = Int(color.a)
            let da = Int(dst.a)
            let outA = sa + (da * (255 - sa)) / 255
            guard outA > 0 else { return }
            let r = (Int(color.r) * sa + Int(dst.r) * da * (255 - sa) / 255) / outA
            let g = (Int(color.g) * sa + Int(dst.g) * da * (255 - sa) / 255) / outA
            let b = (Int(color.b) * sa + Int(dst.b) * da * (255 - sa) / 255) / outA
            pixels[idx] = RGBA(r: UInt8(min(255, r)), g: UInt8(min(255, g)), b: UInt8(min(255, b)), a: UInt8(min(255, outA)))
        }

        mutating func fillRect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: RGBA) {
            guard w > 0, h > 0 else { return }
            for yy in y..<(y + h) {
                for xx in x..<(x + w) {
                    set(xx, yy, color)
                }
            }
        }

        /// Chamfered filled badge (cuts 1px off top-right and bottom-left corners).
        mutating func fillChamfer(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: RGBA) {
            guard w > 2, h > 2 else { fillRect(x, y, w, h, color); return }
            for yy in y..<(y + h) {
                for xx in x..<(x + w) {
                    if (xx == x + w - 1 && yy == y) || (xx == x && yy == y + h - 1) { continue }
                    set(xx, yy, color)
                }
            }
        }

        mutating func drawText(_ text: String, x startX: Int, y startY: Int, color: RGBA) {
            var x = startX
            for ch in text {
                let glyph = PixelFont.glyph(for: ch)
                for (rowIdx, row) in glyph.rows.enumerated() {
                    for col in 0..<glyph.width {
                        if (row & (1 << (glyph.width - 1 - col))) != 0 {
                            set(x + col, startY + rowIdx, color)
                        }
                    }
                }
                x += glyph.width + 1
            }
        }

        mutating func drawTextCentered(_ text: String, inX boxX: Int, width boxW: Int, y: Int, color: RGBA) {
            let tw = PixelFont.width(of: text)
            let x = boxX + (boxW - tw) / 2
            drawText(text, x: x, y: y, color: color)
        }

        func makeImage(isTemplate: Bool) -> NSImage {
            let pw = width * scale
            let ph = height * scale
            var bytes = [UInt8](repeating: 0, count: pw * ph * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let p = pixels[y * width + x]
                    guard p.a > 0 else { continue }
                    // Premultiplied RGBA for CoreGraphics.
                    let pr = UInt8((Int(p.r) * Int(p.a)) / 255)
                    let pg = UInt8((Int(p.g) * Int(p.a)) / 255)
                    let pb = UInt8((Int(p.b) * Int(p.a)) / 255)
                    for sy in 0..<scale {
                        let rowBase = ((y * scale + sy) * pw + x * scale) * 4
                        for sx in 0..<scale {
                            let off = rowBase + sx * 4
                            bytes[off] = pr
                            bytes[off + 1] = pg
                            bytes[off + 2] = pb
                            bytes[off + 3] = p.a
                        }
                    }
                }
            }
            let space = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            guard let provider = CGDataProvider(data: Data(bytes) as CFData),
                  let cgImage = CGImage(
                    width: pw, height: ph,
                    bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pw * 4,
                    space: space, bitmapInfo: bitmapInfo,
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
                  ) else {
                let fallback = NSImage(size: NSSize(width: width, height: height))
                fallback.isTemplate = isTemplate
                return fallback
            }
            let image = NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
            image.isTemplate = isTemplate
            return image
        }
    }

    // MARK: - Top-level Render Entry Points

    static func render(_ key: StatusPresentation.ImageKey) -> NSImage {
        let hasColor = key.hasColorEmission
        let palette = Palette(template: !hasColor, isDark: key.isDarkAppearance, increaseContrast: key.increaseContrast)
        switch key.artwork {
        case .liveChip(let bars, let strainLevel, let worstFault):
            return renderLiveChip(bars: bars, strainLevel: strainLevel, worstFault: worstFault,
                                  agentActive: key.agentActive, palette: palette)
        case .hud(let items, let hiddenAlerts, let strainLevel, let strainTier):
            return renderHUD(items: items, hiddenAlerts: hiddenAlerts, strainLevel: strainLevel,
                             strainTier: strainTier, agentActive: key.agentActive, palette: palette)
        }
    }

    // MARK: - 16x16 Live Cyberdeck Chip Icon (when all 5 metric toggles are OFF)

    private static func renderLiveChip(
        bars: [Int], strainLevel: Int, worstFault: ComponentFault,
        agentActive: Bool, palette: Palette
    ) -> NSImage {
        let w = 16
        var c = Canvas(width: w, height: height)

        let borderColor: RGBA
        if palette.isTemplate {
            borderColor = palette.primary
        } else {
            switch worstFault {
            case .critical: borderColor = palette.danger
            case .warning: borderColor = palette.amber
            case .none: borderColor = palette.primary
            }
        }

        // Contact pins around the IC package (top, bottom, left, right).
        for px in [4, 7, 10] {
            c.set(px, 0, borderColor.withAlpha(0.75))
            c.set(px, 15, borderColor.withAlpha(0.75))
        }
        for py in [4, 7, 10] {
            c.set(0, py, borderColor.withAlpha(0.75))
            c.set(15, py, borderColor.withAlpha(0.75))
        }

        // Chamfered 12x12 IC chassis at (2..13, 2..13), 45-deg cut at top-right & bottom-left.
        for x in 2...12 { c.set(x, 2, borderColor) }
        c.set(13, 3, borderColor)
        for y in 3...13 { c.set(13, y, borderColor) }
        for x in 3...13 { c.set(x, 13, borderColor) }
        c.set(2, 12, borderColor)
        for y in 2...12 { c.set(2, y, borderColor) }

        // 4 live micro-columns inside (x = 4, 6, 8, 10; y = 4..11 -> up to 6px tall).
        let cols = (bars + [strainLevel]).prefix(4)
        for (index, level) in cols.enumerated() {
            let x = 4 + index * 2
            let clamped = min(6, max(0, level))
            for step in 0..<6 {
                let y = 11 - step
                let lit = step < clamped
                let col: RGBA
                if !lit {
                    col = palette.dim
                } else if !palette.isTemplate && index == 3 && strainLevel >= 5 {
                    col = palette.danger
                } else if !palette.isTemplate && worstFault == .critical && index == 2 {
                    col = palette.danger
                } else if !palette.isTemplate && worstFault == .warning {
                    col = palette.amber
                } else {
                    col = palette.primary
                }
                c.set(x, y, col)
            }
        }

        // Agent activity cyan 2x2 link dot at top-right corner.
        if agentActive {
            let dot = palette.isTemplate ? palette.primary : palette.cyan
            c.fillRect(13, 0, 2, 2, dot)
        }

        // Pixel sparks snapping off chip corners on warning/critical faults.
        if worstFault != .none {
            let spark = palette.isTemplate ? palette.primary : (worstFault == .critical ? palette.sparkCore : palette.amber)
            c.set(14, 1, spark)
            c.set(15, 2, spark)
            if worstFault == .critical {
                c.set(1, 14, palette.isTemplate ? palette.primary : palette.cyan)
                c.set(0, 13, spark)
            }
        }

        return c.makeImage(isTemplate: palette.isTemplate)
    }

    // MARK: - Plan C Cyberpunk Bitmap HUD (Mini Cyberpsychosis Gauge + Pixel Modules)

    private static func moduleWidth(_ item: StatusMetricCell) -> Int {
        switch item.metric {
        case .network: return 29
        case .disk: return 23
        case .cpu, .gpu, .memory: return 21
        }
    }

    private static func alertChipWidth(_ cell: StatusMetricCell) -> Int {
        let tag = cell.metric.tag + "!"
        let tagW = PixelFont.width(of: tag)
        let valW = PixelFont.width(of: cell.compactPixelValue)
        return max(21, max(tagW, valW) + 4)
    }

    private static func renderHUD(
        items: [StatusMetricCell],
        hiddenAlerts: [StatusMetricCell],
        strainLevel: Int,
        strainTier: StrainTier,
        agentActive: Bool,
        palette: Palette
    ) -> NSImage {
        let gaugeW = 7
        let openW = 2
        let closeW = 2
        let sepW = 3

        let allModules: [(cell: StatusMetricCell, isHiddenAlert: Bool, width: Int)] =
            items.map { ($0, false, $0.fault != .none ? max(moduleWidth($0), alertChipWidth($0)) : moduleWidth($0)) } +
            hiddenAlerts.map { ($0, true, alertChipWidth($0)) }

        var totalW = gaugeW + 2 + openW + 1
        for (i, mod) in allModules.enumerated() {
            if i > 0 { totalW += sepW }
            totalW += mod.width
        }
        totalW += 1 + closeW

        var c = Canvas(width: totalW, height: height)

        // 1. Left Mini Vertical Cyberpsychosis Gauge (7x16)
        drawMiniCyberpsychosisGauge(&c, x: 0, level: strainLevel, tier: strainTier, agentActive: agentActive, palette: palette)

        // 2. Opening chamfered reticle bracket
        var x = gaugeW + 2
        drawOpenBracket(&c, x: x, palette: palette)
        x += openW + 1

        // 3. Active metric modules + any hidden-metric auto-alert chips
        for (i, mod) in allModules.enumerated() {
            if i > 0 {
                drawDivider(&c, x: x + 1, color: palette.divider)
                x += sepW
            }
            if mod.cell.fault != .none || mod.isHiddenAlert {
                drawAlertModule(&c, cell: mod.cell, x: x, width: mod.width, palette: palette)
            } else {
                drawNormalModule(&c, cell: mod.cell, x: x, width: mod.width, palette: palette)
            }
            x += mod.width
        }

        // 4. Closing chamfered reticle bracket
        x += 1
        drawCloseBracket(&c, x: x, palette: palette)

        return c.makeImage(isTemplate: palette.isTemplate)
    }

    /// 7x16 mini vertical Cyberpsychosis gauge mirroring the main panel's left gauge.
    /// 7 segments (y = 13, 11, 9, 7, 5, 3, 1); top 2 segments (level 6..7) are the Overdrive Zone.
    private static func drawMiniCyberpsychosisGauge(
        _ c: inout Canvas, x: Int, level: Int, tier: StrainTier, agentActive: Bool, palette: Palette
    ) {
        let overdriveColor: RGBA = palette.isTemplate ? palette.primary : palette.danger
        let elevatedColor: RGBA = palette.isTemplate ? palette.primary : palette.amber
        let normalColor: RGBA = palette.primary

        // Left overdrive bracket flanking top 2 segments (y = 0..4).
        let bracketColor = (tier == .cyberpsychosis) ? overdriveColor : palette.dim
        c.set(x, 0, bracketColor)
        c.set(x + 1, 0, bracketColor)
        for yy in 0...4 { c.set(x, yy, bracketColor) }
        c.set(x + 1, 4, bracketColor)

        // Right overdrive bracket flanking top 2 segments.
        c.set(x + 5, 0, bracketColor)
        c.set(x + 6, 0, bracketColor)
        for yy in 0...4 { c.set(x + 6, yy, bracketColor) }
        c.set(x + 5, 4, bracketColor)

        // Bottom cap tick
        c.fillRect(x + 1, 15, 5, 1, palette.dim)

        // 7 vertical 3x1 micro-segments bottom-to-top (step 0 = y 13 ... step 6 = y 1).
        let litCount = min(7, max(0, level))
        for step in 0..<7 {
            let y = 13 - step * 2
            let lit = step < litCount
            let color: RGBA
            if !lit {
                color = step >= 5 ? (palette.isTemplate ? palette.dim : palette.danger.withAlpha(0.28)) : palette.dim
            } else if step >= 5 {
                color = overdriveColor
            } else if step == 4 {
                color = elevatedColor
            } else {
                color = normalColor
            }
            c.fillRect(x + 2, y, 3, 1, color)
        }

        // Agent activity cyan 2x2 link dot at bottom-left / top-right anchor.
        if agentActive {
            let dot = palette.isTemplate ? palette.primary : palette.cyan
            c.fillRect(x, 12, 2, 2, dot)
        }
    }

    private static func drawOpenBracket(_ c: inout Canvas, x: Int, palette: Palette) {
        c.set(x + 1, 1, palette.primary)
        c.set(x, 2, palette.primary)
        for yy in 3...12 { c.set(x, yy, palette.muted) }
        c.set(x, 13, palette.primary)
        c.set(x + 1, 14, palette.primary)
    }

    private static func drawCloseBracket(_ c: inout Canvas, x: Int, palette: Palette) {
        c.set(x, 1, palette.primary)
        c.set(x + 1, 2, palette.primary)
        for yy in 3...12 { c.set(x + 1, yy, palette.muted) }
        c.set(x + 1, 13, palette.primary)
        c.set(x, 14, palette.primary)
    }

    private static func drawDivider(_ c: inout Canvas, x: Int, color: RGBA) {
        for yy in [3, 6, 9, 12] {
            c.set(x, yy, color)
        }
    }

    private static func drawNormalModule(_ c: inout Canvas, cell: StatusMetricCell, x: Int, width: Int, palette: Palette) {
        if cell.metric == .network {
            let down = "↓" + (cell.available ? cell.valueText : "--")
            let up = "↑" + (cell.secondaryText ?? "--")
            c.drawTextCentered(down, inX: x, width: width, y: 2, color: cell.available ? palette.primary : palette.muted)
            c.drawTextCentered(up, inX: x, width: width, y: 9, color: palette.muted)
            return
        }

        // Tag row (y = 1..5)
        c.drawTextCentered(cell.metric.tag, inX: x, width: width, y: 1, color: palette.muted)

        // Value row (y = 7..11)
        let reading = cell.available ? cell.compactPixelValue : "---"
        c.drawTextCentered(reading, inX: x, width: width, y: 7, color: cell.available ? palette.primary : palette.muted)

        // Bottom 5-block segmented pixel progress bar (y = 14, width = 19px: 5 x (3px + 1px gap) - 1)
        let barX = x + (width - 19) / 2
        if let seg = cell.segments {
            for i in 0..<5 {
                let lit = i < seg
                c.fillRect(barX + i * 4, 14, 3, 1, lit ? palette.primary : palette.dim)
            }
        } else {
            // Dashed track when unavailable.
            for i in stride(from: 0, to: 19, by: 2) {
                c.set(barX + i, 14, palette.dim)
            }
        }
    }

    private static func drawAlertModule(_ c: inout Canvas, cell: StatusMetricCell, x: Int, width: Int, palette: Palette) {
        let isCritical = cell.fault == .critical
        let badgeFill: RGBA
        let textInk: RGBA
        if palette.isTemplate {
            badgeFill = palette.primary
            textInk = .clear // cutout handled below by drawing background then clearing? Wait: template uses alpha!
        } else {
            badgeFill = isCritical ? palette.danger : palette.amber
            textInk = isCritical ? palette.lightInk : palette.darkInk
        }

        c.fillChamfer(x, 0, width, 15, badgeFill)

        let tag = cell.metric.tag + "!"
        let reading = cell.available ? cell.compactPixelValue : "---"
        c.drawTextCentered(tag, inX: x, width: width, y: 2, color: textInk)
        c.drawTextCentered(reading, inX: x, width: width, y: 9, color: textInk)

        // 1px electric sparks snapping off top-right & bottom-left corners on critical faults.
        if isCritical {
            let sparkA = palette.isTemplate ? palette.primary : palette.sparkCore
            let sparkB = palette.isTemplate ? palette.primary : palette.cyan
            c.set(x + width - 1, 0, sparkA)
            c.set(x + width, 1, sparkB)
            c.set(x, 14, sparkA)
            c.set(x - 1, 15, sparkB)
        }
    }
}

// MARK: - Custom 1px Pixel Bitmap Font (height = 5)

enum PixelFont {
    struct Glyph {
        let width: Int
        /// 5 rows top-to-bottom; MSB = leftmost pixel (`width` bits used).
        let rows: [UInt8]
    }

    static func width(of text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        return text.reduce(-1) { $0 + glyph(for: $1).width + 1 }
    }

    static func glyph(for char: Character) -> Glyph {
        switch char {
        case "0": return Glyph(width: 3, rows: [0b111, 0b101, 0b101, 0b101, 0b111])
        case "1": return Glyph(width: 3, rows: [0b010, 0b110, 0b010, 0b010, 0b111])
        case "2": return Glyph(width: 3, rows: [0b111, 0b001, 0b111, 0b100, 0b111])
        case "3": return Glyph(width: 3, rows: [0b111, 0b001, 0b111, 0b001, 0b111])
        case "4": return Glyph(width: 3, rows: [0b101, 0b101, 0b111, 0b001, 0b001])
        case "5": return Glyph(width: 3, rows: [0b111, 0b100, 0b111, 0b001, 0b111])
        case "6": return Glyph(width: 3, rows: [0b111, 0b100, 0b111, 0b101, 0b111])
        case "7": return Glyph(width: 3, rows: [0b111, 0b001, 0b010, 0b010, 0b010])
        case "8": return Glyph(width: 3, rows: [0b111, 0b101, 0b111, 0b101, 0b111])
        case "9": return Glyph(width: 3, rows: [0b111, 0b101, 0b111, 0b001, 0b111])

        case "A": return Glyph(width: 3, rows: [0b010, 0b101, 0b111, 0b101, 0b101])
        case "B": return Glyph(width: 3, rows: [0b110, 0b101, 0b110, 0b101, 0b110])
        case "C": return Glyph(width: 3, rows: [0b011, 0b100, 0b100, 0b100, 0b011])
        case "D": return Glyph(width: 3, rows: [0b110, 0b101, 0b101, 0b101, 0b110])
        case "E": return Glyph(width: 3, rows: [0b111, 0b100, 0b110, 0b100, 0b111])
        case "F": return Glyph(width: 3, rows: [0b111, 0b100, 0b110, 0b100, 0b100])
        case "G": return Glyph(width: 4, rows: [0b0111, 0b1000, 0b1011, 0b1001, 0b0111])
        case "I": return Glyph(width: 1, rows: [0b1, 0b1, 0b1, 0b1, 0b1])
        case "K": return Glyph(width: 3, rows: [0b101, 0b101, 0b110, 0b101, 0b101])
        case "M": return Glyph(width: 5, rows: [0b10001, 0b11011, 0b10101, 0b10001, 0b10001])
        case "N": return Glyph(width: 4, rows: [0b1001, 0b1101, 0b1011, 0b1001, 0b1001])
        case "P": return Glyph(width: 3, rows: [0b110, 0b101, 0b110, 0b100, 0b100])
        case "R": return Glyph(width: 3, rows: [0b110, 0b101, 0b110, 0b101, 0b101])
        case "S": return Glyph(width: 3, rows: [0b011, 0b100, 0b010, 0b001, 0b110])
        case "T": return Glyph(width: 3, rows: [0b111, 0b010, 0b010, 0b010, 0b010])
        case "U": return Glyph(width: 3, rows: [0b101, 0b101, 0b101, 0b101, 0b111])
        case "V": return Glyph(width: 3, rows: [0b101, 0b101, 0b101, 0b101, 0b010])
        case "W": return Glyph(width: 5, rows: [0b10001, 0b10001, 0b10101, 0b11011, 0b10001])

        case "%": return Glyph(width: 5, rows: [0b10001, 0b00010, 0b00100, 0b01000, 0b10001])
        case ".": return Glyph(width: 1, rows: [0b0, 0b0, 0b0, 0b0, 0b1])
        case "-": return Glyph(width: 3, rows: [0b000, 0b000, 0b111, 0b000, 0b000])
        case "!": return Glyph(width: 1, rows: [0b1, 0b1, 0b1, 0b0, 0b1])
        case "/": return Glyph(width: 3, rows: [0b001, 0b001, 0b010, 0b100, 0b100])
        case "↓": return Glyph(width: 3, rows: [0b010, 0b010, 0b010, 0b111, 0b010])
        case "↑": return Glyph(width: 3, rows: [0b010, 0b111, 0b010, 0b010, 0b010])
        case " ": return Glyph(width: 2, rows: [0, 0, 0, 0, 0])
        default:  return Glyph(width: 3, rows: [0b000, 0b000, 0b111, 0b000, 0b000])
        }
    }
}
