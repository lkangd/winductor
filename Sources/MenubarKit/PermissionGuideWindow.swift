import AppKit
import Localization
import SwiftUI

// Initial permission window (ticket 18; ui-refactor 05 rewrites spec §6 in SwiftUI/NSHostingView).
// Independent floating 580pt window with a transparent title bar, updated by the monitor every 2s.
// Show each permission separately; readiness acquired during this run requires restart, while a ready launch does not.
// Do not close automatically when ready; the restart guidance is the final state the user needs to see.
// PermissionGuideView lays out content, PermissionGuideState derives state, and this class hosts and exposes observation seams.

public final class PermissionGuideWindow {
    /// Independent guide window, separate from the status menu.
    public let window: NSWindow
    private let model: PermissionGuideModel
    /// System Settings pane names vary with the OS version.
    private let paneNames: SystemSettingsPaneNames

    private let localization: Localization

    public init(localization: Localization = L10n.current, paneNames: SystemSettingsPaneNames = .current,
                openSettings: @escaping (PermissionMonitor.Kind) -> Void = SystemSettingsOpener.open,
                relaunch: @escaping () -> Void = { SelfRelauncher.perform() }) {
        // Initially ungranted until the coordinator immediately provides the first real status.
        let initial = PermissionMonitor.Status(accessibilityGranted: false, screenCaptureGranted: false,
                                               screenCaptureNeedsReconfirm: false)
        self.paneNames = paneNames
        self.localization = localization
        model = PermissionGuideModel(state: PermissionGuideState(status: initial, hasBeenNotReady: true,
                                                                 paneNames: paneNames, localization: localization),
                                     openSettings: openSettings, relaunch: relaunch)

        let host = NSHostingView(rootView: PermissionGuideView(model: model))
        window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                          styleMask: Self.styleMask, backing: .buffered, defer: false)
        window.title = model.state.title
        Self.install(host, in: window)
        window.center()
    }

    /// Full-size transparent title bar; content fills the window and traffic lights float at its upper left.
    static let styleMask: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]

    /// Configure appearance and host; the render harness shares title-bar and traffic-light geometry.
    /// Remove host safe-area insets: the view's edgeSpace supplies the header spacing without reserving another title bar.
    static func install<Content: View>(_ host: NSHostingView<Content>, in window: NSWindow) {
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.level = .floating
        host.safeAreaRegions = []
        window.contentView = host  // The host's intrinsic size drives height changes as navigation paths appear or disappear.
        window.setContentSize(host.fittingSize)
    }

    // MARK: Presentation observation seams for tests and runtime assembly.

    /// Current presentation state.
    public var state: PermissionGuideState { model.state }
    /// All visible header, row, and footer text, excluding buttons.
    public var visibleTexts: [String] { model.state.visibleTexts }
    /// Footer texts: heading/explanation when ready, waiting guidance otherwise.
    public var statusTexts: [String] { model.state.footerTexts }
    /// Visible Open System Settings buttons in row order.
    public var visibleSettingsButtons: [PermissionMonitor.Kind] {
        model.state.rows.filter(\.showsOpenSettingsButton).map(\.kind)
    }

    public var settingsButtonTitle: String { model.state.settingsButtonTitle }
    /// Restart Now is hidden while permissions are incomplete.
    public var isRestartButtonVisible: Bool { model.state.footer.showsRestartButton }
    public var restartButtonTitle: String { model.state.restartButtonTitle }

    /// Route the row action through the view's entry point; already granted rows cannot activate hidden buttons.
    public func pressOpenSettings(_ kind: PermissionMonitor.Kind) { model.pressOpenSettings(kind) }
    /// Route Restart Now through the view's entry point; hidden restart actions are inert.
    public func pressRestart() { model.pressRestart() }

    // MARK: State updates driven by PermissionMonitor every 2s.

    /// Update rows and footer without closing; readiness history determines whether restart guidance is needed (spec §6).
    public func update(status: PermissionMonitor.Status, hasBeenNotReady: Bool) {
        let next = PermissionGuideState(status: status, hasBeenNotReady: hasBeenNotReady, paneNames: paneNames, localization: localization)
        guard next != model.state else { return }
        model.state = next
    }

    /// Bring the floating guide forward; accessory apps require explicit activation.
    public func show() {
        window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
