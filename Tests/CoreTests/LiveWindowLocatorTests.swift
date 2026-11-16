import CoreGraphics
import XCTest
@testable import Core

// LiveWindowLocatorTests — Display Ownership + proportional geometry (GLOSSARY: Display Ownership).
// Seam: LiveWindowLocator.locate (shared by snapshot, restore, and verifier).
final class LiveWindowLocatorTests: XCTestCase {
    /// Two displays: A (0,0,1000,1000), B (2000,0,1000,500).
    private let displays = [
        Displays.Info(id: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000), uuid: "A-uuid"),
        Displays.Info(id: 2, bounds: CGRect(x: 2000, y: 0, width: 1000, height: 500), uuid: "B-uuid"),
    ]
    private let spaceA = SpaceEntry(spaceID: 10, displayUUID: "A-uuid", index: 1, kind: 0)
    private let spaceB = SpaceEntry(spaceID: 20, displayUUID: "B-uuid", index: 1, kind: 0)

    private func sample(_ wid: UInt32, _ rect: CGRect, onscreen: Bool = true) -> CGWindowSample {
        CGWindowSample(windowID: wid, pid: 1, bundleID: "com.t", title: "T", bounds: rect, isOnscreen: onscreen)
    }

    private func locate(_ samples: [CGWindowSample], spaces: [UInt32: Int64] = [:]) -> [LocatedWindow] {
        LiveWindowLocator.locate(samples: samples, displays: displays,
                                 spaceIDByWindow: spaces, spaceEntries: [spaceA, spaceB])
    }

    /// Background Space windows have stale frames (measured 11-03): frame on B, Space on A → ownership A.
    func testSpaceOwnershipBeatsStaleFrame() {
        let located = locate([sample(1, CGRect(x: 2100, y: 100, width: 400, height: 200), onscreen: false)],
                             spaces: [1: spaceA.spaceID])
        XCTAssertEqual(located.map(\.display.uuid), ["A-uuid"])
        XCTAssertEqual(located.first?.space, spaceA)
    }

    /// SLS reports a Space on a display absent from current topology (SLS lags after unplug): use frame fallback and discard
    /// the stale Space (otherwise snapshot records fallback display UUID + old Space index).
    func testSpaceOnAbsentDisplayIsDroppedWithFrameFallback() {
        let gone = SpaceEntry(spaceID: 30, displayUUID: "GONE-uuid", index: 3, kind: 0)
        let located = LiveWindowLocator.locate(
            samples: [sample(1, CGRect(x: 100, y: 100, width: 200, height: 200))],
            displays: displays, spaceIDByWindow: [1: 30], spaceEntries: [spaceA, spaceB, gone])
        XCTAssertEqual(located.map(\.display.uuid), ["A-uuid"])
        XCTAssertNil(located.first?.space)
    }

    /// No Space ownership: choose greatest frame overlap for spanning window (A overlaps 100×1000, B 400×500).
    func testWithoutSpaceLargestIntersectionWins() {
        let located = locate([sample(1, CGRect(x: 900, y: 0, width: 1500, height: 1000))])
        XCTAssertEqual(located.map(\.display.uuid), ["B-uuid"])
        XCTAssertNil(located.first?.space)
    }

    /// Wholly offscreen (gap between A and B): nearest display center (window center (1750,50) is closer to B).
    func testOffscreenFallsBackToNearestCenter() {
        let located = locate([sample(1, CGRect(x: 1600, y: 0, width: 300, height: 100))])
        XCTAssertEqual(located.map(\.display.uuid), ["B-uuid"])
    }

    /// Normalize to owning display's full bounds and clamp to [0,1] (snapshot values are clamped; comparison sides must agree):
    /// Window on A (-100,250,500,1200) → x clamped to 0, y 0.25, w 0.5, h clamped to 1.
    func testRatioIsClampedToUnitRange() {
        let located = locate([sample(1, CGRect(x: -100, y: 250, width: 500, height: 1200))],
                             spaces: [1: spaceA.spaceID])
        let w = try? XCTUnwrap(located.first)
        XCTAssertEqual(w?.x, 0); XCTAssertEqual(w?.y, 0.25)
        XCTAssertEqual(w?.w, 0.5); XCTAssertEqual(w?.h, 1)
    }

    /// On B (1000×500), normalize to B's bounds: (2250,100,500,250) → (0.25,0.2,0.5,0.5).
    func testRatioUsesOwningDisplayBounds() {
        let located = locate([sample(1, CGRect(x: 2250, y: 100, width: 500, height: 250))],
                             spaces: [1: spaceB.spaceID])
        let w = try? XCTUnwrap(located.first)
        XCTAssertEqual(w?.x, 0.25); XCTAssertEqual(w?.y, 0.2)
        XCTAssertEqual(w?.w, 0.5); XCTAssertEqual(w?.h, 0.5)
    }

    /// Owning display lacks stable UUID (nil/empty) or has zero size: cannot record/compare, discard window (do not write empty UUID).
    func testDropsWindowWhenOwningDisplayUnusable() {
        let unusable = [
            Displays.Info(id: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000), uuid: nil),
            Displays.Info(id: 2, bounds: CGRect(x: 2000, y: 0, width: 1000, height: 1000), uuid: ""),
            Displays.Info(id: 3, bounds: CGRect(x: 4000, y: 0, width: 0, height: 0), uuid: "Z-uuid"),
        ]
        let located = LiveWindowLocator.locate(
            samples: [sample(1, CGRect(x: 100, y: 100, width: 200, height: 200)),
                      sample(2, CGRect(x: 2100, y: 100, width: 200, height: 200)),
                      sample(3, CGRect(x: 4000, y: 0, width: 200, height: 200))],
            displays: unusable, spaceIDByWindow: [3: 30],
            spaceEntries: [SpaceEntry(spaceID: 30, displayUUID: "Z-uuid", index: 1, kind: 0)])
        XCTAssertEqual(located, [])
    }
}
