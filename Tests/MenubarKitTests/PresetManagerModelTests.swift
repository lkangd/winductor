import Localization
import Core
import Foundation
import SnapshotEngine
import XCTest
@testable import MenubarKit

// Public PresetManagerModel actions/state (ui-refactor §5.4; display-presets §4.1/§4.2). Use real temporary
// storage, scripted dialogs, injected topology and restore actions.
final class PresetManagerModelTests: XCTestCase {
    private final class ScriptedDialogs: PresetManagerDialogs, PresetOverwriteConfirming {
        var renameAnswers: [String?] = []
        var aliasAnswers: [String?] = []
        var deleteAnswers: [Bool] = []
        var overwriteAnswers: [Bool] = []
        private(set) var renamePrompts: [(current: String, message: String?)] = []
        private(set) var aliasPrompts: [(current: String?, placeholder: String)] = []
        private(set) var deletePrompts: [String] = []
        private(set) var errors: [String] = []

        func promptRename(currentName: String, message: String?) -> String? {
            renamePrompts.append((currentName, message))
            return renameAnswers.isEmpty ? nil : renameAnswers.removeFirst()
        }

        func promptAlias(currentAlias: String?, placeholder: String) -> String? {
            aliasPrompts.append((currentAlias, placeholder))
            return aliasAnswers.isEmpty ? nil : aliasAnswers.removeFirst()
        }

        func confirmDelete(presetName: String) -> Bool {
            deletePrompts.append(presetName)
            return deleteAnswers.isEmpty ? false : deleteAnswers.removeFirst()
        }

        func confirmDeleteTopology(name: String, presetCount: Int) -> Bool {
            deletePrompts.append("topology:\(name):\(presetCount)")
            return deleteAnswers.isEmpty ? false : deleteAnswers.removeFirst()
        }

        func showError(_ message: String) { errors.append(message) }

        func confirmOverwrite(presetName: String) -> Bool {
            overwriteAnswers.isEmpty ? false : overwriteAnswers.removeFirst()
        }
    }

    private var directory: URL!
    private var store: PresetStore!
    private var clock: Date!
    private var dialogs: ScriptedDialogs!
    private var current: ObservedTopology!
    private var availability: LayoutCaptureAvailability = .available
    private var restored: [(id: String, key: String)] = []
    private var liveSpaces: [SpaceEntry]?

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("winductor-managermodel-\(UUID().uuidString)", isDirectory: true)
        clock = Date(timeIntervalSince1970: 1_794_148_200)
        store = PresetStore(directory: directory, now: { [unowned self] in clock })
        dialogs = ScriptedDialogs()
        current = office
        availability = .available
        restored = []
        liveSpaces = nil
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Rename: unique names within each topology (§4.1)

    func testRenameStoresNewName() throws {
        let work = try save("工作", on: office)
        let model = makeModel()

        model.rename(presetID: work.id)

        XCTAssertEqual(dialogs.renamePrompts.map(\.current), ["工作"])
        XCTAssertEqual(rowNames(model), ["工作"], "Cancellation preserves data")

        dialogs.renameAnswers = ["办公室"]
        model.rename(presetID: work.id)
        XCTAssertEqual(rowNames(model), ["办公室"])
        XCTAssertEqual(store.topology(key: office.identity.key)?.presets.map(\.name), ["办公室"])
    }

    func testRenameToDuplicateRepromptsWithMessage() throws {
        let work = try save("工作", on: office)
        try save("家", on: office)
        dialogs.renameAnswers = ["家", "工作 B"]
        let model = makeModel()

        model.rename(presetID: work.id)

        XCTAssertEqual(dialogs.renamePrompts.map(\.message), [nil, "已有名为「家」的预设，请换一个名称"])
        XCTAssertEqual(dialogs.renamePrompts.map(\.current), ["工作", "家"], "Retry prefills the entered name")
        XCTAssertEqual(rowNames(model), ["工作 B", "家"])
    }

    // MARK: Confirmed deletion; never transfer Auto (§4.2)

    func testDeleteRequiresConfirmationAndDoesNotTransferAuto() throws {
        let work = try save("工作", on: office)  // First preset becomes Auto.
        try save("家", on: office)
        let model = makeModel()

        model.delete(presetID: work.id)
        XCTAssertEqual(dialogs.deletePrompts, ["工作"])
        XCTAssertEqual(rowNames(model), ["工作", "家"], "Cancelled confirmation does not delete")

        dialogs.deleteAnswers = [true]
        model.delete(presetID: work.id)
        XCTAssertEqual(rowNames(model), ["家"])
        XCTAssertEqual(model.state.selected?.rows.map(\.isAuto), [false], "Deleting Auto leaves no Auto Preset")
    }

    // MARK: Exclusive Auto status (§4.2)

    func testSetAutoIsExclusiveWithinTopology() throws {
        try save("工作", on: office)
        let home = try save("家", on: office)
        let model = makeModel()

        model.setAuto(true, presetID: home.id)
        XCTAssertEqual(model.state.selected?.rows.map(\.isAuto), [false, true])

        model.setAuto(false, presetID: home.id)
        XCTAssertEqual(model.state.selected?.rows.map(\.isAuto), [false, false])
    }

    /// Disconnected topologies still support Auto, rename and delete.
    func testOtherTopologyCanBeEditedButNotRestored() throws {
        let away = try save("出差", on: laptop)
        try save("会议", on: laptop)
        let model = makeModel()
        model.selectTopology(laptop.identity.key)

        model.setAuto(false, presetID: away.id)
        XCTAssertEqual(model.state.selected?.rows.map(\.isAuto), [false, false])

        model.restore(presetID: away.id)
        XCTAssertTrue(restored.isEmpty, "Do not restore a disconnected topology")
    }

    // MARK: Alias: empty restores default display-name title (§3.2)

    func testEditAliasSetsAndClearsTitle() throws {
        try save("工作", on: office)
        dialogs.aliasAnswers = ["公司", "  "]
        let model = makeModel()

        model.editAlias()
        XCTAssertEqual(model.state.entries.first?.title, "公司")
        XCTAssertEqual(dialogs.aliasPrompts.first?.current, nil)
        XCTAssertEqual(dialogs.aliasPrompts.first?.placeholder, "内置 + LG HDR 4K")

        model.editAlias()
        XCTAssertEqual(dialogs.aliasPrompts.last?.current, "公司")
        XCTAssertEqual(model.state.entries.first?.title, "内置 + LG HDR 4K")
    }

    // MARK: Restore/overwrite: current topology only

    func testRestoreRoutesCurrentTopologyPreset() throws {
        let work = try save("工作", on: office)
        let model = makeModel()

        model.restore(presetID: work.id)

        XCTAssertEqual(restored.map(\.id), [work.id])
        XCTAssertEqual(restored.map(\.key), [office.identity.key])
    }

    func testOverwriteReplacesSnapshotAndRefreshesRow() throws {
        let work = try save("工作", on: office)
        clock = clock.addingTimeInterval(3600)
        dialogs.overwriteAnswers = [true]
        let model = makeModel(captureMarker: "new")

        model.overwrite(presetID: work.id)

        XCTAssertEqual(store.topology(key: office.identity.key)?.presets.first?.snapshot.spaces.first?.fullscreenAppBundleID,
                       "new")
        XCTAssertEqual(model.state.selected?.rows.map { String($0.summaryText.prefix(19)) }, ["2026年11月8日 15:31 保存"])
    }

    // MARK: Refresh and selection

    /// Reload follows the live topology when there is no manual selection.
    func testReloadFollowsLiveTopologyChange() throws {
        try save("工作", on: office)
        try save("出差", on: laptop)
        let model = makeModel()
        XCTAssertEqual(model.state.selected?.key, office.identity.key)

        current = laptop
        model.reload()

        XCTAssertEqual(model.state.entries.map(\.isCurrent), [true, false])
        XCTAssertEqual(model.state.entries.first?.key, laptop.identity.key)
        XCTAssertEqual(model.state.selected?.key, laptop.identity.key, "Follow current topology without manual selection")
    }

    /// Topology changes preserve a valid manual selection.
    func testManualSelectionSurvivesReload() throws {
        try save("工作", on: office)
        try save("出差", on: laptop)
        let model = makeModel()
        model.selectTopology(laptop.identity.key)

        model.reload()

        XCTAssertEqual(model.state.selected?.key, laptop.identity.key)
    }

    /// Selecting a display twice clears filtering; switching topology clears it too.
    func testSelectDisplayTogglesAndClearsOnTopologySwitch() throws {
        try save("工作", on: office)
        try save("出差", on: laptop)
        let model = makeModel()

        model.selectDisplay("LG-1")
        XCTAssertEqual(model.state.selectedDisplayUUID, "LG-1")
        model.selectDisplay("LG-1")
        XCTAssertNil(model.state.selectedDisplayUUID)

        model.selectDisplay("LG-1")
        model.selectTopology(laptop.identity.key)
        XCTAssertNil(model.state.selectedDisplayUUID)
    }

    /// Selected stored records, including snapshots, follow topology selection (display-presets 08).
    func testSelectedRecordFollowsSelection() throws {
        let work = try save("工作", on: office)
        let away = try save("出差", on: laptop)
        let model = makeModel()
        XCTAssertEqual(model.selectedTopologyRecord?.presets.map(\.id), [work.id])

        model.selectTopology(laptop.identity.key)
        XCTAssertEqual(model.selectedTopologyRecord?.presets.map(\.id), [away.id])
    }

    /// Details initially expand, toggle independently and expand again after switching/following
    /// current topology (ui-refactor 10).
    func testDetailsExpandedByDefaultAndCollapsible() throws {
        let work = try save("工作", on: office)
        let demo = try save("演示", on: office)
        let away = try save("出差", on: laptop)
        let model = makeModel()

        XCTAssertTrue(model.state.isDetailExpanded(presetID: work.id))
        XCTAssertTrue(model.state.isDetailExpanded(presetID: demo.id))
        XCTAssertNotNil(model.detail(presetID: work.id), "Derive expanded details")
        XCTAssertNotNil(model.detail(presetID: demo.id))

        model.toggleExpanded(presetID: work.id)
        XCTAssertFalse(model.state.isDetailExpanded(presetID: work.id), "Collapsed")
        XCTAssertNil(model.detail(presetID: work.id), "Do not derive collapsed details")
        XCTAssertTrue(model.state.isDetailExpanded(presetID: demo.id), "Collapse only the selected preset")
        model.reload()
        XCTAssertFalse(model.state.isDetailExpanded(presetID: work.id), "Reload preserves collapsed state")

        model.toggleExpanded(presetID: work.id)
        XCTAssertTrue(model.state.isDetailExpanded(presetID: work.id), "Expand again")

        model.toggleExpanded(presetID: work.id)
        model.selectTopology(laptop.identity.key)
        XCTAssertTrue(model.state.isDetailExpanded(presetID: away.id))
        model.selectCurrentTopology()
        XCTAssertTrue(model.state.isDetailExpanded(presetID: work.id), "Switching topology expands all details")
    }

    /// Expanded Display → Space → App details follow filtering; only the current topology receives
    /// warnings derived from live Spaces.
    func testExpandedDetailFollowsDisplayFilterAndComparesLiveSpacesOnCurrentTopologyOnly() throws {
        let snap = Snapshot(
            capturedAt: clock,
            topology: [TopologyDisplay(uuid: "BUILTIN", localizedName: "内置",
                                       frame: SnapshotDisplayFrame(x: 0, y: 0, w: 1512, h: 982), orientation: 0),
                       TopologyDisplay(uuid: "LG-1", localizedName: "LG HDR 4K",
                                       frame: SnapshotDisplayFrame(x: 1512, y: 0, w: 1512, h: 982), orientation: 0)],
            spaces: [SnapshotSpace(displayUUID: "BUILTIN", index: 1, kind: .user, fullscreenAppBundleID: nil),
                     SnapshotSpace(displayUUID: "LG-1", index: 1, kind: .user, fullscreenAppBundleID: nil),
                     SnapshotSpace(displayUUID: "LG-1", index: 2, kind: .user, fullscreenAppBundleID: nil)],
            windows: [SnapshotWindow(bundleID: "com.apple.Terminal", title: "t", siblingIndex: 0, displayUUID: "LG-1",
                                     spaceIndex: 2, x: 0, y: 0, w: 0.5, h: 0.5, minimized: true)])
        let work = try store.addPreset(name: "工作", snapshot: snap, topology: office)
        try save("出差", on: laptop)
        liveSpaces = [SpaceEntry(spaceID: 1, displayUUID: "BUILTIN", index: 1, kind: SpaceKind.user),
                      SpaceEntry(spaceID: 2, displayUUID: "LG-1", index: 1, kind: SpaceKind.user)]
        let model = makeModel()
        XCTAssertEqual(model.detail(presetID: work.id)?.displays.map(\.name), ["内置", "LG HDR 4K"])
        XCTAssertEqual(model.detail(presetID: work.id)?.displays.last?.spaces.last?.apps.map(\.text),
                       ["终端（1 个窗口，其中 1 个最小化）"])
        XCTAssertEqual(model.state.selected?.rows.first?.spaceShortageTexts,
                       ["屏幕「LG HDR 4K」当前比预设少 1 个桌面，多出的窗口将合并"])

        model.selectDisplay("BUILTIN")
        XCTAssertEqual(model.detail(presetID: work.id)?.displays.map(\.name), ["内置"])

        current = laptop
        model.selectDisplay("BUILTIN")
        model.selectTopology(office.identity.key)
        XCTAssertEqual(model.detail(presetID: work.id)?.displays.count, 2)
        XCTAssertEqual(model.state.selected?.rows.first?.spaceShortageTexts, [], "Disconnected topology has no live warning")
    }

    // MARK: Row menu and Save Current Layout (ui-refactor 04)

    /// Menu actions dispatch to shared rename/delete/overwrite operations; disconnected overwrite does nothing.
    func testMenuItemsRouteToRowOperations() throws {
        let work = try save("工作", on: office)
        let away = try save("出差", on: laptop)
        let model = makeModel()

        dialogs.renameAnswers = ["上班"]
        model.perform(.rename, presetID: work.id)
        XCTAssertEqual(rowNames(model), ["上班"])

        dialogs.overwriteAnswers = [true]
        model.perform(.overwrite, presetID: work.id)
        XCTAssertEqual(store.topology(key: office.identity.key)?.presets.first?.snapshot.spaces.first?.fullscreenAppBundleID,
                       "new")

        dialogs.deleteAnswers = [false]
        model.perform(.delete, presetID: work.id)
        XCTAssertEqual(dialogs.deletePrompts, ["上班"])
        XCTAssertEqual(rowNames(model), ["上班"], "Cancelled confirmation does not delete")

        model.selectTopology(laptop.identity.key)
        dialogs.overwriteAnswers = [true]
        model.perform(.overwrite, presetID: away.id)
        XCTAssertEqual(store.topology(key: laptop.identity.key)?.presets.first?.snapshot.spaces.first?.fullscreenAppBundleID,
                       "old", "Overwrite is unavailable for disconnected topology")
    }

    /// Save Current Layout uses the injected shared action only when current and available.
    func testSavePresetOnlyOnCurrentTopologyWhenAvailable() throws {
        try save("出差", on: laptop)
        var saves = 0
        let model = makeModel(save: { saves += 1 })

        model.savePreset()
        XCTAssertEqual(saves, 1)

        availability = .restoring
        model.reload()
        model.savePreset()
        XCTAssertEqual(saves, 1, "Unavailable action does nothing")

        availability = .available
        model.selectTopology(laptop.identity.key)
        model.savePreset()
        XCTAssertEqual(saves, 1, "Disconnected topology action does nothing")
    }

    /// A write after external deletion reports failure and refreshes state.
    func testStoreErrorIsShownAndStateRefreshed() throws {
        let work = try save("工作", on: office)
        let model = makeModel()
        try store.deletePreset(id: work.id, topologyKey: office.identity.key)

        model.setAuto(true, presetID: work.id)

        XCTAssertEqual(dialogs.errors.count, 1)
        XCTAssertEqual(rowNames(model), [])
    }

    func testDeleteTopologyConfirmationAndFallback() throws {
        try save("出差", on: laptop)
        let model = makeModel()
        model.selectTopology(laptop.identity.key)
        model.deleteTopology()
        XCTAssertNotNil(store.topology(key: laptop.identity.key))
        dialogs.deleteAnswers = [true]
        model.deleteTopology()
        XCTAssertNil(store.topology(key: laptop.identity.key))
        XCTAssertEqual(model.state.selectedKey, office.identity.key)
    }

    func testRenameDeleteAndDraftPresentationAcrossLanguages() throws {
        let preset = try editablePreset()
        for (language, emptyMessage, renameTitle) in [(Language.english, "Name cannot be empty", "Rename…"),
                (.simplifiedChinese, "名称不能为空", "改名…"), (.traditionalChinese, "名稱不得為空白", "重新命名…")] {
            let model = makeModel(localization: Localization(language: language))
            dialogs.renameAnswers = [" ", "User \(language.rawValue)"]
            model.rename(presetID: preset.id)
            XCTAssertEqual(dialogs.renamePrompts.last?.message, emptyMessage)
            XCTAssertEqual(model.state.selected?.rows.first?.name, "User \(language.rawValue)")
            XCTAssertTrue(model.state.selected?.rows.first?.menuItems.contains(.action(.rename, title: renameTitle, isEnabled: true)) == true)
            XCTAssertTrue(model.moveApp(drag(model, preset), toDisplay: "BUILTIN", spaceIndex: 2, presetID: preset.id))
            XCTAssertTrue(model.hasChanges(presetID: preset.id))
            XCTAssertEqual(store.topology(key: office.identity.key)?.presets.first?.snapshot, preset.snapshot)
            model.discardChanges(presetID: preset.id)
            XCTAssertFalse(model.hasChanges(presetID: preset.id))
            dialogs.deleteAnswers = [false]
            model.delete(presetID: preset.id)
            XCTAssertNotNil(model.detail(presetID: preset.id))
        }
        let model = makeModel(localization: Localization(language: .traditionalChinese))
        dialogs.deleteAnswers = [true]
        model.delete(presetID: preset.id)
        XCTAssertNil(store.topology(key: office.identity.key))
    }

    private func editablePreset() throws -> Preset {
        var snapshot = snapshot(marker: "")
        snapshot.topology = office.displays.map {
            TopologyDisplay(uuid: $0.uuid, localizedName: $0.name, frame: $0.frame, orientation: $0.rotation)
        }
        snapshot.spaces = [1, 2, 3].map {
            SnapshotSpace(displayUUID: "BUILTIN", index: $0, kind: $0 == 3 ? .fullscreen : .user,
                          fullscreenAppBundleID: $0 == 3 ? "fullscreen.app" : nil)
        }
        snapshot.windows = (0..<2).map {
            SnapshotWindow(bundleID: "com.apple.Terminal", title: "w\($0)", siblingIndex: $0,
                           displayUUID: "BUILTIN", spaceIndex: 1, x: 0.1, y: 0.2, w: 0.3, h: 0.4, minimized: $0 == 1)
        }
        return try store.addPreset(name: "工作", snapshot: snapshot, topology: office)
    }

    private func drag(_ model: PresetManagerModel, _ preset: Preset, from space: Int = 1) -> PresetAppDrag {
        PresetAppDrag(sessionID: model.dragSessionID, topologyKey: office.identity.key,
                      presetID: preset.id, displayUUID: "BUILTIN", spaceIndex: space, bundleID: "com.apple.Terminal")
    }

    func testDragPreviewCancellationDoesNotChangePreset() throws {
        let preset = try editablePreset()
        let model = makeModel()
        let detail = try XCTUnwrap(model.detail(presetID: preset.id))
        let app = try XCTUnwrap(detail.displays.first?.spaces.first?.apps.first)
        let session = PresetDragSession()
        let target = PresetDragSession.Target(displayUUID: "BUILTIN", spaceIndex: 2)
        session.begin(item: drag(model, preset), app: app)
        session.enter(target, isFullscreen: false)
        XCTAssertEqual(session.target, target)
        XCTAssertFalse(model.hasChanges(presetID: preset.id), "Hover previews without changing the draft")
        XCTAssertEqual(model.detail(presetID: preset.id), detail)
        session.leave(.init(displayUUID: "BUILTIN", spaceIndex: 99))
        XCTAssertEqual(session.target, target, "Leaving the old target must not clear the new target")
        session.end()
        XCTAssertNil(session.item)
        XCTAssertNil(session.app)
        XCTAssertNil(session.target)
        XCTAssertEqual(store.topology(key: office.identity.key)?.presets.first?.snapshot, preset.snapshot)
    }

    func testDragPreviewAcceptsSourceAndRejectsInvalidDestinations() throws {
        let preset = try editablePreset()
        let model = makeModel()
        let app = try XCTUnwrap(model.detail(presetID: preset.id)?.displays.first?.spaces.first?.apps.first)
        let session = PresetDragSession()
        session.begin(item: drag(model, preset), app: app)
        let source = PresetDragSession.Target(displayUUID: "BUILTIN", spaceIndex: 1)
        session.enter(source, isFullscreen: false)
        XCTAssertEqual(session.target, source, "The source desktop also shows a hover placeholder")
        for (target, fullscreen) in [(PresetDragSession.Target(displayUUID: "LG-1", spaceIndex: 2), false),
                                     (.init(displayUUID: "BUILTIN", spaceIndex: 3), true)] {
            session.enter(target, isFullscreen: fullscreen)
            XCTAssertNil(session.target)
        }
    }

    func testPreviewMatchesDropIncludingExistingDraftAndMergedWindows() throws {
        let preset = try editablePreset()
        let model = makeModel()
        let firstDrag = drag(model, preset)
        let preview = try XCTUnwrap(model.previewDetail(for: firstDrag, toDisplay: "BUILTIN", spaceIndex: 2,
                                                        presetID: preset.id))
        XCTAssertFalse(model.hasChanges(presetID: preset.id))
        XCTAssertTrue(model.moveApp(firstDrag, toDisplay: "BUILTIN", spaceIndex: 2, presetID: preset.id))
        XCTAssertEqual(model.detail(presetID: preset.id), preview)
        let returnDrag = drag(model, preset, from: 2)
        let returnPreview = try XCTUnwrap(model.previewDetail(for: returnDrag, toDisplay: "BUILTIN", spaceIndex: 1,
                                                              presetID: preset.id))
        XCTAssertTrue(model.moveApp(returnDrag, toDisplay: "BUILTIN", spaceIndex: 1, presetID: preset.id))
        XCTAssertEqual(model.detail(presetID: preset.id), returnPreview)
        XCTAssertFalse(model.hasChanges(presetID: preset.id))

        var mergedSnapshot = preset.snapshot
        var extra = try XCTUnwrap(mergedSnapshot.windows.first)
        extra.spaceIndex = 2
        extra.title = "already-in-target"
        mergedSnapshot.windows.append(extra)
        try store.saveEditedSnapshot(id: preset.id, topologyKey: office.identity.key,
                                     original: preset.snapshot, snapshot: mergedSnapshot)
        model.reload()
        let mergedPreview = try XCTUnwrap(model.previewDetail(for: firstDrag, toDisplay: "BUILTIN", spaceIndex: 2,
                                                              presetID: preset.id))
        XCTAssertTrue(model.moveApp(firstDrag, toDisplay: "BUILTIN", spaceIndex: 2, presetID: preset.id))
        XCTAssertEqual(model.detail(presetID: preset.id), mergedPreview)
        XCTAssertEqual(mergedPreview.displays.first?.spaces[1].apps.count, 1)
        XCTAssertEqual(mergedPreview.displays.first?.spaces[1].apps.first?.windowCount, 3)
    }

    func testReloadPreservesDraftWhileStorageIsTemporarilyUnavailable() throws {
        let preset = try editablePreset()
        let model = makeModel()
        XCTAssertTrue(model.moveApp(drag(model, preset), toDisplay: "BUILTIN", spaceIndex: 2, presetID: preset.id))
        let edited = model.detail(presetID: preset.id)
        let unavailable = directory.appendingPathExtension("unavailable")
        try FileManager.default.moveItem(at: directory, to: unavailable)
        defer { try? FileManager.default.moveItem(at: unavailable, to: directory) }
        model.reload()
        try FileManager.default.moveItem(at: unavailable, to: directory)
        model.reload()
        XCTAssertTrue(model.hasChanges(presetID: preset.id))
        XCTAssertEqual(model.detail(presetID: preset.id), edited)
        XCTAssertEqual(store.topology(key: office.identity.key)?.presets.first?.snapshot, preset.snapshot)
    }

    func testDragUsesDraftAndUndoRestoresWithoutWriting() throws {
        let preset = try editablePreset()
        let model = makeModel()
        XCTAssertTrue(model.moveApp(drag(model, preset), toDisplay: "BUILTIN", spaceIndex: 2, presetID: preset.id))
        XCTAssertTrue(model.hasChanges(presetID: preset.id))
        XCTAssertEqual(model.detail(presetID: preset.id)?.displays.first?.spaces[1].apps.first?.windowCount, 2)
        XCTAssertEqual(store.topology(key: office.identity.key)?.presets.first?.snapshot, preset.snapshot)
        model.restore(presetID: preset.id)
        XCTAssertTrue(restored.isEmpty)
        model.reload()
        XCTAssertTrue(model.hasChanges(presetID: preset.id), "Reactivation preserves drafts")
        model.selectTopology(laptop.identity.key)
        model.selectTopology(office.identity.key)
        XCTAssertTrue(model.hasChanges(presetID: preset.id))
        model.discardChanges(presetID: preset.id)
        XCTAssertFalse(model.hasChanges(presetID: preset.id))
        XCTAssertEqual(model.detail(presetID: preset.id)?.displays.first?.spaces[0].apps.first?.windowCount, 2)
    }

    func testSaveDragPersistsAllWindowsAndPreservesGeometry() throws {
        let preset = try editablePreset()
        let model = makeModel()
        XCTAssertTrue(model.moveApp(drag(model, preset), toDisplay: "BUILTIN", spaceIndex: 2, presetID: preset.id))
        model.saveChanges(presetID: preset.id)
        XCTAssertFalse(model.hasChanges(presetID: preset.id))
        var expected = preset.snapshot
        for index in expected.windows.indices { expected.windows[index].spaceIndex = 2 }
        XCTAssertEqual(store.topology(key: office.identity.key)?.presets.first?.snapshot, expected)
        model.restore(presetID: preset.id)
        XCTAssertEqual(restored.map(\.id), [preset.id])
    }

    func testDragRejectsCrossDisplayCrossPresetFullscreenAndNoOp() throws {
        let preset = try editablePreset()
        let model = makeModel()
        let item = drag(model, preset)
        XCTAssertFalse(model.moveApp(item, toDisplay: "LG-1", spaceIndex: 2, presetID: preset.id))
        XCTAssertFalse(model.moveApp(item, toDisplay: "BUILTIN", spaceIndex: 2, presetID: "other"))
        XCTAssertFalse(model.moveApp(item, toDisplay: "BUILTIN", spaceIndex: 3, presetID: preset.id))
        XCTAssertFalse(model.moveApp(item, toDisplay: "BUILTIN", spaceIndex: 1, presetID: preset.id))
        XCTAssertFalse(model.moveApp(item, toDisplay: "BUILTIN", spaceIndex: 99, presetID: preset.id))
        XCTAssertFalse(model.hasChanges(presetID: preset.id))
        XCTAssertTrue(model.moveApp(item, toDisplay: "BUILTIN", spaceIndex: 2, presetID: preset.id))
        XCTAssertTrue(model.moveApp(drag(model, preset, from: 2), toDisplay: "BUILTIN", spaceIndex: 1, presetID: preset.id))
        XCTAssertFalse(model.hasChanges(presetID: preset.id), "Returning to the original location clears changes")
    }

    func testFailedSaveRetainsDraftAndDoesNotOverwriteNewSnapshot() throws {
        let preset = try editablePreset()
        let model = makeModel()
        XCTAssertTrue(model.moveApp(drag(model, preset), toDisplay: "BUILTIN", spaceIndex: 2, presetID: preset.id))
        let newer = snapshot(marker: "external")
        try store.overwritePreset(id: preset.id, snapshot: newer, topology: office)
        model.saveChanges(presetID: preset.id)
        XCTAssertTrue(model.hasChanges(presetID: preset.id))
        XCTAssertEqual(dialogs.errors.count, 1)
        XCTAssertEqual(store.topology(key: office.identity.key)?.presets.first?.snapshot, newer)
        model.discardChanges(presetID: preset.id)
        XCTAssertFalse(model.hasChanges(presetID: preset.id))
    }

    // MARK: Helpers

    private func rowNames(_ model: PresetManagerModel) -> [String] {
        model.state.selected?.rows.map(\.name) ?? []
    }

    @discardableResult
    private func save(_ name: String, on topology: ObservedTopology) throws -> Preset {
        defer { clock = clock.addingTimeInterval(60) }
        return try store.addPreset(name: name, snapshot: snapshot(marker: "old"), topology: topology)
    }

    private func snapshot(marker: String) -> Snapshot {
        Snapshot(capturedAt: clock, topology: [],
                 spaces: [SnapshotSpace(displayUUID: "BUILTIN", index: 1, kind: .user, fullscreenAppBundleID: marker)],
                 windows: [])
    }

    private func makeModel(captureMarker: String = "new", save: @escaping () -> Void = {}, localization: Localization = Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))) -> PresetManagerModel {
        let overwrite = OverwritePresetFlow(
            store: store,
            capture: { [unowned self] in LayoutCapture(snapshot: snapshot(marker: captureMarker), topology: current) },
            availability: { [unowned self] in availability },
            confirm: dialogs,
            localization: localization, captureExecutor: { $0() },
            mainExecutor: { $0() })
        return PresetManagerModel(store: store,
                                  topologyProvider: { [unowned self] in current },
                                  overwrite: overwrite,
                                  restore: { [unowned self] id, key in restored.append((id, key)) },
                                  save: save,
                                  dialogs: dialogs,
                                  currentSpaces: { [unowned self] in liveSpaces },
                                  appName: { ["com.apple.Terminal": "终端"][$0] },
                                  timeZone: TimeZone(secondsFromGMT: 0)!, localization: localization)
    }

    private func topology(_ screens: [(String, String, Double)]) -> ObservedTopology {
        ObservedTopology(screens: screens.map { uuid, name, x in
            TopologyScreen(uuid: uuid, name: name, frame: CGRect(x: x, y: 0, width: 1512, height: 982),
                           pixelWidth: 3024, pixelHeight: 1964, rotation: 0, isMirrored: false)
        })
    }

    private var laptop: ObservedTopology { topology([("BUILTIN", "内置", 0)]) }
    private var office: ObservedTopology { topology([("BUILTIN", "内置", 0), ("LG-1", "LG HDR 4K", 1512)]) }
}
