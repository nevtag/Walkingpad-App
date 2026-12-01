import Foundation
import Testing
@testable import WalkingPadCore

struct LocalizationTests {
    private let tables = ["Common", "UI", "Bluetooth"]

    @Test func catalogsHaveIdenticalKeysAndCompatiblePlaceholders() throws {
        for table in tables {
            let english = try catalog(table: table, language: "en")
            #expect(!english.isEmpty)
            for language in L10n.supportedLanguages {
                let translated = try catalog(table: table, language: language)
                #expect(Set(translated.keys) == Set(english.keys), "\(language)/\(table) keys")
                for (key, reference) in english {
                    let value = try #require(translated[key])
                    #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    #expect(placeholders(in: value) == placeholders(in: reference), "\(language)/\(table): \(key)")
                    #expect(L10n.localizedText(key, table: table, language: language) == value)
                }
            }
        }
    }

    @Test func languageSelectionSupportsRegionalVariantsAndEnglishFallback() {
        #expect(L10n.language(for: ["de-DE"]) == "de")
        #expect(L10n.language(for: ["en-GB"]) == "en")
        #expect(L10n.language(for: ["fr-CA"]) == "fr")
        #expect(L10n.language(for: ["es-MX"]) == "es")
        #expect(L10n.language(for: ["pt-BR"]) == "pt")
        #expect(L10n.language(for: ["ru-RU"]) == "ru")
        #expect(L10n.language(for: ["zh-CN"]) == "zh-Hans")
        #expect(L10n.language(for: ["ja-JP", "fr-FR"]) == "fr")
        #expect(L10n.language(for: ["ja-JP"]) == "en")
    }

    @Test func unknownLanguageFallsBackToEnglish() throws {
        for table in tables {
            let english = try catalog(table: table, language: "en")
            for (key, value) in english {
                #expect(L10n.localizedText(key, table: table, language: "unsupported") == value)
            }
        }
    }

    @Test func explicitChoiceOverridesTheSystemAndSystemChoiceRestoresIt() {
        for language in L10n.supportedLanguages {
            #expect(L10n.resolvedLanguage(preference: language, systemLanguages: ["ja-JP", "fr-CA"]) == language)
            #expect(L10n.nativeLanguageName(language) != language)
        }
        for preference in [nil, L10n.systemLanguagePreference, "unsupported"] as [String?] {
            #expect(L10n.resolvedLanguage(preference: preference, systemLanguages: ["ja-JP", "fr-CA"]) == "fr")
            #expect(L10n.resolvedLanguage(preference: preference, systemLanguages: ["ja-JP"]) == "en")
        }
    }

    @Test func localizedSourceKeysExistInTheirTables() throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = project.appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        let expression = try NSRegularExpression(pattern: #"L10n\.(?:text|format)\(\s*\"((?:\\.|[^\"\\])*)\""#)
        let catalogs = try Dictionary(uniqueKeysWithValues: tables.map { ($0, try catalog(table: $0, language: "en")) })
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            let table = file.path.contains("/Views/") ? "UI"
                : file.lastPathComponent == "WalkingPadBluetoothManager.swift" ? "Bluetooth" : "Common"
            for match in expression.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                let raw = String(source[Range(match.range(at: 1), in: source)!])
                let key = try JSONDecoder().decode(String.self, from: Data(("\"" + raw + "\"").utf8))
                #expect(catalogs[table]?[key] != nil, "Missing \(table) key in \(file.lastPathComponent): \(key)")
            }
        }
    }

    @Test func translationsActuallyResolveInAllSevenLanguages() {
        let expected = ["en": "Manual", "de": "Manuell", "fr": "Manuel", "es": "Manual",
                        "pt": "Manual", "ru": "Ручной", "zh-Hans": "手动"]
        for (language, value) in expected {
            #expect(L10n.localizedText("Manuell", table: "Common", language: language) == value)
        }
    }

    @Test func formattingAcceptsNumbersStringsAndEachLocalesDecimalSeparator() {
        for language in L10n.supportedLanguages {
            let speedFormat = L10n.localizedText("%.1f km/h", table: "Common", language: language)
            let germanRegion = String(format: speedFormat, locale: Locale(identifier: "de_DE"), arguments: [4.5])
            let englishRegion = String(format: speedFormat, locale: Locale(identifier: "en_US"), arguments: [4.5])
            #expect(germanRegion.contains("4,5"))
            #expect(englishRegion.contains("4.5"))
            let connectionFormat = L10n.localizedText("Verbunden mit %@", table: "Common", language: language)
            #expect(String(format: connectionFormat, "TestPad").contains("TestPad"))
            let byteFormat = L10n.localizedText("BLE-Paket ist zu kurz (%d Byte).", table: "Common", language: language)
            #expect(String(format: byteFormat, 17).contains("17"))
        }
        #expect(L10n.format("Verbunden mit %@", "TestPad").contains("TestPad"))
        #expect(L10n.format("BLE-Paket ist zu kurz (%d Byte).", 17).contains("17"))
        #expect(!L10n.format("%.1f km/h", 4.5).contains("%"))
    }

    @Test func bluetoothPermissionTextExistsForEveryLanguage() throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for language in L10n.supportedLanguages {
            let url = project.appendingPathComponent("Resources/\(language).lproj/InfoPlist.strings")
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
            let strings = try #require(plist as? [String: String])
            let description = try #require(strings["NSBluetoothAlwaysUsageDescription"])
            #expect(!description.isEmpty)
        }
    }

    private func catalog(table: String, language: String) throws -> [String: String] {
        let bundle = try #require(L10n.languageBundle(language))
        let url = try #require(bundle.url(forResource: table, withExtension: "strings"))
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try #require(plist as? [String: String])
    }

    private func placeholders(in string: String) -> [String] {
        let expression = try! NSRegularExpression(pattern: #"%(?:\d+\$)?[-+0 #]*\d*(?:\.\d+)?(?:ll|l|z)?[@diuoxXfFeEgGs]"#)
        return expression.matches(in: string, range: NSRange(string.startIndex..., in: string)).map {
            String(string[Range($0.range, in: string)!])
        }
    }
}
