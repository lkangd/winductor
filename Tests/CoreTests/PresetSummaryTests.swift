import XCTest
import Localization
@testable import Core

// Public PresetSummary and TopologyNaming behavior for snapshot summaries, Space shortages and titles
// (display-presets §5.3/§6.2/§3.2).
final class PresetSummaryTests: XCTestCase {
    func testLocalizedTotalsUsePluralMeaningAndIndependentRegion() {
        let one = PresetTotals(displayCount: 1, appCount: 1, windowCount: 1)
        let many = PresetTotals(displayCount: 2, appCount: 0, windowCount: 1234)
        XCTAssertEqual(one.text(localization: Localization(language: .english, region: Locale(identifier: "en_US"))),
                       "1 display · 1 app · 1 window")
        XCTAssertEqual(many.text(localization: Localization(language: .english, region: Locale(identifier: "de_DE"))),
                       "2 displays · 0 apps · 1.234 windows")
        XCTAssertEqual(one.text(localization: Localization(language: .simplifiedChinese)), "1 块屏幕 · 1 个应用 · 1 个窗口")
        XCTAssertEqual(one.text(localization: Localization(language: .traditionalChinese)), "1 部螢幕 · 1 個 App · 1 個視窗")
    }

    private let left = "L-UUID"
    private let right = "R-UUID"

    private func display(_ uuid: String, _ name: String, x: Double) -> TopologyDisplayInfo {
        TopologyDisplayInfo(uuid: uuid, name: name, frame: SnapshotDisplayFrame(x: x, y: 0, w: 1000, h: 800),
                            pixelWidth: 2000, pixelHeight: 1600, rotation: 0)
    }

    private func window(_ bundleID: String, on uuid: String, space: Int = 1,
                        minimized: Bool = false) -> SnapshotWindow {
        SnapshotWindow(bundleID: bundleID, title: "t", siblingIndex: 0, displayUUID: uuid, spaceIndex: space,
                       x: 0, y: 0, w: 0.5, h: 0.5, minimized: minimized)
    }

    private func space(_ uuid: String, _ index: Int, fullscreen: String? = nil) -> SnapshotSpace {
        SnapshotSpace(displayUUID: uuid, index: index, kind: fullscreen == nil ? .user : .fullscreen,
                      fullscreenAppBundleID: fullscreen)
    }

    /// Supply topology in right/left order to verify left-to-right summaries.
    private func snapshot(spaces: [SnapshotSpace], windows: [SnapshotWindow]) -> Snapshot {
        Snapshot(capturedAt: Date(timeIntervalSince1970: 0),
                 topology: [
                     TopologyDisplay(uuid: right, localizedName: "快照里的右屏名",
                                     frame: SnapshotDisplayFrame(x: 0, y: 0, w: 1000, h: 800), orientation: 0),
                     TopologyDisplay(uuid: left, localizedName: "快照里的左屏名",
                                     frame: SnapshotDisplayFrame(x: -1000, y: 0, w: 1000, h: 800), orientation: 0),
                 ],
                 spaces: spaces, windows: windows)
    }

    // MARK: Preset totals

    /// Count snapshot displays and distinct bundle IDs across displays, including fullscreen apps.
    /// Include minimized windows and one window per fullscreen app.
    func testTotalsCountScreensDistinctAppsAndWindows() {
        let snap = snapshot(
            spaces: [space(left, 1), space(left, 2, fullscreen: "com.apple.Keynote"), space(right, 1),
                     space(right, 2, fullscreen: "com.apple.Safari")],
            windows: [
                window("com.apple.Terminal", on: left),
                window("com.apple.Terminal", on: left, minimized: true),
                window("com.apple.Safari", on: right),
                window("com.apple.Terminal", on: right),
            ])

        let totals = PresetSummary.totals(of: snap)

        XCTAssertEqual(totals, PresetTotals(displayCount: 2, appCount: 3, windowCount: 6))
        XCTAssertEqual(totals.text(localization: Localization(language: .simplifiedChinese)), "2 块屏幕 · 3 个应用 · 6 个窗口")
    }

    /// Empty snapshots have zero totals; fullscreen Spaces without app IDs contribute no apps/windows.
    func testTotalsOfEmptySnapshot() {
        let snap = Snapshot(capturedAt: Date(timeIntervalSince1970: 0), topology: [],
                            spaces: [space(left, 1, fullscreen: nil)], windows: [])
        XCTAssertEqual(PresetSummary.totals(of: snap), PresetTotals(displayCount: 0, appCount: 0, windowCount: 0))
        let unnamedFullscreen = Snapshot(capturedAt: Date(timeIntervalSince1970: 0), topology: [],
                                         spaces: [SnapshotSpace(displayUUID: left, index: 1, kind: .fullscreen,
                                                                fullscreenAppBundleID: nil)], windows: [])
        XCTAssertEqual(PresetSummary.totals(of: unnamedFullscreen).text(localization: Localization(language: .simplifiedChinese)), "0 块屏幕 · 0 个应用 · 0 个窗口")
    }

    // MARK: Per-display summaries

    /// One row per display; distinct app IDs, all minimized windows and one window per fullscreen app.
    /// Empty displays have an explicit no-windows description.
    func testDisplaySummaryCountsAppsAndWindowsPerDisplayLeftToRight() {
        let snap = snapshot(
            spaces: [space(left, 1), space(left, 2), space(left, 3, fullscreen: "com.apple.Safari"), space(right, 1)],
            windows: [
                window("com.apple.Terminal", on: left),
                window("com.apple.Terminal", on: left, space: 2),
                window("com.apple.Notes", on: left, minimized: true),
                window("com.apple.Safari", on: left),
            ])
        let summary = PresetSummary.displays(of: snap,
                                             displays: [display(left, "内置", x: -1000), display(right, "DELL", x: 0)])

        XCTAssertEqual(summary.map { $0.text(localization: Localization(language: .simplifiedChinese)) }, [
            "内置：3 个应用 · 5 个窗口",
            "DELL：无窗口",
        ])
    }

    // MARK: Missing Spaces (§5.3)

    /// Compare user desktops only. Restore recreates fullscreen Spaces; surplus current desktops cause no warning.
    func testSpaceShortageComparesUserSpacesPerDisplay() {
        let snap = snapshot(
            spaces: [space(left, 1), space(left, 2), space(left, 3), space(left, 4, fullscreen: "com.apple.Safari"),
                     space(right, 1)],
            windows: [window("com.apple.Terminal", on: left, space: 3)])
        let current = [
            SpaceEntry(spaceID: 10, displayUUID: left, index: 1, kind: SpaceKind.user),
            SpaceEntry(spaceID: 11, displayUUID: left, index: 2, kind: SpaceKind.fullscreen),
            SpaceEntry(spaceID: 20, displayUUID: right, index: 1, kind: SpaceKind.user),
            SpaceEntry(spaceID: 21, displayUUID: right, index: 2, kind: SpaceKind.user),
        ]
        let hints = PresetSummary.spaceShortages(of: snap, displays: [display(left, "内置", x: -1000),
                                                                      display(right, "DELL", x: 0)],
                                                 currentSpaces: current)

        XCTAssertEqual(hints.map { $0.text(localization: Localization(language: .simplifiedChinese)) }, ["屏幕「内置」当前比预设少 2 个桌面，多出的窗口将合并"])
        XCTAssertEqual(hints.first?.missingCount, 2)
    }

    /// A nil/empty live Space list is unavailable evidence, not a reason to guess.
    func testSpaceShortageSilentWhenLiveSpacesUnavailable() {
        let snap = snapshot(spaces: [space(left, 1), space(left, 2), space(right, 1)], windows: [])
        let displays = [display(left, "内置", x: -1000), display(right, "DELL", x: 0)]

        XCTAssertEqual(PresetSummary.spaceShortages(of: snap, displays: displays, currentSpaces: nil), [])
        XCTAssertEqual(PresetSummary.spaceShortages(of: snap, displays: displays, currentSpaces: []), [])
    }

    // MARK: Titles (§3.2): alias first, otherwise combined display names

    func testTopologyTitlePrefersAliasElseGroupsScreenNamesLeftToRight() {
        let displays = [display("c", "DELL U2723QE", x: 2000), display("a", "内置", x: -1000),
                        display("b", "DELL U2723QE", x: 0)]

        XCTAssertEqual(TopologyNaming.title(alias: nil, displays: displays, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))), "内置 + DELL U2723QE ×2")
        XCTAssertEqual(TopologyNaming.title(alias: "家里", displays: displays, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))), "家里")
        XCTAssertEqual(TopologyNaming.title(alias: nil, displays: [], localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))), "当前屏幕组合", "Corrupt metadata has no display information")
    }

    /// Suffix duplicate display names #n from left to right.
    func testSameNamedDisplaysAreNumberedInSummary() {
        let snap = snapshot(spaces: [], windows: [window("com.apple.Terminal", on: right)])
        let summary = PresetSummary.displays(of: snap, displays: [display(left, "DELL", x: -1000),
                                                                  display(right, "DELL", x: 0)])

        XCTAssertEqual(summary.map { $0.text(localization: Localization(language: .simplifiedChinese)) }, ["DELL #1：无窗口", "DELL #2：1 个应用 · 1 个窗口"])
    }
}
