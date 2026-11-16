import AppKit
import AXFacade
import Core
import CoreGraphics
import Foundation
import SnapshotEngine

// Deferred geometry preserves one-shot semantics for background windows missing from AX: record the target during Restore, apply it once when its Space becomes active, then stop tracking it.

/// Coordinates pending recording, snapshot overrides, and application on visibility changes. Internally uses DeferredGeometryStore for persistence and DeferredGeometryApplier for AX writes, readback, and bounded retries.
public final class DeferredGeometry: DeferredGeometryPort, @unchecked Sendable {
    private let store: DeferredGeometryStore
    private let applier: DeferredGeometryApplier
    private let spaces: SpaceBridge
    private let session: SkyLightSession
    private let log: LogWriting?
    /// Serial consumer queue shared by polling and Space-change events.
    private let queue = DispatchQueue(label: "winductor.deferred-geometry")

    public init(directory: URL, spaces: SpaceBridge, session: SkyLightSession,
                writer: WindowGeometryWriting = AXGeometryWriter(),
                displaysProvider: @escaping () -> [Displays.Info] = Displays.active,
                log: LogWriting? = nil,
                frameReader: (@Sendable (UInt32) -> CGRect?)? = nil) {
        store = DeferredGeometryStore(directory: directory)
        applier = DeferredGeometryApplier(store: store, writer: writer, displaysProvider: displaysProvider,
                                          log: log, frameReader: frameReader, session: session)
        self.spaces = spaces
        self.session = session
        self.log = log
    }

    /// Replace pending entries for this Restore; invalidate unconsumed work from the previous round.
    func replacePending(_ entries: [PendingGeometryEntry]) {
        store.save(entries)
    }

    /// An old write may remain in flight after drain timeout. Check before pipeline placement and enqueue the current target again afterward; the serial consumer then reapplies it after the old write completes.
    func isApplying(windowID: UInt32) -> Bool {
        applier.isApplying(windowID: windowID)
    }

    public func geometryOverrides() -> [UInt32: WindowGeometryOverride] {
        Dictionary(store.load().map {
            ($0.windowID, WindowGeometryOverride(displayUUID: $0.displayUUID, x: $0.x, y: $0.y, w: $0.w, h: $0.h))
        }, uniquingKeysWith: { a, _ in a })
    }

    /// Delay only past the start of the Space animation. Fast elementInvalid retries handle windows not yet in AX without consuming the failure budget.
    static let spaceChangeDelay: TimeInterval = 0.15

    private var timer: DispatchSourceTimer?
    private var spaceObserver: NSObjectProtocol?
    private var center: NotificationCenter?

    /// Start 2-second polling plus immediate Space-change consumption. The timer retains this service so assembly-local instances survive; stop() breaks the cycle.
    public func start(interval: TimeInterval = 2.0,
                      center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + interval, repeating: interval)
        t.setEventHandler { self.tick(source: "timer") }
        t.resume()
        timer = t
        self.center = center
        spaceObserver = center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                           object: nil, queue: nil) { _ in
            self.queue.asyncAfter(deadline: .now() + Self.spaceChangeDelay) { self.tick(source: "space-change") }
        }
    }

    public func stop() {
        if let spaceObserver { center?.removeObserver(spaceObserver) }
        spaceObserver = nil
        // Clear the callback before cancellation to break its strong reference synchronously; GCD releases cancelled sources asynchronously.
        timer?.setEventHandler(handler: nil)
        timer?.cancel()
        timer = nil
    }

    /// Consume once, returning cheaply when no work exists or a pipeline owns the session. Use active Space membership to determine writability: CG visibility alone previously missed background-window transitions. The source tag measures Space-change-to-write latency.
    func tick(source: String = "timer") {
        _ = session.shared { tickShared(source: source) }
    }

    /// Last read failure, logged once to avoid poll spam. Access only from the serial queue or test thread.
    private var lastReadFailure: String?

    private func tickShared(source: String) {
        let pending = store.load()
        guard !pending.isEmpty else { return }
        let active: Set<Int64>
        let byWindow: [UInt32: Int64]
        do {
            (active, byWindow) = try session.slsRead {
                (try spaces.activeSpaceIDs(), try spaces.spaceIDsByWindowID())
            }
            lastReadFailure = nil
        } catch {
            let failure = "\(error)"
            if failure != lastReadFailure {
                log?.write("[restore] action=deferred-consume result=fail detail=space-read \(failure) pending=\(pending.count)")
                lastReadFailure = failure
            }
            return
        }
        let eligible = pending.map(\.windowID).filter { byWindow[$0].map(active.contains) ?? false }
        guard !eligible.isEmpty, !session.shouldYield else { return }
        log?.write("[restore] action=deferred-consume source=\(source) eligible=\(eligible.count) pending=\(pending.count)")
        applier.applyPending(windowIDs: eligible, shouldYield: { [session] in session.shouldYield })
    }
}

/// One pending geometry target: window ID, target display, and normalized snapshot coordinates.
public struct PendingGeometryEntry: Codable, Equatable, Sendable {
    public let windowID: UInt32
    public let displayUUID: String
    public let x: Double, y: Double, w: Double, h: Double
    /// Failed application attempts. Missing values decode as zero for older files.
    public var failedAttempts: Int?

    public init(windowID: UInt32, displayUUID: String, x: Double, y: Double, w: Double, h: Double,
                failedAttempts: Int? = nil) {
        self.windowID = windowID
        self.displayUUID = displayUUID
        self.x = x; self.y = y; self.w = w; self.h = h
        self.failedAttempts = failedAttempts
    }
}

/// Persist pending entries as JSON. Restore replaces the whole set, invalidating earlier work.
public final class DeferredGeometryStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()

    public init(directory: URL, fileName: String = "pending-geometry.json") {
        self.url = directory.appendingPathComponent(fileName)
    }

    public func load() -> [PendingGeometryEntry] {
        lock.lock(); defer { lock.unlock() }
        return unlockedLoad()
    }

    /// Read-modify-write under lock so a consumer updates only its entry and cannot overwrite a newer Restore's pending set.
    public func update(_ transform: (inout [PendingGeometryEntry]) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var entries = unlockedLoad()
        transform(&entries)
        unlockedSave(entries)
    }

    private func unlockedLoad() -> [PendingGeometryEntry] {
        guard let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([PendingGeometryEntry].self, from: data) else { return [] }
        return entries
    }

    public func save(_ entries: [PendingGeometryEntry]) {
        lock.lock(); defer { lock.unlock() }
        unlockedSave(entries)
    }

    private func unlockedSave(_ entries: [PendingGeometryEntry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Remove and persist one entry after it has been consumed.
    public func remove(windowID: UInt32) {
        update { $0.removeAll { $0.windowID == windowID } }
    }
}

/// Apply pending geometry once a window's Space is active and AX is reachable. Remove on success; retry failures up to maxAttempts because AX can lag behind a Space switch.
public final class DeferredGeometryApplier: @unchecked Sendable {
    /// Per-window attempt limit, including the first attempt. Polling every 2 seconds covers short AX delays.
    public static let maxAttempts = 3
    /// Fast retries for windows absent from AX during Space animations do not consume the failure budget, avoiding a visibly delayed next poll.
    public static let elementInvalidQuickRetries = 4

    private let store: DeferredGeometryStore
    private let writer: WindowGeometryWriting
    private let displaysProvider: () -> [Displays.Info]
    private let log: LogWriting?
    /// Read geometry back after writing; nil means unavailable. AX success can still leave an incorrect frame.
    private let frameReader: @Sendable (UInt32) -> CGRect?
    /// Delay before readback to observe asynchronous frame rebound.
    private let readBackDelay: TimeInterval
    /// Interval between fast retries.
    private let elementInvalidRetryInterval: TimeInterval
    /// Readback tolerance in points. Small character-grid rounding differences are accepted.
    static let readBackTolerance: CGFloat = 10
    /// Session generation detects pipelines that start during a timed-out deferred write; stale results neither consume work nor count failure.
    private let session: SkyLightSession
    private let inFlight = LockedWindowIDs()

    public init(store: DeferredGeometryStore,
                writer: WindowGeometryWriting = AXGeometryWriter(),
                displaysProvider: @escaping () -> [Displays.Info] = Displays.active,
                log: LogWriting? = nil,
                frameReader: (@Sendable (UInt32) -> CGRect?)? = nil,
                readBackDelay: TimeInterval? = nil,
                elementInvalidRetryInterval: TimeInterval? = nil,
                session: SkyLightSession = SkyLightSession()) {
        self.store = store
        self.writer = writer
        self.displaysProvider = displaysProvider
        self.log = log
        self.session = session
        // Injected readers do not wait. Production waits 0.3 seconds before readback and 0.15 seconds between elementInvalid retries.
        self.readBackDelay = readBackDelay ?? (frameReader == nil ? 0.3 : 0)
        self.elementInvalidRetryInterval = elementInvalidRetryInterval ?? (frameReader == nil ? 0.15 : 0)
        self.frameReader = frameReader ?? { wid in
            guard let element = AXFacade.findWindow(withWindowID: wid),
                  let origin = try? AXFacade.position(of: element),
                  let size = try? AXFacade.size(of: element) else { return nil }
            return CGRect(origin: origin, size: size)
        }
    }

    /// Apply one pending entry without fast retries. True means work existed. Because AX may block while Restore replaces the pending set, update only the matching window and target under lock.
    @discardableResult
    public func applyIfPending(windowID: UInt32) -> Bool {
        attempt(windowID: windowID, deferAXMissing: false) != .noPending
    }

    /// Batch application indexes AX once per owner PID and writes concurrently. Missing AX windows rebuild the index between fast retries, charging only the final failure. Check yielding before each entry so a newly started Restore takes priority.
    public func applyPending(windowIDs: [UInt32], shouldYield: () -> Bool) {
        var remaining = windowIDs
        var round = 0
        while !remaining.isEmpty, !shouldYield() {
            if round > 0 {
                if elementInvalidRetryInterval > 0 { Thread.sleep(forTimeInterval: elementInvalidRetryInterval) }
                if shouldYield() { return }  // Restore started during the wait; yield without building an AX index.
            }
            writer.prepare(windowIDs: remaining)
            let batch = remaining
            let isLastRound = round == Self.elementInvalidQuickRetries
            let missing = LockedWindowIDs()
            withoutActuallyEscaping(shouldYield) { yield in
                let yieldBox = UncheckedBox(yield)
                DispatchQueue.concurrentPerform(iterations: batch.count) { i in
                    if yieldBox.value() { return }
                    if attempt(windowID: batch[i], deferAXMissing: !isLastRound) == .axMissing {
                        missing.append(batch[i])
                    }
                }
            }
            remaining = missing.items
            round += 1
        }
    }

    func isApplying(windowID: UInt32) -> Bool {
        inFlight.contains(windowID)
    }

    private enum Attempt { case noPending, handled, axMissing }

    /// When deferAXMissing is true, leave absent AX windows for the next caller retry without counting failure.
    private func attempt(windowID: UInt32, deferAXMissing: Bool) -> Attempt {
        // Register the write and capture generation before reading pending work so the pipeline cannot miss an in-flight write.
        inFlight.append(windowID)
        defer { inFlight.remove(windowID) }
        let generation = session.exclusiveGeneration
        if session.shouldYield { return .handled }
        guard let entry = store.load().first(where: { $0.windowID == windowID }) else { return .noPending }
        func isStale() -> Bool {
            guard session.exclusiveGeneration != generation else { return false }
            log?.write("[restore] deferred wid=\(windowID) result=stale detail=pipeline-started-during-apply")
            return true
        }
        func isSameEntry(_ e: PendingGeometryEntry) -> Bool {
            e.windowID == entry.windowID && e.displayUUID == entry.displayUUID
                && e.x == entry.x && e.y == entry.y && e.w == entry.w && e.h == entry.h
        }
        func consume() { store.update { $0.removeAll(where: isSameEntry) } }
        func retryOrDrop(_ detail: String) {
            let attempts = (entry.failedAttempts ?? 0) + 1
            let retry = attempts < Self.maxAttempts
            store.update { entries in
                guard let idx = entries.firstIndex(where: isSameEntry) else { return }
                if retry { entries[idx].failedAttempts = attempts } else { entries.remove(at: idx) }
            }
            log?.write("[restore] deferred wid=\(windowID) result=fail detail=\(detail) "
                + "attempt=\(attempts)/\(Self.maxAttempts)\(retry ? " retry" : " dropped")")
        }
        let display = displaysProvider().first { $0.uuid == entry.displayUUID }
            ?? displaysProvider().first
        guard let display, display.bounds.width > 0, display.bounds.height > 0 else {
            retryOrDrop("no-active-display")
            return .handled
        }
        func ratio(_ v: Double) -> CGFloat { CGFloat(LiveWindowLocator.clampRatio(v)) }
        let position = CGPoint(x: display.bounds.minX + ratio(entry.x) * display.bounds.width,
                               y: display.bounds.minY + ratio(entry.y) * display.bounds.height)
        let size = CGSize(width: ratio(entry.w) * display.bounds.width,
                          height: ratio(entry.h) * display.bounds.height)
        if isStale() { return .handled }
        do {
            do {
                try writer.apply(windowID: windowID, position: position, size: size)
            } catch {
                if isStale() { return .handled }
                throw error
            }
            if readBackDelay > 0 { Thread.sleep(forTimeInterval: readBackDelay) }
            if isStale() { return .handled }
            if let actual = frameReader(windowID) {
                let t = Self.readBackTolerance
                let fits = abs(actual.minX - position.x) <= t && abs(actual.minY - position.y) <= t
                    && abs(actual.width - size.width) <= t && abs(actual.height - size.height) <= t
                if !fits {
                    retryOrDrop("readback-mismatch want=\(Self.frameText(CGRect(origin: position, size: size))) "
                        + "got=\(Self.frameText(actual))")
                    return .handled
                }
            }
            consume()
            log?.write("[restore] deferred wid=\(windowID) result=ok detail=background-window-became-visible")
        } catch where deferAXMissing && Self.isAXMissing(error) {
            return .axMissing
        } catch {
            retryOrDrop("\(error)")
        }
        return .handled
    }

    /// The window is absent from AX: lookup fails with elementInvalid, or the owning app's index excludes it as notAXWindow.
    static func isAXMissing(_ error: Error) -> Bool {
        if let error = error as? AXFacadeError, case .elementInvalid = error { return true }
        return (error as? RestoreEngineError) == .notAXWindow
    }

    private static func frameText(_ r: CGRect) -> String {
        "(x=\(Int(r.minX)),y=\(Int(r.minY)),w=\(Int(r.width)),h=\(Int(r.height)))"
    }
}

/// Thread-safe window-ID set for missing AX entries and in-flight writes, also read by concurrent pipeline L1 lanes.
private final class LockedWindowIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [UInt32] = []
    var items: [UInt32] { lock.lock(); defer { lock.unlock() }; return _items }
    func append(_ wid: UInt32) { lock.lock(); _items.append(wid); lock.unlock() }
    func contains(_ wid: UInt32) -> Bool { lock.lock(); defer { lock.unlock() }; return _items.contains(wid) }
    func remove(_ wid: UInt32) {
        lock.lock(); defer { lock.unlock() }
        if let i = _items.firstIndex(of: wid) { _items.remove(at: i) }
    }
}

/// Wrap the non-Sendable yield closure for concurrentPerform; it only reads thread-safe SkyLightSession.shouldYield.
private struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
