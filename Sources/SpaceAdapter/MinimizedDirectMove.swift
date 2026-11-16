import Core
import Foundation

// MinimizedDirectMove.swift — small SpaceAdapter extension (ticket 15; see its report for the new-file rationale):
// attempt direct bridging for minimized windows (spec §6.5: if measured to work while minimized, omit unminimize/reminimize wrapping).
// Key difference from moveWindowsToSpace: failure does not mark a runtime no-op (does not write runtimeNoOpLayers).
// A failed direct move means only this minimized window cannot move directly; it must not poison L2 bridging (the mark lasts through this round),
// or the §6.5 fallback (unminimize → bridge → reminimize) would be blocked by layerUnavailable.
// Ticket 16: one perform + one settlement poll for a batch sharing a target Space (formerly fixed 1.2s per window; measured 12 windows ≈ 13s waiting alone).
extension SpaceAdapter {
    /// Attempt batch direct bridging of minimized windows (same target Space).
    /// - Returns: windows whose ownership changed (or already matched target Space); missing windows were not moved (do not invalidate the layer; caller falls back per window).
    /// - Throws: `SpaceAdapterError.layerUnavailable(.bridge)` (probe failed / already invalidated / FORCE_DEGRADED);
    ///   `bridgedOpFailed` (perform error / timeout; entire batch falls back).
    @discardableResult
    public func tryMoveMinimized(windowIDs wids: [UInt32], spaceID: Int64) throws -> Set<UInt32> {
        guard isLayerAvailable(.bridge) else { throw SpaceAdapterError.layerUnavailable(.bridge) }
        return try Self.directMoveMinimized(
            wids, spaceID: spaceID, settle: settleSeconds, poll: Self.settlePollSeconds,
            readTimeout: Self.bridgeReadTimeoutSeconds,
            reader: spaceReader ?? { [weak self] in try self!.spaceIDs(windowID: $0) },
            log: log)
    }

    /// Batch direct-move core (injected reader / runner for unit tests):
    /// read initial ownership → include windows already at target → one perform for the rest → poll settlement per window (return once all change; unchanged windows wait the full settle period).
    static func directMoveMinimized(
        _ wids: [UInt32], spaceID: Int64, settle: TimeInterval, poll: TimeInterval,
        readTimeout: TimeInterval, reader: @escaping (UInt32) throws -> [Int64],
        runner: @escaping ([UInt32], UInt64) -> String? = { SpaceAdapter.performBridgedMove($0, spaceID: $1) },
        log: LogWriting? = nil
    ) throws -> Set<UInt32> {
        var done = Set<UInt32>()
        var toMove: [UInt32] = []
        var before: [[Int64]] = []
        for wid in wids {
            // Initial ownership read timed out: omit window from perform (unknown ownership cannot be verified); report unmoved so caller falls back.
            guard let ids = spaceIDsBounded(wid, timeout: readTimeout, reader: reader) else { continue }
            if ids == [spaceID] { done.insert(wid); continue }
            toMove.append(wid)
            before.append(ids)
        }
        if toMove.isEmpty { return done }

        // Bounded execution (same as moveWindowsToSpace; timeout means entire batch unmoved, caller uses §6.5 fallback to preserve minimized state).
        switch performBridgedMoveBounded(toMove, spaceID: UInt64(spaceID), timeout: bridgeOpTimeoutSeconds,
                                         runner: runner) {
        case .completed(let issue):
            if let issue { throw SpaceAdapterError.bridgedOpFailed(issue) }
        case .timedOut:
            throw SpaceAdapterError.bridgedOpFailed("bridge-timeout")
        }
        let settled = awaitAttributionChanges(toMove, before: before, settle: settle, poll: poll,
                                              readTimeout: readTimeout, reader: reader)
        // Verification read timed out: ownership unknown → treat as moved (same as moveWindowsToSpace: no op error likely means success); log the observation.
        for wid in settled.unknown {
            log?.write(StructuredLog.degradeLine(layer: SpaceLayer.bridge.layerNumber, reason: "verify-timeout",
                      detail: "minimized wid=\(wid) waited=\(Int(readTimeout))s assume-moved"))
        }
        return done.union(settled.changed).union(settled.unknown)
    }
}
