import AppKit
import XCTest
import Localization
@testable import MenubarKit

// Not Ready coordinator tests (ticket 18, spec §4.6/§8.3/§8.4).
// Seams: outputs to StatusPresenting and GuideWindowPresenting.
// Not Ready displays the status-item badge (ui-refactor §4.2).
// A Not Ready launch opens the guide once; a ready launch, including after restart, does not.
// Runtime reconfirmation adds passive menu guidance without opening a window (spec §8.4).
final class NotReadyGateCoordinatorTests: XCTestCase {
    // MARK: Fakes

    private final class StatusSpy: StatusPresenting {
        private(set) var notReadyBadgeVisible = false
        private(set) var menus: [NSMenu] = []
        func setShowsNotReadyBadge(_ visible: Bool) { notReadyBadgeVisible = visible }
        func set(menu: NSMenu) { menus.append(menu) }
        var lastMenu: NSMenu? { menus.last }
    }

    private final class GuideSpy: GuideWindowPresenting {
        private(set) var showCount = 0
        private(set) var updates: [PermissionMonitor.Status] = []
        /// Record each readiness-history input, which controls restart guidance.
        private(set) var hasBeenNotReadyFlags: [Bool] = []
        func show() { showCount += 1 }
        func update(status: PermissionMonitor.Status, hasBeenNotReady: Bool) {
            updates.append(status)
            hasBeenNotReadyFlags.append(hasBeenNotReady)
        }
    }

    // MARK: State

    private let accessibilityGranted = Unboxed(false)
    private let screenCaptureGranted = Unboxed(false)
    private let titles = Unboxed([String?]() )
    private var statusSpy: StatusSpy!
    private var guideSpy: GuideSpy!
    private var coordinator: NotReadyGateCoordinator!

    override func setUp() {
        statusSpy = StatusSpy()
        guideSpy = GuideSpy()
        let monitor = PermissionMonitor(
            accessibilityProbe: { [accessibilityGranted] in accessibilityGranted.value },
            screenCaptureProbe: { [screenCaptureGranted] in screenCaptureGranted.value },
            titleSampler: { [titles] in titles.value }
        )
        coordinator = NotReadyGateCoordinator(localization: Localization(language: .simplifiedChinese), monitor: monitor,
                                              statusItem: statusSpy,
                                              makeGuideWindow: { [guideSpy] in guideSpy })
    }

    private func checkNow() { _ = coordinator.monitor.checkNow() }

    private var lastMenuTitles: [String] {
        statusSpy.lastMenu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
    }

    func testSettingsSurvivesNotReadyRefreshAndRuntimePermissionTransitions() throws {
        accessibilityGranted.value = true
        screenCaptureGranted.value = true
        titles.value = ["邮件"]
        var opened = 0
        var readyBuilds = 0
        var restored: [String] = []
        coordinator = NotReadyGateCoordinator(localization: Localization(language: .simplifiedChinese), monitor: coordinator.monitor, statusItem: statusSpy,
            makeGuideWindow: { [guideSpy] in guideSpy! },
            makeReadyMenu: {
                readyBuilds += 1
                let menu = WiredMenuBuilder.build(WiredMenuContent(
                    statusLineTitle: "就绪", canSavePreset: true,
                    restorePresets: [.init(id: "work", name: "工作", isAuto: true)], canUndo: false,
                    capabilityTitle: "能力", onSavePreset: {},
                    onRestorePreset: { restored.append($0) }, onUndo: {}, onManagePresets: nil,
                    onOpenSettings: { opened += 1 }), localization: Localization(language: .simplifiedChinese))
                menu.addItem(withTitle: "ready-menu", action: nil, keyEquivalent: "")
                return menu
            }, onOpenSettings: { opened += 1 })
        coordinator.start()
        XCTAssertTrue(lastMenuTitles.contains("ready-menu"))
        titles.value = [nil]
        checkNow()
        coordinator.refreshMenuNow()
        XCTAssertFalse(lastMenuTitles.contains("ready-menu"))
        XCTAssertTrue(lastMenuTitles.contains("屏幕录制权限需重新确认"))
        let readyBefore = readyBuilds
        let menu = try XCTUnwrap(statusSpy.lastMenu)
        let settings = try XCTUnwrap(menu.item(withTitle: "设置"))
        XCTAssertTrue(settings.isEnabled)
        _ = settings.target?.perform(try XCTUnwrap(settings.action), with: settings)
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(readyBuilds, readyBefore, "Settings must not build a ready menu or bypass the gate")
        XCTAssertEqual(menu.item(withTitle: "恢复预设")?.isEnabled, false)
        XCTAssertTrue(menu.item(withTitle: "保存预设")!.submenu!.items.allSatisfy { !$0.isEnabled })
        titles.value = ["邮件"]
        checkNow()
        XCTAssertTrue(lastMenuTitles.contains("ready-menu"))
        XCTAssertFalse(lastMenuTitles.contains("屏幕录制权限需重新确认"))
        XCTAssertFalse(statusSpy.notReadyBadgeVisible)
        let restoredMenu = try XCTUnwrap(statusSpy.lastMenu?.item(withTitle: "恢复预设")?.submenu)
        let work = try XCTUnwrap(restoredMenu.item(withTitle: "工作（自动）"))
        _ = work.target?.perform(try XCTUnwrap(work.action), with: work)
        XCTAssertEqual(restored, ["work"], "Permission recovery reconnects restore menu callbacks")
    }

    // MARK: Initial decision: Not Ready opens the guide; ready starts normally (spec §8.3).

    /// Not Ready launch displays the badge, opens the guide once, and continues updating it.
    func testStartNotReadyShowsGuideAndNotReadyBadge() throws {
        var settingsOpened = 0
        coordinator = NotReadyGateCoordinator(localization: Localization(language: .simplifiedChinese), monitor: coordinator.monitor, statusItem: statusSpy,
            makeGuideWindow: { [guideSpy] in guideSpy! }, onOpenSettings: { settingsOpened += 1 })
        accessibilityGranted.value = false
        screenCaptureGranted.value = false
        titles.value = []
        coordinator.start()

        XCTAssertTrue(statusSpy.notReadyBadgeVisible)
        XCTAssertEqual(guideSpy.showCount, 1, "Not Ready launch must show the guide once")
        XCTAssertEqual(guideSpy.updates.last?.isReady, false)
        let settings = try XCTUnwrap(statusSpy.lastMenu?.item(withTitle: "设置"))
        XCTAssertTrue(settings.isEnabled)
        _ = settings.target?.perform(try XCTUnwrap(settings.action), with: settings)
        XCTAssertEqual(settingsOpened, 1)
        XCTAssertEqual(statusSpy.lastMenu?.item(withTitle: "恢复预设")?.isEnabled, false)
    }

    /// Ready launch shows neither guide nor badge, as expected after permissions take effect on restart.
    func testStartReadyRunsQuietly() {
        accessibilityGranted.value = true
        screenCaptureGranted.value = true
        titles.value = ["邮件"]
        coordinator.start()

        XCTAssertFalse(statusSpy.notReadyBadgeVisible)
        XCTAssertEqual(guideSpy.showCount, 0, "Ready launch must not show the guide again")
    }

    /// General can open the guide even when ready, using current state and reusing the same window.
    func testShowPermissionGuideOnDemand() {
        accessibilityGranted.value = true
        screenCaptureGranted.value = true
        titles.value = ["邮件"]
        coordinator.start()
        var made = 0
        let factoryCoordinator = NotReadyGateCoordinator(localization: Localization(language: .simplifiedChinese), monitor: coordinator.monitor, statusItem: statusSpy,
                                                         makeGuideWindow: { [guideSpy] in made += 1; return guideSpy! })

        factoryCoordinator.showPermissionGuide()
        factoryCoordinator.showPermissionGuide()

        XCTAssertEqual(made, 1, "Single instance")
        XCTAssertEqual(guideSpy.showCount, 2)
        XCTAssertEqual(guideSpy.updates.last?.isReady, true)
    }

    /// A ready launch with no permission loss needs no restart when opening the guide on demand.
    func testShowPermissionGuideWhenLaunchedReadyNeedsNoRestart() {
        accessibilityGranted.value = true
        screenCaptureGranted.value = true
        titles.value = ["邮件"]
        coordinator.start()

        coordinator.showPermissionGuide()

        XCTAssertEqual(guideSpy.updates.last?.isReady, true)
        XCTAssertEqual(guideSpy.hasBeenNotReadyFlags.last, false)
    }

    /// Runtime degradation followed by recovery still requires restart when the guide is opened (spec §8.4).
    func testShowPermissionGuideAfterRuntimeLapseRequiresRestart() {
        accessibilityGranted.value = true
        screenCaptureGranted.value = true
        titles.value = ["邮件"]
        coordinator.start()
        titles.value = [nil]
        checkNow()
        titles.value = ["邮件"]
        checkNow()

        coordinator.showPermissionGuide()

        XCTAssertEqual(guideSpy.updates.last?.isReady, true)
        XCTAssertEqual(guideSpy.hasBeenNotReadyFlags.last, true)
    }

    /// Readiness updates the existing guide to its restart state without closing it.
    func testGuideWindowFollowsReadiness() {
        coordinator.start()
        accessibilityGranted.value = true
        screenCaptureGranted.value = true
        titles.value = ["邮件"]
        checkNow()

        XCTAssertEqual(guideSpy.showCount, 1, "Do not present the guide again")
        XCTAssertEqual(guideSpy.updates.last?.isReady, true)
        XCTAssertEqual(guideSpy.hasBeenNotReadyFlags.last, true, "A Not Ready launch that becomes ready requires restart")
        XCTAssertFalse(statusSpy.notReadyBadgeVisible)
    }

    // MARK: Runtime reconfirmation: passive menu guidance, no popup (spec §8.4).

    /// Readable titles becoming empty show the Not Ready badge and top menu guidance without a window.
    func testRuntimeLapseInstallsMenuBlockWithoutPopup() {
        accessibilityGranted.value = true
        screenCaptureGranted.value = true
        titles.value = ["邮件"]
        coordinator.start()

        titles.value = [nil]
        checkNow()

        XCTAssertTrue(statusSpy.notReadyBadgeVisible)
        XCTAssertEqual(guideSpy.showCount, 0, "Reconfirmation uses passive menu guidance, without a popup (§8.4)")
        XCTAssertEqual(lastMenuTitles.prefix(2), [
            "屏幕录制权限需重新确认",
            "macOS 会定期要求重新确认屏幕录制权限。请在系统设置中重新打开开关，然后重启应用。",
        ])
        // The status line is actionable; the explanation is disabled.
        XCTAssertEqual(statusSpy.lastMenu?.items.first?.isEnabled, true)
        XCTAssertEqual(statusSpy.lastMenu?.items[1].isEnabled, false)
    }

    /// Recovered titles restore the placeholder menu and remove the Not Ready badge.
    func testLapseRecoveryRestoresPlaceholderMenu() {
        accessibilityGranted.value = true
        screenCaptureGranted.value = true
        titles.value = ["邮件"]
        coordinator.start()
        titles.value = [nil]
        checkNow()

        titles.value = ["邮件"]
        checkNow()

        XCTAssertFalse(statusSpy.notReadyBadgeVisible)
        XCTAssertEqual(lastMenuTitles.first, "未就绪")
        XCTAssertFalse(lastMenuTitles.contains("屏幕录制权限需重新确认"))
    }
}
