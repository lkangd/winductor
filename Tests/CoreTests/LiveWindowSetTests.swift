import CoreGraphics
import XCTest
@testable import Core

// LiveWindowSetTests — live-window inclusion rules (ticket dp-11; acceptance4 R1 diagnosis).
// Seam: LiveWindowSet.collect (shared by snapshot composition, restore live collection, VerifyCLI enumeration).
final class LiveWindowSetTests: XCTestCase {
    private let displays = [
        Displays.Info(id: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000), uuid: "A-uuid"),
    ]
    private let spaceA = SpaceEntry(spaceID: 10, displayUUID: "A-uuid", index: 1, kind: 0)

    private func sample(_ wid: UInt32, pid: Int32 = 1, onscreen: Bool = true,
                        appHidden: Bool = false) -> CGWindowSample {
        CGWindowSample(windowID: wid, pid: pid, bundleID: "com.t", title: "T",
                       bounds: CGRect(x: 100, y: 100, width: 400, height: 300),
                       isOnscreen: onscreen, appHidden: appHidden)
    }

    /// Call records: windows received by ordered-out query and batch AX minimized probe.
    private final class Calls {
        var orderedQueries: [[UInt32]] = []
        var minimizedProbes: [[UInt32]] = []
    }

    private func collect(_ samples: [CGWindowSample], spaces: [UInt32: Int64]?,
                         orderedOut: Set<UInt32>? = [], minimized: Set<UInt32> = [],
                         calls: Calls = Calls()) -> [LiveWindowMember] {
        LiveWindowSet.collect(
            samples: samples, displays: displays, spaceIDByWindow: spaces, spaceEntries: [spaceA],
            orderedOut: { ids in calls.orderedQueries.append(ids); return orderedOut },
            minimized: { probed in
                calls.minimizedProbes.append(probed.map(\.windowID))
                return minimized.intersection(probed.map(\.windowID))
            })
    }

    /// Ghost windows (measured TextInputUI ×20, etc.): no SLS Space ownership → excluded;
    /// multi-Space sticky windows are already absent from SpaceAdapter.spaceIDsByWindowID and excluded by the same rule.
    func testWindowWithoutSpaceAttributionIsExcluded() {
        let members = collect([sample(1), sample(2)], spaces: [1: spaceA.spaceID])
        XCTAssertEqual(members.map(\.window.sample.windowID), [1])
    }

    /// All Space data unavailable: retain degradation (no ownership-based exclusion; frame fallback selects display).
    func testSpaceDataUnavailableKeepsAllWindows() {
        let members = collect([sample(1), sample(2)], spaces: nil)
        XCTAssertEqual(members.map(\.window.sample.windowID), [1, 2])
        XCTAssertNil(members.first?.window.space)
    }

    /// Ghost windows with Space ownership (measured WeChat hidden 280×380 "Weixin", Chrome bubbles): ordered out and not minimized → exclude;
    /// minimized windows are also ordered out (measured Chrome 1920×993) → retain and mark minimized (L4).
    func testOrderedOutWindowIsExcludedUnlessMinimized() throws {
        let members = collect([sample(1), sample(2, onscreen: false), sample(3, onscreen: false)],
                              spaces: [1: 10, 2: 10, 3: 10], orderedOut: [2, 3], minimized: [3])
        XCTAssertEqual(members.map(\.window.sample.windowID), [1, 3])
        XCTAssertEqual(members.map(\.minimized), [false, true])
    }

    /// Hidden app (⌘H) windows may also be ordered out: retain as normal windows.
    func testOrderedOutWindowOfHiddenAppIsKept() {
        let members = collect([sample(1, onscreen: false, appHidden: true)],
                              spaces: [1: 10], orderedOut: [1])
        XCTAssertEqual(members.map(\.window.sample.windowID), [1])
        XCTAssertEqual(members.first?.minimized, false)
    }

    /// Ordering query receives only candidates with Space ownership; batch AX probe runs once for ordered-out candidates only.
    //(Real windows on other Spaces are ordered in; do not probe AX even when offscreen.)
    func testOrderingQueriedForCandidatesAndAXProbedOnlyForOrderedOut() {
        let calls = Calls()
        _ = collect([sample(1), sample(2, onscreen: false), sample(3, onscreen: false), sample(4)],
                    spaces: [1: 10, 2: 10, 3: 10], orderedOut: [3], calls: calls)
        XCTAssertEqual(calls.orderedQueries, [[1, 2, 3]])
        XCTAssertEqual(calls.minimizedProbes, [[3]])
    }

    /// Ordering data unavailable (missing symbol/read failure): no ordering-based exclusion; probe minimized only offscreen.
    func testOrderingUnavailableFallsBackToOffscreenProbe() {
        let calls = Calls()
        let members = collect([sample(1), sample(2, onscreen: false)],
                              spaces: [1: 10, 2: 10], orderedOut: nil, minimized: [2], calls: calls)
        XCTAssertEqual(members.map(\.window.sample.windowID), [1, 2])
        XCTAssertEqual(members.map(\.minimized), [false, true])
        XCTAssertEqual(calls.minimizedProbes, [[2]])
    }

    /// Do not call AX when no probe is needed (normal onscreen, ordered-in windows use zero AX).
    func testNoAXProbeWhenNothingOrderedOut() {
        let calls = Calls()
        _ = collect([sample(1), sample(2, onscreen: false)], spaces: [1: 10, 2: 10], orderedOut: [], calls: calls)
        XCTAssertEqual(calls.minimizedProbes, [])
    }
}
