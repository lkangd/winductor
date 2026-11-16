import AXFacade
import CoreGraphics
import Foundation
@testable import RestoreEngine
import XCTest

// AX indexing regression: index only target owner PIDs. Known non-AX windows are skipped instead of spending the L1 timeout on impossible writes.
final class AXWindowIndexTests: XCTestCase {
    private func cgInfo(_ wid: UInt32, pid: Int32) -> [String: Any] {
        [kCGWindowNumber as String: NSNumber(value: wid), kCGWindowOwnerPID as String: NSNumber(value: pid)]
    }

    func testOwnersMapsOnlyRequestedWindows() {
        let info = [cgInfo(10, pid: 100), cgInfo(11, pid: 100), cgInfo(20, pid: 200), cgInfo(30, pid: 300)]
        XCTAssertEqual(AXFacade.owners(of: [10, 11, 30], in: info), [10: 100, 11: 100, 30: 300])
    }

    func testOwnersSkipsUnknownWindowsAndMalformedEntries() {
        let info: [[String: Any]] = [cgInfo(10, pid: 0), [kCGWindowNumber as String: NSNumber(value: 11)], cgInfo(12, pid: 7)]
        XCTAssertEqual(AXFacade.owners(of: [10, 11, 12, 99], in: info), [12: 7])
    }

    func testOwnersEmptyRequestYieldsEmptyMap() {
        XCTAssertEqual(AXFacade.owners(of: [], in: [cgInfo(10, pid: 100)]), [:])
    }

    func testNotAXWindowsOnlyCountsWindowsOfSuccessfullyIndexedApps() {
        // PID 100 was indexed, so absent window 11 is non-AX. PID 200 timed out, so its windows remain unknown.
        let missing = AXGeometryWriter.notAXWindows(
            owners: [10: 100, 11: 100, 20: 200], index: [10], indexedPIDs: [100])
        XCTAssertEqual(missing, [11])
    }
}
