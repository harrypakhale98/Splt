import Foundation
import SpltCore
import Testing
@testable import Splt

/// A new expense starts in the currency last added in its group, so a trip abroad does not
/// cost a currency change on every expense.
@Suite("Expense form remembered currency")
@MainActor
struct ExpenseFormCurrencyMemoryTests {
    private func usd(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "USD") }

    /// Saves a 60 euro dinner in the fixture's dollar group.
    private func saveDinnerInEuros(_ harness: ExpenseFormHarness) throws {
        let model = harness.filledDinner()
        model.changeCurrency(to: "EUR")
        try model.save()
    }

    @Test func theNextExpenseInTheGroupStartsInTheLastCurrency() throws {
        let harness = try ExpenseFormHarness()
        #expect(harness.newExpense().currencyCode == "USD")
        try saveDinnerInEuros(harness)

        let next = harness.newExpense()
        #expect(next.currencyCode == "EUR")
        // starting in it is not an edit, so closing the empty form asks nothing
        #expect(!next.isDirty)
    }

    @Test func aFriendsDirectGroupKeepsItsCurrencyButIsNotTheGroupUsedLast() throws {
        let harness = try ExpenseFormHarness()
        let direct = SplitGroup(name: "Sam", currencyCode: "USD", kind: .friend, memberIDs: [harness.me, harness.sam])
        try harness.fixture.services.groups.create(direct)
        try harness.filledDinner().save()
        let coffee = harness.newExpense(in: direct.id)
        coffee.amountText = "8"
        coffee.title = "Coffee"
        coffee.changeCurrency(to: "EUR")
        try coffee.save()

        #expect(harness.newExpense(in: direct.id).currencyCode == "EUR")
        #expect(harness.defaults.string(forKey: ExpenseFormModel.lastGroupKey) == harness.fixture.group.id.description)
    }

    @Test func anotherGroupKeepsItsOwnCurrency() throws {
        let harness = try ExpenseFormHarness()
        let trip = SplitGroup(name: "Trip", currencyCode: "GBP", memberIDs: [harness.me, harness.priya])
        try harness.fixture.services.groups.create(trip)
        try saveDinnerInEuros(harness)

        #expect(harness.newExpense(in: trip.id).currencyCode == "GBP")
    }

    @Test func aDraftWithATotalKeepsItsCurrency() throws {
        let harness = try ExpenseFormHarness()
        try saveDinnerInEuros(harness)

        let paid = harness.newExpense(prefill: ExpenseDraft(title: "Taxi", total: usd(1200)))
        #expect(paid.currencyCode == "USD")
        #expect(paid.total == usd(1200))
    }

    @Test func aDraftWithoutATotalStartsInTheLastCurrency() throws {
        let harness = try ExpenseFormHarness()
        try saveDinnerInEuros(harness)

        #expect(harness.newExpense(prefill: ExpenseDraft(title: "Museum")).currencyCode == "EUR")
    }

    @Test func savingInTheGroupCurrencyAgainForgetsTheOther() throws {
        let harness = try ExpenseFormHarness()
        try saveDinnerInEuros(harness)
        let home = harness.filledDinner()
        #expect(home.currencyCode == "EUR")
        home.changeCurrency(to: "USD")
        try home.save()

        #expect(harness.newExpense().currencyCode == "USD")
        #expect(harness.defaults.string(forKey: ExpenseFormModel.lastCurrencyKey(for: harness.fixture.group.id)) == nil)
    }

    @Test func editingNeitherUsesNorStoresTheLastCurrency() throws {
        let harness = try ExpenseFormHarness()
        try saveDinnerInEuros(harness)
        let taxi = try harness.fixture.addExpense("Taxi", cents: 2500)

        let editor = harness.editor(for: taxi.id)
        #expect(editor.currencyCode == "USD")
        editor.changeCurrency(to: "JPY")
        try editor.save()

        #expect(harness.newExpense().currencyCode == "EUR")
    }

    @Test func movingGroupsTakesTheNewGroupsStartingCurrency() throws {
        let harness = try ExpenseFormHarness()
        let trip = SplitGroup(name: "Trip", currencyCode: "GBP", memberIDs: [harness.me, harness.priya])
        try harness.fixture.services.groups.create(trip)
        try saveDinnerInEuros(harness)

        // the euros only came from memory, so they do not follow the expense to the trip
        let model = harness.newExpense()
        model.switchGroup(to: trip.id)
        #expect(model.currencyCode == "GBP")

        // and coming back starts in the euros remembered for this group again
        model.switchGroup(to: harness.fixture.group.id)
        #expect(model.currencyCode == "EUR")
    }

    @Test func aCurrencyPickedByHandStaysWhenMovingGroups() throws {
        let harness = try ExpenseFormHarness()
        let trip = SplitGroup(name: "Trip", currencyCode: "GBP", memberIDs: [harness.me, harness.priya])
        try harness.fixture.services.groups.create(trip)
        try saveDinnerInEuros(harness)

        let model = harness.newExpense()
        model.changeCurrency(to: "JPY")
        model.switchGroup(to: trip.id)
        #expect(model.currencyCode == "JPY")
    }
}
