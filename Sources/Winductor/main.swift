import Localization
import AppKit
import Darwin
import MenubarKit

L10n.initialize()

// This read-only probe also verifies resources in a relocated application bundle.
if LocalizationProbe.isInvocation(Array(CommandLine.arguments.dropFirst())) {
    print("\(L10n.current.language.rawValue): \(L10n.tr("title", table: "Language"))")
    print(Localization.resources.bundleURL.path)
    exit(0)
}

// Retired diagnostic flags must not start the restore engine.
if CommandLine.arguments.contains("--test-notification") || CommandLine.arguments.contains("--request-notification-permission") {
    fputs("Temporary notification diagnostics were removed; the application and restore engine were not started.\n", stderr)
    exit(2)
}

// Accessory policy also supports running directly through SwiftPM.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let delegate = AppDelegate()
app.delegate = delegate

app.run()
