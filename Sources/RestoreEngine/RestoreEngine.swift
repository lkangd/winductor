import Localization
import AXFacade
import Core
import CoreGraphics
import Foundation
import SnapshotEngine
import SpaceAdapter

// One-shot Restore pipeline (spec §§6.3–6.8, 7.1, 7.4): Conservative Match → save Undo Snapshot → L2 Space/display bridging → L1 proportional geometry → L3 fullscreen → L4 minimized windows. Fullscreen apps are represented by Space bundle IDs, not window entries; geometry is never written after entering fullscreen. Each unavailable layer degrades independently. Matching is shared with the Verifier; never launch absent apps or touch unmatched, sticky, or unowned auxiliary windows. Emit per-window/layer diagnostics and final counts, then stop.

/// Cross-thread result box for bounded AX writes. Declared outside generic functions, like SpaceAdapter.BoundedResultBox.
private final class PlaceBox: @unchecked Sendable {
    // The worker writes and the caller polls. Lock the multiword Result to prevent torn reads.
    private let lock = NSLock()
    private var _value: Result<Void, Error>?
    var value: Result<Void, Error>? {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}

public enum RestoreEngineError: Error, Equatable, Sendable {
    case noActiveDisplay
    /// Abort before moving windows if the Undo Snapshot cannot be saved (spec §7.4).
    case undoSnapshotWriteFailed(String)
    /// Undo is unavailable because the Undo Snapshot is missing (spec §7.4).
    case undoSnapshotMissing
    /// Undo is unavailable because the snapshot is corrupt or unsupported. Parse failures may be quarantined; a later Restore replaces the snapshot.
    case undoSnapshotCorrupt(String)
    /// A bounded AX geometry write timed out; deferred geometry retries when the app becomes responsive.
    case axApplyTimeout
    /// The app's complete AX window list excludes this window, so positioning it would always fail.
    case notAXWindow

    /// User-facing explanation. Keep enum descriptions stable for diagnostic logs.
    public func message(localization: Localization = L10n.current) -> String {
        switch self {
        case .noActiveDisplay: return localization.text("error.noDisplay", table: "Restore")
        case .undoSnapshotMissing: return localization.text("error.undoMissing", table: "Restore")
        case .undoSnapshotCorrupt(let detail):
            return localization.format("error.undoCorrupt", table: "Restore", detail)
        case .undoSnapshotWriteFailed(let detail):
            return localization.format("error.undoWrite", table: "Restore", detail)
        case .axApplyTimeout: return localization.text("error.timeout", table: "Restore")
        case .notAXWindow: return localization.text("error.notAXWindow", table: "Restore")
        }
    }
}

/// One-shot Restore results: successful, skipped, and failed entries (spec §6.3).
public struct RestoreReport: Equatable, Sendable {
    /// Entries with no failed actions, including ordinary windows, fullscreen apps and minimized windows. Degraded skips are not failures.
    public let okCount: Int
    /// Unmatched entries, missing target displays, or unavailable layers. L3/L4 degradation leaves windows untouched.
    public let skipCount: Int
    /// Entries with at least one failed action, such as a bridge no-op or AX write failure.
    public let failCount: Int
    /// Matched entries, including Geometry Fallback matches.
    public let matchedCount: Int
    /// Live windows outside the snapshot, left untouched (spec §6.4b).
    public let untouchedLiveCount: Int
    /// Undo Snapshot destination.
    public let undoSnapshotURL: URL?
    /// Cooperative cancellation after a topology change. Moved windows stay in place; remaining entries count as skipped.
    public var cancelled: Bool = false
    /// Skipped fullscreen apps on other displays. Background fullscreen exit is unavailable; the notice asks users to exit fullscreen and restore again.
    public var fullscreenOnOtherDisplayCount: Int = 0
}

/// Thread-safe cooperative cancellation (display-presets §5.1). TriggerChain cancels on topology changes; the pipeline checks between windows and layers. Existing moves remain, and the Undo Snapshot stays available.
public final class RestoreCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false

    public init() {}

    public func cancel() {
        lock.lock(); _cancelled = true; lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return _cancelled
    }
}

/// Undo results use RestoreReport counting rules and additionally track pending fullscreen apps for Two-stage Undo (spec §8.6).
public struct UndoReport: Equatable, Sendable {
    /// Entries with no failed actions. Degraded skips are not failures.
    public let okCount: Int
    /// Unmatched entries, missing displays, degraded layers, and pending first-stage fullscreen entries.
    public let skipCount: Int
    /// Entries with at least one failed action, such as bridge no-ops or AX write failures.
    public let failCount: Int
    /// Matched entries, including Geometry Fallback matches.
    public let matchedCount: Int
    /// Live windows outside the snapshot, left untouched (spec §6.4b).
    public let untouchedLiveCount: Int
    /// Undo Snapshot destination. Retained until the next Restore; repeated Undo is idempotent (spec §7.4).
    public let undoSnapshotURL: URL
    /// Fullscreen entries requiring the user to press Esc before a second Undo finishes positioning them (spec §8.6).
    public let fullscreenPendingCount: Int
    /// The first stage is active whenever fullscreen entries remain pending.
    public var isTwoStageFirstPass: Bool { fullscreenPendingCount > 0 }

    /// Two-stage Undo guidance, present only on the first pass. Used by system notifications and DebugCLI.
    public var twoStageNotificationText: String? { twoStageNotificationText(localization: L10n.current) }

    public func twoStageNotificationText(localization: Localization) -> String? {
        guard fullscreenPendingCount > 0 else { return nil }
        return localization.format("undo.twoStage", table: "Restore", localization.number(Double(fullscreenPendingCount)))
    }
}

/// A live window with exactly one Space. Sticky and unowned auxiliary windows are conservatively excluded (spec §5.3).
public struct LiveRestoreWindow: Equatable, Sendable {
    public let sessionIdentity: WindowSessionIdentity?
    public let cgWindowID: UInt32
    public let bundleID: String
    public let title: String
    /// Stable display UUID. Space ownership takes precedence (Core.LiveWindowLocator).
    public let displayUUID: String
    /// Current Space id64 from SLSCopySpacesForWindows.
    public let spaceID: Int64
    /// Proportional geometry relative to the owning display (spec §7.2).
    public let x: Double, y: Double, w: Double, h: Double
    /// Original global bounds. A frame may remain on the old display after bridging; clipped normalized bounds cannot reconstruct it.
    public let bounds: CGRect
    public let minimized: Bool
    /// Whether the window belongs to a visible Space. Background AX-invisible windows use deferred geometry.
    public let isOnscreen: Bool
}

public final class RestoreEngine: @unchecked Sendable {
    /// One Undo Snapshot per topology, via PresetStore.undoURL.
    private let store: PresetStore
    private let spaces: SpaceBridge
    private let enumerator: WindowEnumerating
    private let ax: WindowAXProbing
    /// Pipeline deadline in seconds. Remaining entries are skipped so final notification counts arrive within a bound even if a system call stalls.
    private let pipelineDeadlineSeconds: TimeInterval
    /// Per-window L1 AX timeout. Slow applications defer geometry rather than delaying notifications by seconds per entry.
    private static let axApplyTimeoutSeconds: TimeInterval = 1.5
    private let geometry: WindowGeometryWriting
    /// SkyLight exclusivity serializes pipelines, snapshot writes, and deferred geometry.
    private let session: SkyLightSession
    /// Deferred geometry handles background windows absent from the AX tree.
    private let deferredGeometry: DeferredGeometry
    /// Pending entries for this round. Clear at pipeline start and replace the pending file on completion.
    private var runPendingGeometry: [PendingGeometryEntry] = []
    /// Protect shared L1 lane state: concurrent append caused heap corruption and could silently lose deferred entries.
    private let l1Lock = NSLock()
    /// L3 fullscreen writer (AXFullScreen).
    private let fullscreen: WindowFullScreenWriting
    /// L4 minimized-state writer (AXMinimized).
    private let minimize: WindowMinimizeWriting
    /// Fullscreen animation delay: use the upper bound of 0.5–1 seconds (spec §10.3); tests inject zero.
    private let fullscreenSettleSeconds: TimeInterval
    /// Minimum delay between the last actual bridge move and L1. Space membership settles before frames; allow WindowServer to finish so a late move does not overwrite geometry.
    private let postBridgeSettleSeconds: TimeInterval
    /// Time of the latest actual bridge move; accessed only on the serial L2 pipeline thread.
    private var lastBridgeMoveAt: Date?
    private let displaysProvider: () -> [Displays.Info]
    private let rotationProvider: (CGDirectDisplayID) -> Int
    private let log: LogWriting?
    /// Reuse SnapshotComposer to capture the Undo Snapshot with the shared schema (spec §7.3).
    private let composer: SnapshotComposer

    public init(store: PresetStore,
                spaces: SpaceBridge,
                enumerator: WindowEnumerating = CGWindowListEnumerator(),
                ax: WindowAXProbing = MinimalAXReader(),
                geometry: WindowGeometryWriting = AXGeometryWriter(),
                session: SkyLightSession = SkyLightSession(),
                fullscreen: WindowFullScreenWriting = AXFullScreenWriter(),
                minimize: WindowMinimizeWriting = AXMinimizeWriter(),
                fullscreenSettleSeconds: TimeInterval = 1.0,
                postBridgeSettleSeconds: TimeInterval = 0.3,
                pipelineDeadlineSeconds: TimeInterval = 90,
                deferredGeometry: DeferredGeometry? = nil,
                displaysProvider: @escaping () -> [Displays.Info] = Displays.active,
                rotationProvider: @escaping (CGDirectDisplayID) -> Int = Displays.rotation,
                log: LogWriting? = nil) {
        self.store = store
        self.spaces = spaces
        self.enumerator = enumerator
        self.ax = ax
        self.geometry = geometry
        self.session = session
        self.fullscreen = fullscreen
        self.minimize = minimize
        self.fullscreenSettleSeconds = fullscreenSettleSeconds
        self.postBridgeSettleSeconds = postBridgeSettleSeconds
        self.pipelineDeadlineSeconds = pipelineDeadlineSeconds
        // DebugCLI and tests default to a neighboring pending file consumed by the running app's deferred geometry service.
        self.deferredGeometry = deferredGeometry
            ?? DeferredGeometry(directory: store.directory, spaces: spaces, session: session, log: log)
        self.displaysProvider = displaysProvider
        self.rotationProvider = rotationProvider
        self.log = log
        self.composer = SnapshotComposer(spaces: spaces, ax: ax)
    }

    /// One-shot Restore. Only startup failures throw (no displays or failed Undo Snapshot write); individual window failures are logged and counted without aborting (spec §6.3).
    @discardableResult
    public func restore(snapshot: Snapshot) throws -> RestoreReport {
        try restore(snapshot: snapshot, preserveUndo: false)
    }

    /// preserveUndo keeps the original Undo Snapshot during aftershock replays. Capturing the disrupted intermediate layout would lose the state before the first Restore.
    @discardableResult
    public func restore(snapshot: Snapshot, preserveUndo: Bool) throws -> RestoreReport {
        try restore(snapshot: snapshot, preserveUndo: preserveUndo, cancellation: nil)
    }

    /// An optional cooperative cancellation token. Unstarted entries become skips and cancelled is true; the already-saved Undo Snapshot remains usable.
    @discardableResult
    public func restore(snapshot: Snapshot, preserveUndo: Bool,
                        cancellation: RestoreCancellation?) throws -> RestoreReport {
        // Read topology under exclusivity; displays may change while waiting for another pipeline.
        let counts = try session.exclusive("restore") { () throws -> PipelineCounts in
            let displays = try activeDisplays(label: "restore")
            return try runPipelineExclusive(snapshot: snapshot, mode: .restore, displays: displays,
                                            preserveUndo: preserveUndo, cancellation: cancellation)
        }
        return RestoreReport(
            okCount: counts.okCount, skipCount: counts.skipCount, failCount: counts.failCount,
            matchedCount: counts.matchedCount, untouchedLiveCount: counts.untouchedLiveCount,
            undoSnapshotURL: counts.undoSnapshotURL, cancelled: counts.cancelled,
            fullscreenOnOtherDisplayCount: counts.fullscreenOnOtherDisplayCount)
    }

    /// Undo replays the saved pre-Restore layout using the same pipeline. First-stage fullscreen entries are skipped and counted as pending until the user exits fullscreen with Esc; the next Undo finishes geometry. Retain the snapshot for idempotent repeats. Missing/corrupt snapshots or absent displays throw (spec §§7.4, 8.6).
    public func undo() throws -> UndoReport {
        // Read the Undo Snapshot under exclusivity so a queued Undo sees the preceding Restore's newly saved snapshot.
        let (counts, undoURL) = try session.exclusive("undo") { () throws -> (PipelineCounts, URL) in
            let displays = try activeDisplays(label: "undo")
            let loaded = try readUndoSnapshot(displays: displays, quarantineOnCorrupt: true)
            return (try runPipelineExclusive(snapshot: loaded.snapshot, mode: .undo, displays: displays,
                                             preserveUndo: false), loaded.url)
        }
        return UndoReport(
            okCount: counts.okCount, skipCount: counts.skipCount, failCount: counts.failCount,
            matchedCount: counts.matchedCount, untouchedLiveCount: counts.untouchedLiveCount,
            undoSnapshotURL: undoURL,
            fullscreenPendingCount: counts.fullscreenPendingCount)
    }

    private func activeDisplays(label: String) throws -> [Displays.Info] {
        let displays = displaysProvider()
        guard !displays.isEmpty else {
            log?.write("[\(label)] abort reason=no-active-display")
            throw RestoreEngineError.noActiveDisplay
        }
        return displays
    }

    /// Undo is available only when its snapshot exists and parses. Corrupt snapshots disable the action safely; stale menu callbacks still receive an explicit error.
    public func canUndo() -> Bool {
        let displays = displaysProvider()
        guard !displays.isEmpty else { return false }
        return (try? readUndoSnapshot(displays: displays, quarantineOnCorrupt: false)) != nil
    }

    /// Missing snapshots throw undoSnapshotMissing; unsupported versions or parse failures throw undoSnapshotCorrupt. Quarantine only parse failures when requested; availability checks are read-only.
    private func readUndoSnapshot(displays: [Displays.Info],
                                  quarantineOnCorrupt: Bool) throws -> (snapshot: Snapshot, url: URL) {
        let undoURL = store.undoURL(topologyKey: topologyKey(of: displays))
        guard FileManager.default.fileExists(atPath: undoURL.path) else {
            log?.write("[undo] abort reason=undo-snapshot-missing path=\(undoURL.topologyRelativePath)")
            throw RestoreEngineError.undoSnapshotMissing
        }
        do {
            return (try Snapshot.decode(from: try Data(contentsOf: undoURL)), undoURL)
        } catch let error as SnapshotSchemaError {
            // Unsupported versions are valid JSON and are not quarantined (spec §7.3).
            log?.write("[undo] abort reason=undo-snapshot-rejected path=\(undoURL.topologyRelativePath) detail=\(error)")
            throw RestoreEngineError.undoSnapshotCorrupt(String(describing: error))
        } catch {
            // Quarantine parse failures by renaming to .corrupt-<timestamp>; the next Restore recreates the snapshot.
            let moved = quarantineOnCorrupt ? store.quarantine(undoURL) : nil
            log?.write("[undo] abort reason=undo-snapshot-corrupt path=\(undoURL.topologyRelativePath) "
                + "detail=\(error) quarantine=\(moved?.lastPathComponent ?? "failed")")
            throw RestoreEngineError.undoSnapshotCorrupt(String(describing: error))
        }
    }

    /// Topology identity combines display UUIDs, adjacency, and rotation (display-presets §3.1).
    private func topologyKey(of displays: [Displays.Info]) -> String {
        Displays.topologyIdentity(of: displays, rotation: rotationProvider).key
    }

    // MARK: - Shared Restore/Undo pipeline (spec §6.8 ordering)

    /// Restore captures a new Undo Snapshot; Undo reuses the retained snapshot without overwriting it.
    private enum RunMode {
        case restore
        case undo
    }

    /// Shared report counts. fullscreenPendingCount is nonzero only in Undo mode.
    private struct PipelineCounts {
        let okCount: Int
        let skipCount: Int
        let failCount: Int
        let matchedCount: Int
        let untouchedLiveCount: Int
        let fullscreenPendingCount: Int
        /// Nonzero only during Restore; Undo counts the same condition as fullscreenPendingCount.
        let fullscreenOnOtherDisplayCount: Int
        let undoSnapshotURL: URL
        let cancelled: Bool
    }

    /// The caller must hold session.exclusive, including topology and Undo Snapshot reads.
    private func runPipelineExclusive(snapshot: Snapshot, mode: RunMode,
                                      displays: [Displays.Info], preserveUndo: Bool,
                                      cancellation: RestoreCancellation? = nil) throws -> PipelineCounts {
        let undoURL = store.undoURL(topologyKey: topologyKey(of: displays))
        // Emit one timing line per round to identify slow pipeline segments.
        let tStart = Date()

        switch mode {
        case .restore where preserveUndo && FileManager.default.fileExists(atPath: undoURL.path):
            log?.write("[snapshot] action=write path=\(undoURL.topologyRelativePath) result=skip detail=preserve-undo")
        case .restore:
            // Save current state to <topology-key>/undo.json before moving anything; abort if saving fails (spec §7.4).
            do {
                let undo = composer.compose(sample: enumerator.sample(), displays: displays, capturedAt: Date())
                try SnapshotStore.atomicWrite(try undo.encoded(), to: undoURL)
                log?.write("[snapshot] action=write path=\(undoURL.topologyRelativePath) result=ok "
                    + "detail=windows=\(undo.windows.count)")
            } catch {
                log?.write("[snapshot] action=write path=\(undoURL.topologyRelativePath) result=fail detail=\(error)")
                throw RestoreEngineError.undoSnapshotWriteFailed(String(describing: error))
            }
        case .undo:
            // Undo retains and reuses its snapshot until the next Restore, making repeated Undo idempotent.
            log?.write("[undo] action=load path=\(undoURL.topologyRelativePath) result=ok "
                + "detail=windows=\(snapshot.windows.count)")
        }

        // Runtime bridge no-op degradation lasts one round; reset it so prior failures do not disable this round's L2.
        spaces.beginRestoreRound()

        // A failed Space read previously became an empty list and silently skipped all L2 work. Log and retry once; concurrent poller/SLS access caused the observed failure.
        var entries = (try? spaces.managedSpaces()) ?? []
        if entries.isEmpty {
            log?.write("[restore] action=space-list result=retry detail=first-read-empty-or-failed")
            Thread.sleep(forTimeInterval: 0.3)
            entries = (try? spaces.managedSpaces()) ?? []
            if entries.isEmpty {
                log?.write("[restore] action=space-list result=failed detail=L2-will-skip-L1-proceeds")
            }
        }

        // Shared Conservative Match (spec §7.1), followed by per-entry action planning.
        let live = collectLiveWindows(samples: enumerator.sample(), displays: displays, entries: entries)
        let outcome = ConservativeMatcher.match(
            snapshotWindows: snapshot.windows,
            liveWindows: live.map { LiveWindow(cgWindowID: $0.cgWindowID, bundleID: $0.bundleID,
                                               title: $0.title, x: $0.x, y: $0.y, w: $0.w, h: $0.h,
                                               minimized: $0.minimized, sessionIdentity: $0.sessionIdentity) })

        // A live fullscreen Space cannot be exited in the background; bridging or geometry writes are ineffective and may poison L2. Remove ordinary snapshot entries whose live windows are fullscreen: Restore counts skips; Undo counts first-stage pending entries.
        let entryBySpaceID = Dictionary(entries.map { ($0.spaceID, $0) }, uniquingKeysWith: { a, _ in a })
        let liveFullscreenWIDs = Set(live.filter { entryBySpaceID[$0.spaceID]?.kind == SpaceKind.fullscreen }
            .map(\.cgWindowID))

        let plan = planEntries(snapshot: snapshot, live: live, outcome: outcome,
                               entries: entries, displays: displays,
                               mode: mode, liveFullscreenWIDs: liveFullscreenWIDs)

        // Required order (spec §6.8): L2 bridging → L1 geometry → L3 fullscreen → L4 minimized windows.
        let bridgeOK = spaces.isBridgeAvailable() && !entries.isEmpty
        // Restore visible windows first. Background windows defer geometry and are lower priority if the deadline is reached.
        let actItems = plan.filter(\.canAct)
            .sorted { !$0.liveIsOnscreen && $1.liveIsOnscreen }
        var failed = Set<Int>()
        // Bound completion notification latency even when a system-level stall slows a layer.
        let deadline = Date().addingTimeInterval(pipelineDeadlineSeconds)
        runPendingGeometry = []
        // A deadline or cancellation stops remaining actions and counts the untouched remainder as skipped.
        var deadlineHit = false
        var cancelled = false
        func deadlineExceeded(_ processed: Int, _ total: Int) -> Bool {
            if deadlineHit { return true }
            if cancellation?.isCancelled == true {
                deadlineHit = true
                cancelled = true
                log?.write("[restore] action=cancelled detail=remaining=\(total - processed) items-marked-skip")
                return true
            }
            if Date() < deadline { return false }
            deadlineHit = true
            log?.write("[restore] action=deadline detail=waited=\(Int(pipelineDeadlineSeconds))s remaining=\(total - processed) items-marked-skip")
            return true
        }
        /// Inter-layer cancellation checkpoint. Deadline handling remains in L2; this only checks cancellation.
        func stopBeforeLayer(_ processed: Int, _ total: Int) -> Bool {
            deadlineHit || (cancellation?.isCancelled == true && deadlineExceeded(processed, total))
        }
        var actProcessed = 0
        lastBridgeMoveAt = nil
        let tL2 = Date()
        for (offset, item) in actItems.enumerated() {
            if deadlineExceeded(offset, actItems.count) { break }
            // Recheck bridge availability per entry after runtime no-op degradation. Avoid further stalled SLS calls; L1 geometry remains available.
            bridgeMove(item, bridgeOK: bridgeOK && spaces.isBridgeAvailable(), failed: &failed)
            actProcessed += 1
        }
        if let moved = lastBridgeMoveAt {
            let remaining = postBridgeSettleSeconds - Date().timeIntervalSince(moved)
            if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
        }
        let tPrepare = Date()
        // Build one windowID-to-AX index. Repeated full-tree scans took 105 seconds for 44 windows; indexing reduced this to seconds.
        geometry.prepare(windowIDs: actItems.compactMap { item in
            guard case .act(let lw, _, _, _, _) = item.action else { return nil }
            return lw.cgWindowID
        })
        // One SLS read gets active Spaces. Windows outside all active Spaces are AX-invisible.
        let activeSpaceIDs = (try? spaces.activeSpaceIDs()) ?? []
        // Eight concurrent L1 lanes with bounded 1.5-second writes avoid serial multi-second AX delays. Timed-out entries defer geometry; completion takes roughly ceil(N/8) × 1.5 seconds.
        var deferredCount = 0
        let tL1 = Date()
        if !stopBeforeLayer(actProcessed, actItems.count) {
            var outcomes = [PlaceOutcome?](repeating: nil, count: actItems.count)
            DispatchQueue.concurrentPerform(iterations: actItems.count) { i in
                // Per-window cancellation checkpoint: skip windows whose writes have not started.
                let outcome = cancellation?.isCancelled == true
                    ? .skipped : place(actItems[i], activeSpaceIDs: activeSpaceIDs)
                l1Lock.lock(); outcomes[i] = outcome; l1Lock.unlock()
            }
            for (i, outcome) in outcomes.enumerated() {
                switch outcome ?? .fail {
                case .ok: break
                case .deferred:
                    deferredCount += 1  // Pending work was already recorded inside place under lock.
                case .skipped:
                    deferredCount += 1  // Unattempted work counts as skipped, not failed.
                case .fail:
                    failed.insert(actItems[i].snapshotIndex)
                }
                actProcessed += 1
            }
        } else {
            log?.write("[restore] action=l1-skipped detail=deadline-already-hit count=\(actItems.count)")
        }

        let tL3 = Date()
        // L3 restores snapshot fullscreen Spaces represented by bundle IDs, not window entries (spec §7.3).
        var ok3 = 0, skip3 = 0, fail3 = 0, pending3 = 0, otherDisplay3 = 0
        if !stopBeforeLayer(actProcessed, actItems.count) {
            restoreFullscreenSpaces(snapshot: snapshot, live: live, entries: entries, displays: displays,
            layerOK: spaces.isLayerAvailable(.fullscreen), bridgeOK: spaces.isBridgeAvailable(),
                                    mode: mode, ok: &ok3, skipped: &skip3, failed: &fail3, pending: &pending3,
                                    onOtherDisplay: &otherDisplay3)
        }

        // L4 runs last: return minimized windows to their snapshot Spaces while preserving minimized state.
        let l4Items = plan.filter(\.isMinimizedRestore)
        let minimizedLayerOK = spaces.isLayerAvailable(.minimized)
        var ok4 = 0, skip4 = 0, fail4 = 0
        if !stopBeforeLayer(actProcessed, actItems.count) {
            restoreMinimizedWindows(l4Items, layerOK: minimizedLayerOK,
                                    ok: &ok4, skipped: &skip4, failed: &fail4)
        }

        // Count unattempted deadline entries as skipped once, without double-counting across layers.
        let deadlineSkipped = deadlineHit ? (actItems.count - actProcessed + l4Items.count
                                            + plan.filter(\.isPendingFullscreen).count) : 0
        let skipped = plan.count - actItems.count - l4Items.count + deadlineSkipped + deferredCount
        let pending = plan.filter(\.isPendingFullscreen).count + pending3
        let tEnd = Date()
        func ms(_ a: Date, _ b: Date) -> Int { Int((b.timeIntervalSince(a) * 1000).rounded()) }
        log?.write("[\(mode == .restore ? "restore" : "undo")] perf prep=\(ms(tStart, tL2)) l2=\(ms(tL2, tPrepare)) "
            + "ax-index=\(ms(tPrepare, tL1)) l1=\(ms(tL1, tL3)) l3l4=\(ms(tL3, tEnd)) total=\(ms(tStart, tEnd))")
        switch mode {
        case .restore:
            log?.write("[restore] done ok=\(actItems.count - failed.count + ok3 + ok4) "
                + "skip=\(skipped + skip3 + skip4) fail=\(failed.count + fail3 + fail4) "
                + "matched=\(outcome.matches.count) untouched=\(outcome.unmatchedLiveIndexes.count)")
        case .undo:
            log?.write("[undo] done ok=\(actItems.count - failed.count + ok3 + ok4) "
                + "skip=\(skipped + skip3 + skip4) fail=\(failed.count + fail3 + fail4) "
                + "pending=\(pending) matched=\(outcome.matches.count) untouched=\(outcome.unmatchedLiveIndexes.count)")
        }
        deferredGeometry.replacePending(runPendingGeometry)
        if !runPendingGeometry.isEmpty {
            log?.write("[restore] action=deferred-pending result=ok detail=\(runPendingGeometry.count) entries")
        }
        return PipelineCounts(
            okCount: actItems.count - failed.count + ok3 + ok4,
            skipCount: skipped + skip3 + skip4,
            failCount: failed.count + fail3 + fail4,
            matchedCount: outcome.matches.count,
            untouchedLiveCount: outcome.unmatchedLiveIndexes.count,
            fullscreenPendingCount: pending,
            fullscreenOnOtherDisplayCount: otherDisplay3,
            undoSnapshotURL: undoURL,
            cancelled: cancelled)
    }

    // MARK: - Action plans (matching to actions/skips, with one skip record per entry)

    struct PlanItem {
        enum Action {
            /// Unmatched entry: app-not-running or unmatched (spec §6.4a/c).
            case unmatched(reason: String)
            /// Matched entry left untouched because the target display is absent.
            case skip(reason: String)
            /// Run L2 and L1. A nil targetSpace degrades only L2 when the display has no usable Space; L1 still runs.
            case act(live: LiveRestoreWindow, targetSpace: SpaceEntry?, mergedFrom: Int?,
                     targetDisplay: Displays.Info, capturedOrientation: Int)
            /// L4 returns a minimized window to its saved Space and keeps it minimized without touching geometry.
            case restoreMinimized(live: LiveRestoreWindow, targetSpace: SpaceEntry?, mergedFrom: Int?)
            /// Two-stage Undo skips background fullscreen windows until the user exits fullscreen with Esc.
            case pendingFullscreen(live: LiveRestoreWindow)
        }
        let snapshotIndex: Int
        /// Visible Space membership prioritizes windows users can see and AX can position.
        var liveIsOnscreen: Bool {
            switch action {
            case .act(let live, _, _, _, _), .restoreMinimized(let live, _, _),
                 .pendingFullscreen(let live):
                return live.isOnscreen
            case .unmatched, .skip:
                return true
            }
        }
        let snapshotWindow: SnapshotWindow
        let action: Action

        var canAct: Bool {
            if case .act = action { return true }
            return false
        }

        var isMinimizedRestore: Bool {
            if case .restoreMinimized = action { return true }
            return false
        }

        var isPendingFullscreen: Bool {
            if case .pendingFullscreen = action { return true }
            return false
        }
    }

    private func planEntries(snapshot: Snapshot, live: [LiveRestoreWindow],
                             outcome: MatchOutcome, entries: [SpaceEntry],
                             displays: [Displays.Info], mode: RunMode,
                             liveFullscreenWIDs: Set<UInt32>) -> [PlanItem] {
        let matchBySnapshot = Dictionary(uniqueKeysWithValues: outcome.matches.map { ($0.snapshotIndex, $0) })
        let liveBundleIDs = Set(live.map(\.bundleID))
        let capturedOrientation = Dictionary(uniqueKeysWithValues:
            snapshot.topology.map { ($0.uuid, $0.orientation) })
        var plan: [PlanItem] = []
        // Log whole-entry skips at the first action layer, L2. Targets reflect the snapshot; unmatched windows use wid=0/before=-, while matched windows record their live Space.
        func skipItem(_ s: Int, _ snap: SnapshotWindow, _ reason: String,
                      wid: UInt32?, liveSpaceID: Int64?) -> PlanItem {
            log?.write(StructuredLog.restoreLine(
                layer: SpaceLayerNumber.bridge, wid: wid ?? 0, app: snap.bundleID,
                action: .moveToSpace, target: "\(snap.displayUUID)/\(snap.spaceIndex)",
                before: liveSpaceID.map { "space=\($0)" } ?? "-", after: "-", result: .skip,
                reason: reason))
            return PlanItem(snapshotIndex: s, snapshotWindow: snap,
                            action: .skip(reason: reason))
        }
        for (s, snap) in snapshot.windows.enumerated() {
            guard let match = matchBySnapshot[s] else {
                // Never launch absent apps or guess unmatched same-app windows (spec §6.4a/c).
                let reason = liveBundleIDs.contains(snap.bundleID) ? "unmatched" : "app-not-running"
                plan.append(skipItem(s, snap, reason, wid: nil, liveSpaceID: nil))
                continue
            }
            let lw = live[match.liveIndex]
            if mode == .restore && liveFullscreenWIDs.contains(lw.cgWindowID) {
                // An ordinary snapshot entry that is currently fullscreen receives no bridge or geometry writes during Restore.
                plan.append(skipItem(s, snap, "live-fullscreen", wid: lw.cgWindowID, liveSpaceID: lw.spaceID))
                continue
            }
            if mode == .undo && liveFullscreenWIDs.contains(lw.cgWindowID) {
                // First-stage Undo skips fullscreen windows and increments fullscreenPendingCount; the user must press Esc before the second stage.
                log?.write(StructuredLog.restoreLine(
                    layer: SpaceLayerNumber.bridge, wid: lw.cgWindowID, app: snap.bundleID,
                    action: .moveToSpace, target: "\(snap.displayUUID)/\(snap.spaceIndex)",
                    before: "space=\(lw.spaceID)", after: "-", result: .skip,
                    reason: "fullscreen-exit-pending"))
                plan.append(PlanItem(snapshotIndex: s, snapshotWindow: snap,
                                     action: .pendingFullscreen(live: lw)))
                continue
            }
            if lw.minimized {
                // Live minimized state wins: preserve it through L4. A saved minimized window that is currently expanded follows ordinary Restore without forcibly minimizing again.
                let resolved = UserDesktopMapping.targetSpace(
                    displayUUID: snap.displayUUID, snapshotIndex: snap.spaceIndex,
                    snapshotSpaces: snapshot.spaces, entries: entries)
                plan.append(PlanItem(snapshotIndex: s, snapshotWindow: snap, action: .restoreMinimized(
                    live: lw, targetSpace: resolved?.entry, mergedFrom: resolved?.mergedFrom)))
                continue
            }
            guard let targetDisplay = displays.first(where: { $0.uuid == snap.displayUUID }) else {
                plan.append(skipItem(s, snap, "target-display-absent", wid: lw.cgWindowID,
                                     liveSpaceID: lw.spaceID))
                continue
            }
            let resolved = UserDesktopMapping.targetSpace(
                displayUUID: snap.displayUUID, snapshotIndex: snap.spaceIndex,
                snapshotSpaces: snapshot.spaces, entries: entries)
            plan.append(PlanItem(snapshotIndex: s, snapshotWindow: snap, action: .act(
                live: lw, targetSpace: resolved?.entry, mergedFrom: resolved?.mergedFrom,
                targetDisplay: targetDisplay, capturedOrientation: capturedOrientation[snap.displayUUID] ?? 0)))
        }
        return plan
    }

    // MARK: - L2 Space and display bridging (spec §6.8)

    private func bridgeMove(_ item: PlanItem, bridgeOK: Bool, failed: inout Set<Int>) {
        guard case .act(let lw, let targetSpace, let mergedFrom, _, _) = item.action else { return }
        let snap = item.snapshotWindow
        let wid = lw.cgWindowID
        let target = "\(snap.displayUUID)/\(targetSpace?.index ?? snap.spaceIndex)"

        guard bridgeOK, let targetSpace else {
            // Degraded L2 (probe, runtime no-op, forced degradation, or no usable Space) leaves L1 available.
            log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.bridge, wid: wid, app: snap.bundleID,
                action: .moveToSpace, target: target, before: "space=\(lw.spaceID)", after: "-", result: .skip))
            // bridgeOK=false means unavailable bridging; targetSpace=nil means no Space exists for the saved display.
            log?.write("[restore] detail wid=\(wid) app=\(snap.bundleID) action=move-to-space "
                + "error=l2-skip-cause bridgeOK=\(bridgeOK) targetSpaceNil=\(targetSpace == nil) "
                + "probe=\(spaces.isLayerAvailable(.bridge)) entriesEmpty=\(!bridgeOK && spaces.isBridgeAvailable())")
            return
        }
        if let from = mergedFrom {
            logSpaceMerge(wid: wid, app: snap.bundleID, display: snap.displayUUID,
                          from: from, to: targetSpace.index)
        }
        do {
            let moved = try spaces.moveWindowsToSpace(windowIDs: [wid], spaceID: targetSpace.spaceID)
            // False means Space membership did not change. The adapter already logged degradation; count this no-op as failure.
            if !moved { failed.insert(item.snapshotIndex) }
            if moved && lw.spaceID != targetSpace.spaceID { lastBridgeMoveAt = Date() }
            log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.bridge, wid: wid, app: snap.bundleID,
                action: .moveToSpace, target: target,
                before: "space=\(lw.spaceID)", after: "space=\(targetSpace.spaceID)",
                result: moved ? .ok : .fail))
        } catch {
            failed.insert(item.snapshotIndex)
            log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.bridge, wid: wid, app: snap.bundleID,
                action: .moveToSpace, target: target, before: "space=\(lw.spaceID)", after: "-", result: .fail))
            logDetail(wid: wid, app: snap.bundleID, action: .moveToSpace, error: error)
        }
    }

    // MARK: - L1 proportional AX geometry (spec §7.2)

    /// Per-window placement result, merged serially after concurrent execution.
    private enum PlaceOutcome {
        case ok
        /// Skip known non-AX windows without retrying; they would only stall the pending consumer.
        case skipped
        /// Defer background or timed-out geometry and count a skip. The consumer applies it once writable.
        case deferred
        case fail
    }

    /// Bound a single AX write. A timed-out worker can finish or fail later without affecting correctness.
    private func boundedApply(_ apply: @escaping () throws -> Void, timeout: TimeInterval) -> Result<Void, Error> {
        let box = PlaceBox()
        let t = Thread { box.value = Result { try apply() } }
        t.stackSize = 1 << 20
        t.start()
        let deadline = Date().addingTimeInterval(timeout)
        while box.value == nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        return box.value ?? .failure(RestoreEngineError.axApplyTimeout)
    }

    private func place(_ item: PlanItem, activeSpaceIDs: Set<Int64>) -> PlaceOutcome {
        guard case .act(let lw, _, _, let targetDisplay, let capturedOrientation) = item.action else { return .ok }
        let snap = item.snapshotWindow
        let wid = lw.cgWindowID

        let current = rotationProvider(targetDisplay.id)
        let swap = (capturedOrientation % 180) != (current % 180)
        let rx = swap ? snap.y : snap.x
        let ry = swap ? snap.x : snap.y
        let rw = swap ? snap.h : snap.w
        let rh = swap ? snap.w : snap.h

        func recordPending(_ why: String) -> PlaceOutcome {
            let entry = PendingGeometryEntry(
                windowID: wid, displayUUID: snap.displayUUID, x: rx, y: ry, w: rw, h: rh)
            l1Lock.lock(); runPendingGeometry.append(entry); l1Lock.unlock()
            log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.geometry, wid: wid, app: snap.bundleID,
                action: .position, target: snap.displayUUID, before: "-", after: "-", result: .skip))
            log?.write("[restore] detail wid=\(wid) app=\(snap.bundleID) action=position "
                + "error=\(why) detail=deferred-pending")
            return .deferred
        }

        // Windows outside all active Spaces are absent from AX and would time out. Defer them immediately as skips. CG isOnscreen is a fallback; an empty active Space set disables this test.
        if !lw.isOnscreen
            || (!activeSpaceIDs.isEmpty && !activeSpaceIDs.contains(lw.spaceID)) {
            return recordPending("offscreen-deferred")
        }

        let bounds = targetDisplay.bounds
        let position = CGPoint(x: bounds.minX + CGFloat(rx) * bounds.width,
                               y: bounds.minY + CGFloat(ry) * bounds.height)
        let size = CGSize(width: CGFloat(rw) * bounds.width, height: CGFloat(rh) * bounds.height)
        let before = Self.ratioString(x: lw.x, y: lw.y, w: lw.w, h: lw.h)
        let after = Self.ratioString(x: rx, y: ry, w: rw, h: rh)
        let targetLine = "\(snap.displayUUID) rot=\(current)"
        // Check for old pending writes before applying geometry; they may complete and unregister afterward. Exclusivity prevents new deferred writes from starting meanwhile.
        let deferredInFlight = deferredGeometry.isApplying(windowID: wid)

        switch boundedApply({ try self.geometry.apply(windowID: wid, position: position, size: size) },
                            timeout: Self.axApplyTimeoutSeconds) {
        case .success:
            log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.geometry, wid: wid, app: snap.bundleID,
                action: .position, target: targetLine, before: before, after: after, result: .ok))
            if deferredInFlight {
                // An older in-flight deferred write may land afterward; enqueue this round's target again to restore the final intended geometry.
                let entry = PendingGeometryEntry(
                    windowID: wid, displayUUID: snap.displayUUID, x: rx, y: ry, w: rw, h: rh)
                l1Lock.lock(); runPendingGeometry.append(entry); l1Lock.unlock()
                log?.write("[restore] detail wid=\(wid) app=\(snap.bundleID) action=position "
                    + "error=deferred-in-flight detail=reassert-pending")
            }
            return .ok
        case .failure(RestoreEngineError.axApplyTimeout):
            // Unconfirmed writes become deferred skips. If the timed-out write eventually succeeds, repeating the same target is harmless.
            return recordPending("ax-apply-timeout")
        case .failure(RestoreEngineError.notAXWindow):
            // Known non-AX auxiliary windows always failed and delayed entire consumer batches by seconds; discard them without adding pending work.
            log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.geometry, wid: wid, app: snap.bundleID,
                action: .position, target: snap.displayUUID, before: "-", after: "-", result: .skip,
                reason: "not-ax-window"))
            return .skipped
        case .failure(AXFacadeError.elementInvalid):
            // The writer already retries stale AX elements once. If still invalid, count failure and retain deferred geometry for visibility recovery.
            return recordPending("elementInvalid-after-retry")
        case .failure(let error):
            log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.geometry, wid: wid, app: snap.bundleID,
                action: .position, target: targetLine, before: before, after: after, result: .fail))
            log?.write("[restore] detail wid=\(wid) app=\(snap.bundleID) action=position error=\(error)")
            return .fail
        }
    }

    // MARK: - L3 fullscreen last (spec §§6.8, 5.1, 5.2)

    /// For each fullscreen Space: find a live window, bridge and position it, set AXFullScreen, wait, and reread Spaces. Entering fullscreen on a background target display works; only background exit requires Two-stage Undo.
    private func restoreFullscreenSpaces(snapshot: Snapshot, live: [LiveRestoreWindow],
                                         entries: [SpaceEntry], displays: [Displays.Info],
                                         layerOK: Bool, bridgeOK: Bool, mode: RunMode,
                                         ok: inout Int, skipped: inout Int, failed: inout Int,
                                         pending: inout Int, onOtherDisplay: inout Int) {
        var consumed = Set<UInt32>()  // Consume each live window once across same-app fullscreen Spaces.
        for space in snapshot.spaces where space.kind == .fullscreen {
            let target = "\(space.displayUUID)/\(space.index)"
            guard let appID = space.fullscreenAppBundleID, !appID.isEmpty else {
                // Missing fullscreenAppBundleID: log a per-Space skip with wid=0/app=-.
                log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.fullscreen, wid: 0, app: "-",
                    action: .fullscreen, target: target, before: "-", after: "-", result: .skip,
                    reason: "fullscreen-app-missing"))
                skipped += 1
                continue
            }
            guard let targetDisplay = displays.first(where: { $0.uuid == space.displayUUID }) else {
                log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.fullscreen, wid: 0, app: appID,
                    action: .fullscreen, target: target, before: "-", after: "-", result: .skip,
                    reason: "target-display-absent"))
                skipped += 1
                continue
            }
            guard layerOK else {
                // Unavailable L3 leaves fullscreen apps untouched while other layers continue.
                log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.fullscreen, wid: 0, app: appID,
                    action: .fullscreen, target: target, before: "-", after: "-", result: .skip,
                    reason: "fullscreen-layer-unavailable"))
                skipped += 1
                continue
            }
            // Choose the largest same-app window by area in display points; tiny companion toolbars cannot enter fullscreen. Keep sampling order for ties.
            func area(_ w: LiveRestoreWindow) -> Double {
                let size = displays.first { $0.uuid == w.displayUUID }?.bounds.size ?? CGSize(width: 1, height: 1)
                return w.w * w.h * Double(size.width * size.height)
            }
            let candidates = live.filter { $0.bundleID == appID && !consumed.contains($0.cgWindowID) }
            guard let lw = candidates.reduce(nil as LiveRestoreWindow?, { best, w in
                guard let best else { return w }
                return area(w) > area(best) ? w : best
            }) else {
                // Do not launch an app that has exited (spec §6.4a).
                log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.fullscreen, wid: 0, app: appID,
                    action: .fullscreen, target: target, before: "-", after: "-", result: .skip,
                    reason: "app-not-running"))
                skipped += 1
                continue
            }
            consumed.insert(lw.cgWindowID)
            let wid = lw.cgWindowID
            // Use the live Space kind as fullscreen truth in both Restore and Undo.
            let current = entries.first { $0.spaceID == lw.spaceID }
            let stuck = current?.kind == SpaceKind.fullscreen
            var before = "fullscreen=\(stuck) disp=\(lw.displayUUID) space=\(lw.spaceID)"

            // Never bridge or write AX for an already-fullscreen window: background exit is unavailable and no-op bridging can degrade L4. On the target display, count success. Else Restore skips with guidance; Undo counts pending until the user exits fullscreen, then the next pass moves it and reenters fullscreen.
            if stuck {
                if current?.displayUUID == space.displayUUID {
                    log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.fullscreen, wid: wid,
                        app: appID, action: .fullscreen, target: target, before: before,
                        after: "fullscreen=true", result: .ok))
                    log?.write("[restore] detail wid=\(wid) app=\(appID) action=fullscreen detail=already-at-target")
                    ok += 1
                    continue
                }
                switch mode {
                case .undo:
                    log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.fullscreen, wid: wid,
                        app: appID, action: .fullscreen, target: target, before: before,
                        after: "-", result: .skip, reason: "fullscreen-exit-pending"))
                    pending += 1
                case .restore:
                    log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.fullscreen, wid: wid,
                        app: appID, action: .fullscreen, target: target, before: before,
                        after: "-", result: .skip, reason: "fullscreen-on-other-display"))
                    onOtherDisplay += 1
                }
                skipped += 1
                continue
            }

            // Move to the target display before entering fullscreen, using one existing Space. Skip bridging when already there.
            if lw.displayUUID != space.displayUUID {
                guard fullscreenPreMove(wid: wid, appID: appID, displayUUID: space.displayUUID,
                                        target: target, before: &before, entries: entries, bridgeOK: bridgeOK,
                                        skipped: &skipped, failed: &failed) else { continue }
            }

            do {
                // Bridging guarantees Space membership, not frame placement. Position the window before entering fullscreen, or apps such as Notion may return to the original display despite AX success.
                try placeBeforeFullscreen(lw, targetDisplay: targetDisplay)
                try fullscreen.setFullScreen(windowID: wid, true)
                if fullscreenSettleSeconds > 0 { Thread.sleep(forTimeInterval: fullscreenSettleSeconds) }
                let byWindow = try spaces.spaceIDsByWindowID()
                let actual = try spaces.managedSpaces().first { $0.spaceID == byWindow[wid] }
                let after = "fullscreen=\(actual?.kind == SpaceKind.fullscreen) "
                    + "disp=\(actual?.displayUUID ?? "?") space=\(byWindow[wid].map(String.init) ?? "?")"
                guard actual?.kind == SpaceKind.fullscreen, actual?.displayUUID == space.displayUUID else {
                    log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.fullscreen, wid: wid, app: appID,
                        action: .fullscreen, target: target, before: before, after: after, result: .fail,
                        reason: "fullscreen-readback-mismatch"))
                    failed += 1
                    continue
                }
                log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.fullscreen, wid: wid, app: appID,
                    action: .fullscreen, target: target, before: before, after: after, result: .ok))
                ok += 1
            } catch {
                failed += 1
                log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.fullscreen, wid: wid, app: appID,
                    action: .fullscreen, target: target, before: before, after: "-", result: .fail))
                logDetail(wid: wid, app: appID, action: .fullscreen, error: error)
            }
        }
    }

    /// Place the temporary normal window wholly inside the target display, centered using its live size and capped at 80% of display size. Never persist this temporary geometry or defer it.
    private func placeBeforeFullscreen(_ window: LiveRestoreWindow, targetDisplay: Displays.Info) throws {
        let frame = window.bounds
        let bounds = targetDisplay.bounds
        guard !bounds.contains(frame) else { return }
        let size = CGSize(width: min(frame.width, bounds.width * 0.8),
                          height: min(frame.height, bounds.height * 0.8))
        let position = CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2)
        // Finish geometry synchronously before entering fullscreen; a late background write is unsafe.
        try geometry.apply(windowID: window.cgWindowID, position: position, size: size)
        // AX success does not mean the app has finished moving; Notion ignores an immediate fullscreen request.
        if postBridgeSettleSeconds > 0 { Thread.sleep(forTimeInterval: postBridgeSettleSeconds) }
    }

    /// Bridge to the L3 target display. False means this entry's skip/failure was already recorded.
    private func fullscreenPreMove(wid: UInt32, appID: String, displayUUID: String, target: String,
                                   before: inout String, entries: [SpaceEntry], bridgeOK: Bool,
                                   skipped: inout Int, failed: inout Int) -> Bool {
        // Only user desktops accept ordinary windows; never choose another app's fullscreen Space.
        guard bridgeOK,
              let landing = entries.filter({ $0.displayUUID == displayUUID && $0.kind == SpaceKind.user })
                  .min(by: { $0.index < $1.index }) else {
            // Without bridging or a user desktop on the target display, leave the app untouched. L2 degradation is logged separately.
            log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.fullscreen, wid: wid, app: appID,
                action: .fullscreen, target: target, before: before, after: "-", result: .skip,
                reason: "fullscreen-premove-unavailable"))
            skipped += 1
            return false
        }
        do {
            let moved = try spaces.moveWindowsToSpace(windowIDs: [wid], spaceID: landing.spaceID)
            guard moved else {
                // A bridge no-op prevents placement and counts as failure; the adapter already recorded degradation.
                log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.fullscreen, wid: wid, app: appID,
                    action: .fullscreen, target: target, before: before, after: "-", result: .fail))
                failed += 1
                return false
            }
            before += " prespace=\(landing.index)"
            return true
        } catch {
            // Unavailable bridging skips this fullscreen entry instead of counting its degradation as a window failure.
            log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.fullscreen, wid: wid, app: appID,
                action: .fullscreen, target: target, before: before, after: "-", result: .skip))
            skipped += 1
            return false
        }
    }

    // MARK: - L4 minimized windows (spec §6.5)

    /// Per-window L4 context with a resolved, bridgeable target Space.
    private struct MinimizedMove {
        let lw: LiveRestoreWindow
        let snap: SnapshotWindow
        let targetSpace: SpaceEntry
        let target: String
        let before: String
    }

    /// Try direct bridging while minimized, grouped by target Space. Failed entries fall back to unminimize → bridge → minimize. Direct failures do not poison L2. Unavailable L4 leaves windows minimized in place and counts skips.
    private func restoreMinimizedWindows(_ items: [PlanItem], layerOK: Bool,
                                         ok: inout Int, skipped: inout Int, failed: inout Int) {
        var groups: [(spaceID: Int64, moves: [MinimizedMove])] = []
        for item in items {
            guard case .restoreMinimized(let lw, let targetSpace, let mergedFrom) = item.action else { continue }
            let snap = item.snapshotWindow
            let wid = lw.cgWindowID
            let target = "\(snap.displayUUID)/\(targetSpace?.index ?? snap.spaceIndex)"
            let before = "minimized=true space=\(lw.spaceID)"

            guard layerOK else {
                log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.minimized, wid: wid, app: snap.bundleID,
                    action: .minimize, target: target, before: before, after: "-", result: .skip))
                skipped += 1
                continue
            }
            guard let targetSpace else {
                log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.minimized, wid: wid, app: snap.bundleID,
                    action: .minimize, target: target, before: before, after: "-", result: .skip,
                    reason: "target-display-absent"))
                skipped += 1
                continue
            }
            if let from = mergedFrom {
                logSpaceMerge(wid: wid, app: snap.bundleID, display: snap.displayUUID,
                              from: from, to: targetSpace.index)
            }
            if lw.spaceID == targetSpace.spaceID {
                // Already on the target Space: count success without bridging or changing minimized state.
                log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.minimized, wid: wid, app: snap.bundleID,
                    action: .minimize, target: target, before: before,
                    after: "minimized=true space=\(targetSpace.spaceID)", result: .ok))
                log?.write("[restore] detail wid=\(wid) app=\(snap.bundleID) action=minimize detail=already-at-target")
                ok += 1
                continue
            }
            let move = MinimizedMove(lw: lw, snap: snap, targetSpace: targetSpace, target: target, before: before)
            if let g = groups.firstIndex(where: { $0.spaceID == targetSpace.spaceID }) {
                groups[g].moves.append(move)
            } else {
                groups.append((targetSpace.spaceID, [move]))
            }
        }

        for group in groups {
            // Try direct minimized bridging first; a thrown error falls back per window. Unavailable bridging skips the group while preserving minimized state.
            var moved: Set<UInt32> = []
            if spaces.isBridgeAvailable() {
                do {
                    moved = try spaces.tryMoveMinimized(windowIDs: group.moves.map(\.lw.cgWindowID),
                                                        spaceID: group.spaceID)
                } catch let e as SpaceAdapterError where e == .layerUnavailable(.bridge) {
                    // If bridging degrades during the direct move, per-window checks below convert remaining work to skips.
                } catch {}
            }
            for move in group.moves {
                if moved.contains(move.lw.cgWindowID) {
                    log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.minimized, wid: move.lw.cgWindowID,
                        app: move.snap.bundleID, action: .minimize, target: move.target, before: move.before,
                        after: "minimized=true space=\(move.targetSpace.spaceID)", result: .ok))
                    ok += 1
                } else if !spaces.isBridgeAvailable() {
                    // Fallback only helps when bridging is available. Otherwise unminimize/minimize would merely cause visible flicker before layerUnavailable.
                    log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.minimized, wid: move.lw.cgWindowID,
                        app: move.snap.bundleID, action: .minimize, target: move.target, before: move.before,
                        after: "minimized=true space=\(move.lw.spaceID)", result: .skip,
                        reason: "bridge-unavailable"))
                    skipped += 1
                } else {
                    restoreMinimizedViaUnminimize(move, ok: &ok, skipped: &skipped, failed: &failed)
                }
            }
        }
    }

    /// Fallback for one window: unminimize → bridge → minimize (spec §6.5).
    private func restoreMinimizedViaUnminimize(_ move: MinimizedMove,
                                               ok: inout Int, skipped: inout Int, failed: inout Int) {
        let (lw, snap, targetSpace, target, before) = (move.lw, move.snap, move.targetSpace, move.target, move.before)
        let wid = lw.cgWindowID

        // Always restore minimized state, regardless of whether the bridge move succeeds.
        do {
            try minimize.setMinimized(windowID: wid, false)
            var moved: Bool?
            var layerUnavailable = false
            var bridgeError: Error?
            do { moved = try spaces.moveWindowsToSpace(windowIDs: [wid], spaceID: targetSpace.spaceID) }
            catch let e as SpaceAdapterError where e == .layerUnavailable(.bridge) {
                // A degraded bridge leaves the re-minimized window in place and is not a window failure.
                layerUnavailable = true
            }
            catch { bridgeError = error }
            var reMinimized = true
            do { try minimize.setMinimized(windowID: wid, true) } catch { reMinimized = false }

            if let moved {
                if moved && reMinimized {
                    log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.minimized, wid: wid,
                        app: snap.bundleID, action: .minimize, target: target, before: before,
                        after: "minimized=true space=\(targetSpace.spaceID)", result: .ok))
                    ok += 1
                } else {
                    // A no-op bridge or failure to re-minimize is an entry failure.
                    failed += 1
                    log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.minimized, wid: wid,
                        app: snap.bundleID, action: .minimize, target: target, before: before,
                        after: "-", result: .fail))
                }
            } else if layerUnavailable {
                skipped += 1
                log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.minimized, wid: wid,
                    app: snap.bundleID, action: .minimize, target: target, before: before,
                    after: "minimized=true space=\(lw.spaceID)", result: .skip))
            } else {
                failed += 1
                log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.minimized, wid: wid,
                    app: snap.bundleID, action: .minimize, target: target, before: before,
                    after: "-", result: .fail))
                if let bridgeError {
                    logDetail(wid: wid, app: snap.bundleID, action: .minimize, error: bridgeError)
                }
            }
        } catch {
            // Unminimize failure leaves the window minimized in place and counts failure.
            failed += 1
            log?.write(StructuredLog.restoreLine(layer: SpaceLayerNumber.minimized, wid: wid, app: snap.bundleID,
                action: .minimize, target: target, before: before, after: "-", result: .fail))
            logDetail(wid: wid, app: snap.bundleID, action: .minimize, error: error)
        }
    }

    /// Merge excess saved desktops into the display's last live user desktop; never create Spaces (spec §6.7, shared L2/L4 rule).
    private func logSpaceMerge(wid: UInt32, app: String, display: String, from snapshotIndex: Int, to index: Int) {
        log?.write("[restore] space-merge wid=\(wid) app=\(app) display=\(display) "
            + "snapshotIndex=\(snapshotIndex) mergedTo=\(index)")
    }

    // MARK: - Live state collection

    /// Build the Restore set through Core.LiveWindowSet: single Space membership, hidden-window exclusion, minimized-state detection, and shared display/geometry attribution.
    private func collectLiveWindows(samples: [CGWindowSample], displays: [Displays.Info],
                                    entries: [SpaceEntry]) -> [LiveRestoreWindow] {
        // Use the same LiveWindowSet as capture and verification. A failed Space-membership read excludes all windows; Restore requires one known Space and cannot use capture's missing-data fallback.
        let spaceByWindow = (try? spaces.spaceIDsByWindowID()) ?? [:]
        let members = LiveWindowSet.collect(
            samples: samples, displays: displays, spaceIDByWindow: spaceByWindow, spaceEntries: entries,
            orderedOut: { spaces.orderedOutWindowIDs(among: $0) },
            minimized: { ax.minimizedWindowIDs($0) })
        return members.compactMap { member in
            let lw = member.window, sample = lw.sample
            guard let spaceID = spaceByWindow[sample.windowID] else { return nil }
            return LiveRestoreWindow(
                sessionIdentity: sample.sessionIdentity,
                cgWindowID: sample.windowID, bundleID: sample.bundleID, title: sample.title ?? "",
                displayUUID: lw.display.uuid ?? "", spaceID: spaceID,
                x: lw.x, y: lw.y, w: lw.w, h: lw.h,
                bounds: sample.bounds,
                minimized: member.minimized,
                isOnscreen: sample.isOnscreen)
        }
    }

    // MARK: - Helpers

    static func ratioString(x: Double, y: Double, w: Double, h: Double) -> String {
        "(\(String(format: "%.4f", x)),\(String(format: "%.4f", y)),\(String(format: "%.4f", w)),\(String(format: "%.4f", h)))"
    }

    /// Write failure details on a separate line; preserve the structured main-line format (spec §§6.3, 10.4).
    private func logDetail(wid: UInt32, app: String, action: RestoreAction, error: Error) {
        log?.write("[restore] detail wid=\(wid) app=\(app) action=\(action.rawValue) error=\(error)")
    }
}

/// Restore Degradation Ladder: L1 geometry, L2 bridging, L3 fullscreen, L4 minimized windows (spec §6.1).
enum SpaceLayerNumber {
    static let geometry = 1
    static let bridge = 2
    static let fullscreen = 3
    static let minimized = 4
}

private extension URL {
    /// Short diagnostic path <topology-key>/<filename>; the directory distinguishes equal Undo Snapshot filenames.
    var topologyRelativePath: String {
        "\(deletingLastPathComponent().lastPathComponent)/\(lastPathComponent)"
    }
}
