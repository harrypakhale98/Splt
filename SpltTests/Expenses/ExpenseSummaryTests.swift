import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Expense row summary")
struct ExpenseSummaryTests {
    private let me = PersonID(), sam = PersonID(), priya = PersonID()
    private func usd(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "USD") }

    private func expense(payers: [PersonID: Money], split: Set<PersonID>? = nil) -> Expense {
        let total = payers.values.reduce(0) { $0 + $1.minorUnits }
        return Expense(
            title: "Dinner", total: usd(total), date: Date(timeIntervalSince1970: 0), payers: payers,
            split: .equal(participants: split ?? [me, sam, priya])
        )
    }

    @Test func namesWhoPaid() {
        let names = [sam: "Sam", priya: "Priya"]
        #expect(ExpenseRowSummary(expense: expense(payers: [me: usd(3000)]), currentPerson: me, names: names).payerText == "You paid")
        #expect(ExpenseRowSummary(expense: expense(payers: [sam: usd(3000)]), currentPerson: me, names: names).payerText == "Sam paid")
        let two = expense(payers: [sam: usd(1500), priya: usd(1500)])
        let paidBy = ExpenseRowSummary(expense: two, currentPerson: me, names: names).payerText
        #expect(paidBy.hasSuffix("paid"))
        #expect(paidBy.contains("Sam") && paidBy.contains("Priya"))
        let three = expense(payers: [me: usd(1000), sam: usd(1000), priya: usd(1000)])
        #expect(ExpenseRowSummary(expense: three, currentPerson: me, names: names).payerText == "3 people paid")
    }

    @Test func unknownPayersAreSomeone() {
        let summary = ExpenseRowSummary(expense: expense(payers: [sam: usd(3000)]), currentPerson: me, names: [:])
        #expect(summary.payerText == "Someone paid")
    }

    @Test func whatItMeansForYou() {
        let paid = ExpenseRowSummary(expense: expense(payers: [me: usd(3000)]), currentPerson: me, names: [:])
        #expect(paid.yourNet == usd(2000))
        let owed = ExpenseRowSummary(expense: expense(payers: [sam: usd(3000)]), currentPerson: me, names: [:])
        #expect(owed.yourNet == usd(-1000))

        let bystander = ExpenseRowSummary(
            expense: expense(payers: [sam: usd(3000)], split: [sam, priya]), currentPerson: me, names: [:]
        )
        #expect(bystander.yourNet == nil)
    }

    @MainActor @Test func anExpenseTheBalancesCantUseSaysSo() {
        let broken = Expense(
            title: "Dinner", total: usd(3000), date: Date(timeIntervalSince1970: 0), payers: [me: usd(2000)],
            split: .equal(participants: [me, sam, priya])
        )
        let summary = ExpenseRowSummary(expense: broken, currentPerson: me, names: [:])
        #expect(!summary.isCounted)
        #expect(summary.yourNet == nil)
        let spoken = ExpenseRowView.accessibilityText(expense: broken, summary: summary, locale: Locale(identifier: "en_US"))
        #expect(spoken.contains("This expense can't be counted"))
        #expect(ExpenseRowSummary(expense: expense(payers: [me: usd(3000)]), currentPerson: me, names: [:]).isCounted)
    }

    @Test func noCurrentPersonHasNoNet() {
        let summary = ExpenseRowSummary(expense: expense(payers: [sam: usd(3000)]), currentPerson: nil, names: [:])
        #expect(summary.yourNet == nil)
    }
}
