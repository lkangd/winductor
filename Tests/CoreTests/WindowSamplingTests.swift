import CoreGraphics
import XCTest
@testable import Core

// WindowSamplingTests — CG window dictionaries → candidate samples (ticket dp-11; acceptance4 R2 diagnosis).
// Seam: CGWindowListEnumerator.sample(from:hiddenPIDs:) (pure core of sample()).
final class WindowSamplingTests: XCTestCase {
    private func dict(_ wid: Int, pid: Int = 7, onscreen: Bool? = nil) -> [String: Any] {
        var d: [String: Any] = [
            kCGWindowLayer as String: 0,
            kCGWindowNumber as String: wid,
            kCGWindowOwnerPID as String: pid,
            "kCGWindowBundleID": "com.t",
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 400, "Height": 300],
        ]
        if let onscreen { d[kCGWindowIsOnscreen as String] = onscreen }
        return d
    }

    /// kCGWindowIsOnscreen exists only for truly onscreen windows (measured: 8 of 376 layer-0 windows had it); missing key = offscreen.
    func testMissingOnscreenKeyMeansOffscreen() {
        let samples = CGWindowListEnumerator.sample(from: [dict(1), dict(2, onscreen: true)], hiddenPIDs: [])
        XCTAssertEqual(samples.map(\.isOnscreen), [false, true])
    }

    /// Owning app hidden → appHidden (matched by pid).
    func testAppHiddenFromHiddenPIDs() {
        let samples = CGWindowListEnumerator.sample(from: [dict(1, pid: 7), dict(2, pid: 8)], hiddenPIDs: [8])
        XCTAssertEqual(samples.map(\.appHidden), [false, true])
    }

    func testSampleScopesWindowIdentityToKnownAppLaunch() throws {
        let launch = Date(timeIntervalSince1970: 1_700_000_000.123456)
        let samples = CGWindowListEnumerator.sample(from: [dict(1), dict(2), dict(3, pid: 8)],
                                                    hiddenPIDs: [], launchDates: [7: launch])
        let identity = try XCTUnwrap(samples[0].sessionIdentity)
        XCTAssertEqual(identity, WindowSessionIdentity(pid: 7, launchDate: launch, windowID: 1))
        XCTAssertNotEqual(identity, samples[1].sessionIdentity)
        XCTAssertNil(samples[2].sessionIdentity)
    }
}
