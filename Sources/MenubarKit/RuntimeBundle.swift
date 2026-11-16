import Foundation

// Shared runtime-form detection and source-tree location for BrandAssets and AppVersion.
// Packaged apps read only their resources and Info.plist, never falling back to the checkout and hiding missing assets.
// Other forms, including swift run/test where Bundle.main is not an app, read the source tree.

enum RuntimeBundle {
    /// Whether the bundle is an app; swift run executables and XCTest hosts are not.
    static func isApp(_ bundle: Bundle) -> Bool {
        bundle.bundleURL.pathExtension == "app"
    }

    /// Repository root derived from this file's Sources/MenubarKit path; only for non-app execution.
    static let sourceTreeRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}
