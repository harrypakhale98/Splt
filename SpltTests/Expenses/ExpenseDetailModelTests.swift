import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Expense detail")
@MainActor
struct ExpenseDetailModelTests {
    private let us = Locale(identifier: "en_US")

    private func usd(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "USD") }

    @Test func listsPayersAndSharesByName() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense("Dinner", cents: 3000, paidBy: fixture.sam)
        let model = ExpenseDetailModel(expenseID: expense.id, services: fixture.services, locale: us)

        #expect(model.expense?.title == "Dinner")
        #expect(model.payerLines.map(\.name) == ["Sam"])
        #expect(model.shareLines.count == 3)
        #expect(model.shareLines.allSatisfy { $0.share == usd(1000) })
        #expect(model.shareLines.contains { $0.name == "You" })
        #expect(model.group?.name == "Flat")
    }

    @Test func theRecurringLineGoesWithTheRecurringExpense() async throws {
        let fixture = try Fixture()
        let rent = RecurringExpense(
            groupID: fixture.group.id, title: "Rent", total: usd(90_000),
            payers: [fixture.me.id: usd(90_000)], split: .equal(participants: fixture.everyone),
            rule: RecurrenceRule(frequency: .monthly, startDate: fixture.clock.start)
        )
        try fixture.services.recurring.add(rent)
        let made = try #require(try fixture.services.recurring.createDueExpenses(through: fixture.clock.start).first)
        let model = ExpenseDetailModel(expenseID: made.id, services: fixture.services, locale: us)
        #expect(model.isPartOfRecurring)

        // the open screen follows, and the expense itself stays
        try fixture.services.recurring.delete(id: rent.id)
        #expect(await eventually { !model.isPartOfRecurring })
        #expect(model.details?.extras.recurringExpenseID == rent.id)
        #expect(!ExpenseDetailModel(expenseID: made.id, services: fixture.services, locale: us).isPartOfRecurring)

        let dinner = try fixture.addExpense("Dinner")
        #expect(!ExpenseDetailModel(expenseID: dinner.id, services: fixture.services, locale: us).isPartOfRecurring)
    }

    @Test func shareLinesReadNaturallyForVoiceOver() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense("Dinner", cents: 3000)
        let model = ExpenseDetailModel(expenseID: expense.id, services: fixture.services, locale: us)
        let sam = try #require(model.shareLines.first { $0.name == "Sam" })
        #expect(sam.spokenText(locale: us) == "Sam owes $10.00")
    }

    @Test func itemizedSharesIncludeTheirBreakdown() throws {
        let fixture = try Fixture()
        let split = SplitDefinition.itemized(ItemizedSplit(
            items: [
                SplitItem(name: "Pizza", amount: usd(2000), assignees: [fixture.me.id]),
                SplitItem(name: "Beer", amount: usd(1000), assignees: [fixture.sam.id])
            ],
            tax: usd(300)
        ))
        let expense = Expense(
            groupID: fixture.group.id, title: "Night", total: usd(3300), date: fixture.clock.start,
            paidBy: fixture.me.id, split: split
        )
        try fixture.services.expenses.add(expense)
        let model = ExpenseDetailModel(expenseID: expense.id, services: fixture.services, locale: us)
        let mine = try #require(model.shareLines.first { $0.name == "You" })
        #expect(mine.breakdown?.items == usd(2000))
        let spoken = mine.spokenText(locale: us)
        #expect(spoken.hasPrefix("You owe $22.00"))
        #expect(spoken.contains("tax"))
    }

    /// Picking is for groups someone else can open. A friend on Splt who has not joined this group can't.
    @Test func picksAreOfferedOnceSomeoneElseHasJoinedTheGroup() throws {
        let fixture = try Fixture()
        var sam = fixture.sam
        sam.claimedByCloudUserID = "_sam"
        try fixture.services.people.update(sam)
        let split = SplitDefinition.itemized(ItemizedSplit(items: [
            SplitItem(name: "Pizza", amount: usd(2000), assignees: [fixture.me.id, fixture.sam.id])
        ]))
        let mine = Expense(
            groupID: fixture.group.id, title: "Night", total: usd(2000), date: fixture.clock.start,
            paidBy: fixture.me.id, split: split
        )
        try fixture.services.expenses.add(mine)
        let model = ExpenseDetailModel(expenseID: mine.id, services: fixture.services, locale: us)
        let status = fixture.services.memberStatus
        func publish(_ state: GroupShareState) { status.publish([fixture.group.id: state], unlisted: .unknown) }

        // this phone can't tell who has joined, so someone on iCloud counts, as before
        #expect(model.canPickItems)
        publish(.shared(accepted: AcceptedParticipants(["_owner", "_me"]), isOwner: false))
        #expect(model.canPickItems)
        // the owner's phone knows Sam hasn't joined, and nobody else is on Splt
        publish(.shared(accepted: AcceptedParticipants(["_me"]), isOwner: true))
        #expect(!model.canPickItems)
        publish(.notShared)
        #expect(!model.canPickItems)
        publish(.shared(accepted: AcceptedParticipants(["_me", "_sam"]), isOwner: true))
        #expect(model.canPickItems)

        // an expense someone else added came from their phone, whatever this one knows about the share
        let theirs = Expense(
            groupID: fixture.group.id, title: "Brunch", total: usd(2000), date: fixture.clock.start,
            paidBy: fixture.me.id, split: split
        )
        try SwiftDataExpenseRepository(fixture.services.environment).insertBatch([theirs], createdBy: fixture.priya.id)
        try fixture.services.environment.save()
        publish(.notShared)
        #expect(ExpenseDetailModel(expenseID: theirs.id, services: fixture.services, locale: us).canPickItems)
    }

    @Test func deleteCanBeUndone() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        let model = ExpenseDetailModel(expenseID: expense.id, services: fixture.services, locale: us)
        #expect(!model.isDeleted)
        #expect(!model.wasDeletedHere)

        model.delete()
        #expect(model.isDeleted)
        #expect(model.wasDeletedHere)
        // opened later, from Activity: what's gone is restored, there is nothing to undo
        let later = ExpenseDetailModel(expenseID: expense.id, services: fixture.services, locale: us)
        #expect(later.isDeleted && later.canRestore)
        #expect(!later.wasDeletedHere)
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).isEmpty)

        model.undoDelete()
        #expect(!model.isDeleted)
        #expect(!model.wasDeletedHere)
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).count == 1)
    }

    @Test func aDeleteElsewhereAfterARestoreElsewhereIsNotOneToUndoHere() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        let model = ExpenseDetailModel(expenseID: expense.id, services: fixture.services, locale: us)
        model.delete()
        #expect(model.wasDeletedHere)

        // someone brings it back from Activity while this screen is open, then someone deletes it again
        try fixture.services.expenses.restore(id: expense.id)
        model.reload()
        #expect(!model.wasDeletedHere)
        try fixture.services.expenses.delete(id: expense.id)
        model.reload()
        #expect(model.isDeleted)
        #expect(!model.wasDeletedHere)
    }

    @Test func aDeletedExpenseInAGroupYouLeftCannotComeBack() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        let leftGroups = isolatedLeftGroups()
        let model = ExpenseDetailModel(expenseID: expense.id, services: fixture.services, locale: us, leftGroups: leftGroups)
        model.delete()
        #expect(model.canRestore)

        // left while the screen was open: Activity offers no Restore either
        leftGroups.insert(fixture.group.id)
        #expect(!model.canRestore)
        model.undoDelete()
        #expect(model.isDeleted)
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).isEmpty)
    }

    @Test func commentsAndReactionsWork() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        let model = ExpenseDetailModel(expenseID: expense.id, services: fixture.services, locale: us)

        #expect(!model.addComment("   "))
        #expect(model.comments.isEmpty)
        #expect(model.addComment("  Great dinner  "))
        let comment = try #require(model.comments.first)
        #expect(comment.text == "Great dinner")
        #expect(comment.authorID == fixture.me.id)

        model.toggleReaction("\u{1F44D}", on: comment)
        #expect(model.comments.first?.reactions.count == 1)
        model.toggleReaction("\u{1F44D}", on: model.comments[0])
        #expect(model.comments.first?.reactions.isEmpty == true)

        #expect(model.deleteComment(model.comments[0]))
        #expect(model.comments.isEmpty)
    }

    @Test func aRefundsPayersKeepTheirMinusSign() throws {
        let fixture = try Fixture()
        let refund = Expense(
            groupID: fixture.group.id, title: "Return", total: usd(-6000), date: fixture.clock.start,
            payers: [fixture.me.id: usd(-4000), fixture.sam.id: usd(-2000)],
            split: .equal(participants: fixture.everyone)
        )
        try fixture.services.expenses.add(refund)
        let model = ExpenseDetailModel(expenseID: refund.id, services: fixture.services, locale: us)

        #expect(model.payerLines.count == 2)
        #expect(model.payerLines.allSatisfy { $0.amount.isNegative })
        let sam = try #require(model.payerLines.first { $0.name == "Sam" })
        #expect(sam.amount == usd(-2000))
        #expect(SignedAmount.text(sam.amount, locale: us) == "\u{2212}$20.00")
        #expect(SignedAmount.spoken(sam.amount, locale: us) == "minus $20.00")
    }

    @Test func historyAndNamesComeFromTheEdits() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense("Taxi", cents: 2000)
        var edited = expense
        edited.title = "Airport taxi"
        try fixture.services.expenses.update(edited)
        let model = ExpenseDetailModel(expenseID: expense.id, services: fixture.services, locale: us)
        let history = try #require(model.details?.history)
        #expect(history.count == 1)
        #expect(model.name(for: try #require(history[0].editor)) == "You")
        #expect(ExpenseField.total.displayName == "amount")
    }

    @Test func unknownExpensesFail() throws {
        let fixture = try Fixture()
        let model = ExpenseDetailModel(expenseID: ExpenseID(), services: fixture.services, locale: us)
        #expect(model.failed)
    }

    @Test func sharedTextListsEveryone() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense("Dinner", cents: 3000)
        let model = ExpenseDetailModel(expenseID: expense.id, services: fixture.services, locale: us)
        let text = model.shareText
        #expect(text.hasPrefix("Dinner\n$30.00,"))
        #expect(text.contains("Paid by Me"))
        #expect(text.contains("  Sam: $10.00"))
        #expect(text.contains("Flat"))
    }

    @Test func sharedTextSaysARefundIsOne() throws {
        let fixture = try Fixture()
        let refund = Expense(
            groupID: fixture.group.id, title: "Hotel", total: usd(-3000), date: fixture.clock.start,
            paidBy: fixture.me.id, split: .equal(participants: fixture.everyone)
        )
        try fixture.services.expenses.add(refund)
        let model = ExpenseDetailModel(expenseID: refund.id, services: fixture.services, locale: us)
        let text = model.shareText
        #expect(text.hasPrefix("Hotel\nRefund, \u{2212}$30.00,"))
        #expect(text.contains("  Sam: \u{2212}$10.00"))
    }

    @Test func historyKeepsTheSignOfARefundsOldTotal() {
        let refund = ExpenseEditEntry(date: Date(), changedFields: [.total], previousTotal: usd(-3000))
        #expect(ExpenseHistoryBuilder.previousValues(of: refund, locale: us) == "Amount was \u{2212}$30.00")
        let purchase = ExpenseEditEntry(date: Date(), changedFields: [.total, .title], previousTitle: "Lunch", previousTotal: usd(3000))
        #expect(ExpenseHistoryBuilder.previousValues(of: purchase, locale: us) == "Title was Lunch. Amount was $30.00")
        #expect(ExpenseHistoryBuilder.previousValues(of: ExpenseEditEntry(date: Date(), changedFields: [.note]), locale: us) == nil)
    }

    @Test func duplicatingMakesADraft() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense("Dinner", cents: 3000)
        let model = ExpenseDetailModel(expenseID: expense.id, services: fixture.services, locale: us)
        let draft = try #require(model.duplicateDraft)
        #expect(draft.title == "Dinner")
        #expect(draft.total == usd(3000))
        #expect(draft.date == nil)
    }
}
