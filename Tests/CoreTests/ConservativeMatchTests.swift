import XCTest
@testable import Core

// ConservativeMatchTests — Conservative Match acceptance (spec §7.1).
// Seams: ConservativeMatcher.match / siblingOrder (shared by app and verify).
final class ConservativeMatchTests: XCTestCase {
    private func live(_ bundle: String, _ title: String, x: Double, y: Double,
                      wid: UInt32 = 0, minimized: Bool = false) -> LiveWindow {
        LiveWindow(cgWindowID: wid, bundleID: bundle, title: title,
                   x: x, y: y, w: 0.5, h: 0.5, minimized: minimized)
    }
    private func snapWin(_ bundle: String, _ title: String, sibling: Int,
                         x: Double, y: Double, minimized: Bool = false) -> SnapshotWindow {
        SnapshotWindow(bundleID: bundle, title: title, siblingIndex: sibling,
                       displayUUID: "U", spaceIndex: 1,
                       x: x, y: y, w: 0.5, h: 0.5, minimized: minimized)
    }

    // MARK: Sibling Order (y then x)

    /// Same-app, same-title windows sort deterministically by y, then x (spec §7.1).
    func testSiblingOrderIsYThenX() {
        let windows = [
            live("app", "same", x: 0.5, y: 0.9),
            live("app", "same", x: 0.8, y: 0.1),
            live("app", "same", x: 0.2, y: 0.1),
        ]
        let ordered = ConservativeMatcher.siblingOrder(windows)
        XCTAssertEqual(ordered.map(\.x), [0.2, 0.8, 0.5], "Equal y sorts by ascending x; rows sort by ascending y")
    }

    /// Match-key pairing: snapshot siblingIndex 0/1/2 pairs with live y-then-x ranks 0/1/2.
    func testPrimaryMatchUsesSiblingIndex() {
        let snapshots = [
            snapWin("app", "same", sibling: 0, x: 0.1, y: 0.1),
            snapWin("app", "same", sibling: 1, x: 0.8, y: 0.1),
            snapWin("app", "same", sibling: 2, x: 0.5, y: 0.9),
        ]
        let lives = [
            live("app", "same", x: 0.5, y: 0.9, wid: 1),
            live("app", "same", x: 0.2, y: 0.1, wid: 2),
            live("app", "same", x: 0.8, y: 0.1, wid: 3),
        ]
        let outcome = ConservativeMatcher.match(snapshotWindows: snapshots, liveWindows: lives)
        XCTAssertNil(outcome.unmatchedSnapshotIndexes.first)
        XCTAssertEqual(outcome.matches.map { lives[$0.liveIndex].cgWindowID }, [2, 3, 1],
                       "Live (y,x) ranks 0/1/2 must pair with wid 2/3/1 respectively")
        XCTAssertEqual(outcome.matches.map(\.viaGeometryFallback), [false, false, false])
    }

    // MARK: Geometry Fallback

    /// Title mismatch → nearest unclaimed same-app window in proportional geometry (distance ≤ 0.15).
    func testGeometryFallbackWithinThreshold() {
        let snapshots = [snapWin("app", "旧标题", sibling: 0, x: 0.2, y: 0.2)]
        let lives = [live("app", "新标题(切了tab)", x: 0.25, y: 0.2, wid: 7)]  // Distance 0.05.
        let outcome = ConservativeMatcher.match(snapshotWindows: snapshots, liveWindows: lives)
        XCTAssertEqual(outcome.matches.count, 1)
        XCTAssertTrue(outcome.matches[0].viaGeometryFallback)
        XCTAssertEqual(lives[outcome.matches[0].liveIndex].cgWindowID, 7)
    }

    /// Threshold boundary 0.15: exactly 0.15 matches, 0.1500001 does not (spec §10.3).
    func testGeometryFallbackThresholdBoundary() {
        // Exactly 0.15: y differs by 0.15.
        let at = ConservativeMatcher.match(
            snapshotWindows: [snapWin("app", "a", sibling: 0, x: 0.2, y: 0.2)],
            liveWindows: [live("app", "b", x: 0.2, y: 0.35, wid: 1)])
        XCTAssertEqual(at.matches.count, 1, "Distance exactly at threshold 0.15 must match")

        let beyond = ConservativeMatcher.match(
            snapshotWindows: [snapWin("app", "a", sibling: 0, x: 0.2, y: 0.2)],
            liveWindows: [live("app", "b", x: 0.2, y: 0.351, wid: 1)])
        XCTAssertTrue(beyond.matches.isEmpty, "Distance beyond threshold must not match (Conservative Match)")
        XCTAssertEqual(beyond.unmatchedSnapshotIndexes, [0])
    }

    /// Exclusive claims: two mismatched same-app snapshot entries compete for one nearest window → earlier snapshot entry wins, later skips.
    func testOccupancyMutualExclusion() {
        let snapshots = [
            snapWin("app", "t1", sibling: 0, x: 0.1, y: 0.1),
            snapWin("app", "t2", sibling: 0, x: 0.11, y: 0.1),  // Equally nearest geometrically.
        ]
        let lives = [live("app", "-renamed", x: 0.1, y: 0.105, wid: 9)]  // Single candidate.
        let outcome = ConservativeMatcher.match(snapshotWindows: snapshots, liveWindows: lives)
        XCTAssertEqual(outcome.matches.count, 1, "One live window can be claimed by only one snapshot entry")
        XCTAssertEqual(outcome.matches[0].snapshotIndex, 0, "Earlier snapshot entry claims first")
        XCTAssertEqual(outcome.unmatchedSnapshotIndexes, [1])
    }

    /// Never guess across apps: a mismatched entry must not match another app's window, even with identical geometry.
    func testGeometryFallbackNeverCrossesApps() {
        let snapshots = [snapWin("app.a", "x", sibling: 0, x: 0.3, y: 0.3)]
        let lives = [live("app.b", "y", x: 0.3, y: 0.3, wid: 5)]  // Distance 0, but different app.
        let outcome = ConservativeMatcher.match(snapshotWindows: snapshots, liveWindows: lives)
        XCTAssertTrue(outcome.matches.isEmpty)
    }

    /// Level 1 takes precedence: title + Sibling Order matches avoid Geometry Fallback (leave nearby candidates for genuine mismatches).
    func testPrimaryMatchBeatsGeometryFallback() {
        let snapshots = [
            snapWin("app", "精确标题", sibling: 0, x: 0.9, y: 0.9),      // Level-1 match available.
            snapWin("app", "失配标题", sibling: 0, x: 0.1, y: 0.1),      // Needs fallback.
        ]
        let lives = [
            live("app", "精确标题", x: 0.9, y: 0.9, wid: 1),
            live("app", "-renamed", x: 0.15, y: 0.1, wid: 2),
        ]
        let outcome = ConservativeMatcher.match(snapshotWindows: snapshots, liveWindows: lives)
        XCTAssertEqual(outcome.matches.count, 2)
        XCTAssertFalse(outcome.matches.first { $0.snapshotIndex == 0 }!.viaGeometryFallback)
        XCTAssertEqual(outcome.matches.first { $0.snapshotIndex == 1 }!.viaGeometryFallback, true)
        XCTAssertEqual(lives[outcome.matches.first { $0.snapshotIndex == 1 }!.liveIndex].cgWindowID, 2)
    }

    /// Windows absent from snapshot stay in unmatchedLive (verify derives the expected untouched set).
    func testUnmatchedLiveWindowsAreReported() {
        let outcome = ConservativeMatcher.match(
            snapshotWindows: [snapWin("app", "keep", sibling: 0, x: 0.1, y: 0.1)],
            liveWindows: [live("app", "keep", x: 0.1, y: 0.1, wid: 1),
                          live("app", "新开的", x: 0.8, y: 0.8, wid: 2)])
        XCTAssertEqual(outcome.unmatchedLiveIndexes, [1])
    }
}
