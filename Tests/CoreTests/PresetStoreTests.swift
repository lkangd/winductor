import Localization
import CoreGraphics
import XCTest
@testable import Core

// PresetStore public API acceptance (spec §3.2/§4.1/§4.2/§4.4), using real temporary files. Corruption tests
// directly alter files for fault injection.
final class PresetStoreTests: XCTestCase {
    func testStoreErrorPresentationPreservesUserNameAndDiagnosticIdentity() {
        let error = PresetStoreError.duplicateName("工作 / User")
        XCTAssertEqual(error.message(localization: Localization(language: .english)),
                       "A preset named “工作 / User” already exists. Choose another name.")
        XCTAssertEqual(error.message(localization: Localization(language: .traditionalChinese)),
                       "已有名為「工作 / User」的預設組合，請使用其他名稱。")
        XCTAssertEqual(String(describing: error), "duplicateName(\"工作 / User\")")
    }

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

    func testLastPresetDeletionRemovesTopologyAndCanBeSavedAgain() throws {
        let work = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        try store.setAlias("办公室", topologyKey: dual().identity.key)
        try store.deletePreset(id: work.id, topologyKey: dual().identity.key)
        XCTAssertNil(store.topology(key: dual().identity.key))
        XCTAssertTrue(store.topologies().isEmpty)
        let fresh = try store.addPreset(name: "新预设", snapshot: snap("b"), topology: dual())
        XCTAssertTrue(fresh.isAuto)
        XCTAssertNil(store.topology(key: dual().identity.key)?.alias)
    }

    func testDeleteTopologyRemovesOnlyItsOwnPresets() throws {
        try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        try store.addPreset(name: "演示", snapshot: snap("b"), topology: dual())
        let other = try store.addPreset(name: "单屏", snapshot: snap("c"), topology: single())
        try store.deleteTopology(key: dual().identity.key)
        XCTAssertNil(store.topology(key: dual().identity.key))
        XCTAssertEqual(store.topology(key: single().identity.key)?.presets.map(\.id), [other.id])
    }

    func testDeletingRecordsKeepsIndependentRestoreUndoSnapshot() throws {
        for deleteWholeTopology in [false, true] {
            let preset = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
            let key = dual().identity.key
            let undo = snap("undo")
            try SnapshotStore.atomicWrite(try undo.encoded(), to: store.undoURL(topologyKey: key))
            if deleteWholeTopology { try store.deleteTopology(key: key) }
            else { try store.deletePreset(id: preset.id, topologyKey: key) }
            XCTAssertNil(store.topology(key: key))
            XCTAssertEqual(try Snapshot.decode(from: Data(contentsOf: store.undoURL(topologyKey: key))), undo)
        }
    }

    func testEditPreservesMetadataAndRejectsStaleDraft() throws {
        let original = snap("a")
        let preset = try store.addPreset(name: "工作", snapshot: original, topology: dual())
        let key = dual().identity.key
        try store.setAlias("办公室", topologyKey: key)
        try store.renamePreset(id: preset.id, topologyKey: key, to: "新名称")
        try store.setAuto(false, presetID: preset.id, topologyKey: key)
        try store.saveEditedSnapshot(id: preset.id, topologyKey: key, original: original, snapshot: snap("b"))
        let record = try XCTUnwrap(PresetStore(directory: root).topology(key: key))
        XCTAssertEqual(record.alias, "办公室")
        XCTAssertEqual(record.presets.first?.name, "新名称")
        XCTAssertFalse(try XCTUnwrap(record.presets.first).isAuto)
        XCTAssertGreaterThan(try XCTUnwrap(record.presets.first).savedAt, preset.savedAt)
        XCTAssertThrowsError(try store.saveEditedSnapshot(id: preset.id, topologyKey: key,
                                                         original: original, snapshot: snap("c"))) {
            XCTAssertEqual($0 as? PresetStoreError, .snapshotChanged)
        }
        XCTAssertEqual(store.topology(key: key)?.presets.first?.snapshot, snap("b"))
    }

    private func screen(_ uuid: String, _ x: CGFloat, name: String = "D",
                        mirrored: Bool = false) -> TopologyScreen {
        TopologyScreen(uuid: uuid, name: name, frame: CGRect(x: x, y: 0, width: 1000, height: 800),
                       pixelWidth: 2000, pixelHeight: 1600, rotation: 0, isMirrored: mirrored)
    }

    /// Two adjacent displays, built-in on the left.
    private func dual() -> ObservedTopology {
        ObservedTopology(screens: [screen(laptop, -1000, name: "内置"), screen(main, 0, name: "DELL")])
    }

    /// One display.
    private func single() -> ObservedTopology {
        ObservedTopology(screens: [screen(laptop, 0, name: "内置")])
    }

    private func snap(_ tag: String) -> Snapshot {
        Snapshot(capturedAt: Date(timeIntervalSince1970: 0),
                 topology: [], spaces: [],
                 windows: [SnapshotWindow(bundleID: "app.\(tag)", title: tag, siblingIndex: 0,
                                          displayUUID: laptop, spaceIndex: 1,
                                          x: 0, y: 0, w: 0.5, h: 0.5, minimized: false)])
    }

    // MARK: Auto status (§4.2)

    /// The first preset in a topology becomes Auto.
    func testFirstPresetInEmptyTopologyIsAuto() throws {
        let preset = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        XCTAssertTrue(preset.isAuto)

        let listed = store.topologies()
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed[0].key, dual().identity.key)
        XCTAssertEqual(listed[0].presets.map(\.name), ["工作"])
        XCTAssertEqual(listed[0].autoPreset?.id, preset.id)
        XCTAssertEqual(listed[0].presets[0].snapshot, snap("a"))
    }

    /// Later presets do not become Auto, even after the user clears Auto status.
    func testAfterTurningAutoOffNewPresetsStayNonAuto() throws {
        let first = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        let second = try store.addPreset(name: "演示", snapshot: snap("b"), topology: dual())
        XCTAssertFalse(second.isAuto)

        try store.setAuto(false, presetID: first.id, topologyKey: dual().identity.key)
        let third = try store.addPreset(name: "阅读", snapshot: snap("c"), topology: dual())
        XCTAssertFalse(third.isAuto)
        XCTAssertNil(store.topology(key: dual().identity.key)?.autoPreset, "Clearing Auto leaves no Auto Preset")
    }

    /// At most one Auto Preset per topology; setting one clears others without affecting other topologies.
    func testSettingAutoClearsOtherAutoInSameTopologyOnly() throws {
        let work = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        let demo = try store.addPreset(name: "演示", snapshot: snap("b"), topology: dual())
        let solo = try store.addPreset(name: "单屏", snapshot: snap("c"), topology: single())

        try store.setAuto(true, presetID: demo.id, topologyKey: dual().identity.key)

        let presets = try XCTUnwrap(store.topology(key: dual().identity.key)).presets
        XCTAssertEqual(presets.filter(\.isAuto).map(\.id), [demo.id])
        XCTAssertFalse(presets.first { $0.id == work.id }!.isAuto)
        XCTAssertEqual(store.topology(key: single().identity.key)?.autoPreset?.id, solo.id)
    }

    /// Deleting Auto does not transfer the flag.
    func testDeletingAutoPresetDoesNotTransferAuto() throws {
        let work = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        let demo = try store.addPreset(name: "演示", snapshot: snap("b"), topology: dual())

        try store.deletePreset(id: work.id, topologyKey: dual().identity.key)

        let topology = try XCTUnwrap(store.topology(key: dual().identity.key))
        XCTAssertEqual(topology.presets.map(\.id), [demo.id])
        XCTAssertNil(topology.autoPreset)
    }

    /// Overwrite preserves name and Auto status while refreshing snapshot, timestamp and display metadata.
    func testOverwriteKeepsAutoAndNameUpdatesSnapshotSavedAtAndDisplays() throws {
        let work = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        // Resolution/name changes preserve topology identity while refreshing display metadata.
        let renamedScreens = ObservedTopology(screens: [
            TopologyScreen(uuid: laptop, name: "内置 Retina", frame: CGRect(x: -1000, y: 0, width: 1000, height: 800),
                           pixelWidth: 3000, pixelHeight: 2400, rotation: 0, isMirrored: false),
            screen(main, 0, name: "DELL")])
        XCTAssertEqual(renamedScreens.identity, dual().identity)

        let updated = try store.overwritePreset(id: work.id, snapshot: snap("b"), topology: renamedScreens)

        XCTAssertEqual(updated.name, "工作")
        XCTAssertTrue(updated.isAuto)
        XCTAssertGreaterThan(updated.savedAt, work.savedAt)
        let topology = try XCTUnwrap(store.topology(key: dual().identity.key))
        XCTAssertEqual(topology.presets, [updated])
        XCTAssertEqual(topology.presets[0].snapshot, snap("b"))
        XCTAssertEqual(topology.displays.map(\.name), ["内置 Retina", "DELL"])
        XCTAssertEqual(topology.displays[0].pixelWidth, 3000)
    }

    // MARK: Unique names (§4.1)

    /// Reject duplicate names within a topology on creation/rename; allow duplicates across topologies.
    func testDuplicateNameRejectedWithinTopologyAllowedAcross() throws {
        let work = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        let demo = try store.addPreset(name: "演示", snapshot: snap("b"), topology: dual())

        XCTAssertThrowsError(try store.addPreset(name: "工作", snapshot: snap("c"), topology: dual())) {
            XCTAssertEqual($0 as? PresetStoreError, .duplicateName("工作"))
        }
        XCTAssertThrowsError(try store.renamePreset(id: demo.id, topologyKey: dual().identity.key, to: "工作")) {
            XCTAssertEqual($0 as? PresetStoreError, .duplicateName("工作"))
        }
        XCTAssertNoThrow(try store.addPreset(name: "工作", snapshot: snap("d"), topology: single()))
        XCTAssertNoThrow(try store.renamePreset(id: work.id, topologyKey: dual().identity.key, to: "工作"),
                         "Renaming to the current name is not a duplicate")

        try store.renamePreset(id: demo.id, topologyKey: dual().identity.key, to: "开会")
        let names = store.topology(key: dual().identity.key)?.presets.map(\.name)
        XCTAssertEqual(names, ["工作", "开会"])
        XCTAssertEqual(store.topology(key: dual().identity.key)?.autoPreset?.id, work.id, "Renaming preserves Auto status")
    }

    /// Trim surrounding whitespace and reject empty names.
    func testNameIsTrimmedAndEmptyRejected() throws {
        let work = try store.addPreset(name: "  工作 ", snapshot: snap("a"), topology: dual())
        XCTAssertEqual(work.name, "工作")
        XCTAssertThrowsError(try store.addPreset(name: "工作", snapshot: snap("b"), topology: dual()))
        XCTAssertThrowsError(try store.addPreset(name: "   ", snapshot: snap("b"), topology: dual())) {
            XCTAssertEqual($0 as? PresetStoreError, .emptyName)
        }
    }

    // MARK: Alias (§3.2), last restored (§4.4), mirroring (§3.3)

    /// Set/clear aliases, treating whitespace as clear; a new store instance reads the persisted result.
    func testAliasSetAndClearedPersisted() throws {
        try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        let key = dual().identity.key

        try store.setAlias("  家里  ", topologyKey: key)
        XCTAssertEqual(PresetStore(directory: root).topology(key: key)?.alias, "家里")
        try store.setAlias("   ", topologyKey: key)
        XCTAssertNil(PresetStore(directory: root).topology(key: key)?.alias)
        XCTAssertThrowsError(try store.setAlias("x", topologyKey: single().identity.key), "Reject unknown topology")
    }

    /// Track last-restored ID per topology and clear it when that preset is deleted.
    func testRecordRestoredPerTopologyClearedOnDelete() throws {
        let work = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        let demo = try store.addPreset(name: "演示", snapshot: snap("b"), topology: dual())
        let solo = try store.addPreset(name: "单屏", snapshot: snap("c"), topology: single())

        try store.recordRestored(presetID: demo.id, topologyKey: dual().identity.key)
        try store.recordRestored(presetID: solo.id, topologyKey: single().identity.key)
        XCTAssertEqual(store.topology(key: dual().identity.key)?.lastRestoredPresetID, demo.id)
        XCTAssertEqual(store.topology(key: single().identity.key)?.lastRestoredPresetID, solo.id)
        XCTAssertThrowsError(try store.recordRestored(presetID: "nope", topologyKey: dual().identity.key))

        try store.deletePreset(id: demo.id, topologyKey: dual().identity.key)
        XCTAssertNil(store.topology(key: dual().identity.key)?.lastRestoredPresetID)
        XCTAssertEqual(store.topology(key: dual().identity.key)?.autoPreset?.id, work.id)
    }

    /// Mirroring prevents saving (§3.3).
    func testSavingWhileMirroredIsRejected() {
        let mirrored = ObservedTopology(screens: [screen(laptop, 0, mirrored: true), screen(main, 0, mirrored: true)])
        XCTAssertThrowsError(try store.addPreset(name: "工作", snapshot: snap("a"), topology: mirrored)) {
            XCTAssertEqual($0 as? PresetStoreError, .mirrored)
        }
        XCTAssertEqual(store.topologies(), [])
        let work = try? store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        XCTAssertThrowsError(try store.overwritePreset(id: work?.id ?? "", snapshot: snap("b"), topology: mirrored)) {
            XCTAssertEqual($0 as? PresetStoreError, .mirrored)
        }
    }

    // MARK: Corruption, unsupported versions and legacy files

    private func files(in key: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(key).path).sorted()
    }

    /// Quarantine one corrupt preset as .corrupt-<timestamp>, preserving others in the same and other topologies.
    func testCorruptPresetIsQuarantinedOthersUnaffected() throws {
        let work = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        let demo = try store.addPreset(name: "演示", snapshot: snap("b"), topology: dual())
        let solo = try store.addPreset(name: "单屏", snapshot: snap("c"), topology: single())
        let key = dual().identity.key
        try Data("{\"version\": 1, 截断".utf8)
            .write(to: root.appendingPathComponent(key).appendingPathComponent("preset-\(work.id).json"))

        let topology = try XCTUnwrap(store.topology(key: key))
        XCTAssertEqual(topology.presets.map(\.id), [demo.id])
        XCTAssertNil(topology.autoPreset, "Do not transfer an unavailable Auto Preset")
        XCTAssertTrue(try files(in: key).contains { $0.hasPrefix("preset-\(work.id).json.corrupt-") })
        XCTAssertFalse(try files(in: key).contains("preset-\(work.id).json"))
        XCTAssertEqual(store.topology(key: single().identity.key)?.presets.map(\.id), [solo.id])
        XCTAssertNoThrow(try store.addPreset(name: "工作", snapshot: snap("d"), topology: dual()),
                         "Corrupt presets do not reserve names")
    }

    /// Quarantine corrupt metadata but retain presets without alias/Auto/last-restored values; saving
    /// rebuilds metadata.
    func testCorruptTopologyMetaIsQuarantinedPresetsSurvive() throws {
        let work = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        try store.setAlias("家里", topologyKey: dual().identity.key)
        let key = dual().identity.key
        try Data("garbage".utf8).write(to: root.appendingPathComponent(key).appendingPathComponent("topology.json"))

        let topology = try XCTUnwrap(store.topology(key: key))
        XCTAssertEqual(topology.presets.map(\.id), [work.id])
        XCTAssertNil(topology.alias)
        XCTAssertTrue(try files(in: key).contains { $0.hasPrefix("topology.json.corrupt-") })

        try store.addPreset(name: "演示", snapshot: snap("b"), topology: dual())
        let rebuilt = try XCTUnwrap(store.topology(key: key))
        XCTAssertEqual(rebuilt.displays.map(\.name), ["内置", "DELL"])
        XCTAssertEqual(rebuilt.canonicalDescription, dual().identity.canonicalDescription)
    }

    /// Reject unsupported future versions without migration, movement or quarantine.
    func testFutureVersionPresetIsSkippedNotQuarantined() throws {
        let work = try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        let key = dual().identity.key
        let url = root.appendingPathComponent(key).appendingPathComponent("preset-\(work.id).json")
        let bumped = try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(of: "\"version\" : \(presetSchemaVersion)", with: "\"version\" : 99")
        try bumped.write(to: url, atomically: true, encoding: .utf8)

        XCTAssertEqual(store.topology(key: key)?.presets, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Leave unsupported versions untouched")
    }

    /// Do not read or modify legacy live-*, history-* or undo-* files.
    func testLegacySnapshotFilesAreIgnored() throws {
        let legacy = ["live-A-B.json", "history-1-A-B.json", "undo-A-B.json"]
        for name in legacy {
            try snap("old").encoded().write(to: root.appendingPathComponent(name))
        }
        XCTAssertEqual(store.topologies(), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), legacy.sorted())
    }

    // MARK: Cross-process write serialization

    /// A writer waits while another app/CLI holds the root lock file, then completes after release.
    func testWritesWaitForWriteLockHeldByAnotherProcess() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Use a separate open file description to simulate another process holding flock.
        let fd = open(store.writeLockURL.path, O_RDWR | O_CREAT, 0o644)
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(flock(fd, LOCK_EX), 0)
        let done = expectation(description: "Write completes after lock release")
        let store = self.store!, topology = dual(), snapshot = snap("a")
        DispatchQueue.global().async {
            _ = try? store.addPreset(name: "工作", snapshot: snapshot, topology: topology)
            done.fulfill()
        }

        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertNil(store.topology(key: topology.identity.key), "Do not write while another writer holds the lock")
        flock(fd, LOCK_UN)
        close(fd)
        wait(for: [done], timeout: 5)
        XCTAssertEqual(store.topology(key: topology.identity.key)?.presets.map(\.name), ["工作"])
    }

    /// The root lock file never appears as a topology.
    func testWriteLockFileIsNotListedAsTopology() throws {
        try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        XCTAssertEqual(store.writeLockURL.deletingLastPathComponent().standardizedFileURL, root.standardizedFileURL)
        XCTAssertEqual(store.topologies().count, 1)
    }

    // MARK: Undo snapshot location

    /// One undo file per topology directory; undo-only directories do not count as saved topologies.
    func testUndoSnapshotLivesPerTopologyAndDoesNotCreateListedTopology() throws {
        let dualURL = store.undoURL(topologyKey: dual().identity.key)
        let singleURL = store.undoURL(topologyKey: single().identity.key)
        XCTAssertNotEqual(dualURL, singleURL)
        XCTAssertEqual(dualURL.deletingLastPathComponent().lastPathComponent, dual().identity.key)

        try SnapshotStore.atomicWrite(try snap("u").encoded(), to: dualURL)
        XCTAssertEqual(store.topologies(), [])
        try store.addPreset(name: "工作", snapshot: snap("a"), topology: dual())
        XCTAssertEqual(store.topologies().map(\.presets.count), [1], "Undo snapshots are not presets")
    }
}
