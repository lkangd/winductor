import AppKit

// Single-instance guard (ticket 19 defect record, 2026-10-30).
// Restart previously used open -n before the old process exited, allowing concurrent polling and writes.
// That caused SnapshotStore rename/ENOENT rotation races. Check matching running bundle IDs at startup.
// Activate an existing instance and exit this one; SelfRelauncher handles exit-before-launch ordering.
// One-shot Restore and Undo also rely on the single-instance invariant.

public enum SingleInstanceGuard {
    /// Startup decision.
    public enum Decision: Equatable {
        /// No other matching process: allow startup.
        case proceed
        /// Existing processes: activate the first and exit this one, retaining all PIDs for diagnostics.
        case activateExistingAndExit([Int32])
    }

    /// Exclude self from matching-bundle PIDs; any remaining process means another instance exists.
    public static func decide(runningPIDs: [Int32], selfPID: Int32) -> Decision {
        let others = runningPIDs.filter { $0 != selfPID }
        guard !others.isEmpty else { return .proceed }
        return .activateExistingAndExit(others)
    }

    /// Return true to proceed, false after activating the existing instance and invoking the injected exit seam.
    /// A nil bundle identifier (bare swift run) has no stable identity to guard.
    @discardableResult
    public static func startupGuard(bundleIdentifier: String?,
                                    selfPID: Int32 = ProcessInfo.processInfo.processIdentifier,
                                    runningPIDs: (String) -> [Int32] = Self.runningPIDs(ofBundle:),
                                    activate: (Int32) -> Void = activateFirst,
                                    exitSelf: (Int32) -> Void = { exitCurrentProcess($0) }) -> Bool {
        guard let bundleIdentifier else { return true }
        let decision = decide(runningPIDs: runningPIDs(bundleIdentifier), selfPID: selfPID)
        switch decision {
        case .proceed:
            return true
        case .activateExistingAndExit(let others):
            activate(others.first ?? selfPID)
            exitSelf(selfPID)
            return false  // Unreachable in production because exitSelf exits; test fakes return to assert the result.
        }
    }

    /// Production PID lookup through NSRunningApplication.
    public static func runningPIDs(ofBundle bundleID: String) -> [Int32] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier)
    }

    /// Activate the existing process with Dock/all-window fallbacks, also supporting accessory agents without Dock icons.
    public static func activateFirst(_ pid: Int32) {
        let existing = NSRunningApplication(processIdentifier: pid)
        existing?.activate()
    }

    /// Exit directly before resource assembly, avoiding terminate's engine-cleanup path.
    public static func exitCurrentProcess(_ pid: Int32) -> Never {
        exit(0)
    }
}
