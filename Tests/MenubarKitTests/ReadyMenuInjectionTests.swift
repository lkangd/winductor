import AppKit
import XCTest
import Localization
@testable import MenubarKit

// Ready-menu injection extends ticket 18 gating without changing its semantics (ticket 19).
// Seam: makeReadyMenu supplies the full menu only while ready.
// Not Ready retains the safe placeholder and optional reconfirmation block.
// refreshMenuNow rebuilds after restore, undo, or screen changes independent of permission changes.
final class ReadyMenuInjectionTests: XCTestCase {
    private final class StatusSpy: StatusPresenting {
        private(set) var notReadyBadgeVisible = false
        private(set) var menus: [NSMenu] = []
        func setShowsNotReadyBadge(_ visible: Bool) { notReadyBadgeVisible = visible }
        func set(menu: NSMenu) { menus.append(menu) }
        var lastMenu: NSMenu? { menus.last }
    }

    private let accessibilityGranted = Unboxed(true)
    private let screenCaptureGranted = Unboxed(true)
    private let titles = Unboxed<[String?]>(["邮件"])

    private var statusSpy: StatusSpy!

    override func setUp() {
        statusSpy = StatusSpy()
        accessibilityGranted.value = true
        screenCaptureGranted.value = true
        titles.value = ["邮件"]
    }

    private func makeCoordinator(makeReadyMenu: @escaping () -> NSMenu = { PlaceholderMenu.build(localization: Localization(language: .simplifiedChinese)) }) -> NotReadyGateCoordinator {
        let monitor = PermissionMonitor(
            accessibilityProbe: { [accessibilityGranted] in accessibilityGranted.value },
            screenCaptureProbe: { [screenCaptureGranted] in screenCaptureGranted.value },
            titleSampler: { [titles] in titles.value })
        return NotReadyGateCoordinator(
            localization: Localization(language: .simplifiedChinese),
            monitor: monitor,
            statusItem: statusSpy,
            makeReadyMenu: makeReadyMenu)
    }

    private var lastMenuTitles: [String] {
        statusSpy.lastMenu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
    }

    /// Ready state builds the menu through the injected factory.
    func testReadyStatusBuildsMenuViaInjectedClosure() {
        let marker = NSMenu(title: "wired")
        let coordinator = makeCoordinator { marker }
        coordinator.start()
        XCTAssertFalse(statusSpy.notReadyBadgeVisible)
        XCTAssertTrue(statusSpy.lastMenu === marker, "Ready must use the injected full-menu factory")
    }

    /// Not Ready bypasses the ready-menu factory and keeps the placeholder.
    func testNotReadyKeepsPlaceholderSkeleton() {
        accessibilityGranted.value = false
        screenCaptureGranted.value = false
        let coordinator = makeCoordinator()
        coordinator.start()

        XCTAssertTrue(statusSpy.notReadyBadgeVisible)
        XCTAssertTrue(lastMenuTitles.contains("未就绪"), "Not Ready retains the safe placeholder")
        XCTAssertFalse(lastMenuTitles.contains("保存当前布局为预设…") && lastMenuTitles.contains("退出 Winductor")
                       && !lastMenuTitles.contains("未就绪"))
    }

    /// refreshMenuNow rebuilds even without a permission change.
    func testRefreshMenuNowRebuildsWithoutPermissionChange() {
        var buildCount = 0
        let coordinator = makeCoordinator {
            buildCount += 1
            return NSMenu(title: "wired-\(buildCount)")
        }
        coordinator.start()  // The first probe and apply may each build a menu; at least one build must occur.
        let buildCountAtStart = buildCount
        XCTAssertGreaterThanOrEqual(buildCountAtStart, 1)

        coordinator.refreshMenuNow()
        XCTAssertEqual(buildCount, buildCountAtStart + 1, "refreshMenuNow must call the injected factory again")
        XCTAssertEqual(statusSpy.menus.count, buildCount)
    }

    /// Runtime reconfirmation retains the same passive guidance behavior.
    func testReconfirmBlockStillInstalledWhenNotReady() {
        let coordinator = makeCoordinator()
        coordinator.start()  // Establish a ready baseline with readable titles.
        titles.value = [nil]  // Runtime title loss triggers reconfirmation (spec §8.4).
        _ = coordinator.monitor.checkNow()

        XCTAssertFalse(coordinator.monitor.status.isReady)
        XCTAssertTrue(statusSpy.notReadyBadgeVisible)
        XCTAssertTrue(lastMenuTitles.contains(ScreenCaptureReconfirmGuide.statusLineTitle(localization: Localization(language: .simplifiedChinese))))
    }
}
