import AppKit

// System Settings deep links for the permission guide (ticket 18, spec §8.3).
// Stable pane identifiers: Privacy_Accessibility and Privacy_ScreenCapture.
// Reconfirmation status (spec §8.4) reuses the Screen Recording direct link.
// Ticket 09 verified macOS 27 still accepts these links; SecurityPrivacyExtension Info.plist declares
// legacyBundleIdentifier = com.apple.preference.security、allowsXAppleSystemPreferencesURLScheme = true，
// Its executable still contains Privacy_Accessibility and Privacy_ScreenCapture; the renamed control pane retains the Accessibility TCC service.

public enum SystemSettingsOpener {
    /// Privacy & Security > Accessibility, renamed Device Control and Data Access on macOS 27.
    public static let accessibilityPaneURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    /// Privacy & Security > Screen & System Audio Recording.
    public static let screenCapturePaneURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    /// Open the requested permission pane using NSWorkspace's deep link, equivalent to open <url>.
    public static func open(_ kind: PermissionMonitor.Kind) {
        switch kind {
        case .accessibility:
            NSWorkspace.shared.open(accessibilityPaneURL)
        case .screenCapture:
            NSWorkspace.shared.open(screenCapturePaneURL)
        }
    }
}

// Restart Now after both permissions are granted (ticket 18, spec §8.3).
// Ticket 19 fixes the duplicate-instance race by spawning an independent watcher before terminating this process.
// The watcher waits for this PID to disappear before open -n launches the replacement, guaranteeing exit-before-launch.
// If spawning fails, keep the current instance alive instead of leaving the app inaccessible.

public enum SelfRelauncher {
    /// Spawn an independent watcher, then terminate cleanly.
    /// A thrown spawnWatcher error leaves this process running.
    public static func perform(spawnWatcher: (Int32, String) throws -> Void = SelfRelauncher.spawnRestartWatcher,
                               terminate: () -> Void = { NSApp.terminate(nil) }) {
        let bundleURL = Bundle.main.bundleURL
        let selfPID = ProcessInfo.processInfo.processIdentifier
        do {
            try spawnWatcher(selfPID, bundleURL.path)
        } catch {
            return
        }
        terminate()
    }

    /// Watcher arguments: /bin/sh -c with a kill -0 loop polling the current PID every 0.1s,
    /// then /usr/bin/open -n with the bundle path, so launch follows the old process's exit.
    public static func restartWatcherArguments(pid: Int32, bundlePath: String) -> [String] {
        let script = "while kill -0 \(pid) 2>/dev/null; do sleep 0.1; done; /usr/bin/open -n \(bundlePath)"
        return ["-c", script]
    }

    /// Spawn a shell watcher that survives this process and continues polling after termination.
    /// Never waitUntilExit: the watcher waits for this process, so waiting would deadlock.
    public static func spawnRestartWatcher(_ pid: Int32, bundlePath: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = restartWatcherArguments(pid: pid, bundlePath: bundlePath)
        try process.run()  // run() returns once spawned; this process then terminates while the watcher continues.
    }
}
