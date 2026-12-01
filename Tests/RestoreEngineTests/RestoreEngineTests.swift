@testable import Core
import AXFacade  // AXFacadeError.elementInvalid triggers deferred background geometry.
import RestoreEngine
import SpaceAdapter  // Classify L2 layerUnavailable separately from entry failures.
import SnapshotEngine
import XCTest

// Injected pipeline tests for absent apps, untouched extra windows, matching, Space targeting, and Undo Snapshot ordering.

final class RestorePipelineTests: XCTestCase {
    let aOrigin = CGPoint(x: 0, y: 0), bOrigin = CGPoint(x: 2000, y: 0)
    let screenSize = CGSize(width: 1000, height: 1000)

    /// Fixture: saved Doc targets A#1, Gone targets B#1 but its app exited; live Doc 101 moved to B#1 and Extra 202 is outside the snapshot.
    func makeWorld(bridgeAvailable: Bool = true) -> (snapshot: Snapshot, samples: [CGWindowSample],
                                                     bridge: FakeBridge, geometry: FakeGeometry,
                                                     log: LogSpy, store: PresetStore) {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("B-uuid", index: 1)],
            windows: [
                World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
                World.snapshotWindow(bundleID: "com.t.gone", title: "Gone", sibling: 0,
                                     display: "B-uuid", space: 1, x: 0.1, y: 0.1, w: 0.2, h: 0.2),
            ])
        let samples = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 202, bundleID: "com.t.other", title: "Extra",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.6, w: 0.3, h: 0.3),
        ]
        let bridge = FakeBridge(
            entries: [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)],
            byWindow: [101: 6, 202: 5],
            bridgeAvailable: bridgeAvailable)
        return (snapshot, samples, bridge, FakeGeometry(), LogSpy(),
                PresetStore(directory: try! makeTempDir()))
    }

    func makeEngine(_ world: (snapshot: Snapshot, samples: [CGWindowSample], bridge: FakeBridge,
                              geometry: FakeGeometry, log: LogSpy, store: PresetStore),
                    rotation: [CGDirectDisplayID: Int] = [1: 0, 2: 0],
                    ax: WindowAXProbing = FakeAX(),
                    store: PresetStore? = nil) -> RestoreEngine {
        RestoreEngine(
            store: store ?? world.store,
            spaces: world.bridge,
            enumerator: FakeEnumerator(world.samples),
            ax: ax,
            geometry: world.geometry,
            displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider(rotation),
            log: world.log)
    }

    // MARK: - A7/A8 and Undo Snapshot safety (spec §7.4)

    func testRestoreKeepsFourOverlappingWindowsOnTheirSavedSpacesAfterReordering() throws {
        var world = makeWorld()
        defer { try? FileManager.default.removeItem(at: world.store.directory) }
        let savedSpaces: [UInt32: Int64] = [101: 5, 102: 5, 103: 6, 104: 6]
        world.bridge.entries = [World.entry("A-uuid", index: 1, id: 5),
                                World.entry("A-uuid", index: 2, id: 6)]
        world.bridge.byWindow = savedSpaces
        func sample(_ id: UInt32) -> CGWindowSample {
            CGWindowSample(windowID: id, pid: 100, bundleID: "com.t.cursor", title: "Editor",
                           bounds: CGRect(origin: aOrigin, size: screenSize), isOnscreen: true,
                           launchDate: Date(timeIntervalSince1970: 1_700_000_000.123))
        }
        let composer = SnapshotComposer(spaces: world.bridge, ax: FakeAX())
        let snapshot = composer.compose(sample: [101, 102, 103, 104].map(sample),
                                        displays: World.displays(), capturedAt: Date())
        world.samples = [101, 103, 102, 104].map(sample)
        world.bridge.byWindow = [101: 6, 102: 6, 103: 5, 104: 5]

        let report = try makeEngine(world).restore(snapshot: Snapshot.decode(from: snapshot.encoded()))

        XCTAssertEqual(report.matchedCount, 4)
        XCTAssertEqual(world.bridge.byWindow, savedSpaces)
    }

    func testRestoreMovesMatchedSkipsQuitAppAndNeverTouchesOutOfSnapshotWindows() throws {
        let world = makeWorld()
        let engine = makeEngine(world)
        let key = Displays.topologyIdentity(of: World.displays(), rotation: { _ in 0 }).key
        let undoURL = world.store.undoURL(topologyKey: key)

        let report = try engine.restore(snapshot: world.snapshot)

        // A7: absent apps are never launched. Emit an L2 planning skip with snapshot target and unmatched wid=0.
        let skipLine = try XCTUnwrap(world.log.all.first {
            $0.contains("app=com.t.gone") && $0.contains("reason=app-not-running") },
            "Expected app-not-running skip: \(world.log.all)")
        XCTAssertTrue(skipLine.contains("[restore] L2 wid=0 app=com.t.gone action=move-to-space"),
                      "Expected stable skip fields and reason: \(skipLine)")
        XCTAssertTrue(skipLine.contains("target=B-uuid/1 before=- after=- result=skip"),
                      "Expected snapshot target and result=skip: \(skipLine)")
        XCTAssertTrue(world.bridge.moves.flatMap(\.wids).contains(101), "Bridge the matched window")

        // A8: live window 202 is outside the snapshot and receives no bridge or geometry writes.
        XCTAssertFalse(world.bridge.moves.flatMap(\.wids).contains(202), "Never bridge windows outside the snapshot")
        XCTAssertFalse(world.geometry.calls.map(\.windowID).contains(202), "Never position windows outside the snapshot")

        // Matched window 101 moves to A#1 (id5) with saved proportional geometry.
        XCTAssertEqual(world.bridge.moves.count, 1)
        XCTAssertEqual(world.bridge.moves[0].wids, [101])
        XCTAssertEqual(world.bridge.moves[0].spaceID, 5)
        XCTAssertEqual(world.geometry.calls, [FakeGeometry.Call(windowID: 101,
                                                          position: CGPoint(x: 100, y: 100),
                                                          size: CGSize(width: 400, height: 400))])

        // Expected counts: one success, one skip, zero failures, one match, and one untouched live window.
        XCTAssertEqual(report.okCount, 1)
        XCTAssertEqual(report.skipCount, 1)
        XCTAssertEqual(report.failCount, 0)
        XCTAssertEqual(report.matchedCount, 1)
        XCTAssertEqual(report.untouchedLiveCount, 1)

        // The Undo Snapshot contains pre-Restore live state, including extra windows.
        XCTAssertTrue(FileManager.default.fileExists(atPath: undoURL.path), "Persist the Undo Snapshot")
        let undo = try Snapshot.decode(from: Data(contentsOf: undoURL))
        XCTAssertEqual(undo.windows.count, 2, "Capture all pre-Restore live windows in Undo")
        XCTAssertTrue(undo.windows.contains { $0.bundleID == "com.t.other" })

        // The Undo Snapshot write record must precede the first L2 action.
        let undoIdx = try XCTUnwrap(world.log.all.firstIndex { $0.contains("/undo.json") && $0.contains("result=ok") })
        let firstActionIdx = try XCTUnwrap(world.log.all.firstIndex { $0.contains("[restore] L2") })
        XCTAssertLessThan(undoIdx, firstActionIdx, "Persist Undo before the first Restore action")
    }

    /// SkyLight shared work is denied throughout Restore and allowed again after completion.
    func testPipelineHoldsSkyLightSessionExclusively() throws {
        let world = makeWorld()
        let session = SkyLightSession()
        let engine = RestoreEngine(store: world.store, spaces: world.bridge,
                                   enumerator: FakeEnumerator(world.samples), ax: FakeAX(),
                                   geometry: world.geometry, session: session,
                                   displaysProvider: { World.displays() },
                                   rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: world.log)
        var sharedDuringPipeline: Int?? = .none
        world.geometry.onApply = { sharedDuringPipeline = .some(session.shared { 1 }) }
        try engine.restore(snapshot: world.snapshot)

        XCTAssertEqual(sharedDuringPipeline, .some(nil), "Deny shared work during the pipeline")
        XCTAssertEqual(session.shared { 1 }, 1, "Allow shared work after completion")
    }

    func testUndoWriteFailureAbortsBeforeAnyMutation() throws {
        // A regular file blocks the store directory, so atomic Undo writing fails and no windows move.
        let dir = try makeTempDir()
        try Data("blocker".utf8).write(to: dir.appendingPathComponent("snapshots"))
        let blockedStore = PresetStore(directory: dir.appendingPathComponent("snapshots"))

        let world = makeWorld()
        let engine = makeEngine(world, store: blockedStore)
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000)],
            spaces: [World.userSpace("A-uuid", index: 1)],
            windows: [World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                           display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        XCTAssertThrowsError(try engine.restore(snapshot: snapshot)) { error in
            guard case RestoreEngineError.undoSnapshotWriteFailed = error else {
                return XCTFail("Expected undoSnapshotWriteFailed")
            }
        }
        XCTAssertTrue(world.bridge.moves.isEmpty, "Abort without moving anything when Undo cannot be saved")
        XCTAssertTrue(world.geometry.calls.isEmpty)
    }
}

// MARK: - A12/A13 Space-count mismatch (spec §6.7)

extension RestorePipelineTests {
    func singleDisplayEngine(snapshot: Snapshot, samples: [CGWindowSample],
                             bridge: FakeBridge, geometry: FakeGeometry,
                             log: LogSpy, rotation: Int = 0) -> RestoreEngine {
        RestoreEngine(
            store: PresetStore(directory: try! makeTempDir()),
            spaces: bridge,
            enumerator: FakeEnumerator(samples),
            ax: FakeAX(),
            geometry: geometry,
            displaysProvider: { [Displays.Info(id: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                                               uuid: "A-uuid")] },
            rotationProvider: World.rotationProvider([1: rotation]),
            log: log)
    }

    func testSnapshotSpaceBeyondExistingMergesToNearestWithLog() throws {
        // A12: saved A#2 merges into existing A#1 (id5) with a space-merge record; never create a Space.
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000)],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("A-uuid", index: 2)],
            windows: [World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                           display: "A-uuid", space: 2, x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let samples = [World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                                    displayOrigin: aOrigin, displaySize: screenSize, x: 0.5, y: 0.1, w: 0.4, h: 0.4)]
        let bridge = FakeBridge(entries: [World.entry("A-uuid", index: 1, id: 5)], byWindow: [101: 5])
        let geometry = FakeGeometry()
        let log = LogSpy()
        let engine = singleDisplayEngine(snapshot: snapshot, samples: samples,
                                         bridge: bridge, geometry: geometry, log: log)

        let report = try engine.restore(snapshot: snapshot)

        XCTAssertEqual(bridge.moves.count, 1)
        XCTAssertEqual(bridge.moves[0].wids, [101])
        XCTAssertEqual(bridge.moves[0].spaceID, 5, "Merge into existing desktop one")
        XCTAssertTrue(log.all.contains { $0.contains("space-merge") && $0.contains("snapshotIndex=2 mergedTo=1") },
                      "Expected space-merge record, actual: \(log.all)")
        XCTAssertTrue(log.all.contains { $0.contains("action=move-to-space target=A-uuid/1") && $0.contains("result=ok") })
        XCTAssertEqual(report.okCount, 1); XCTAssertEqual(report.failCount, 0); XCTAssertEqual(report.skipCount, 0)
        XCTAssertEqual(geometry.calls.map(\.windowID), [101], "Position normally after merging")
    }

    func testCurrentSpacesBeyondSnapshotPlaceByIndexNormally() throws {
        // A13: extra live Spaces keep normal index targeting and produce no merge record.
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000)],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("A-uuid", index: 2),
                     World.userSpace("A-uuid", index: 3)],
            windows: [
                World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                     display: "A-uuid", space: 2, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
                World.snapshotWindow(bundleID: "com.t.b", title: "Term", sibling: 0,
                                     display: "A-uuid", space: 3, x: 0.5, y: 0.1, w: 0.4, h: 0.4),
            ])
        let samples = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.6, w: 0.4, h: 0.3),
            World.sample(wid: 102, bundleID: "com.t.b", title: "Term",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.5, y: 0.6, w: 0.4, h: 0.3),
        ]
        let bridge = FakeBridge(entries: [World.entry("A-uuid", index: 1, id: 5),
                                          World.entry("A-uuid", index: 2, id: 6),
                                          World.entry("A-uuid", index: 3, id: 7)],
                                byWindow: [101: 5, 102: 5])
        let geometry = FakeGeometry()
        let log = LogSpy()
        let engine = singleDisplayEngine(snapshot: snapshot, samples: samples,
                                         bridge: bridge, geometry: geometry, log: log)

        let report = try engine.restore(snapshot: snapshot)

        XCTAssertEqual(bridge.moves.count, 2)
        XCTAssertEqual(bridge.moves[0].wids, [101]); XCTAssertEqual(bridge.moves[0].spaceID, 6)
        XCTAssertEqual(bridge.moves[1].wids, [102]); XCTAssertEqual(bridge.moves[1].spaceID, 7)
        XCTAssertFalse(log.all.contains { $0.contains("space-merge") }, "Extra live desktops do not produce a merge record")
        XCTAssertEqual(report.okCount, 2); XCTAssertEqual(report.failCount, 0)
    }

    func testBridgeUnavailableSkipsMoveButStillPositions() throws {
        // Unavailable L2 emits degradation skips while L1 geometry continues.
        let world = makeWorld(bridgeAvailable: false)
        let engine = makeEngine(world)

        let report = try engine.restore(snapshot: world.snapshot)

        XCTAssertTrue(world.bridge.moves.isEmpty, "Unavailable L2 must not call bridging")
        XCTAssertTrue(world.log.all.contains {
            $0.contains("[restore] L2") && $0.contains("action=move-to-space") && $0.contains("result=skip") },
            "Expected L2 skip: \(world.log.all)")
        XCTAssertEqual(world.geometry.calls, [FakeGeometry.Call(windowID: 101,
                                                           position: CGPoint(x: 100, y: 100),
                                                           size: CGSize(width: 400, height: 400))],
                       "L1 geometry continues")
        XCTAssertEqual(report.okCount, 1, "Degraded skips are not failures")
        XCTAssertEqual(report.failCount, 0)
    }

    func testMinimizedLiveWindowRestoredViaL4AndSnapshotMinimizedEntryExpandedRestoredNormally() throws {
        // Live minimized windows use L4. Saved minimized windows that are currently expanded follow ordinary Restore without forced re-minimization.
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000)],
            spaces: [World.userSpace("A-uuid", index: 1)],
            windows: [
                World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
                World.snapshotWindow(bundleID: "com.t.b", title: "Mini", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.5, y: 0.1, w: 0.4, h: 0.4,
                                     minimized: true),
            ])
        let samples = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.6, w: 0.4, h: 0.3,
                         onscreen: false),  // CG marks minimized windows offscreen; AX provides minimized state.
            World.sample(wid: 102, bundleID: "com.t.b", title: "Mini",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.5, y: 0.6, w: 0.4, h: 0.3),
        ]
        let bridge = FakeBridge(entries: [World.entry("A-uuid", index: 1, id: 5)], byWindow: [101: 5, 102: 5])
        let geometry = FakeGeometry()
        let log = LogSpy()
        let engine = RestoreEngine(
            store: PresetStore(directory: try makeTempDir()),
            spaces: bridge, enumerator: FakeEnumerator(samples),
            ax: FakeAX(minimizedIDs: [101]),  // Window 101 is currently minimized.
            geometry: geometry,
            displaysProvider: { [Displays.Info(id: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                                               uuid: "A-uuid")] },
            rotationProvider: World.rotationProvider([1: 0]), log: log)

        let report = try engine.restore(snapshot: snapshot)

        // Window 101 is minimized and already on A#1; count success without direct bridging.
        XCTAssertTrue(bridge.directMinimizedMoves.isEmpty)
        // Only ordinary window 102 appears in the regular bridge list.
        XCTAssertEqual(bridge.moves.map(\.wids), [[102]])
        XCTAssertTrue(geometry.calls.map(\.windowID).contains(101) == false, "Do not change minimized-window geometry")

        // Window 102 is currently expanded, so restore geometry despite its saved minimized state.
        XCTAssertEqual(geometry.calls.map(\.windowID), [102])
        XCTAssertEqual(report.okCount, 2, "Both minimized and ordinary entries succeed")
        XCTAssertEqual(report.skipCount, 0)
        XCTAssertEqual(report.failCount, 0)
    }
}

// MARK: - L1 proportional geometry, rotation, and AX failures

extension RestorePipelineTests {
    /// Two-display fixture: live window 101 is on A and must move to saved display B.
    func makeCrossScreenWorld(capturedBOrientation: Int, currentBOrientation: Int,
                              geometryError: Error? = nil) -> (Snapshot, FakeBridge, FakeGeometry, LogSpy, RestoreEngine) {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: capturedBOrientation,
                                    x: 2000, y: 0, w: 1000, h: 500),
            ],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("B-uuid", index: 1)],
            windows: [World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                           display: "B-uuid", space: 1, x: 0.1, y: 0.2, w: 0.5, h: 0.6)])
        let samples = [World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                                    displayOrigin: aOrigin, displaySize: screenSize, x: 0.3, y: 0.3, w: 0.4, h: 0.4)]
        let bridge = FakeBridge(entries: [World.entry("A-uuid", index: 1, id: 5),
                                          World.entry("B-uuid", index: 1, id: 6)],
                                byWindow: [101: 5])
        let geometry = FakeGeometry()
        geometry.error = geometryError
        let log = LogSpy()
        let engine = RestoreEngine(
            store: PresetStore(directory: try! makeTempDir()),
            spaces: bridge, enumerator: FakeEnumerator(samples), ax: FakeAX(), geometry: geometry,
            displaysProvider: { [Displays.Info(id: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000), uuid: "A-uuid"),
                                    Displays.Info(id: 2, bounds: CGRect(x: 2000, y: 0, width: 1000, height: 500), uuid: "B-uuid")] },
            rotationProvider: World.rotationProvider([1: 0, 2: currentBOrientation]), log: log)
        return (snapshot, bridge, geometry, log, engine)
    }

    func testGeometryIsRatioTimesTargetDisplayBounds() throws {
        // With matching rotation, multiply normalized geometry by display B's absolute bounds.
        let (snapshot, bridge, geometry, log, engine) = makeCrossScreenWorld(
            capturedBOrientation: 0, currentBOrientation: 0)

        _ = try engine.restore(snapshot: snapshot)

        XCTAssertEqual(bridge.moves[0].spaceID, 6, "Bridge to display B's Space first")
        XCTAssertEqual(geometry.calls, [FakeGeometry.Call(windowID: 101,
                                                          position: CGPoint(x: 2000 + 0.1 * 1000, y: 0.2 * 500),
                                                          size: CGSize(width: 0.5 * 1000, height: 0.6 * 500))])
        XCTAssertTrue(log.all.contains { $0.contains("[restore] L1") && $0.contains("action=position")
            && $0.contains("result=ok") && $0.contains("target=B-uuid rot=0") },
            "Expected L1 success, actual: \(log.all)")
    }

    func testRotationChangeSwapsAxesBestEffort() throws {
        // A14: captured portrait versus current landscape swaps normalized axes (x,y,w,h) to (y,x,h,w).
        let (snapshot, _, geometry, log, engine) = makeCrossScreenWorld(
            capturedBOrientation: 90, currentBOrientation: 0)

        _ = try engine.restore(snapshot: snapshot)

        // Swapped geometry yields position (2200,50) and size (600,250).
        XCTAssertEqual(geometry.calls, [FakeGeometry.Call(windowID: 101,
                                                          position: CGPoint(x: 2200, y: 50),
                                                          size: CGSize(width: 600, height: 250))])
        XCTAssertTrue(log.all.contains { $0.contains("target=B-uuid rot=0") })
    }

    func testAXPermissionDeniedCountsFailAndLogs() throws {
        // AX permission failure after L2 produces an L1 failure, detail record, and failure count without aborting.
        let (snapshot, bridge, geometry, log, engine) = makeCrossScreenWorld(
            capturedBOrientation: 0, currentBOrientation: 0,
            geometryError: FakeAXPermissionError())

        let report = try engine.restore(snapshot: snapshot)

        XCTAssertEqual(bridge.moves.count, 1, "Completed L2 work remains valid after an L1 failure")
        XCTAssertTrue(log.all.contains { $0.contains("[restore] L1") && $0.contains("action=position")
            && $0.contains("result=fail") }, "Expected L1 failure, actual: \(log.all)")
        XCTAssertTrue(log.all.contains { $0.contains("[restore] detail") && $0.contains("action=position") },
            "Failure details use a separate record")
        XCTAssertEqual(report.failCount, 1)
        XCTAssertEqual(report.okCount, 0)
        XCTAssertEqual(report.skipCount, 0)
    }
}

// MARK: - A9/A10/A11 matching and one-shot idempotency

extension RestorePipelineTests {
    func testTitleMismatchFallsBackToGeometryWithinThreshold() throws {
        // A9: changed title still restores through Geometry Fallback.
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000)],
            spaces: [World.userSpace("A-uuid", index: 1)],
            windows: [World.snapshotWindow(bundleID: "com.t.a", title: "Old Tab", sibling: 0,
                                           display: "A-uuid", space: 1, x: 0.2, y: 0.3, w: 0.4, h: 0.4)])
        let samples = [World.sample(wid: 101, bundleID: "com.t.a", title: "New Tab",
                                    displayOrigin: aOrigin, displaySize: screenSize, x: 0.2, y: 0.3, w: 0.4, h: 0.4)]
        let bridge = FakeBridge(entries: [World.entry("A-uuid", index: 1, id: 5)], byWindow: [101: 5])
        let geometry = FakeGeometry()
        let log = LogSpy()
        let engine = singleDisplayEngine(snapshot: snapshot, samples: samples,
                                         bridge: bridge, geometry: geometry, log: log)

        let report = try engine.restore(snapshot: snapshot)

        XCTAssertEqual(geometry.calls.map(\.windowID), [101], "Position the Geometry Fallback match")
        XCTAssertEqual(report.matchedCount, 1)
        XCTAssertEqual(report.okCount, 1)
        XCTAssertTrue(log.all.contains { $0.contains("app=com.t.a") && $0.contains("action=position") })
    }

    func testTitleMismatchFarAwayStaysUntouched() throws {
        // A10: changed title outside the geometry threshold is conservatively skipped.
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000)],
            spaces: [World.userSpace("A-uuid", index: 1)],
            windows: [World.snapshotWindow(bundleID: "com.t.a", title: "Old Tab", sibling: 0,
                                           display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let samples = [World.sample(wid: 101, bundleID: "com.t.a", title: "New Tab",
                                    displayOrigin: aOrigin, displaySize: screenSize, x: 0.9, y: 0.9, w: 0.4, h: 0.4)]
        let bridge = FakeBridge(entries: [World.entry("A-uuid", index: 1, id: 5)], byWindow: [101: 5])
        let geometry = FakeGeometry()
        let log = LogSpy()
        let engine = singleDisplayEngine(snapshot: snapshot, samples: samples,
                                         bridge: bridge, geometry: geometry, log: log)

        let report = try engine.restore(snapshot: snapshot)

        XCTAssertTrue(bridge.moves.isEmpty)
        XCTAssertTrue(geometry.calls.isEmpty)
        XCTAssertTrue(log.all.contains { $0.contains("reason=unmatched") })
        XCTAssertEqual(report.skipCount, 1)
        XCTAssertEqual(report.untouchedLiveCount, 1)
    }

    func testSameTitleWindowsAlignBySiblingOrder() throws {
        // A11: same-app/title windows pair by live y-then-x Sibling Order and saved siblingIndex.
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("B-uuid", index: 1)],
            windows: [
                World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
                World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 1,
                                     display: "B-uuid", space: 1, x: 0.1, y: 0.5, w: 0.4, h: 0.4),
            ])
        // Window 111 is above window 222, giving sibling indices zero and one.
        let samples = [
            World.sample(wid: 222, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.5, w: 0.4, h: 0.4),
            World.sample(wid: 111, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
        ]
        let bridge = FakeBridge(entries: [World.entry("A-uuid", index: 1, id: 5),
                                          World.entry("B-uuid", index: 1, id: 6)],
                                byWindow: [111: 5, 222: 5])
        let geometry = FakeGeometry()
        let log = LogSpy()
        let engine = RestoreEngine(
            store: PresetStore(directory: try! makeTempDir()),
            spaces: bridge, enumerator: FakeEnumerator(samples), ax: FakeAX(), geometry: geometry,
            displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: log)

        let report = try engine.restore(snapshot: snapshot)

        // Sibling zero targets A#1; sibling one targets B#1.
        let byWid = Dictionary(uniqueKeysWithValues: bridge.moves.map { ($0.wids[0], $0.spaceID) })
        XCTAssertEqual(byWid[111], 5)
        XCTAssertEqual(byWid[222], 6)
        XCTAssertEqual(report.okCount, 2)
        XCTAssertEqual(report.failCount, 0)
    }

    func testRerunAfterRestoreIsStableNoDrift() throws {
        // Repeating a completed Restore preserves membership, geometry, and counts.
        let world = makeWorld()
        let engine = makeEngine(world)

        let first = try engine.restore(snapshot: world.snapshot)
        let stateAfterFirst = world.bridge.byWindow
        let geometryAfterFirst = world.geometry.calls

        let second = try engine.restore(snapshot: world.snapshot)

        XCTAssertEqual(world.bridge.byWindow, stateAfterFirst, "Repeated Restore preserves Space membership")
        XCTAssertEqual(world.geometry.calls.count, geometryAfterFirst.count * 2, "Repeated Restore writes identical geometry")
        XCTAssertEqual(world.geometry.calls.suffix(geometryAfterFirst.count), geometryAfterFirst,
                       "Repeated placement matches the first round's position and size")
        XCTAssertEqual(first.okCount, second.okCount)
        XCTAssertEqual(second.failCount, 0)
        XCTAssertEqual(second.skipCount, first.skipCount)
    }
}

// MARK: - L3 fullscreen last (A17)

extension RestorePipelineTests {
    func testFullscreenWriteAcceptedWithoutFullscreenSpaceMustNotReportSuccess() throws {
        // Model Notion accepting AXFullScreen without creating a fullscreen Space, reproducing false success.
        let world = makeFullscreenWorld()
        world.fs.createsSpace = false
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertEqual(report.failCount, 1, "Failure to enter fullscreen on the target display must be reported")
        XCTAssertFalse(world.log.all.contains {
            $0.contains("app=com.t.fs") && $0.contains("action=fullscreen") && $0.contains("result=ok")
        })
    }

    func testFullscreenStagesWindowFrameOnTargetBeforeEnteringFullscreen() throws {
        let world = makeFullscreenWorld()
        world.fs.onSet = {
            let placement = world.geometry.calls.first { $0.windowID == 202 }
            XCTAssertNotNil(placement, "Position on the target display before entering fullscreen")
            if let placement {
                XCTAssertTrue(World.displays()[1].bounds.contains(CGRect(origin: placement.position, size: placement.size)))
            }
        }
        let report = try world.engine.restore(snapshot: world.snapshot)
        XCTAssertEqual(report.failCount, 0)
        XCTAssertEqual(world.geometry.calls.filter { $0.windowID == 202 }.count, 1, "No geometry writes after entering fullscreen")
    }

    func testFullscreenOnWrongDisplayAfterWriteIsFailure() throws {
        let world = makeFullscreenWorld()
        world.fs.onSet = { world.bridge.byWindow[202] = 5 }
        let report = try world.engine.restore(snapshot: world.snapshot)
        XCTAssertEqual(report.failCount, 1)
        XCTAssertTrue(world.log.all.contains {
            $0.contains("reason=fullscreen-readback-mismatch") && $0.contains("disp=A-uuid")
        })
    }

    func testFullscreenPlacementFailureDoesNotEnterFullscreen() throws {
        let world = makeFullscreenWorld()
        world.geometry.error = AXFacadeError.elementInvalid
        _ = try world.engine.restore(snapshot: world.snapshot)
        XCTAssertTrue(world.fs.calls.isEmpty, "Never request fullscreen before target placement succeeds")
        XCTAssertTrue(world.log.all.contains {
            $0.contains("app=com.t.fs") && $0.contains("action=fullscreen") && $0.contains("result=fail")
        })
    }

    /// A17 fixture: ordinary Doc moves to A, fullscreen app 202 moves to B. Fullscreen intent is a Space bundle ID, not a window entry. leadingSamples can add companion windows before the main sample.
    func makeFullscreenWorld(fsWindowLive: Bool = true,
                             leadingSamples: [(sample: CGWindowSample, spaceID: Int64)] = [])
        -> (snapshot: Snapshot, bridge: FakeBridge,
                                                            geometry: FakeGeometry, fs: FakeFullScreen,
                                                            log: LogSpy, engine: RestoreEngine) {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [
                World.userSpace("A-uuid", index: 1),
                World.userSpace("B-uuid", index: 1),
                SnapshotSpace(displayUUID: "B-uuid", index: 2, kind: .fullscreen,
                              fullscreenAppBundleID: "com.t.fs"),
            ],
            windows: [World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                           display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        var samples = leadingSamples.map(\.sample) + [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
        ]
        if fsWindowLive {
            samples.append(World.sample(wid: 202, bundleID: "com.t.fs", title: "Full",
                                        displayOrigin: aOrigin, displaySize: screenSize,
                                        x: 0.0, y: 0.0, w: 1.0, h: 1.0))
        }
        var byWindow: [UInt32: Int64] = [101: 6]
        if fsWindowLive { byWindow[202] = 5 }
        for extra in leadingSamples { byWindow[extra.sample.windowID] = extra.spaceID }
        let bridge = FakeBridge(
            entries: [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)],
            byWindow: byWindow)
        let geometry = FakeGeometry()
        let fs = FakeFullScreen(bridge: bridge)
        let log = LogSpy()
        let engine = RestoreEngine(
            store: PresetStore(directory: try! makeTempDir()),
            spaces: bridge, enumerator: FakeEnumerator(samples),
            ax: FakeAX(), geometry: geometry,
            fullscreen: fs, minimize: FakeMinimize(), fullscreenSettleSeconds: 0,
            displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: log)
        return (snapshot, bridge, geometry, fs, log, engine)
    }

    func testFullscreenAppRestoredLastOntoSnapshotDisplayAndGeometryOnlyBeforeFullscreen() throws {
        // A17: restore the fullscreen app on its target display only after ordinary placement, then never touch its geometry again.
        let world = makeFullscreenWorld()
        let report = try world.engine.restore(snapshot: world.snapshot)

        // Move 101 to A#1 before prepositioning 202 on B#1.
        XCTAssertEqual(world.bridge.moves.map(\.wids), [[101], [202]], "Ordinary L2 precedes L3 prepositioning")
        XCTAssertEqual(world.bridge.moves.map(\.spaceID), [5, 6])

        // Position 202 while still ordinary; stop geometry writes after entering fullscreen.
        XCTAssertEqual(world.geometry.calls.map(\.windowID), [101, 202])

        // Set AXFullScreen=true exactly once for 202; background entry is supported.
        XCTAssertEqual(world.fs.calls.map(\.windowID), [202])
        XCTAssertEqual(world.fs.calls.map(\.value), [true])

        // L1 placement of 101 must precede L3 fullscreen for 202 (spec §6.8).
        let l1Idx = try XCTUnwrap(world.log.all.firstIndex {
            $0.contains("[restore] L1") && $0.contains("wid=101") && $0.contains("result=ok") })
        let l3Idx = try XCTUnwrap(world.log.all.firstIndex {
            $0.contains("[restore] L3") && $0.contains("action=fullscreen") && $0.contains("result=ok") })
        XCTAssertLessThan(l1Idx, l3Idx, "Fullscreen follows all ordinary placement on the display")

        // One ordinary entry and one fullscreen Space succeed with no skips or failures.
        XCTAssertEqual(report.okCount, 2)
        XCTAssertEqual(report.skipCount, 0)
        XCTAssertEqual(report.failCount, 0)
    }

    func testFullscreenSkipsPreMoveWhenSpaceAlreadyOnTargetDespiteStaleFrame() throws {
        // Space ownership overrides stale frames: 202 already belongs to B#1, so no bridge prepositioning is needed.
        let world = makeFullscreenWorld()
        world.bridge.byWindow[202] = 6
        _ = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertEqual(world.bridge.moves.map(\.wids), [[101]], "Already on target display; do not bridge again")
        XCTAssertTrue(world.geometry.calls.contains { $0.windowID == 202 }, "Correct Space membership still requires correcting a stale frame")
        XCTAssertEqual(world.fs.calls.map(\.windowID), [202])
    }
}

extension RestorePipelineTests {
    func testFullscreenLayerDegradedSkipsFullscreenButRestoresTheRest() throws {
        // Unavailable L3 leaves fullscreen apps untouched while L2/L1 continue.
        let world = makeFullscreenWorld()
        world.bridge.layerAvailability[.fullscreen] = false
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertTrue(world.fs.calls.isEmpty, "Unavailable L3 must not write fullscreen")
        XCTAssertEqual(world.bridge.moves.map(\.wids), [[101]], "Ordinary L2 continues")
        XCTAssertEqual(world.geometry.calls.map(\.windowID), [101], "L1 continues")
        XCTAssertFalse(world.bridge.moves.flatMap(\.wids).contains(202), "Unavailable layers leave fullscreen windows untouched")

        // Degraded fullscreen skips use wid=0 and the stable reason extension field.
        let skipLine = try XCTUnwrap(world.log.all.first {
            $0.contains("[restore] L3") && $0.contains("result=skip") && $0.contains("app=com.t.fs") })
        XCTAssertTrue(skipLine.contains("wid=0") && skipLine.contains("reason=fullscreen-layer-unavailable"),
                      "Actual: \(skipLine)")

        XCTAssertEqual(report.okCount, 1)
        XCTAssertEqual(report.skipCount, 1)
        XCTAssertEqual(report.failCount, 0, "Degraded skips are not failures")
    }

    func testFullscreenSkipsAsAppNotRunningWhenAppHasNoLiveWindow() throws {
        // A fullscreen app that exited is skipped without launching or other actions.
        let world = makeFullscreenWorld(fsWindowLive: false)
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertTrue(world.fs.calls.isEmpty)
        XCTAssertTrue(world.bridge.moves.flatMap(\.wids).contains(202) == false)
        let line = try XCTUnwrap(world.log.all.first {
            $0.contains("app=com.t.fs") && $0.contains("reason=app-not-running") })
        XCTAssertTrue(line.contains("result=skip") || line.contains("skip"), "Expected skip record")
        XCTAssertEqual(report.okCount, 1, "Only the ordinary window succeeds")
        XCTAssertEqual(report.skipCount, 1)
        XCTAssertEqual(report.failCount, 0)
    }
}

// MARK: - L4 minimized Restore (A16)

extension RestorePipelineTests {
    /// A16 fixture: minimized Mail 101 is on A#1 and must return to saved B#2.
    func makeMinimizedWorld() -> (snapshot: Snapshot, bridge: FakeBridge, geometry: FakeGeometry,
                                  mini: FakeMinimize, log: LogSpy, engine: RestoreEngine) {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [
                World.userSpace("A-uuid", index: 1),
                World.userSpace("B-uuid", index: 1),
                World.userSpace("B-uuid", index: 2),
            ],
            windows: [World.snapshotWindow(bundleID: "com.t.m", title: "Mail", sibling: 0,
                                           display: "B-uuid", space: 2, x: 0.1, y: 0.1, w: 0.4, h: 0.4,
                                           minimized: true)])
        let samples = [
            World.sample(wid: 101, bundleID: "com.t.m", title: "Mail",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.2, y: 0.2, w: 0.4, h: 0.3,
                         onscreen: false),
        ]
        let bridge = FakeBridge(entries: [
            World.entry("A-uuid", index: 1, id: 5),
            World.entry("B-uuid", index: 1, id: 6),
            World.entry("B-uuid", index: 2, id: 7),
        ], byWindow: [101: 5])
        let geometry = FakeGeometry()
        let mini = FakeMinimize()
        let log = LogSpy()
        let engine = RestoreEngine(
            store: PresetStore(directory: try! makeTempDir()),
            spaces: bridge, enumerator: FakeEnumerator(samples),
            ax: FakeAX(minimizedIDs: [101]), geometry: geometry,
            fullscreen: FakeFullScreen(), minimize: mini, fullscreenSettleSeconds: 0,
            displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: log)
        return (snapshot, bridge, geometry, mini, log, engine)
    }

    func testMinimizedWindowSentBackToSnapshotSpaceAndStaysMinimizedViaDirectBridge() throws {
        // Direct minimized bridging preserves minimized state without AXMinimized writes.
        let world = makeMinimizedWorld()
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertEqual(world.bridge.directMinimizedMoves.map(\.windowID), [101],
                       "Try direct minimized bridging first")
        XCTAssertEqual(world.bridge.directMinimizedMoves.map(\.spaceID), [7],
                       "Target is saved Space B#2 (id7)")
        XCTAssertTrue(world.mini.calls.isEmpty, "Direct success avoids AXMinimized writes")
        XCTAssertTrue(world.bridge.moves.isEmpty, "Do not use ordinary bridging")
        XCTAssertTrue(world.geometry.calls.isEmpty, "Do not change minimized-window geometry")
        XCTAssertEqual(world.bridge.byWindow[101], 7, "Membership reaches the saved Space")

        let l4 = try XCTUnwrap(world.log.all.first {
            $0.contains("[restore] L4") && $0.contains("action=minimize") })
        XCTAssertTrue(l4.contains("wid=101") && l4.contains("result=ok"), "Expected successful L4 record for window 101")

        XCTAssertEqual(report.okCount, 1)
        XCTAssertEqual(report.skipCount, 0)
        XCTAssertEqual(report.failCount, 0)
    }
}

extension RestorePipelineTests {
    func testMinimizedWindowFallsBackToUnminimizeBridgeReminimizeWhenDirectBridgeFails() throws {
        // If direct movement fails, unminimize → bridge → minimize preserves final semantics.
        let world = makeMinimizedWorld()
        world.bridge.minimizedDirectMoveFails = true
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertEqual(world.mini.calls.map(\.windowID), [101, 101])
        XCTAssertEqual(world.mini.calls.map(\.value), [false, true], "Unminimize, then minimize again")
        XCTAssertEqual(world.bridge.moves.map(\.wids), [[101]])
        XCTAssertEqual(world.bridge.moves.map(\.spaceID), [7], "Bridge to the saved Space after unminimizing")
        XCTAssertEqual(report.okCount, 1); XCTAssertEqual(report.failCount, 0); XCTAssertEqual(report.skipCount, 0)
    }

    func testMinimizedWindowCountsFailWhenFallbackBridgeIsSilentNoOp() throws {
        // A fallback bridge no-op counts failure but still attempts to restore minimized state.
        let world = makeMinimizedWorld()
        world.bridge.minimizedDirectMoveFails = true
        world.bridge.moveReturnsFalse = true
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertEqual(world.mini.calls.map(\.value), [false, true], "Preserve final minimized state")
        XCTAssertEqual(report.failCount, 1); XCTAssertEqual(report.okCount, 0)
        XCTAssertTrue(world.log.all.contains {
            $0.contains("[restore] L4") && $0.contains("result=fail") })
    }

    func testMinimizedWindowSkipsWhenBridgeLayerUnavailableInFallback() throws {
        // Unavailable L2 leaves the window re-minimized in place and counts a skip, not a failure.
        let world = makeMinimizedWorld()
        world.bridge.minimizedDirectMoveFails = true
        world.bridge.moveError = SpaceAdapterError.layerUnavailable(.bridge)
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertEqual(world.mini.calls.map(\.value), [false, true], "Leave the window minimized in place")
        XCTAssertEqual(report.skipCount, 1); XCTAssertEqual(report.failCount, 0); XCTAssertEqual(report.okCount, 0)
        XCTAssertTrue(world.log.all.contains {
            $0.contains("[restore] L4") && $0.contains("result=skip") })
    }

    func testMinimizedWindowCountsFailWhenBridgeMoveErrorsUnexpectedly() throws {
        // Other bridge errors count failures.
        let world = makeMinimizedWorld()
        world.bridge.minimizedDirectMoveFails = true
        world.bridge.moveError = FakeAXPermissionError()
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertEqual(report.failCount, 1); XCTAssertEqual(report.okCount, 0); XCTAssertEqual(report.skipCount, 0)
        XCTAssertTrue(world.log.all.contains { $0.contains("[restore] detail wid=101") })
    }

    func testMinimizedWindowCountsFailWhenUnminimizeWriteFails() throws {
        // Unminimize AX failure leaves the window minimized in place and counts failure.
        let world = makeMinimizedWorld()
        world.bridge.minimizedDirectMoveFails = true
        world.mini.error = FakeAXPermissionError()
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertEqual(world.mini.calls.map(\.value), [false], "Do not re-minimize after unminimizing itself fails")
        XCTAssertEqual(report.failCount, 1); XCTAssertEqual(report.okCount, 0); XCTAssertEqual(report.skipCount, 0)
    }
}

// MARK: - Independent Degradation Ladder layers

extension RestorePipelineTests {
    /// Mixed fixture: ordinary Doc 101, fullscreen app 202, and minimized Mail 301 across displays A and B.
    func makeMixedWorld() -> (snapshot: Snapshot, bridge: FakeBridge, geometry: FakeGeometry,
                              fs: FakeFullScreen, mini: FakeMinimize, log: LogSpy, engine: RestoreEngine) {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [
                World.userSpace("A-uuid", index: 1),
                World.userSpace("B-uuid", index: 1),
                World.userSpace("B-uuid", index: 2),
                SnapshotSpace(displayUUID: "B-uuid", index: 3, kind: .fullscreen,
                              fullscreenAppBundleID: "com.t.fs"),
            ],
            windows: [
                World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
                World.snapshotWindow(bundleID: "com.t.m", title: "Mail", sibling: 0,
                                     display: "B-uuid", space: 2, x: 0.1, y: 0.1, w: 0.4, h: 0.4,
                                     minimized: true),
            ])
        let samples = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 202, bundleID: "com.t.fs", title: "Full",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.0, y: 0.0, w: 1.0, h: 1.0),
            World.sample(wid: 301, bundleID: "com.t.m", title: "Mail",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.2, y: 0.2, w: 0.4, h: 0.3,
                         onscreen: false),
        ]
        let bridge = FakeBridge(entries: [
            World.entry("A-uuid", index: 1, id: 5),
            World.entry("B-uuid", index: 1, id: 6),
            World.entry("B-uuid", index: 2, id: 8),
        ], byWindow: [101: 6, 202: 5, 301: 5])
        let geometry = FakeGeometry()
        let fs = FakeFullScreen(bridge: bridge)
        let mini = FakeMinimize()
        let log = LogSpy()
        let engine = RestoreEngine(
            store: PresetStore(directory: try! makeTempDir()),
            spaces: bridge, enumerator: FakeEnumerator(samples),
            ax: FakeAX(minimizedIDs: [301]), geometry: geometry,
            fullscreen: fs, minimize: mini, fullscreenSettleSeconds: 0,
            displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: log)
        return (snapshot, bridge, geometry, fs, mini, log, engine)
    }

    func testMinimizedLayerUnavailableLeavesWindowUntouchedAsSkipWhileOthersProceed() throws {
        // Unavailable L4 leaves minimized windows untouched and counts skips.
        let world = makeMixedWorld()
        world.bridge.layerAvailability[.minimized] = false
        let report = try world.engine.restore(snapshot: world.snapshot)

        // Degraded L4 makes no direct, minimized-state, geometry, or bridge writes.
        XCTAssertTrue(world.bridge.directMinimizedMoves.isEmpty)
        XCTAssertTrue(world.mini.calls.isEmpty)
        XCTAssertFalse(world.geometry.calls.map(\.windowID).contains(301))
        XCTAssertFalse(world.bridge.moves.flatMap(\.wids).contains(301))

        let skip = try XCTUnwrap(world.log.all.first {
            $0.contains("[restore] L4") && $0.contains("action=minimize") && $0.contains("result=skip") })
        XCTAssertTrue(skip.contains("wid=301"), "Expected skip for window 301")

        // Other layers continue: 101 uses L2/L1 and 202 uses L3.
        XCTAssertEqual(world.bridge.moves.map(\.wids), [[101], [202]])
        XCTAssertEqual(world.geometry.calls.map(\.windowID), [101, 202])
        XCTAssertEqual(world.fs.calls.map(\.windowID), [202])

        XCTAssertEqual(report.okCount, 2, "Ordinary and fullscreen entries succeed")
        XCTAssertEqual(report.skipCount, 1, "Unavailable L4 counts a skip")
        XCTAssertEqual(report.failCount, 0, "Unavailable L4 is not an entry failure")
    }

    func testFullscreenLayerDegradedKeepsMinimizedLayerWorking() throws {
        // Unavailable fullscreen capability leaves L4 minimized restoration available.
        let world = makeMixedWorld()
        world.bridge.layerAvailability[.fullscreen] = false
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertTrue(world.fs.calls.isEmpty, "Unavailable L3 must not write fullscreen")
        XCTAssertFalse(world.bridge.moves.flatMap(\.wids).contains(202), "Do not preposition the fullscreen app")

        XCTAssertEqual(world.bridge.directMinimizedMoves.map(\.windowID), [301], "L4 continues normally")
        XCTAssertTrue(world.mini.calls.isEmpty, "Direct success needs no minimized-state writes")
        XCTAssertEqual(world.bridge.byWindow[301], 8, "Return to saved B#2")

        // L2 and L1 continue normally.
        XCTAssertEqual(world.bridge.moves.map(\.wids), [[101]])
        XCTAssertEqual(world.geometry.calls.map(\.windowID), [101])

        XCTAssertEqual(report.okCount, 2, "Ordinary and L4 entries succeed")
        XCTAssertEqual(report.skipCount, 1, "Unavailable L3 counts a skip")
        XCTAssertEqual(report.failCount, 0)
    }
}

// MARK: - Bridge timeout degradation

extension RestorePipelineTests {
    /// After the first move disables bridging, the second entry skips L2 but still receives L1 geometry.
    func testBridgeDegradedMidRunSkipsRemainingBridgeMovesButKeepsGeometry() throws {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("B-uuid", index: 1)],
            windows: [
                World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
                World.snapshotWindow(bundleID: "com.t.b", title: "Mail", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.5, y: 0.1, w: 0.4, h: 0.4),
            ])
        // Both live windows are on B#1 and need bridging back to A#1.
        let samples = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 202, bundleID: "com.t.b", title: "Mail",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.5, y: 0.1, w: 0.4, h: 0.4),
        ]
        let bridge = FakeBridge(
            entries: [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)],
            byWindow: [101: 6, 202: 6])
        bridge.degradeBridgeAfterMoves = 1  // Disable bridging after the first move to model timeout degradation.
        let geometry = FakeGeometry()
        let log = LogSpy()
        let engine = RestoreEngine(
            store: PresetStore(directory: try makeTempDir()),
            spaces: bridge, enumerator: FakeEnumerator(samples), ax: FakeAX(),
            geometry: geometry, displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: log)

        _ = try engine.restore(snapshot: snapshot)

        XCTAssertEqual(bridge.moves.count, 1, "Do not call bridging again after degradation")
        XCTAssertEqual(geometry.calls.count, 2, "Position both windows through L1")
        let skipLines = log.all.filter { $0.contains("[restore] L2") && $0.contains("result=skip") }
        XCTAssertEqual(skipLines.count, 1, "Skip remaining bridge entries after degradation")
    }
}

// MARK: - Pipeline deadline bounds completion latency

extension RestorePipelineTests {
    /// A bridge call exceeds the deadline; skip remaining entries and return within a bounded duration.
    func testPipelineDeadlineMarksRemainingItemsSkippedAndReturnsBounded() throws {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("B-uuid", index: 1)],
            windows: [
                World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
                World.snapshotWindow(bundleID: "com.t.b", title: "Mail", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.5, y: 0.1, w: 0.4, h: 0.4),
            ])
        let samples = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 202, bundleID: "com.t.b", title: "Mail",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.5, y: 0.1, w: 0.4, h: 0.4),
        ]
        let bridge = FakeBridge(
            entries: [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)],
            byWindow: [101: 6, 202: 6])
        // Each bridge call blocks for 0.3 seconds to simulate a stalled system call.
        bridge.moveHook = { Thread.sleep(forTimeInterval: 0.3) }
        let log = LogSpy()
        let engine = RestoreEngine(
            store: PresetStore(directory: try makeTempDir()),
            spaces: bridge, enumerator: FakeEnumerator(samples), ax: FakeAX(),
            geometry: FakeGeometry(),
            pipelineDeadlineSeconds: 0.1,
            displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: log)

        let start = Date()
        let report = try engine.restore(snapshot: snapshot)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(elapsed, 5.0, "The deadline bounds pipeline completion")
        XCTAssertTrue(log.all.contains { $0.contains("action=deadline") }, "Log deadline exhaustion")
        XCTAssertEqual(report.okCount + report.skipCount + report.failCount,
                       3, "Account for every entry: one success, one deadline skip, and one absent-entry skip")
    }
}

// MARK: - Deferred geometry for background AX-invisible windows

extension RestorePipelineTests {
    /// An elementInvalid L1 failure persists a pending one-shot geometry target.
    func testBackgroundWindowGeometryDeferredToPendingFile() throws {
        let deferred = DeferredGeometry(directory: try makeTempDir(), spaces: FakeBridge(entries: [], byWindow: [:]),
                                        session: SkyLightSession())
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("B-uuid", index: 1)],
            windows: [
                World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            ])
        let samples = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4,
                         onscreen: false),  // Background window absent from AX.
        ]
        let geometry = FakeGeometry()
        geometry.error = AXFacadeError.elementInvalid
        let log = LogSpy()
        let engine = RestoreEngine(
            store: PresetStore(directory: try makeTempDir()),
            spaces: FakeBridge(
                entries: [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)],
                byWindow: [101: 5]),
            enumerator: FakeEnumerator(samples), ax: FakeAX(),
            geometry: geometry, deferredGeometry: deferred,
            displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: log)

        _ = try engine.restore(snapshot: snapshot)

        let overrides = deferred.geometryOverrides()
        XCTAssertEqual(Array(overrides.keys), [101], "Persist deferred background geometry")
        XCTAssertEqual(overrides[101]?.displayUUID, "A-uuid")
        XCTAssertTrue(log.all.contains { $0.contains("offscreen-deferred") }, "Log deferred placement")
        XCTAssertTrue(log.all.contains { $0.contains("wid=101") && $0.contains("action=position") && $0.contains("result=skip") },
                      "Unattempted background L1 counts as skipped, not failed")
        XCTAssertTrue(geometry.calls.isEmpty, "Avoid AX writes for background windows")
    }

    /// Retry one failed SLS Space-list read instead of skipping all L2 work.
    func testSpaceListFirstReadFailureRetriesOnceAndRestoresL2() throws {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("B-uuid", index: 1)],
            windows: [
                World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                     display: "B-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            ])
        let samples = [
            World.sample(wid: 201, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
        ]
        let bridge = FakeBridge(
            entries: [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)],
            byWindow: [201: 6])
        bridge.managedSpacesFailures = 2  // Fail Undo capture's read and the pipeline's first read; retry succeeds.
        let log = LogSpy()
        let engine = RestoreEngine(
            store: PresetStore(directory: try makeTempDir()),
            spaces: bridge, enumerator: FakeEnumerator(samples), ax: FakeAX(),
            geometry: FakeGeometry(), displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: log)

        let report = try engine.restore(snapshot: snapshot)

        XCTAssertTrue(log.all.contains { $0.contains("action=space-list") && $0.contains("result=retry") },
                      "Log the first failed read; lines=\(log.all.joined(separator: " | "))")
        XCTAssertFalse(log.all.contains { $0.contains("result=failed detail=L2-will-skip") },
                       "Successful retry must not log final failure")
        let bridgeLine = log.all.first { $0.contains("wid=201") && $0.contains("move-to-space") }
        XCTAssertNotNil(bridgeLine, "L2 resumes after a successful retry")
        XCTAssertFalse(bridgeLine?.contains("result=skip") ?? true, "Do not skip all L2 work")
        _ = report
    }
}

extension RestorePipelineTests {
    /// Windows outside active Spaces defer geometry without attempting AX; active windows still receive L1 writes.
    func testWindowOnInactiveSpaceSkipsAXWriteToPending() throws {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("B-uuid", index: 1)],
            windows: [
                World.snapshotWindow(bundleID: "com.t.bg", title: "BG", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
                World.snapshotWindow(bundleID: "com.t.fg", title: "FG", sibling: 0,
                                     display: "B-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            ])
        let samples = [
            World.sample(wid: 301, bundleID: "com.t.bg", title: "BG",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 302, bundleID: "com.t.fg", title: "FG",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
        ]
        let bridge = FakeBridge(
            entries: [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)],
            byWindow: [301: 5, 302: 6])
        bridge.activeSpaces = [6]  // A#1 is inactive (301 background), B#1 active (302 visible).
        let geometry = FakeGeometry()
        let log = LogSpy()
        let engine = RestoreEngine(
            store: PresetStore(directory: try makeTempDir()),
            spaces: bridge, enumerator: FakeEnumerator(samples), ax: FakeAX(),
            geometry: geometry,
            displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: log)

        XCTAssertEqual((try? bridge.activeSpaceIDs()) ?? [], [6], "Use the injected active Space set")
        _ = try engine.restore(snapshot: snapshot)

        let calls = geometry.calls.map(\.windowID)
        XCTAssertFalse(calls.contains(301), "Do not write AX on a background Space")
        XCTAssertTrue(calls.contains(302), "Active Space windows still receive L1")
        XCTAssertTrue(log.all.contains { $0.contains("wid=301") && $0.contains("offscreen-deferred") },
                      "Log pending background geometry")
    }

    /// AX writes exceeding the timeout become deferred skips so notifications arrive promptly.
    func testSlowAXApplyTimesOutToPending() throws {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("B-uuid", index: 1)],
            windows: [
                World.snapshotWindow(bundleID: "com.t.slow", title: "Slow", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            ])
        let samples = [
            World.sample(wid: 401, bundleID: "com.t.slow", title: "Slow",
                         displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
        ]
        let bridge = FakeBridge(
            entries: [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)],
            byWindow: [401: 5])
        bridge.activeSpaces = [5]  // Active window uses the L1 AX path.
        let geometry = FakeGeometry()
        geometry.applyDelay = 2.5  // Exceeds the 1.5-second limit.
        let log = LogSpy()
        let engine = RestoreEngine(
            store: PresetStore(directory: try makeTempDir()),
            spaces: bridge, enumerator: FakeEnumerator(samples), ax: FakeAX(),
            geometry: geometry,
            displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: log)

        let report = try engine.restore(snapshot: snapshot)

        XCTAssertTrue(log.all.contains { $0.contains("ax-apply-timeout") }, "Log timed-out writes as deferred geometry")
        XCTAssertEqual(report.skipCount, 1, "Timeout counts as skipped, not failed")
        XCTAssertTrue(log.all.contains { $0.contains("wid=401") && $0.contains("result=skip") },
                      "L1 skip record")
    }

    /// Consume a pending target once; repeated application makes no second write.
    func testDeferredGeometryApplierConsumesPendingOnce() throws {
        let dir = try makeTempDir()
        let store = DeferredGeometryStore(directory: dir)
        store.save([PendingGeometryEntry(windowID: 7, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let geometry = FakeGeometry()
        let applier = DeferredGeometryApplier(store: store, writer: geometry,
                                              displaysProvider: { World.displays() }, log: LogSpy(),
                                              frameReader: { _ in nil })

        XCTAssertTrue(applier.applyIfPending(windowID: 7), "Found pending work")
        XCTAssertEqual(geometry.calls.count, 1)
        XCTAssertFalse(applier.applyIfPending(windowID: 7), "Consume once without repeated application")
        XCTAssertTrue(store.load().isEmpty, "Remove consumed work")
    }

    /// Read geometry back after AX success. An unchanged or rebounding frame remains retryable and logs the actual result.
    func testDeferredGeometryApplierVerifiesWriteByReadBack() throws {
        let dir = try makeTempDir()
        let store = DeferredGeometryStore(directory: dir)
        store.save([PendingGeometryEntry(windowID: 7, displayUUID: "A-uuid", x: 0, y: 0.05, w: 1, h: 0.95)])
        let geometry = FakeGeometry()
        let log = LogSpy()
        // On display A, target (0,50,1000,950); readback is 55 points too short near the Dock.
        let frame = Unchecked(CGRect(x: 0, y: 50, width: 1000, height: 895))
        let applier = DeferredGeometryApplier(store: store, writer: geometry,
                                              displaysProvider: { World.displays() }, log: log,
                                              frameReader: { _ in frame.value })

        XCTAssertTrue(applier.applyIfPending(windowID: 7))
        XCTAssertEqual(store.load().first?.failedAttempts, 1, "Mismatched readback remains pending with a failure count")
        XCTAssertTrue(log.all.contains { $0.contains("readback-mismatch") && $0.contains("h=895") },
                      "Record actual readback to diagnose Dock avoidance or rebound")

        frame.value = CGRect(x: 0, y: 50, width: 1000, height: 950)
        XCTAssertTrue(applier.applyIfPending(windowID: 7))
        XCTAssertTrue(store.load().isEmpty, "Matching readback consumes the entry")
    }

    /// Update pending work atomically per window/target so blocked old writes cannot remove a newer Restore's replacement target.
    func testDeferredGeometryApplierDoesNotClobberPendingWrittenDuringApply() throws {
        let dir = try makeTempDir()
        let store = DeferredGeometryStore(directory: dir)
        store.save([PendingGeometryEntry(windowID: 7, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4),
                    PendingGeometryEntry(windowID: 8, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let nextRound = [PendingGeometryEntry(windowID: 7, displayUUID: "A-uuid", x: 0.2, y: 0.2, w: 0.5, h: 0.5),
                         PendingGeometryEntry(windowID: 28801, displayUUID: "A-uuid", x: 0, y: 0.05, w: 1, h: 0.95)]
        let geometry = FakeGeometry()
        geometry.onApply = { store.save(nextRound) }  // New Restore replaces pending work while AX is blocked.
        let applier = DeferredGeometryApplier(store: store, writer: geometry,
                                              displaysProvider: { World.displays() }, log: LogSpy(),
                                              frameReader: { _ in nil })

        XCTAssertTrue(applier.applyIfPending(windowID: 7))
        XCTAssertEqual(store.load(), nextRound, "Preserve the new round's pending targets")

        store.save([PendingGeometryEntry(windowID: 8, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        geometry.error = AXFacadeError.elementInvalid
        XCTAssertTrue(applier.applyIfPending(windowID: 8))
        XCTAssertEqual(store.load(), nextRound, "Failure accounting must not reinsert stale work")
    }

    /// Retain elementInvalid failures after Space switching until the retry limit instead of dropping geometry permanently.
    func testDeferredGeometryApplierRetriesFailedWriteUpToLimit() throws {
        let dir = try makeTempDir()
        let store = DeferredGeometryStore(directory: dir)
        store.save([PendingGeometryEntry(windowID: 7, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let geometry = FakeGeometry()
        geometry.error = AXFacadeError.elementInvalid
        let applier = DeferredGeometryApplier(store: store, writer: geometry,
                                              displaysProvider: { World.displays() }, log: LogSpy(),
                                              frameReader: { _ in nil })

        for attempt in 1..<DeferredGeometryApplier.maxAttempts {
            XCTAssertTrue(applier.applyIfPending(windowID: 7))
            XCTAssertEqual(store.load().map(\.windowID), [7], "Retain failed work after attempt \(attempt) until the retry limit")
        }
        geometry.error = nil
        XCTAssertTrue(applier.applyIfPending(windowID: 7))
        XCTAssertEqual(geometry.calls.count, DeferredGeometryApplier.maxAttempts, "Single-window application does not fast-retry")
        XCTAssertTrue(store.load().isEmpty, "Consume on success")

        store.save([PendingGeometryEntry(windowID: 8, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        geometry.error = AXFacadeError.elementInvalid
        for _ in 0..<DeferredGeometryApplier.maxAttempts { applier.applyIfPending(windowID: 8) }
        XCTAssertTrue(store.load().isEmpty, "Discard at the bounded attempt limit")
    }

    /// Fast batch retries rebuild AX indices during animations without consuming the failure budget or waiting for another poll.
    func testBatchApplyQuickRetriesAXMissingWindowsWithoutSpendingAttempt() throws {
        let dir = try makeTempDir()
        let store = DeferredGeometryStore(directory: dir)
        store.save([PendingGeometryEntry(windowID: 7, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let geometry = FakeGeometry()
        geometry.error = AXFacadeError.elementInvalid
        geometry.onApply = { [unowned geometry] in
            if geometry.calls.count == 2 { geometry.error = nil }  // The window appears in AX on the third round.
        }
        let log = LogSpy()
        let applier = DeferredGeometryApplier(store: store, writer: geometry,
                                              displaysProvider: { World.displays() }, log: log,
                                              frameReader: { _ in nil })

        applier.applyPending(windowIDs: [7], shouldYield: { false })

        XCTAssertEqual(geometry.calls.count, 3)
        XCTAssertTrue(store.load().isEmpty, "Fast-retry success consumes the entry")
        XCTAssertFalse(log.all.contains { $0.contains("result=fail") }, "Fast retries do not count individual failures")
    }

    /// Index once per batch round and retry only missing windows, avoiding repeated serialized AX enumerations for same-app windows.
    func testBatchApplyPreparesIndexOncePerRoundAndRetriesOnlyMissingWindows() throws {
        let dir = try makeTempDir()
        let store = DeferredGeometryStore(directory: dir)
        store.save([PendingGeometryEntry(windowID: 7, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4),
                    PendingGeometryEntry(windowID: 8, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let geometry = WindowFailingGeometry(failing: [8: AXFacadeError.elementInvalid])
        let applier = DeferredGeometryApplier(store: store, writer: geometry,
                                              displaysProvider: { World.displays() }, log: LogSpy(),
                                              frameReader: { _ in nil })

        applier.applyPending(windowIDs: [7, 8], shouldYield: { false })

        let rounds = 1 + DeferredGeometryApplier.elementInvalidQuickRetries
        XCTAssertEqual(geometry.prepared, [[7, 8]] + Array(repeating: [8], count: rounds - 1),
                       "Index only missing windows once per round")
        XCTAssertEqual(geometry.calls(for: 7), 1, "Do not retry successful windows")
        XCTAssertEqual(geometry.calls(for: 8), rounds)
        XCTAssertEqual(store.load().map(\.windowID), [8])
        XCTAssertEqual(store.load().first?.failedAttempts, 1, "A batch's exhausted fast retries count one failure")
    }

    /// Non-elementInvalid errors count failures immediately without fast retries.
    func testBatchApplyDoesNotQuickRetryOtherErrors() throws {
        let dir = try makeTempDir()
        let store = DeferredGeometryStore(directory: dir)
        store.save([PendingGeometryEntry(windowID: 8, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let geometry = WindowFailingGeometry(failing: [8: AXFacadeError.failure(code: -25200)])
        let applier = DeferredGeometryApplier(store: store, writer: geometry,
                                              displaysProvider: { World.displays() }, log: LogSpy(),
                                              frameReader: { _ in nil })

        applier.applyPending(windowIDs: [8], shouldYield: { false })

        XCTAssertEqual(geometry.calls(for: 8), 1)
        XCTAssertEqual(store.load().first?.failedAttempts, 1)
    }

    /// A slow window must not block other windows in the deferred batch.
    func testBatchApplySlowEntryDoesNotBlockOthers() throws {
        let dir = try makeTempDir()
        let store = DeferredGeometryStore(directory: dir)
        store.save([PendingGeometryEntry(windowID: 1, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4),
                    PendingGeometryEntry(windowID: 2, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let finished = Unchecked([UInt32: Date]())
        let lock = NSLock()
        let applier = DeferredGeometryApplier(store: store, writer: FakeGeometry(),
                                              displaysProvider: { World.displays() }, log: LogSpy(),
                                              frameReader: { wid in
                                                  if wid == 1 { Thread.sleep(forTimeInterval: 0.6) }  // Slow window.
                                                  lock.lock(); finished.value[wid] = Date(); lock.unlock()
                                                  return nil
                                              })
        let start = Date()

        applier.applyPending(windowIDs: [1, 2], shouldYield: { false })

        XCTAssertLessThan(finished.value[2]?.timeIntervalSince(start) ?? .infinity, 0.3, "A slow window must not block other windows")
        XCTAssertNotNil(finished.value[1])
    }

    /// If Restore starts during a retry delay, do not rebuild an AX index or compete with the pipeline.
    func testBatchApplyRechecksYieldAfterRetrySleep() throws {
        let dir = try makeTempDir()
        let store = DeferredGeometryStore(directory: dir)
        store.save([PendingGeometryEntry(windowID: 8, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let geometry = WindowFailingGeometry(failing: [8: AXFacadeError.elementInvalid])
        let applier = DeferredGeometryApplier(store: store, writer: geometry,
                                              displaysProvider: { World.displays() }, log: LogSpy(),
                                              frameReader: { _ in nil })
        var yieldChecks = 0
        // The first round checks entry/start; the second passes entry but yields after its delay.
        applier.applyPending(windowIDs: [8], shouldYield: { yieldChecks += 1; return yieldChecks >= 4 })

        XCTAssertEqual(geometry.prepared.count, 1, "Check yielding after waiting before rebuilding the index")
    }

    func testBatchApplyYieldsWhenRestoreStarts() throws {
        let dir = try makeTempDir()
        let store = DeferredGeometryStore(directory: dir)
        store.save([PendingGeometryEntry(windowID: 1, displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let geometry = FakeGeometry()
        let applier = DeferredGeometryApplier(store: store, writer: geometry,
                                              displaysProvider: { World.displays() }, log: LogSpy(),
                                              frameReader: { _ in nil })

        applier.applyPending(windowIDs: [1], shouldYield: { true })

        XCTAssertTrue(geometry.calls.isEmpty, "Yield to the active Restore pipeline")
    }
}

/// Per-window geometry failures record each batch's prepared set and write attempts.
private final class WindowFailingGeometry: WindowGeometryWriting, @unchecked Sendable {
    private let lock = NSLock()
    private let failing: [UInt32: Error]
    private var _prepared: [[UInt32]] = []
    private var _calls: [UInt32: Int] = [:]
    init(failing: [UInt32: Error]) { self.failing = failing }
    var prepared: [[UInt32]] { lock.lock(); defer { lock.unlock() }; return _prepared }
    func calls(for wid: UInt32) -> Int { lock.lock(); defer { lock.unlock() }; return _calls[wid] ?? 0 }
    func prepare(windowIDs: [UInt32]) {
        lock.lock(); _prepared.append(windowIDs.sorted()); lock.unlock()
    }
    func apply(windowID: UInt32, position: CGPoint, size: CGSize) throws {
        lock.lock(); _calls[windowID, default: 0] += 1; lock.unlock()
        if let error = failing[windowID] { throw error }
    }
}

private final class Unchecked<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

// MARK: - Cooperative cancellation preserves completed moves

extension RestorePipelineTests {
    /// Cancellation during the first bridge move skips remaining moves/geometry, marks the report cancelled, and retains Undo.
    func testCancellationStopsRemainingItemsAndKeepsUndoSnapshot() throws {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("B-uuid", index: 1)],
            windows: [
                World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
                World.snapshotWindow(bundleID: "com.t.b", title: "Mail", sibling: 0,
                                     display: "A-uuid", space: 1, x: 0.5, y: 0.1, w: 0.4, h: 0.4),
            ])
        let samples = [
            World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4),
            World.sample(wid: 202, bundleID: "com.t.b", title: "Mail",
                         displayOrigin: bOrigin, displaySize: screenSize, x: 0.5, y: 0.1, w: 0.4, h: 0.4),
        ]
        let bridge = FakeBridge(
            entries: [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)],
            byWindow: [101: 6, 202: 6])
        let cancellation = RestoreCancellation()
        bridge.moveHook = { cancellation.cancel() }  // Topology changes during the first window move.
        let geometry = FakeGeometry()
        let log = LogSpy()
        let store = PresetStore(directory: try makeTempDir())
        let engine = RestoreEngine(
            store: store, spaces: bridge, enumerator: FakeEnumerator(samples), ax: FakeAX(),
            geometry: geometry,
            displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: log)

        let report = try engine.restore(snapshot: snapshot, preserveUndo: false, cancellation: cancellation)

        XCTAssertTrue(report.cancelled, "Mark the report cancelled")
        XCTAssertEqual(bridge.moves.count, 1, "Stop subsequent moves without undoing completed moves")
        XCTAssertTrue(geometry.calls.isEmpty, "Stop geometry writes after cancellation")
        XCTAssertTrue(log.all.contains { $0.contains("[restore] action=cancelled") }, "Log cancellation")
        let key = Displays.topologyIdentity(of: World.displays(), rotation: { _ in 0 }).key
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.undoURL(topologyKey: key).path),
                      "Retain the usable Undo Snapshot")
    }

    /// An uncancelled token does not alter pipeline behavior.
    func testUncancelledTokenRunsFullPipeline() throws {
        let world = makeWorld()
        let engine = makeEngine(world)
        let report = try engine.restore(snapshot: world.snapshot, preserveUndo: false,
                                        cancellation: RestoreCancellation())
        XCTAssertFalse(report.cancelled)
        XCTAssertEqual(report.okCount, 1)
    }
}

// MARK: - L4 batch direct movement by target Space

extension RestorePipelineTests {
    /// Saved minimized windows 101–103 target B#2, 104 targets B#1; all are currently on A#1.
    func makeMultiMinimizedWorld() -> (snapshot: Snapshot, bridge: FakeBridge, mini: FakeMinimize,
                                       log: LogSpy, engine: RestoreEngine) {
        let apps: [(UInt32, String, Int)] = [(101, "com.t.a", 2), (102, "com.t.b", 2), (103, "com.t.c", 2),
                                             (104, "com.t.d", 1)]
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000),
            ],
            spaces: [
                World.userSpace("A-uuid", index: 1),
                World.userSpace("B-uuid", index: 1),
                World.userSpace("B-uuid", index: 2),
            ],
            windows: apps.map {
                World.snapshotWindow(bundleID: $0.1, title: "W", sibling: 0, display: "B-uuid", space: $0.2,
                                     x: 0.1, y: 0.1, w: 0.4, h: 0.4, minimized: true)
            })
        let samples = apps.map {
            World.sample(wid: $0.0, bundleID: $0.1, title: "W", displayOrigin: aOrigin, displaySize: screenSize,
                         x: 0.2, y: 0.2, w: 0.4, h: 0.3, onscreen: false)
        }
        let bridge = FakeBridge(entries: [
            World.entry("A-uuid", index: 1, id: 5),
            World.entry("B-uuid", index: 1, id: 6),
            World.entry("B-uuid", index: 2, id: 7),
        ], byWindow: [101: 5, 102: 5, 103: 5, 104: 5])
        let mini = FakeMinimize()
        let log = LogSpy()
        let engine = RestoreEngine(
            store: PresetStore(directory: try! makeTempDir()),
            spaces: bridge, enumerator: FakeEnumerator(samples),
            ax: FakeAX(minimizedIDs: [101, 102, 103, 104]), geometry: FakeGeometry(),
            fullscreen: FakeFullScreen(), minimize: mini, fullscreenSettleSeconds: 0,
            displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: log)
        return (snapshot, bridge, mini, log, engine)
    }

    func testMinimizedWindowsSharingTargetSpaceBridgeOnceThenFallBackPerWindow() throws {
        let world = makeMultiMinimizedWorld()
        world.bridge.minimizedDirectMoveFailIDs = [102]
        let report = try world.engine.restore(snapshot: world.snapshot)

        let batches = world.bridge.directMinimizedBatches
        XCTAssertEqual(batches.count, 2, "Group direct movement by target Space")
        XCTAssertEqual(batches.first { $0.spaceID == 7 }.map { Set($0.wids) }, [101, 102, 103])
        XCTAssertEqual(batches.first { $0.spaceID == 6 }.map(\.wids), [104])

        // Only unmoved window 102 falls back individually; other windows avoid AXMinimized writes.
        XCTAssertEqual(world.mini.calls.map(\.windowID), [102, 102])
        XCTAssertEqual(world.mini.calls.map(\.value), [false, true])
        XCTAssertEqual(world.bridge.moves.map(\.wids), [[102]])
        XCTAssertEqual(world.bridge.moves.map(\.spaceID), [7])

        // Per-window diagnostic and count semantics remain unchanged.
        let l4 = world.log.all.filter { $0.contains("[restore] L4") && $0.contains("action=minimize") }
        XCTAssertEqual(l4.count, 4, "Expected successful L4 record for window 101")
        for wid in [101, 102, 103, 104] {
            XCTAssertTrue(l4.contains { $0.contains("wid=\(wid)") && $0.contains("result=ok") }, "wid=\(wid)：\(l4)")
        }
        XCTAssertEqual(report.okCount, 4); XCTAssertEqual(report.failCount, 0); XCTAssertEqual(report.skipCount, 0)
    }
}
