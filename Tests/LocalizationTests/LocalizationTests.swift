import Foundation
import XCTest
import Localization

final class LocalizationTests: XCTestCase {
    func testOrderedSystemPreferencesAndScriptPrecedence() {
        let cases: [([String], Language)] = [
            (["fr-FR", "zh-Hant-CN", "en"], .traditionalChinese),
            (["zh-Hans-TW"], .simplifiedChinese),
            (["zh-CN"], .simplifiedChinese), (["zh-SG"], .simplifiedChinese),
            (["zh-TW"], .traditionalChinese), (["zh-HK"], .traditionalChinese),
            (["zh-MO"], .traditionalChinese), (["zh"], .simplifiedChinese),
            (["en-AU", "zh-Hant"], .english), (["fr", "de"], .english), ([], .english),
        ]
        for (preferences, expected) in cases {
            XCTAssertEqual(Language.resolve(preference: .system, preferredLanguages: preferences), expected)
        }
        XCTAssertEqual(Language.resolve(preference: .english, preferredLanguages: ["zh-TW"]), .english)
    }
}

extension LocalizationTests {
    func testPreferencePersistenceAndRestartRequirement() {
        let domain = "test.winductor.language.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = LanguagePreferenceStore(defaults: defaults)
        XCTAssertEqual(store.selection, .system)
        defaults.set("unsupported", forKey: "languagePreference")
        XCTAssertEqual(store.selection, .system)
        let settings = LanguageSettings(store: store, startupPreference: .system)
        settings.selection = .traditionalChinese
        XCTAssertEqual(LanguagePreferenceStore(defaults: UserDefaults(suiteName: domain)!).selection, .traditionalChinese)
        XCTAssertTrue(settings.restartRequired)
        settings.selection = .system
        XCTAssertFalse(settings.restartRequired)
    }
}

extension LocalizationTests {
    func testLocalizedControlsAndIndependentRegion() {
        let english = Localization(language: .english, region: Locale(identifier: "de_DE"))
        let simplified = Localization(language: .simplifiedChinese, region: Locale(identifier: "de_DE"))
        let traditional = Localization(language: .traditionalChinese, region: Locale(identifier: "en_US"))
        XCTAssertEqual(english.text("title", table: "Language"), "Language")
        XCTAssertEqual(simplified.text("title", table: "Language"), "语言")
        XCTAssertEqual(traditional.text("title", table: "Language"), "語言")
        XCTAssertEqual(simplified.number(1234.5), "1.234,5")
        XCTAssertEqual(english.number(1234.5), simplified.number(1234.5))
        XCTAssertEqual(traditional.number(1234.5), "1,234.5")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(english.date(date), simplified.date(date))
        XCTAssertEqual(traditional.text("unknown", table: "Language"), "unknown")
    }

    func testMissingTranslationFallsBackToEnglish() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("bundle")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("en.lproj"), withIntermediateDirectories: true)
        try "\"greeting\" = \"Hello %@\";".write(to: root.appendingPathComponent("en.lproj/Fixture.strings"), atomically: true, encoding: .utf8)
        let localization = Localization(language: .traditionalChinese, bundle: try XCTUnwrap(Bundle(url: root)))
        XCTAssertEqual(localization.format("greeting", table: "Fixture", "reader"), "Hello reader")
    }
}

extension LocalizationTests {
    func testAllEntryPointsReadTheSameIsolatedSavedPreference() throws {
        guard let bin = ProcessInfo.processInfo.environment["WINDUCTOR_LOCALIZATION_BIN_DIR"] else {
            throw XCTSkip("Set WINDUCTOR_LOCALIZATION_BIN_DIR to exercise compiled entry points")
        }
        let domain = "test.winductor.process-language.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = LanguagePreferenceStore(defaults: defaults)
        for (selection, expected) in [(LanguagePreference.english, "en: Language"),
                                      (.simplifiedChinese, "zh-Hans: 语言"),
                                      (.traditionalChinese, "zh-Hant: 語言")] {
            store.selection = selection
            defaults.synchronize()
            for executable in ["Winductor", "DebugCLI", "VerifyCLI"] {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: bin).appendingPathComponent(executable)
                process.arguments = ["--localization-check"]
                process.environment = ProcessInfo.processInfo.environment.merging(
                    ["WINDUCTOR_LANGUAGE_PREFERENCES_DOMAIN": domain], uniquingKeysWith: { _, new in new })
                let output = Pipe()
                process.standardOutput = output
                try process.run()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                XCTAssertEqual(process.terminationStatus, 0, executable)
                XCTAssertTrue(String(decoding: data, as: UTF8.self).hasPrefix(expected + "\n"), executable)
            }
        }
    }

    func testLanguageSliceHasMatchingKeysAndUsableTranslations() throws {
        let expectedKeys: Set<String> = ["title", "system", "en", "zh-Hans", "zh-Hant", "restartHint", "restartRequired", "accessibilityHint", "debugHelp", "verifyHelp"]
        for language in Language.allCases {
            let resource = try XCTUnwrap(Localization.resources.url(forResource: "Language", withExtension: "strings", subdirectory: nil, localization: language.rawValue))
            let data = try Data(contentsOf: resource)
            let dictionary = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
            XCTAssertEqual(Set(dictionary.keys), expectedKeys)
            XCTAssertTrue(dictionary.values.allSatisfy { !$0.isEmpty })
        }
    }
}

extension LocalizationTests {
    func testPackagedApplicationUsesItsOwnLocalizedResources() throws {
        guard let source = ProcessInfo.processInfo.environment["WINDUCTOR_LOCALIZATION_APP"] else {
            throw XCTSkip("Set WINDUCTOR_LOCALIZATION_APP to verify a built application")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appendingPathComponent("Winductor.app")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: app)
        let bundle = try XCTUnwrap(Bundle(url: app))
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleDevelopmentRegion") as? String, "en")
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleLocalizations") as? [String], ["en", "zh-Hans", "zh-Hant"])
        let domain = "test.winductor.packaged-language.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = LanguagePreferenceStore(defaults: defaults)
        for (selection, expected) in [(LanguagePreference.english, "en: Language"),
                                      (.simplifiedChinese, "zh-Hans: 语言"),
                                      (.traditionalChinese, "zh-Hant: 語言")] {
            store.selection = selection
            defaults.synchronize()
            let process = Process()
            process.executableURL = app.appendingPathComponent("Contents/MacOS/Winductor")
            process.currentDirectoryURL = directory
            process.arguments = ["--localization-check"]
            process.environment = ["WINDUCTOR_LANGUAGE_PREFERENCES_DOMAIN": domain,
                                   "PACKAGE_RESOURCE_BUNDLE_PATH": "/nonexistent",
                                   "PACKAGE_RESOURCE_BUNDLE_URL": "/nonexistent"]
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            XCTAssertTrue(text.hasPrefix(expected + "\n"), text)
            XCTAssertTrue(text.contains(app.appendingPathComponent("Contents/Resources/Winductor_Localization.bundle").path), text)
            XCTAssertFalse(text.contains(".build"), text)
        }
    }
}

extension LocalizationTests {
    func testStartupSnapshotIsFrozenUntilNextLaunch() {
        let domain = "test.winductor.restart.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = LanguagePreferenceStore(defaults: defaults)
        let running = Localization(preference: store.selection, preferredLanguages: ["zh-Hant"])
        store.selection = .english
        XCTAssertEqual(running.text("title", table: "Language"), "語言")
        let relaunched = Localization(preference: store.selection, preferredLanguages: ["zh-Hant"])
        XCTAssertEqual(relaunched.text("title", table: "Language"), "Language")
        store.selection = .system
        let systemChanged = Localization(preference: store.selection, preferredLanguages: ["zh-Hans"])
        XCTAssertEqual(systemChanged.text("title", table: "Language"), "语言")
    }
}
