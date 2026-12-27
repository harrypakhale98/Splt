import Foundation
import SpltCore

@MainActor
protocol ExpenseRepository {
    /// Newest first.
    func expenses(in group: GroupID, includeDeleted: Bool) throws -> [Expense]
    /// Expenses in any group where both you and the friend take part, newest first.
    func sharedExpenses(with friend: PersonID) throws -> [Expense]
    /// Expenses in any of these groups dated inside the window, in no particular order. Reads only that window.
    func expenses(in groups: Set<GroupID>, dated window: Range<Date>) throws -> [Expense]
    /// How many live expenses the group stores, readable or not. More than `expenses(in:)` returns means some
    /// came from a newer version of Splt and can't be read here, so they are left out of balances.
    func storedCount(in group: GroupID) throws -> Int
    func expense(id: ExpenseID) throws -> Expense?
    /// The expenses with these ids, deleted ones too, in one query. Ones this version can't read are left out.
    func expenses(ids: Set<ExpenseID>) throws -> [Expense]
    /// The deleted expenses among these ids, in one query that reads no live ones. Ones this version can't read
    /// are left out.
    func deletedExpenses(ids: Set<ExpenseID>) throws -> [Expense]
    func details(id: ExpenseID) throws -> ExpenseDetails?
    /// When each of these expenses was added, in one query. Ids of no expense are left out.
    func dateAdded(ids: Set<ExpenseID>) throws -> [ExpenseID: Date]

    /// Validates the expense, stores it and writes an activity entry.
    func add(_ expense: Expense, extras: ExpenseExtras) throws
    /// Stores the edit, appends to the edit history and writes an activity entry.
    /// Pass nil extras to leave the receipt, location and recurrence as they are. Does nothing if nothing changed.
    /// `editID` names the activity entry. An edit every device makes alike passes the same id on each,
    /// so they write one entry. It is not written again when it is already here.
    func update(_ expense: Expense, extras: ExpenseExtras?, editID: UUID?) throws
    /// The activity entries of the expense's edits, oldest first, in whichever group they were made.
    func edits(of id: ExpenseID) throws -> [ActivityEntry]
    /// Soft deletes the expense. It leaves balances but stays in history.
    func delete(id: ExpenseID) throws
    /// Undoes `delete`.
    func restore(id: ExpenseID) throws
    /// Takes back an expense added by mistake a moment ago, as Undo in To Split does. It is soft deleted like
    /// any other, but it leaves no trace in Activity: the rows that told of it are deleted for everyone, and no
    /// row says it was deleted. Does nothing to an expense that is deleted already.
    func takeBack(id: ExpenseID) throws

    /// Live expenses in the same group with the same amount and a similar title within a few days of `expense`.
    /// Use it to warn before saving something that looks like a duplicate.
    func duplicates(of expense: Expense, withinDays days: Int) throws -> [Expense]
}

extension ExpenseRepository {
    func expenses(in group: GroupID) throws -> [Expense] {
        try expenses(in: group, includeDeleted: false)
    }

    func add(_ expense: Expense) throws {
        try add(expense, extras: ExpenseExtras())
    }

    func update(_ expense: Expense) throws {
        try update(expense, extras: nil)
    }

    func update(_ expense: Expense, extras: ExpenseExtras?) throws {
        try update(expense, extras: extras, editID: nil)
    }

    func duplicates(of expense: Expense) throws -> [Expense] {
        try duplicates(of: expense, withinDays: 3)
    }
}
