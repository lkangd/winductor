@testable import Core
import RestoreEngine
import SnapshotEngine
import XCTest

// Regression tests use live fullscreen/minimized state to avoid redundant AX and bridge writes. Bridging an existing fullscreen window poisoned L2 and caused unnecessary minimized-window flicker.

extension RestorePipelineTests {
    /// Fullscreen fixture variant: window 202 already occupies a fullscreen Space on onDisplay; its saved target is B.
    func makeLiveFullscreenWorld(onDisplay: String) -> (snapshot: Snapshot, bridge: FakeBridge,
                                                        geometry: FakeGeometry, fs: FakeFullScreen,
                                                        log: LogSpy, engine: RestoreEngine) {
        let world = makeFullscreenWorld()
        world.bridge.entries.append(World.entry(onDisplay, index: 2, id: 8, kind: SpaceKind.fullscreen))
        world.bridge.byWindow[202] = 8
        return world
    }

    func testFullscreenAlreadyOnTargetDisplayIsOkWithoutAXOrBridge() throws {
        let world = makeLiveFullscreenWorld(onDisplay: "B-uuid")
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertTrue(world.fs.calls.isEmpty, "Already fullscreen on target; do not write AXFullScreen")
        XCTAssertFalse(world.bridge.moves.flatMap(\.wids).contains(202), "Do not bridge fullscreen windows")
        XCTAssertFalse(world.geometry.calls.contains { $0.windowID == 202 }, "Do not position an already-fullscreen window")
        let l3 = try XCTUnwrap(world.log.all.first { $0.contains("[restore] L3") && $0.contains("wid=202") })
        XCTAssertTrue(l3.contains("result=ok") && l3.contains("before=fullscreen=true"), "Expected successful L3 record")
        XCTAssertEqual(report.okCount, 2, "Ordinary window and fullscreen Space are both correct")
        XCTAssertEqual(report.skipCount, 0)
        XCTAssertEqual(report.failCount, 0)
    }

    func testFullscreenOnOtherDisplaySkipsWithoutBridgeOrAX() throws {
        // Regression: bridging Notion's already-fullscreen window degraded the round's bridge and affected L4.
        let world = makeLiveFullscreenWorld(onDisplay: "A-uuid")
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertTrue(world.fs.calls.isEmpty, "Do not write AXFullScreen")
        XCTAssertFalse(world.bridge.moves.flatMap(\.wids).contains(202), "Do not bridge fullscreen windows or trigger no-op degradation")
        XCTAssertTrue(world.bridge.isBridgeAvailable(), "Bridging remains available this round")
        let l3 = try XCTUnwrap(world.log.all.first { $0.contains("[restore] L3") && $0.contains("wid=202") })
        XCTAssertTrue(l3.contains("result=skip") && l3.contains("reason=fullscreen-on-other-display")
                      && l3.contains("before=fullscreen=true disp=A-uuid"), "Expected successful L3 record")
        XCTAssertEqual(report.okCount, 1)
        XCTAssertEqual(report.skipCount, 1)
        XCTAssertEqual(report.failCount, 0)
        XCTAssertEqual(report.fullscreenOnOtherDisplayCount, 1)
    }

    func testFullscreenPicksLargestWindowOfAppOverCompanionStrip() throws {
        // Regression: tiny same-bundle companion strips must not be chosen over the main fullscreen candidate.
        let strip = World.sample(wid: 203, bundleID: "com.t.fs", title: "",
                                 displayOrigin: aOrigin, displaySize: screenSize,
                                 x: 0.0, y: 0.0, w: 1.0, h: 0.05)
        let world = makeFullscreenWorld(leadingSamples: [(strip, 5)])
        _ = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertEqual(world.fs.calls.map(\.windowID), [202], "Choose the largest main window, not a companion strip")
    }

    func testMinimizedWindowAlreadyInTargetSpaceIsOkWithZeroCalls() throws {
        // Already-correct minimized Chrome windows require no actions.
        let world = makeMinimizedWorld()
        world.bridge.byWindow[101] = 7
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertTrue(world.bridge.directMinimizedBatches.isEmpty, "No direct minimized move")
        XCTAssertTrue(world.bridge.moves.isEmpty, "No bridge move")
        XCTAssertTrue(world.mini.calls.isEmpty, "No AXMinimized write")
        let l4 = try XCTUnwrap(world.log.all.first { $0.contains("[restore] L4") && $0.contains("wid=101") })
        XCTAssertTrue(l4.contains("result=ok"), "Expected successful L4 record")
        XCTAssertEqual(report.okCount, 1); XCTAssertEqual(report.skipCount, 0); XCTAssertEqual(report.failCount, 0)
    }

    func testMinimizedWindowSkipsWithoutUnminimizeWhenBridgeUnavailableThisRound() throws {
        // Unavailable bridging must not trigger a visibly flickering unminimize/failing-bridge/minimize fallback.
        let world = makeMinimizedWorld()
        world.bridge.bridgeAvailable = false
        world.bridge.minimizedDirectMoveFails = true
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertTrue(world.mini.calls.isEmpty, "Unavailable bridging must not unminimize windows")
        XCTAssertTrue(world.bridge.moves.isEmpty)
        XCTAssertTrue(world.bridge.directMinimizedBatches.isEmpty, "Unavailable bridging must not attempt direct movement")
        let l4 = try XCTUnwrap(world.log.all.first { $0.contains("[restore] L4") && $0.contains("wid=101") })
        XCTAssertTrue(l4.contains("result=skip"), "Expected successful L4 record")
        XCTAssertEqual(report.okCount, 0); XCTAssertEqual(report.skipCount, 1); XCTAssertEqual(report.failCount, 0)
    }

    func testMinimizedFallbackStopsOnceBridgeTurnsUnavailableMidGroup() throws {
        // When fallback degrades bridging, skip subsequent windows without unminimizing them.
        let world = makeMultiMinimizedWorld()
        world.bridge.minimizedDirectMoveFails = true
        world.bridge.moveReturnsFalse = true
        let report = try world.engine.restore(snapshot: world.snapshot)

        XCTAssertEqual(world.mini.calls.map(\.value), [false, true], "Only the first window uses fallback before no-op degradation")
        XCTAssertEqual(report.failCount, 1)
        XCTAssertEqual(report.skipCount, 3)
    }
}
