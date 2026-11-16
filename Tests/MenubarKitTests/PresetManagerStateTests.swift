import Localization
import Core
import Foundation
import XCTest
@testable import MenubarKit

// Public PresetManagerState.make derives ordered sidebar entries, selected topology metadata and row
// availability from stored records, live topology and availability (ui-refactor §5.2/§5.4). Use real
// temporary storage to prepare input.
final class PresetManagerStateTests: XCTestCase {
    private var directory: URL!
    private var store: PresetStore!
    private var clock: Date!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("winductor-managerstate-\(UUID().uuidString)", isDirectory: true)
        clock = Date(timeIntervalSince1970: 1_794_148_200)  // 2026-11-08 14:30:00 UTC
        store = PresetStore(directory: directory, now: { [unowned self] in clock })
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Sidebar topology list

    /// Current topology leads/highlights; disconnected records sort by latest save.
    func testCurrentTopologyFirstThenOthersByMostRecentSave() throws {
        try save("旧", on: laptopOnly)
        try save("家", on: homeDesk)
        try save("工作", on: officeDesk)
        try save("家 2", on: homeDesk)  // Home has the latest save.

        let state = make(current: officeDesk)

        XCTAssertEqual(state.entries.map(\.key), [officeDesk.identity.key, homeDesk.identity.key,
                                                  laptopOnly.identity.key])
        XCTAssertEqual(state.entries.map(\.isCurrent), [true, false, false])
    }

    /// Prefer aliases, otherwise group left-to-right display names as ×N; retain display/preset counts.
    func testEntryTitlesPreferAliasElseGroupedScreenNames() throws {
        try save("工作", on: officeDesk)
        try save("家", on: homeDesk)
        try store.setAlias("公司", topologyKey: officeDesk.identity.key)

        let state = make(current: laptopOnly)
        let byKey = Dictionary(uniqueKeysWithValues: state.entries.map { ($0.key, $0) })

        XCTAssertEqual(byKey[officeDesk.identity.key]?.title, "公司")
        XCTAssertEqual(byKey[homeDesk.identity.key]?.title, "内置 + DELL U2723QE ×2")
        // Counts drive sidebar icons and About statistics (ui-refactor 03).
        XCTAssertEqual(byKey[homeDesk.identity.key]?.displayCount, 3)
        XCTAssertEqual(byKey[homeDesk.identity.key]?.presetCount, 1)
    }

    /// Unsaved current topology still leads with live displays, zero presets and disabled alias editing.
    func testCurrentTopologyWithoutPresetsIsListedFromLiveScreens() throws {
        try save("家", on: homeDesk)

        let state = make(current: officeDesk)

        let first = try XCTUnwrap(state.entries.first)
        XCTAssertEqual(first.key, officeDesk.identity.key)
        XCTAssertTrue(first.isCurrent)
        XCTAssertEqual(first.title, "内置 + LG HDR 4K")
        XCTAssertEqual(first.displayCount, 2)
        XCTAssertEqual(first.presetCount, 0)
        XCTAssertEqual(state.selected?.key, officeDesk.identity.key)
        XCTAssertEqual(state.selected?.canEditAlias, false)
        XCTAssertEqual(state.selected?.rows, [])
    }

    /// Mirroring has no current topology; all records appear disconnected (§3.3).
    func testMirroringHasNoCurrentTopology() throws {
        try save("家", on: homeDesk)

        let state = make(current: mirrored)

        XCTAssertEqual(state.entries.map(\.key), [homeDesk.identity.key])
        XCTAssertEqual(state.entries.map(\.isCurrent), [false])
    }

    // MARK: Selected topology

    /// Prefer current topology; missing manual selection falls back to current, or first entry when no current exists.
    func testSelectionDefaultsToCurrentAndFallsBack() throws {
        try save("家", on: homeDesk)
        try save("工作", on: officeDesk)

        XCTAssertEqual(make(current: officeDesk).selectedKey, officeDesk.identity.key)
        XCTAssertEqual(make(current: officeDesk, selectedKey: homeDesk.identity.key).selectedKey, homeDesk.identity.key)
        XCTAssertEqual(make(current: officeDesk, selectedKey: "gone").selectedKey, officeDesk.identity.key)
        XCTAssertEqual(make(current: mirrored, selectedKey: "gone").selectedKey, make(current: mirrored).entries.first?.key)
    }

    /// Rows contain names, saved times, Auto and last-restored status; restore/overwrite require current topology.
    func testRowsOfCurrentTopologyAllowRestoreAndOverwrite() throws {
        let work = try save("工作", on: officeDesk)  // First preset becomes Auto; save advances the clock one minute.
        try save("会议", on: officeDesk)
        try store.recordRestored(presetID: work.id, topologyKey: officeDesk.identity.key)

        let rows = try XCTUnwrap(make(current: officeDesk).selected?.rows)

        XCTAssertEqual(rows.map(\.name), ["工作", "会议"])
        XCTAssertEqual(rows.map { String($0.summaryText.prefix(19)) }, ["2026年11月8日 14:30 保存", "2026年11月8日 14:31 保存"])
        XCTAssertEqual(rows.map(\.isAuto), [true, false])
        XCTAssertEqual(rows.map(\.isLastRestored), [true, false])
        XCTAssertEqual(rows.map(\.canRestore), [true, true])
        XCTAssertEqual(rows.map(\.canOverwrite), [true, true])
        XCTAssertEqual(rows.first?.menuItems, menu(overwriteEnabled: true))
    }

    /// Disconnected rows permit viewing, rename, delete and Auto; restore/overwrite and the overwrite
    /// menu item are disabled.
    func testRowsOfOtherTopologyDisableRestoreAndOverwrite() throws {
        try save("家", on: homeDesk)

        let selected = try XCTUnwrap(make(current: officeDesk, selectedKey: homeDesk.identity.key).selected)

        XCTAssertFalse(selected.isCurrent)
        XCTAssertTrue(selected.canEditAlias)
        XCTAssertEqual(selected.rows.map(\.canRestore), [false])
        XCTAssertEqual(selected.rows.map(\.canOverwrite), [false])
        XCTAssertEqual(selected.rows.first?.menuItems, menu(overwriteEnabled: false))
    }

    /// Restore-in-progress and not-ready states also disable restore/overwrite for the current topology.
    func testRowsOfCurrentTopologyDisabledWhileUnavailable() throws {
        try save("工作", on: officeDesk)

        for availability in [LayoutCaptureAvailability.restoring, .notReady] {
            let rows = try XCTUnwrap(make(current: officeDesk, availability: availability).selected?.rows)
            XCTAssertEqual(rows.map(\.canRestore), [false], "\(availability)")
            XCTAssertEqual(rows.map(\.canOverwrite), [false], "\(availability)")
            XCTAssertEqual(rows.first?.menuItems, menu(overwriteEnabled: false), "\(availability)")
        }
    }

    // MARK: Topology page (ui-refactor §5.4)

    /// Subtitles explain connection state, display count and disconnected restrictions.
    func testSubtitleDistinguishesCurrentFromOtherTopology() throws {
        try save("家", on: homeDesk)

        XCTAssertEqual(make(current: officeDesk).selected?.subtitle, "当前连接的屏幕排列 · 2 块屏幕")
        XCTAssertEqual(make(current: officeDesk, selectedKey: homeDesk.identity.key).selected?.subtitle,
                       "未连接 · 3 块屏幕 · 可以查看、改名、删除，不能恢复或覆盖")
    }

    /// Deleting the final preset removes the old topology and falls back to current, whose empty state guides saving.
    func testDeletingLastPresetFallsBackToCurrentEmptyTopology() throws {
        let home = try save("家", on: homeDesk)
        try store.deletePreset(id: home.id, topologyKey: homeDesk.identity.key)

        XCTAssertEqual(make(current: officeDesk).selected?.emptyPresetsText,
                       "还没有预设。点「保存当前布局…」把现在的窗口布局存为预设。")
        let fallback = make(current: officeDesk, selectedKey: homeDesk.identity.key)
        XCTAssertEqual(fallback.selectedKey, officeDesk.identity.key)
        XCTAssertFalse(fallback.entries.contains { $0.key == homeDesk.identity.key })
        try save("工作", on: officeDesk)
        XCTAssertNil(make(current: officeDesk).selected?.emptyPresetsText)
    }

    /// Rename tooltips distinguish editable records from unsaved current arrangements.
    func testEditAliasHelpFollowsAvailability() throws {
        try save("家", on: homeDesk)

        XCTAssertEqual(make(current: officeDesk).selected?.editAliasHelp, "保存过预设后才能改名称")
        XCTAssertEqual(make(current: officeDesk, selectedKey: homeDesk.identity.key).selected?.editAliasHelp, "改名称")
    }

    /// Diagram tooltips track filtering; detail action tracks collapsed state; verify section note and
    /// no-topology placeholder wording.
    func testTopologyPageCopy() throws {
        let preset = try save("工作", on: officeDesk)

        let plain = make(current: officeDesk)
        XCTAssertEqual(plain.displayTileHelp(uuid: "LG-1"), "只看这块屏幕的详情")
        XCTAssertEqual(make(current: officeDesk, selectedDisplayUUID: "LG-1").displayTileHelp(uuid: "LG-1"),
                       "再次点击显示全部屏幕")
        XCTAssertTrue(plain.isDetailExpanded(presetID: preset.id), "Details expand by default")
        XCTAssertEqual(plain.detailToggleTitle(presetID: preset.id), "收起详情")
        let collapsed = PresetManagerState.make(topologies: store.topologies(), current: officeDesk,
                                                availability: .available, selectedKey: nil,
                                                collapsedPresetIDs: [preset.id], localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
        XCTAssertFalse(collapsed.isDetailExpanded(presetID: preset.id))
        XCTAssertEqual(collapsed.detailToggleTitle(presetID: preset.id), "显示详情")
        XCTAssertEqual(SelectedTopologyState.autoRestoreNote(localization: Localization(language: .simplifiedChinese)),
                       "勾选「自动恢复」的预设会在屏幕排列切换到这里时直接恢复，不再询问；每个屏幕排列至多一个。")
        XCTAssertEqual(PresetManagerState.noTopologyText(localization: Localization(language: .simplifiedChinese)), "还没有保存过任何预设")
    }

    /// Save Current Layout appears only for current topology, including unsaved, and disables during restore/not-ready.
    func testSavePresetButtonOnlyOnCurrentTopology() throws {
        try save("家", on: homeDesk)

        let current = try XCTUnwrap(make(current: officeDesk).selected)
        XCTAssertEqual([current.showsSavePreset, current.canSavePreset], [true, true])
        let busy = try XCTUnwrap(make(current: officeDesk, availability: .restoring).selected)
        XCTAssertEqual([busy.showsSavePreset, busy.canSavePreset], [true, false])
        let other = try XCTUnwrap(make(current: officeDesk, selectedKey: homeDesk.identity.key).selected)
        XCTAssertEqual([other.showsSavePreset, other.canSavePreset], [false, false])
    }

    /// Summary combines regional save time with display/app/window totals from PresetSummary.
    func testRowSummaryCombinesSavedAtAndTotals() throws {
        let snap = Snapshot(
            capturedAt: clock,
            topology: [TopologyDisplay(uuid: "BUILTIN", localizedName: "内置",
                                       frame: SnapshotDisplayFrame(x: 0, y: 0, w: 1512, h: 982), orientation: 0),
                       TopologyDisplay(uuid: "LG-1", localizedName: "LG HDR 4K",
                                       frame: SnapshotDisplayFrame(x: 1512, y: 0, w: 2560, h: 1440), orientation: 0)],
            spaces: [SnapshotSpace(displayUUID: "BUILTIN", index: 1, kind: .user, fullscreenAppBundleID: nil),
                     SnapshotSpace(displayUUID: "LG-1", index: 2, kind: .fullscreen, fullscreenAppBundleID: "com.apple.Keynote")],
            windows: [window("com.apple.Terminal", on: "BUILTIN"), window("com.apple.Terminal", on: "BUILTIN"),
                      window("com.apple.Safari", on: "BUILTIN")])
        try store.addPreset(name: "工作", snapshot: snap, topology: officeDesk)

        XCTAssertEqual(make(current: officeDesk).selected?.rows.map(\.summaryText),
                       ["2026年11月8日 14:30 保存 · 2 块屏幕 · 3 个应用 · 4 个窗口"])
    }

    /// Show Space shortages directly on preset blocks only for current topology with live Space evidence.
    func testRowSpaceShortagesOnlyOnCurrentTopology() throws {
        let snap = Snapshot(
            capturedAt: clock,
            topology: [TopologyDisplay(uuid: "LG-1", localizedName: "LG HDR 4K",
                                       frame: SnapshotDisplayFrame(x: 1512, y: 0, w: 2560, h: 1440), orientation: 0)],
            spaces: [SnapshotSpace(displayUUID: "LG-1", index: 1, kind: .user, fullscreenAppBundleID: nil),
                     SnapshotSpace(displayUUID: "LG-1", index: 2, kind: .user, fullscreenAppBundleID: nil)],
            windows: [])
        try store.addPreset(name: "工作", snapshot: snap, topology: officeDesk)
        let live = [SpaceEntry(spaceID: 1, displayUUID: "LG-1", index: 1, kind: SpaceKind.user)]

        XCTAssertEqual(make(current: officeDesk, currentSpaces: live).selected?.rows.map(\.spaceShortageTexts),
                       [["屏幕「LG HDR 4K」当前比预设少 1 个桌面，多出的窗口将合并"]])
        XCTAssertEqual(make(current: officeDesk).selected?.rows.map(\.spaceShortageTexts), [[]])
        XCTAssertEqual(make(current: laptopOnly, selectedKey: officeDesk.identity.key, currentSpaces: live)
            .selected?.rows.map(\.spaceShortageTexts), [[]])
    }

    /// Current diagrams use live display metadata; disconnected diagrams use saved metadata.
    func testArrangementUsesLiveScreensForCurrentAndStoredDataForOthers() throws {
        try save("工作", on: officeDesk)
        let nudged = topology([("BUILTIN", "内置", 0, 200, 1512, 982), ("LG-1", "LG HDR 4K", 1512, -100, 2560, 1440)])

        XCTAssertEqual(make(current: nudged).selected?.displays.map(\.frame.y), [200, -100])
        XCTAssertEqual(make(current: laptopOnly, selectedKey: officeDesk.identity.key).selected?.displays.map(\.frame.y),
                       [0, 0])
    }

    /// Clear a selected display that does not belong to the selected topology.
    func testSelectedDisplayClearedWhenNotInSelectedTopology() throws {
        try save("工作", on: officeDesk)

        XCTAssertEqual(make(current: officeDesk, selectedDisplayUUID: "LG-1").selectedDisplayUUID, "LG-1")
        XCTAssertNil(make(current: officeDesk, selectedDisplayUUID: "DELL-2").selectedDisplayUUID)
    }

    // MARK: Helpers

    @discardableResult
    private func save(_ name: String, on topology: ObservedTopology) throws -> Preset {
        defer { clock = clock.addingTimeInterval(60) }
        return try store.addPreset(name: name, snapshot: Snapshot(capturedAt: clock, topology: [], spaces: [], windows: []),
                                   topology: topology)
    }

    private func make(current: ObservedTopology,
                      availability: LayoutCaptureAvailability = .available,
                      selectedKey: String? = nil,
                      selectedDisplayUUID: String? = nil,
                      currentSpaces: [SpaceEntry]? = nil) -> PresetManagerState {
        PresetManagerState.make(topologies: store.topologies(), current: current, availability: availability,
                                selectedKey: selectedKey, selectedDisplayUUID: selectedDisplayUUID,
                                currentSpaces: currentSpaces,
                                timeZone: TimeZone(secondsFromGMT: 0)!, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
    }

    /// More menu order: availability-gated overwrite, rename, separator, delete.
    private func menu(overwriteEnabled: Bool) -> [PresetRowMenuItem] {
        [.action(.overwrite, title: "用当前布局覆盖…", isEnabled: overwriteEnabled),
         .action(.rename, title: "改名…", isEnabled: true),
         .separator,
         .action(.delete, title: "删除…", isEnabled: true)]
    }

    private func window(_ bundleID: String, on uuid: String) -> SnapshotWindow {
        SnapshotWindow(bundleID: bundleID, title: "t", siblingIndex: 0, displayUUID: uuid, spaceIndex: 1,
                       x: 0, y: 0, w: 0.5, h: 0.5, minimized: false)
    }

    private func topology(_ screens: [(String, String, Double, Double, Double, Double)],
                          mirrored: Bool = false) -> ObservedTopology {
        ObservedTopology(screens: screens.map { uuid, name, x, y, w, h in
            TopologyScreen(uuid: uuid, name: name, frame: CGRect(x: x, y: y, width: w, height: h),
                           pixelWidth: Int(w) * 2, pixelHeight: Int(h) * 2, rotation: 0, isMirrored: mirrored)
        })
    }

    private var laptopOnly: ObservedTopology { topology([("BUILTIN", "内置", 0, 0, 1512, 982)]) }

    private var officeDesk: ObservedTopology {
        topology([("BUILTIN", "内置", 0, 0, 1512, 982), ("LG-1", "LG HDR 4K", 1512, 0, 2560, 1440)])
    }

    private var homeDesk: ObservedTopology {
        topology([("BUILTIN", "内置", 0, 0, 1512, 982), ("DELL-1", "DELL U2723QE", 1512, 0, 2560, 1440),
                  ("DELL-2", "DELL U2723QE", 4072, 0, 2560, 1440)])
    }

    private var mirrored: ObservedTopology {
        topology([("BUILTIN", "内置", 0, 0, 1512, 982), ("LG-1", "LG HDR 4K", 0, 0, 1512, 982)], mirrored: true)
    }
}
