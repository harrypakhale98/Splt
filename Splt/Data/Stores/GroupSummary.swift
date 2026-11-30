import Foundation
import SpltCore

/// A group row, ready to show.
struct GroupSummary: Hashable, Sendable, Identifiable {
    var group: SplitGroup
    var memberCount: Int
    /// Your net balance, one amount per currency. Positive means the group owes you.
    var myBalance: [Money]
    /// When money last moved in the group: its newest expense or payment date, or, in a group with
    /// neither yet, its newest activity. An old trip imported today counts from the trip, not the import.
    var lastEntryDate: Date?
    /// True when your net is even but the group settles pair by pair and you still owe or are owed.
    var hasPairDebts = false
    /// What you are owed (positive) and owe (negative) as the group settles, as its hero counts it:
    /// pair by pair when it does not simplify debts. The Groups tab totals add these up.
    var settlingAmounts: [Money] = []

    var id: GroupID { group.id }
    var isSettled: Bool { myBalance.isEmpty && !hasPairDebts }
}
