import CoreGraphics
import Localization
import XCTest
@testable import Core

// Verifier baseline selection tests (spec §7).
// Public seams: argument parsing and baseline resolution against an isolated Preset store.
final class VerifyBaselineTests: XCTestCase {
    private var root: URL!
    private var store: PresetStore!
    private var clock: Date!

    private let main = "11111111-1111-1111-1111-111111111111"
    private let laptop = "22222222-2222-2222-2222-222222222222"

    override func setUpWithError() throws {
        root = try makeTempDir()
        clock = Date(timeIntervalSince1970: 1_000_000)
        store = PresetStore(directory: root, now: { [unowned self] in
            self.clock = self.clock.addingTimeInterval(60)
            return self.clock
        })
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func screen(_ uuid: String, _ x: CGFloat, mirrored: Bool = false) -> TopologyScreen {
        TopologyScreen(uuid: uuid, name: "D", frame: CGRect(x: x, y: 0, width: 1000, height: 800),
                       pixelWidth: 2000, pixelHeight: 1600, rotation: 0, isMirrored: mirrored)
    }
    private func dual(mirrored: Bool = false) -> ObservedTopology {
        ObservedTopology(screens: [screen(laptop, -1000, mirrored: mirrored), screen(main, 0, mirrored: mirrored)])
    }
    private func single() -> ObservedTopology {
        ObservedTopology(screens: [screen(laptop, 0)])
    }
    private func snap(_ tag: String) -> Snapshot {
        Snapshot(capturedAt: Date(timeIntervalSince1970: 0), topology: [], spaces: [],
                 windows: [SnapshotWindow(bundleID: "app.\(tag)", title: tag, siblingIndex: 0,
                                          displayUUID: laptop, spaceIndex: 1,
                                          x: 0, y: 0, w: 0.5, h: 0.5, minimized: false)])
    }

    // MARK: - Baseline resolution

    /// Default to the last restored Preset, independent of Auto Preset and save order.
    func testDefaultBaselineIsLastRestoredPresetOfCurrentTopology() throws {
        let work = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        let demo = try store.addPreset(name: "演示", snapshot: snap("b"), topology: dual())
        _ = try store.addPreset(name: "阅读", snapshot: snap("c"), topology: dual())
        try store.recordRestored(presetID: demo.id, topologyKey: dual().identity.key)
        // Another Topology’s last restore must not affect the current baseline.
        let solo = try store.addPreset(name: "单屏", snapshot: snap("s"), topology: single())
        try store.recordRestored(presetID: solo.id, topologyKey: single().identity.key)

        let preset = try VerifyBaseline.lastRestored.resolvePreset(in: store, topology: dual())
        XCTAssertEqual(preset.id, demo.id)
        XCTAssertEqual(preset.snapshot, snap("b"))
        XCTAssertNotEqual(preset.id, work.id, "Auto Preset is not the default baseline")
    }

    /// Never restored, no Presets, and mirrored displays all lack a comparison baseline.
    func testDefaultBaselineMissingIsNoBaseline() throws {
        assertNoBaseline(try VerifyBaseline.lastRestored.resolvePreset(in: store, topology: dual()), "No Presets for the Topology")
        _ = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        assertNoBaseline(try VerifyBaseline.lastRestored.resolvePreset(in: store, topology: dual()), "Never restored")

        let work = try XCTUnwrap(store.topology(key: dual().identity.key)?.presets.first)
        try store.recordRestored(presetID: work.id, topologyKey: dual().identity.key)
        assertNoBaseline(try VerifyBaseline.lastRestored.resolvePreset(in: store, topology: dual(mirrored: true)), "Mirrored")
    }

    /// Trim names and resolve only within the current Topology.
    func testNamedPresetResolvesWithinCurrentTopologyOnly() throws {
        XCTAssertThrowsError(try VerifyBaseline.preset(name: "工作").resolvePreset(in: store, topology: dual())) { error in
            XCTAssertEqual(error as? VerifyBaselineError, .presetNotFound(name: "工作", available: []), "No Presets for the Topology")
        }
        _ = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        let demo = try store.addPreset(name: "演示", snapshot: snap("b"), topology: dual())
        _ = try store.addPreset(name: "单屏", snapshot: snap("s"), topology: single())

        XCTAssertEqual(try VerifyBaseline.preset(name: " 演示 ").resolvePreset(in: store, topology: dual()).id, demo.id)
        XCTAssertThrowsError(try VerifyBaseline.preset(name: "单屏").resolvePreset(in: store, topology: dual())) { error in
            XCTAssertEqual(error as? VerifyBaselineError, .presetNotFound(name: "单屏", available: ["工作", "演示"]))
        }
    }

    private func assertNoBaseline(_ expr: @autoclosure () throws -> Preset, _ message: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try expr(), message, file: file, line: line) { error in
            guard case VerifyBaselineError.noBaseline = error else {
                return XCTFail("\(message): \(error)", file: file, line: line)
            }
        }
    }

    // MARK: - Arguments

    /// Sources: last restored, --preset <name>, and --snapshot <file>.
    func testParseThreeSources() throws {
        XCTAssertEqual(try VerifyBaseline.parse([]), .lastRestored)
        XCTAssertEqual(try VerifyBaseline.parse(["--preset", "工作"]), .preset(name: "工作"))
        XCTAssertEqual(try VerifyBaseline.parse(["--snapshot", "/tmp/a.json"]), .snapshotFile(path: "/tmp/a.json"))
    }

    /// Reject mutually exclusive options, missing values, unknown flags and duplicates.
    func testParseRejectsConflictingOrMalformedArguments() {
        for args in [["--preset", "工作", "--snapshot", "/tmp/a.json"],
                     ["--preset", "工作", "--preset", "演示"],
                     ["--preset"],
                     ["--snapshot"],
                     ["--bogus"]] {
            XCTAssertThrowsError(try VerifyBaseline.parse(args), "\(args)") { error in
                guard case VerifyBaselineError.usage = error else { return XCTFail("\(args): \(error)") }
            }
        }
    }
}

extension VerifyBaselineTests {
    func testUsageErrorsLocalizeWithoutTranslatingTheArgument() throws {
        for (language, expected) in [(Language.english, "Unknown argument --未知"),
                                     (.simplifiedChinese, "未知参数 --未知"),
                                     (.traditionalChinese, "未知引數 --未知")] {
            XCTAssertThrowsError(try VerifyBaseline.parse(["--未知"])) { error in
                XCTAssertEqual((error as? VerifyBaselineError)?.message(localization: Localization(language: language)), expected)
            }
        }
    }
}

extension VerifyBaselineTests {
    func testBaselineSelectionErrorsPreserveNamesAndKeepDiagnosticsIndependentOfLanguage() {
        let missing = VerifyBaselineError.presetNotFound(name: "我的 Preset", available: ["演示", "Demo"])
        for (language, expected) in [(Language.english, "No Preset named"),
                                     (.simplifiedChinese, "当前屏幕排列下没有"),
                                     (.traditionalChinese, "目前螢幕排列中沒有")] {
            let localization = Localization(language: language)
            let message = missing.message(localization: localization)
            XCTAssertTrue(message.hasPrefix(expected))
            XCTAssertTrue(message.contains("「我的 Preset」"))
            XCTAssertTrue(message.contains("「演示」 「Demo」"))
            XCTAssertTrue(VerifyBaselineError.noBaseline(.noPresets("external-key")).message(localization: localization).contains("external-key"))
        }
        XCTAssertEqual(String(describing: VerifyBaselineError.usage(.unknownArgument("--value"))), "usage(Core.VerifyBaselineError.Usage.unknownArgument(\"--value\"))")
    }
}
