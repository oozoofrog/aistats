import Foundation

enum OverlayCorner: String, CaseIterable, Codable, Equatable, Sendable {
    case bottomRight, topRight, bottomLeft, topLeft

    var label: String {
        switch self {
        case .bottomRight: L10n.text("corner.bottomRight")
        case .topRight: L10n.text("corner.topRight")
        case .bottomLeft: L10n.text("corner.bottomLeft")
        case .topLeft: L10n.text("corner.topLeft")
        }
    }

    var fullLabel: String {
        switch self {
        case .bottomRight: L10n.text("corner.fullBottomRight")
        case .topRight: L10n.text("corner.fullTopRight")
        case .bottomLeft: L10n.text("corner.fullBottomLeft")
        case .topLeft: L10n.text("corner.fullTopLeft")
        }
    }
}

enum OverlayStyle: String, CaseIterable, Codable, Equatable, Sendable {
    case xray, strip

    var label: String { self == .xray ? "X-Ray" : L10n.text("hud.strip") }
    var cornerRadius: CGFloat { self == .xray ? 16 : 14 }
}

/// How the single unified deck switches between compact HUD and expanded Main Panel.
enum DeckSurfaceLock: String, CaseIterable, Codable, Equatable, Sendable {
    case auto
    case hud
    case panel

    var title: String {
        switch self {
        case .auto: L10n.text("lock.auto")
        case .hud: L10n.text("lock.hud")
        case .panel: L10n.text("lock.panel")
        }
    }
}

struct OverlayHUDOptions: Codable, Equatable, Sendable {
    var isEnabled = false
    var corner: OverlayCorner = .bottomRight
    var offsetX: Double = 0
    var offsetY: Double = 0
    var displayID: UInt32?
    var style: OverlayStyle = .xray
    var surfaceLock: DeckSurfaceLock = .auto
    static let defaultsKey = "overlayHUDOptions"

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: defaultsKey),
              let options = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return options
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    var preset: OverlayCorner? { offsetX == 0 && offsetY == 0 ? corner : nil }

    func pinned(to corner: OverlayCorner) -> Self {
        Self(isEnabled: isEnabled, corner: corner, displayID: displayID, style: style, surfaceLock: surfaceLock)
    }
}

// Keep the synthesized memberwise initializer for placement updates.
extension OverlayHUDOptions {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
        corner = try c.decode(OverlayCorner.self, forKey: .corner)
        offsetX = try c.decode(Double.self, forKey: .offsetX)
        offsetY = try c.decode(Double.self, forKey: .offsetY)
        displayID = try c.decodeIfPresent(UInt32.self, forKey: .displayID)
        style = try c.decodeIfPresent(OverlayStyle.self, forKey: .style) ?? .xray
        surfaceLock = try c.decodeIfPresent(DeckSurfaceLock.self, forKey: .surfaceLock) ?? .auto
    }
}

/// Offsets measure inward from the nearest margin in AppKit's bottom-left coordinate system.
struct OverlayPlacement {
    static func frame(size: CGSize, corner: OverlayCorner, offset: CGPoint,
                      visibleFrame: CGRect, margin: CGFloat = 14) -> CGRect {
        let bounds = visibleFrame.insetBy(dx: margin, dy: margin)
        let width = min(size.width, bounds.width)
        let height = min(size.height, bounds.height)
        let dx = min(max(0, offset.x), bounds.width - width)
        let dy = min(max(0, offset.y), bounds.height - height)
        let right = corner == .bottomRight || corner == .topRight
        let top = corner == .topRight || corner == .topLeft
        return CGRect(x: right ? bounds.maxX - width - dx : bounds.minX + dx,
                      y: top ? bounds.maxY - height - dy : bounds.minY + dy,
                      width: width, height: height)
    }

    static func snapped(frame: CGRect, visibleFrame: CGRect, margin: CGFloat = 14,
                        threshold: CGFloat = 16) -> (corner: OverlayCorner, offset: CGPoint) {
        let bounds = visibleFrame.insetBy(dx: margin, dy: margin)
        let right = frame.midX >= bounds.midX
        let top = frame.midY >= bounds.midY
        let corner: OverlayCorner = right ? (top ? .topRight : .bottomRight) : (top ? .topLeft : .bottomLeft)
        let dx = right ? bounds.maxX - frame.maxX : frame.minX - bounds.minX
        let dy = top ? bounds.maxY - frame.maxY : frame.minY - bounds.minY
        return (corner, CGPoint(x: dx <= threshold ? 0 : dx, y: dy <= threshold ? 0 : dy))
    }
}
