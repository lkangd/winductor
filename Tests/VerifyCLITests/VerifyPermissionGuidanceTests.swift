import Foundation
import Localization
import XCTest
@testable import VerifyCLI

final class VerifyPermissionGuidanceTests: XCTestCase {
    func testSystemPaneCaptionsFollowSystemLanguageAndVersionWhileProseFollowsApp() {
        for (version, languages, accessibility, screen) in [
            (26, ["zh-TW"], "輔助使用", "螢幕與系統錄音"),
            (27, ["zh-TW"], "裝置控制和資料取用", "螢幕與系統錄音"),
            (27, ["fr-FR", "zh-TW"], "Device Control and Data Access", "Screen & System Audio Recording"),
        ] {
            let output = VerifyPermissionGuidance.message(accessibilityGranted: false, screenCaptureGranted: true,
                localization: Localization(language: .english),
                version: OperatingSystemVersion(majorVersion: version, minorVersion: 0, patchVersion: 0),
                preferredLanguages: languages)
            XCTAssertTrue(output.contains("Missing permissions; cannot enumerate windows"), output)
            XCTAssertTrue(output.contains(accessibility + ": x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"), output)
            XCTAssertTrue(output.contains(screen + ": x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"), output)
        }
    }
}
