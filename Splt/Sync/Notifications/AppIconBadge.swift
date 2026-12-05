import Foundation
import UserNotifications

/// The number on the app icon. It is the unread count from Activity, and it is cleared while
/// notifications are off in Account.
@MainActor
struct AppIconBadge {
    var isEnabled: @MainActor () -> Bool = {
        UserDefaults.standard.bool(forKey: Preferences.Key.notificationsEnabled)
    }
    /// Sets the number iOS shows. Without badge permission iOS shows nothing, which is fine.
    var apply: @MainActor (Int) async -> Void = { count in
        try? await UNUserNotificationCenter.current().setBadgeCount(count)
    }

    /// What the icon shows for this many unread events.
    func number(forUnread unread: Int) -> Int {
        isEnabled() ? max(unread, 0) : 0
    }

    func show(unread: Int) async {
        await apply(number(forUnread: unread))
    }
}
