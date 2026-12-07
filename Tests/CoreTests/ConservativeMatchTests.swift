import XCTest
@testable import Core

// ConservativeMatchTests — Conservative Match acceptance (spec §7.1).
// Seams: ConservativeMatcher.match / siblingOrder (shared by app and verify).
final class ConservativeMatchTests: XCTestCase {
    private func live(_ bundle: String, _ title: String, x: Double, y: Double,
                      wid: UInt32 = 0, minimized: Bool = false, launchDate: Date? = nil) -> LiveWindow {
        LiveWindow(cgWindowID: wid, bundleID: bundle, title: title,
                   x: x, y: y, w: 0.5, h: 0.5, minimized: minimized,
                   sessionIdentity: WindowSessionIdentity(pid: 123, launchDate: launchDate, windowID: wid))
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

    private let cursor = "com.todesktop.230313mzl4w4u92"

    func testCursorRelaunchRestoresOnlyOpenProjectsAcrossDesktops() {
        let saved = (0..<7).map { i in
            var window = snapWin(cursor, "file.swift — project-\(i)\(i < 2 ? " (Workspace)" : "") — swift",
                                 sibling: 0, x: 0, y: 0.03)
            window.spaceIndex = i < 2 ? 3 : 4
            window.sessionIdentity = WindowSessionIdentity(pid: 123, launchDate: Date(timeIntervalSince1970: 100),
                                                          windowID: UInt32(i + 1))
            return window
        }
        let titles = ["project-5 — swift", "project-1 — swift", "file.swift — project-3 — swift",
                      "other.md — project-4 — markdown", "unrelated — swift"]
        let windows = titles.enumerated().map { i, title in
            live(cursor, title, x: 0.11, y: 0.03, wid: UInt32(i + 1), launchDate: Date(timeIntervalSince1970: 200))
        }
        let result = ConservativeMatcher.match(snapshotWindows: saved, liveWindows: windows)
        XCTAssertEqual(result.matches.map(\.snapshotIndex), [1, 3, 4, 5])
        XCTAssertEqual(result.matches.map(\.liveIndex), [1, 2, 3, 0])
        XCTAssertEqual(result.unmatchedLiveIndexes, [4])
    }

    func testCursorDoesNotGuessBetweenDuplicateOrUnrelatedProjects() {
        let saved = snapWin(cursor, "file.swift — project — swift", sibling: 0, x: 0, y: 0)
        let windows = [live(cursor, "project — swift", x: 0, y: 0, wid: 1),
                       live(cursor, "other.swift — project — swift", x: 0.9, y: 0, wid: 2)]
        XCTAssertTrue(ConservativeMatcher.match(snapshotWindows: [saved], liveWindows: windows).matches.isEmpty)
        let unrelated = live(cursor, "different — swift", x: 0, y: 0, wid: 3)
        XCTAssertTrue(ConservativeMatcher.match(snapshotWindows: [saved], liveWindows: [unrelated]).matches.isEmpty)
        let short = snapWin(cursor, "README — First", sibling: 0, x: 0, y: 0)
        let other = live(cursor, "README — Second", x: 0, y: 0, wid: 4)
        XCTAssertTrue(ConservativeMatcher.match(snapshotWindows: [short], liveWindows: [other]).matches.isEmpty)
    }

    func testSurvivingWindowKeepsIdentityAfterTitleAndPositionChange() {
        let launch = Date(timeIntervalSince1970: 1_700_000_000)
        var saved = snapWin("app", "Original tab", sibling: 0, x: 0, y: 0)
        saved.sessionIdentity = WindowSessionIdentity(pid: 123, launchDate: launch, windowID: 7)
        let impostor = live("app", "Original tab", x: 0, y: 0, wid: 9, launchDate: launch)
        let original = live("app", "Another tab", x: 0.8, y: 0.7, wid: 7, launchDate: launch)

        let present = ConservativeMatcher.match(snapshotWindows: [saved], liveWindows: [impostor, original])
        XCTAssertEqual(present.matches.map(\.liveIndex), [1])
        let closed = ConservativeMatcher.match(snapshotWindows: [saved], liveWindows: [impostor])
        XCTAssertEqual(closed.unmatchedLiveIndexes, [0])
    }

    func testRelaunchWithReusedIDsFallsBackToDistinctTitles() {
        let launch = Date(timeIntervalSince1970: 1_700_000_000)
        var saved = snapWin("app", "Project A", sibling: 0, x: 0, y: 0)
        saved.sessionIdentity = WindowSessionIdentity(pid: 123, launchDate: launch, windowID: 7)
        let relaunched = launch.addingTimeInterval(60)
        let windows = [
            live("app", "Project B", x: 0, y: 0, wid: 7, launchDate: relaunched),
            live("app", "Project A", x: 0.8, y: 0.7, wid: 9, launchDate: relaunched),
        ]
        let outcome = ConservativeMatcher.match(snapshotWindows: [saved], liveWindows: windows)
        XCTAssertEqual(outcome.matches.map(\.liveIndex), [1])
    }

    func testLegacyOverlappingWindowsWithDifferentTargetDesktopsStayUnmatched() {
        let first = snapWin("app", "Editor", sibling: 0, x: 0, y: 0)
        var second = first
        second.siblingIndex = 1
        second.spaceIndex = 2
        for title in ["Editor", "Changed tab"] {
            let windows = [live("app", title, x: 0, y: 0, wid: 2),
                           live("app", title, x: 0, y: 0, wid: 1)]
            let outcome = ConservativeMatcher.match(snapshotWindows: [first, second], liveWindows: windows)
            XCTAssertEqual(outcome.unmatchedLiveIndexes, [0, 1])
        }
        // Even a single live candidate cannot tell us which of the saved desktops it belonged to.
        let survivor = live("app", "Editor", x: 0, y: 0, wid: 1)
        XCTAssertTrue(ConservativeMatcher.match(snapshotWindows: [first, second],
                                                liveWindows: [survivor]).matches.isEmpty)
    }

    func testAmbiguousTitleDoesNotMoveAnotherWindowThroughGeometryFallback() {
        let saved = [snapWin("app", "Editor", sibling: 0, x: 0, y: 0),
                     snapWin("app", "Old tab", sibling: 0, x: 0.8, y: 0.8)]
        let windows = [live("app", "Editor", x: 0.8, y: 0.8, wid: 1),
                       live("app", "Editor", x: 0.8, y: 0.8, wid: 2),
                       live("app", "Extra", x: 0, y: 0, wid: 3)]
        let outcome = ConservativeMatcher.match(snapshotWindows: saved, liveWindows: windows)
        XCTAssertEqual(outcome.unmatchedLiveIndexes, [0, 1, 2])
    }

    func testMissingSiblingDoesNotChangeTheSurvivingWindowsDesktop() {
        let first = snapWin("app", "Editor", sibling: 0, x: 0, y: 0)
        var second = snapWin("app", "Editor", sibling: 1, x: 0, y: 0.8)
        second.spaceIndex = 2
        let survivor = live("app", "Editor", x: 0, y: 0.8, wid: 2)
        let match = ConservativeMatcher.match(snapshotWindows: [first, second], liveWindows: [survivor])
        XCTAssertEqual(match.matches.map(\.snapshotIndex), [1])
    }

    func testLegacyOverlappingWindowsCanRestoreWhenEveryPlacementIsIdentical() {
        let first = snapWin("app", "Editor", sibling: 0, x: 0, y: 0)
        var second = first
        second.siblingIndex = 1
        let windows = [live("app", "Editor", x: 0.8, y: 0.8, wid: 1),
                       live("app", "Editor", x: 0.8, y: 0.8, wid: 2)]
        let match = ConservativeMatcher.match(snapshotWindows: [first, second], liveWindows: windows)
        XCTAssertEqual(Set(match.matches.map(\.liveIndex)), [0, 1])
        second.minimized = true
        XCTAssertTrue(ConservativeMatcher.match(snapshotWindows: [first, second],
                                                liveWindows: windows).matches.isEmpty)
    }

    func testRenamedWindowsGiveTheCloserDesktopFirstClaimInEitherSnapshotOrder() {
        let first = snapWin("app", "A", sibling: 0, x: 0.4, y: 0)
        var second = snapWin("app", "B", sibling: 0, x: 0.5, y: 0)
        second.spaceIndex = 2
        let survivor = live("app", "New tab", x: 0.5, y: 0, wid: 2)
        for saved in [[first, second], [second, first]] {
            let match = ConservativeMatcher.match(snapshotWindows: saved, liveWindows: [survivor])
            XCTAssertEqual(match.matches.map { saved[$0.snapshotIndex].spaceIndex }, [2])
        }
    }

    func testGeometryTreatsRoundingNoiseAsATieBetweenDesktops() {
        let first = snapWin("app", "A", sibling: 0, x: 0.2, y: 0)
        var second = snapWin("app", "B", sibling: 0, x: 0.4, y: 0)
        second.spaceIndex = 2
        let between = live("app", "New tab", x: 0.3, y: 0, wid: 2)
        let match = ConservativeMatcher.match(snapshotWindows: [first, second], liveWindows: [between])
        XCTAssertTrue(match.matches.isEmpty)
    }

    func testClosedWindowDoesNotClaimAnotherRunningInstanceOfTheSameApp() {
        let launch = Date(timeIntervalSince1970: 1_700_000_000)
        var closed = snapWin("app", "Project", sibling: 0, x: 0, y: 0)
        closed.sessionIdentity = WindowSessionIdentity(pid: 123, launchDate: launch, windowID: 7)
        let sameInstance = live("app", "Different", x: 0.8, y: 0.8, wid: 8, launchDate: launch)
        let otherInstance = LiveWindow(cgWindowID: 9, bundleID: "app", title: "Project",
                                       x: 0, y: 0, w: 0.5, h: 0.5, minimized: false,
                                       sessionIdentity: WindowSessionIdentity(pid: 456, launchDate: launch, windowID: 9))
        let match = ConservativeMatcher.match(snapshotWindows: [closed], liveWindows: [sameInstance, otherInstance])
        XCTAssertTrue(match.matches.isEmpty)
    }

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
