import Foundation

public enum LanguagePreference: String, CaseIterable {
    case system, english = "en", simplifiedChinese = "zh-Hans", traditionalChinese = "zh-Hant"
}

public enum Language: String, CaseIterable {
    case english = "en", simplifiedChinese = "zh-Hans", traditionalChinese = "zh-Hant"

    public static func resolve(preference: LanguagePreference, preferredLanguages: [String]) -> Language {
        if preference != .system { return Language(rawValue: preference.rawValue) ?? .english }
        for identifier in preferredLanguages {
            let parts = identifier.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-").map(String.init)
            guard let base = parts.first else { continue }
            if base == "en" { return .english }
            if base == "zh" {
                if parts.contains("hans") { return .simplifiedChinese }
                if parts.contains("hant") { return .traditionalChinese }
                return parts.contains(where: { ["tw", "hk", "mo"].contains($0) }) ? .traditionalChinese : .simplifiedChinese
            }
        }
        return .english
    }
}

/// All executables share this dedicated preference domain, independent of Bundle.main.
public final class LanguagePreferenceStore {
    public static let shared = LanguagePreferenceStore(defaults: UserDefaults(suiteName: ProcessInfo.processInfo.environment["WINDUCTOR_LANGUAGE_PREFERENCES_DOMAIN"] ?? "com.lkangd.winductor.language")!)
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public var selection: LanguagePreference {
        get { LanguagePreference(rawValue: defaults.string(forKey: "languagePreference") ?? "") ?? .system }
        set { defaults.set(newValue.rawValue, forKey: "languagePreference") }
    }
}

/// Saving a choice never mutates the process's resolved language.
public final class LanguageSettings {
    private let store: LanguagePreferenceStore
    public let startupPreference: LanguagePreference

    public init(store: LanguagePreferenceStore, startupPreference: LanguagePreference) {
        self.store = store
        self.startupPreference = startupPreference
    }

    public var selection: LanguagePreference {
        get { store.selection }
        set { store.selection = newValue }
    }
    public var restartRequired: Bool { selection != startupPreference }
}

/// Message language and regional formatting are intentionally independent.
public struct Localization {
    public let language: Language
    public let region: Locale
    private let bundle: Bundle

    public static var resources: Bundle {
        if Bundle.main.bundleURL.pathExtension == "app" {
            guard let url = Bundle.main.resourceURL?.appendingPathComponent("Winductor_Localization.bundle"),
                  let bundle = Bundle(url: url) else {
                preconditionFailure("Packaged localization resources are missing")
            }
            return bundle
        }
        return Bundle.module
    }

    public init(language: Language, region: Locale = .autoupdatingCurrent, bundle: Bundle = Localization.resources) {
        self.language = language
        self.region = region
        self.bundle = bundle
    }

    public init(preference: LanguagePreference, preferredLanguages: [String] = Locale.preferredLanguages,
                region: Locale = .autoupdatingCurrent, bundle: Bundle = Localization.resources) {
        self.init(language: Language.resolve(preference: preference, preferredLanguages: preferredLanguages),
                  region: region, bundle: bundle)
    }

    public func text(_ key: String, table: String) -> String {
        let sentinel = "__winductor_missing_translation__"
        for language in [language, .english] {
            guard let url = bundle.url(forResource: language.rawValue, withExtension: "lproj"),
                  let localized = Bundle(url: url) else { continue }
            let value = localized.localizedString(forKey: key, value: sentinel, table: table)
            if value != sentinel { return value }
        }
        return key
    }

    public func format(_ key: String, table: String, _ arguments: CVarArg...) -> String {
        formatted(key, table: table, arguments: arguments)
    }

    fileprivate func formatted(_ key: String, table: String, arguments: [CVarArg]) -> String {
        String(format: text(key, table: table), locale: region, arguments: arguments)
    }

    public func date(_ value: Date, dateStyle: DateFormatter.Style = .medium,
                     timeStyle: DateFormatter.Style = .short) -> String {
        let formatter = DateFormatter()
        formatter.locale = region
        formatter.dateStyle = dateStyle
        formatter.timeStyle = timeStyle
        return formatter.string(from: value)
    }

    public func number(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = region
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}

public enum L10n {
    public static let startupPreference = LanguagePreferenceStore.shared.selection
    public static let current = Localization(preference: startupPreference)
    public static func initialize() { _ = current }
    public static func tr(_ key: String, table: String) -> String { current.text(key, table: table) }
    public static func format(_ key: String, table: String, _ arguments: CVarArg...) -> String {
        current.formatted(key, table: table, arguments: arguments)
    }
}

/// Recognizes only the standalone resource probe, optionally accompanied by Foundation's
/// process-local system-language override. Command and option values are never inspected.
public enum LocalizationProbe {
    public static func isInvocation(_ arguments: [String]) -> Bool {
        if arguments == ["--localization-check"] { return true }
        guard arguments.count == 3 else { return false }
        return (arguments[0] == "--localization-check" && arguments[1] == "-AppleLanguages")
            || (arguments[0] == "-AppleLanguages" && arguments[2] == "--localization-check")
    }
}
