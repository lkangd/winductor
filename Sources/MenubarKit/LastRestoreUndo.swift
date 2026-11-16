import Localization
import Foundation
import RestoreEngine

/// Undo execution boundary. Production uses RestoreEngine; tests replace execution and snapshot availability.
public protocol UndoPerforming: AnyObject {
    func canUndo() -> Bool
    func undo() throws -> UndoReport
}

extension RestoreEngine: UndoPerforming {}

/// Shared Undo service for three UI entry points: admission, background execution, notifications, and completion refresh. Availability is a live presentation hint, never cached or debounced; engine exclusivity remains unchanged.
public final class LastRestoreUndo {
    private let localization: Localization
    private let performer: UndoPerforming
    private let readiness: () -> Bool
    private let enqueue: (@escaping @Sendable () -> Void) -> Void
    private let notifier: SystemNotifying
    private let refresh: () -> Void

    public init(performer: UndoPerforming,
                readiness: @escaping () -> Bool,
                enqueue: @escaping (@escaping @Sendable () -> Void) -> Void = { work in
                    DispatchQueue(label: "winductor.restore", qos: .userInitiated).async(execute: work)
                },
                notifier: SystemNotifying,
                refresh: @escaping () -> Void,
                localization: Localization = L10n.current) {
        self.localization = localization
        self.performer = performer
        self.readiness = readiness
        self.enqueue = enqueue
        self.notifier = notifier
        self.refresh = refresh
    }

    /// Read synchronously on the main thread. Not Ready short-circuits before reading the Undo Snapshot.
    public func isAvailable() -> Bool {
        readiness() && performer.canUndo()
    }

    /// Stale menu callbacks and Restore notices recheck permissions without adding a canUndo gate, preserving execution failures. Called on the main thread; injected executors may run synchronously. Queued work does not retain this service.
    public func request() {
        guard readiness() else { return }
        enqueue { [weak self] in self?.performAndNotify() }
    }

    /// General-page actions recheck availability at click time, return silently if unavailable, then use the shared execution path.
    public func requestIfAvailable() {
        guard isAvailable() else { return }
        request()
    }

    private func performAndNotify() {
        // Permissions may change while queued; rejection here emits neither notification nor refresh.
        guard readiness() else { return }
        do {
            let report = try performer.undo()
            let title = localization.text("undo.complete", table: "Restore")
            if let instruction = report.twoStageNotificationText(localization: localization) {
                notifier.deliver(title: title, body: instruction)
            } else {
                let tally = localization.format("result.counts", table: "Restore",
                    localization.number(Double(report.okCount)), localization.number(Double(report.skipCount)),
                    localization.number(Double(report.failCount)))
                notifier.deliver(title: title, body: localization.format("undo.success", table: "Restore", tally))
            }
        } catch {
            let detail = (error as? RestoreEngineError)?.message(localization: localization) ?? String(describing: error)
            notifier.deliver(title: localization.text("undo.failed", table: "Restore"),
                             body: localization.format("undo.failure", table: "Restore", detail))
        }
        let work = { [refresh] in refresh() }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }
}
