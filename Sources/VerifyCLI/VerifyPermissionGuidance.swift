import Foundation
import Localization

/// The missing-permission presentation is shared by the executable and isolated fixtures.
enum VerifyPermissionGuidance {
    static func message(accessibilityGranted: Bool, screenCaptureGranted: Bool,
                        localization: Localization = L10n.current,
                        version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                        preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        func text(_ key: String) -> String { localization.text(key, table: "VerifyCLI") }
        let panes = SystemSettingsPaneNames.forSystem(version, preferredLanguages: preferredLanguages)
        return """
        verify: \(text("missingPermissions"))
          \(text("accessibility")): \(accessibilityGranted ? "✓" : "✗")
          \(text("screenRecording")): \(screenCaptureGranted ? "✓" : "✗")
        \(text("enablePermissions"))
        \(panes.accessibility): x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility
        \(panes.screenCapture): x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture

        """
    }
}
