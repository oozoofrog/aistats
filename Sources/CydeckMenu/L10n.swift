import Foundation

/// Explicit language bundles also work in the CLI and SwiftPM test hosts,
/// whose main bundles do not declare the app's supported languages.
enum L10n: Sendable {
    enum Language: String, Sendable {
        case en, ko

        init(_ identifier: String) {
            self = Locale(identifier: identifier).language.languageCode?.identifier == "ko" ? .ko : .en
        }
    }

    @TaskLocal private static var override: Language?
    private static let system = Language(Bundle.preferredLocalizations(from: ["en", "ko"]).first ?? "en")
    static var language: Language { override ?? system }
    static var locale: Locale { Locale(identifier: language == .ko ? "ko_KR" : "en_US") }

    static func withLocale<T>(_ identifier: String, _ body: () throws -> T) rethrows -> T {
        try $override.withValue(Language(identifier), operation: body)
    }

    static func withLocale<T>(_ identifier: String, _ body: () async throws -> T) async rethrows -> T {
        try await $override.withValue(Language(identifier)) { try await body() }
    }

    private static func bundle(_ language: Language) -> Bundle? {
        guard let url = PanelFonts.shared.bundle?.url(forResource: language.rawValue, withExtension: "lproj")
        else { return nil }
        return Bundle(url: url)
    }

    private static let english = bundle(.en)
    private static let korean = bundle(.ko)

    /// Interpolations use %@ so counts, identifiers and preformatted readings
    /// preserve their original precision and never become format strings.
    static func text(_ key: String, _ values: CustomStringConvertible...) -> String {
        let bundle = language == .ko ? korean ?? english : english
        let format = bundle?.localizedString(forKey: key, value: nil, table: nil) ?? key
        guard !values.isEmpty else { return format }
        return String(format: format, arguments: values.map(\.description))
    }
}
