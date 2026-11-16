@testable import Core
import RestoreEngine
import XCTest

// Full Verifier comparison tests (spec §9.1, ticket 14).
// Expected SKIP derivation shares Core.ConservativeMatcher with restoration (08 #1).
// PASS requires geometry, display and Space ownership; unavailable dimensions do not block.

final class VerifyComparerTests: XCTestCase {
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

    func compare(live: [LiveWindow],
                 displays: [UInt32: String] = [101: "A-uuid"],
                 spaces: [UInt32: SpaceEntry] = [101: World.entry("A-uuid", index: 1, id: 5)],
                 liveSpaces: [SpaceEntry] = [World.entry("A-uuid", index: 1, id: 5),
                                             World.entry("A-uuid", index: 2, id: 6),
                                             World.entry("B-uuid", index: 1, id: 7)]) -> [VerifyEntryResult] {
        VerifyComparer.compare(snapshot: snapshot, liveWindows: live,
                               displayUUIDByWindowID: displays, spaceEntryByWindowID: spaces,
                               liveSpaces: liveSpaces)
    }

    func testAllDimensionsEqualPasses() throws {
        let live = [LiveWindow(cgWindowID: 101, bundleID: "com.t.a", title: "Doc",
                               x: 0.1, y: 0.1, w: 0.4, h: 0.4, minimized: false)]
        let results = compare(live: live)
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].verdict, .pass)
        XCTAssertEqual(results[0].liveWindowID, 101)
        XCTAssertEqual(results[0].displayMatched, true)
        XCTAssertEqual(results[0].spaceMatched, true)
        XCTAssertEqual(results[0].geometryDelta ?? 1, 0, accuracy: 1e-9)
        // The snapshot application com.t.gone is not running: expected SKIP.
        XCTAssertEqual(results[1].verdict, .skip(reason: "app-not-running"))
    }

    func testGeometryMismatchFails() throws {
        let live = [LiveWindow(cgWindowID: 101, bundleID: "com.t.a", title: "Doc",
                               x: 0.2, y: 0.1, w: 0.4, h: 0.4, minimized: false)]
        guard case .fail(let reasons) = compare(live: live)[0].verdict else {
            return XCTFail("Expected FAIL")
        }
        XCTAssertEqual(reasons, ["geometry"])
    }

    func testSpaceAttributionMismatchFails() throws {
        let live = [LiveWindow(cgWindowID: 101, bundleID: "com.t.a", title: "Doc",
                               x: 0.1, y: 0.1, w: 0.4, h: 0.4, minimized: false)]
        guard case .fail(let reasons) = compare(
            live: live,
            spaces: [101: World.entry("A-uuid", index: 2, id: 6)])[0].verdict else {
            return XCTFail("Expected FAIL")
        }
        XCTAssertEqual(reasons, ["space"])
    }

    func testDisplayAttributionMismatchFails() throws {
        let live = [LiveWindow(cgWindowID: 101, bundleID: "com.t.a", title: "Doc",
                               x: 0.1, y: 0.1, w: 0.4, h: 0.4, minimized: false)]
        guard case .fail(let reasons) = compare(
            live: live, displays: [101: "B-uuid"],
            spaces: [101: World.entry("B-uuid", index: 1, id: 7)])[0].verdict else {
            return XCTFail("Expected FAIL")
        }
        // Target Space belongs to display A: display B #1 mismatches both ownership dimensions.
        XCTAssertEqual(reasons, ["display", "space"])
    }

    func testMissingSpaceDataDoesNotBlockPass() throws {
        // Unavailable Space data leaves that dimension unchecked without blocking PASS (§8.5).
        let live = [LiveWindow(cgWindowID: 101, bundleID: "com.t.a", title: "Doc",
                               x: 0.1, y: 0.1, w: 0.4, h: 0.4, minimized: false)]
        let results = compare(live: live, spaces: [:])
        XCTAssertEqual(results[0].verdict, .pass)
        XCTAssertNil(results[0].spaceMatched)
    }

    func testUnmatchedSameAppSkipsWithUnmatchedReason() throws {
        // Running application with neither title nor geometry match: expected unmatched SKIP.
        let live = [LiveWindow(cgWindowID: 101, bundleID: "com.t.a", title: "New Tab",
                               x: 0.9, y: 0.9, w: 0.4, h: 0.4, minimized: false)]
        let results = compare(live: live)
        XCTAssertEqual(results[0].verdict, .skip(reason: "unmatched"))
        XCTAssertEqual(results[1].verdict, .skip(reason: "app-not-running"))
    }

    /// A renamed title with matching geometry is flagged for reporting both titles.
    func testGeometryFallbackMatchIsFlagged() throws {
        let live = [LiveWindow(cgWindowID: 101, bundleID: "com.t.a", title: "Doc (edited)",
                               x: 0.1, y: 0.1, w: 0.4, h: 0.4, minimized: false)]
        let results = compare(live: live)
        XCTAssertEqual(results[0].verdict, .pass)
        XCTAssertEqual(results[0].viaGeometryFallback, true)

        let exact = compare(live: [LiveWindow(cgWindowID: 101, bundleID: "com.t.a", title: "Doc",
                                              x: 0.1, y: 0.1, w: 0.4, h: 0.4, minimized: false)])
        XCTAssertEqual(exact[0].viaGeometryFallback, false)
    }

    // MARK: - Space mapping shared with restoration (display-presets ticket 15)

    /// Display A: snapshot [u,u,FS,FS] window #2; live [u,FS,FS,u] after fullscreen reordering.
    func reorderedCompare(liveSpaceIndexOfWindow index: Int) -> VerifyEntryResult {
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000)],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("A-uuid", index: 2),
                     SnapshotSpace(displayUUID: "A-uuid", index: 3, kind: .fullscreen, fullscreenAppBundleID: "com.t.fs1"),
                     SnapshotSpace(displayUUID: "A-uuid", index: 4, kind: .fullscreen, fullscreenAppBundleID: "com.t.fs2")],
            windows: [World.snapshotWindow(bundleID: "com.t.chat", title: "Chat", sibling: 0,
                                           display: "A-uuid", space: 2, x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let liveSpaces = [World.entry("A-uuid", index: 1, id: 11),
                          World.entry("A-uuid", index: 2, id: 12, kind: SpaceKind.fullscreen),
                          World.entry("A-uuid", index: 3, id: 13, kind: SpaceKind.fullscreen),
                          World.entry("A-uuid", index: 4, id: 14)]
        let live = [LiveWindow(cgWindowID: 101, bundleID: "com.t.chat", title: "Chat",
                               x: 0.1, y: 0.1, w: 0.4, h: 0.4, minimized: false)]
        return VerifyComparer.compare(snapshot: snapshot, liveWindows: live,
                                      displayUUIDByWindowID: [101: "A-uuid"],
                                      spaceEntryByWindowID: [101: liveSpaces[index - 1]],
                                      liveSpaces: liveSpaces)[0]
    }

    func testReorderedSpacesWindowOnMappedUserDesktopPasses() throws {
        // Snapshot user desktop 2 maps to live user desktop 2 at #4; verification must pass.
        let result = reorderedCompare(liveSpaceIndexOfWindow: 4)
        XCTAssertEqual(result.verdict, .pass)
        XCTAssertEqual(result.spaceMatched, true)
        XCTAssertEqual(result.expectedSpaceIndex, 4)
    }

    func testReorderedSpacesWindowOnSameAbsoluteIndexFails() throws {
        // Absolute index #2 is now fullscreen, so it fails target Space ownership.
        let result = reorderedCompare(liveSpaceIndexOfWindow: 2)
        XCTAssertEqual(result.verdict, .fail(reasons: ["space"]))
        XCTAssertEqual(result.spaceMatched, false)
        XCTAssertEqual(result.expectedSpaceIndex, 4)
    }
}
