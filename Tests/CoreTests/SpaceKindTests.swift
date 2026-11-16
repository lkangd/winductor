import XCTest
@testable import Core

// SpaceKindTests — shared semantic mapping for SpaceEntry.kind (measured spec §5.1: 0=user desktop, 4=fullscreen).
// Seam: Core.Seams.swift SpaceKind (shared by DebugCLI list-spaces/move-window and RestoreEngine).
final class SpaceKindTests: XCTestCase {
    /// Lock semantic kind values (measured SLS behavior, spec §5.1).
    func testKindValues() {
        XCTAssertEqual(SpaceKind.user, 0)
        XCTAssertEqual(SpaceKind.fullscreen, 4)
    }

    /// kind → human-readable name (unknown values fall back to ?kind=<n>, preserving existing DebugCLI spelling).
    func testKindName() {
        XCTAssertEqual(SpaceKind.kindName(SpaceKind.user), "user")
        XCTAssertEqual(SpaceKind.kindName(SpaceKind.fullscreen), "fullscreen")
        XCTAssertEqual(SpaceKind.kindName(2), "?kind=2")
    }
}
