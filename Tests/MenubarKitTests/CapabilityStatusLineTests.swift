import XCTest
import Localization
@testable import MenubarKit

// Capability status text (ticket 19, spec §8.5), determined by startup probing.
// Seam: CapabilityStatusLine.title(for:) maps layer availability to the visible menu title.
// Independent spec expectations cover all available and unavailable Space/minimized-window restoration layers.
final class CapabilityStatusLineTests: XCTestCase {
    func testCapabilitySummaryUsesTheRequestedLanguageForLayerNames() {
        let expected: [(Language, String)] = [
            (.english, "Unavailable restore capabilities: Desktop membership, Minimized windows (see logs)"),
            (.simplifiedChinese, "能力状态：以下恢复层不可用：桌面归属、最小化窗口归位（详见日志）"),
            (.traditionalChinese, "功能狀態：以下還原功能無法使用：桌面歸屬、最小化視窗還原（詳見記錄）")
        ]
        let layers = [CapabilityLayerStatus(layerNumber: 2, displayName: "stale presentation", available: false),
                      CapabilityLayerStatus(layerNumber: 3, displayName: "ignored", available: true),
                      CapabilityLayerStatus(layerNumber: 4, displayName: "stale presentation", available: false)]
        for (language, title) in expected {
            XCTAssertEqual(CapabilityStatusLine.title(for: layers, localization: Localization(language: language)), title)
        }
    }
    private func layer(_ number: Int, available: Bool) -> CapabilityLayerStatus {
        CapabilityLayerStatus(layerNumber: number, displayName: CapabilityLayerStatus.name(forLayerNumber: number, localization: Localization(language: .simplifiedChinese)), available: available)
    }

    /// All layers available (spec §8.2).
    func testAllAvailableShowsVerbatimReady() {
        let layers = [layer(2, available: true), layer(3, available: true), layer(4, available: true)]
        XCTAssertEqual(CapabilityStatusLine.title(for: layers, localization: Localization(language: .simplifiedChinese)), "能力状态：全部可用")
    }

    /// List unavailable L2 and L4 in order, excluding available L3 (spec §8.5).
    func testDegradedListsUnavailableLayersVerbatim() {
        let layers = [layer(2, available: false), layer(3, available: true), layer(4, available: false)]
        XCTAssertEqual(CapabilityStatusLine.title(for: layers, localization: Localization(language: .simplifiedChinese)),
                       "能力状态：以下恢复层不可用：桌面归属、最小化窗口归位（详见日志）")
    }

    /// Single degraded layer, commonly the L2 bridge.
    func testSingleDegradedLayer() {
        let layers = [layer(2, available: false), layer(3, available: true), layer(4, available: true)]
        XCTAssertEqual(CapabilityStatusLine.title(for: layers, localization: Localization(language: .simplifiedChinese)),
                       "能力状态：以下恢复层不可用：桌面归属（详见日志）")
    }

    /// Layer-number mapping shares vocabulary with restore notification notes (spec §8.5).
    func testLayerDisplayNames() {
        XCTAssertEqual(CapabilityLayerStatus.name(forLayerNumber: 2, localization: Localization(language: .simplifiedChinese)), "桌面归属")
        XCTAssertEqual(CapabilityLayerStatus.name(forLayerNumber: 3, localization: Localization(language: .simplifiedChinese)), "全屏状态")
        XCTAssertEqual(CapabilityLayerStatus.name(forLayerNumber: 4, localization: Localization(language: .simplifiedChinese)), "最小化窗口归位")
    }
}
