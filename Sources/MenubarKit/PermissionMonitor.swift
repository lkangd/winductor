import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// Permission monitoring (ticket 18, spec §4.6/§8.3/§8.4).
// Poll the two required permissions every 2s and publish changes (spec §8.3).
// If readable window titles become entirely empty at runtime, require reconfirmation and return to Not Ready (spec §8.4).
// All probes are injectable; defaults only inspect status and never prompt for Accessibility.

public final class PermissionMonitor {
    // MARK: Model

    /// Two required permissions in guide order (spec §4.6).
    public enum Kind: String, CaseIterable, Sendable {
        case accessibility   // Accessibility.
        case screenCapture   // Screen and system audio recording.
    }

    /// Current permission status, refreshed by checkNow.
    public struct Status: Equatable {
        public let accessibilityGranted: Bool
        /// Current CGPreflightScreenCaptureAccess result.
        public let screenCaptureGranted: Bool
        /// Readable titles becoming empty require reconfirmation; clear only when titles and preflight recover.
        public let screenCaptureNeedsReconfirm: Bool

        /// Screen capture is effectively granted only when preflight succeeds and no reconfirmation is pending; shared by General and the guide.
        public var screenCaptureEffectivelyGranted: Bool {
            screenCaptureGranted && !screenCaptureNeedsReconfirm
        }

        /// Ready requires both permissions and no reconfirmation signal (spec §4.6).
        public var isReady: Bool {
            accessibilityGranted && screenCaptureEffectivelyGranted
        }

        /// Missing permissions in guide order: Accessibility, then Screen Recording.
        public var missing: [Kind] {
            var out: [Kind] = []
            if !accessibilityGranted { out.append(.accessibility) }
            if !screenCaptureEffectivelyGranted { out.append(.screenCapture) }
            return out
        }
    }

    /// Read-only probe for one permission.
    public typealias Probe = () -> Bool
    /// Window-title sample for reconfirmation detection; nil means unreadable.
    public typealias TitleSampler = () -> [String?]

    // MARK: Constants and defaults

    /// Polling interval (spec §8.3).
    public static let pollInterval: TimeInterval = 2.0

    // MARK: State

    private let lock = NSLock()
    private var currentStatus: Status
    private let accessibilityProbe: Probe
    private let screenCaptureProbe: Probe
    private let titleSampler: TitleSampler
    private let pollInterval: TimeInterval
    /// Whether the previous sample contained readable titles; nil means no sample yet.
    private var previousTitlesReadable: Bool?
    private var pollTimer: DispatchSourceTimer?
    /// Always deliver the first probe, even if equal to the sentinel, so UI wiring establishes its baseline.
    private var hasNotifiedBaseline = false

    /// Current status, read on the main thread and refreshed by checkNow.
    public var status: Status {
        lock.lock(); defer { lock.unlock() }
        return currentStatus
    }

    /// Synchronous callback on checkNow's caller thread; start dispatches timer probes to the main thread.
    /// Always notify on the first probe, then only when state changes.
    public var onStatusChange: ((Status) -> Void)?
    /// Additional observers, such as General status dots, run after onStatusChange on the same thread.
    private var statusObservers: [(Status) -> Void] = []

    /// Append without replacing gate wiring; observers live as long as the monitor.
    public func addStatusObserver(_ observer: @escaping (Status) -> Void) {
        statusObservers.append(observer)
    }

    // Public initializer defaults are inlined so callers can access them.
    // Accessibility uses AXIsProcessTrustedWithOptions without prompting (spec §4.6).
    // Screen capture uses CGPreflightScreenCaptureAccess; title sampling uses CGWindowListCopyWindowInfo(.optionAll).
    public init(accessibilityProbe: @escaping Probe = {
                    AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary)
                },
                screenCaptureProbe: @escaping Probe = {
                    CGPreflightScreenCaptureAccess()
                },
                titleSampler: @escaping TitleSampler = {
                    let raw = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
                    return raw.map { $0[kCGWindowName as String] as? String }
                },
                pollInterval: TimeInterval = PermissionMonitor.pollInterval) {
        self.accessibilityProbe = accessibilityProbe
        self.screenCaptureProbe = screenCaptureProbe
        self.titleSampler = titleSampler
        self.pollInterval = pollInterval
        // The initial sentinel is Not Ready so every gate remains closed before the first probe.
        // start() immediately replaces it with the actual status.
        self.currentStatus = Status(accessibilityGranted: false, screenCaptureGranted: false,
                                    screenCaptureNeedsReconfirm: false)
    }

    deinit { stop() }

    // MARK: Lifecycle

    /// Probe immediately, then every 2s on the main thread for UI consumers.
    public func start() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "winductor.permission-monitor.poll"))
        timer.schedule(deadline: .now() + pollInterval, repeating: pollInterval, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in
            DispatchQueue.main.async { self?.checkNow() }
        }
        timer.resume()
        pollTimer = timer
        checkNow()
    }

    public func stop() {
        pollTimer?.cancel()
        pollTimer = nil
    }

    // MARK: Probing

    /// Probe once and synchronously notify changes; tests and the timer use this entry point.
    @discardableResult
    public func checkNow() -> Status {
        let accessibilityGranted = accessibilityProbe()
        let screenCaptureGranted = screenCaptureProbe()
        // Previously readable titles becoming empty while windows still exist invalidate matching keys and return to Not Ready.
        let titles = titleSampler()
        let titlesReadable = titles.contains { !($0 ?? "").isEmpty }
        let lapseDetected = (previousTitlesReadable == true) && !titles.isEmpty && !titlesReadable
        previousTitlesReadable = titlesReadable

        lock.lock()
        let old = currentStatus
        var needsReconfirm = old.screenCaptureNeedsReconfirm || lapseDetected
        if needsReconfirm, screenCaptureGranted, titlesReadable {
            needsReconfirm = false  // Preflight and readable titles both recovered, so clear the reconfirmation signal.
        }
        let new = Status(accessibilityGranted: accessibilityGranted,
                         screenCaptureGranted: screenCaptureGranted,
                         screenCaptureNeedsReconfirm: needsReconfirm)
        currentStatus = new
        lock.unlock()

        if new != old || !hasNotifiedBaseline {
            hasNotifiedBaseline = true
            onStatusChange?(new)
            statusObservers.forEach { $0(new) }
        }
        return new
    }
}
