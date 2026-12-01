import Foundation

/// Shared localization for SwiftUI, AppKit, protocol errors and diagnostics.
/// App text follows the saved language choice or macOS; numeric formatting
/// always follows the user's region. Translation keys never enter BLE packets.
public enum L10n {
    public static let languagePreferenceKey = "walkingPad.language"
    public static let systemLanguagePreference = "system"
    private static let languages = [
        (id: "en", name: "English"), (id: "de", name: "Deutsch"),
        (id: "fr", name: "Français"), (id: "es", name: "Español"),
        (id: "pt", name: "Português (Portugal)"), (id: "ru", name: "Русский"),
        (id: "zh-Hans", name: "简体中文")
    ]
    public static let supportedLanguages = languages.map(\.id)

    /// Endonyms stay recognizable even when the interface is in another language.
    public static func nativeLanguageName(_ language: String) -> String {
        languages.first { $0.id == language }?.name ?? language
    }

    // SwiftPM uses a separate resource bundle. Prefer the installed app's copy
    // so the release never depends on a developer's build directory.
    static let resourceBundle: Bundle = {
        if let url = Bundle.main.url(forResource: "WalkingPadMac_WalkingPadCore", withExtension: "bundle"),
           let bundle = Bundle(url: url) {
            return bundle
        }
        #if DEBUG
        return Bundle.module
        #else
        // SwiftPM puts the resources beside the command-line product or XCTest
        // bundle, not inside the test runner. Don't embed a build-machine path.
        let codeBundle = Bundle(for: ResourceAnchor.self)
        let directory = codeBundle.bundleURL.pathExtension == "xctest"
            ? codeBundle.bundleURL.deletingLastPathComponent()
            : Bundle.main.bundleURL
        let url = directory.appendingPathComponent("WalkingPadMac_WalkingPadCore.bundle")
        guard let bundle = Bundle(url: url) else {
            fatalError("Missing WalkingPad localization resources")
        }
        return bundle
        #endif
    }()

    private final class ResourceAnchor {}

    static var selectedLanguage: String {
        resolvedLanguage(
            preference: UserDefaults.standard.string(forKey: languagePreferenceKey),
            systemLanguages: Locale.preferredLanguages
        )
    }

    /// An absent, system or unsupported stored choice follows the OS;
    /// a supported explicit choice overrides the OS, not its number formats.
    public static func resolvedLanguage(preference: String?, systemLanguages: [String]) -> String {
        if let preference, supportedLanguages.contains(preference) { return preference }
        return language(for: systemLanguages)
    }

    static func language(for preferences: [String]) -> String {
        Bundle.preferredLocalizations(
            from: supportedLanguages,
            forPreferences: preferences
        ).first ?? "en"
    }

    public static func text(_ key: String, table: String = "Common") -> String {
        localizedText(key, table: table, language: selectedLanguage)
    }

    /// Format placeholders are the same in every translation of a key.
    public static func format(_ key: String, _ arguments: CVarArg..., table: String = "Common") -> String {
        String(format: text(key, table: table), locale: Locale.current, arguments: arguments)
    }

    public static func number(_ value: Double, fractionDigits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(fractionDigits)))
    }

    static func localizedText(_ key: String, table: String, language: String) -> String {
        let fallback = languageBundle("en")?.localizedString(forKey: key, value: key, table: table) ?? key
        return languageBundle(language)?.localizedString(forKey: key, value: fallback, table: table) ?? fallback
    }

    static func languageBundle(_ language: String) -> Bundle? {
        // SwiftPM normalizes resource directories (zh-Hans -> zh-hans).
        guard let url = resourceBundle.url(forResource: language.lowercased(), withExtension: "lproj") else { return nil }
        return Bundle(url: url)
    }
}
