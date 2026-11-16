import Localization
import Core
import RestoreEngine
import XCTest
@testable import Core  // Construct internal PresetTopology and Preset memberwise fixtures.
@testable import MenubarKit

// Pure prompt/notice content and presentation-state tests at make() and RestorePopoverState boundaries.
final class RestorePopoverModelTests: XCTestCase {
    func testPromptSummaryFollowsInjectedLanguageAndPreservesNames() throws {
        let cases: [(Language, String)] = [(.english, "DELL: 2 apps · 2 windows"),
            (.simplifiedChinese, "DELL：2 个应用 · 2 个窗口"), (.traditionalChinese, "DELL：2 個 App · 2 個視窗")]
        for (language, summary) in cases {
            let content = try XCTUnwrap(RestorePromptContent.make(
                topology: topology([preset("p1", "工作 / Demo", windows: 2)], alias: "家 / Home"),
                currentSpaces: nil, localization: Localization(language: language, region: Locale(identifier: "en_US"))))
            XCTAssertEqual(content.title, "家 / Home")
            XCTAssertEqual(content.selected?.name, "工作 / Demo")
            XCTAssertEqual(content.selected?.summaryLines, [summary])
        }
    }

    func testAutoRestoreHeadlineUsesSelectedLanguageAndPreservesPresetName() {
        let cases: [(Language, String)] = [(.english, "Restored “工作 / Demo”"),
            (.simplifiedChinese, "已按『工作 / Demo』恢复"), (.traditionalChinese, "已依「工作 / Demo」還原")]
        let outcome = AutoRestoredOutcome(topologyKey: "key", presetID: "id", presetName: "工作 / Demo",
            notice: RestoreCompletionNotice(trigger: .auto, okCount: 1, skipCount: 0, failCount: 0,
                degradedLayerNames: [], failureDetail: nil), hasOtherPresets: true)
        for (language, headline) in cases {
            let content = AutoRestoreNoticeContent.make(outcome, localization: Localization(language: language))
            XCTAssertEqual(content.headline, headline)
            XCTAssertTrue(content.showsUndo)
            XCTAssertTrue(content.showsSwitchPreset)
        }
    }

    private let screenA = "A-UUID"

    private func preset(_ id: String, _ name: String, userSpaces: Int = 1, windows: Int = 0,
                        isAuto: Bool = false) -> Preset {
        let snapshot = Snapshot(
            capturedAt: Date(timeIntervalSince1970: 0),
            topology: [TopologyDisplay(uuid: screenA, localizedName: "A",
                                       frame: SnapshotDisplayFrame(x: 0, y: 0, w: 1000, h: 800), orientation: 0)],
            spaces: (1...userSpaces).map {
                SnapshotSpace(displayUUID: screenA, index: $0, kind: .user, fullscreenAppBundleID: nil)
            },
            windows: (0..<windows).map {
                SnapshotWindow(bundleID: "app.\($0)", title: "", siblingIndex: 0, displayUUID: screenA,
                               spaceIndex: 1, x: 0, y: 0, w: 1, h: 1, minimized: false)
            })
        return Preset(id: id, name: name, savedAt: Date(timeIntervalSince1970: 0), isAuto: isAuto,
                      snapshot: snapshot)
    }

    private func topology(_ presets: [Preset], alias: String? = nil, lastRestored: String? = nil) -> PresetTopology {
        PresetTopology(key: "topo-1", canonicalDescription: "",
                       displays: [TopologyDisplayInfo(uuid: screenA, name: "DELL",
                                                      frame: SnapshotDisplayFrame(x: 0, y: 0, w: 1000, h: 800),
                                                      pixelWidth: 2000, pixelHeight: 1600, rotation: 0)],
                       alias: alias, presets: presets, lastRestoredPresetID: lastRestored)
    }

    // MARK: - Restore Prompt content

    /// Default to the last-restored existing preset, otherwise the latest saved preset, including deleted-selection fallback.
    func testPromptDefaultSelectionPrefersLastRestoredElseLatestSaved() throws {
        let presets = [preset("p1", "工作"), preset("p2", "演示"), preset("p3", "游戏")]

        XCTAssertEqual(RestorePromptContent.make(topology: topology(presets, lastRestored: "p1"),
                                                 currentSpaces: nil, localization: Localization(language: .simplifiedChinese))?.selectedPresetID, "p1")
        XCTAssertEqual(RestorePromptContent.make(topology: topology(presets), currentSpaces: nil, localization: Localization(language: .simplifiedChinese))?.selectedPresetID,
                       "p3")
        XCTAssertEqual(RestorePromptContent.make(topology: topology(presets, lastRestored: "gone"),
                                                 currentSpaces: nil, localization: Localization(language: .simplifiedChinese))?.selectedPresetID, "p3")
    }

    /// Prefer topology alias, include summary/live shortages, and omit the picker for a single preset.
    func testPromptCarriesTitleSummaryAndSpaceShortage() throws {
        let live = [SpaceEntry(spaceID: 1, displayUUID: screenA, index: 1, kind: SpaceKind.user)]
        let single = try XCTUnwrap(RestorePromptContent.make(
            topology: topology([preset("p1", "工作", userSpaces: 3, windows: 2)], alias: "家里"),
            currentSpaces: live, localization: Localization(language: .simplifiedChinese)))

        XCTAssertEqual(single.title, "家里")
        XCTAssertFalse(single.showsPicker)
        XCTAssertEqual(single.selected?.name, "工作")
        XCTAssertEqual(single.selected?.summaryLines, ["DELL：2 个应用 · 2 个窗口"])
        XCTAssertEqual(single.selected?.shortageLines, ["屏幕「DELL」当前比预设少 2 个桌面，多出的窗口将合并"])

        let multi = try XCTUnwrap(RestorePromptContent.make(
            topology: topology([preset("p1", "工作"), preset("p2", "演示")]), currentSpaces: live, localization: Localization(language: .simplifiedChinese)))
        XCTAssertEqual(multi.title, "DELL", "Without an alias, use display names")
        XCTAssertTrue(multi.showsPicker)
        XCTAssertEqual(multi.selected?.shortageLines, [])
    }

    /// No presets produces no prompt.
    func testPromptNotBuiltForTopologyWithoutPresets() {
        XCTAssertNil(RestorePromptContent.make(topology: topology([]), currentSpaces: nil, localization: Localization(language: .simplifiedChinese)))
    }

    // MARK: - Auto Restore notice content

    private func autoRestored(failure: String? = nil, degraded: [String] = [],
                              hasOtherPresets: Bool) -> AutoRestoredOutcome {
        AutoRestoredOutcome(topologyKey: "topo-1", presetID: "p1", presetName: "工作",
                            notice: RestoreCompletionNotice(trigger: .auto, okCount: 12, skipCount: 1, failCount: 0,
                                                            degradedLayerNames: degraded, failureDetail: failure),
                            hasOtherPresets: hasOtherPresets)
    }

    /// Completion presents preset name, counts, degradation, and Undo; alternate preset appears only when available.
    func testNoticeHeadlineCountsUndoAndSwitchEntry() {
        let notice = AutoRestoreNoticeContent.make(autoRestored(degraded: ["Space 归属"], hasOtherPresets: true), localization: Localization(language: .simplifiedChinese))

        XCTAssertEqual(notice.headline, "已按『工作』恢复")
        // Counts and degradation use separate lines but the same completion semantics.
        XCTAssertEqual(notice.detail, "12 窗口归位、1 跳过、0 失败")
        XCTAssertEqual(notice.degradeNote, "本次无法使用的功能：Space 归属（已恢复位置和大小）")
        XCTAssertTrue(notice.showsUndo)
        XCTAssertTrue(notice.showsSwitchPreset)

        let clean = AutoRestoreNoticeContent.make(autoRestored(hasOtherPresets: false), localization: Localization(language: .simplifiedChinese))
        XCTAssertFalse(clean.showsSwitchPreset)
        XCTAssertNil(clean.degradeNote)
    }

    /// Fullscreen apps on other displays add actionable guidance even without degraded layers.
    func testNoticeCarriesFullscreenOnOtherDisplayHint() {
        let outcome = AutoRestoredOutcome(
            topologyKey: "topo-1", presetID: "p1", presetName: "工作",
            notice: RestoreCompletionNotice(trigger: .auto, okCount: 12, skipCount: 1, failCount: 0,
                                            degradedLayerNames: [], failureDetail: nil,
                                            fullscreenOnOtherDisplayCount: 1),
            hasOtherPresets: false)
        let notice = AutoRestoreNoticeContent.make(outcome, localization: Localization(language: .simplifiedChinese))

        XCTAssertEqual(notice.detail, "12 窗口归位、1 跳过、0 失败")
        XCTAssertEqual(notice.degradeNote, "1 个全屏应用在其他屏幕上，退出全屏后可再次恢复")
    }

    /// Pipeline startup failure displays its explanation and hides Undo.
    func testNoticeForFailedAutoRestoreHasNoUndo() {
        let notice = AutoRestoreNoticeContent.make(autoRestored(failure: "无活动显示器", hasOtherPresets: true), localization: Localization(language: .simplifiedChinese))

        XCTAssertEqual(notice.headline, "按『工作』恢复失败")
        XCTAssertEqual(notice.detail, "无活动显示器")
        XCTAssertNil(notice.degradeNote)
        XCTAssertFalse(notice.showsUndo)
        XCTAssertTrue(notice.showsSwitchPreset)
    }

    // MARK: - Presentation replacement, dismissal, and expiry

    private func prompt(_ key: String = "topo-1", presets: [Preset]? = nil) -> RestorePromptContent {
        RestorePromptContent.make(topology: PresetTopology(
            key: key, canonicalDescription: "", displays: [], alias: nil,
            presets: presets ?? [preset("p1", "工作"), preset("p2", "演示")], lastRestoredPresetID: nil),
                                  currentSpaces: nil, localization: Localization(language: .simplifiedChinese))!
    }

    /// New prompts replace old prompts/notices; absent presets dismiss them.
    func testNewOutcomeReplacesAndDismissCollapses() {
        var state = RestorePopoverState()
        state.apply(.promptNeeded(prompt("topo-1")))
        state.apply(.promptNeeded(prompt("topo-2")))
        XCTAssertEqual(state.presentation, .prompt(prompt("topo-2")))

        state.apply(.dismiss)
        XCTAssertEqual(state.presentation, .hidden)

        state.apply(.autoRestored(AutoRestoreNoticeContent.make(autoRestored(hasOtherPresets: true), localization: Localization(language: .simplifiedChinese))))
        state.apply(.promptNeeded(prompt("topo-2")))
        XCTAssertEqual(state.presentation, .prompt(prompt("topo-2")), "New topology prompt replaces the notice")
    }

    /// Restore uses the current selection and dismisses; Ignore only dismisses; unknown selection IDs do nothing.
    func testPromptRestoreUsesSelectionAndIgnoreJustCollapses() {
        var state = RestorePopoverState()
        state.apply(.promptNeeded(prompt()))
        XCTAssertEqual(state.apply(.select(presetID: "p1")), [])
        state.apply(.select(presetID: "nope"))

        XCTAssertEqual(state.apply(.restoreTapped), [.restore(presetID: "p1", topologyKey: "topo-1")])
        XCTAssertEqual(state.presentation, .hidden)
        XCTAssertEqual(state.apply(.restoreTapped), [], "Repeated clicks after dismissal do not restore")

        state.apply(.promptNeeded(prompt()))
        XCTAssertEqual(state.apply(.ignoreTapped), [])
        XCTAssertEqual(state.presentation, .hidden)
    }

    /// Schedule notice expiry by generation so an older expiry cannot hide newer content.
    func testNoticeExpiresOnlyForItsOwnGeneration() {
        var state = RestorePopoverState()
        let notice = AutoRestoreNoticeContent.make(autoRestored(hasOtherPresets: true), localization: Localization(language: .simplifiedChinese))
        XCTAssertEqual(state.apply(.autoRestored(notice)), [.scheduleNoticeExpiry(generation: 1)])
        XCTAssertEqual(state.apply(.autoRestored(notice)), [.scheduleNoticeExpiry(generation: 2)])

        state.apply(.noticeExpired(generation: 1))
        XCTAssertEqual(state.presentation, .notice(notice, generation: 2))
        state.apply(.noticeExpired(generation: 2))
        XCTAssertEqual(state.presentation, .hidden)

        state.apply(.promptNeeded(prompt()))
        state.apply(.noticeExpired(generation: 2))
        XCTAssertEqual(state.presentation, .prompt(prompt()), "Restore Prompts do not expire with notices")
    }

    /// Undo invokes its pipeline and dismisses; alternate preset asks the coordinator to open a prompt.
    func testNoticeUndoAndSwitchPresetEffects() {
        var state = RestorePopoverState()
        state.apply(.autoRestored(AutoRestoreNoticeContent.make(autoRestored(hasOtherPresets: true), localization: Localization(language: .simplifiedChinese))))
        XCTAssertEqual(state.apply(.switchPresetTapped), [.openPrompt(topologyKey: "topo-1")])

        state.apply(.autoRestored(AutoRestoreNoticeContent.make(autoRestored(hasOtherPresets: true), localization: Localization(language: .simplifiedChinese))))
        XCTAssertEqual(state.apply(.undoTapped), [.undo])
        XCTAssertEqual(state.presentation, .hidden)
        XCTAssertEqual(state.apply(.undoTapped), [], "Repeated clicks after dismissal do not undo")

        state.apply(.autoRestored(AutoRestoreNoticeContent.make(autoRestored(failure: "x", hasOtherPresets: false), localization: Localization(language: .simplifiedChinese))))
        XCTAssertEqual(state.apply(.undoTapped), [], "Failure notices offer no Undo")
        XCTAssertEqual(state.apply(.switchPresetTapped), [], "No alternate preset means no switch action")
    }
}
