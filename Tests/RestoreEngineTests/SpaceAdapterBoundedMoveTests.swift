import XCTest
@testable import SpaceAdapter

/// Bound bridge operations: synchronous private APIs can stall WindowServer for minutes; an observable timeout lets the pipeline continue.
final class SpaceAdapterBoundedMoveTests: XCTestCase {
    func testBoundedMoveReturnsCompletedWhenRunnerFinishesInTime() {
        let outcome = SpaceAdapter.performBridgedMoveBounded([1], spaceID: 9, timeout: 2) { _, _ in nil }
        guard case .completed(let issue) = outcome else {
            XCTFail("Expected completed result within the deadline"); return
        }
        XCTAssertNil(issue)
    }

    func testBoundedMoveReturnsCompletedWithIssueWhenRunnerReports() {
        let outcome = SpaceAdapter.performBridgedMoveBounded([1], spaceID: 9, timeout: 2) { _, _ in "op failed" }
        guard case .completed(let issue) = outcome else {
            XCTFail("Expected completed result"); return
        }
        XCTAssertEqual(issue, "op failed")
    }

    func testBoundedMoveTimesOutWhenRunnerBlocks() {
        let start = Date()
        let outcome = SpaceAdapter.performBridgedMoveBounded([1], spaceID: 9, timeout: 0.2) { _, _ in
            Thread.sleep(forTimeInterval: 2)  // Simulate a long WindowServer stall.
            return nil
        }
        if case .completed = outcome { XCTFail("A blocked runner must time out") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, "Return at the timeout without waiting for the runner")
    }
}

/// Bound SkyLight reads too, since membership queries can stall alongside moves.
final class SpaceAdapterBoundedReadTests: XCTestCase {
    func testBoundedReadReturnsValueWhenReaderFinishesInTime() {
        let ids = SpaceAdapter.spaceIDsBounded(7, timeout: 2) { _ in [5] }
        XCTAssertEqual(ids, [5])
    }

    func testBoundedReadReturnsNilWhenReaderBlocks() {
        let start = Date()
        let ids = SpaceAdapter.spaceIDsBounded(7, timeout: 0.2) { _ in
            Thread.sleep(forTimeInterval: 2)
            return [5]
        }
        XCTAssertNil(ids, "Blocked membership reads return nil")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, "Respect the timeout bound")
    }
}

/// Poll post-bridge membership instead of always waiting 1.2 seconds.
final class SpaceAdapterSettleTests: XCTestCase {
    /// Thread-safe read counter used by global-queue bounded reads.
    final class CountingReader: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        let respond: (Int) -> [Int64]?
        init(_ respond: @escaping (Int) -> [Int64]?) { self.respond = respond }
        func read(_ wid: UInt32) throws -> [Int64] {
            lock.lock(); calls += 1; let n = calls; lock.unlock()
            guard let ids = respond(n) else { Thread.sleep(forTimeInterval: 2); return [] }
            return ids
        }
    }

    func testReturnsMovedAsSoonAsAttributionChanges() {
        let reader = CountingReader { n in n >= 2 ? [9] : [5] }
        let start = Date()
        let result = SpaceAdapter.awaitAttributionChange(
            [1], before: [[5]], settle: 1.2, poll: 0.02, readTimeout: 1, reader: reader.read)
        XCTAssertEqual(result, .moved)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.6, "Return promptly once membership settles")
    }

    func testMultiWindowWaitsUntilEveryWindowChanged() {
        // Window one settles immediately, window two on read four; return only after both settle.
        let r1 = CountingReader { _ in [9] }
        let r2 = CountingReader { n in n >= 4 ? [9] : [5] }
        let result = SpaceAdapter.awaitAttributionChange(
            [1, 2], before: [[5], [5]], settle: 2, poll: 0.02, readTimeout: 1,
            reader: { $0 == 1 ? try r1.read($0) : try r2.read($0) })
        XCTAssertEqual(result, .moved)
    }

    func testPartialChangeAtDeadlineStillCountsAsMoved() {
        let result = SpaceAdapter.awaitAttributionChange(
            [1, 2], before: [[5], [5]], settle: 0.2, poll: 0.02, readTimeout: 1,
            reader: { $0 == 1 ? [9] : [5] })
        XCTAssertEqual(result, .moved, "Any changed membership retains moved semantics")
    }

    func testUnchangedAfterFullSettleIsNoOp() {
        let start = Date()
        let result = SpaceAdapter.awaitAttributionChange(
            [1], before: [[5]], settle: 0.3, poll: 0.02, readTimeout: 1, reader: { _ in [5] })
        XCTAssertEqual(result, .unchanged)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.3, "No-op classification waits for the full settle interval")
    }

    func testReadTimeoutIsUnknown() {
        let reader = CountingReader { _ in nil }
        let result = SpaceAdapter.awaitAttributionChange(
            [1], before: [[5]], settle: 1.2, poll: 0.02, readTimeout: 0.1, reader: reader.read)
        XCTAssertEqual(result, .unknown(wid: 1))
    }
}

/// Runtime no-op degradation lasts one Restore round, not the process lifetime.
final class SpaceAdapterRuntimeNoOpTests: XCTestCase {
    func testNoOpMarkHoldsUntilClearedForNextRound() {
        let adapter = SpaceAdapter()
        adapter.markRuntimeNoOp(detail: "test")
        XCTAssertEqual(adapter.probeLayer(.bridge).reason, "no-op", "Keep runtime no-op degradation for this round")

        adapter.clearRuntimeNoOp()
        XCTAssertNotEqual(adapter.probeLayer(.bridge).reason, "no-op", "Clear prior no-op degradation for a new round")
    }
}

/// Batch direct minimized bridging avoids serial fixed waits per window.
final class SpaceAdapterMinimizedDirectMoveTests: XCTestCase {
    /// Thread-safe WindowServer membership fake updates selected windows after the runner executes.
    final class FakeWindowServer: @unchecked Sendable {
        private let lock = NSLock()
        private var byWindow: [UInt32: [Int64]]
        private let immovable: Set<UInt32>
        private(set) var performs: [[UInt32]] = []
        init(_ byWindow: [UInt32: [Int64]], immovable: Set<UInt32> = []) {
            self.byWindow = byWindow
            self.immovable = immovable
        }
        func read(_ wid: UInt32) throws -> [Int64] {
            lock.lock(); defer { lock.unlock() }
            return byWindow[wid] ?? []
        }
        func perform(_ wids: [UInt32], _ spaceID: UInt64) -> String? {
            lock.lock(); defer { lock.unlock() }
            performs.append(wids)
            for w in wids where !immovable.contains(w) { byWindow[w] = [Int64(spaceID)] }
            return nil
        }
        var performCalls: [[UInt32]] { lock.lock(); defer { lock.unlock() }; return performs }
    }

    func testReturnsAsSoonAsAttributionChangesWithoutWaitingFullSettle() throws {
        let ws = FakeWindowServer([1: [5]])
        let start = Date()
        let moved = try SpaceAdapter.directMoveMinimized(
            [1], spaceID: 9, settle: 1.2, poll: 0.02, readTimeout: 1,
            reader: ws.read, runner: ws.perform)
        XCTAssertEqual(moved, [1])
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.6, "Return promptly once membership settles")
    }

    func testBatchPerformsOnceAndReportsOnlyMovedWindows() throws {
        // One perform for three windows; failed window three is absent from results, and already-correct window four needs no perform.
        let ws = FakeWindowServer([1: [5], 2: [5], 3: [5], 4: [9]], immovable: [3])
        let moved = try SpaceAdapter.directMoveMinimized(
            [1, 2, 3, 4], spaceID: 9, settle: 0.3, poll: 0.02, readTimeout: 1,
            reader: ws.read, runner: ws.perform)
        XCTAssertEqual(ws.performCalls, [[1, 2, 3]], "Bridge once per target; exclude already-correct windows")
        XCTAssertEqual(moved, [1, 2, 4])
    }

    func testUnchangedAfterFullSettleReturnsEmpty() throws {
        let ws = FakeWindowServer([1: [5]], immovable: [1])
        let start = Date()
        let moved = try SpaceAdapter.directMoveMinimized(
            [1], spaceID: 9, settle: 0.3, poll: 0.02, readTimeout: 1,
            reader: ws.read, runner: ws.perform)
        XCTAssertEqual(moved, [])
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.3, "Unmoved classification waits for the full settle interval")
    }

    func testAllAlreadyAtTargetSkipsPerform() throws {
        let ws = FakeWindowServer([1: [9]])
        let moved = try SpaceAdapter.directMoveMinimized(
            [1], spaceID: 9, settle: 1.2, poll: 0.02, readTimeout: 1,
            reader: ws.read, runner: ws.perform)
        XCTAssertEqual(moved, [1])
        XCTAssertTrue(ws.performCalls.isEmpty)
    }

    func testRunnerIssueThrows() {
        XCTAssertThrowsError(try SpaceAdapter.directMoveMinimized(
            [1], spaceID: 9, settle: 0.3, poll: 0.02, readTimeout: 1,
            reader: { _ in [5] }, runner: { _, _ in "op failed" }))
    }
}
