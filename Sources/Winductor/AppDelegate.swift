import AppKit
import MenubarKit

// Application assembly (ticket 19), retaining the ticket 18 Not Ready flow.
// Startup: single-instance guard activates an existing matching app and exits this process if necessary.
// Then create the idle status item and assemble restore engine, trigger chain, menus,
// notifications, login service, and Finder entry points; start the readiness gate before the screen observer.
// Stop observers and timers before termination through applicationWillTerminate.

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Retain coordinators for the app lifetime; stop releases observer/timer activity.
    private var gateCoordinator: NotReadyGateCoordinator?
    private var menuCoordinator: MenuRestoreCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The single-instance guard returns false after activating the old instance and exiting this one.
        guard SingleInstanceGuard.startupGuard(bundleIdentifier: Bundle.main.bundleIdentifier) else { return }

        let controller = StatusItemController()

        let monitor = PermissionMonitor()
        // assembleAppRoot defaults structured logging to app.log in the log directory opened from General.
        let (gate, menu) = RuntimeAssembly.assembleAppRoot(
            monitor: monitor,
            statusItem: controller,
            notifier: UserNotificationPoster(),
            popoverAnchor: { [weak controller] in controller?.button })
        gate.start()        // Initial permission decision: Not Ready shows the guide; ready starts normal full-menu operation.
        menu.start()        // Observe display-parameter changes to drive the trigger chain and menu refresh.

        gateCoordinator = gate
        menuCoordinator = menu
    }

    func applicationWillTerminate(_ notification: Notification) {
        menuCoordinator?.stop()
        gateCoordinator?.stop()
    }
}
