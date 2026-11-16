import XCTest
import Localization
@testable import MenubarKit

// Pure permission-guide state tests (ui-refactor 05, spec §6).
// Seam: PermissionGuideState derives row status, navigation hints, action visibility, and footer states.
// Footer states cover waiting, newly ready requiring restart, and ready since launch requiring none.
// Independent literal expectations follow spec §6; pane names and paths use an injected macOS 15 version by default.
final class PermissionGuideStateTests: XCTestCase {
    func testAppProseAndSystemNavigationUseIndependentLanguagesAcrossReadinessStates() {
        let names = SystemSettingsPaneNames.forSystem(OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0), preferredLanguages: ["en-US"])
        let expected: [(Language, String, String)] = [
            (.english, "Authorize Winductor", "Restart Now"),
            (.simplifiedChinese, "授权 Winductor", "立即重启"),
            (.traditionalChinese, "授權 Winductor", "立即重新啟動")
        ]
        for (language, title, restart) in expected {
            let localization = Localization(language: language)
            for accessibility in [false, true] {
                for capture in [false, true] {
                    for history in [false, true] {
                        let state = PermissionGuideState(status: status(accessibility: accessibility, screenCapture: capture), hasBeenNotReady: history, paneNames: names, localization: localization)
                        XCTAssertEqual(state.title, title)
                        XCTAssertEqual(state.rows[0].name, "Device Control and Data Access")
                        XCTAssertEqual(state.rows[1].settingsPath, capture ? nil : "System Settings › Privacy & Security › Screen & System Audio Recording")
                        XCTAssertEqual(state.footer.showsRestartButton, accessibility && capture && history)
                        XCTAssertEqual(state.restartButtonTitle, restart)
                        XCTAssertEqual(state.rows.map(\.showsOpenSettingsButton), [!accessibility, !capture])
                    }
                }
            }
        }
    }

    private let macOS15 = SystemSettingsPaneNames.forSystem(OperatingSystemVersion(majorVersion: 15, minorVersion: 0,
                                                                                    patchVersion: 0), preferredLanguages: ["zh-Hans"])
    private let macOS27 = SystemSettingsPaneNames.forSystem(OperatingSystemVersion(majorVersion: 27, minorVersion: 2,
                                                                                    patchVersion: 0), preferredLanguages: ["zh-Hans"])

    private func makeState(_ status: PermissionMonitor.Status, hasBeenNotReady: Bool,
                           paneNames: SystemSettingsPaneNames? = nil) -> PermissionGuideState {
        PermissionGuideState(status: status, hasBeenNotReady: hasBeenNotReady, paneNames: paneNames ?? macOS15, localization: Localization(language: .simplifiedChinese))
    }

    private func status(accessibility: Bool, screenCapture: Bool, reconfirm: Bool = false) -> PermissionMonitor.Status {
        PermissionMonitor.Status(accessibilityGranted: accessibility, screenCaptureGranted: screenCapture,
                                 screenCaptureNeedsReconfirm: reconfirm)
    }

    /// Header and row copy follow §6, with Accessibility before Screen Recording.
    func testHeaderAndRowCopyVerbatim() {
        let state = makeState(status(accessibility: false, screenCapture: false), hasBeenNotReady: true)
        XCTAssertEqual(state.title, "授权 Winductor")
        XCTAssertEqual(state.subtitle, "需要两项系统权限来读取和移动窗口。只在本机使用，不上传任何数据。")
        XCTAssertEqual(state.rows.map(\.kind), [.accessibility, .screenCapture])
        XCTAssertEqual(state.rows.map(\.name), ["辅助功能", "录屏与系统录音"])
        XCTAssertEqual(state.rows.map(\.detail), ["读取和设置窗口的位置、大小，以及最小化与全屏。",
                                                  "读取各屏幕、各桌面上的窗口列表与标题，不录制画面。"])
        XCTAssertEqual(state.rows.map(\.symbolName), ["accessibility", "record.circle"])
    }

    /// Both ungranted: paths and settings buttons remain visible; footer waits without restart.
    func testNoneGranted() {
        let state = makeState(status(accessibility: false, screenCapture: false), hasBeenNotReady: true)
        XCTAssertEqual(state.rows.map(\.isGranted), [false, false])
        XCTAssertEqual(state.rows.map(\.settingsPath), ["系统设置 › 隐私与安全性 › 辅助功能",
                                                        "系统设置 › 隐私与安全性 › 录屏与系统录音"])
        XCTAssertEqual(state.rows.map(\.showsOpenSettingsButton), [true, true])
        XCTAssertEqual(state.footer, .waiting)
        XCTAssertNil(state.footerTitle)
        XCTAssertEqual(state.footerCaption, "授权后这里会自动更新。")
        XCTAssertFalse(state.footer.showsRestartButton)
    }

    /// Accessibility granted: its path/action becomes a granted indicator; Screen Recording remains pending.
    func testOneGranted() {
        let state = makeState(status(accessibility: true, screenCapture: false), hasBeenNotReady: true)
        XCTAssertEqual(state.rows.map(\.isGranted), [true, false])
        XCTAssertEqual(state.rows.map(\.settingsPath), [nil, "系统设置 › 隐私与安全性 › 录屏与系统录音"])
        XCTAssertEqual(state.rows.map(\.showsOpenSettingsButton), [false, true])
        XCTAssertEqual(state.rows[0].grantedText, "已授权")
        XCTAssertEqual(state.footer, .waiting)
    }

    /// Only Screen Recording granted is the symmetric case.
    func testOnlyScreenCaptureGranted() {
        let state = makeState(status(accessibility: false, screenCapture: true), hasBeenNotReady: true)
        XCTAssertEqual(state.rows.map(\.isGranted), [false, true])
        XCTAssertEqual(state.footer, .waiting)
    }

    /// Permissions granted during this run show ready heading, restart caption, and Restart Now.
    func testBothGrantedDuringRunRequiresRestart() {
        let state = makeState(status(accessibility: true, screenCapture: true), hasBeenNotReady: true)
        XCTAssertEqual(state.rows.map(\.isGranted), [true, true])
        XCTAssertEqual(state.rows.map(\.showsOpenSettingsButton), [false, false])
        XCTAssertEqual(state.rows.map(\.settingsPath), [nil, nil])
        XCTAssertEqual(state.footer, .restartRequired)
        XCTAssertEqual(state.footerTitle, "两项授权已齐备")
        XCTAssertEqual(state.footerCaption, "重启 Winductor 后生效。")
        XCTAssertTrue(state.footer.showsRestartButton)
        XCTAssertEqual(state.restartButtonTitle, "立即重启")
    }

    /// Permissions ready since launch remain granted when the guide opens from General.
    /// The ready footer confirms normal save/restore use without Restart Now.
    func testAlreadyReadyNeedsNoRestart() {
        let state = makeState(status(accessibility: true, screenCapture: true), hasBeenNotReady: false)
        XCTAssertEqual(state.rows.map(\.isGranted), [true, true])
        XCTAssertEqual(state.footer, .alreadyReady)
        XCTAssertEqual(state.footerTitle, "两项授权已齐备")
        XCTAssertEqual(state.footerCaption, "Winductor 已可正常保存和恢复布局。")
        XCTAssertFalse(state.footer.showsRestartButton)
        XCTAssertEqual(state.footerTexts, ["两项授权已齐备", "Winductor 已可正常保存和恢复布局。"])
    }

    /// Incomplete permissions always wait, regardless of readiness history.
    func testNotReadyIsWaitingRegardlessOfHistory() {
        let state = makeState(status(accessibility: true, screenCapture: false), hasBeenNotReady: false)
        XCTAssertEqual(state.footer, .waiting)
        XCTAssertFalse(state.footer.showsRestartButton)
    }

    /// Successful screen-capture preflight with pending reconfirmation still renders ungranted and waiting.
    func testScreenCaptureReconfirmCountsAsNotGranted() {
        let state = makeState(status(accessibility: true, screenCapture: true, reconfirm: true),
                                         hasBeenNotReady: true)
        XCTAssertEqual(state.rows.map(\.isGranted), [true, false])
        XCTAssertEqual(state.footer, .waiting)
    }

    /// macOS 27 uses the new control-pane and privacy-section labels while preserving the explanatory prose.
    func testMacOS27RowNamesAndPaths() {
        let state = makeState(status(accessibility: false, screenCapture: false), hasBeenNotReady: true,
                              paneNames: macOS27)
        XCTAssertEqual(state.rows.map(\.name), ["设备控制和数据访问", "录屏与系统录音"])
        XCTAssertEqual(state.rows.map(\.settingsPath), ["系统设置 › 隐私与安全 › 设备控制和数据访问",
                                                        "系统设置 › 隐私与安全 › 录屏与系统录音"])
        XCTAssertEqual(state.rows.map(\.detail), ["读取和设置窗口的位置、大小，以及最小化与全屏。",
                                                  "读取各屏幕、各桌面上的窗口列表与标题，不录制画面。"])
    }
}
