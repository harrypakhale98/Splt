import Foundation
import Observation
import SpltCore
import SwiftData

/// Friends with what each owes you, for the Friends tab.
@MainActor
@Observable
final class FriendsStore {
    private(set) var summaries: [FriendSummary] = []
    private(set) var totals = BalanceTotals.zero
    /// Expenses from a newer version of Splt in groups you are part of. The totals leave them out.
    private(set) var unreadableCount = 0

    @ObservationIgnored private let people: any PersonRepository
    @ObservationIgnored private var observer: ContainerChangeObserver?
    @ObservationIgnored private var refreshScheduled = false
    /// Scheduled reminders follow every refresh, so they keep up even while the Friends tab is closed.
    @ObservationIgnored private let reminders: ReminderSweeper?

    init(people: any PersonRepository, container: ModelContainer? = nil, reminders: ReminderSweeper? = nil) {
        self.people = people
        self.reminders = reminders ?? (container == nil ? nil : ReminderSweeper())
        if let container {
            observer = ContainerChangeObserver(container: container) { [weak self] in self?.scheduleRefresh() }
        }
        refresh()
    }

    /// Reads the friends again. A failed read keeps what was there.
    func refresh() {
        do {
            let balances = Dictionary(
                try people.friendBalances().map { ($0.friendID, $0) }, uniquingKeysWith: { first, _ in first }
            )
            let shared = try people.lastSharedDates()
            summaries = try people.friends().map { friend in
                let balance = balances[friend.id]
                return FriendSummary(
                    person: friend, balance: balance?.total ?? [], byGroup: balance?.byGroup ?? [],
                    lastSharedDate: shared[friend.id] ?? friend.createdAt
                )
            }
            // group by group, as each is settled: a friend who owes you in one group and is owed in another
            // has money both ways, even when the two cancel
            totals = BalanceTotals(amounts: summaries.flatMap { $0.byGroup.flatMap(\.amounts) })
            unreadableCount = try people.unreadableExpenseCount(sharedWith: nil)
            reminders?.update(summaries)
        } catch {}
    }

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        Task { @MainActor [weak self] in
            self?.refreshScheduled = false
            self?.refresh()
        }
    }
}
