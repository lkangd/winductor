import Localization
import CoreGraphics
import Core
import RestoreEngine
import XCTest
@testable import MenubarKit

// Popover coordinator tests observe rendered presentations, Restore/Undo effects, and expiry scheduling through public outcomes and renderer events, using a temporary real PresetStore.
final class RestorePopoverCoordinatorTests: XCTestCase {
    private final class FakeRenderer: RestorePopoverRendering {
        var onEvent: ((RestorePopoverEvent) -> Void)?
        private(set) var rendered: [RestorePopoverPresentation] = []
        var last: RestorePopoverPresentation? { rendered.last }
        func render(_ presentation: RestorePopoverPresentation) { rendered.append(presentation) }
    }

    private var root: URL!
    private var store: PresetStore!
    private var renderer: FakeRenderer!
    private var restored: [(id: String, key: String)] = []
    /// Injected manual admission response; nil means accepted.
    private var restoreRejection: ManualRestoreRejection?
    private var undoCalls = 0
    private var scheduled: [(delay: TimeInterval, fire: () -> Void)] = []
    private var liveSpaces: [SpaceEntry]?

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("winductor-popover-\(UUID().uuidString)")
        store = PresetStore(directory: root)
        renderer = FakeRenderer()
        restored = []
        restoreRejection = nil
        undoCalls = 0
        scheduled = []
        liveSpaces = nil
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private let screen = "S-UUID"

    private var observed: ObservedTopology {
        ObservedTopology(screens: [TopologyScreen(uuid: screen, name: "DELL",
                                                  frame: CGRect(x: 0, y: 0, width: 1000, height: 800),
                                                  pixelWidth: 2000, pixelHeight: 1600, rotation: 0, isMirrored: false)])
    }

    /// Save a preset with the specified desktop count and one window.
    @discardableResult
    private func save(_ name: String, userSpaces: Int = 1) throws -> Preset {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [TopologyDisplay(uuid: screen, localizedName: "DELL",
                                       frame: SnapshotDisplayFrame(x: 0, y: 0, w: 1000, h: 800), orientation: 0)],
            spaces: (1...userSpaces).map {
                SnapshotSpace(displayUUID: screen, index: $0, kind: .user, fullscreenAppBundleID: nil)
            },
            windows: [SnapshotWindow(bundleID: "com.apple.Terminal", title: "", siblingIndex: 0, displayUUID: screen,
                                     spaceIndex: 1, x: 0, y: 0, w: 1, h: 1, minimized: false)])
        return try store.addPreset(name: name, snapshot: snapshot, topology: observed)
    }

    private var topology: PresetTopology { store.topology(key: observed.identity.key)! }

    private func makeCoordinator() -> RestorePopoverCoordinator {
        RestorePopoverCoordinator(
            renderer: renderer, presets: store,
            currentSpaces: { [unowned self] in self.liveSpaces },
            restorePreset: { [unowned self] id, key in
                self.restored.append((id, key))
                return self.restoreRejection
            },
            undo: { [unowned self] in self.undoCalls += 1 },
            scheduleAfter: { [unowned self] delay, fire in self.scheduled.append((delay, fire)) }, localization: Localization(language: .simplifiedChinese))
    }

    // MARK: - Restore Prompt

    /// Prompt evaluation uses live Space shortages; Restore uses the selected preset and dismisses the prompt.
    func testPromptOutcomeRendersPromptAndRestoreRunsSelectedPreset() throws {
        try save("工作", userSpaces: 2)
        let latest = try save("演示", userSpaces: 2)
        liveSpaces = [SpaceEntry(spaceID: 1, displayUUID: screen, index: 1, kind: SpaceKind.user)]
        let coordinator = makeCoordinator()

        coordinator.handle(outcome: .promptNeeded(topology))

        guard case .prompt(let content)? = renderer.last else { return XCTFail("Expected rendered Restore Prompt") }
        XCTAssertEqual(content.selectedPresetID, latest.id, "Default to latest saved when never restored")
        XCTAssertEqual(content.selected?.shortageLines, ["屏幕「DELL」当前比预设少 1 个桌面，多出的窗口将合并"])

        renderer.onEvent?(.restoreTapped)
        XCTAssertEqual(restored.map(\.id), [latest.id])
        XCTAssertEqual(restored.map(\.key), [observed.identity.key])
        XCTAssertEqual(renderer.last, .hidden)
    }

    /// Absent presets, mirroring, or Not Ready dismiss the prompt.
    func testDismissOutcomeCollapsesOpenPrompt() throws {
        try save("工作")
        let coordinator = makeCoordinator()
        coordinator.handle(outcome: .promptNeeded(topology))

        coordinator.handle(outcome: .dismissPrompt)

        XCTAssertEqual(renderer.last, .hidden)
    }

    /// Busy rejection reopens the same selection so the user can retry.
    func testRestoreRejectedWhileRestoringReshowsPromptWithSelection() throws {
        let work = try save("工作")
        try save("演示")
        let coordinator = makeCoordinator()
        coordinator.handle(outcome: .promptNeeded(topology))
        renderer.onEvent?(.select(presetID: work.id))
        restoreRejection = .restoreInProgress

        renderer.onEvent?(.restoreTapped)

        guard case .prompt(let content)? = renderer.last else { return XCTFail("Reopen the prompt after busy rejection") }
        XCTAssertEqual(content.selectedPresetID, work.id)
    }

    /// Topology-change rejection never reopens stale content.
    func testRestoreRejectedForStaleTopologyStaysHidden() throws {
        try save("工作")
        let coordinator = makeCoordinator()
        coordinator.handle(outcome: .promptNeeded(topology))
        restoreRejection = .topologyChanged

        renderer.onEvent?(.restoreTapped)

        XCTAssertEqual(renderer.last, .hidden)
    }

    /// A topology change immediately invalidates the old prompt and its later Restore click.
    func testTopologyChangingCollapsesStalePromptAndDisablesRestore() throws {
        try save("工作")
        let coordinator = makeCoordinator()
        coordinator.handle(outcome: .promptNeeded(topology))

        coordinator.handle(outcome: .topologyChanging)
        renderer.onEvent?(.restoreTapped)

        XCTAssertEqual(renderer.last, .hidden)
        XCTAssertTrue(restored.isEmpty, "Old-topology prompts must not remain actionable")
    }

    // MARK: - Auto Restore notice

    private func autoRestored(_ preset: Preset, hasOtherPresets: Bool) -> TriggerOutcome {
        .autoRestored(AutoRestoredOutcome(
            topologyKey: observed.identity.key, presetID: preset.id, presetName: preset.name,
            notice: RestoreCompletionNotice(trigger: .auto, okCount: 3, skipCount: 0, failCount: 0,
                                            degradedLayerNames: [], failureDetail: nil),
            hasOtherPresets: hasOtherPresets))
    }

    /// Notices expire after their display interval; Undo invokes the injected pipeline.
    func testNoticeAutoDismissesAndUndoRunsUndoPipeline() throws {
        let work = try save("工作")
        let coordinator = makeCoordinator()

        coordinator.handle(outcome: autoRestored(work, hasOtherPresets: false))
        guard case .notice(let notice, _)? = renderer.last else { return XCTFail("Expected Auto Restore notice") }
        XCTAssertEqual(notice.headline, "已按『工作』恢复")
        XCTAssertEqual(scheduled.map(\.delay), [RestorePopoverCoordinator.noticeDuration])
        scheduled.first?.fire()
        XCTAssertEqual(renderer.last, .hidden)

        coordinator.handle(outcome: autoRestored(work, hasOtherPresets: false))
        renderer.onEvent?(.undoTapped)
        XCTAssertEqual(undoCalls, 1)
        XCTAssertEqual(renderer.last, .hidden)
    }

    /// Choose Another Preset opens current presets with the last-restored selection; old notice expiry no longer applies.
    func testSwitchPresetOpensPromptForTopology() throws {
        let work = try save("工作")
        try save("演示")
        try store.recordRestored(presetID: work.id, topologyKey: observed.identity.key)
        let coordinator = makeCoordinator()
        coordinator.handle(outcome: autoRestored(work, hasOtherPresets: true))

        renderer.onEvent?(.switchPresetTapped)

        guard case .prompt(let content)? = renderer.last else { return XCTFail("Expected replacement Restore Prompt") }
        XCTAssertEqual(content.options.map(\.name), ["工作", "演示"])
        XCTAssertEqual(content.selectedPresetID, work.id)
        scheduled.first?.fire()
        XCTAssertEqual(renderer.last, .prompt(content), "Old notice expiry must not dismiss the prompt")
    }
}
