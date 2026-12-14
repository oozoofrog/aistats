import Foundation

enum MenuBarMetric: String, CaseIterable, Codable, Hashable {
    case cpu, gpu, memory, disk, network

    var tag: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: "MEM"
        case .disk: "DISK"
        case .network: "NET"
        }
    }
}

struct MenuBarOptions: Codable, Equatable {
    var metrics: [MenuBarMetric] = [.cpu, .gpu, .memory]
    static let defaultsKey = "menuBarOptions"

    init(metrics: [MenuBarMetric] = [.cpu, .gpu, .memory]) {
        self.metrics = metrics
    }

    private enum CodingKeys: String, CodingKey {
        case metrics
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try container.decodeIfPresent([MenuBarMetric].self, forKey: .metrics) ?? [.cpu, .gpu, .memory]
        self.metrics = MenuBarMetric.allCases.filter(decoded.contains)
    }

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
        Self(metrics: MenuBarMetric.allCases.filter(metrics.contains))
    }

    var summaryText: String {
        let active = normalized().metrics
        return active.isEmpty ? L10n.text("menu.chip") : active.map(\.tag).joined(separator: " ")
    }

    func canToggle(_ metric: MenuBarMetric) -> Bool { true }

    func toggling(_ metric: MenuBarMetric) -> Self {
        var next = normalized()
        if next.metrics.contains(metric) {
            next.metrics.removeAll { $0 == metric }
        } else {
            next.metrics.append(metric)
        }
        return next.normalized()
    }
}
