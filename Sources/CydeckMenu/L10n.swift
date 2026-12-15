import Foundation

/// Explicit language bundles also work in the CLI and SwiftPM test hosts,
/// whose main bundles do not declare the app's supported languages.
enum L10n: Sendable {
    /// English, Korean and the languages with official Cyberpunk 2020 / RED / 2077 editions.
    /// Raw values are the `.lproj` names.
    enum Language: String, Sendable, CaseIterable {
        case en, ko, ja
        case zhHans = "zh-Hans", zhHant = "zh-Hant"
        case de, fr, es, pl
        case ptBR = "pt-BR"
        case it

        init(_ identifier: String) {
            let language = Locale(identifier: identifier).language
            switch language.languageCode?.identifier {
            case "ko": self = .ko
            case "ja": self = .ja
            case "zh":
                // Traditional script, or a region that writes it when the script is implicit.
                let traditional = language.script?.identifier == "Hant"
                    || (language.script == nil && ["TW", "HK", "MO"].contains(language.region?.identifier ?? ""))
                self = traditional ? .zhHant : .zhHans
            case "de": self = .de
            case "fr": self = .fr
            case "es": self = .es
            case "pl": self = .pl
            case "pt": self = .ptBR
            case "it": self = .it
            default: self = .en
            }
        }

        /// The formatting locale for dates and numbers.
        var locale: Locale {
            let identifier = switch self {
            case .en: "en_US"
            case .ko: "ko_KR"
            case .ja: "ja_JP"
            case .zhHans: "zh_Hans_CN"
            case .zhHant: "zh_Hant_TW"
            case .de: "de_DE"
            case .fr: "fr_FR"
            case .es: "es_ES"
            case .pl: "pl_PL"
            case .ptBR: "pt_BR"
            case .it: "it_IT"
            }
            return Locale(identifier: identifier)
        }
    }

    @TaskLocal private static var override: Language?
    private static let system = Language(Bundle.preferredLocalizations(from: Language.allCases.map(\.rawValue)).first ?? "en")
    static var language: Language { override ?? system }
    static var locale: Locale { language.locale }

    static func withLocale<T>(_ identifier: String, _ body: () throws -> T) rethrows -> T {
        try $override.withValue(Language(identifier), operation: body)
    }

    static func withLocale<T>(_ identifier: String, _ body: () async throws -> T) async rethrows -> T {
        try await $override.withValue(Language(identifier)) { try await body() }
    }

    private static func bundle(_ language: Language) -> Bundle? {
        guard let resources = PanelFonts.shared.bundle else { return nil }
        // SwiftPM may lowercase region suffixes (`pt-br.lproj`) when it processes resources.
        let url = resources.url(forResource: language.rawValue, withExtension: "lproj")
            ?? resources.url(forResource: language.rawValue.lowercased(), withExtension: "lproj")
        return url.flatMap(Bundle.init(url:))
    }

    private static let bundles: [Language: Bundle] = Dictionary(uniqueKeysWithValues:
        Language.allCases.compactMap { language in bundle(language).map { (language, $0) } })

    /// Interpolations use %@ so counts, identifiers and preformatted readings
    /// preserve their original precision and never become format strings.
    static func text(_ key: String, _ values: CustomStringConvertible...) -> String {
        let bundle = bundles[language] ?? bundles[.en]
        let format = bundle?.localizedString(forKey: key, value: nil, table: nil) ?? key
        guard !values.isEmpty else { return format }
        return String(format: format, arguments: values.map(\.description))
    }
}
