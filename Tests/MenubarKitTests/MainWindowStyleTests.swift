import SwiftUI
import XCTest
import Localization
@testable import MenubarKit

// Sidebar foreground/inactive appearance (ui-refactor review, spec §5.2).
// Seam: EnvironmentValues.isMainWindowKey; only this window being key counts as foreground.
// Test the function directly because writing .active to EnvironmentValues normalizes it to .key.
final class MainWindowStyleTests: XCTestCase {
    func testLightContentBackgroundIsPureWhite() throws {
        let appearance = try XCTUnwrap(NSAppearance(named: .aqua))
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = MainContentBackground.color.usingColorSpace(.deviceRGB)
        }
        let color = try XCTUnwrap(resolved)
        XCTAssertEqual(color.redComponent, 1, accuracy: 0.001)
        XCTAssertEqual(color.greenComponent, 1, accuracy: 0.001)
        XCTAssertEqual(color.blueComponent, 1, accuracy: 0.001)
        XCTAssertEqual(color.alphaComponent, 1, accuracy: 0.001)
    }

    func testDarkContentBackgroundKeepsSystemWindowColor() throws {
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        var resolved: NSColor?, expected: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = MainContentBackground.color.usingColorSpace(.deviceRGB)
            expected = NSColor.windowBackgroundColor.usingColorSpace(.deviceRGB)
        }
        let color = try XCTUnwrap(resolved), original = try XCTUnwrap(expected)
        XCTAssertEqual(color.redComponent, original.redComponent, accuracy: 0.001)
        XCTAssertEqual(color.greenComponent, original.greenComponent, accuracy: 0.001)
        XCTAssertEqual(color.blueComponent, original.blueComponent, accuracy: 0.001)
    }

    func testOnlyKeyCountsAsForeground() {
        XCTAssertTrue(EnvironmentValues.isMainWindowKey(.key))
        XCTAssertFalse(EnvironmentValues.isMainWindowKey(.active), "Use inactive styling when another app window is key")
        XCTAssertFalse(EnvironmentValues.isMainWindowKey(.inactive))
    }
}

final class ShellDialogLocalizationTests: XCTestCase {
    func testRenameAliasAndDeletionPreserveUserNamesAcrossLanguages() {
        let expected: [(Language, String, String)] = [
            (.english, "Rename Preset", "Delete preset “工作 🧭”?"),
            (.simplifiedChinese, "重命名预设", "删除预设「工作 🧭」？"),
            (.traditionalChinese, "重新命名預設組合", "刪除預設組合「工作 🧭」？")
        ]
        for (language, renameTitle, deleteTitle) in expected {
            var alerts: [NSAlert] = []
            var response = NSApplication.ModalResponse.alertFirstButtonReturn
            let dialogs = AlertPresetManagerDialogs(localization: Localization(language: language), present: { alert in
                alerts.append(alert)
                return response
            })
            XCTAssertEqual(dialogs.promptRename(currentName: "工作 🧭", message: nil), "工作 🧭")
            XCTAssertEqual(alerts.last?.messageText, renameTitle)
            XCTAssertEqual(dialogs.promptAlias(currentAlias: "Studio 🧭", placeholder: "DELL"), "Studio 🧭")
            XCTAssertTrue(alerts.last!.informativeText.contains("DELL"))
            XCTAssertTrue(dialogs.confirmDelete(presetName: "工作 🧭"))
            XCTAssertEqual(alerts.last?.messageText, deleteTitle)
            XCTAssertEqual(alerts.last?.buttons.first?.hasDestructiveAction, true)
            XCTAssertTrue(dialogs.confirmDeleteTopology(name: "Studio 🧭", presetCount: 2))
            XCTAssertTrue(alerts.last!.messageText.contains("Studio 🧭"))
            XCTAssertTrue(alerts.last!.informativeText.contains("2"))
            response = .alertSecondButtonReturn
            XCTAssertNil(dialogs.promptRename(currentName: "工作 🧭", message: "External error Ω"))
            XCTAssertEqual(alerts.last?.informativeText, "External error Ω")
            XCTAssertFalse(dialogs.confirmDelete(presetName: "工作 🧭"))
        }
    }
}

final class ShellGeneralStateTests: XCTestCase {
    // Existing public settings state from ticket 02, characterized for Shell's three-language matrix.
    func testLoginLaunchAndUnavailableActionsRemainIndependentOfPresentationLanguage() {
        for language in Language.allCases {
            for loginLaunch in [false, true] {
                let state = GeneralPageState.make(
                    status: PermissionMonitor.Status(accessibilityGranted: false, screenCaptureGranted: false, screenCaptureNeedsReconfirm: false),
                    loginLaunchChecked: loginLaunch, canUndo: false,
                    presetsFolder: URL(fileURLWithPath: "/tmp/Studio Ω/presets"),
                    logsFolder: URL(fileURLWithPath: "/tmp/Studio Ω/logs"),
                    paneNames: .forSystem(OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0), preferredLanguages: ["en-US"]),
                    localization: Localization(language: language))
                XCTAssertEqual(state.loginLaunchChecked, loginLaunch)
                XCTAssertFalse(state.canUndo)
                XCTAssertFalse(state.accessibilityGranted)
                XCTAssertFalse(state.screenCaptureGranted)
                XCTAssertEqual(state.accessibilityName, "Device Control and Data Access")
                XCTAssertTrue(state.dataCaption.contains("/tmp/Studio Ω"))
            }
        }
    }
}
