import Foundation
import Localization
import XCTest
@testable import MenubarKit

// OS-specific System Settings permission labels shared by guide paths and General (ui-refactor 09).
// Seam: forSystem with injected OS version and system language.
// Independent label sources:
// macOS 27 SecurityPrivacyExtension's installed localization tables,
// including Localizable ACCESSIBILITY and SCREENANDAUDIOCAPTURE,
// and InfoPlist CFBundleDisplayName for the privacy section.
// For macOS 15/26, Apple's Chinese user guide mh43185 documents Accessibility navigation,
// and mchld6aa7d23 documents Screen & System Audio Recording navigation.
final class SystemSettingsPaneNamesTests: XCTestCase {
    func testSystemLanguageIsResolvedIndependentlyAndUnsupportedFallsBackToEnglish() {
        let version = OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)
        let traditional = SystemSettingsPaneNames.forSystem(version, preferredLanguages: ["zh-TW"])
        XCTAssertEqual(traditional.settingsPath(of: .accessibility), "系統設定 › 隱私權與安全性 › 輔助使用")
        let english = SystemSettingsPaneNames.forSystem(version, preferredLanguages: ["fr-FR"])
        XCTAssertEqual(english.settingsPath(of: .screenCapture), "System Settings › Privacy & Security › Screen & System Audio Recording")
    }

    private func names(_ major: Int, _ minor: Int = 0) -> SystemSettingsPaneNames {
        .forSystem(OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0), preferredLanguages: ["zh-Hans"])
    }

    /// macOS 15/26 retain Accessibility under Privacy & Security.
    func testBeforeMacOS27UsesAccessibilityNaming() {
        for version in [names(15), names(15, 6), names(26), names(26, 4)] {
            XCTAssertEqual(version.name(of: .accessibility), "辅助功能")
            XCTAssertEqual(version.name(of: .screenCapture), "录屏与系统录音")
            XCTAssertEqual(version.settingsPath(of: .accessibility), "系统设置 › 隐私与安全性 › 辅助功能")
            XCTAssertEqual(version.settingsPath(of: .screenCapture), "系统设置 › 隐私与安全性 › 录屏与系统录音")
        }
    }

    /// macOS 27 renames Accessibility to Device Control and Data Access.
    func testMacOS27UsesDeviceControlNaming() {
        for version in [names(27), names(27, 2), names(28)] {
            XCTAssertEqual(version.name(of: .accessibility), "设备控制和数据访问")
            XCTAssertEqual(version.name(of: .screenCapture), "录屏与系统录音")
            XCTAssertEqual(version.settingsPath(of: .accessibility), "系统设置 › 隐私与安全 › 设备控制和数据访问")
            XCTAssertEqual(version.settingsPath(of: .screenCapture), "系统设置 › 隐私与安全 › 录屏与系统录音")
        }
    }

    /// Current names follow the running OS version and primary system language.
    func testCurrentFollowsRunningSystem() {
        XCTAssertEqual(SystemSettingsPaneNames.current, .forSystem(ProcessInfo.processInfo.operatingSystemVersion))
    }
}
