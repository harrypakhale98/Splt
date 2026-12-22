import Foundation
import Observation
import SpltCore

/// The reminder you set for yourself about one friend, as the Remind sheet shows it.
@MainActor
@Observable
final class FriendReminderModel {
    /// When the reminder already set fires, or nil when none is waiting.
    private(set) var fireDate: Date?
    /// What came of the last attempt to set one here.
    private(set) var outcome: ReminderScheduler.Outcome?

    @ObservationIgnored private let friend: Person
    @ObservationIgnored private let scheduler: ReminderScheduler
    @ObservationIgnored private var isChanging = false
    /// Counts the changes made here, so a read that began before one can't put the old answer back.
    @ObservationIgnored private var changes = 0

    init(friend: Person, scheduler: ReminderScheduler = ReminderScheduler()) {
        self.friend = friend
        self.scheduler = scheduler
    }

    /// Reads what is waiting now. Call it as the sheet opens, when the app comes back, when what the friend
    /// owes changes, and once a reminder is due.
    func refresh() async {
        let before = changes
        let date = await scheduler.pendingDate(for: friend.id)
        let isAllowed = await scheduler.center.isAuthorized()
        guard before == changes else { return }
        // notifications were turned on in the Settings app since the last attempt
        if isAllowed, outcome == .notAllowed { outcome = nil }
        if fireDate != date { Motion.perform { fireDate = date } }
    }

    /// Sets the reminder, in place of the one already set. Nil when another change is still under way.
    func schedule(owed: [Money], after delay: ReminderDelay) async -> ReminderScheduler.Outcome? {
        guard !isChanging else { return nil }
        isChanging = true
        defer { isChanging = false }
        changes += 1
        let result = await scheduler.schedule(for: friend, owed: owed, after: delay)
        // one that couldn't be set leaves an earlier one as it was
        let date: Date? = if case .scheduled(let date) = result { date } else { await scheduler.pendingDate(for: friend.id) }
        changes += 1
        outcome = result
        Motion.perform { fireDate = date }
        return result
    }

    /// Cancels the reminder. False when another change is still under way.
    func cancel() async -> Bool {
        guard !isChanging else { return false }
        isChanging = true
        defer { isChanging = false }
        changes += 1
        await scheduler.cancel(for: friend.id)
        changes += 1
        outcome = nil
        Motion.perform { fireDate = nil }
        return true
    }
}
