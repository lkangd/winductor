import AppKit
import UniformTypeIdentifiers

// Resolve bundle IDs to app icons for the 16pt preset detail rows (ui-refactor 04, spec §5.4).
// Use LaunchServices to locate the app and its Finder icon; fall back to the generic application icon. Cache for the process lifetime.
// Call only on the main thread from SwiftUI views.

enum ApplicationIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(bundleID: String) -> NSImage {
        if let cached = cache[bundleID] { return cached }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSWorkspace.shared.icon(for: .application)
        cache[bundleID] = icon
        return icon
    }
}
