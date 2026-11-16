import AppKit

// Resolve bundle IDs to readable application names for preset details (display-presets 08).
// Prefer a running instance's localizedName, then the Finder display name without the .app extension.
// Return nil when unresolved so PresetDetail can fall back to the bundle ID. Cache for the process lifetime.

public enum ApplicationNames {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String?] = [:]

    public static func localizedName(bundleID: String) -> String? {
        lock.lock()
        if let cached = cache[bundleID] { lock.unlock(); return cached }
        lock.unlock()
        let name = resolve(bundleID)
        lock.lock()
        cache[bundleID] = name
        lock.unlock()
        return name
    }

    private static func resolve(_ bundleID: String) -> String? {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first?.localizedName {
            return running
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let display = FileManager.default.displayName(atPath: url.path)
        return display.hasSuffix(".app") ? String(display.dropLast(4)) : display
    }
}
