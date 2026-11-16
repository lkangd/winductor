import AppKit
import SwiftUI
import XCTest
import Localization
@testable import MenubarKit

// Permission window tests (ticket 18, rewritten in ui-refactor 05): text, updates, and window shape.
// Public seams: visible/status text, button visibility, and row/footer actions.
// View buttons use the same press methods; injected closures capture settings and restart requests.
// Expected copy uses independent spec §6 literals.
final class PermissionGuideWindowTests: XCTestCase {
    private var openedSettings: [PermissionMonitor.Kind] = []
    private var relaunchCount = 0
    private var guide: PermissionGuideWindow!

    override func setUp() {
        openedSettings = []
        relaunchCount = 0
        guide = PermissionGuideWindow(
            localization: Localization(language: .simplifiedChinese),
            paneNames: .forSystem(OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0), preferredLanguages: ["zh-Hans"]),
            openSettings: { [unowned self] kind in self.openedSettings.append(kind) },
            relaunch: { [unowned self] in self.relaunchCount += 1 }
        )
    }

    private func status(accessibility: Bool, screenCapture: Bool) -> PermissionMonitor.Status {
        PermissionMonitor.Status(accessibilityGranted: accessibility, screenCaptureGranted: screenCapture,
                                 screenCaptureNeedsReconfirm: false)
    }

    /// Full initial copy includes header, macOS 15 permission names/paths, and waiting caption.
    func testSpec6TextsVerbatim() {
        let texts = guide.visibleTexts
        XCTAssertTrue(texts.contains("授权 Winductor"))
        XCTAssertTrue(texts.contains("需要两项系统权限来读取和移动窗口。只在本机使用，不上传任何数据。"))
        XCTAssertTrue(texts.contains("辅助功能"))
        XCTAssertTrue(texts.contains("读取和设置窗口的位置、大小，以及最小化与全屏。"))
        XCTAssertTrue(texts.contains("系统设置 › 隐私与安全性 › 辅助功能"))
        XCTAssertTrue(texts.contains("录屏与系统录音"))
        XCTAssertTrue(texts.contains("读取各屏幕、各桌面上的窗口列表与标题，不录制画面。"))
        XCTAssertTrue(texts.contains("系统设置 › 隐私与安全性 › 录屏与系统录音"))
        XCTAssertTrue(texts.contains("授权后这里会自动更新。"))
        XCTAssertEqual(guide.settingsButtonTitle, "打开系统设置")
    }

    /// Initially both settings buttons are visible, waiting guidance is shown, and Restart Now is hidden.
    func testInitialStateIsWaitingWithoutRestart() {
        XCTAssertEqual(guide.statusTexts, ["授权后这里会自动更新。"])
        XCTAssertEqual(guide.visibleSettingsButtons, [.accessibility, .screenCapture])
        XCTAssertFalse(guide.isRestartButtonVisible)
    }

    /// Each row action opens its own pane.
    func testSettingsButtonsRouteToTheirPanels() {
        guide.pressOpenSettings(.accessibility)
        guide.pressOpenSettings(.screenCapture)
        XCTAssertEqual(openedSettings, [.accessibility, .screenCapture])
    }

    /// A granted row loses its path and button; the other remains unchanged.
    func testOneGrantedHidesThatRowsButton() {
        guide.update(status: status(accessibility: true, screenCapture: false), hasBeenNotReady: true)
        XCTAssertEqual(guide.visibleSettingsButtons, [.screenCapture])
        XCTAssertFalse(guide.visibleTexts.contains("系统设置 › 隐私与安全性 › 辅助功能"))
        XCTAssertTrue(guide.visibleTexts.contains("已授权"))
        guide.pressOpenSettings(.accessibility)
        guide.pressOpenSettings(.screenCapture)
        XCTAssertEqual(openedSettings, [.screenCapture])
        XCTAssertEqual(guide.statusTexts, ["授权后这里会自动更新。"])
        XCTAssertFalse(guide.isRestartButtonVisible)
    }

    /// Both granted shows restart guidance and a working Restart Now action.
    func testReadyShowsRestartPromptAndRelaunch() {
        guide.update(status: status(accessibility: true, screenCapture: true), hasBeenNotReady: true)
        XCTAssertEqual(guide.statusTexts, ["两项授权已齐备", "重启 Winductor 后生效。"])
        XCTAssertEqual(guide.visibleSettingsButtons, [])
        XCTAssertTrue(guide.isRestartButtonVisible)
        XCTAssertEqual(guide.restartButtonTitle, "立即重启")

        guide.pressRestart()
        XCTAssertEqual(relaunchCount, 1)
    }

    /// Ready since launch shows normal-use guidance; Restart Now stays hidden and inert.
    func testAlreadyReadyShowsNoRestart() {
        guide.update(status: status(accessibility: true, screenCapture: true), hasBeenNotReady: false)
        XCTAssertEqual(guide.statusTexts, ["两项授权已齐备", "Winductor 已可正常保存和恢复布局。"])
        XCTAssertFalse(guide.isRestartButtonVisible)
        guide.pressRestart()
        XCTAssertEqual(relaunchCount, 0)
    }

    /// The hidden restart entry point does nothing while waiting.
    func testRestartIgnoredWhileWaiting() {
        guide.pressRestart()
        XCTAssertEqual(relaunchCount, 0)
    }

    /// Revoking a permission before restart returns to waiting and hides Restart Now.
    func testNotReadyAgainHidesRestart() {
        guide.update(status: status(accessibility: true, screenCapture: true), hasBeenNotReady: true)
        guide.update(status: status(accessibility: true, screenCapture: false), hasBeenNotReady: true)
        XCTAssertEqual(guide.statusTexts, ["授权后这里会自动更新。"])
        XCTAssertFalse(guide.isRestartButtonVisible)
        XCTAssertEqual(guide.visibleSettingsButtons, [.screenCapture])
    }

    /// Window shape: SwiftUI host, 580pt width, transparent full-size title bar, floating level, retained after close.
    func testWindowShape() {
        let window = guide.window
        XCTAssertTrue(window.contentView is NSHostingView<PermissionGuideView>)
        XCTAssertEqual(window.frame.width, 580)
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.styleMask.contains(.closable))
        XCTAssertFalse(window.isReleasedWhenClosed)
        XCTAssertEqual(window.level, .floating)
    }

    /// Content extends into the title bar with equal edge spacing; header still clears traffic lights (ticket 09).
    func testHeaderSpaceClearsTrafficLightsWithoutTitlebarInset() throws {
        let window = guide.window
        let host = try XCTUnwrap(window.contentView as? NSHostingView<PermissionGuideView>)
        XCTAssertTrue(host.safeAreaRegions.isEmpty)
        XCTAssertEqual(window.frame.height, host.fittingSize.height)
        let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
        let lightsBottomFromTop = window.frame.height - close.convert(close.bounds, to: nil).minY
        XCTAssertLessThan(lightsBottomFromTop + 6, PermissionGuideMetrics.edgeSpace, "Keep at least 6pt between the header and traffic lights")
    }

    /// Permission and About headers share the transparent subject without a composed white background or outline.
    func testHeaderIconUsesTransparentSubject() throws {
        let icon = try XCTUnwrap(PermissionGuideView.headerIcon)
        XCTAssertTrue(icon === BrandAssets.appIconSubject())
        let rep = try XCTUnwrap(icon.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(rep.colorAt(x: 590, y: 40)?.alphaComponent ?? 1, 0, accuracy: 0.01)
    }

    /// Independent pixel measurement places the alpha centroid at 0.5452, below the geometric center of the 64pt canvas.
    func testHeaderAlignmentUsesVisibleIconCenter() throws {
        let icon = try XCTUnwrap(BrandAssets.appIconSubject())
        let centroid = PermissionHeaderAlignment.alphaCentroidY(icon)
        XCTAssertEqual(centroid, 0.5452, accuracy: 0.001)
        let visibleHeight = 64.0 * 696 / 841
        let expected = (64 - visibleHeight) / 2 + visibleHeight * 0.5452
        XCTAssertEqual(PermissionHeaderAlignment.iconCenter(icon, side: 64), expected, accuracy: 0.01)
        XCTAssertGreaterThan(expected, 34, "Canvas-center alignment at 32pt would make the icon appear too low")
    }

    /// Use Chinese/English glyph bounds instead of full line boxes; an extra caption line moves the visual center by half a line.
    func testHeaderTextCenterFollowsLastBaseline() {
        let title = "授权 Winductor", subtitle = "需要两项系统权限来读取和移动窗口。只在本机使用，不上传任何数据。"
        let single = PermissionHeaderAlignment.textCenter(firstBaseline: 20, lastBaseline: 40,
                                                          title: title, subtitle: subtitle)
        let wrapped = PermissionHeaderAlignment.textCenter(firstBaseline: 20, lastBaseline: 55,
                                                           title: title, subtitle: subtitle)
        XCTAssertEqual(wrapped - single, 7.5, accuracy: 0.01)
        XCTAssertEqual(single, 23.18, accuracy: 0.1)
    }

    /// Verify deep-link URLs against the specified stable pane identifiers.
    func testSystemSettingsURLs() {
        XCTAssertEqual(SystemSettingsOpener.accessibilityPaneURL.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        XCTAssertEqual(SystemSettingsOpener.screenCapturePaneURL.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }
}
