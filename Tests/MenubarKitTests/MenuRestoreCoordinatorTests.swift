import Localization
import AppKit
import Core
import SnapshotEngine
import RestoreEngine
import XCTest
@testable import MenubarKit
@testable import Core  // Construct internal Displays.Info memberwise fixtures.
@testable import RestoreEngine  // Construct internal RestoreReport memberwise fixtures.

// Menu coordinator tests invoke real menu target/actions and observe injected Restore/Undo, notification, icon, and refresh boundaries. Use real temporary PresetStore, TriggerChain, SavePresetFlow, and LastRestoreUndo with controlled system adapters.
final class MenuRestoreCoordinatorTests: XCTestCase {
    func testManualRestoreRejectionsExplainTheReasonInAllLanguages() {
        let cases: [(Language, String)] = [(.english, "Restore is in progress. Try again shortly."),
            (.simplifiedChinese, "恢复进行中，请稍后再试"), (.traditionalChinese, "正在還原，請稍後再試")]
        for (language, message) in cases {
            XCTAssertEqual(MenuRestoreCoordinator.message(for: .restoreInProgress,
                localization: Localization(language: language)), message)
        }
    }

    // MARK: - Test adapters

    private final class FakeRestorer: SnapshotRestoring, @unchecked Sendable {
        private(set) var restoreCalls = 0
        private(set) var restoredSnapshots: [Snapshot] = []
        var report: RestoreReport
        init(report: RestoreReport = RestoreReport(okCount: 12, skipCount: 1, failCount: 0,
                                                   matchedCount: 13, untouchedLiveCount: 2,
                                                   undoSnapshotURL: nil)) {
            self.report = report
        }
        func restore(snapshot: Snapshot) throws -> RestoreReport {
            restoreCalls += 1
            restoredSnapshots.append(snapshot)
            return report
        }
    }

    private final class FakeNotifier: SystemNotifying {
        private(set) var deliveries: [(title: String, body: String)] = []
        func deliver(title: String, body: String) { deliveries.append((title, body)) }
    }

    private final class FakeIcon: StatusIconControlling {
        private(set) var sequence: [String] = []
        func showNormalIcon() { sequence.append("normal") }
        func showRestoringIcon() { sequence.append("restoring") }
    }

    private final class TickingClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_794_000_000)
        func tick() -> Date {
            lock.lock(); defer { lock.unlock() }
            current += 60
            return current
        }
    }

    /// Scripted name dialog; nil cancels.
    private final class ScriptedPrompt: PresetNamePrompting {
        var answers: [String?]
        private(set) var askedCount = 0
        init(_ answers: [String?]) { self.answers = answers }
        func promptPresetName(defaultName: String, message: String?) -> String? {
            askedCount += 1
            return answers.isEmpty ? nil : answers.removeFirst()
        }
    }

    /// Scripted overwrite confirmation; exhausted responses cancel.
    private final class ScriptedConfirm: PresetOverwriteConfirming {
        var answers: [Bool]
        init(_ answers: [Bool]) { self.answers = answers }
        func confirmOverwrite(presetName: String) -> Bool { answers.isEmpty ? false : answers.removeFirst() }
    }

    private final class FakeSpaceList: SpaceListProviding, @unchecked Sendable {
        let signature: [String]
        init(_ signature: [String]) { self.signature = signature }
        func spaceList() -> [String]? { signature }
    }

    private final class FakeScheduler: TriggerChainScheduling, @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [(TimeInterval, @Sendable () -> Void)] = []
        func schedule(after: TimeInterval, _ fire: @escaping @Sendable () -> Void) {
            lock.lock(); pending.append((after, fire)); lock.unlock()
        }
        func cancelScheduled() { lock.lock(); pending.removeAll(); lock.unlock() }
        /// Step pending debounce/stability callbacks explicitly.
        func fireAll() {
            lock.lock(); let current = pending; pending.removeAll(); lock.unlock()
            current.forEach { $1() }
        }
    }

    private final class FakePopover: RestorePopoverRendering {
        var onEvent: ((RestorePopoverEvent) -> Void)?
        private(set) var rendered: [RestorePopoverPresentation] = []
        func render(_ presentation: RestorePopoverPresentation) { rendered.append(presentation) }
    }

    // MARK: - Assembly

    private var displays: [Displays.Info] = []
    private var mirrored = false
    private var capabilityLayers: [CapabilityLayerStatus] = []
    private var refreshCalls = 0
    private var capabilityReads = 0
    private var presetStore: PresetStore!
    private var restorer: FakeRestorer!
    private var undo: TestUndoPerformer!
    private var enqueueUsed = false
    private var notifier: FakeNotifier!
    private var icon: FakeIcon!
    private var scheduler: FakeScheduler!
    private var popover: FakePopover!
    private var prompt: ScriptedPrompt!
    private var restoring = false

    override func setUp() {
        displays = Self.makeDisplays(["d-1", "d-2", "d-3"])
        mirrored = false
        capabilityLayers = [
            CapabilityLayerStatus(layerNumber: 2, displayName: "Space 归属", available: true),
            CapabilityLayerStatus(layerNumber: 3, displayName: "全屏状态", available: true),
            CapabilityLayerStatus(layerNumber: 4, displayName: "最小化窗口归位", available: true),
        ]
        refreshCalls = 0
        capabilityReads = 0
        // Advance save time by one minute for deterministic preset ordering.
        let clock = TickingClock()
        presetStore = PresetStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("winductor-menutests-\(UUID().uuidString)"), now: { clock.tick() })
        restorer = FakeRestorer()
        undo = TestUndoPerformer()
        notifier = FakeNotifier()
        icon = FakeIcon()
        scheduler = FakeScheduler()
        popover = FakePopover()
        prompt = ScriptedPrompt([])
        restoring = false
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: presetStore.directory)
    }

    private static func makeDisplays(_ uuids: [String]) -> [Displays.Info] {
        uuids.enumerated().map { index, uuid in
            Displays.Info(id: CGDirectDisplayID(index + 1),
                          bounds: CGRect(x: index * 2000, y: 0, width: 2000, height: 1200),
                          uuid: uuid)
        }
    }

    /// Synthetic adjacent displays and mirroring without reading CG state.
    private var observedTopology: ObservedTopology {
        ObservedTopology(screens: displays.enumerated().map { index, info in
            TopologyScreen(uuid: info.uuid ?? "", name: "屏", frame: info.bounds, pixelWidth: 2000, pixelHeight: 1200,
                           rotation: 0, isMirrored: mirrored && index == 0)
        })
    }

    /// Current-layout snapshot with a fullscreen bundle marker identifying the selected preset.
    private func currentSnapshot(marker: String = "") -> Snapshot {
        let topology = displays.map {
            TopologyDisplay(uuid: $0.uuid ?? "", localizedName: "屏",
                            frame: SnapshotDisplayFrame(x: $0.bounds.minX, y: 0, w: 2000, h: 1200),
                            orientation: 0)
        }
        let spaces = topology.map {
            SnapshotSpace(displayUUID: $0.uuid, index: 1, kind: .user, fullscreenAppBundleID: marker.isEmpty ? nil : marker)
        }
        return Snapshot(capturedAt: Date(timeIntervalSince1970: 1_794_000_000), topology: topology, spaces: spaces, windows: [])
    }

    /// Save a preset for the current topology; its first preset defaults to automatic.
    @discardableResult
    private func addPreset(_ name: String) throws -> Preset {
        try presetStore.addPreset(name: name, snapshot: currentSnapshot(marker: name), topology: observedTopology)
    }

    private var currentKey: String { observedTopology.identity.key }

    private func makeCoordinator(degradeCollector: DegradeCollectingLog? = nil,
                                 openPresetManager: (() -> Void)? = nil,
                                 openSettings: (() -> Void)? = nil,
                                 readiness: @escaping () -> Bool = { true },
                                 enqueue: ((@escaping @Sendable () -> Void) -> Void)? = nil,
                                 sharedUndo: LastRestoreUndo? = nil,
                                 refresh: (() -> Void)? = nil,
                                 overwriteConfirm: [Bool] = []) -> MenuRestoreCoordinator {
        let savePreset = SavePresetFlow(
            store: presetStore,
            capture: { [unowned self] in LayoutCapture(snapshot: currentSnapshot(), topology: observedTopology) },
            prompt: prompt,
            isReady: readiness,
            isMirrored: { [unowned self] in mirrored },
            isRestoring: { [unowned self] in restoring },
            captureExecutor: { $0() },
            mainExecutor: { $0() })
        let overwrite = OverwritePresetFlow(
            store: presetStore,
            capture: { [unowned self] in LayoutCapture(snapshot: currentSnapshot(), topology: observedTopology) },
            availability: { savePreset.availability() },
            confirm: ScriptedConfirm(overwriteConfirm),
            captureExecutor: { $0() },
            mainExecutor: { $0() })
        let execute = enqueue ?? { [weak self] work in self?.enqueueUsed = true; work() }
        let refresh = refresh ?? { [weak self] in self?.refreshCalls += 1 }
        let undoFlow = sharedUndo ?? LastRestoreUndo(performer: undo, readiness: readiness,
                                                     enqueue: execute, notifier: notifier, refresh: refresh, localization: Localization(language: .simplifiedChinese))
        return MenuRestoreCoordinator(
            presetStore: presetStore,
            restorer: restorer,
            spaces: FakeSpaceList(["d-1#1#0", "d-2#1#0", "d-3#1#0", "d-4#1#0"]),
            topologyProvider: { [weak self] in self?.observedTopology ?? ObservedTopology(screens: []) },
            readiness: readiness,
            scheduler: scheduler,
            restoreEnqueue: execute,
            degradeCollector: degradeCollector,
            undo: undoFlow,
            icon: icon,
            notifier: notifier,
            capabilityLayers: { [weak self] in
                self?.capabilityReads += 1
                return self?.capabilityLayers ?? []
            },
            savePreset: savePreset,
            openPresetManager: openPresetManager,
            openSettings: openSettings,
            overwritePreset: overwrite,
            refreshMenu: refresh,
            popover: popover, localization: Localization(language: .simplifiedChinese))
    }

    private func titles(_ menu: NSMenu) -> [String] { menu.items.filter { !$0.isSeparatorItem }.map(\.title) }

    private func item(_ menu: NSMenu, _ title: String) -> NSMenuItem? {
        for entry in menu.items {
            if entry.title == title { return entry }
            if let submenu = entry.submenu, let match = item(submenu, title) { return match }
        }
        return nil
    }

    /// Invoke menu target/action exactly as a click would.
    private func perform(_ coordinator: MenuRestoreCoordinator, title: String) throws {
        let menuItem = try XCTUnwrap(item(coordinator.makeReadyMenu(), title), "Missing menu item")
        _ = menuItem.target?.perform(try XCTUnwrap(menuItem.action, "Menu item is not actionable"), with: menuItem)
    }

    /// Find a Restore Preset submenu item by displayed title.
    private func restoreItem(_ menu: NSMenu, _ title: String) throws -> NSMenuItem {
        let submenu = try XCTUnwrap(item(menu, "恢复预设")?.submenu, "Restore Preset submenu is missing")
        return try XCTUnwrap(submenu.items.first { $0.title == title }, "Missing submenu item")
    }

    private func click(_ menuItem: NSMenuItem) throws {
        _ = menuItem.target?.perform(try XCTUnwrap(menuItem.action), with: menuItem)
    }

    // MARK: - Status follows topology, presets, and mirroring

    func testStatusLineFollowsTopologyPresetsAndMirroring() throws {
        let coordinator = makeCoordinator()
        XCTAssertEqual(titles(coordinator.makeReadyMenu()).first, "3 屏 · 无预设")

        try addPreset("工作")  // The topology's first preset defaults to automatic.
        try addPreset("家")
        XCTAssertEqual(titles(coordinator.makeReadyMenu()).first, "3 屏 · 2 个预设（自动：工作）")

        try presetStore.setAuto(false, presetID: try XCTUnwrap(presetStore.topology(key: currentKey)?.autoPreset?.id),
                                topologyKey: currentKey)
        XCTAssertEqual(titles(coordinator.makeReadyMenu()).first, "3 屏 · 2 个预设")

        displays = Self.makeDisplays(["d-1", "d-2"])  // Disconnecting a display creates a topology without presets.
        XCTAssertEqual(titles(coordinator.makeReadyMenu()).first, "2 屏 · 无预设")

        mirrored = true
        XCTAssertEqual(titles(coordinator.makeReadyMenu()).first, "镜像中")
    }

    /// Opening the menu refreshes status and Undo availability in place from current state.
    func testMenuWillOpenRefreshesItemsInPlace() throws {
        try addPreset("工作")
        undo.canUndoValue = true
        let coordinator = makeCoordinator()
        let menu = coordinator.makeReadyMenu()
        XCTAssertEqual(titles(menu).first, "3 屏 · 1 个预设（自动：工作）")

        displays = Self.makeDisplays(["e-1", "e-2", "e-3"])  // The changed topology has no presets.
        undo.canUndoValue = false
        coordinator.refreshItemsInPlace(menu)

        XCTAssertEqual(titles(menu).first, "3 屏 · 无预设")
        XCTAssertEqual(item(menu, "撤销上次恢复")?.isEnabled, false)
        XCTAssertEqual(item(menu, "恢复预设")?.isEnabled, false)
    }

    // MARK: - Restore Preset uses the shared pipeline and completion delivery

    /// List current-topology presets by save time, mark Auto Preset, and disable for absent presets or mirroring.
    func testRestoreSubmenuListsCurrentTopologyPresets() throws {
        let coordinator = makeCoordinator()
        XCTAssertEqual(item(coordinator.makeReadyMenu(), "恢复预设")?.isEnabled, false, "Disable without presets")

        try addPreset("工作")
        try addPreset("家")
        let submenu = try XCTUnwrap(item(coordinator.makeReadyMenu(), "恢复预设")?.submenu)
        // Restore menus contain only current-arrangement presets, never overwrite actions.
        XCTAssertEqual(submenu.items.map(\.title), ["工作（自动）", "家"])

        mirrored = true
        XCTAssertEqual(item(coordinator.makeReadyMenu(), "恢复预设")?.isEnabled, false, "Disable Restore while mirrored")
    }

    /// Click restores the selected snapshot once off-main, records last-restored, delivers counts, and resets the icon.
    func testRestoreSubmenuItemRestoresThroughChainAndRecordsLastRestored() throws {
        try addPreset("工作")
        let home = try addPreset("家")
        let coordinator = makeCoordinator()

        try click(try restoreItem(coordinator.makeReadyMenu(), "家"))

        XCTAssertEqual(restorer.restoredSnapshots, [home.snapshot], "Restore the selected preset snapshot")
        XCTAssertTrue(enqueueUsed, "Use the injected off-main executor")
        XCTAssertEqual(presetStore.topology(key: currentKey)?.lastRestoredPresetID, home.id, "Record the successfully restored preset")
        XCTAssertEqual(notifier.deliveries.map(\.title), ["恢复完成"])
        XCTAssertEqual(notifier.deliveries.first?.body, "恢复完成：12 窗口归位、1 跳过、0 失败")
        XCTAssertEqual(icon.sequence, ["restoring", "normal"], "Show restoring icon, then reset on completion")
        XCTAssertGreaterThanOrEqual(refreshCalls, 1, "Refresh menus after Restore")
    }

    /// An old menu preset is rejected after topology changes.
    func testRestoreSubmenuItemIgnoredAfterTopologyChanged() throws {
        try addPreset("工作")
        let coordinator = makeCoordinator()
        let stale = try restoreItem(coordinator.makeReadyMenu(), "工作（自动）")

        displays = Self.makeDisplays(["d-1", "d-2"])
        try click(stale)

        XCTAssertEqual(restorer.restoreCalls, 0)
        XCTAssertNil(presetStore.topology(key: currentKey))
        XCTAssertEqual(notifier.deliveries.map(\.title), ["未恢复预设"], "Present rejection instead of silently dropping it")
        XCTAssertEqual(notifier.deliveries.first?.body, "屏幕排列已变化，只能恢复当前屏幕排列下的预设")
    }

    /// Prompt Restore rejection uses the same notice as menu rejection and performs no Restore.
    func testPromptRestoreRejectedNotifiesUser() throws {
        let coordinator = makeCoordinator()
        try addPreset("工作")
        coordinator.handle(outcome: .promptNeeded(try XCTUnwrap(presetStore.topology(key: currentKey))))

        displays = Self.makeDisplays(["d-1", "d-2"])
        popover.onEvent?(.restoreTapped)

        XCTAssertEqual(restorer.restoreCalls, 0)
        XCTAssertEqual(notifier.deliveries.map(\.title), ["未恢复预设"])
    }

    /// Confirmed overwrite saves current layout into the selected preset, preserving name/automatic status and refreshing menus.
    func testOverwriteSubmenuItemOverwritesPresetWithCurrentLayout() throws {
        try addPreset("工作")
        let home = try addPreset("家")
        let coordinator = makeCoordinator(overwriteConfirm: [true])
        let targets = try XCTUnwrap(try XCTUnwrap(item(coordinator.makeReadyMenu(), "覆盖预设")).submenu)

        try click(try XCTUnwrap(targets.items.first { $0.title == "家" }))

        let stored = presetStore.topology(key: currentKey)?.presets.first { $0.id == home.id }
        XCTAssertEqual(stored?.snapshot, currentSnapshot())
        XCTAssertNotEqual(stored?.snapshot, home.snapshot)
        XCTAssertEqual(stored?.name, "家")
        XCTAssertEqual(stored?.isAuto, false)
        XCTAssertGreaterThanOrEqual(refreshCalls, 1, "Refresh menus after overwrite")
        XCTAssertEqual(restorer.restoreCalls, 0, "Overwrite must not trigger Restore")
    }

    /// Disable overwrite during Restore, matching Save admission.
    func testOverwriteSubmenuDisabledWhileRestoring() throws {
        try addPreset("工作")
        let coordinator = makeCoordinator()
        restoring = true

        XCTAssertEqual(try XCTUnwrap(item(coordinator.makeReadyMenu(), "覆盖预设")).isEnabled, false)
    }

    /// Collected degraded layers appear in the completion notice.
    func testRestoreNoticeIncludesDegradeAppendix() throws {
        try addPreset("工作")
        let collector = DegradeCollectingLog(inner: nil)
        collector.write("[degrade] layer=L2 reason=no-op detail=x")
        let coordinator = makeCoordinator(degradeCollector: collector)

        try click(try restoreItem(coordinator.makeReadyMenu(), "工作（自动）"))

        XCTAssertEqual(notifier.deliveries.first?.body,
                       "恢复完成：12 窗口归位、1 跳过、0 失败；本次无法使用的功能：桌面归属（已恢复位置和大小）")
    }

    /// Screen event → debounce → stability → Auto Restore uses the same pipeline.
    func testScreenParametersChangeDrivesAutoRestoreAndNotice() throws {
        let coordinator = makeCoordinator()
        displays = Self.makeDisplays(["d-1", "d-2", "d-3", "d-4"])  // Connect a display whose topology has an Auto Preset.
        try addPreset("工作")
        coordinator.screenParametersDidChange()

        scheduler.fireAll()  // Debounce expires after 1.5 seconds.
        scheduler.fireAll()  // First stability sample.
        scheduler.fireAll()  // Second stable sample triggers Restore.

        XCTAssertEqual(restorer.restoreCalls, 1, "Restore the new topology's Auto Preset once")
        XCTAssertTrue(notifier.deliveries.isEmpty, "Auto Restore uses a popover instead of a system notification")
        guard case .notice(let notice, _)? = popover.rendered.last else { return XCTFail("Expected Auto Restore notice") }
        XCTAssertEqual(notice.headline, "已按『工作』恢复")
        XCTAssertEqual(notice.detail, "12 窗口归位、1 跳过、0 失败")
        XCTAssertEqual(refreshCalls >= 1, true, "Screen changes refresh menu state")

        // Notice Undo uses the same off-main pipeline and notification as menu Undo.
        undo.canUndoValue = true
        popover.onEvent?(.undoTapped)
        XCTAssertEqual(undo.undoCalls, 1)
        XCTAssertEqual(enqueueUsed, true)
        XCTAssertEqual(notifier.deliveries.first?.title, "撤销完成")
    }

    // MARK: - Save a new preset

    /// Capture, prompt, save to current topology, then refresh status and Restore menus.
    func testSavePresetItemRunsFlowAndRefreshesMenu() throws {
        prompt.answers = ["工作"]
        let coordinator = makeCoordinator()

        try perform(coordinator, title: "保存新预设")

        XCTAssertEqual(prompt.askedCount, 1)
        XCTAssertEqual(presetStore.topology(key: currentKey)?.presets.map(\.name), ["工作"])
        XCTAssertEqual(refreshCalls, 1, "Refresh menus after saving")
        let menu = coordinator.makeReadyMenu()
        XCTAssertEqual(titles(menu).first, "3 屏 · 1 个预设（自动：工作）")
        XCTAssertNoThrow(try restoreItem(menu, "工作（自动）"))
    }

    /// Cancelling the name dialog writes and refreshes nothing.
    func testSavePresetCancelledWritesNothing() throws {
        prompt.answers = [nil]
        let coordinator = makeCoordinator()

        try perform(coordinator, title: "保存新预设")

        XCTAssertNil(presetStore.topology(key: currentKey))
        XCTAssertEqual(refreshCalls, 0)
    }

    /// Disable Save while mirrored or restoring.
    func testSavePresetItemDisabledWhileMirroredOrRestoring() {
        let coordinator = makeCoordinator()
        XCTAssertEqual(item(coordinator.makeReadyMenu(), "保存新预设")?.isEnabled, true)

        mirrored = true
        XCTAssertEqual(item(coordinator.makeReadyMenu(), "保存新预设")?.isEnabled, false)

        mirrored = false
        restoring = true
        XCTAssertEqual(item(coordinator.makeReadyMenu(), "保存新预设")?.isEnabled, false)
    }

    // MARK: - Manage Presets opens Main Window through the injected boundary

    func testManagePresetsRoutesToInjectedOpener() throws {
        XCTAssertEqual(item(makeCoordinator().makeReadyMenu(), "管理预设…")?.isEnabled, false, "Disable when no window opener is installed")

        var opened = 0
        let coordinator = makeCoordinator(openPresetManager: { opened += 1 })
        try perform(coordinator, title: "管理预设…")
        XCTAssertEqual(opened, 1)
    }

    func testSettingsRoutesToInjectedOpener() throws {
        XCTAssertEqual(item(makeCoordinator().makeReadyMenu(), "设置")?.isEnabled, false)
        var opened = 0
        let coordinator = makeCoordinator(openSettings: { opened += 1 })
        try perform(coordinator, title: "设置")
        XCTAssertEqual(opened, 1)
    }

    func testOtherTopologyPresetsNeverEnableOrPopulateOverwriteAndRestore() throws {
        try addPreset("其他排列预设")
        let coordinator = makeCoordinator()
        displays = Self.makeDisplays(["new-display"])
        let menu = coordinator.makeReadyMenu()
        XCTAssertEqual(item(menu, "覆盖预设")?.isEnabled, false)
        XCTAssertNil(item(menu, "覆盖预设")?.submenu)
        XCTAssertEqual(item(menu, "恢复预设")?.isEnabled, false)
        XCTAssertNil(item(menu, "其他排列预设（自动）"))
        XCTAssertEqual(item(menu, "保存新预设")?.isEnabled, true)
    }

    func testStaleReadyMenuAndMainWindowActionsCannotSaveOrRestoreAfterPermissionLoss() throws {
        let work = try addPreset("工作")
        var ready = true
        let coordinator = makeCoordinator(readiness: { ready }, overwriteConfirm: [true])
        let menu = coordinator.makeReadyMenu()
        let restore = try restoreItem(menu, "工作（自动）")
        let save = try XCTUnwrap(item(menu, "保存新预设"))
        let overwrite = try XCTUnwrap(item(menu, "覆盖预设")?.submenu?.items.first)
        ready = false
        try click(save)
        try click(overwrite)
        try click(restore)
        coordinator.saveCurrentLayout()
        coordinator.restorePreset(id: work.id, topologyKey: currentKey)
        XCTAssertEqual(prompt.askedCount, 0)
        XCTAssertEqual(restorer.restoreCalls, 0)
        XCTAssertEqual(presetStore.topology(key: currentKey)?.presets, [work])
        XCTAssertFalse(coordinator.menuContent().canSavePreset)
        XCTAssertFalse(coordinator.menuContent().canOverwritePreset)
        XCTAssertEqual(notifier.deliveries.last?.body, "权限未齐备，不能恢复预设")
        ready = true
        coordinator.restorePreset(id: work.id, topologyKey: currentKey)
        XCTAssertEqual(restorer.restoreCalls, 1)
    }

    // MARK: - Undo counts and Two-stage Undo notifications

    /// Undo uses the injected executor rather than blocking the caller thread.
    func testUndoRunsViaRestoreEnqueue() throws {
        undo.canUndoValue = true
        let coordinator = makeCoordinator()

        try perform(coordinator, title: "撤销上次恢复")

        XCTAssertEqual(enqueueUsed, true, "Undo must use the injected off-main executor")
        XCTAssertEqual(notifier.deliveries.count, 1, "Deliver the completion notification")
    }

    func testUndoOldCallbackDoesNotEnqueueAfterPermissionLossAndRecovers() throws {
        undo.canUndoValue = true
        var ready = true
        let coordinator = makeCoordinator(readiness: { ready })
        let old = coordinator.menuContent()
        ready = false
        old.onUndo()
        XCTAssertFalse(enqueueUsed)
        XCTAssertEqual(undo.undoCalls, 0)
        XCTAssertFalse(coordinator.menuContent().canUndo)
        ready = true
        XCTAssertTrue(coordinator.menuContent().canUndo)
        old.onUndo()
        XCTAssertEqual(undo.undoCalls, 1)
    }

    /// Unavailable Undo disables the menu item and never invokes the engine.
    func testUndoItemDisabledWhenCanUndoFalse() throws {
        undo.canUndoValue = false
        let menuItem = item(makeCoordinator().makeReadyMenu(), "撤销上次恢复")
        XCTAssertEqual(menuItem?.isEnabled, false)
        XCTAssertNil(menuItem?.action)
        XCTAssertEqual(undo.undoCalls, 0)
    }

    // MARK: - Presentation and production weak-refresh routing; actual-device assembly acceptance remains separate

    private final class NoManagerDialogs: PresetManagerDialogs, PresetOverwriteConfirming {
        func promptRename(currentName: String, message: String?) -> String? { nil }
        func promptAlias(currentAlias: String?, placeholder: String) -> String? { nil }
        func confirmDelete(presetName: String) -> Bool { false }
        func showError(_ message: String) { XCTFail(message) }
        func confirmOverwrite(presetName: String) -> Bool { false }
    }

    private final class StatusSpy: StatusPresenting {
        var menu: NSMenu?
        func setShowsNotReadyBadge(_ visible: Bool) {}
        func set(menu: NSMenu) { self.menu = menu }
    }

    private struct PresentationFixture {
        let menu: MenuRestoreCoordinator
        let window: MainWindowController
        let gate: NotReadyGateCoordinator
        let links: WeakCoordinatorBox
        let undo: LastRestoreUndo
        let status: StatusSpy
    }

    private func makePresentationFixture() -> PresentationFixture {
        let links = WeakCoordinatorBox()
        let monitor = PermissionMonitor(accessibilityProbe: { true }, screenCaptureProbe: { true }, titleSampler: { [] })
        monitor.checkNow()
        let shared = LastRestoreUndo(performer: undo, readiness: { monitor.status.isReady }, enqueue: { $0() },
                                     notifier: notifier, refresh: { links.refreshPresentations() }, localization: Localization(language: .simplifiedChinese))
        let dialogs = NoManagerDialogs()
        let overwrite = OverwritePresetFlow(
            store: presetStore,
            capture: { [unowned self] in LayoutCapture(snapshot: currentSnapshot(), topology: observedTopology) },
            availability: { .available }, confirm: dialogs, captureExecutor: { $0() }, mainExecutor: { $0() })
        let presets = PresetManagerModel(store: presetStore, topologyProvider: { [unowned self] in observedTopology },
                                         overwrite: overwrite, restore: { _, _ in }, dialogs: dialogs)
        let preferenceDomain = "test.winductor.menu-model.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: preferenceDomain) }
        let model = MainWindowModel(presets: presets, permissionStatus: monitor.status, undo: shared,
                                    loginItem: TestLoginItem(), openPermissionGuide: {},
                                    presetsFolder: presetStore.directory, logsFolder: presetStore.directory,
                                    openFolder: { _ in }, refreshPresentations: { links.refreshPresentations() },
                                    localization: Localization(language: .simplifiedChinese),
                                    languageSettings: LanguageSettings(store: LanguagePreferenceStore(defaults: UserDefaults(suiteName: preferenceDomain)!), startupPreference: .system))
        let window = MainWindowController(model: model, settleDelay: 0) { window in
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.orderFront(nil)
        }
        let menu = makeCoordinator(openSettings: { window.showGeneral() }, sharedUndo: shared,
                                   refresh: { links.refreshPresentations() })
        let status = StatusSpy()
        let gate = NotReadyGateCoordinator(monitor: monitor, statusItem: status, makeReadyMenu: { menu.makeReadyMenu() })
        links.coordinator = menu
        links.mainWindow = window
        links.gate = gate
        return PresentationFixture(menu: menu, window: window, gate: gate, links: links, undo: shared, status: status)
    }

    func testThreeUndoEntrypointsRefreshMenuAndVisibleMainWindowThroughProductionRoute() throws {
        let preset = try addPreset("工作")
        undo.canUndoValue = true
        let fixture = makePresentationFixture()
        fixture.window.show()
        defer { fixture.window.window?.close() }
        fixture.links.refreshPresentations()
        XCTAssertTrue(fixture.window.model.general.canUndo)
        let probes = capabilityReads
        fixture.window.model.reload()
        fixture.window.model.openPresetsFolder()
        fixture.window.model.openLogsFolder()
        XCTAssertEqual(capabilityReads, probes, "General-page reads and folder actions do not rebuild menus")

        undo.onUndo = { [unowned self] in undo.canUndoValue = false }
        try click(try XCTUnwrap(fixture.status.menu?.item(withTitle: "撤销上次恢复")))
        XCTAssertFalse(fixture.window.model.general.canUndo)
        XCTAssertEqual(fixture.status.menu?.item(withTitle: "撤销上次恢复")?.isEnabled, false)
        XCTAssertEqual(undo.undoCalls, 1)

        undo.canUndoValue = true
        fixture.links.refreshPresentations()
        fixture.window.model.undoLastRestore()
        XCTAssertFalse(fixture.window.model.general.canUndo)
        XCTAssertEqual(fixture.status.menu?.item(withTitle: "撤销上次恢复")?.isEnabled, false)
        XCTAssertEqual(undo.undoCalls, 2)

        undo.canUndoValue = true
        fixture.menu.handle(outcome: .autoRestored(AutoRestoredOutcome(
            topologyKey: currentKey, presetID: preset.id, presetName: preset.name,
            notice: RestoreCompletionNotice(trigger: .auto, okCount: 3, skipCount: 0, failCount: 0,
                                            degradedLayerNames: [], failureDetail: nil), hasOtherPresets: false)))
        popover.onEvent?(.undoTapped)
        XCTAssertEqual(undo.undoCalls, 3)
        XCTAssertEqual(popover.rendered.last, .hidden)
        XCTAssertFalse(fixture.window.model.general.canUndo)
        XCTAssertEqual(fixture.status.menu?.item(withTitle: "撤销上次恢复")?.isEnabled, false)
        XCTAssertEqual(notifier.deliveries.count, 3)
    }

    func testOldMenuCallbackAndWeakRefreshRouteDoNotRetainPresentationsOrUndo() {
        undo.canUndoValue = true
        weak var weakWindow: MainWindowController?
        weak var weakMenu: MenuRestoreCoordinator?
        weak var weakUndo: LastRestoreUndo?
        weak var weakGate: NotReadyGateCoordinator?
        var oldCallback: (() -> Void)?
        autoreleasepool {
            let fixture = makePresentationFixture()
            weakWindow = fixture.window
            weakMenu = fixture.menu
            weakUndo = fixture.undo
            weakGate = fixture.gate
            oldCallback = fixture.menu.menuContent().onUndo
        }
        XCTAssertNil(weakWindow)
        XCTAssertNil(weakMenu)
        XCTAssertNil(weakUndo)
        XCTAssertNil(weakGate)
        oldCallback?()
        XCTAssertEqual(undo.undoCalls, 0)
    }

    // MARK: - Notifications and capability status

    /// Prompt outcomes render a popover; Restore invokes shared manual execution, and dismissal hides it.
    func testOutcomeBridgeShowsPromptRestoresAndDismisses() throws {
        let coordinator = makeCoordinator()
        try addPreset("工作")
        let topology = try XCTUnwrap(presetStore.topology(key: currentKey))

        coordinator.handle(outcome: .promptNeeded(topology))
        guard case .prompt(let content)? = popover.rendered.last else { return XCTFail("Expected Restore Prompt") }
        XCTAssertEqual(content.selected?.name, "工作")
        XCTAssertTrue(notifier.deliveries.isEmpty)

        popover.onEvent?(.restoreTapped)
        XCTAssertEqual(restorer.restoreCalls, 1)
        XCTAssertEqual(notifier.deliveries.first?.title, "恢复完成")

        coordinator.handle(outcome: .promptNeeded(topology))
        coordinator.handle(outcome: .dismissPrompt)
        XCTAssertEqual(popover.rendered.last, .hidden)
    }

    /// Capability probe results control degradation wording.
    func testCapabilityLineFollowsProbeResult() throws {
        capabilityLayers[0] = CapabilityLayerStatus(layerNumber: 2, displayName: "Space 归属", available: false)
        let coordinator = makeCoordinator()
        XCTAssertNotNil(item(coordinator.makeReadyMenu(), "能力状态：以下恢复层不可用：桌面归属（详见日志）"))

        capabilityLayers[0] = CapabilityLayerStatus(layerNumber: 2, displayName: "Space 归属", available: true)
        XCTAssertNotNil(item(coordinator.makeReadyMenu(), "能力状态：全部可用"))
    }
}
