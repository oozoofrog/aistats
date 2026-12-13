import Foundation
import IOKit

public enum MacFormFactor: String, Codable, Sendable, CaseIterable {
    case macBookPro, macBookAir, macStudio, macMini, iMac, macPro, unknown

    fileprivate var modelName: String {
        switch self {
        case .macBookPro: return "MacBook Pro"
        case .macBookAir: return "MacBook Air"
        case .macStudio: return "Mac Studio"
        case .macMini: return "Mac mini"
        case .iMac: return "iMac"
        case .macPro: return "Mac Pro"
        case .unknown: return "Mac"
        }
    }
}

public struct MacHardware: Codable, Sendable, Equatable {
    public var modelIdentifier: String
    public var modelName: String
    public var chipName: String
    public var formFactor: MacFormFactor
    public var coreCount: Int
    public var memoryBytes: UInt64

    public static func current() -> MacHardware {
        let identifier = EnvironmentProbe.sysctlString("hw.model") ?? ""
        let model = classify(modelIdentifier: identifier, productName: productName())
        let info = ProcessInfo.processInfo
        return MacHardware(modelIdentifier: identifier, modelName: model.modelName,
                           chipName: EnvironmentProbe.sysctlString("machdep.cpu.brand_string") ?? "",
                           formFactor: model.formFactor, coreCount: info.activeProcessorCount,
                           memoryBytes: info.physicalMemory)
    }

    private static func productName() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        return registryString(service, key: "product-name")
    }

    public static func classify(modelIdentifier id: String, productName: String? = nil)
        -> (formFactor: MacFormFactor, modelName: String) {
        let factor: MacFormFactor
        switch id {
        case "Mac13,1", "Mac13,2", "Mac14,13", "Mac14,14", "Mac15,14", "Mac16,9":
            factor = .macStudio
        case "Mac14,3", "Mac14,12", "Mac16,10", "Mac16,11":
            factor = .macMini
        case "Mac14,2", "Mac14,15", "Mac15,12", "Mac15,13", "Mac16,12", "Mac16,13":
            factor = .macBookAir
        case "Mac14,5", "Mac14,6", "Mac14,7", "Mac14,9", "Mac14,10", "Mac15,3", "Mac15,6",
             "Mac15,7", "Mac15,8", "Mac15,9", "Mac15,10", "Mac15,11", "Mac16,1", "Mac16,5",
             "Mac16,6", "Mac16,7", "Mac16,8":
            factor = .macBookPro
        case "Mac15,4", "Mac15,5", "Mac16,2", "Mac16,3":
            factor = .iMac
        case "Mac14,8":
            factor = .macPro
        default:
            if id.hasPrefix("MacBookPro") { factor = .macBookPro }
            else if id.hasPrefix("MacBookAir") { factor = .macBookAir }
            else if id.hasPrefix("Macmini") { factor = .macMini }
            else if id.hasPrefix("iMac") { factor = .iMac }
            else if id.hasPrefix("MacPro") { factor = .macPro }
            else {
                let product = productName?.lowercased() ?? ""
                factor = MacFormFactor.allCases.first {
                    $0 != .unknown && product.contains($0.modelName.lowercased())
                } ?? .unknown
            }
        }
        return (factor, factor.modelName)
    }
}

/// Registry names may be CFStrings or NUL-terminated UTF-8 data.
func registryString(_ service: io_registry_entry_t, key: String) -> String? {
    let value = IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue()
    let string = (value as? String) ?? (value as? Data).flatMap { String(data: $0, encoding: .utf8) }
    guard let name = string?.trimmingCharacters(in: CharacterSet(charactersIn: "\0")), !name.isEmpty else { return nil }
    return name
}
