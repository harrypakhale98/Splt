import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Expense form note day and doubts")
@MainActor
struct ExpenseFormNoteDayTests {
    private func draft(on day: Date?) -> QuickAddDraft {
        var draft = QuickAddDraft()
        draft.title = "Flight"
        draft.amount = Money(minorUnits: 45_000, currencyCode: "USD")
        draft.date = day
        return draft
    }

    @Test func theDayANoteNamesMovesANewExpenseAndIsSaid() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let start = harness.fixture.clock.start
        let earlier = try #require(Calendar.current.date(byAdding: .day, value: -3, to: Calendar.current.startOfDay(for: start)))
        model.apply(quickAdd: draft(on: earlier))
        #expect(Calendar.current.isDate(model.date, inSameDayAs: earlier))
        #expect(model.filledNotice?.contains("from your note") == true)
        model.undoFill()
        #expect(Calendar.current.isDate(model.date, inSameDayAs: start))
    }

    @Test func aPickedDayOrAFutureDayIsLeftAlone() throws {
        let harness = try ExpenseFormHarness()
        let calendar = Calendar.current
        let start = harness.fixture.clock.start
        let picked = calendar.date(byAdding: .day, value: -10, to: start)!
        let model = harness.newExpense()
        model.date = picked
        model.apply(quickAdd: draft(on: calendar.date(byAdding: .day, value: -3, to: start)))
        #expect(model.date == picked)

        let other = harness.newExpense()
        other.apply(quickAdd: draft(on: calendar.date(byAdding: .day, value: 5, to: start)))
        #expect(calendar.isDate(other.date, inSameDayAs: start))
    }

    @Test func doubtsAreSaidInTheNotice() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.describeText = "Sam paid back 20"
        model.apply(quickAdd: RuleBasedQuickAddParser().parseNow("Sam paid back 20", context: QuickAddContext(candidateNames: ["Sam"])))
        #expect(model.filledNotice == QuickAddDoubt.repayment.notice)
        #expect(model.amountText.isEmpty)

        let unsure = harness.newExpense()
        var draft = QuickAddDraft()
        draft.title = "Dinner"
        draft.amount = Money(minorUnits: 6000, currencyCode: "USD")
        draft.doubts = [.payer]
        unsure.apply(quickAdd: draft)
        #expect(unsure.filledNotice?.hasSuffix(QuickAddDoubt.payer.notice) == true)
    }
}
