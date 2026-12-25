import SpltCore

/// Why a repository call could not be completed.
enum DataError: Error, Equatable, Sendable {
    case notFound(String)
    case invalidExpense(ExpenseError)
    case invalidPayment(PaymentError)
    /// A stored blob could not be decoded, for example data written by a newer app version.
    case corruptRecord(String)
    case memberStillHasBalance(PersonID)
    /// A recurring expense, named here, would keep charging the person after they left the group.
    case memberOnRecurringExpense(String)
    /// A person can't be deleted while a group, expense, payment or reminder still names them.
    case personInUse(PersonID)
    /// Every expense and payment belongs to a group; friends without a shared group use a hidden friend group.
    case missingGroup
    case alreadyExists(String)
    case unreadableCSV(String)
    /// Picks for someone on Splt that this phone must not save: they have the group, or may have, and pick
    /// in the app, or the expense is someone else's and a claim written here would be refused by every
    /// other phone (`PickSaving`).
    case picksNotYoursToSave(PersonID)
    /// Picks that could not be put into the split: an item is gone, or the person is not in the expense.
    case picksNotApplied(PersonID)
}
