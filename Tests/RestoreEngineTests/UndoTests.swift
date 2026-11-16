import Localization
@testable import Core
import CoreGraphics
import Foundation
import RestoreEngine
import SnapshotEngine
import SpaceAdapter
import XCTest

// Undo pipeline tests replay the pre-Restore snapshot, retain it for idempotent repetition, and exercise Two-stage Undo. Fixtures keep live state and Restore target separate and do not share mutable state across tests.

/// Mutable live enumerator switches between post-Restore and post-Esc states.
final class MutableEnumerator: WindowEnumerating, @unchecked Sendable {
    var samples: [CGWindowSample]
    init(_ samples: [CGWindowSample]) { self.samples = samples }
    func sample() -> [CGWindowSample] { samples }
}

/// Injectable AX fullscreen state lets SnapshotComposer encode fullscreen apps as Space entries.
struct UndoFakeAX: WindowAXProbing {
    var fullScreenIDs: Set<UInt32> = []
    func probe(pid: Int32, windowID: UInt32) -> WindowAXState {
        WindowAXState(minimized: false, fullScreen: fullScreenIDs.contains(windowID))
    }
}

/// Shared reference adapters model live state across Restore and both Undo stages.
struct UndoWorld {
    /// Restore target S.
    let snapshot: Snapshot
    /// Initial live state U, used to capture the Undo Snapshot.
    let initialSamples: [CGWindowSample]
    let ax: UndoFakeAX
    let bridge: FakeBridge
    let geometry: FakeGeometry
    let fullscreen: FakeFullScreen
    let log: LogSpy
    let store: PresetStore
}

final class UndoPipelineTests: XCTestCase {
    let aOrigin = CGPoint(x: 0, y: 0), bOrigin = CGPoint(x: 2000, y: 0)
    let screenSize = CGSize(width: 1000, height: 1000)

    /// Undo Snapshot path for the two-display fixture topology with zero rotation.
    func undoURL(_ store: PresetStore) -> URL {
        store.undoURL(topologyKey: Displays.topologyIdentity(of: World.displays(), rotation: { _ in 0 }).key)
    }

    /// A18 fixture: two ordinary windows initially on A; Restore moves window 101 to B with changed geometry.
    func makeWorld() -> UndoWorld {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("B-uuid", index: 1)],
            windows: [World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                           display: "B-uuid", space: 1, x: 0.5, y: 0.5, w: 0.3, h: 0.3)])
        let initialSamples = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 202, bundleID: "com.t.other", title: "Extra",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.55, y: 0.55, w: 0.3, h: 0.3),
        ]
        return UndoWorld(
            snapshot: snapshot,
            initialSamples: initialSamples,
            ax: UndoFakeAX(),
            bridge: FakeBridge(
                entries: [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)],
                byWindow: [101: 5, 202: 5]),
            geometry: FakeGeometry(),
            fullscreen: FakeFullScreen(),
            log: LogSpy(),
            store: PresetStore(directory: try! makeTempDir()))
    }

    func makeEngine(_ world: UndoWorld, samples: [CGWindowSample]? = nil) -> RestoreEngine {
        world.fullscreen.bridge = world.bridge
        return RestoreEngine(
            store: world.store,
            spaces: world.bridge,
            enumerator: MutableEnumerator(samples ?? world.initialSamples),
            ax: world.ax,
            geometry: world.geometry,
            fullscreen: world.fullscreen,
            minimize: FakeMinimize(),
            fullscreenSettleSeconds: 0,
            displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]),
            log: world.log)
    }

    /// An Undo queued behind Restore must read the newly saved snapshot under exclusivity, not an earlier file.
    func testQueuedUndoReadsUndoSnapshotWrittenByPrecedingPipeline() throws {
        let world = makeWorld()
        let session = SkyLightSession()
        let engine = RestoreEngine(
            store: world.store, spaces: world.bridge, enumerator: MutableEnumerator(world.initialSamples),
            ax: world.ax, geometry: world.geometry, session: session, fullscreen: world.fullscreen,
            minimize: FakeMinimize(), fullscreenSettleSeconds: 0, displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: world.log)
        let url = undoURL(world.store)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stale = Snapshot(capturedAt: Date(), topology: world.snapshot.topology, spaces: world.snapshot.spaces, windows: [])
        try SnapshotStore.atomicWrite(try stale.encoded(), to: url)

        let generation = session.exclusiveGeneration
        let undoDone = expectation(description: "undo finished")
        session.exclusive("restore") {
            DispatchQueue.global().async {
                do { _ = try engine.undo() } catch { XCTFail("Undo failed unexpectedly") }
                undoDone.fulfill()
            }
            while session.exclusiveGeneration == generation + 1 { Thread.sleep(forTimeInterval: 0.01) }
            try? SnapshotStore.atomicWrite(try! world.snapshot.encoded(), to: url)
        }
        wait(for: [undoDone], timeout: 3)
        XCTAssertTrue(world.log.all.contains { $0.hasPrefix("[undo] action=load") && $0.contains("detail=windows=1") },
                      "Undo must read the snapshot replaced while queued: \(world.log.all)")
    }

    // MARK: - Missing/corrupt Undo Snapshot admission safety

    func testUndoWithoutUndoFileIsDisabledWithExplicitError() throws {
        let world = makeWorld()
        let engine = makeEngine(world)

        XCTAssertFalse(engine.canUndo(), "Missing Undo Snapshot disables Undo")
        XCTAssertThrowsError(try engine.undo()) { error in
            guard case RestoreEngineError.undoSnapshotMissing = error else {
                return XCTFail("Expected undoSnapshotMissing")
            }
        }
        XCTAssertTrue(world.bridge.moves.isEmpty, "Rejected Undo performs no actions")
        XCTAssertTrue(world.geometry.calls.isEmpty, "Rejected Undo performs no actions")
        XCTAssertTrue(world.log.all.contains { $0.contains("[undo]") && $0.contains("undo-snapshot-missing") },
                      "Expected explicit abort record: \(world.log.all)")
    }

    func testUndoWithCorruptUndoFileIsDisabledAndQuarantined() throws {
        let world = makeWorld()
        let url = undoURL(world.store)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("not-json{{".utf8).write(to: url)

        let engine = makeEngine(world)
        XCTAssertFalse(engine.canUndo(), "Corrupt Undo Snapshot disables Undo")
        XCTAssertThrowsError(try engine.undo()) { error in
            guard case RestoreEngineError.undoSnapshotCorrupt = error else {
                return XCTFail("Expected undoSnapshotCorrupt")
            }
        }
        // Quarantine corrupt files as .corrupt-<timestamp>, freeing the original path for the next Restore.
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "Quarantine the corrupt file")
        let dirContents = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        XCTAssertTrue(dirContents.contains { $0.hasPrefix("undo-\(url.lastPathComponent.dropFirst(5)).corrupt-") }
                     || dirContents.contains { $0.hasPrefix("\(url.lastPathComponent).corrupt-") },
                     "Expected quarantine rename under spec §7.4: \(dirContents)")
        XCTAssertTrue(world.bridge.moves.isEmpty, "Rejected Undo performs no actions")
        XCTAssertTrue(world.geometry.calls.isEmpty, "Rejected Undo performs no actions")
    }

    // MARK: - A18 ordinary Undo restores geometry, Space, and display while retaining its snapshot

    /// Aftershock replay preserves the original Undo Snapshot rather than capturing disrupted intermediate geometry.
    func testPreserveUndoRestoreKeepsFirstRoundUndoSnapshot() throws {
        let world = makeWorld()
        try makeEngine(world).restore(snapshot: world.snapshot)
        let url = undoURL(world.store)
        let firstUndo = try Data(contentsOf: url)

        // Live state changes after the aftershock; overwriting Undo now would save the wrong target.
        let scrambled = [World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                                      displayOrigin: aOrigin, displaySize: screenSize, x: 0.0, y: 0.2, w: 0.3, h: 0.3)]
        try makeEngine(world, samples: scrambled).restore(snapshot: world.snapshot, preserveUndo: true)

        XCTAssertEqual(try Data(contentsOf: url), firstUndo, "preserveUndo retains the first snapshot")
        XCTAssertTrue(world.log.all.contains { $0.contains("detail=preserve-undo") })
    }

    func testPreserveUndoStillWritesUndoWhenNoneExists() throws {
        // Without an existing snapshot, preserveUndo falls back to normal capture before moving anything.
        let world = makeWorld()
        try makeEngine(world).restore(snapshot: world.snapshot, preserveUndo: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: undoURL(world.store).path))
    }

    func testUndoAfterRestoreRollsBackGeometrySpaceDisplayInOneStep() throws {
        let world = makeWorld()
        let engine = makeEngine(world)
        let url = undoURL(world.store)

        // First restore target S and save the pre-Restore snapshot.
        XCTAssertFalse(engine.canUndo(), "Undo is unavailable before the first Restore")
        let restoreReport = try engine.restore(snapshot: world.snapshot)
        XCTAssertEqual(restoreReport.okCount, 1)
        XCTAssertEqual(world.bridge.byWindow[101], 6, "Restore bridges 101 to B#1")
        XCTAssertTrue(engine.canUndo(), "Saved Undo becomes available after Restore")

        // Advance samples to post-Restore geometry; the fake bridge already updated membership.
        let postRestoreSamples = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.5, y: 0.5, w: 0.3, h: 0.3),
            World.sample(wid: 202, bundleID: "com.t.other", title: "Extra",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.55, y: 0.55, w: 0.3, h: 0.3),
        ]

        // Then Undo reads undo.json and restores U.
        let undo = try makeEngine(world, samples: postRestoreSamples).undo()

        // One pass restores Space 6→5, display B→A, and U's geometry.
        XCTAssertEqual(world.bridge.byWindow[101], 5, "Undo bridges 101 back to A#1")
        XCTAssertTrue(world.geometry.calls.contains(FakeGeometry.Call(
            windowID: 101, position: CGPoint(x: 100, y: 100), size: CGSize(width: 400, height: 400))),
            "Undo must apply U geometry: \(world.geometry.calls)")

        // Both entries succeed with no fullscreen pending work or two-stage guidance.
        XCTAssertEqual(undo.okCount, 2)
        XCTAssertEqual(undo.failCount, 0)
        XCTAssertEqual(undo.fullscreenPendingCount, 0)
        XCTAssertFalse(undo.isTwoStageFirstPass)
        XCTAssertNil(undo.twoStageNotificationText(localization: Localization(language: .simplifiedChinese)), "No pending fullscreen apps means no two-stage guidance")
        XCTAssertEqual(undo.undoSnapshotURL, url)

        // Keep undo.json after Undo until the next Restore replaces it.
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Retain the Undo Snapshot after Undo")
        let preserved = try Snapshot.decode(from: Data(contentsOf: url))
        XCTAssertEqual(preserved.windows.count, 2, "Keep the original pre-Restore snapshot contents")

        // Reconstruct final live bounds from ordered geometry writes and final bridge membership, then compare every entry against the retained Undo Snapshot.
        var boundsByWID: [UInt32: CGRect] = [:]
        for call in world.geometry.calls {
            boundsByWID[call.windowID] = CGRect(origin: call.position, size: call.size)
        }
        let liveWindows: [LiveWindow] = postRestoreSamples.map { sample in
            let bounds = boundsByWID[sample.windowID] ?? sample.bounds
            return LiveWindow(cgWindowID: sample.windowID, bundleID: sample.bundleID,
                              title: sample.title ?? "",
                              x: Double(bounds.minX - aOrigin.x) / Double(screenSize.width),
                              y: Double(bounds.minY - aOrigin.y) / Double(screenSize.height),
                              w: Double(bounds.width) / Double(screenSize.width),
                              h: Double(bounds.height) / Double(screenSize.height),
                              minimized: false)
        }
        func displayUUID(of bounds: CGRect) -> String {
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            return center.x < 1000 ? "A-uuid" : "B-uuid"
        }
        var displayByWID: [UInt32: String] = [:]
        var spaceByWID: [UInt32: SpaceEntry] = [:]
        for sample in postRestoreSamples {
            let bounds = boundsByWID[sample.windowID] ?? sample.bounds
            displayByWID[sample.windowID] = displayUUID(of: bounds)
            let spaceID = world.bridge.byWindow[sample.windowID] ?? 5
            spaceByWID[sample.windowID] = world.bridge.entries.first { $0.spaceID == spaceID }
        }
        let results = VerifyComparer.compare(snapshot: preserved, liveWindows: liveWindows,
                                             displayUUIDByWindowID: displayByWID,
                                             spaceEntryByWindowID: spaceByWID,
                                             liveSpaces: world.bridge.entries)
        XCTAssertEqual(results.count, 2)
        for result in results {
            XCTAssertEqual(result.verdict, .pass, "Verification after Undo must pass")
        }
    }

    // MARK: - A19 first-stage fullscreen skips and guidance

    /// A19 fixture: ordinary windows 101/202 plus fullscreen app 301 initially on A. Restore targets app 301 to B; fullscreen intent lives in Spaces, not snapshot.windows.
    func makeFullscreenWorld() -> UndoWorld {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [
                World.userSpace("A-uuid", index: 1),
                World.userSpace("B-uuid", index: 1),
                SnapshotSpace(displayUUID: "B-uuid", index: 2, kind: .fullscreen, fullscreenAppBundleID: "com.t.fs"),
            ],
            windows: [World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                           display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let initialSamples = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 202, bundleID: "com.t.other", title: "Extra",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.55, y: 0.55, w: 0.3, h: 0.3),
            // Fullscreen app 301 occupies A with full-display bounds on a background Space.
            CGWindowSample(windowID: 301, pid: 300, bundleID: "com.t.fs", title: "Full",
                           bounds: CGRect(origin: aOrigin, size: screenSize), isOnscreen: false),
        ]
        return UndoWorld(
            snapshot: snapshot,
            initialSamples: initialSamples,
            ax: UndoFakeAX(fullScreenIDs: [301]),
            bridge: FakeBridge(
                entries: [
                    World.entry("A-uuid", index: 1, id: 5),
                    World.entry("A-uuid", index: 2, id: 7, kind: 4),  // Fullscreen Space, kind=4 (spec §5.1).
                    World.entry("B-uuid", index: 1, id: 6),
                ],
                byWindow: [101: 5, 202: 5, 301: 7]),
            geometry: FakeGeometry(),
            fullscreen: FakeFullScreen(),
            log: LogSpy(),
            store: PresetStore(directory: try! makeTempDir()))
    }

    /// First-stage Undo cannot exit background fullscreen on B; skip 301 without AX/bridge writes, count pending guidance, and restore other windows.
    func testUndoFirstPassSkipsStuckFullscreenAppAndReportsExactText() throws {
        let world = makeFullscreenWorld()
        try makeEngine(world).restore(snapshot: world.snapshot)
        // Post-Restore fullscreen Space id8 on B replaces the destroyed old Space id7 on A.
        world.bridge.entries = [
            World.entry("A-uuid", index: 1, id: 5),
            World.entry("B-uuid", index: 1, id: 6),
            World.entry("B-uuid", index: 2, id: 8, kind: 4),
        ]
        world.bridge.byWindow[301] = 8
        let postRestoreSamples = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 202, bundleID: "com.t.other", title: "Extra",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.55, y: 0.55, w: 0.3, h: 0.3),
            CGWindowSample(windowID: 301, pid: 300, bundleID: "com.t.fs", title: "Full",
                           bounds: CGRect(origin: bOrigin, size: screenSize), isOnscreen: false),
        ]
        let movesBefore = world.bridge.moves.count
        let fsCallsBefore = world.fullscreen.calls.count

        let undo = try makeEngine(world, samples: postRestoreSamples).undo()

        // The first stage must neither set AXFullScreen=false nor bridge 301.
        XCTAssertEqual(world.fullscreen.calls.count, fsCallsBefore, "First-stage Undo must not write fullscreen state")
        let undoMoves = world.bridge.moves.dropFirst(movesBefore).flatMap(\.wids)
        XCTAssertFalse(undoMoves.contains(301), "First-stage Undo must not bridge fullscreen windows")
        XCTAssertEqual(undoMoves, [101, 202], "Restore other ordinary windows normally")

        // One pending fullscreen app counts as a skip, not a failure, and appears in guidance.
        XCTAssertEqual(undo.fullscreenPendingCount, 1)
        XCTAssertTrue(undo.isTwoStageFirstPass)
        XCTAssertEqual(undo.twoStageNotificationText(localization: Localization(language: .simplifiedChinese)),
                       "撤销完成。1 个全屏应用无法在后台退出全屏：请在对应屏幕按 Esc 退出全屏，"
                       + "然后再次点击「撤销上次恢复」完成剩余归位。")
        XCTAssertEqual(undo.okCount, 2)
        XCTAssertEqual(undo.skipCount, 1)
        XCTAssertEqual(undo.failCount, 0)
        XCTAssertTrue(world.log.all.contains {
            $0.contains("reason=fullscreen-exit-pending") && $0.contains("app=com.t.fs") },
            "Expected pending skip record: \(world.log.all)")

        // Retain the Undo Snapshot for stage two.
        let url = undoURL(world.store)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let preserved = try Snapshot.decode(from: Data(contentsOf: url))
        XCTAssertTrue(preserved.spaces.contains {
            $0.kind == .fullscreen && $0.fullscreenAppBundleID == "com.t.fs" },
            "The retained Undo Snapshot still contains fullscreen Spaces")
    }

    /// A formerly ordinary window made fullscreen by Restore also becomes first-stage pending without bridge/geometry writes.
    func testUndoFirstPassSkipsWindowPromotedToFullscreenByRestore() throws {
        // U has ordinary window 401 on A#1; S requests its app fullscreen on A.
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [
                World.userSpace("A-uuid", index: 1),
                World.userSpace("B-uuid", index: 1),
                SnapshotSpace(displayUUID: "A-uuid", index: 2, kind: .fullscreen, fullscreenAppBundleID: "com.t.x"),
            ],
            windows: [])
        let initialSamples = [
            World.sample(wid: 401, bundleID: "com.t.x", title: "X",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.2, h: 0.2),
            World.sample(wid: 202, bundleID: "com.t.other", title: "Extra",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.55, y: 0.55, w: 0.3, h: 0.3),
        ]
        let bridge = FakeBridge(
            entries: [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)],
            byWindow: [401: 5, 202: 5])
        let geometry = FakeGeometry(), fullscreen = FakeFullScreen(bridge: bridge), log = LogSpy()
        let store = PresetStore(directory: try! makeTempDir())
        func make(samples: [CGWindowSample]) -> RestoreEngine {
            RestoreEngine(store: store, spaces: bridge, enumerator: MutableEnumerator(samples),
                          ax: UndoFakeAX(), geometry: geometry, fullscreen: fullscreen,
                          minimize: FakeMinimize(), fullscreenSettleSeconds: 0,
                          displaysProvider: { World.displays() },
                          rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: log)
        }

        // Restore enters fullscreen without prepositioning because the window is already on its target display.
        try make(samples: initialSamples).restore(snapshot: snapshot)
        bridge.entries = [
            World.entry("A-uuid", index: 1, id: 5),
            World.entry("A-uuid", index: 2, id: 8, kind: 4),
            World.entry("B-uuid", index: 1, id: 6),
        ]
        bridge.byWindow[401] = 8
        let postRestoreSamples = [
            CGWindowSample(windowID: 401, pid: 400, bundleID: "com.t.x", title: "X",
                           bounds: CGRect(origin: aOrigin, size: screenSize), isOnscreen: false),
            World.sample(wid: 202, bundleID: "com.t.other", title: "Extra",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.55, y: 0.55, w: 0.3, h: 0.3),
        ]
        let movesBefore = bridge.moves.count
        let geometryBefore = geometry.calls.count

        let undo = try make(samples: postRestoreSamples).undo()

        // First-stage Undo marks 401 pending and writes neither bridging nor geometry.
        let undoMoves = bridge.moves.dropFirst(movesBefore).flatMap(\.wids)
        XCTAssertFalse(undoMoves.contains(401), "First-stage Undo must not bridge fullscreen windows")
        let undoGeometry = geometry.calls.dropFirst(geometryBefore).map(\.windowID)
        XCTAssertFalse(undoGeometry.contains(401), "First-stage Undo must not position fullscreen windows")
        XCTAssertEqual(undoGeometry, [202], "Only ordinary windows receive geometry")
        XCTAssertEqual(undo.fullscreenPendingCount, 1)
        XCTAssertNotNil(undo.twoStageNotificationText(localization: Localization(language: .simplifiedChinese)))
        XCTAssertEqual(undo.failCount, 0)
    }

    // MARK: - A19 second-stage completion and repeated Undo idempotency

    /// Full sequence: Restore fullscreen to B → pending Undo → user Esc → second Undo moves to A and enters fullscreen. Retain the snapshot throughout.
    func testSecondUndoAfterEscCompletesFullscreenRollback() throws {
        let world = makeFullscreenWorld()
        try makeEngine(world).restore(snapshot: world.snapshot)
        // First Undo sees 301 fullscreen on B in Space id8.
        world.bridge.entries = [
            World.entry("A-uuid", index: 1, id: 5),
            World.entry("B-uuid", index: 1, id: 6),
            World.entry("B-uuid", index: 2, id: 8, kind: 4),
        ]
        world.bridge.byWindow[301] = 8
        let afterRestore = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 202, bundleID: "com.t.other", title: "Extra",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.55, y: 0.55, w: 0.3, h: 0.3),
            CGWindowSample(windowID: 301, pid: 300, bundleID: "com.t.fs", title: "Full",
                           bounds: CGRect(origin: bOrigin, size: screenSize), isOnscreen: false),
        ]
        let first = try makeEngine(world, samples: afterRestore).undo()
        XCTAssertEqual(first.fullscreenPendingCount, 1, "First stage reports fullscreen pending work")
        let movesAfterFirst = world.bridge.moves.count
        let fsCallsAfterFirst = world.fullscreen.calls.count

        // Esc destroys the fullscreen Space and returns the window to ordinary B#1, making it movable.
        world.bridge.entries = [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)]
        world.bridge.byWindow[301] = 6
        let afterEsc = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 202, bundleID: "com.t.other", title: "Extra",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.55, y: 0.55, w: 0.3, h: 0.3),
            World.sample(wid: 301, bundleID: "com.t.fs", title: "Full",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.3, h: 0.3),
        ]

        // Second Undo uses the retained snapshot to move 301 to A#1 and set AXFullScreen=true.
        let second = try makeEngine(world, samples: afterEsc).undo()

        XCTAssertEqual(world.fullscreen.calls.count, fsCallsAfterFirst + 1, "Second stage writes fullscreen exactly once")
        XCTAssertEqual(world.fullscreen.calls.last?.windowID, 301)
        XCTAssertEqual(world.fullscreen.calls.last?.value, true, "Reenter fullscreen on the Undo target display")
        let secondMoves = world.bridge.moves.dropFirst(movesAfterFirst)
        XCTAssertEqual(secondMoves.flatMap(\.wids), [101, 202, 301],
                       "Second stage restores ordinary windows and prepositions 301 on A")
        XCTAssertEqual(secondMoves.last?.spaceID, 5, "Preposition 301 on existing A#1")
        let restoredSpace = world.bridge.entries.first { $0.spaceID == world.bridge.byWindow[301] }
        XCTAssertEqual(restoredSpace?.displayUUID, "A-uuid")
        XCTAssertEqual(restoredSpace?.kind, SpaceKind.fullscreen, "Create fullscreen Space on the target after placement")

        // No pending/failures/guidance remain, and geometry stops after fullscreen entry.
        XCTAssertEqual(second.fullscreenPendingCount, 0)
        XCTAssertNil(second.twoStageNotificationText(localization: Localization(language: .simplifiedChinese)))
        XCTAssertFalse(second.isTwoStageFirstPass)
        XCTAssertEqual(second.failCount, 0)

        // Retain the snapshot through both stages.
        XCTAssertTrue(FileManager.default.fileExists(atPath: undoURL(world.store).path))
    }

    /// Repeated Undo after fullscreen reaches its target display produces no pending work, Esc guidance, fullscreen writes, or failures.
    func testRepeatedUndoAfterCompletionIsHarmlessAndNeverRepeatsPending() throws {
        let world = makeFullscreenWorld()
        try makeEngine(world).restore(snapshot: world.snapshot)
        // Run first stage, Esc, and second stage as above.
        world.bridge.entries = [
            World.entry("A-uuid", index: 1, id: 5),
            World.entry("B-uuid", index: 1, id: 6),
            World.entry("B-uuid", index: 2, id: 8, kind: 4),
        ]
        world.bridge.byWindow[301] = 8
        let afterRestore = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 202, bundleID: "com.t.other", title: "Extra",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.55, y: 0.55, w: 0.3, h: 0.3),
            CGWindowSample(windowID: 301, pid: 300, bundleID: "com.t.fs", title: "Full",
                           bounds: CGRect(origin: bOrigin, size: screenSize), isOnscreen: false),
        ]
        _ = try makeEngine(world, samples: afterRestore).undo()
        world.bridge.entries = [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)]
        world.bridge.byWindow[301] = 6
        let afterEsc = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 202, bundleID: "com.t.other", title: "Extra",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.55, y: 0.55, w: 0.3, h: 0.3),
            World.sample(wid: 301, bundleID: "com.t.fs", title: "Full",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.3, h: 0.3),
        ]
        _ = try makeEngine(world, samples: afterEsc).undo()
        let fsCallsAfterSecond = world.fullscreen.calls.count

        // Final live state has 301 fullscreen on target A in new Space id9.
        world.bridge.entries = [
            World.entry("A-uuid", index: 1, id: 5),
            World.entry("A-uuid", index: 2, id: 9, kind: 4),
            World.entry("B-uuid", index: 1, id: 6),
        ]
        world.bridge.byWindow[301] = 9
        let rolledBack = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 202, bundleID: "com.t.other", title: "Extra",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.55, y: 0.55, w: 0.3, h: 0.3),
            CGWindowSample(windowID: 301, pid: 300, bundleID: "com.t.fs", title: "Full",
                           bounds: CGRect(origin: aOrigin, size: screenSize), isOnscreen: false),
        ]

        // Third and fourth Undo are successful no-ops for the already-correct fullscreen app.
        let third = try makeEngine(world, samples: rolledBack).undo()
        XCTAssertEqual(third.fullscreenPendingCount, 0, "Already-correct fullscreen apps need no Esc guidance")
        XCTAssertNil(third.twoStageNotificationText(localization: Localization(language: .simplifiedChinese)))
        XCTAssertEqual(third.failCount, 0)
        XCTAssertEqual(world.fullscreen.calls.count, fsCallsAfterSecond, "Do not rewrite an already-correct fullscreen state")

        let fourth = try makeEngine(world, samples: rolledBack).undo()
        XCTAssertEqual(fourth.fullscreenPendingCount, 0)
        XCTAssertEqual(fourth.failCount, 0)
        XCTAssertEqual(world.fullscreen.calls.count, fsCallsAfterSecond)
        XCTAssertEqual(world.log.all.filter { $0.contains("already-at-target") }.count, 2,
                       "Already-correct entries log already-at-target")
    }
}
