import Foundation

// ConservativeMatch.swift — Conservative Match core (spec §7.1). Owned by ticket 11.
// Shared by the verify CLI and app restore pipeline (08 #1; do not create a second implementation).
// Matching rules:
//   Level 1: match key = bundleID + window title + Sibling Order; same-app, same-title windows are ranked
//         by y, then x (snapshot order is persisted; live order is computed here).
//   Level 2 (Geometry Fallback): after title mismatch, consider only the same app and targets not claimed by another snapshot entry;
//         choose the nearest proportional position within Euclidean distance ≤ 0.15 (spec §10.3).
//   Still unmatched → skip (Conservative Match: do not guess or launch apps, spec §6.4).

/// Minimal live-window matching description (shared by restore live collection and verify enumeration).
/// x/y/w/h are proportions normalized to the owning display; cgWindowID is session-only assistance, not part of the match key (spec §7.1).
public struct LiveWindow: Equatable, Sendable {
    public let cgWindowID: UInt32
    public let bundleID: String
    public let title: String
    public let x: Double, y: Double, w: Double, h: Double
    public let minimized: Bool

    public init(cgWindowID: UInt32, bundleID: String, title: String,
                x: Double, y: Double, w: Double, h: Double, minimized: Bool) {
        self.cgWindowID = cgWindowID
        self.bundleID = bundleID
        self.title = title
        self.x = x; self.y = y; self.w = w; self.h = h
        self.minimized = minimized
    }
}

/// Coordinate subset required for Sibling Order (shared by snapshot and live windows).
public protocol SiblingSortable {
    var x: Double { get }
    var y: Double { get }
}
extension LiveWindow: SiblingSortable {}
extension SnapshotWindow: SiblingSortable {}

/// One pair: snapshot entry ↔ live window.
public struct WindowMatch: Equatable, Sendable {
    public let snapshotIndex: Int
    public let liveIndex: Int
    /// true = matched by level-2 Geometry Fallback (title mismatch).
    public let viaGeometryFallback: Bool
}

public struct MatchOutcome: Equatable, Sendable {
    /// All pairs (ascending snapshotIndex).
    public let matches: [WindowMatch]
    /// Indices of snapshot entries with no matching live window (restore semantics: skip, leave untouched).
    public let unmatchedSnapshotIndexes: [Int]
    /// Indices of live windows outside the snapshot (Conservative Match's untouched set; verify checks expected skips).
    public let unmatchedLiveIndexes: [Int]
}

public enum ConservativeMatcher {
    /// Geometry Fallback distance threshold (proportional coordinates, spec §10.3).
    public static let geometryFallbackThreshold = 0.15

    /// Sibling Order: ascending y, then x (spec §7.1), identical on snapshot and live sides.
    public static func siblingOrder<T: SiblingSortable>(_ windows: [T]) -> [T] {
        windows.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
    }

    /// Conservative Match entry point (shared by app and verify).
    /// Level 1 (match key), then level 2 (Geometry Fallback), with exclusive claims across both rounds:
    /// a live window may be claimed by at most one snapshot entry; snapshot array order breaks ties within a round.
    public static func match(snapshotWindows: [SnapshotWindow], liveWindows: [LiveWindow]) -> MatchOutcome {
        // 1) Group live windows by (bundleID, title), rank by y then x for Sibling Order (retain original indices before sorting).
        var liveSiblingIndex = [Int: Int]()
        var grouped: [BundleTitleKey: [Int]] = [:]
        for (index, window) in liveWindows.enumerated() {
            grouped[BundleTitleKey(bundleID: window.bundleID, title: window.title), default: []].append(index)
        }
        for (_, members) in grouped {
            let tagged = members.map { TaggedIndex(index: $0, x: liveWindows[$0].x, y: liveWindows[$0].y) }
            for (rank, tagged) in siblingOrder(tagged).enumerated() {
                liveSiblingIndex[tagged.index] = rank
            }
        }

        var occupied = Set<Int>()
        var matched = [WindowMatch]()
        var fallbackCandidates = [Int]()

        // 2) Level-1 match: bundleID + title + Sibling Order (duplicate snapshot keys are first-come-first-served in array order).
        var claimedLiveKeys = Set<BundleTitleSibling>()
        for (s, snapshot) in snapshotWindows.enumerated() {
            let key = BundleTitleSibling(bundleID: snapshot.bundleID, title: snapshot.title,
                                         siblingIndex: snapshot.siblingIndex)
            var found: Int?
            if !claimedLiveKeys.contains(key) {
                for (li, window) in liveWindows.enumerated() where !occupied.contains(li) {
                    if window.bundleID == snapshot.bundleID,
                       window.title == snapshot.title,
                       liveSiblingIndex[li] == snapshot.siblingIndex {
                        found = li
                        break
                    }
                }
            }
            if let found {
                claimedLiveKeys.insert(key)
                occupied.insert(found)
                matched.append(WindowMatch(snapshotIndex: s, liveIndex: found, viaGeometryFallback: false))
            } else {
                fallbackCandidates.append(s)
            }
        }

        // 3) Level-2 Geometry Fallback: same app, unclaimed, nearest proportional position, distance ≤ threshold (snapshot order breaks ties).
        for s in fallbackCandidates {
            let snapshot = snapshotWindows[s]
            var best: (index: Int, distance: Double)?
            for (l, window) in liveWindows.enumerated() {
                guard window.bundleID == snapshot.bundleID, !occupied.contains(l) else { continue }
                let d = hypot(snapshot.x - window.x, snapshot.y - window.y)
                if d <= geometryFallbackThreshold, best == nil || d < best!.distance {
                    best = (l, d)
                }
            }
            if let best {
                occupied.insert(best.index)
                matched.append(WindowMatch(snapshotIndex: s, liveIndex: best.index, viaGeometryFallback: true))
            }
        }

        let matchedSnapshots = Set(matched.map(\.snapshotIndex))
        return MatchOutcome(
            matches: matched.sorted { $0.snapshotIndex < $1.snapshotIndex },
            unmatchedSnapshotIndexes: snapshotWindows.indices.filter { !matchedSnapshots.contains($0) },
            unmatchedLiveIndexes: liveWindows.indices.filter { !occupied.contains($0) })
    }
}

private struct BundleTitleKey: Hashable {
    let bundleID: String
    let title: String
}

private struct BundleTitleSibling: Hashable {
    let bundleID: String
    let title: String
    let siblingIndex: Int
}

/// Sorting helper: carry the original index through Sibling Order sorting.
private struct TaggedIndex: SiblingSortable {
    let index: Int
    let x: Double
    let y: Double
}
