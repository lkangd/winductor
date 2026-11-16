import Core
import CoreGraphics
import Foundation
import XCTest
@testable import SnapshotEngine

// SnapshotComposerTests — snapshot content mapping acceptance (spec §7.3/§7.5):
//   displayUUID by greatest bounds intersection, spaceIndex through SpaceProviding, Sibling Order y then x,
//   ghost exclusion and ordered-out minimized windows (Core.LiveWindowSet), fullscreen-Space windows excluded from windows (record on Space),
//   missing Space data degradation (spaces=[], spaceIndex=1).
final class SnapshotComposerTests: XCTestCase {
    private let ax = FakeAXProber()
    private let displayA = "AAAA-1111-1111-1111-111111111111"
    private let displayB = "BBBB-2222-2222-2222-222222222222"

    private func composer(spaces: SpaceProviding?) -> SnapshotComposer {
        SnapshotComposer(spaces: spaces, ax: ax)
    }

    private func compose(_ composer: SnapshotComposer,
                         _ windows: [CGWindowSample],
                         displays: [Displays.Info],
                         capturedAt: Date = Date(timeIntervalSince1970: 0)) -> Snapshot {
        composer.compose(sample: windows, displays: displays, capturedAt: capturedAt)
    }

    private func window(_ id: UInt32, bundleID: String = "com.a", title: String,
                        x: Double, y: Double, w: Double = 400, h: Double = 300,
                        onscreen: Bool = true, pid: Int32 = 42) -> CGWindowSample {
        CGWindowSample(windowID: id, pid: pid, bundleID: bundleID, title: title,
                       bounds: CGRect(x: x, y: y, width: w, height: h), isOnscreen: onscreen)
    }

    /// displayUUID = largest bounds intersection; equal-area ties choose left (displays already sorted left to right).
    func testDisplayAssignmentByLargestBoundsIntersection() {
        let a = fakeDisplay(displayA, x: 0, y: 0, w: 1000, h: 1000)
        let b = fakeDisplay(displayB, x: 1000, y: 0, w: 1000, h: 1000)
        let tie = compose(composer(spaces: nil),
                          [window(1, title: "t", x: 900, y: 100, w: 200, h: 200)],
                          displays: [a, b])
        XCTAssertEqual(tie.windows.first?.displayUUID, displayA, "Both overlaps are 100; tie chooses left")

        let leftHeavy = compose(composer(spaces: nil),
                                [window(1, title: "t", x: 850, y: 100, w: 200, h: 200)],
                                displays: [a, b])
        XCTAssertEqual(leftHeavy.windows.first?.displayUUID, displayA, "850..1050 overlaps left 150 > right 50")

        let rightHeavy = compose(composer(spaces: nil),
                                 [window(1, title: "t", x: 1050, y: 100, w: 200, h: 200)],
                                 displays: [a, b])
        XCTAssertEqual(rightHeavy.windows.first?.displayUUID, displayB, "1050..1250 overlaps right 150 > left 50")
    }

    /// Measured regression: AX frames for background windows on invisible Spaces are stale and may intersect the wrong display;
    /// Space ownership must be authoritative; use frame fallback only without Space ownership.
    func testBackgroundWindowAttributionPrefersSpaceOwnershipOverFrame() throws {
        let a = fakeDisplay(displayA, x: 0, y: 0, w: 1000, h: 1000)
        let b = fakeDisplay(displayB, x: 1000, y: 0, w: 1000, h: 1000)
        // Window frame lies on B, but SLS says its Space belongs to A.
        let spaces = FakeSpaces(
            entries: [SpaceEntry(spaceID: 11, displayUUID: displayA, index: 1, kind: 0)],
            byWindow: [1: 11])
        let snapshot = compose(composer(spaces: spaces),
                               [window(1, title: "stale-frame", x: 1100, y: 100, w: 400, h: 300)],
                               displays: [a, b])
        let w = try XCTUnwrap(snapshot.windows.first)
        XCTAssertEqual(w.displayUUID, displayA, "Space display takes precedence over frame overlap (stale background frames can select the wrong display)")
        XCTAssertEqual(w.spaceIndex, 1)

        // No Space ownership → frame overlap fallback (preserve existing behavior).
        let noSpace = compose(composer(spaces: nil),
                              [window(2, title: "frame-only", x: 1100, y: 100, w: 400, h: 300)],
                              displays: [a, b])
        XCTAssertEqual(noSpace.windows.first?.displayUUID, displayB, "Use frame ownership when Space ownership is absent")
    }

    /// spaceIndex through SpaceProviding; normalize geometry to owning display and clamp to [0,1].
    func testSpaceIndexViaSpaceProvidingAndNormalizedGeometry() throws {
        let a = fakeDisplay(displayA, x: 0, y: 0, w: 1000, h: 1000)
        let spaces = FakeSpaces(
            entries: [SpaceEntry(spaceID: 11, displayUUID: displayA, index: 2, kind: 0)],
            byWindow: [1: 11])
        let snapshot = compose(composer(spaces: spaces),
                               [window(1, title: "t", x: 100, y: 200, w: 400, h: 300)],
                               displays: [a])
        let w = try XCTUnwrap(snapshot.windows.first)
        XCTAssertEqual(w.spaceIndex, 2, "spaceIndex = SpaceEntry.index")
        XCTAssertEqual(w.x, 0.1); XCTAssertEqual(w.y, 0.2)
        XCTAssertEqual(w.w, 0.4); XCTAssertEqual(w.h, 0.3)
        XCTAssertEqual(snapshot.spaces.map(\.index), [2], "Spaces come from managedSpaces")
        XCTAssertEqual(snapshot.spaces.map(\.kind), [.user])
    }

    /// Measured regression (11-03 ghostty/WeCom height missing Dock height): live geometry of pending windows has been reduced by macOS
    /// to avoid the Dock; persisting it into live then freezing on next unplug permanently corrupts the restore target.
    /// Expected: same-display pending windows record target geometry; different-display windows (not placed yet) are not overridden.
    func testPendingGeometryOverridesObservedGeometryOnSameDisplay() throws {
        let a = fakeDisplay(displayA, x: 0, y: 0, w: 1000, h: 1000)
        let b = fakeDisplay(displayB, x: 1000, y: 0, w: 1000, h: 1000)
        let spaces = FakeSpaces(
            entries: [SpaceEntry(spaceID: 11, displayUUID: displayA, index: 2, kind: 0)],
            byWindow: [1: 11, 2: 11])
        let overrides = [
            UInt32(1): WindowGeometryOverride(displayUUID: displayA, x: 0.0, y: 0.05, w: 1.0, h: 0.95),
            UInt32(2): WindowGeometryOverride(displayUUID: displayB, x: 0.0, y: 0.05, w: 1.0, h: 0.95),
        ]
        let snapshot = composer(spaces: spaces).compose(
            sample: [window(1, bundleID: "com.pending", title: "p", x: 0, y: 50, w: 1000, h: 890),
                     window(2, bundleID: "com.elsewhere", title: "e", x: 0, y: 50, w: 1000, h: 890)],
            displays: [a, b], capturedAt: Date(timeIntervalSince1970: 0), geometryOverrides: overrides)
        let pending = try XCTUnwrap(snapshot.windows.first { $0.bundleID == "com.pending" })
        XCTAssertEqual(pending.h, 0.95, "Pending window records target height, not macOS-reduced live height")
        XCTAssertEqual(pending.y, 0.05)
        XCTAssertEqual(pending.spaceIndex, 2, "Space ownership remains live")
        let elsewhere = try XCTUnwrap(snapshot.windows.first { $0.bundleID == "com.elsewhere" })
        XCTAssertEqual(elsewhere.h, 0.89, accuracy: 1e-9, "Pending target and live display differ: no override")
    }

    /// Sibling Order: same-app, same-title windows sort by normalized y then x (reuse ConservativeMatcher rules).
    func testSiblingOrderIsYThenX() throws {
        let a = fakeDisplay(displayA)
        let spaces = FakeSpaces(entries: [SpaceEntry(spaceID: 11, displayUUID: displayA, index: 1, kind: 0)],
                                byWindow: [1: 11, 2: 11, 3: 11])
        let snapshot = compose(composer(spaces: spaces),
                               [window(1, title: "t", x: 800, y: 100),
                                window(2, title: "t", x: 100, y: 500),
                                window(3, title: "t", x: 100, y: 100)],
                               displays: [a])
        XCTAssertEqual(snapshot.windows.map(\.x), [0.1, 0.8, 0.1],
                       "Output order = Sibling Order: y then x (equal y chooses smaller x)")
        XCTAssertEqual(snapshot.windows.map(\.siblingIndex), [0, 1, 2],
                       "Ranks: w3(0.1,0.1)=0, w1(0.8,0.1)=1, w2(0.1,0.5)=2")
    }

    /// Offscreen candidates read AXMinimized (degradation when ordering data is absent); fullscreen-Space windows are excluded from windows, bundleID belongs to Space.
    func testFullscreenWindowExcludedAndAttributedToFullscreenSpace() throws {
        let a = fakeDisplay(displayA)
        let spaces = FakeSpaces(
            entries: [SpaceEntry(spaceID: 11, displayUUID: displayA, index: 1, kind: 0),
                      SpaceEntry(spaceID: 99, displayUUID: displayA, index: 2, kind: 4)],
            byWindow: [1: 11, 7: 11, 8: 99])
        let ax = FakeAXProber(minimizedIDs: [7])
        let composer = SnapshotComposer(spaces: spaces, ax: ax)
        let snapshot = compose(composer,
                               [window(7, title: "bg", x: 100, y: 100, onscreen: false),
                                window(8, title: "full", x: 0, y: 0, w: 1000, h: 1000)],
                               displays: [a])
        XCTAssertEqual(snapshot.windows.count, 1, "Fullscreen windows are excluded from windows (spec §7.3)")
        XCTAssertEqual(snapshot.windows.first?.minimized, true, "Offscreen candidates read minimized through AX")
        let fullscreenSpace = try XCTUnwrap(snapshot.spaces.first { $0.kind == .fullscreen })
        XCTAssertEqual(fullscreenSpace.fullscreenAppBundleID, "com.a", "Fullscreen app is carried by Space")
        XCTAssertEqual(fullscreenSpace.index, 2)
    }

    /// Ghost windows (acceptance4 R1 diagnosis): no Space ownership, or ordered out and not minimized → excluded from snapshot;
    /// ordered out and minimized → mark minimized; ordered-out windows of hidden apps → retain as normal windows.
    func testGhostWindowsExcludedAndOrderedOutMinimizedRecorded() throws {
        let a = fakeDisplay(displayA)
        let spaces = FakeSpaces(
            entries: [SpaceEntry(spaceID: 11, displayUUID: displayA, index: 1, kind: 0)],
            byWindow: [1: 11, 3: 11, 4: 11, 5: 11], orderedOut: [3, 4, 5])
        let ax = FakeAXProber(minimizedIDs: [4])
        let snapshot = compose(SnapshotComposer(spaces: spaces, ax: ax),
                               [window(1, bundleID: "com.real", title: "main", x: 100, y: 100),
                                window(2, bundleID: "com.ghost.nospace", title: "", x: 0, y: 580),
                                window(3, bundleID: "com.ghost.orderedout", title: "Weixin", x: 0, y: 580, onscreen: false),
                                window(4, bundleID: "com.minimized", title: "doc", x: 100, y: 100, onscreen: false),
                                CGWindowSample(windowID: 5, pid: 9, bundleID: "com.hidden", title: "h",
                                               bounds: CGRect(x: 100, y: 100, width: 400, height: 300),
                                               isOnscreen: false, appHidden: true)],
                               displays: [a])
        XCTAssertEqual(snapshot.windows.map(\.bundleID), ["com.hidden", "com.minimized", "com.real"])
        XCTAssertEqual(snapshot.windows.map(\.minimized), [false, true, false])
    }

    /// Fullscreen detection uses SLS (acceptance4 R3 diagnosis): fullscreen Space kind means fullscreen app window, independent of bounds/AX.
    /// Notched-display fullscreen 1512×949@y33 differs from display bounds, with companion 1512×42 toolbar: both only populate that Space's fullscreenAppBundleID.
    func testWindowsOnFullscreenSpaceOnlyAttributeTheSpace() throws {
        let a = fakeDisplay(displayA, w: 1512, h: 982)
        let spaces = FakeSpaces(
            entries: [SpaceEntry(spaceID: 11, displayUUID: displayA, index: 1, kind: 0),
                      SpaceEntry(spaceID: 196, displayUUID: displayA, index: 2, kind: 4)],
            byWindow: [1: 196, 2: 196, 3: 11], orderedOut: [])
        let ax = FakeAXProber()
        let snapshot = compose(SnapshotComposer(spaces: spaces, ax: ax),
                               [window(1, bundleID: "com.things", title: "Things", x: 0, y: 33, w: 1512, h: 949,
                                       onscreen: false),
                                window(2, bundleID: "com.things", title: "", x: 0, y: 0, w: 1512, h: 42,
                                       onscreen: false),
                                window(3, bundleID: "com.other", title: "o", x: 100, y: 100)],
                               displays: [a])
        XCTAssertEqual(snapshot.windows.map(\.bundleID), ["com.other"], "Fullscreen-Space windows are excluded from windows")
        let fullscreenSpace = try XCTUnwrap(snapshot.spaces.first { $0.kind == .fullscreen })
        XCTAssertEqual(fullscreenSpace.fullscreenAppBundleID, "com.things")
        XCTAssertEqual(ax.callCount, 0, "Fullscreen detection performs no AX reads")
    }

    /// Frame equals full display but window belongs to a user desktop (manually maximized normal window): retain in windows.
    func testManuallyMaximizedWindowStaysRegularWindow() throws {
        let a = fakeDisplay(displayA)
        let spaces = FakeSpaces(entries: [SpaceEntry(spaceID: 11, displayUUID: displayA, index: 1, kind: 0)],
                                byWindow: [1: 11])
        let snapshot = compose(composer(spaces: spaces),
                               [window(1, title: "big", x: 0, y: 0, w: 1000, h: 1000)],
                               displays: [a])
        XCTAssertEqual(snapshot.windows.count, 1)
        XCTAssertEqual(snapshot.windows.first?.x, 0)
        XCTAssertEqual(snapshot.spaces.filter { $0.kind == .fullscreen }.count, 0)
    }

    /// Space data unavailable → degrade: spaces=[], spaceIndex=1 (geometry layer unaffected, spec §8.5).
    func testDegradedWithoutSpaceProvider() throws {
        let a = fakeDisplay(displayA)
        let snapshot = compose(composer(spaces: nil),
                               [window(1, title: "t", x: 100, y: 100)],
                               displays: [a])
        XCTAssertEqual(snapshot.spaces, [])
        XCTAssertEqual(snapshot.windows.first?.spaceIndex, 1)
    }

    /// Topology entry: UUID, full frame, rotation; capturedAt passed through.
    func testTopologyAndCapturedAt() throws {
        let a = fakeDisplay(displayA, x: 0, y: 0, w: 2560, h: 1440)
        let date = Date(timeIntervalSince1970: 100)
        let snapshot = compose(composer(spaces: nil), [], displays: [a], capturedAt: date)
        XCTAssertEqual(snapshot.capturedAt, date)
        let topo = try XCTUnwrap(snapshot.topology.first)
        XCTAssertEqual(topo.uuid, displayA)
        XCTAssertEqual(topo.frame.w, 2560); XCTAssertEqual(topo.frame.h, 1440)
        XCTAssertEqual(topo.orientation, 0)
        XCTAssertFalse(topo.localizedName.isEmpty, "localizedName fallback is nonempty")
        XCTAssertEqual(snapshot.version, snapshotSchemaVersion)
    }
}
