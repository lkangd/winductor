import Foundation

// UserDesktopMapping.swift — target Space mapping for normal windows (introduced in display-presets ticket 12, moved to Core in ticket 15).
// Shared by restore placement (RestoreEngine L2/L4) and verification (VerifyComparer); do not create a second mapping implementation.

public enum UserDesktopMapping {
    /// Target Space for normal windows (spec §5.3/§6.7). Choose only user desktops on the same display;
    /// never target a fullscreen Space (users can reorder fullscreen Spaces and desktops, invalidating absolute indices; measured in acceptance4):
    ///   Snapshot window's Space is a user desktop → find its ordinal k among snapshot user desktops on that display → live kth user desktop on that display;
    ///   Not enough live user desktops → merge into the last one (mergedFrom = snapshot index; do not create desktops);
    ///   Snapshot lacks that Space (or marks it fullscreen in old preset data) → locate by index among live user desktops, merging to the nearest if absent;
    ///   No user desktops on the target display → nil. Extra live desktops (A13) need no special case: kth still matches normally.
    public static func targetSpace(displayUUID: String, snapshotIndex: Int, snapshotSpaces: [SnapshotSpace],
                                   entries: [SpaceEntry]) -> (entry: SpaceEntry, mergedFrom: Int?)? {
        let liveDesktops = entries
            .filter { $0.displayUUID == displayUUID && $0.kind == SpaceKind.user }
            .sorted { $0.index < $1.index }
        guard let last = liveDesktops.last else { return nil }
        let snapshotDesktops = snapshotSpaces
            .filter { $0.displayUUID == displayUUID && $0.kind == .user }
            .map(\.index).sorted()
        if let ordinal = snapshotDesktops.firstIndex(of: snapshotIndex) {
            return ordinal < liveDesktops.count ? (liveDesktops[ordinal], nil) : (last, snapshotIndex)
        }
        if let exact = liveDesktops.first(where: { $0.index == snapshotIndex }) {
            return (exact, nil)
        }
        let nearest = liveDesktops.min { abs($0.index - snapshotIndex) < abs($1.index - snapshotIndex) } ?? last
        return (nearest, snapshotIndex)
    }
}
