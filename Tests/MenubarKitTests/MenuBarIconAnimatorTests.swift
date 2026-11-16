import XCTest
@testable import MenubarKit

// Three-state menu icon tests (ui-refactor 02, spec §4.2).
// Seams: pure state derivation and animator switches producing frames and timers.
// Inject a timer fake to record interval, manually tick, and observe invalidation without a real RunLoop.
final class MenuBarIconAnimatorTests: XCTestCase {
    private final class FakeTimer: MenuBarIconTimer {
        let interval: TimeInterval
        let tick: () -> Void
        private(set) var isInvalidated = false
        init(interval: TimeInterval, tick: @escaping () -> Void) {
            self.interval = interval
            self.tick = tick
        }

        func invalidate() { isInvalidated = true }
    }

    private var timers: [FakeTimer] = []
    private var displayed: [MenuBarIconFrame] = []

    private var liveTimers: [FakeTimer] { timers.filter { !$0.isInvalidated } }

    private func makeAnimator() -> MenuBarIconAnimator {
        MenuBarIconAnimator(makeTimer: { [unowned self] interval, tick in
            let timer = FakeTimer(interval: interval, tick: tick)
            timers.append(timer)
            return timer
        }, display: { [unowned self] frame in displayed.append(frame) })
    }

    // MARK: State derivation

    /// Not Ready takes precedence if both flags are set (spec §4.2).
    func testStateDerivation() {
        XCTAssertEqual(MenuBarIconState.derive(notReady: false, restoring: false), .idle)
        XCTAssertEqual(MenuBarIconState.derive(notReady: false, restoring: true), .restoring)
        XCTAssertEqual(MenuBarIconState.derive(notReady: true, restoring: false), .notReady)
        XCTAssertEqual(MenuBarIconState.derive(notReady: true, restoring: true), .notReady)
    }

    /// Each animation frame lasts 0.6s.
    func testRestoringFrameIntervalIsPointSix() {
        XCTAssertEqual(MenuBarIconAnimator.restoringFrameInterval, 0.6)
    }

    // MARK: Animation timer

    /// Initially display idle immediately without a timer.
    func testStartsIdleWithoutTimer() {
        let animator = makeAnimator()
        XCTAssertEqual(animator.state, .idle)
        XCTAssertEqual(displayed, [.idle])
        XCTAssertTrue(timers.isEmpty)
    }

    /// Restoration immediately displays its frame, starts a 0.6s timer, and alternates with idle.
    func testRestoringAlternatesEveryTick() throws {
        let animator = makeAnimator()
        animator.setRestoring(true)
        XCTAssertEqual(animator.state, .restoring)
        XCTAssertEqual(displayed.last, .restoring)
        let timer = try XCTUnwrap(liveTimers.first)
        XCTAssertEqual(liveTimers.count, 1)
        XCTAssertEqual(timer.interval, 0.6)

        timer.tick()
        XCTAssertEqual(animator.frame, .idle)
        timer.tick()
        XCTAssertEqual(animator.frame, .restoring)
        timer.tick()
        XCTAssertEqual(displayed, [.idle, .restoring, .idle, .restoring, .idle])
    }

    /// Completion immediately invalidates the timer and displays idle, regardless of the current animation frame.
    func testRestoreEndStopsTimerAndReturnsToIdleImmediately() throws {
        for ticks in 0 ... 1 {
            timers = []
            displayed = []
            let animator = makeAnimator()
            animator.setRestoring(true)
            let timer = try XCTUnwrap(timers.first)
            for _ in 0 ..< ticks { timer.tick() }

            animator.setRestoring(false)
            XCTAssertTrue(timer.isInvalidated, "ticks=\(ticks)")
            XCTAssertEqual(animator.state, .idle)
            XCTAssertEqual(animator.frame, .idle)
            XCTAssertEqual(displayed.last, .idle)

            // A queued tick after invalidation must not change the frame.
            let count = displayed.count
            timer.tick()
            XCTAssertEqual(displayed.count, count, "ticks=\(ticks)")
            XCTAssertEqual(animator.frame, .idle)
        }
    }

    /// Repeated restoring input neither restarts the timer nor displays duplicate frames.
    func testRepeatedRestoringIsIdempotent() {
        let animator = makeAnimator()
        animator.setRestoring(true)
        animator.setRestoring(true)
        XCTAssertEqual(timers.count, 1)
        XCTAssertEqual(displayed, [.idle, .restoring])
        animator.setRestoring(false)
        animator.setRestoring(false)
        XCTAssertEqual(displayed, [.idle, .restoring, .idle])
    }

    // MARK: Not Ready

    /// Not Ready displays its badge without a timer; readiness recovery displays idle.
    func testNotReadyShowsBadgeWithoutTimer() {
        let animator = makeAnimator()
        animator.setNotReady(true)
        XCTAssertEqual(animator.state, .notReady)
        XCTAssertEqual(displayed.last, .notReady)
        XCTAssertTrue(timers.isEmpty)
        animator.setNotReady(false)
        XCTAssertEqual(displayed, [.idle, .notReady, .idle])
    }

    /// Not Ready interrupts animation; clearing it resumes any active restore, and finishing restores idle.
    func testNotReadyWinsOverRestoring() throws {
        let animator = makeAnimator()
        animator.setRestoring(true)
        let first = try XCTUnwrap(timers.first)
        animator.setNotReady(true)
        XCTAssertTrue(first.isInvalidated)
        XCTAssertEqual(animator.state, .notReady)
        XCTAssertEqual(displayed.last, .notReady)

        animator.setNotReady(false)
        XCTAssertEqual(animator.state, .restoring)
        XCTAssertEqual(displayed.last, .restoring)
        XCTAssertEqual(liveTimers.count, 1)

        animator.setRestoring(false)
        XCTAssertTrue(liveTimers.isEmpty)
        XCTAssertEqual(displayed.last, .idle)
    }

    /// Starting restoration while Not Ready keeps the badge and creates no timer.
    func testRestoringWhileNotReadyKeepsBadge() {
        let animator = makeAnimator()
        animator.setNotReady(true)
        animator.setRestoring(true)
        XCTAssertEqual(animator.state, .notReady)
        XCTAssertEqual(displayed, [.idle, .notReady])
        XCTAssertTrue(timers.isEmpty)
    }
}
