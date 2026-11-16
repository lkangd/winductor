import Localization
import AppKit
import XCTest
@testable import MenubarKit

// Thin AppKit view tests inspect visible text/buttons and invoke production target/action event forwarding.
final class RestorePopoverViewTests: XCTestCase {
    func testPromptAndNoticeActionsUseSelectedLanguageWithoutChangingEvents() {
        let cases: [(Language, String, String, String, String)] = [
            (.english, "Restore", "Ignore", "Undo", "Choose Another Preset…"),
            (.simplifiedChinese, "恢复", "忽略", "撤销", "改用其他预设…"),
            (.traditionalChinese, "還原", "忽略", "復原", "改用其他預設組合…"),
        ]
        for (language, restore, ignore, undo, other) in cases {
            events = []
            let localization = Localization(language: language)
            let view = RestorePromptView(content: prompt, localization: localization) { self.events.append($0) }
            click(restore, in: view)
            click(ignore, in: view)
            let content = AutoRestoreNoticeContent(topologyKey: "k", headline: "用戶名稱", detail: "external detail",
                showsUndo: true, showsSwitchPreset: true)
            let notice = AutoRestoreNoticeView(content: content, localization: localization) { self.events.append($0) }
            click(undo, in: notice)
            click(other, in: notice)
            XCTAssertEqual(events, [.restoreTapped, .ignoreTapped, .undoTapped, .switchPresetTapped])
            XCTAssertTrue(texts(in: notice).contains("用戶名稱"))
        }
    }

    private var events: [RestorePopoverEvent] = []

    override func setUp() { events = [] }

    private func option(_ id: String, _ name: String, summary: [String], shortage: [String] = []) -> RestorePromptOption {
        RestorePromptOption(presetID: id, name: name, summaryLines: summary, shortageLines: shortage)
    }

    private func buttons(in view: NSView) -> [NSButton] {
        view.subviews.flatMap { sub -> [NSButton] in
            (sub as? NSButton).map { [$0] } ?? buttons(in: sub)
        }
    }

    private func texts(in view: NSView) -> [String] {
        view.subviews.flatMap { sub -> [String] in
            if let label = sub as? NSTextField { return sub.isHidden ? [] : [label.stringValue] }
            return sub.isHidden ? [] : texts(in: sub)
        }
    }

    private func click(_ title: String, in view: NSView) {
        guard let button = buttons(in: view).first(where: { $0.title == title }) else {
            return XCTFail("Missing button")
        }
        button.performClick(nil)
    }

    private var prompt: RestorePromptContent {
        RestorePromptContent(topologyKey: "k", title: "家里",
                             options: [option("p1", "工作", summary: ["DELL：2 个应用 · 3 个窗口"]),
                                       option("p2", "演示", summary: ["DELL：无窗口"],
                                              shortage: ["屏幕「DELL」当前 Space 比预设少 1 个，多出的窗口将合并"])],
                             selectedPresetID: "p2")
    }

    /// Multiple presets show topology, selection, summary, and shortages; selection/Restore/Ignore forward events.
    func testPromptViewShowsSelectionDetailAndForwardsClicks() {
        let view = RestorePromptView(content: prompt, localization: Localization(language: .simplifiedChinese)) { [unowned self] in self.events.append($0) }

        XCTAssertTrue(texts(in: view).contains("家里"))
        XCTAssertTrue(texts(in: view).contains("DELL：无窗口"))
        XCTAssertTrue(texts(in: view).contains("屏幕「DELL」当前 Space 比预设少 1 个，多出的窗口将合并"))
        XCTAssertEqual(buttons(in: view).first { $0.title == "演示" }?.state, .on)

        click("工作", in: view)
        click("恢复", in: view)
        click("忽略", in: view)
        XCTAssertEqual(events, [.select(presetID: "p1"), .restoreTapped, .ignoreTapped])

        var reselected = prompt
        reselected.selectedPresetID = "p1"
        view.update(reselected)
        XCTAssertTrue(texts(in: view).contains("DELL：2 个应用 · 3 个窗口"))
        XCTAssertFalse(texts(in: view).contains("DELL：无窗口"))
    }

    /// A single preset shows its name without radio buttons.
    func testSinglePresetPromptHasNoRadio() {
        let single = RestorePromptContent(topologyKey: "k", title: "家里",
                                          options: [option("p1", "工作", summary: [])], selectedPresetID: "p1")
        let view = RestorePromptView(content: single, localization: Localization(language: .simplifiedChinese)) { _ in }

        XCTAssertNil(buttons(in: view).first { $0.title == "工作" })
        XCTAssertTrue(texts(in: view).contains("预设：工作"))
    }

    /// Notice buttons follow flags and forward Undo/alternate-preset events.
    func testNoticeViewButtonsFollowFlags() {
        let content = AutoRestoreNoticeContent(topologyKey: "k", headline: "已按『工作』恢复",
                                               detail: "3 窗口归位、0 跳过、0 失败",
                                               showsUndo: true, showsSwitchPreset: true)
        let view = AutoRestoreNoticeView(content: content, localization: Localization(language: .simplifiedChinese)) { [unowned self] in self.events.append($0) }

        XCTAssertTrue(texts(in: view).contains("已按『工作』恢复"))
        XCTAssertTrue(texts(in: view).contains("3 窗口归位、0 跳过、0 失败"))
        click("撤销", in: view)
        click("改用其他预设…", in: view)
        XCTAssertEqual(events, [.undoTapped, .switchPresetTapped])

        let bare = AutoRestoreNoticeView(content: AutoRestoreNoticeContent(
            topologyKey: "k", headline: "按『工作』恢复失败", detail: "x",
            showsUndo: false, showsSwitchPreset: false), localization: Localization(language: .simplifiedChinese)) { _ in }
        XCTAssertEqual(buttons(in: bare).map(\.title), [])
    }

    /// Degradation occupies a separate line; action buttons share equal widths.
    func testNoticeViewShowsDegradeNoteOnItsOwnLineAndEqualButtons() {
        var content = AutoRestoreNoticeContent(topologyKey: "k", headline: "已按『工作』恢复",
                                               detail: "9 窗口归位、2 跳过、1 失败",
                                               showsUndo: true, showsSwitchPreset: true)
        content.degradeNote = "本次 Space 归属层失效（几何已恢复）"
        let view = AutoRestoreNoticeView(content: content, localization: Localization(language: .simplifiedChinese)) { _ in }
        view.layoutSubtreeIfNeeded()

        XCTAssertTrue(texts(in: view).contains("9 窗口归位、2 跳过、1 失败"))
        XCTAssertTrue(texts(in: view).contains("本次 Space 归属层失效（几何已恢复）"))
        let widths = Set(buttons(in: view).map(\.frame.width))
        XCTAssertEqual(widths.count, 1, "Undo and alternate-preset buttons have equal widths")
    }
}
