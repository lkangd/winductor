import Foundation

// Three-state menu icon logic (ui-refactor 02, spec §4.2).
// Not Ready takes priority over Restoring. Restoration alternates every 0.6s and immediately returns to idle when finished.
// MenuBarIconImages maps frames to images; StatusItemController displays them. The timer factory is injectable.
// Main-thread only; StatusItemController normalizes callers onto the main thread.

/// Three icon states (spec §4.2).
enum MenuBarIconState: Equatable {
    case idle
    case restoring
    case notReady

    /// Restoration cannot begin while Not Ready; if both inputs are true, Not Ready takes priority.
    static func derive(notReady: Bool, restoring: Bool) -> MenuBarIconState {
        if notReady { return .notReady }
        return restoring ? .restoring : .idle
    }
}

/// Displayed frame: idle, restoring, or idle with a transparent exclamation-mark badge.
enum MenuBarIconFrame: Equatable {
    case idle
    case restoring
    case notReady
}

/// Alternating timer handle: Timer in production, a fake in tests.
protocol MenuBarIconTimer: AnyObject {
    func invalidate()
}

extension Timer: MenuBarIconTimer {}

final class MenuBarIconAnimator {
    /// Duration of each restoring frame (spec §4.2, adjustable constant).
    static let restoringFrameInterval: TimeInterval = 0.6

    /// Timer factory: interval and callback produce a repeating handle, active until invalidated.
    typealias MakeTimer = (TimeInterval, @escaping () -> Void) -> MenuBarIconTimer

    private(set) var state: MenuBarIconState = .idle
    private(set) var frame: MenuBarIconFrame = .idle

    private var notReady = false
    private var restoring = false
    private var timer: MenuBarIconTimer?
    private let makeTimer: MakeTimer
    private let display: (MenuBarIconFrame) -> Void

    /// Display the idle frame during construction.
    init(makeTimer: @escaping MakeTimer = MenuBarIconAnimator.mainRunLoopTimer,
         display: @escaping (MenuBarIconFrame) -> Void) {
        self.makeTimer = makeTimer
        self.display = display
        display(frame)
    }

    deinit {
        timer?.invalidate()
    }

    func setRestoring(_ value: Bool) {
        restoring = value
        apply()
    }

    func setNotReady(_ value: Bool) {
        notReady = value
        apply()
    }

    /// Only transitions act: entering restore immediately displays its frame and starts the timer; leaving invalidates and displays the static frame.
    private func apply() {
        let next = MenuBarIconState.derive(notReady: notReady, restoring: restoring)
        guard next != state else { return }
        state = next
        timer?.invalidate()
        timer = nil
        switch next {
        case .idle:
            show(.idle)
        case .notReady:
            show(.notReady)
        case .restoring:
            show(.restoring)
            timer = makeTimer(Self.restoringFrameInterval) { [weak self] in self?.tick() }
        }
    }

    private func tick() {
        // Ignore a queued tick remaining after invalidation.
        guard state == .restoring else { return }
        show(frame == .restoring ? .idle : .restoring)
    }

    private func show(_ next: MenuBarIconFrame) {
        guard next != frame else { return }
        frame = next
        display(next)
    }

    /// Use the main RunLoop common mode so animation continues during menu event tracking.
    static func mainRunLoopTimer(interval: TimeInterval, tick: @escaping () -> Void) -> MenuBarIconTimer {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in tick() }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
