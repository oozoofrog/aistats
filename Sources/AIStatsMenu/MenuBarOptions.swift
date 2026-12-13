import Foundation

enum MenuBarStyle: String, CaseIterable, Codable, Equatable {
    case icon, bars, stacked, text

    var label: String {
        switch self {
        case .icon: "아이콘"
        case .bars: "게이지"
        case .stacked: "스택"
        case .text: "텍스트"
        }
    }
}

enum MenuBarMetric: String, CaseIterable, Codable, Hashable {
    case cpu, gpu, memory, network

    var tag: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: "MEM"
        case .network: "NET"
        }
    }
}

struct MenuBarOptions: Codable, Equatable {
    var style: MenuBarStyle = .stacked
    var metrics: [MenuBarMetric] = [.cpu, .gpu, .memory]
    static let defaultsKey = "menuBarOptions"

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: defaultsKey),
              let options = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return options.normalized()
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(normalized()) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    func normalized() -> Self {
        let ordered = MenuBarMetric.allCases.filter(metrics.contains)
        return Self(style: style, metrics: style != .icon && ordered.isEmpty ? [.cpu] : ordered)
    }

    var summaryText: String {
        style == .icon ? style.label : "\(style.label) · \(normalized().metrics.map(\.tag).joined(separator: " "))"
    }

    func canToggle(_ metric: MenuBarMetric) -> Bool {
        style != .icon && metrics != [metric]
    }

    func toggling(_ metric: MenuBarMetric) -> Self {
        var next = normalized()
        if next.metrics.contains(metric) {
            guard style == .icon || next.metrics.count > 1 else { return next }
            next.metrics.removeAll { $0 == metric }
        } else {
            next.metrics.append(metric)
        }
        return next.normalized()
    }
}
