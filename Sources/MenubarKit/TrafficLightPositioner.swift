import AppKit

// Main Window traffic-light placement (ui-refactor 10).
// Align all three centers with the header center at barHeight / 2 = 25pt; close-button leading edge matches sidebar row highlights.
// Leading inset is 10pt; retain system button spacing.
// Raise the title-bar container to header height and center buttons within it; full containment is required for hit testing.
// Avoid toolbars/title-bar accessories: unified toolbar sizing and button x positions vary by OS and cannot target 25/10pt exactly.
// Accessory views cannot move the system buttons.
// AppKit resets frames during resizing, fullscreen transitions, activation, and redisplay; observe the container, title view, and buttons.
// postsFrameChangedNotifications gives synchronous frameDidChange callbacks, restoring positions in the same layout before drawing.
// Window resize/fullscreen/key/screen notifications provide a fallback; rebind when the system replaces view hierarchies.
// Do not intervene in fullscreen's auto-hiding title bar. Restore afterward, changing only mismatched frames to bound correction loops.

final class TrafficLightPositioner {
    private static let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    private static let windowEvents: [Notification.Name] = [
        NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didExitFullScreenNotification,
        NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didChangeScreenNotification,
        NSWindow.didChangeBackingPropertiesNotification,
    ]

    private weak var window: NSWindow?
    /// Close-button leading edge in window coordinates.
    private let leading: CGFloat
    /// Title-bar container matches header height, with vertically centered buttons.
    private let barHeight: CGFloat
    /// Difference between neighboring button leading edges, captured from the initial system layout.
    private var spacing: CGFloat?
    private var boundViews: [ObjectIdentifier] = []
    private var viewObservers: [NSObjectProtocol] = []
    private var windowObservers: [NSObjectProtocol] = []
    /// Ignore synchronous frame notifications caused by this positioner's own changes.
    private var isApplying = false

    init(window: NSWindow, leading: CGFloat, barHeight: CGFloat) {
        self.window = window
        self.leading = leading
        self.barHeight = barHeight
        windowObservers = Self.windowEvents.map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                self?.apply()
            }
        }
        apply()
    }

    deinit {
        (windowObservers + viewObservers).forEach(NotificationCenter.default.removeObserver)
    }

    /// Idempotently position the container and controls; leave fullscreen untouched.
    func apply() {
        guard !isApplying, let window, !window.styleMask.contains(.fullScreen) else { return }
        let buttons = Self.buttonTypes.compactMap { window.standardWindowButton($0) }
        guard buttons.count == Self.buttonTypes.count, let titlebar = buttons[0].superview,
              buttons.allSatisfy({ $0.superview === titlebar }),
              let container = titlebar.superview, let frameView = container.superview else { return }
        isApplying = true
        defer { isApplying = false }
        let spacing = spacing ?? buttons[1].frame.minX - buttons[0].frame.minX
        self.spacing = spacing
        bind([container, titlebar] + buttons)

        let containerFrame = NSRect(x: 0, y: frameView.isFlipped ? 0 : frameView.bounds.height - barHeight,
                                    width: frameView.bounds.width, height: barHeight)
        if container.frame != containerFrame { container.frame = containerFrame }
        if titlebar.frame != container.bounds { titlebar.frame = container.bounds }
        // Title-view x matches window x because the container is leading-aligned; vertical centering is independent of flipped coordinates.
        for (index, button) in buttons.enumerated() {
            let origin = NSPoint(x: leading + CGFloat(index) * spacing, y: (barHeight - button.frame.height) / 2)
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }

    /// Observe view frame changes and rebind if the system replaces them.
    private func bind(_ views: [NSView]) {
        let ids = views.map(ObjectIdentifier.init)
        guard ids != boundViews else { return }
        viewObservers.forEach(NotificationCenter.default.removeObserver)
        boundViews = ids
        viewObservers = views.map { view in
            view.postsFrameChangedNotifications = true
            return NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view,
                                                          queue: nil) { [weak self] _ in self?.apply() }
        }
    }
}
