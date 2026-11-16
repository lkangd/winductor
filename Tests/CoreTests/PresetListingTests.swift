import CoreGraphics
import XCTest
import Localization
@testable import Core

// PresetListing.render behavior using real temporary PresetStore records and independently written expected
// output, covering current/Auto/Last Restored markers.
final class PresetListingTests: XCTestCase {
    func testDateFormatUsesRegionIndependentOfMessageLanguage() {
        let date = Date(timeIntervalSince1970: 0)
        let us = PresetDateFormat.defaultName.formatter(timeZone: utc, locale: Locale(identifier: "en_US"))
        let de = PresetDateFormat.defaultName.formatter(timeZone: utc, locale: Locale(identifier: "de_DE"))
        XCTAssertEqual(us.string(from: date).replacingOccurrences(of: "\u{202f}", with: " "), "Jan 1, 1970 at 12:00 AM")
        XCTAssertEqual(de.string(from: date), "01.01.1970, 00:00")
    }

    private var root: URL!
    private var store: PresetStore!
    private var clock: Date!
    private var nextID = 0

    private let main = "11111111-1111-1111-1111-111111111111"
    private let laptop = "22222222-2222-2222-2222-222222222222"
    private let utc = TimeZone(identifier: "UTC")!

    override func setUpWithError() throws {
        root = try makeTempDir()
        clock = Date(timeIntervalSince1970: 1_000_000)
        store = PresetStore(directory: root, now: { [unowned self] in
            self.clock = self.clock.addingTimeInterval(60)
            return self.clock
        }, makeID: { [unowned self] in
            self.nextID += 1
            return "P\(self.nextID)"
        })
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func screen(_ uuid: String, _ x: CGFloat, name: String, mirrored: Bool = false) -> TopologyScreen {
        TopologyScreen(uuid: uuid, name: name, frame: CGRect(x: x, y: 0, width: 1000, height: 800),
                       pixelWidth: 2000, pixelHeight: 1600, rotation: 0, isMirrored: mirrored)
    }
    private func dual(mirrored: Bool = false) -> ObservedTopology {
        ObservedTopology(screens: [screen(laptop, -1000, name: "内置", mirrored: mirrored),
                                   screen(main, 0, name: "DELL", mirrored: mirrored)])
    }
    private func single() -> ObservedTopology {
        ObservedTopology(screens: [screen(laptop, 0, name: "内置")])
    }
    private func snap() -> Snapshot {
        Snapshot(capturedAt: Date(timeIntervalSince1970: 0), topology: [], spaces: [], windows: [])
    }

    /// Two topologies: current has alias, Auto and Last Restored markers; the other has no current marker.
    func testListsAllTopologiesMarkingCurrentAutoAndLastRestored() throws {
        let work = try store.addPreset(name: "工作", snapshot: snap(), topology: dual())      // 13:47, Auto
        let demo = try store.addPreset(name: "演示", snapshot: snap(), topology: dual())      // 13:48
        _ = try store.addPreset(name: "单屏", snapshot: snap(), topology: single())           // 13:49, Auto
        try store.recordRestored(presetID: demo.id, topologyKey: dual().identity.key)
        try store.setAlias("办公室", topologyKey: dual().identity.key)
        XCTAssertTrue(work.isAuto)

        let dualKey = dual().identity.key, singleKey = single().identity.key
        let blocks = [
            (dualKey, """
            屏幕排列 \(dualKey)（办公室）  ← 当前
              屏幕：内置 2,000×1,600 · DELL 2,000×1,600
              · 工作  1970年1月12日 13:47  [自动]  id=P1
              · 演示  1970年1月12日 13:48  [最近恢复]  id=P2
            """),
            (singleKey, """
            屏幕排列 \(singleKey)
              屏幕：内置 2,000×1,600
              · 单屏  1970年1月12日 13:49  [自动]  id=P3
            """),
        ].sorted { $0.0 < $1.0 }.map(\.1)

        XCTAssertEqual(PresetListing.render(store.topologies(), current: dual(), timeZone: utc, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))),
                       blocks.joined(separator: "\n\n"))
    }

    /// Explain an unsaved current topology, an empty store and mirrored displays explicitly.
    func testCurrentTopologyWithoutPresetsAndMirroredAreSpelledOut() throws {
        XCTAssertEqual(PresetListing.render([], current: single(), timeZone: utc, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))),
                       "当前排列 \(single().identity.key)：无预设")

        _ = try store.addPreset(name: "工作", snapshot: snap(), topology: dual())
        let dualKey = dual().identity.key
        let dualBlock = """
        屏幕排列 \(dualKey)
          屏幕：内置 2,000×1,600 · DELL 2,000×1,600
          · 工作  1970年1月12日 13:47  [自动]  id=P1
        """
        XCTAssertEqual(PresetListing.render(store.topologies(), current: single(), timeZone: utc, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))),
                       dualBlock + "\n\n当前排列 \(single().identity.key)：无预设")
        XCTAssertEqual(PresetListing.render(store.topologies(), current: dual(mirrored: true), timeZone: utc, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN"))),
                       dualBlock + "\n\n当前：镜像中，无排列")
    }
}
