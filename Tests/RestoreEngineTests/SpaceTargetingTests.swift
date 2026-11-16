@testable import Core
import RestoreEngine
import SpaceAdapter
import XCTest

// Target Spaces by per-display desktop ordinal, avoid bridging fullscreen windows, and reset no-op degradation each round. Covers desktop rearrangement during disconnected-display use.

extension RestorePipelineTests {
    static func fullscreenSpace(_ displayUUID: String, index: Int, app: String) -> SnapshotSpace {
        SnapshotSpace(displayUUID: displayUUID, index: index, kind: .fullscreen, fullscreenAppBundleID: app)
    }

    /// One-display fixture: saved user/user/fullscreen/fullscreen becomes live user/fullscreen/fullscreen/user.
    func reorderedFullscreenWorld() -> (snapshot: Snapshot, bridge: FakeBridge) {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000)],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("A-uuid", index: 2),
                     Self.fullscreenSpace("A-uuid", index: 3, app: "com.t.fs1"),
                     Self.fullscreenSpace("A-uuid", index: 4, app: "com.t.fs2")],
            windows: [World.snapshotWindow(bundleID: "com.t.chat", title: "Chat", sibling: 0,
                                           display: "A-uuid", space: 2, x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let bridge = FakeBridge(
            entries: [World.entry("A-uuid", index: 1, id: 11),
                      World.entry("A-uuid", index: 2, id: 12, kind: SpaceKind.fullscreen),
                      World.entry("A-uuid", index: 3, id: 13, kind: SpaceKind.fullscreen),
                      World.entry("A-uuid", index: 4, id: 14)],
            byWindow: [101: 11])
        return (snapshot, bridge)
    }

    func testSnapshotSecondDesktopTargetsLiveSecondUserDesktopNotSameIndexFullscreen() throws {
        let world = reorderedFullscreenWorld()
        let samples = [World.sample(wid: 101, bundleID: "com.t.chat", title: "Chat",
                                    displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4)]
        let log = LogSpy()
        let engine = singleDisplayEngine(snapshot: world.snapshot, samples: samples,
                                         bridge: world.bridge, geometry: FakeGeometry(), log: log)

        try engine.restore(snapshot: world.snapshot)

        // Saved second desktop targets the live second desktop at index four, not the fullscreen Space at index two.
        XCTAssertEqual(world.bridge.moves.map(\.spaceID), [14])
        XCTAssertFalse(log.all.contains { $0.contains("space-merge") }, "Equal desktop counts do not constitute a merge")
    }

    func testUserDesktopShortageMergesIntoLastLiveUserDesktopNeverFullscreen() throws {
        // Excess saved desktops merge into the only live desktop; never target a fullscreen Space.
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000)],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("A-uuid", index: 2),
                     World.userSpace("A-uuid", index: 3)],
            windows: [World.snapshotWindow(bundleID: "com.t.chat", title: "Chat", sibling: 0,
                                           display: "A-uuid", space: 3, x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let bridge = FakeBridge(
            entries: [World.entry("A-uuid", index: 1, id: 11),
                      World.entry("A-uuid", index: 2, id: 12, kind: SpaceKind.fullscreen)],
            byWindow: [101: 11])
        let samples = [World.sample(wid: 101, bundleID: "com.t.chat", title: "Chat",
                                    displayOrigin: aOrigin, displaySize: screenSize, x: 0.1, y: 0.1, w: 0.4, h: 0.4)]
        let log = LogSpy()
        let engine = singleDisplayEngine(snapshot: snapshot, samples: samples,
                                         bridge: bridge, geometry: FakeGeometry(), log: log)

        try engine.restore(snapshot: snapshot)

        XCTAssertEqual(bridge.moves.map(\.spaceID), [11])
        XCTAssertTrue(log.all.contains { $0.contains("space-merge") && $0.contains("snapshotIndex=3 mergedTo=1") },
                      "Expected space-merge record, actual: \(log.all)")
    }

    func testLiveWindowInFullscreenSpaceIsSkippedWithoutBridgeOrGeometry() throws {
        // A saved ordinary window currently in fullscreen is wholly skipped because bridge/geometry writes cannot move it.
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000)],
            spaces: [World.userSpace("A-uuid", index: 1)],
            windows: [World.snapshotWindow(bundleID: "com.t.notes", title: "Notes", sibling: 0,
                                           display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let bridge = FakeBridge(
            entries: [World.entry("A-uuid", index: 1, id: 11),
                      World.entry("A-uuid", index: 2, id: 12, kind: SpaceKind.fullscreen)],
            byWindow: [101: 12])
        let samples = [World.sample(wid: 101, bundleID: "com.t.notes", title: "Notes",
                                    displayOrigin: aOrigin, displaySize: screenSize, x: 0, y: 0, w: 1, h: 1)]
        let geometry = FakeGeometry()
        let log = LogSpy()
        let engine = singleDisplayEngine(snapshot: snapshot, samples: samples,
                                         bridge: bridge, geometry: geometry, log: log)

        let report = try engine.restore(snapshot: snapshot)

        XCTAssertTrue(bridge.moves.isEmpty, "Do not bridge live fullscreen windows")
        XCTAssertTrue(geometry.calls.isEmpty, "Do not position live fullscreen windows")
        XCTAssertEqual(report.skipCount, 1)
        XCTAssertEqual(report.okCount, 0)
        XCTAssertEqual(report.failCount, 0)
        XCTAssertTrue(log.all.contains { $0.contains("wid=101") && $0.contains("reason=live-fullscreen") },
                      "Expected live-fullscreen skip, actual: \(log.all)")
    }

    func testBridgeNoOpSkipsRestOfRoundButNextRoundBridgesAgain() throws {
        // A first-move no-op skips later L2 work in this round; the next round retries bridging.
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
        bridge.moveReturnsFalse = true
        let engine = RestoreEngine(
            store: PresetStore(directory: try makeTempDir()),
            spaces: bridge, enumerator: FakeEnumerator(samples), ax: FakeAX(),
            geometry: FakeGeometry(), displaysProvider: { World.displays() },
            rotationProvider: World.rotationProvider([1: 0, 2: 0]), log: LogSpy())

        try engine.restore(snapshot: snapshot)
        XCTAssertEqual(bridge.moves.count, 1, "Skip remaining bridging after this round's no-op")

        bridge.moveReturnsFalse = false
        try engine.restore(snapshot: snapshot)
        XCTAssertEqual(bridge.moves.count, 3, "Retry both windows in a new round")
    }

    func testFullscreenPreMoveLandsOnUserDesktopNotAnotherAppsFullscreenSpace() throws {
        // L3 prepositioning chooses B's desktop, not another app's fullscreen Space.
        let world = makeFullscreenWorld()
        world.bridge.entries = [World.entry("A-uuid", index: 1, id: 5),
                                World.entry("B-uuid", index: 1, id: 6, kind: SpaceKind.fullscreen),
                                World.entry("B-uuid", index: 2, id: 7)]
        world.bridge.byWindow[101] = 7

        _ = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertEqual(world.bridge.moves.last?.wids, [202])
        XCTAssertEqual(world.bridge.moves.last?.spaceID, 7)
    }
}
