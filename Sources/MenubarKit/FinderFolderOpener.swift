import AppKit

// Finder entry points for snapshot and log directories (ticket 19, spec 09 §4).
// Create missing directories before opening them through NSWorkspace, including on first launch.

public enum FinderFolderOpener {
    /// Open a directory, creating missing intermediate directories in production.
    public static func open(_ folder: URL, workspace: NSWorkspace = .shared) {
        if !FileManager.default.fileExists(atPath: folder.path) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                // Still try opening if creation fails; the system presents any failure, including user-redirected paths.
            }
        }
        workspace.open(folder)
    }
}
