import Foundation
import XCTest
@testable import Core

// SkyLightSessionTests — concurrency semantics for exclusive SkyLight access by restore/undo pipelines.
// Seams: SkyLightSession.exclusive / shared / shouldYield.
final class SkyLightSessionTests: XCTestCase {
    func testSharedRunsWhenIdleAndIsSkippedWhileExclusiveHeld() {
        let session = SkyLightSession()
        XCTAssertEqual(session.shared { 1 }, 1, "No exclusive access: execute normally")
        session.exclusive("restore") {
            XCTAssertNil(session.shared { 1 }, "During exclusive access: skip without executing")
            XCTAssertTrue(session.shouldYield)
        }
        XCTAssertEqual(session.shared { 2 }, 2, "After exclusive access: resume execution")
        XCTAssertFalse(session.shouldYield)
    }

    /// Undo and auto restore may start on different queues: later exclusive waits for the earlier one; completion must not release shared work prematurely.
    func testExclusiveCallsSerialize() {
        let session = SkyLightSession()
        let firstEntered = DispatchSemaphore(value: 0), releaseFirst = DispatchSemaphore(value: 0)
        let secondDone = expectation(description: "second exclusive finished")
        let order = LockedLog()
        DispatchQueue.global().async {
            session.exclusive("undo") {
                order.append("undo-start")
                firstEntered.signal()
                releaseFirst.wait()
                order.append("undo-end")
            }
        }
        firstEntered.wait()
        DispatchQueue.global().async {
            session.exclusive("restore") {
                order.append("restore-start")
                XCTAssertNil(session.shared { 1 }, "Shared work remains blocked during the second exclusive operation")
            }
            secondDone.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(order.items, ["undo-start"], "Second operation cannot enter before the first completes")
        releaseFirst.signal()
        wait(for: [secondDone], timeout: 2)
        XCTAssertEqual(order.items, ["undo-start", "undo-end", "restore-start"])
    }

    /// Shared work in flight when a pipeline starts (persistence composition / pending batch) must finish before exclusive entry;
    /// shouldYield is already set while waiting (pending batches yield), and all new shared work skips.
    func testExclusiveWaitsForInFlightSharedToDrain() {
        let session = SkyLightSession()
        let sharedEntered = DispatchSemaphore(value: 0), releaseShared = DispatchSemaphore(value: 0)
        let exclusiveDone = expectation(description: "exclusive finished")
        let order = LockedLog()
        DispatchQueue.global().async {
            _ = session.shared {
                sharedEntered.signal()
                releaseShared.wait()
                order.append("shared-end")
            }
        }
        sharedEntered.wait()
        DispatchQueue.global().async {
            session.exclusive("restore") { order.append("restore-start") }
            exclusiveDone.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(order.items, [], "Exclusive access cannot enter before in-flight shared work finishes")
        XCTAssertTrue(session.shouldYield, "Yield requested while exclusive access is waiting")
        XCTAssertNil(session.shared { 1 }, "New shared work skips while exclusive access is waiting")
        releaseShared.signal()
        wait(for: [exclusiveDone], timeout: 2)
        XCTAssertEqual(order.items, ["shared-end", "restore-start"])
    }

    /// Stalled in-flight shared work (wedged SLS): start after the drain bound and log once; never block the pipeline indefinitely.
    func testExclusiveProceedsAfterDrainTimeoutAndLogs() {
        let log = LockedLog()
        let session = SkyLightSession(drainTimeout: 0.1, log: log)
        let sharedEntered = DispatchSemaphore(value: 0), releaseShared = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = session.shared {
                sharedEntered.signal()
                releaseShared.wait()
            }
        }
        sharedEntered.wait()
        var entered = false
        session.exclusive("undo") { entered = true }
        releaseShared.signal()
        XCTAssertTrue(entered, "Enter exclusive access after the drain timeout")
        XCTAssertEqual(log.items.count, 1)
        XCTAssertTrue(log.items[0].hasPrefix("[undo] action=exclusive-drain result=timeout detail=shared-in-flight=1"),
                      "Actual: \(log.items)")
    }

    /// Two shared operations (persistence composition / pending writes) may overlap, but SLS read sections exclude each other: second waits for first read.
    func testConcurrentSharedSerializeOnlyTheirSLSReads() {
        let session = SkyLightSession()
        let firstReading = DispatchSemaphore(value: 0), releaseFirst = DispatchSemaphore(value: 0)
        let secondDone = expectation(description: "second shared finished")
        let order = LockedLog()
        DispatchQueue.global().async {
            _ = session.shared {
                session.slsRead {
                    firstReading.signal()
                    releaseFirst.wait()
                    order.append("first-read-end")
                }
            }
        }
        firstReading.wait()
        DispatchQueue.global().async {
            _ = session.shared {
                order.append("second-body")
                session.slsRead { order.append("second-read") }
            }
            secondDone.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(order.items, ["second-body"], "Shared bodies remain concurrent; SLS read waits for its predecessor")
        releaseFirst.signal()
        wait(for: [secondDone], timeout: 2)
        XCTAssertEqual(order.items, ["second-body", "first-read-end", "second-read"])
    }

    func testSerializingReadsWrapsEverySpaceRead() {
        let session = SkyLightSession()
        let base = ReadLockProbe(session: session)
        let spaces = session.serializingReads(of: base)
        XCTAssertEqual(try spaces.managedSpaces(), [])
        XCTAssertEqual(try spaces.spaceIDsByWindowID(), [:])
        XCTAssertEqual(spaces.orderedOutWindowIDs(among: [1]), [])
        XCTAssertEqual(base.heldDuringReads.items, ["held", "held", "held"])
    }

    /// Each exclusive request increments generation (detect stale in-flight AX writes after return); shared work does not change it.
    func testExclusiveGenerationAdvancesPerExclusiveRequest() {
        let session = SkyLightSession()
        let start = session.exclusiveGeneration
        _ = session.shared { 1 }
        XCTAssertEqual(session.exclusiveGeneration, start)
        session.exclusive("restore") {
            XCTAssertEqual(session.exclusiveGeneration, start + 1, "Generation already increments on exclusive entry (including queued requests)")
        }
        session.exclusive("undo") {}
        XCTAssertEqual(session.exclusiveGeneration, start + 2)
    }
}

/// Probe whether the SLS read lock is held: another thread cannot enter slsRead within 0.1s = current read is under lock.
private final class ReadLockProbe: SpaceProviding, @unchecked Sendable {
    let session: SkyLightSession
    let heldDuringReads = LockedLog()
    init(session: SkyLightSession) { self.session = session }

    private func probe() {
        let entered = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { self.session.slsRead { _ = entered.signal() } }
        let otherEntered = entered.wait(timeout: .now() + 0.1) == .success
        heldDuringReads.append(otherEntered ? "free" : "held")
    }

    func managedSpaces() throws -> [SpaceEntry] { probe(); return [] }
    func spaceIDsByWindowID() throws -> [UInt32: Int64] { probe(); return [:] }
    func orderedOutWindowIDs(among windowIDs: [UInt32]) -> Set<UInt32>? { probe(); return [] }
}

private final class LockedLog: LogWriting, @unchecked Sendable {
    func write(_ line: String) { append(line) }
    private let lock = NSLock()
    private var _items: [String] = []
    var items: [String] { lock.lock(); defer { lock.unlock() }; return _items }
    func append(_ s: String) { lock.lock(); _items.append(s); lock.unlock() }
}
