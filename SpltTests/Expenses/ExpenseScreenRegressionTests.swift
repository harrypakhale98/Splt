import Foundation
import SpltCore
import Testing
@testable import Splt

/// Crashes and dead ends found by using the expense form and the expense screen.
@Suite("Expense screen regressions")
@MainActor
struct ExpenseScreenRegressionTests {
    private let us = Locale(identifier: "en_US")

    // MARK: Someone who left

    /// The form of a recurring expense that has ended, which Sam paid and shares, after Sam left the group.
    private func endedRentAfterSamLeft(_ harness: ExpenseFormHarness) throws -> ExpenseFormModel {
        let fixture = harness.fixture
        let start = fixture.clock.start
        let template = RecurringExpense(
            groupID: fixture.group.id, title: "Rent", total: usdAmount(900), payers: [harness.sam: usdAmount(900)],
            split: .equal(participants: [harness.me, harness.sam]),
            rule: RecurrenceRule(frequency: .monthly, startDate: start, endDate: start), lastCreatedOccurrence: start
        )
        try fixture.services.recurring.add(template)
        try fixture.services.groups.removeMember(harness.sam, from: fixture.group.id)
        return ExpenseFormModel(mode: .editRecurring(template), services: fixture.services, dependencies: harness.dependencies)
    }

    @Test func aPayerWhoLeftIsListedOnceInTheRecurringForm() throws {
        let harness = try ExpenseFormHarness()
        let model = try endedRentAfterSamLeft(harness)
        // checked before the bar is read, which crashes when anyone is listed twice
        try #require(model.members.filter { $0.id == harness.sam }.count == 1)
        #expect(model.members.count == 3)

        let data = try #require(model.barData)
        #expect(Set(data.segments.map(\.id)) == [harness.me, harness.sam])
        #expect(data.segments.compactMap(\.amount) == [usdAmount(450), usdAmount(450)])
        for method in [SplitMethod.percentage, .shares, .adjustment, .exact] {
            model.selectMethod(method)
            #expect(model.split.method == method)
            #expect(model.barData?.segments.count == 2)
        }
        model.fillPercentagesEvenly()
        #expect(model.split.percent[harness.sam] == "50")
    }

    // MARK: The split bar

    @Test func aDragToNowhereMovesNothing() {
        let percent = SplitBarMath.dragDivider(
            0, toFraction: .nan, weights: [5_000, 5_000], scale: 10_000, freeStep: 100, thresholdBasisPoints: 150
        )
        #expect(percent.weights == [5_000, 5_000])
        #expect(!percent.didChange)

        let shares = SplitBarMath.dragShares(divider: 0, toFraction: .nan, weights: [2, 1])
        #expect(shares.weights == [2, 1])
        #expect(!shares.didChange)
    }

    @Test func aDragPastEitherEndStopsAtTheLastPiece() {
        func drag(to fraction: Double) -> [Int64] {
            SplitBarMath.dragDivider(
                0, toFraction: fraction, weights: [5_000, 5_000], scale: 10_000, freeStep: 100, thresholdBasisPoints: 0
            ).weights
        }
        #expect(drag(to: .infinity) == [9_700, 300])
        #expect(drag(to: -.infinity) == [300, 9_700])
    }

    // MARK: An expense that is gone

    @Test func aDeletedExpenseInADeletedGroupCannotComeBack() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        // pretend both reached iCloud, so deleting the group keeps them until sync has deleted them there
        let environment = fixture.services.environment
        let record = try #require(try environment.expenseRecord(expense.id))
        record.systemFields = Data([1])
        let group = try #require(try environment.groupRecord(fixture.group.id))
        group.systemFields = Data([1])
        try environment.save()

        let model = ExpenseDetailModel(
            expenseID: expense.id, services: fixture.services, locale: us, leftGroups: isolatedLeftGroups()
        )
        model.delete()
        #expect(model.canRestore)

        // the group is deleted on another tab while the expense is still open here
        try fixture.services.groups.delete(id: fixture.group.id)
        model.undoDelete()
        #expect(model.isDeleted)
        #expect(!model.canRestore)
        #expect(try fixture.services.expenses.expense(id: expense.id)?.isDeleted == true)
    }

    @Test func anExpenseThatIsGoneCannotBeEdited() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        let model = ExpenseDetailModel(expenseID: expense.id, services: fixture.services, locale: us)
        #expect(model.editableExpense?.id == expense.id)

        // never uploaded, so deleting its group removes it at once
        try fixture.services.groups.delete(id: fixture.group.id)
        model.reload()
        #expect(model.failed)
        #expect(model.editableExpense == nil)
    }

    @Test func aDeletedExpenseCannotBeEdited() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        let model = ExpenseDetailModel(
            expenseID: expense.id, services: fixture.services, locale: us, leftGroups: isolatedLeftGroups()
        )
        model.delete()
        #expect(model.editableExpense == nil)
        model.undoDelete()
        #expect(model.editableExpense?.id == expense.id)
    }

    // MARK: Splitting by item

    @Test func tappingAPersonWithNoItemSelectedChangesNothing() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.filledDinner()
        let everyone = model.participants
        model.split.method = .itemized
        model.split.items = [ItemDraft(name: "Pasta", amountText: "60", assignees: [harness.me])]
        #expect(model.itemToAssign == nil)

        model.tapPerson(harness.sam)
        #expect(model.participants == everyone)
        #expect(model.split.items[0].assignees == [harness.me])
    }

    @Test func tappingAPersonAfterTheSelectedItemWasDeletedChangesNothing() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.filledDinner()
        let everyone = model.participants
        model.split.method = .itemized
        model.split.items = [
            ItemDraft(name: "Pasta", amountText: "40", assignees: []),
            ItemDraft(name: "Wine", amountText: "20", assignees: [])
        ]
        model.selectedItemID = model.split.items[0].id
        #expect(model.itemToAssign?.name == "Pasta")

        model.removeItems(at: [0])
        #expect(model.itemToAssign == nil)
        model.tapPerson(harness.sam)
        #expect(model.participants == everyone)
        #expect(model.split.items.allSatisfy { $0.assignees.isEmpty })
    }

    // MARK: Saving

    /// What the form says when Save fails, or nil when it saved.
    private func messageAfterSaving(_ model: ExpenseFormModel) -> String? {
        do {
            try model.save()
            return nil
        } catch {
            return model.message(for: error)
        }
    }

    @Test func savingWhatWasDeletedMeanwhileDoesNotSayToTryAgain() throws {
        let gone = "The group or expense may have been deleted."

        let edited = try ExpenseFormHarness()
        let expense = try edited.fixture.addExpense("Taxi", cents: 2500)
        let editor = edited.editor(for: expense.id)
        editor.title = "Airport taxi"
        try edited.fixture.services.expenses.delete(id: expense.id)
        #expect(messageAfterSaving(editor) == gone)

        let added = try ExpenseFormHarness()
        let dinner = added.filledDinner()
        try added.fixture.services.groups.delete(id: added.fixture.group.id)
        #expect(messageAfterSaving(dinner) == gone)

        // any other failure can pass, so trying again is worth it
        #expect(dinner.message(for: CocoaError(.fileWriteOutOfSpace)) == "The expense couldn't be saved. Try again.")
    }

    // MARK: The exchange rate

    @Test func goingBackToAKnownRateStopsTheSpinner() async throws {
        let harness = try ExpenseFormHarness()
        var dependencies = harness.dependencies
        dependencies.rateLookup = { _, _, code in
            // the pound's rate takes longer than anyone waits
            if code == "GBP" {
                try? await Task.sleep(for: .seconds(600))
                return nil
            }
            return ExchangeRates(baseCurrency: "USD", rates: ["EUR": Decimal(string: "0.5")!])
        }
        let model = ExpenseFormModel(
            mode: .add(groupID: harness.fixture.group.id, prefill: nil), services: harness.fixture.services,
            dependencies: dependencies
        )
        model.changeCurrency(to: "EUR")
        await model.refreshRate()
        #expect(!model.isFindingRate)

        // the screen cancels a lookup when the currency changes, and starts the next one
        model.changeCurrency(to: "GBP")
        let lookup = Task { await model.refreshRate() }
        #expect(await eventually { model.isFindingRate })
        model.changeCurrency(to: "EUR")
        lookup.cancel()
        await lookup.value

        await model.refreshRate()
        #expect(!model.isFindingRate)
        #expect(model.rateText != nil)
    }
}
