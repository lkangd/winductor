import Foundation

/// Editing changes only user-desktop membership. All windows in the app row move together, including minimized windows.
public enum PresetEditing {
    public static func movingApp(_ bundleID: String, on displayUUID: String, from source: Int, to target: Int,
                                 in snapshot: Snapshot) -> Snapshot? {
        guard source != target,
              snapshot.spaces.contains(where: { $0.displayUUID == displayUUID && $0.index == source && $0.kind == .user }),
              snapshot.spaces.contains(where: { $0.displayUUID == displayUUID && $0.index == target && $0.kind == .user }) else {
            return nil
        }
        let indices = snapshot.windows.indices.filter {
            let window = snapshot.windows[$0]
            return window.bundleID == bundleID && window.displayUUID == displayUUID && window.spaceIndex == source
        }
        guard !indices.isEmpty else { return nil }
        var edited = snapshot
        for index in indices { edited.windows[index].spaceIndex = target }
        return edited
    }
}
