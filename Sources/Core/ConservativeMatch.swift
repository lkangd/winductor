import Foundation

// ConservativeMatch.swift — Conservative Match core (spec §7.1). Owned by ticket 11.
// Shared by the verify CLI and app restore pipeline (08 #1; do not create a second implementation).
// Matching rules:
//   Reserve surviving windows by process-scoped identity before using titles or coordinates.
//   Level 1: match key = bundleID + window title + Sibling Order; same-app, same-title windows are ranked
//         by y, then x (snapshot order is persisted; live order is computed here).
//   Level 2 (Geometry Fallback): after title mismatch, consider only the same app and targets not claimed by another snapshot entry;
//         choose the nearest proportional position within Euclidean distance ≤ 0.15 (spec §10.3).
//   Still unmatched → skip (Conservative Match: do not guess or launch apps, spec §6.4).

/// Minimal live-window matching description (shared by restore live collection and verify enumeration).
/// x/y/w/h are proportions normalized to the owning display; cgWindowID is session-only assistance, not part of the match key (spec §7.1).
public struct LiveWindow: Equatable, Sendable {
    public let sessionIdentity: WindowSessionIdentity?
    public let cgWindowID: UInt32
    public let bundleID: String
    public let title: String
    public let x: Double, y: Double, w: Double, h: Double
    public let minimized: Bool

    public init(cgWindowID: UInt32, bundleID: String, title: String,
                x: Double, y: Double, w: Double, h: Double, minimized: Bool,
                sessionIdentity: WindowSessionIdentity? = nil) {
        self.sessionIdentity = sessionIdentity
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
    /// Reserve surviving windows first. Older presets and relaunched apps use title and geometry.
    public static func match(snapshotWindows: [SnapshotWindow], liveWindows: [LiveWindow]) -> MatchOutcome {
        var occupied = Set<Int>()
        var matched = [WindowMatch]()
        for (s, snapshot) in snapshotWindows.enumerated() {
            guard let identity = snapshot.sessionIdentity,
                  let l = liveWindows.firstIndex(where: {
                      $0.bundleID == snapshot.bundleID && $0.sessionIdentity == identity
                  }), occupied.insert(l).inserted else { continue }
            matched.append(WindowMatch(snapshotIndex: s, liveIndex: l, viaGeometryFallback: false))
        }
        let capturedProcesses = Set(snapshotWindows.compactMap { $0.sessionIdentity?.process })
        let runningProcesses = Set(liveWindows.compactMap { $0.sessionIdentity?.process })
        let identified = Set(matched.map(\.snapshotIndex))
        var remaining = Set(snapshotWindows.indices.filter { s in
            guard !identified.contains(s) else { return false }
            // Its process is still here, but the saved window is gone.
            return snapshotWindows[s].sessionIdentity.map { !runningProcesses.contains($0.process) } ?? true
        })
        var available = Set(liveWindows.indices).subtracting(occupied)
        func eligible(_ s: Int, _ l: Int) -> Bool {
            guard snapshotWindows[s].bundleID == liveWindows[l].bundleID else { return false }
            // A known process that survived capture cannot be a relaunch of another process.
            guard snapshotWindows[s].sessionIdentity != nil, let current = liveWindows[l].sessionIdentity else { return true }
            return !capturedProcesses.contains(current.process)
        }
        func claim(_ pair: WindowMatch) {
            matched.append(pair)
            remaining.remove(pair.snapshotIndex)
            available.remove(pair.liveIndex)
            occupied.insert(pair.liveIndex)
        }

        let savedByTitle = Dictionary(grouping: remaining) { s in
            BundleTitleKey(bundleID: snapshotWindows[s].bundleID, title: snapshotWindows[s].title)
        }
        let liveByTitle = Dictionary(grouping: available) { l in
            BundleTitleKey(bundleID: liveWindows[l].bundleID, title: liveWindows[l].title)
        }
        for (key, saved) in savedByTitle {
            guard let live = liveByTitle[key] else { continue }
            let candidates = live.filter { l in saved.contains { eligible($0, l) } }
            let entries = saved.filter { s in candidates.contains { eligible(s, $0) } }
            guard !entries.isEmpty else { continue }

            // Inserting or closing a sibling shifts every later rank. Use rank only for
            // equally sized groups. An arbitrary order is harmless for identical placements.
            if entries.count == candidates.count {
                let orderedSaved = entries.sorted { snapshotWindows[$0].siblingIndex < snapshotWindows[$1].siblingIndex }
                let orderedLive = siblingOrder(candidates.sorted().map {
                    TaggedIndex(index: $0, x: liveWindows[$0].x, y: liveWindows[$0].y)
                })
                let first = snapshotWindows[orderedSaved[0]]
                let interchangeable = orderedSaved.allSatisfy { first.hasSamePlacement(as: snapshotWindows[$0]) }
                for (rank, s) in orderedSaved.enumerated() {
                    let l = orderedLive[rank].index
                    guard eligible(s, l) else { continue }
                    if !interchangeable {
                        let snapshot = snapshotWindows[s]
                        let savedTie = entries.contains { $0 != s && snapshot.hasSameOrigin(as: snapshotWindows[$0]) }
                        let liveTie = candidates.contains { $0 != l && liveWindows[l].hasSameOrigin(as: liveWindows[$0]) }
                        if savedTie || liveTie { continue }
                    }
                    claim(WindowMatch(snapshotIndex: s, liveIndex: l, viaGeometryFallback: false))
                }
            }

            let unmatched = entries.filter(remaining.contains)
            let unclaimed = candidates.filter(available.contains)
            for pair in geometryMatches(unmatched, unclaimed, snapshotWindows, liveWindows,
                                        changedTitle: false, eligible: eligible) { claim(pair) }

            // An unresolved exact title is stronger evidence than another title's position.
            let stillAvailable = unclaimed.filter(available.contains)
            for s in unmatched where remaining.contains(s) {
                let ambiguous = stillAvailable.filter { eligible(s, $0) }
                if !ambiguous.isEmpty {
                    remaining.remove(s)
                    available.subtract(ambiguous)
                }
            }
        }

        // Cursor changes its title when the active file changes or the editor is empty.
        // A project must be unique on both sides. Keep conflicting or duplicate projects
        // out of geometry fallback, since editors often occupy the same display bounds.
        let savedProjects = Dictionary(grouping: remaining) { s in
            cursorProject(bundleID: snapshotWindows[s].bundleID, title: snapshotWindows[s].title)
        }
        let liveProjects = Dictionary(grouping: available) { l in
            cursorProject(bundleID: liveWindows[l].bundleID, title: liveWindows[l].title)
        }
        for (project, saved) in savedProjects {
            guard let project, saved.count == 1, let live = liveProjects[project], live.count == 1 else { continue }
            let s = saved[0], l = live[0]
            // Two short titles can also mean "file — project". A shared filename
            // alone is insufficient when the trailing components differ.
            guard eligible(s, l),
                  snapshotWindows[s].title.components(separatedBy: " — ").count >= 3
                    || liveWindows[l].title.components(separatedBy: " — ").count >= 3 else { continue }
            claim(WindowMatch(snapshotIndex: s, liveIndex: l, viaGeometryFallback: false))
        }

        for pair in geometryMatches(savedProjects[nil] ?? [], liveProjects[nil] ?? [], snapshotWindows, liveWindows,
                                    changedTitle: true, eligible: eligible) { claim(pair) }
        let matchedSnapshots = Set(matched.map(\.snapshotIndex))
        return MatchOutcome(
            matches: matched.sorted { $0.snapshotIndex < $1.snapshotIndex },
            unmatchedSnapshotIndexes: snapshotWindows.indices.filter { !matchedSnapshots.contains($0) },
            unmatchedLiveIndexes: liveWindows.indices.filter { !occupied.contains($0) })
    }

    /// Observed titles are "file — project (Workspace) — language" or "project — language".
    private static func cursorProject(bundleID: String, title: String) -> String? {
        guard bundleID == "com.todesktop.230313mzl4w4u92" else { return nil }
        let parts = title.components(separatedBy: " — ")
        guard parts.count >= 2, let project = parts.dropLast().last else { return nil }
        let suffix = " (Workspace)"
        let name = project.hasSuffix(suffix) ? String(project.dropLast(suffix.count)) : project
        return name.isEmpty ? nil : name
    }

    /// Resolve shorter distances first on both sides. Equal distances sharing an endpoint
    /// reserve their candidates so a weaker match cannot place an ambiguous window.
    private static func geometryMatches(_ saved: [Int], _ live: [Int], _ snapshots: [SnapshotWindow],
                                        _ windows: [LiveWindow], changedTitle: Bool,
                                        eligible: (Int, Int) -> Bool) -> [WindowMatch] {
        var candidates: [(saved: Int, live: Int, distance: Double)] = []
        for s in saved {
            for l in live where eligible(s, l) {
                let distance = hypot(snapshots[s].x - windows[l].x, snapshots[s].y - windows[l].y)
                if distance <= geometryFallbackThreshold { candidates.append((s, l, distance)) }
            }
        }
        candidates.sort { $0.distance < $1.distance }
        var usedSaved = Set<Int>(), usedLive = Set<Int>()
        var result = [WindowMatch]()
        var start = 0
        while start < candidates.count {
            var end = start + 1
            // Normalization and subtraction can round mathematically equal distances differently.
            while end < candidates.count && candidates[end].distance - candidates[start].distance <= 1e-12 {
                end += 1
            }
            let nearest = candidates[start..<end].filter { !usedSaved.contains($0.saved) && !usedLive.contains($0.live) }
            let bySaved = Dictionary(grouping: nearest, by: \.saved)
            let byLive = Dictionary(grouping: nearest, by: \.live)
            for candidate in nearest {
                usedSaved.insert(candidate.saved)
                usedLive.insert(candidate.live)
                if bySaved[candidate.saved]?.count == 1 && byLive[candidate.live]?.count == 1 {
                    result.append(WindowMatch(snapshotIndex: candidate.saved, liveIndex: candidate.live,
                                              viaGeometryFallback: changedTitle))
                }
            }
            start = end
        }
        return result
    }
}

private extension SiblingSortable {
    func hasSameOrigin(as other: Self) -> Bool { x == other.x && y == other.y }
}

private extension SnapshotWindow {
    func hasSamePlacement(as other: Self) -> Bool {
        displayUUID == other.displayUUID && spaceIndex == other.spaceIndex && hasSameOrigin(as: other)
            && w == other.w && h == other.h && minimized == other.minimized
    }
}

private struct BundleTitleKey: Hashable {
    let bundleID: String
    let title: String
}

/// Sorting helper: carry the original index through Sibling Order sorting.
private struct TaggedIndex: SiblingSortable {
    let index: Int
    let x: Double
    let y: Double
}
