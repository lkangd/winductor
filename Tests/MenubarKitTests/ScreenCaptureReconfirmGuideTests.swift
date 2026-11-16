import AppKit
import XCTest
import Localization
@testable import MenubarKit

// Passive reconfirmation menu block tests (ticket 18, spec §8.4).
// Seam: install replaces the placeholder's top status with guidance.
// Independent spec expectations: the status action directly opens System Settings.
// The explanation asks users to re-enable Screen Recording and restart after macOS reconfirmation.
final class ScreenCaptureReconfirmGuideTests: XCTestCase {
    func testLocalizedReconfirmationPreservesDirectSettingsAction() {
        let expected: [(Language, String)] = [
            (.english, "Screen Recording Permission Needs Confirmation"),
            (.simplifiedChinese, "屏幕录制权限需重新确认"),
            (.traditionalChinese, "需要重新確認螢幕錄製權限")
        ]
        for (language, title) in expected {
            let localization = Localization(language: language)
            var opened = false
            let target = ActionTarget { opened = true }
            let menu = PlaceholderMenu.build(localization: localization)
            ScreenCaptureReconfirmGuide.install(into: menu, statusLineTarget: target, action: #selector(ActionTarget.openScreenCaptureSettings), localization: localization)
            XCTAssertEqual(menu.items[0].title, title)
            XCTAssertEqual(menu.items.count, 13)
            XCTAssertFalse(menu.items[1].isEnabled)
            _ = menu.items[0].target?.perform(menu.items[0].action!, with: menu.items[0])
            XCTAssertTrue(opened)
        }
    }
    private final class ActionTarget: NSObject {
        let handler: () -> Void
        init(handler: @escaping () -> Void) { self.handler = handler }
        @objc func openScreenCaptureSettings() { handler() }
    }

    /// Independent literal expectations protect translated reconfirmation copy.
    func testStatusLineAndNoticeTextsAreVerbatim() {
        XCTAssertEqual(ScreenCaptureReconfirmGuide.statusLineTitle(localization: Localization(language: .simplifiedChinese)), "屏幕录制权限需重新确认")
        XCTAssertEqual(
            ScreenCaptureReconfirmGuide.noticeText(localization: Localization(language: .simplifiedChinese)),
            "macOS 会定期要求重新确认屏幕录制权限。请在系统设置中重新打开开关，然后重启应用。"
        )
    }

    /// Status has a target/action; the explanation is disabled and has no action.
    func testMenuItemsAvailability() {
        let target = ActionTarget(handler: {})
        let items = ScreenCaptureReconfirmGuide.menuItems(statusLineTarget: target,
                                                         action: #selector(ActionTarget.openScreenCaptureSettings), localization: Localization(language: .simplifiedChinese))
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].title, ScreenCaptureReconfirmGuide.statusLineTitle(localization: Localization(language: .simplifiedChinese)))
        XCTAssertTrue(items[0].isEnabled)
        XCTAssertEqual(items[0].action, #selector(ActionTarget.openScreenCaptureSettings))
        XCTAssertEqual(items[0].target as? ActionTarget, target)

        XCTAssertEqual(items[1].title, ScreenCaptureReconfirmGuide.noticeText(localization: Localization(language: .simplifiedChinese)))
        XCTAssertFalse(items[1].isEnabled)
        XCTAssertNil(items[1].action)
    }

    /// Replace the first placeholder status and insert the explanation while preserving all remaining items.
    func testInstallReplacesPlaceholderStatusLineAndKeepsRest() {
        let menu = PlaceholderMenu.build(localization: Localization(language: .simplifiedChinese))
        let target = ActionTarget(handler: {})
        ScreenCaptureReconfirmGuide.install(into: menu, statusLineTarget: target,
                                            action: #selector(ActionTarget.openScreenCaptureSettings), localization: Localization(language: .simplifiedChinese))

        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(titles, [
            "屏幕录制权限需重新确认",
            "macOS 会定期要求重新确认屏幕录制权限。请在系统设置中重新打开开关，然后重启应用。",
            "保存预设",
            "恢复预设",
            "撤销上次恢复",
            "管理预设…",
            "设置",
            "需要授权",
            "退出 Winductor",
        ])

        // The actionable status stays first and the old placeholder status is absent.
        XCTAssertFalse(titles.contains("未就绪"))
        XCTAssertEqual(menu.items.first?.isEnabled, true)
    }
}
