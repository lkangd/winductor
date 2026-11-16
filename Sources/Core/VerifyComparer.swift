import Foundation

// VerifyComparer: full comparison core (ticket 14, spec §9.1).
// Expected SKIP derivation shares Core.ConservativeMatcher with RestoreEngine (08 #1).
// Verdicts follow the restore pipeline’s conservative semantics:
//   SKIP: applications not running (§6.4a), unmatched entries (§6.4c),
//         minimized snapshot entries and live windows (L4, ticket 15).
//         Sticky and unowned utility windows are excluded from matching (§5.3).
//   PASS: exact geometry (1e-6 absorbs serialization noise), display and Space ownership.
//         Expected Space uses Core.UserDesktopMapping, shared with restoration,
//         by user-desktop ordinal rather than absolute index (display-presets ticket 15).
//         Missing SLS/AX data makes the affected dimension unverifiable (nil), without blocking.

/// The verdict for one snapshot entry, consumed by the report renderer.
public struct VerifyEntryResult: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        /// Geometry, display and Space ownership all match.
        case pass
        /// Comparison failed; reasons are a subset of {geometry, display, space}.
        case fail(reasons: [String])
        /// Expected skip: the conservative untouched set (spec §9.3 criterion 3).
        case skip(reason: String)
    }

    public let snapshotIndex: Int
    public let verdict: Verdict
    /// Matched live window ID; nil for unmatched entries.
    public let liveWindowID: UInt32?
    /// Display ownership match; nil means unavailable data and does not block.
    public let displayMatched: Bool?
    /// Space ownership (L2) match; nil means unavailable data and does not block.
    public let spaceMatched: Bool?
    /// Mapped target Space index; nil without a match, Space data or a target user desktop.
    public let expectedSpaceIndex: Int?
    /// Largest proportional geometry component difference; nil without a match.
    public let geometryDelta: Double?
    /// Matched through secondary Geometry Fallback; false without a match.
    public let viaGeometryFallback: Bool

    public init(snapshotIndex: Int, verdict: Verdict,
                liveWindowID: UInt32? = nil, displayMatched: Bool? = nil,
                spaceMatched: Bool? = nil, expectedSpaceIndex: Int? = nil, geometryDelta: Double? = nil,
                viaGeometryFallback: Bool = false) {
        self.snapshotIndex = snapshotIndex
        self.verdict = verdict
        self.liveWindowID = liveWindowID
        self.displayMatched = displayMatched
        self.spaceMatched = spaceMatched
        self.expectedSpaceIndex = expectedSpaceIndex
        self.geometryDelta = geometryDelta
        self.viaGeometryFallback = viaGeometryFallback
    }
}

public enum VerifyComparer {
    /// Geometry tolerance absorbs floating-point serialization noise at unchanged resolution/rotation.
    /// Change only this constant if final acceptance requires exact equality (spec §9.3).
    public static let geometryTolerance = 1e-6

    /// One result per snapshot entry, preserving snapshot.windows order.
    /// Missing display/Space dictionary entries yield nil for that dimension without blocking.
    /// liveSpaces is the full managed-Space list, also used by RestoreEngine for target mapping.
    public static func compare(snapshot: Snapshot,
                               liveWindows: [LiveWindow],
                               displayUUIDByWindowID: [UInt32: String],
                               spaceEntryByWindowID: [UInt32: SpaceEntry],
                               liveSpaces: [SpaceEntry]) -> [VerifyEntryResult] {
        let outcome = ConservativeMatcher.match(snapshotWindows: snapshot.windows, liveWindows: liveWindows)
        let matchBySnapshot = Dictionary(uniqueKeysWithValues: outcome.matches.map { ($0.snapshotIndex, $0) })
        let liveBundleIDs = Set(liveWindows.map(\.bundleID))

        return snapshot.windows.enumerated().map { s, snap in
            guard let match = matchBySnapshot[s] else {
                // Same app running without a key/geometry match: unmatched; otherwise app-not-running.
                let reason = liveBundleIDs.contains(snap.bundleID) ? "unmatched" : "app-not-running"
                return VerifyEntryResult(snapshotIndex: s, verdict: .skip(reason: reason))
            }
            let live = liveWindows[match.liveIndex]
            let fallback = match.viaGeometryFallback
            // L4 (ticket 15): conservatively leave minimized snapshot/live windows untouched.
            if snap.minimized {
                return VerifyEntryResult(snapshotIndex: s, verdict: .skip(reason: "minimized-entry-L4"),
                                         liveWindowID: live.cgWindowID, viaGeometryFallback: fallback)
            }
            if live.minimized {
                return VerifyEntryResult(snapshotIndex: s, verdict: .skip(reason: "live-minimized"),
                                         liveWindowID: live.cgWindowID, viaGeometryFallback: fallback)
            }

            var reasons: [String] = []
            let delta = max(abs(snap.x - live.x), abs(snap.y - live.y),
                            abs(snap.w - live.w), abs(snap.h - live.h))
            if delta > geometryTolerance { reasons.append("geometry") }

            // Display Ownership compares snapshot and live UUIDs using LiveWindowLocator semantics.
            let displayMatched = displayUUIDByWindowID[live.cgWindowID].map { $0 == snap.displayUUID }
            if let matched = displayMatched, !matched { reasons.append("display") }

            // Space ownership (L2): compare mapped target with the window’s single Space (§5.1).
            // No user desktop on the target display cannot satisfy placement, so it fails.
            let expected = UserDesktopMapping.targetSpace(
                displayUUID: snap.displayUUID, snapshotIndex: snap.spaceIndex,
                snapshotSpaces: snapshot.spaces, entries: liveSpaces)?.entry
            let spaceMatched = spaceEntryByWindowID[live.cgWindowID].map { $0.spaceID == expected?.spaceID }
            if let matched = spaceMatched, !matched { reasons.append("space") }

            if reasons.isEmpty {
                return VerifyEntryResult(snapshotIndex: s, verdict: .pass, liveWindowID: live.cgWindowID,
                                         displayMatched: displayMatched, spaceMatched: spaceMatched,
                                         expectedSpaceIndex: expected?.index,
                                         geometryDelta: delta, viaGeometryFallback: fallback)
            }
            return VerifyEntryResult(snapshotIndex: s, verdict: .fail(reasons: reasons), liveWindowID: live.cgWindowID,
                                     displayMatched: displayMatched, spaceMatched: spaceMatched,
                                     expectedSpaceIndex: expected?.index, geometryDelta: delta, viaGeometryFallback: fallback)
        }
    }
}
