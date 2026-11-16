import Foundation
import Localization
import XCTest
@testable import MenubarKit

// Public MainWindowState.make and GeneralPageState.make derive sidebar groups, selection, About totals,
// permission status, captions and action availability from explicit inputs (ui-refactor
// §5.1/§5.2/§5.5/§5.6).
final class MainWindowStateTests: XCTestCase {
    func testSidebarUsesSelectedLanguageAndPreservesArrangementAliases() {
        for (language, label, stats) in [(Language.english, "Current Arrangement", "1 arrangement · 2 presets"),
                                         (.simplifiedChinese, "当前排列", "1 个屏幕排列 · 2 个预设"),
                                         (.traditionalChinese, "目前排列", "1 個螢幕排列 · 2 個預設組合")] {
            let state = MainWindowState.make(entries: [office], requested: nil, isReady: true,
                                             localization: Localization(language: language))
            XCTAssertEqual(state.sections.first?.title, label)
            XCTAssertEqual(state.sections.first?.rows.first?.title, office.title)
            XCTAssertEqual(state.aboutStatsText, stats)
        }
    }

    private let office = TopologyListEntry(key: "office", title: "内置 + DELL U2723QE ×2",
                                           isCurrent: true, displayCount: 3, presetCount: 2)
    private let home = TopologyListEntry(key: "home", title: "家里",
                                         isCurrent: false, displayCount: 2, presetCount: 3)
    private let laptop = TopologyListEntry(key: "laptop", title: "内置视网膜显示器",
                                           isCurrent: false, displayCount: 1, presetCount: 1)

    // MARK: Sidebar groups

    /// Current Arrangement, ordered Other Arrangements, then App with General/About.
    func testSidebarGroupsCurrentOthersAndApp() {
        let state = MainWindowState.make(entries: [office, home, laptop], requested: nil, isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))

        XCTAssertEqual(state.sections.map(\.kind), [.current, .others, .app])
        XCTAssertEqual(state.sections.map(\.title), ["当前排列", "其他排列", "应用"])
        XCTAssertEqual(state.sections[0].rows.map(\.page), [.topology("office")])
        XCTAssertEqual(state.sections[1].rows.map(\.page), [.topology("home"), .topology("laptop")])
        XCTAssertEqual(state.sections[2].rows.map(\.page), [.general, .about])
        XCTAssertEqual(state.sections[2].rows.map(\.title), ["通用", "关于"])
    }

    /// Hide Other Arrangements when empty.
    func testOthersGroupHiddenWhenEmpty() {
        let state = MainWindowState.make(entries: [office], requested: nil, isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))

        XCTAssertEqual(state.sections.map(\.kind), [.current, .app])
    }

    /// Mirroring/no displays omits Current Arrangement; no topologies leaves only App.
    func testCurrentGroupHiddenWithoutCurrentTopology() {
        let mirrored = MainWindowState.make(entries: [home], requested: nil, isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
        XCTAssertEqual(mirrored.sections.map(\.kind), [.others, .app])

        let none = MainWindowState.make(entries: [], requested: nil, isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
        XCTAssertEqual(none.sections.map(\.kind), [.app])
    }

    /// Preserve derived topology titles. Use macbook/rectangle.on.rectangle for displays, gearshape for
    /// General and info.circle for About.
    func testRowTitlesAndSymbols() {
        let state = MainWindowState.make(entries: [office, laptop], requested: nil, isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
        let rows = state.sections.flatMap(\.rows)

        XCTAssertEqual(rows.map(\.title), ["内置 + DELL U2723QE ×2", "内置视网膜显示器", "通用", "关于"])
        XCTAssertEqual(rows.map(\.symbolName), ["rectangle.on.rectangle", "macbook", "gearshape", "info.circle"])
    }

    // MARK: Selection

    /// Prefer current topology by default.
    func testDefaultSelectionIsCurrentTopology() {
        let state = MainWindowState.make(entries: [home, office, laptop].sorted { $0.isCurrent && !$1.isCurrent },
                                         requested: nil, isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))

        XCTAssertEqual(state.selection, .topology("office"))
    }

    /// Without current topology, use first entry; without any topology, use General.
    func testDefaultSelectionFallsBack() {
        XCTAssertEqual(MainWindowState.make(entries: [home, laptop], requested: nil, isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))).selection,
                       .topology("home"))
        XCTAssertEqual(MainWindowState.make(entries: [], requested: nil, isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))).selection, .general)
    }

    /// General/About requests are always valid. Missing requested topology falls back to current.
    func testRequestedPageIsHonouredWhileValid() {
        let entries = [office, home]
        XCTAssertEqual(MainWindowState.make(entries: entries, requested: .about, isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))).selection, .about)
        XCTAssertEqual(MainWindowState.make(entries: entries, requested: .general, isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))).selection, .general)
        XCTAssertEqual(MainWindowState.make(entries: entries, requested: .topology("home"), isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))).selection,
                       .topology("home"))
        XCTAssertEqual(MainWindowState.make(entries: entries, requested: .topology("gone"), isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))).selection,
                       .topology("office"), "拓扑消失回落当前拓扑")
    }

    // MARK: Status dots

    /// Only General shows a dot when not ready; no dots when ready.
    func testNotReadyShowsStatusDotOnGeneralOnly() {
        let notReady = MainWindowState.make(entries: [office, home], requested: nil, isReady: false, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
        let dotted = notReady.sections.flatMap(\.rows).filter(\.showsStatusDot).map(\.page)
        XCTAssertEqual(dotted, [.general])

        let ready = MainWindowState.make(entries: [office, home], requested: nil, isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
        XCTAssertTrue(ready.sections.flatMap(\.rows).allSatisfy { !$0.showsStatusDot })
    }

    // MARK: About statistics

    /// Arrangement count equals sidebar topology count; preset count is the total across entries.
    func testAboutStatsText() {
        XCTAssertEqual(MainWindowState.make(entries: [office, home, laptop], requested: nil, isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))).aboutStatsText,
                       "3 个屏幕排列 · 6 个预设")
        XCTAssertEqual(MainWindowState.make(entries: [], requested: nil, isReady: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))).aboutStatsText,
                       "0 个屏幕排列 · 0 个预设")
    }

    // MARK: General page

    /// Permission dots follow current status, treating pending Screen Recording reconfirmation as not
    /// granted; caption follows readiness.
    func testGeneralPagePermissionDotsAndCaption() {
        let ready = GeneralPageState.make(status: status(ax: true, sc: true), loginLaunchChecked: true, canUndo: false,
                                          presetsFolder: folder("presets"), logsFolder: folder("logs"), localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
        XCTAssertTrue(ready.accessibilityGranted)
        XCTAssertTrue(ready.screenCaptureGranted)
        XCTAssertEqual(ready.permissionCaption, "两项权限已就绪。Winductor 只在本机读取和移动窗口，不上传任何数据。")
        XCTAssertTrue(ready.loginLaunchChecked)
        XCTAssertFalse(ready.canUndo)

        let missing = GeneralPageState.make(status: status(ax: true, sc: false), loginLaunchChecked: false, canUndo: true,
                                            presetsFolder: folder("presets"), logsFolder: folder("logs"), localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
        XCTAssertTrue(missing.accessibilityGranted)
        XCTAssertFalse(missing.screenCaptureGranted)
        XCTAssertEqual(missing.permissionCaption, "缺少权限时无法保存或恢复布局。打开授权引导按步骤开启。")
        XCTAssertTrue(missing.canUndo)

        let reconfirm = GeneralPageState.make(status: status(ax: true, sc: true, reconfirm: true),
                                              loginLaunchChecked: false, canUndo: false,
                                              presetsFolder: folder("presets"), logsFolder: folder("logs"), localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
        XCTAssertFalse(reconfirm.screenCaptureGranted, "Pending reconfirmation displays Screen Recording as not granted")
        XCTAssertEqual(reconfirm.permissionCaption, "缺少权限时无法保存或恢复布局。打开授权引导按步骤开启。")
    }

    /// Pane names match permission guidance and system version, including the macOS 27 Accessibility rename.
    func testGeneralPagePermissionNamesFollowSystemVersion() {
        func make(_ major: Int) -> GeneralPageState {
            GeneralPageState.make(status: status(ax: true, sc: true), loginLaunchChecked: false, canUndo: false,
                                  presetsFolder: folder("presets"), logsFolder: folder("logs"),
                                  paneNames: .forSystem(OperatingSystemVersion(majorVersion: major, minorVersion: 0,
                                                                               patchVersion: 0), preferredLanguages: ["zh-Hans"]), localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
        }
        XCTAssertEqual(make(15).accessibilityName, "辅助功能")
        XCTAssertEqual(make(15).screenCaptureName, "录屏与系统录音")
        XCTAssertEqual(make(27).accessibilityName, "设备控制和数据访问")
        XCTAssertEqual(make(27).screenCaptureName, "录屏与系统录音")
    }

    /// Permission tooltip wording matches guidance and glossary terminology.
    func testPermissionDotHelp() {
        XCTAssertEqual(GeneralPageState.permissionDotHelp(granted: true, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))), "已授权")
        XCTAssertEqual(GeneralPageState.permissionDotHelp(granted: false, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))), "待授权")
    }

    /// Shared-parent data directories use one parent path; abbreviate home as ~.
    func testGeneralPageDataCaptionAbbreviatesHome() {
        let state = GeneralPageState.make(status: status(ax: true, sc: true), loginLaunchChecked: false, canUndo: false,
                                          presetsFolder: folder("presets"), logsFolder: folder("logs"), localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
        XCTAssertEqual(state.dataCaption, "预设与日志保存在 ~/Library/Application Support/Winductor。")

        let split = GeneralPageState.make(status: status(ax: true, sc: true), loginLaunchChecked: false, canUndo: false,
                                          presetsFolder: URL(fileURLWithPath: "/tmp/a/presets"),
                                          logsFolder: URL(fileURLWithPath: "/tmp/b/logs"), localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))
        XCTAssertEqual(split.dataCaption, "预设保存在 /tmp/a/presets，日志保存在 /tmp/b/logs。")
    }

    // MARK: Helpers

    private func status(ax: Bool, sc: Bool, reconfirm: Bool = false) -> PermissionMonitor.Status {
        PermissionMonitor.Status(accessibilityGranted: ax, screenCaptureGranted: sc, screenCaptureNeedsReconfirm: reconfirm)
    }

    private func folder(_ name: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Winductor/\(name)", isDirectory: true)
    }
}
