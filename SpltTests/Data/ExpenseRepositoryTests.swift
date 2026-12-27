import Foundation
import SpltCore
import SwiftData
import Testing
@testable import Splt

@MainActor
@Suite("Expense repository")
struct ExpenseRepositoryTests {
    @Test func addsAndReadsAnExpenseWithItsExtras() throws {
        let fixture = try Fixture()
        let expense = fixture.expense("Pizza")
        let extras = ExpenseExtras(
            receiptFileName: "pizza.jpg", location: ExpenseLocation(name: "Luigi's", latitude: 40.7, longitude: -74)
        )
        try fixture.services.expenses.add(expense, extras: extras)
        #expect(try fixture.services.expenses.expense(id: expense.id) == expense)
        let details = try #require(try fixture.services.expenses.details(id: expense.id))
        #expect(details.extras == extras)
        #expect(details.createdBy == fixture.me.id)
        #expect(details.history.isEmpty)
    }

    @Test func listsNewestFirst() throws {
        let fixture = try Fixture()
        let old = try fixture.addExpense("Old", date: fixture.clock.start)
        let new = try fixture.addExpense("New", date: fixture.clock.start.addingTimeInterval(86_400))
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).map(\.id) == [new.id, old.id])
    }

    @Test func rejectsAnInvalidExpense() throws {
        let fixture = try Fixture()
        var bad = fixture.expense()
        bad.payers = [fixture.me.id: usdAmount(100)]
        #expect(throws: DataError.invalidExpense(.payersDoNotMatchTotal(expected: usdAmount(3000), actual: usdAmount(100)))) {
            try fixture.services.expenses.add(bad)
        }
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).isEmpty)
    }

    @Test func rejectsExpensesWithoutAGroupOrInAnUnknownOne() throws {
        let fixture = try Fixture()
        var loose = fixture.expense()
        loose.groupID = nil
        #expect(throws: DataError.missingGroup) { try fixture.services.expenses.add(loose) }
        var stray = fixture.expense()
        stray.groupID = GroupID()
        #expect(throws: DataError.self) { try fixture.services.expenses.add(stray) }
    }

    @Test func rejectsTheSameIDTwice() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        #expect(throws: DataError.alreadyExists("expense \(expense.id)")) { try fixture.services.expenses.add(expense) }
    }

    @Test func addingWritesAnActivityEntryForTheCurrentUser() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense("Pizza")
        let entry = try #require(try fixture.services.activity.entries(in: fixture.group.id, limit: 1).first)
        #expect(entry.actorID == fixture.me.id)
        #expect(entry.event == .expenseAdded(ExpenseReference(id: expense.id, title: "Pizza", amount: usdAmount(3000))))
    }

    @Test func editingStoresTheChangeLogsItAndKeepsHistory() throws {
        let fixture = try Fixture()
        var expense = try fixture.addExpense("Dinner", cents: 3000)
        expense.title = "Team dinner"
        expense.total = usdAmount(4500)
        expense.payers = [fixture.me.id: usdAmount(4500)]
        try fixture.services.expenses.update(expense)

        #expect(try fixture.services.expenses.expense(id: expense.id) == expense)
        let history = try #require(try fixture.services.expenses.details(id: expense.id)).history
        #expect(history.count == 1)
        #expect(history[0].changedFields == [.title, .total, .payers])
        #expect(history[0].previousTitle == "Dinner")
        #expect(history[0].previousTotal == usdAmount(3000))
        #expect(history[0].editor == fixture.me.id)
        let latest = try #require(try fixture.services.activity.entries(in: fixture.group.id, limit: 1).first)
        #expect(latest.event.kind == .expenseEdited)
    }

    @Test func savingWithoutChangesDoesNothing() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        let before = try fixture.services.activity.entries(in: fixture.group.id, limit: 50).count
        try fixture.services.expenses.update(expense)
        #expect(try fixture.services.activity.entries(in: fixture.group.id, limit: 50).count == before)
        #expect(try fixture.services.expenses.details(id: expense.id)?.history.isEmpty == true)
    }

    @Test func extrasChangeAloneIsAnEdit() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        try fixture.services.expenses.update(expense, extras: ExpenseExtras(receiptFileName: "r.jpg"))
        let details = try #require(try fixture.services.expenses.details(id: expense.id))
        #expect(details.extras.receiptFileName == "r.jpg")
        #expect(details.history.map(\.changedFields) == [[.receipt]])
    }

    @Test func nilExtrasLeaveTheExistingOnesAlone() throws {
        let fixture = try Fixture()
        var expense = fixture.expense()
        try fixture.services.expenses.add(expense, extras: ExpenseExtras(receiptFileName: "r.jpg"))
        expense.note = "with a note"
        try fixture.services.expenses.update(expense, extras: nil)
        #expect(try fixture.services.expenses.details(id: expense.id)?.extras.receiptFileName == "r.jpg")
    }

    @Test func editingChangesBalances() throws {
        let fixture = try Fixture()
        var expense = try fixture.addExpense(cents: 3000)
        expense.total = usdAmount(6000)
        expense.payers = [fixture.me.id: usdAmount(6000)]
        try fixture.services.expenses.update(expense)
        let balances = try fixture.services.groups.balances(for: fixture.group.id)
        #expect(balances.net(for: fixture.me.id) == [usdAmount(4000)])
    }

    @Test func editingAnUnknownOrDeletedExpenseThrows() throws {
        let fixture = try Fixture()
        #expect(throws: DataError.self) { try fixture.services.expenses.update(fixture.expense()) }
        let expense = try fixture.addExpense()
        try fixture.services.expenses.delete(id: expense.id)
        #expect(throws: DataError.self) { try fixture.services.expenses.update(expense) }
    }

    @Test func deleteIsSoftAndLogged() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        try fixture.services.expenses.delete(id: expense.id)
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).isEmpty)
        let all = try fixture.services.expenses.expenses(in: fixture.group.id, includeDeleted: true)
        #expect(all.count == 1)
        #expect(all[0].isDeleted)
        let latest = try #require(try fixture.services.activity.entries(in: fixture.group.id, limit: 1).first)
        #expect(latest.event.kind == .expenseDeleted)
    }

    @Test func deletingTwiceLogsOnce() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        try fixture.services.expenses.delete(id: expense.id)
        try fixture.services.expenses.delete(id: expense.id)
        let deletions = try fixture.services.activity.entries(in: fixture.group.id, limit: 50)
            .filter { $0.event.kind == .expenseDeleted }
        #expect(deletions.count == 1)
    }

    @Test func undoingADeleteBringsTheExpenseAndItsBalanceBack() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense(cents: 3000)
        try fixture.services.expenses.delete(id: expense.id)
        try fixture.services.expenses.restore(id: expense.id)
        let restored = try #require(try fixture.services.expenses.expense(id: expense.id))
        #expect(!restored.isDeleted)
        #expect(try fixture.services.groups.balances(for: fixture.group.id).net(for: fixture.me.id) == [usdAmount(2000)])
        let latest = try #require(try fixture.services.activity.entries(in: fixture.group.id, limit: 1).first)
        #expect(latest.event.kind == .expenseRestored)
    }

    @Test func anExpenseThatCannotBeReadStaysDeleted() throws {
        let fixture = try Fixture()
        let context = fixture.services.environment.context
        // as an expense saved by a newer version might look: a split this version doesn't understand
        let record = ExpenseRecord(
            groupID: fixture.group.id.rawValue, title: "From the future", totalMinorUnits: 500, currencyCode: "USD",
            date: fixture.clock.start, splitData: Data(#"{"futureSplit":{}}"#.utf8)
        )
        record.deletedAt = fixture.clock.start
        context.insert(record)
        try context.save()
        #expect(throws: (any Error).self) { try fixture.services.expenses.restore(id: ExpenseID(rawValue: record.id)) }
        // an unrelated save must not bring it back either
        try fixture.addExpense("Dinner")
        #expect(record.deletedAt != nil)
    }

    @Test func deleteAndRestoreAreTrackedForSyncAsSaves() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        let tracker = fixture.services.makeChangeTracker()
        let record = try #require(try ExpenseRecord.find(recordName: expense.id.description, in: fixture.services.container.mainContext))
        try tracker.markSynced(recordType: .expense, recordName: record.recordName, sentModifiedAt: .distantFuture, systemFields: Data([1]))
        try fixture.services.expenses.delete(id: expense.id)
        #expect(record.pendingOperation == .save)
        #expect(record.deletedAt != nil)
        let deletedAt = try #require(record.deletedAt)
        try fixture.services.expenses.restore(id: expense.id)
        #expect(record.deletedAt == nil)
        #expect(record.modifiedAt > deletedAt)
    }

    @Test func findsAnExpenseWithTheSameAmountTitleAndDay() throws {
        let fixture = try Fixture()
        let existing = try fixture.addExpense("Dinner at Luigi's", cents: 4200)
        let candidate = fixture.expense("dinner at luigi's", cents: 4200, date: fixture.clock.start.addingTimeInterval(3_600))
        #expect(try fixture.services.expenses.duplicates(of: candidate).map(\.id) == [existing.id])
    }

    @Test func similarTitlesMatchWhenOneContainsTheOther() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 4200)
        let candidate = fixture.expense("Dinner with the team", cents: 4200)
        #expect(try fixture.services.expenses.duplicates(of: candidate).count == 1)
    }

    @Test func differentAmountsTitlesOrFarApartDatesAreNotDuplicates() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 4200)
        #expect(try fixture.services.expenses.duplicates(of: fixture.expense("Dinner", cents: 4201)).isEmpty)
        #expect(try fixture.services.expenses.duplicates(of: fixture.expense("Taxi", cents: 4200)).isEmpty)
        let later = fixture.expense("Dinner", cents: 4200, date: fixture.clock.start.addingTimeInterval(10 * 86_400))
        #expect(try fixture.services.expenses.duplicates(of: later).isEmpty)
        #expect(try fixture.services.expenses.duplicates(of: later, withinDays: 14).count == 1)
    }

    @Test func anExpenseIsNotItsOwnDuplicateAndDeletedOnesAreIgnored() throws {
        let fixture = try Fixture()
        let first = try fixture.addExpense("Dinner", cents: 4200)
        #expect(try fixture.services.expenses.duplicates(of: first).isEmpty)
        let second = try fixture.addExpense("Dinner", cents: 4200)
        try fixture.services.expenses.delete(id: second.id)
        #expect(try fixture.services.expenses.duplicates(of: first).isEmpty)
    }

    @Test func duplicatesStayInsideTheirGroup() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 4200)
        var elsewhere = fixture.expense("Dinner", cents: 4200)
        elsewhere.groupID = GroupID()
        #expect(try fixture.services.expenses.duplicates(of: elsewhere).isEmpty)
    }

    // MARK: Taking back an expense added by mistake

    /// The live rows of the group that are about one expense.
    private func rows(about expense: ExpenseID, in fixture: Fixture) throws -> [ActivityKind] {
        try fixture.services.activity.entries(in: fixture.group.id, limit: 100).compactMap { entry in
            switch entry.event {
            case .expenseAdded(let reference), .expenseEdited(let reference), .expenseDeleted(let reference),
                 .expenseRestored(let reference):
                reference.id == expense ? entry.event.kind : nil
            default: nil
            }
        }
    }

    @Test func takingBackIsASoftDeleteThatLeavesNothingInActivity() throws {
        let fixture = try Fixture()
        let kept = try fixture.addExpense("Taxi", cents: 900)
        let expense = try fixture.addExpense("Trader Joe's", cents: 3000)
        #expect(try rows(about: expense.id, in: fixture) == [.expenseAdded])

        try fixture.services.expenses.takeBack(id: expense.id)
        // soft deleted, as the rule is: out of the balances, still in the store
        let all = try fixture.services.expenses.expenses(in: fixture.group.id, includeDeleted: true)
        #expect(all.first { $0.id == expense.id }?.isDeleted == true)
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).map(\.id) == [kept.id])
        #expect(try fixture.services.groups.balances(for: fixture.group.id).net(for: fixture.me.id) == [usdAmount(600)])
        // neither the "added" row nor a "deleted" one
        #expect(try rows(about: expense.id, in: fixture).isEmpty)
        // and nothing else was touched
        #expect(try rows(about: kept.id, in: fixture) == [.expenseAdded])
    }

    @Test func takingBackAlsoRemovesTheRowsOfChangesThatCameToNothing() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense("Trader Joe's")
        try fixture.services.expenses.delete(id: expense.id)
        try fixture.services.expenses.restore(id: expense.id)
        #expect(try rows(about: expense.id, in: fixture).count == 3)

        try fixture.services.expenses.takeBack(id: expense.id)
        #expect(try rows(about: expense.id, in: fixture).isEmpty)
    }

    @Test func takingBackAnExpenseDeletedAnotherWayKeepsWhatActivitySays() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense("Trader Joe's")
        try fixture.services.expenses.delete(id: expense.id)

        try fixture.services.expenses.takeBack(id: expense.id)
        #expect(Set(try rows(about: expense.id, in: fixture)) == [.expenseDeleted, .expenseAdded])
        #expect(try fixture.services.expenses.expense(id: expense.id)?.isDeleted == true)
        #expect(throws: DataError.self) { try fixture.services.expenses.takeBack(id: ExpenseID()) }
    }

    @Test func aRowThatReachedICloudIsDeletedThereAndOneThatDidNotIsDropped() throws {
        let fixture = try Fixture()
        let context = fixture.services.container.mainContext
        let tracker = fixture.services.makeChangeTracker()
        func addedRow(of expense: Expense) throws -> ActivityRecord {
            let marker = Data(expense.id.rawValue.uuidString.utf8)
            return try #require(try context.fetch(FetchDescriptor<ActivityRecord>()).first {
                $0.kindRaw == ActivityKind.expenseAdded.rawValue && $0.eventData.range(of: marker) != nil
            })
        }
        let sent = try fixture.addExpense("Sent")
        let sentRow = try addedRow(of: sent)
        try tracker.markSynced(
            recordType: .activity, recordName: sentRow.recordName, sentModifiedAt: .distantFuture, systemFields: Data([1])
        )
        let unsent = try fixture.addExpense("Unsent")
        let unsentName = try addedRow(of: unsent).recordName

        try fixture.services.expenses.takeBack(id: sent.id)
        try fixture.services.expenses.takeBack(id: unsent.id)
        // the delete is what takes the row off the other phones
        #expect(sentRow.deletedAt != nil)
        #expect(sentRow.pendingOperation == .delete)
        #expect(try ActivityRecord.find(recordName: unsentName, in: context) == nil)
        // both expenses go up as saves, deleted, so every phone drops them from its balances
        let pending = try tracker.pendingChanges()
        for expense in [sent, unsent] {
            #expect(pending.contains { $0.recordName == expense.id.description && $0.operation == .save })
        }
    }

    // MARK: Reading only what is deleted

    @Test func theDeletedOnlyQueryLeavesLiveExpensesUnread() throws {
        let fixture = try Fixture()
        let live = try fixture.addExpense("Live")
        let deleted = try fixture.addExpense("Deleted")
        let restored = try fixture.addExpense("Restored")
        try fixture.services.expenses.delete(id: deleted.id)
        try fixture.services.expenses.delete(id: restored.id)
        try fixture.services.expenses.restore(id: restored.id)
        let other = try fixture.addExpense("Deleted, not asked for")
        try fixture.services.expenses.delete(id: other.id)

        let asked: Set<ExpenseID> = [live.id, deleted.id, restored.id, ExpenseID()]
        let found = try fixture.services.expenses.deletedExpenses(ids: asked)
        #expect(found.map(\.id) == [deleted.id])
        #expect(found.first?.isDeleted == true)
        #expect(try fixture.services.expenses.deletedExpenses(ids: []).isEmpty)
        // the query that reads everything still does
        #expect(Set(try fixture.services.expenses.expenses(ids: asked).map(\.id)) == [live.id, deleted.id, restored.id])
    }

    @Test func whenExpensesWereAddedIsReadForSeveralAtOnce() throws {
        let fixture = try Fixture()
        let expenses = try ["First", "Second", "Third"].map { try fixture.addExpense($0) }
        let asked = Set(expenses.prefix(2).map(\.id) + [ExpenseID()])
        let added = try fixture.services.expenses.dateAdded(ids: asked)
        #expect(Set(added.keys) == Set(expenses.prefix(2).map(\.id)))
        for expense in expenses.prefix(2) {
            #expect(try added[expense.id] == fixture.services.expenses.details(id: expense.id)?.createdAt)
        }
        #expect(try fixture.services.expenses.dateAdded(ids: []).isEmpty)
    }

    @Test func sharedExpensesAreTheOnesYouAndAFriendBothTakePartIn() throws {
        let fixture = try Fixture()
        let both = try fixture.addExpense("With Sam", splitBetween: [fixture.me.id, fixture.sam.id])
        try fixture.addExpense("Without Sam", splitBetween: [fixture.me.id, fixture.priya.id])
        try fixture.addExpense("Sam and Priya only", paidBy: fixture.sam, splitBetween: [fixture.sam.id, fixture.priya.id])
        #expect(try fixture.services.expenses.sharedExpenses(with: fixture.sam.id).map(\.id) == [both.id])
    }

    @Test func aPastedMegabyteIsCutToFitACloudKitRecord() throws {
        let fixture = try Fixture()
        var expense = fixture.expense("Pizza")
        expense.title = String(repeating: "é", count: 1_000_000)
        expense.note = String(repeating: "é", count: 1_000_000)
        try fixture.services.expenses.add(expense)
        var edited = try #require(try fixture.services.expenses.expense(id: expense.id))
        #expect(edited.title.count < 1_000)
        edited.note = String(repeating: "é", count: 1_000_000)
        try fixture.services.expenses.update(edited, extras: nil)
        let saved = try #require(try fixture.services.expenses.expense(id: expense.id))
        #expect(saved.note.count < 20_000)

        let comment = ExpenseComment(
            groupID: fixture.group.id, expenseID: expense.id, authorID: fixture.me.id,
            text: String(repeating: "é", count: 1_000_000), createdAt: fixture.clock.start
        )
        try fixture.services.comments.add(comment)
        #expect(try fixture.services.comments.comments(on: expense.id).first?.text.count ?? .max < 20_000)
        let tracker = fixture.services.makeChangeTracker()
        for change in try tracker.pendingChanges() {
            let payload = try #require(try tracker.payload(recordType: change.recordType, recordName: change.recordName))
            let bytes = payload.fields.values.values.reduce(0) { total, value in
                switch value {
                case .string(let text): total + text.utf8.count
                case .data(let data): total + data.count
                default: total + 8
                }
            }
            #expect(bytes < 500_000)
        }
    }
}
