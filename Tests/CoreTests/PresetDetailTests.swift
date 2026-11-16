import XCTest
import Localization
@testable import Core

// PresetDetail.make behavior: snapshot/display metadata, filtering and app-name lookup produce the
// three-level detail tree (display-presets §6.4).
final class PresetDetailTests: XCTestCase {
    func testDetailKeepsExternalNamesAcrossLanguages() {
        let snap = snapshot(spaces: [space(left, 1)], windows: [window("app", on: left, minimized: true)])
        for (language, title, text) in [(Language.english, "Desktop 1", "外部 App (1 window, 1 minimized)"),
                                        (.simplifiedChinese, "桌面 1", "外部 App（1 个窗口，其中 1 个最小化）"),
                                        (.traditionalChinese, "桌面 1", "外部 App（1 個視窗，其中 1 個已最小化）")] {
            let detail = PresetDetail.make(snapshot: snap, displays: displays, displayFilter: left,
                                          appName: { _ in "外部 App" }, localization: Localization(language: language))
            XCTAssertEqual(detail.displays.first?.name, "内置")
            XCTAssertEqual(detail.displays.first?.spaces.first?.title, title)
            XCTAssertEqual(detail.displays.first?.spaces.first?.apps.first?.text, text)
        }
    }

    private let left = "L-UUID"
    private let right = "R-UUID"

    private var displays: [TopologyDisplayInfo] {
        [display(left, "内置", x: -1000), display(right, "DELL", x: 0)]
    }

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

    /// Supply topology in right/left order to verify left-to-right output.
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

    private let names: (String) -> String? = { bundleID in
        ["com.apple.Terminal": "终端", "com.apple.Safari": "Safari", "com.apple.Notes": "备忘录"][bundleID]
    }

    private func detail(_ snap: Snapshot, filter: String? = nil) -> PresetDetail {
        PresetDetail.make(snapshot: snap, displays: displays, displayFilter: filter, appName: names, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
    }

    /// Flatten the tree into display/Space/app lines for whole-outline assertions.
    private func outline(_ detail: PresetDetail) -> [String] {
        detail.displays.flatMap { display in
            [display.name] + display.spaces.flatMap { space in
                ["  " + space.title] + space.apps.map { "    " + $0.text }
            }
        }
    }

    // MARK: Detail tree

    /// Multiple displays and Spaces: order displays left to right and Spaces by index; aggregate app
    /// windows within each Space.
    func testTreeGroupsWindowsByDisplayThenSpaceThenApp() {
        let snap = snapshot(
            spaces: [space(right, 1), space(left, 2), space(left, 1)],
            windows: [
                window("com.apple.Terminal", on: left),
                window("com.apple.Terminal", on: left),
                window("com.apple.Notes", on: left, space: 2),
                window("com.apple.Safari", on: right),
            ])

        XCTAssertEqual(outline(detail(snap)), [
            "内置",
            "  桌面 1",
            "    终端（2 个窗口）",
            "  桌面 2",
            "    备忘录（1 个窗口）",
            "DELL",
            "  桌面 1",
            "    Safari（1 个窗口）",
        ])
    }

    /// Include minimized windows in totals and explain them separately. Counts for the same app on
    /// different Spaces remain separate.
    func testMinimizedCountAndSameAppAcrossSpacesCountedPerSpace() {
        let snap = snapshot(
            spaces: [space(left, 1), space(left, 2)],
            windows: [
                window("com.apple.Terminal", on: left),
                window("com.apple.Terminal", on: left, minimized: true),
                window("com.apple.Terminal", on: left, minimized: true),
                window("com.apple.Terminal", on: left, space: 2),
            ])

        XCTAssertEqual(outline(detail(snap)), [
            "内置",
            "  桌面 1",
            "    终端（3 个窗口，其中 2 个最小化）",
            "  桌面 2",
            "    终端（1 个窗口）",
            "DELL",
        ])
    }

    /// Fullscreen headings do not consume desktop ordinals. A fullscreen app contributes one
    /// row/window; unresolved names preserve bundle IDs, and missing IDs leave only a heading.
    func testFullscreenSpaceListsItsAppAsRowAndSkipsDesktopNumbering() {
        let snap = snapshot(
            spaces: [space(left, 1), space(left, 2, fullscreen: "com.apple.Safari"), space(left, 3),
                     space(right, 1, fullscreen: "com.example.Unknown"),
                     SnapshotSpace(displayUUID: right, index: 2, kind: .fullscreen, fullscreenAppBundleID: nil)],
            windows: [window("com.apple.Notes", on: left, space: 3)])

        XCTAssertEqual(outline(detail(snap)), [
            "内置",
            "  桌面 1",
            "  全屏应用",
            "    Safari（1 个窗口）",
            "  桌面 2",
            "    备忘录（1 个窗口）",
            "DELL",
            "  全屏应用",
            "    com.example.Unknown（1 个窗口）",
            "  全屏应用",
        ])
        XCTAssertEqual(detail(snap).displays.first?.spaces.map(\.isFullscreen), [false, true, false])
    }

    /// Compact row counts omit ×1 and zero minimized windows. Empty user desktops show a placeholder;
    /// fullscreen Spaces do not.
    func testCardShortTexts() {
        let snap = snapshot(
            spaces: [space(left, 1), space(left, 2), space(right, 1, fullscreen: "com.example.Unknown"),
                     SnapshotSpace(displayUUID: right, index: 2, kind: .fullscreen, fullscreenAppBundleID: nil)],
            windows: [
                window("com.apple.Terminal", on: left),
                window("com.apple.Terminal", on: left, minimized: true),
                window("com.apple.Notes", on: left),
            ])
        let made = detail(snap)
        let desktop1 = made.displays[0].spaces[0]
        XCTAssertEqual(desktop1.apps.map(\.windowCountText), ["×2", nil])
        XCTAssertEqual(desktop1.apps.map(\.minimizedText), ["1 个最小化", nil])
        XCTAssertNil(desktop1.emptyText)
        XCTAssertEqual(made.displays[0].spaces[1].emptyText, "空桌面")
        XCTAssertEqual(made.displays[1].spaces.map(\.emptyText), [nil, nil], "Fullscreen Spaces omit the empty-desktop placeholder")
    }

    /// Built-in metadata selects the laptop icon; missing legacy values default to external.
    func testDisplayCarriesBuiltinFlagFromDisplayData() {
        var flagged = displays
        flagged[0].isBuiltin = true
        let snap = snapshot(spaces: [space(left, 1), space(right, 1)], windows: [])

        let made = PresetDetail.make(snapshot: snap, displays: flagged, displayFilter: nil, appName: names, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))

        XCTAssertEqual(made.displays.map(\.isBuiltin), [true, false])
        XCTAssertEqual(detail(snap).displays.map(\.isBuiltin), [false, false])
    }

    // MARK: Display filtering

    /// Selecting a display includes only that display.
    func testDisplayFilterKeepsOnlySelectedDisplay() {
        let snap = snapshot(
            spaces: [space(left, 1), space(left, 2), space(right, 1), space(right, 2)],
            windows: [window("com.apple.Terminal", on: left), window("com.apple.Safari", on: right)])

        let filtered = detail(snap, filter: right)

        XCTAssertEqual(outline(filtered), ["DELL", "  桌面 1", "    Safari（1 个窗口）", "  桌面 2"])
    }
}
