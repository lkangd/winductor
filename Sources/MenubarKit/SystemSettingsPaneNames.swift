import Foundation
import Localization

/// System Settings labels follow the system's primary language, independently of the app preference.
/// The macOS 27 names were verified in SecurityPrivacyExtension's shipped en/zh_CN/zh_TW loctables.
/// Earlier names retain the existing macOS 15/26 navigation; deep links do not change by version.
public struct SystemSettingsPaneNames: Equatable {
    public let privacySection: String
    public let accessibility: String
    public let screenCapture: String
    public let settings: String

    public static func forSystem(_ version: OperatingSystemVersion,
                                 preferredLanguages: [String] = Locale.preferredLanguages) -> SystemSettingsPaneNames {
        let language = Language.resolve(preference: .system, preferredLanguages: Array(preferredLanguages.prefix(1)))
        let localization = Localization(language: language)
        return SystemSettingsPaneNames(
            privacySection: localization.text(version.majorVersion >= 27 ? "pane.privacy27" : "pane.privacy", table: "Shell"),
            accessibility: localization.text(version.majorVersion >= 27 ? "pane.accessibility27" : "pane.accessibility", table: "Shell"),
            screenCapture: localization.text("pane.screenCapture", table: "Shell"),
            settings: localization.text("pane.settings", table: "Shell"))
    }

    public static var current: SystemSettingsPaneNames {
        forSystem(ProcessInfo.processInfo.operatingSystemVersion)
    }

    public func name(of kind: PermissionMonitor.Kind) -> String {
        switch kind {
        case .accessibility: accessibility
        case .screenCapture: screenCapture
        }
    }

    public func settingsPath(of kind: PermissionMonitor.Kind) -> String {
        "\(settings) › \(privacySection) › \(name(of: kind))"
    }
}
