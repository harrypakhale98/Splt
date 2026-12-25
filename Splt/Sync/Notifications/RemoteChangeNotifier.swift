import Foundation
import SpltCore
import UIKit

/// Shows a friendly local notification when a change from another person arrives while the app is
/// in the background, and keeps the number on the app icon up to date. It reads the activity
/// entries that sync delivered, so no server is involved.
@MainActor
final class RemoteChangeNotifier {
    private let poster: any LocalNotificationPosting
    private let isEnabled: @MainActor () -> Bool
    private let isInBackground: @MainActor () -> Bool
    private let now: @MainActor () -> Date
    private let leftGroups: LeftGroupsStore
    private let iconBadge: AppIconBadge

    init(
        poster: any LocalNotificationPosting = SystemNotificationPoster(),
        isEnabled: @escaping @MainActor () -> Bool = {
            UserDefaults.standard.bool(forKey: Preferences.Key.notificationsEnabled)
        },
        isInBackground: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState != .active },
        now: @escaping @MainActor () -> Date = { Date() },
        leftGroups: LeftGroupsStore = LeftGroupsStore(),
        iconBadge: AppIconBadge = AppIconBadge()
    ) {
        self.poster = poster
        self.isEnabled = isEnabled
        self.isInBackground = isInBackground
        self.now = now
        self.leftGroups = leftGroups
        self.iconBadge = iconBadge
    }

    func notify(for report: ApplyReport, services: DataServices?) {
        // An expense taken back in To Split takes its rows off every phone and writes no "deleted" row, so
        // nothing later explains a message already shown about it. That message goes with the row.
        let takenBack = report.removedActivity.filter { $0.kind.map(Self.expenseStory.contains) ?? false }
        if !takenBack.isEmpty {
            poster.withdraw(identifiers: takenBack.map { ChangeMessages.identifier(forRecordName: $0.recordName) })
        }
        guard let services, isEnabled(), isInBackground() else { return }
        // a group you left can keep syncing until leaving its share goes through, but it is no longer yours to hear about
        let activities = report.inserted.filter { payload in
            payload.recordType == .activity
                && !(payload.fields.uuid("groupID").map { leftGroups.contains(GroupID(rawValue: $0)) } ?? false)
        }
        // a row that was taken away changes the unread count as much as one that arrived
        guard !activities.isEmpty || !report.removedActivity.isEmpty else { return }
        // the Activity tab isn't on screen to update the icon, so the number is set here
        let unread = (try? services.activity.unreadCount()) ?? 0
        let iconBadge = iconBadge
        Task { await iconBadge.show(unread: unread) }
        guard !activities.isEmpty else { return }
        let names = ChangeMessages.Names(
            me: try? services.people.me()?.id,
            person: { (try? services.people.person(id: $0))?.name },
            // a friend's direct group is named after them, so it is left out, as Activity does
            group: { id in
                guard let group = try? services.groups.group(id: id), group.kind != .friend else { return nil }
                return group.name
            },
            details: { try? services.groups.group(id: $0) }
        )
        let contents = ChangeMessages.contents(for: activities, names: names, now: now())
        guard !contents.isEmpty else { return }
        Task {
            guard await poster.isAuthorized() else { return }
            for content in contents {
                await poster.post(content)
            }
        }
    }

    /// The rows that tell an expense's own story, which taking it back deletes for everyone.
    private static let expenseStory: Set<ActivityKind> = [.expenseAdded, .expenseEdited, .expenseDeleted, .expenseRestored]

    /// Call when the person turns notifications on in Settings.
    func requestAuthorization() async -> Bool {
        await poster.requestAuthorization()
    }
}
