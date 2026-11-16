import Localization
import AppKit

// Thin NSStatusItem wrapper (tickets 10/19, branded three-state icons from ui-refactor 02).
// Own the status-item lifetime, menu, and displayed icon state (ui-refactor spec §4).
// Idle, restoring (0.6s alternation, immediate idle on finish), or Not Ready (idle with a transparent exclamation badge).
// MenuBarIconAnimator derives state/timing; MenuBarIconImages creates and caches the three template frames.
// Missing assets fall back to SF Symbols; normalize all entry points to the main thread because restore callbacks may be off-main.

/// Status-icon seam covers idle/restoring; StatusPresenting owns the Not Ready badge.
extension StatusItemController: StatusIconControlling {}

public final class StatusItemController {
    private let statusItem: NSStatusItem
    private let animator: MenuBarIconAnimator

    /// Display the idle icon during construction.
    public init(localization: Localization = L10n.current) {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let images = MenuBarIconImages.make(localization: localization)
        self.statusItem = statusItem
        animator = MenuBarIconAnimator { [weak button = statusItem.button] frame in
            button?.image = images?.image(for: frame) ?? Self.fallbackImage(for: frame, localization: localization)
        }
    }

    deinit {
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    /// Status button is the restore-prompt popover anchor.
    public var button: NSStatusBarButton? { statusItem.button }

    /// Attach the menu to the status item.
    public func set(menu: NSMenu) {
        statusItem.menu = menu
    }

    /// Not Ready badge switch; it takes priority over restoration (spec §4.2).
    public func setShowsNotReadyBadge(_ visible: Bool) {
        onMain { $0.animator.setNotReady(visible) }
    }

    /// SF Symbol template fallback for missing assets.
    private static func fallbackImage(for frame: MenuBarIconFrame, localization: Localization) -> NSImage? {
        let name = switch frame {
        case .idle: "square.grid.3x3"
        case .restoring: "arrow.triangle.2.circlepath"
        case .notReady: "exclamationmark.triangle"
        }
        let description = switch frame {
        case .idle: "Winductor"
        case .restoring: localization.text("icon.restoring", table: "Shell")
        case .notReady: localization.text("icon.notReady", table: "Shell")
        }
        return NSImage(systemSymbolName: name, accessibilityDescription: description)
    }

    private func onMain(_ work: @escaping (StatusItemController) -> Void) {
        if Thread.isMainThread {
            work(self)
        } else {
            DispatchQueue.main.async { [weak self] in self.map(work) }
        }
    }
}

// MARK: - StatusIconControlling: idle/restoring, normalized to the main thread.
// The trigger chain may call from its scheduling queue; main-queue FIFO preserves immediate return-to-idle ordering.

extension StatusItemController {
    public func showNormalIcon() {
        onMain { $0.animator.setRestoring(false) }
    }

    public func showRestoringIcon() {
        onMain { $0.animator.setRestoring(true) }
    }
}
