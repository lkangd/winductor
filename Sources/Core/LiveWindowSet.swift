import Foundation

// LiveWindowSet.swift — live-window inclusion rules (display-presets ticket 11; acceptance4 R1 diagnosis).
// Snapshot composition (SnapshotComposer), restore live collection (RestoreEngine.collectLiveWindows), and VerifyCLI enumeration
// share these rules; do not duplicate them. Pure functions: callers inject SLS/AX reads as closures; no private API calls here.
// Rules:
//   - Exclude windows with no Space ownership (zero SLS Spaces: TextInputUI, apps' hidden 500×500 auxiliary windows, etc.) and multi-Space sticky windows
//     (already omitted by SpaceAdapter.spaceIDsByWindowID); when all Space data is unavailable (nil), do not exclude by ownership
//     (degradation: determine display by frame fallback).
//   - Ordered out (SLSWindowIsOrderedIn == false) includes hidden auxiliary and minimized windows (measured; real windows on other Spaces
//     are ordered in). Query AX minimized: minimized → retain and mark minimized (L4); owning app hidden → retain as a normal window;
//     otherwise exclude. If ordering data is unavailable (nil), do not exclude by ordering; probe minimized only for offscreen windows.
//   - Probe AX only for windows requiring a decision, passing the entire batch to the caller (batch by pid; never fully traverse apps per window).

/// A member of the live-window set.
public struct LiveWindowMember: Equatable, Sendable {
    /// Display Ownership + Space + proportional geometry (Core.LiveWindowLocator).
    public let window: LocatedWindow
    public let minimized: Bool
}

public enum LiveWindowSet {
    /// - spaceIDByWindow: SpaceProviding.spaceIDsByWindowID readings; nil = all Space data unavailable.
    /// - orderedOut: ordered-out candidates (SpaceProviding.orderedOutWindowIDs); nil result = ordering data unavailable.
    /// - minimized: batch AX probe returning minimized windows (not called when no probe is needed).
    public static func collect(samples: [CGWindowSample], displays: [Displays.Info],
                               spaceIDByWindow: [UInt32: Int64]?, spaceEntries: [SpaceEntry],
                               orderedOut: ([UInt32]) -> Set<UInt32>?,
                               minimized: ([CGWindowSample]) -> Set<UInt32>) -> [LiveWindowMember] {
        let located = LiveWindowLocator.locate(samples: samples, displays: displays,
                                               spaceIDByWindow: spaceIDByWindow ?? [:], spaceEntries: spaceEntries)
        let candidates = spaceIDByWindow.map { byWindow in
            located.filter { byWindow[$0.sample.windowID] != nil }
        } ?? located
        let out = orderedOut(candidates.map(\.sample.windowID))
        let probeTargets = candidates.filter { out?.contains($0.sample.windowID) ?? !$0.sample.isOnscreen }
        let minimizedIDs = probeTargets.isEmpty ? [] : minimized(probeTargets.map(\.sample))
        return candidates.compactMap { lw in
            let wid = lw.sample.windowID
            let isMinimized = minimizedIDs.contains(wid)
            if out?.contains(wid) == true, !isMinimized, !lw.sample.appHidden { return nil }
            return LiveWindowMember(window: lw, minimized: isMinimized)
        }
    }
}
