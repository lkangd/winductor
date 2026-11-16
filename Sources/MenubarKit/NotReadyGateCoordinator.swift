import Localization
import AppKit

// Not Ready coordinator (ticket 18, spec §4.6/§8.3/§8.4).
// Connect PermissionMonitor state changes to three presentation surfaces:
// 1. Not Ready menu bar badge: idle template with a transparent exclamation mark.
// 2. Runtime screen-recording reconfirmation adds passive menu guidance without opening a window; recovery restores the placeholder.
// 3. Show the guide once on a Not Ready launch; update to restart guidance when ready. Never open it on runtime degradation.
// General can open the guide on demand; no restart is needed if permissions have remained ready since startup.
// Inject StatusPresenting and GuideWindowPresenting so tests can drive fakes.

/// Status-item seam: StatusItemController in production; tests avoid NSStatusBar, which requires an Aqua session.
public protocol StatusPresenting: AnyObject {
    func setShowsNotReadyBadge(_ visible: Bool)
    func set(menu: NSMenu)
}

extension StatusItemController: StatusPresenting {}

/// Guide-window seam: PermissionGuideWindow in production, fake in tests.
public protocol GuideWindowPresenting: AnyObject {
    func show()
    /// - Parameter hasBeenNotReady: Whether this process has ever been Not Ready, determining restart guidance.
    func update(status: PermissionMonitor.Status, hasBeenNotReady: Bool)
}

extension PermissionGuideWindow: GuideWindowPresenting {}

public final class NotReadyGateCoordinator {
    /// Shared monitor exposed for runtime assembly and engine readiness gates.
    public let monitor: PermissionMonitor

    private let statusItem: StatusPresenting
    private let makeGuideWindow: () -> GuideWindowPresenting
    private var guideWindow: GuideWindowPresenting?
    /// Decide automatic guide presentation only once; runtime permission changes never create it (spec §8.4).
    private var hasDecidedInitialGuide = false
    /// Remember any Not Ready state during this process; permissions granted afterward need one app restart (docs/signing.md §5).
    /// This flag only becomes true. A ready launch with no degradation needs no restart; a new process resets the history.
    private var hasBeenNotReady = false
    /// Retain the action carrier that opens the Screen Recording pane from the status line.
    private let menuActionCarrier: ActionCarrier
    /// Ready-menu factory; default is the placeholder, also always used while Not Ready.
    private let makeReadyMenu: () -> NSMenu
    private let localization: Localization
    private let onOpenSettings: (() -> Void)?

    public init(localization: Localization = L10n.current, monitor: PermissionMonitor,
                statusItem: StatusPresenting,
                makeGuideWindow: (() -> GuideWindowPresenting)? = nil,
                openScreenCaptureSettings: @escaping () -> Void = { SystemSettingsOpener.open(.screenCapture) },
                makeReadyMenu: (() -> NSMenu)? = nil,
                onOpenSettings: (() -> Void)? = nil) {
        self.localization = localization
        self.monitor = monitor
        self.statusItem = statusItem
        self.makeGuideWindow = makeGuideWindow ?? { PermissionGuideWindow(localization: localization) }
        self.makeReadyMenu = makeReadyMenu ?? { PlaceholderMenu.build(localization: localization) }
        self.onOpenSettings = onOpenSettings
        self.menuActionCarrier = ActionCarrier(openScreenCaptureSettings)
    }

    /// Wire the observer, poll every 2s, and decide initial guide presentation from the first status (spec §8.3).
    /// There is no background snapshot engine: capture occurs once when saving a preset (display-presets 03).
    public func start() {
        monitor.onStatusChange = { [weak self] status in self?.apply(status) }
        monitor.start()  // The immediate first poll makes the readiness gate reflect actual permissions.
        apply(monitor.status)
    }

    /// Stop the monitor before application termination.
    public func stop() {
        monitor.stop()
    }

    /// Rebuild after restore, undo, or topology changes outside permission monitoring.
    /// Use the injected full menu when ready and the safe placeholder otherwise.
    public func refreshMenuNow() {
        refreshMenu(monitor.status)
    }

    /// Open the permission guide on demand from General, reusing any existing window and continuing state updates.
    public func showPermissionGuide() {
        presentGuide(monitor.status)
    }

    // MARK: State application on the main thread; timer callbacks are already dispatched there.

    private func apply(_ status: PermissionMonitor.Status) {
        if !status.isReady { hasBeenNotReady = true }
        statusItem.setShowsNotReadyBadge(!status.isReady)
        refreshMenu(status)

        if !hasDecidedInitialGuide {
            hasDecidedInitialGuide = true
            guard !status.isReady else { return }  // A ready launch needs no automatic guide, including after a successful restart.
            presentGuide(status)
        } else {
            guideWindow?.update(status: status, hasBeenNotReady: hasBeenNotReady)  // Keep the existing guide current, including waiting/restart transitions (ui-refactor §6).
        }
    }

    /// Reuse the single guide window, update its state, then bring it forward.
    private func presentGuide(_ status: PermissionMonitor.Status) {
        let window = guideWindow ?? makeGuideWindow()
        window.update(status: status, hasBeenNotReady: hasBeenNotReady)
        window.show()
        guideWindow = window
    }

    /// Ready uses the full menu; Not Ready uses the placeholder with optional reconfirmation guidance (spec §8.4).
    private func refreshMenu(_ status: PermissionMonitor.Status) {
        let menu = status.isReady ? makeReadyMenu() : PlaceholderMenu.build(onOpenSettings: onOpenSettings, localization: localization)
        if status.screenCaptureNeedsReconfirm {
            ScreenCaptureReconfirmGuide.install(
                into: menu,
                statusLineTarget: menuActionCarrier,
                action: #selector(ActionCarrier.fire), localization: localization
            )
        }
        statusItem.set(menu: menu)
    }
}
