import Foundation

// SkyLightSession.swift — exclusive access to SkyLight (SLS) and window geometry for restore/undo pipelines.
// Background: SkyLight is not thread-safe; SLS reads during poller persistence composition raced with the pipeline, causing managedSpaces failures →
// empty entries → silent L2 skips for the whole round (production reproduction 11-03; disappeared in DebugCLI without a poller).
// Semantics:
//   - exclusive: held by restore/undo pipelines. Multiple pipelines (undo + auto restore can start on different queues) run serially;
//     wait for in-flight shared work to drain, with a bound (do not block forever on wedged SLS; log once on timeout and proceed).
//   - shared: background readers/writers (poller sampling/persistence, pending writes). Return nil immediately if exclusive is held or queued = skip this round.
//   - shouldYield: exclusive held or queued; long batches (pending writes) yield midway to speed draining.
//   - slsRead: shared work does not mutually exclude (CG sampling must not wait behind seconds-long AX writes); serialize only each shared SLS read section.
//   - exclusiveGeneration: increment for each exclusive request; after an in-flight AX write returns, detect whether a pipeline started meanwhile = stale result.

public final class SkyLightSession: @unchecked Sendable {
    private let cond = NSCondition()
    /// Count of held + queued exclusive requests.
    private var exclusiveRequests = 0
    private var exclusiveHeld = false
    private var sharedInFlight = 0
    private var generation: UInt64 = 0
    /// Separate from cond: blocked SLS reads must not delay exclusive/shared state checks.
    private let slsReadLock = NSLock()
    private let drainTimeout: TimeInterval
    private let log: LogWriting?

    public init(drainTimeout: TimeInterval = 3, log: LogWriting? = nil) {
        self.drainTimeout = drainTimeout
        self.log = log
    }

    /// label is the log prefix (restore / undo).
    public func exclusive<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        cond.lock()
        exclusiveRequests += 1
        generation &+= 1
        while exclusiveHeld { cond.wait() }
        exclusiveHeld = true
        let started = Date()
        let deadline = started.addingTimeInterval(drainTimeout)
        while sharedInFlight > 0, cond.wait(until: deadline) {}
        let leftover = sharedInFlight
        cond.unlock()
        if leftover > 0 {
            log?.write("[\(label)] action=exclusive-drain result=timeout detail=shared-in-flight=\(leftover) "
                + "waited=\(Int(Date().timeIntervalSince(started) * 1000))ms")
        }
        defer {
            cond.lock()
            exclusiveHeld = false
            exclusiveRequests -= 1
            cond.broadcast()
            cond.unlock()
        }
        return try body()
    }

    /// Execute body only when no exclusive request is held/queued; otherwise return nil without executing.
    public func shared<T>(_ body: () throws -> T) rethrows -> T? {
        cond.lock()
        guard exclusiveRequests == 0 else { cond.unlock(); return nil }
        sharedInFlight += 1
        cond.unlock()
        defer { cond.lock(); sharedInFlight -= 1; cond.broadcast(); cond.unlock() }
        return try body()
    }

    public var shouldYield: Bool {
        cond.lock(); defer { cond.unlock() }
        return exclusiveRequests > 0
    }

    /// Read generation before checking shouldYield == false; a subsequent generation change means a pipeline started during this operation.
    public var exclusiveGeneration: UInt64 {
        cond.lock(); defer { cond.unlock() }
        return generation
    }

    /// SLS read section for shared callers (serialized among background readers; exclude AX writes and CG sampling).
    public func slsRead<T>(_ body: () throws -> T) rethrows -> T {
        slsReadLock.lock(); defer { slsReadLock.unlock() }
        return try body()
    }

    /// SpaceProviding that routes every read through slsRead (for persistence composition).
    public func serializingReads(of spaces: SpaceProviding) -> SpaceProviding {
        SLSReadSerializedSpaces(base: spaces, session: self)
    }
}

private struct SLSReadSerializedSpaces: SpaceProviding {
    let base: SpaceProviding
    let session: SkyLightSession

    func managedSpaces() throws -> [SpaceEntry] { try session.slsRead { try base.managedSpaces() } }
    func spaceIDsByWindowID() throws -> [UInt32: Int64] { try session.slsRead { try base.spaceIDsByWindowID() } }
    func orderedOutWindowIDs(among windowIDs: [UInt32]) -> Set<UInt32>? {
        session.slsRead { base.orderedOutWindowIDs(among: windowIDs) }
    }
}
