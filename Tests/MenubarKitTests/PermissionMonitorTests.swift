import XCTest
@testable import MenubarKit

// Permission monitor state machine (ticket 18, spec §4.6/§8.3).
// Seam: checkNow with injectable probes.
// Ready requires both Accessibility and Screen Recording (spec §4.6).
// Missing items retain guide order; callbacks report state changes on the 2s polling path (spec §8.3).
final class PermissionMonitorTests: XCTestCase {
    private var accessibilityGranted = false
    private var screenCaptureGranted = false
    private var windowTitles: [String?] = []
    private var statusChanges: [PermissionMonitor.Status] = []

    private func makeMonitor() -> PermissionMonitor {
        let monitor = PermissionMonitor(
            accessibilityProbe: { [unowned self] in self.accessibilityGranted },
            screenCaptureProbe: { [unowned self] in self.screenCaptureGranted },
            titleSampler: { [unowned self] in self.windowTitles }
        )
        monitor.onStatusChange = { [unowned self] status in self.statusChanges.append(status) }
        return monitor
    }

    /// Both missing means Not Ready, with Accessibility before Screen Recording.
    func testBothMissingIsNotReadyWithMissingInGuideOrder() {
        accessibilityGranted = false
        screenCaptureGranted = false
        let status = makeMonitor().checkNow()
        XCTAssertFalse(status.isReady)
        XCTAssertEqual(status.missing, [.accessibility, .screenCapture])
    }

    /// Only missing Accessibility appears in the missing list.
    func testAccessibilityMissingAlone() {
        accessibilityGranted = false
        screenCaptureGranted = true
        let status = makeMonitor().checkNow()
        XCTAssertFalse(status.isReady)
        XCTAssertEqual(status.missing, [.accessibility])
    }

    /// Effective capture permission requires preflight success without reconfirmation, shared by General and guide rows.
    func testScreenCaptureEffectivelyGrantedExcludesReconfirm() {
        func status(_ granted: Bool, reconfirm: Bool) -> PermissionMonitor.Status {
            PermissionMonitor.Status(accessibilityGranted: true, screenCaptureGranted: granted,
                                     screenCaptureNeedsReconfirm: reconfirm)
        }
        XCTAssertTrue(status(true, reconfirm: false).screenCaptureEffectivelyGranted)
        XCTAssertFalse(status(true, reconfirm: true).screenCaptureEffectivelyGranted)
        XCTAssertFalse(status(false, reconfirm: false).screenCaptureEffectivelyGranted)
    }

    /// Only missing Screen Recording appears in the missing list.
    func testScreenCaptureMissingAlone() {
        accessibilityGranted = true
        screenCaptureGranted = false
        let status = makeMonitor().checkNow()
        XCTAssertFalse(status.isReady)
        XCTAssertEqual(status.missing, [.screenCapture])
    }

    /// Granting both transitions to ready and emits one change callback.
    func testBothGrantedBecomesReadyAndFiresChangeCallback() {
        accessibilityGranted = false
        screenCaptureGranted = false
        let monitor = makeMonitor()
        let initial = monitor.checkNow()
        XCTAssertFalse(initial.isReady)
        XCTAssertEqual(statusChanges.count, 1, "The first probe must notify once to establish the baseline")

        accessibilityGranted = true
        screenCaptureGranted = true
        let ready = monitor.checkNow()
        XCTAssertTrue(ready.isReady)
        XCTAssertEqual(statusChanges.count, 2)
        XCTAssertEqual(statusChanges.last, ready)
        XCTAssertEqual(monitor.status, ready)
    }

    /// Additional General observers receive the same state without replacing the readiness gate callback.
    func testAddedStatusObserverFiresAlongsideCallback() {
        var observed: [PermissionMonitor.Status] = []
        let monitor = makeMonitor()
        monitor.addStatusObserver { observed.append($0) }

        _ = monitor.checkNow()
        accessibilityGranted = true
        screenCaptureGranted = true
        _ = monitor.checkNow()
        _ = monitor.checkNow()

        XCTAssertEqual(observed, statusChanges)
        XCTAssertEqual(observed.map(\.isReady), [false, true])
    }

    /// Unchanged status does not repeat callbacks, preserving polling idempotence.
    func testUnchangedStatusDoesNotFireCallbackAgain() {
        accessibilityGranted = true
        screenCaptureGranted = true
        let monitor = makeMonitor()
        _ = monitor.checkNow()
        _ = monitor.checkNow()
        XCTAssertEqual(statusChanges.count, 1)
    }

    // MARK: Screen Recording reconfirmation compares previously readable titles with current empty titles (spec §8.4).

    /// Runtime title loss produces Not Ready, reconfirmation, and one callback.
    func testRuntimeTitleLossDemotesToReconfirmNotReady() {
        accessibilityGranted = true
        screenCaptureGranted = true
        windowTitles = ["邮件", "终端"]
        let monitor = makeMonitor()
        XCTAssertTrue(monitor.checkNow().isReady)
        statusChanges.removeAll()

        windowTitles = [nil, nil]
        let status = monitor.checkNow()
        XCTAssertFalse(status.isReady)
        XCTAssertTrue(status.screenCaptureNeedsReconfirm)
        XCTAssertEqual(status.missing, [.screenCapture])
        XCTAssertEqual(statusChanges, [status])
    }

    /// An empty first sample has no readable baseline; initial readiness comes from permission probes.
    func testFirstSampleAllEmptyDoesNotLapse() {
        accessibilityGranted = true
        screenCaptureGranted = true
        windowTitles = [nil, nil]
        let status = makeMonitor().checkNow()
        XCTAssertTrue(status.isReady)
        XCTAssertFalse(status.screenCaptureNeedsReconfirm)
    }

    /// Readable titles plus successful preflight clear reconfirmation and restore readiness.
    func testReconfirmClearsWhenTitlesReadableAndPreflightTrue() {
        accessibilityGranted = true
        screenCaptureGranted = true
        windowTitles = ["邮件"]
        let monitor = makeMonitor()
        _ = monitor.checkNow()
        windowTitles = [nil]
        XCTAssertFalse(monitor.checkNow().isReady)

        windowTitles = ["邮件"]
        let status = monitor.checkNow()
        XCTAssertTrue(status.isReady)
        XCTAssertFalse(status.screenCaptureNeedsReconfirm)
    }

    /// Preflight failure after TCC revocation must not clear an existing reconfirmation signal.
    func testStaysReconfirmWhileTitlesUnreadableEvenIfPreflightFlipsFalse() {
        accessibilityGranted = true
        screenCaptureGranted = true
        windowTitles = ["邮件"]
        let monitor = makeMonitor()
        _ = monitor.checkNow()
        windowTitles = [nil]
        _ = monitor.checkNow()

        screenCaptureGranted = false
        let status = monitor.checkNow()
        XCTAssertFalse(status.isReady)
        XCTAssertTrue(status.screenCaptureNeedsReconfirm)
    }
}
