import Foundation
import UserNotifications

// System notifications for restore completion (spec §8.5) and two-stage Undo (§8.6).
// Production uses UNUserNotificationCenter behind SystemNotifying; tests inject a fake.
// Request alert authorization before first delivery; denial stays silent and never blocks Restore or Undo.

public final class UserNotificationPoster: SystemNotifying {
    private let center: UNUserNotificationCenter
    private let lock = NSLock()
    private var authorizationRequested = false

    public init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    public func deliver(title: String, body: String) {
        requestAuthorizationIfNeeded()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        center.add(request)
    }

    /// Request authorization only once. Notifications supplement presentation; denial or delivery failure does not change restore semantics.
    private func requestAuthorizationIfNeeded() {
        lock.lock()
        let first = !authorizationRequested
        authorizationRequested = true
        lock.unlock()
        guard first else { return }
        center.requestAuthorization(options: [.alert]) { _, _ in }
    }
}
