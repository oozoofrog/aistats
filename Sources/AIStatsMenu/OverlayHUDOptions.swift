import Foundation

enum OverlayCorner: String, CaseIterable, Codable, Equatable, Sendable {
    case bottomRight, topRight, bottomLeft, topLeft

    var label: String {
        switch self {
        case .bottomRight: "우하"
        case .topRight: "우상"
        case .bottomLeft: "좌하"
        case .topLeft: "좌상"
        }
    }

    var fullLabel: String {
        switch self {
        case .bottomRight: "우측 하단"
        case .topRight: "우측 상단"
        case .bottomLeft: "좌측 하단"
        case .topLeft: "좌측 상단"
        }
    }
}

struct OverlayHUDOptions: Codable, Equatable, Sendable {
    var isEnabled = false
    var corner: OverlayCorner = .bottomRight
    var offsetX: Double = 0
    var offsetY: Double = 0
    var displayID: UInt32?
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
        Self(isEnabled: isEnabled, corner: corner, displayID: displayID)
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
