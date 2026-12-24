import Dispatch
import UserNotifications

/// Takes notifications back. Asking the notification center to remove one holds up the thread until iOS's
/// notification service answers, which would freeze the app on the main thread. Removals take their turn
/// on a queue of their own instead, so they also land in the order they were asked for.
struct NotificationRemovals: Sendable {
    /// The one everything in the app goes through.
    static let shared = NotificationRemovals()

    private let queue = DispatchQueue(label: "splt.notifications.removals", qos: .userInitiated)
    var removePending: @Sendable ([String]) -> Void = {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: $0)
    }
    var removeDelivered: @Sendable ([String]) -> Void = {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: $0)
    }

    init() {}

    init(removePending: @escaping @Sendable ([String]) -> Void, removeDelivered: @escaping @Sendable ([String]) -> Void) {
        self.removePending = removePending
        self.removeDelivered = removeDelivered
    }

    /// Asks for the removal and returns at once.
    func start(pending: [String] = [], delivered: [String] = []) {
        queue.async { remove(pending: pending, delivered: delivered) }
    }

    /// Returns once the removal is done, for work that depends on it.
    func finish(pending: [String] = [], delivered: [String] = []) async {
        await withCheckedContinuation { continuation in
            queue.async {
                remove(pending: pending, delivered: delivered)
                continuation.resume()
            }
        }
    }

    private func remove(pending: [String], delivered: [String]) {
        if !pending.isEmpty { removePending(pending) }
        if !delivered.isEmpty { removeDelivered(delivered) }
    }
}
