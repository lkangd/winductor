import Core
import Foundation
import Localization
import XCTest
@testable import VerifyCLI

final class VerifyReportTests: XCTestCase {
    func testHumanQuantitiesFollowRegionWithoutChangingTechnicalFields() {
        let snapshot = Snapshot(capturedAt: Date(timeIntervalSince1970: 0), topology: [], spaces: [], windows: [])
        let live = (0..<1234).map { LiveWindow(cgWindowID: UInt32(1000 + $0), bundleID: "external.app", title: "User 1234",
                                             x: 0, y: 0, w: 0.5, h: 0.5, minimized: false) }
        for language in Language.allCases {
            for (region, count, omitted) in [("en_US", "1,234", "1,229"), ("de_DE", "1.234", "1.229")] {
                let localization = Localization(language: language, region: Locale(identifier: region))
                let lines = VerifyReport(localization: localization).lines(snapshot: snapshot, baselineLabel: "fixture",
                    topologyKey: "stable-key", displayCount: 1, cgWindowCount: 1234, axWindowCount: 1234,
                    slsAvailable: true, results: [], liveWindows: live, displayUUIDByWindowID: [:], spaceEntryByWindowID: [:])
                XCTAssertTrue(lines.contains { $0.hasPrefix(localization.text("outsideSnapshot", table: "VerifyCLI")) && $0.hasSuffix(count) }, lines.joined(separator: "\n"))
                XCTAssertTrue(lines.contains { $0.hasPrefix("  … ") && $0.contains(omitted) })
                XCTAssertTrue(lines.contains { $0.contains("wid=1000 app=external.app") && $0.contains("User 1234") })
                XCTAssertTrue(lines.last!.contains("PASS 0 + FAIL 0 + SKIP 0"))
            }
        }
    }

    func testReportPreservesVerdictsOrderAndExternalTextAcrossLanguages() {
        let windows = (0..<3).map { index in
            SnapshotWindow(bundleID: "external.app.\(index)", title: "使用者 title \(index)", siblingIndex: 0,
                           displayUUID: "display-id", spaceIndex: 1, x: 0, y: 0, w: 0.5, h: 0.5, minimized: false)
        }
        let snapshot = Snapshot(capturedAt: Date(timeIntervalSince1970: 0), topology: [], spaces: [], windows: windows)
        let live = [LiveWindow(cgWindowID: 101, bundleID: windows[0].bundleID, title: windows[0].title,
                               x: 0, y: 0, w: 0.5, h: 0.5, minimized: false),
                    LiveWindow(cgWindowID: 102, bundleID: windows[1].bundleID, title: windows[1].title,
                               x: 0.2, y: 0, w: 0.5, h: 0.5, minimized: false)]
        let results = VerifyComparer.compare(snapshot: snapshot, liveWindows: live,
                                             displayUUIDByWindowID: [:], spaceEntryByWindowID: [:], liveSpaces: [])
        XCTAssertEqual(results.map(\.verdict), [.pass, .fail(reasons: ["geometry"]), .skip(reason: "app-not-running")])
        for (language, summary) in [(Language.english, "Summary:"), (.simplifiedChinese, "汇总:"), (.traditionalChinese, "彙總：")] {
            let report = VerifyReport(localization: Localization(language: language)).lines(
                snapshot: snapshot, baselineLabel: "external /文件.json", topologyKey: "stable-key", displayCount: 0,
                cgWindowCount: 2, axWindowCount: 2, slsAvailable: false, results: results, liveWindows: live,
                displayUUIDByWindowID: [:], spaceEntryByWindowID: [:])
            let rows = report.filter { $0.hasPrefix("PASS ") || $0.hasPrefix("FAIL ") || $0.hasPrefix("SKIP ") }
            XCTAssertEqual(rows.map { String($0.prefix(4)) }, ["PASS", "FAIL", "SKIP"])
            XCTAssertTrue(rows[0].contains("#0  wid=101  app=external.app.0"))
            XCTAssertTrue(rows[0].contains("geoΔ=0.000000"))
            XCTAssertTrue(rows[1].contains("geometry"))
            XCTAssertTrue(rows[2].contains("app-not-running"))
            for index in 0..<3 { XCTAssertTrue(rows[index].contains(windows[index].title)) }
            XCTAssertTrue(report.joined(separator: "\n").contains("external /文件.json"))
            XCTAssertTrue(report.last!.hasPrefix(summary))
            XCTAssertTrue(report.last!.contains("PASS 1 + FAIL 1 + SKIP 1"))
        }
    }
}

extension VerifyReportTests {
    func testReportExplainsSkipCodesAndPreservesDisplayNamesAndRemappedDesktop() {
        let codes = ["unmatched", "app-not-running", "minimized-entry-L4", "live-minimized", "future-external-code"]
        let windows = (0..<6).map { index in
            SnapshotWindow(bundleID: "external.app", title: "original \(index)", siblingIndex: index,
                           displayUUID: "external-display-id", spaceIndex: 2, x: 0, y: 0, w: 0.5, h: 0.5, minimized: false)
        }
        let snapshot = Snapshot(capturedAt: Date(timeIntervalSince1970: 0),
                                topology: [TopologyDisplay(uuid: "external-display-id", localizedName: "我的 Display",
                                                           frame: SnapshotDisplayFrame(x: 0, y: 0, w: 1000, h: 1000), orientation: 0)],
                                spaces: [], windows: windows)
        var results = codes.enumerated().map { VerifyEntryResult(snapshotIndex: $0.offset, verdict: .skip(reason: $0.element)) }
        results.append(VerifyEntryResult(snapshotIndex: 5, verdict: .pass, liveWindowID: 105,
                                         displayMatched: true, spaceMatched: true, expectedSpaceIndex: 4,
                                         geometryDelta: 0, viaGeometryFallback: true))
        let live = [LiveWindow(cgWindowID: 105, bundleID: "external.app", title: "新的 Title",
                               x: 0, y: 0, w: 0.5, h: 0.5, minimized: false)]
        for (language, explanation, mapping) in [(Language.english, "Application is not running", "(snapshot#2)"),
                                                (.simplifiedChinese, "应用未运行", "(快照#2)"),
                                                (.traditionalChinese, "App 未執行", "(快照#2)")] {
            let lines = VerifyReport(localization: Localization(language: language)).lines(
                snapshot: snapshot, baselineLabel: "baseline", topologyKey: "topology-key", displayCount: 1,
                cgWindowCount: 1, axWindowCount: 1, slsAvailable: true, results: results, liveWindows: live,
                displayUUIDByWindowID: [105: "external-display-id"], spaceEntryByWindowID: [:])
            let skips = lines.filter { $0.hasPrefix("SKIP ") }
            XCTAssertEqual(skips.count, 5)
            for (line, code) in zip(skips, codes) { XCTAssertTrue(line.contains(code)) }
            XCTAssertTrue(skips[1].contains(explanation))
            XCTAssertTrue(skips[4].hasSuffix("future-external-code"))
            let pass = lines.first { $0.hasPrefix("PASS ") }!
            XCTAssertTrue(pass.contains("我的 Display"))
            XCTAssertTrue(pass.contains("original 5"))
            XCTAssertTrue(pass.contains("新的 Title"))
            XCTAssertTrue(pass.contains("Space=#4" + mapping + " ✓"))
        }
    }
}
