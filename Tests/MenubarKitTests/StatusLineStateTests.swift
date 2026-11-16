import XCTest
import Localization
@testable import MenubarKit

// Menu status states (display-presets 06, spec §6.1).
// Seam: public state derivation from display count, mirroring, preset count, and saved Auto Preset name.
// Expected wording uses independent literals from spec §6.1.
final class StatusLineStateTests: XCTestCase {
    func testLocalizedStatusFormatsCountsByRegionAndPreservesSavedNames() {
        let state = StatusLineState.presets(displayCount: 1234, count: 2, autoPresetName: "工作 🧭")
        let expected: [(Language, String)] = [
            (.english, "Displays: 1,234 · Presets: 2 (Auto: 工作 🧭)"),
            (.simplifiedChinese, "1,234 屏 · 2 个预设（自动：工作 🧭）"),
            (.traditionalChinese, "1,234 個螢幕 · 2 個預設組合（自動：工作 🧭）")
        ]
        for (language, title) in expected {
            XCTAssertEqual(state.title(localization: Localization(language: language, region: Locale(identifier: "en_US"))), title)
        }
    }

    /// An Auto Preset shows counts and the saved name.
    func testPresetsWithAutoShowCountAndAutoName() {
        XCTAssertEqual(StatusLineState.title(displayCount: 3, isMirrored: false, presetCount: 2, autoPresetName: "工作", localization: Localization(language: .simplifiedChinese)),
                       "3 屏 · 2 个预设（自动：工作）")
    }

    /// Presets without an Auto Preset show counts only.
    func testPresetsWithoutAutoShowCountOnly() {
        XCTAssertEqual(StatusLineState.title(displayCount: 2, isMirrored: false, presetCount: 1, autoPresetName: nil, localization: Localization(language: .simplifiedChinese)),
                       "2 屏 · 1 个预设")
    }

    /// No presets uses a count-based label for every display count, including one.
    func testNoPresetsShowsNoPresetWording() {
        XCTAssertEqual(StatusLineState.title(displayCount: 1, isMirrored: false, presetCount: 0, autoPresetName: nil, localization: Localization(language: .simplifiedChinese)),
                       "1 屏 · 无预设")
        XCTAssertEqual(StatusLineState.title(displayCount: 12, isMirrored: false, presetCount: 0, autoPresetName: nil, localization: Localization(language: .simplifiedChinese)),
                       "12 屏 · 无预设")
    }

    /// Mirroring takes priority regardless of preset records (spec §3.3).
    func testMirroredOverridesPresetState() {
        XCTAssertEqual(StatusLineState.title(displayCount: 2, isMirrored: true, presetCount: 2, autoPresetName: "工作", localization: Localization(language: .simplifiedChinese)),
                       "镜像中")
        XCTAssertEqual(StatusLineState.title(displayCount: 2, isMirrored: true, presetCount: 0, autoPresetName: nil, localization: Localization(language: .simplifiedChinese)),
                       "镜像中")
    }
}
