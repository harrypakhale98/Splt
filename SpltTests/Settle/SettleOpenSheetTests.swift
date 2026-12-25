import Foundation
import SpltCore
import Testing
@testable import Splt

/// What an open Settle Up sheet does when the balance moves under it, and what it would lose by closing.
@MainActor
@Suite("Settle sheet while open")
struct SettleOpenSheetTests {
    private func model(_ fixture: Fixture, debt: Debt) -> SettleModel {
        SettleModel(
            route: SettleRoute(groupID: fixture.group.id, debts: [debt]), services: fixture.services,
            defaults: UserDefaults(suiteName: "splt.tests.settle.\(UUID().uuidString)")!, locale: Locale(identifier: "en_US")
        )
    }

    private func debts(_ fixture: Fixture) throws -> [Debt] {
        try fixture.services.groups.balances(for: fixture.group.id).suggestedSettlements
    }

    /// Sam owes me 10.00, and nobody owes anything else.
    private func samOwesMe(simplifies: Bool = true) throws -> (fixture: Fixture, debt: Debt) {
        let fixture = try Fixture(simplifies: simplifies)
        try fixture.addExpense("Dinner", cents: 2000, splitBetween: [fixture.me.id, fixture.sam.id])
        let debt = Debt(debtor: fixture.sam.id, creditor: fixture.me.id, amount: usdAmount(1000))
        #expect(try debts(fixture) == [debt])
        return (fixture, debt)
    }

    /// I owe Sam 10.00.
    private func iOweSam() throws -> (fixture: Fixture, debt: Debt) {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 2000, paidBy: fixture.sam, splitBetween: [fixture.me.id, fixture.sam.id])
        let debt = Debt(debtor: fixture.me.id, creditor: fixture.sam.id, amount: usdAmount(1000))
        #expect(try debts(fixture) == [debt])
        return (fixture, debt)
    }

    // MARK: The balance moves

    @Test func aDebtThatTurnsAroundIsNotSettled() throws {
        let (fixture, debt) = try samOwesMe()
        let model = model(fixture, debt: debt)
        // Sam's bigger expense syncs in, so now I owe Sam
        try fixture.addExpense("Hotel", cents: 4000, paidBy: fixture.sam, splitBetween: [fixture.me.id, fixture.sam.id])
        model.followBalances()
        #expect(try debts(fixture) == [Debt(debtor: fixture.me.id, creditor: fixture.sam.id, amount: usdAmount(1000))])
        #expect(model.debts.isEmpty)
        #expect(!model.canRecord)
        #expect(model.balanceChanged)
        #expect(model.debtMoved)
    }

    @Test func aDebtSimplifiedToSomeoneElseIsNotSettled() throws {
        let (fixture, debt) = try samOwesMe()
        let model = model(fixture, debt: debt)
        // I owe Priya the same amount now, so Sam pays Priya instead of me
        try fixture.addExpense("Taxi", cents: 2000, paidBy: fixture.priya, splitBetween: [fixture.me.id, fixture.priya.id])
        model.followBalances()
        #expect(try debts(fixture) == [Debt(debtor: fixture.sam.id, creditor: fixture.priya.id, amount: usdAmount(1000))])
        #expect(model.debts.isEmpty)
        #expect(model.debtMoved)
    }

    @Test func aDebtPaidElsewhereIsSettled() throws {
        // without Simplify Debts, what Sam owes Priya says nothing about what Sam owes me
        let (fixture, debt) = try samOwesMe(simplifies: false)
        try fixture.addExpense("Taxi", cents: 2000, paidBy: fixture.priya, splitBetween: [fixture.sam.id, fixture.priya.id])
        let model = model(fixture, debt: debt)
        try fixture.services.payments.settle(debt, in: fixture.group.id, date: fixture.clock.start)
        model.followBalances()
        #expect(try !debts(fixture).isEmpty)
        #expect(model.debts.isEmpty)
        #expect(model.balanceChanged)
        #expect(!model.debtMoved)
    }

    @Test func aDebtThatComesBackCanBePaidAgain() throws {
        let (fixture, debt) = try samOwesMe()
        let model = model(fixture, debt: debt)
        let payment = try fixture.services.payments.settle(debt, in: fixture.group.id, date: fixture.clock.start)
        model.followBalances()
        #expect(model.debts.isEmpty)
        #expect(!model.debtMoved)

        // the payment recorded on the other phone is undone while the sheet is still open
        try fixture.services.payments.undo(id: payment.id)
        model.followBalances()
        #expect(model.debts == [debt])
        #expect(model.amount == usdAmount(1000))
        #expect(model.canRecord)
    }

    // MARK: Closing the sheet

    @Test func anUntouchedSheetHoldsNothing() throws {
        let (fixture, debt) = try samOwesMe()
        let model = model(fixture, debt: debt)
        #expect(!model.hasUnsavedWork)
        // the method is remembered anyway, and spaces aren't a note
        model.method = .bankTransfer
        model.note = "  "
        #expect(!model.hasUnsavedWork)
    }

    @Test func everythingSetInTheSheetIsHeld() throws {
        let (fixture, debt) = try samOwesMe()

        let amount = model(fixture, debt: debt)
        amount.amountMode = .partial
        #expect(amount.hasUnsavedWork)

        let direction = model(fixture, debt: debt)
        direction.isReversed = true
        #expect(direction.hasUnsavedWork)

        let note = model(fixture, debt: debt)
        note.note = "Rent"
        #expect(note.hasUnsavedWork)

        let day = model(fixture, debt: debt)
        day.date = day.date.addingTimeInterval(-3 * 86_400)
        #expect(day.hasUnsavedWork)
    }

    @Test func aPaymentStartedInAnotherAppIsHeldUntilItIsRecorded() throws {
        let (fixture, debt) = try iOweSam()
        let model = model(fixture, debt: debt)
        model.wentToPay = true
        #expect(model.hasUnsavedWork)
        #expect(model.record() != nil)
        #expect(!model.hasUnsavedWork)
    }

    @Test func nothingIsHeldOnceThereIsNothingToRecord() throws {
        let (fixture, debt) = try samOwesMe()
        let model = model(fixture, debt: debt)
        model.note = "Rent"
        try fixture.services.payments.settle(debt, in: fixture.group.id, date: fixture.clock.start)
        model.followBalances()
        #expect(model.debts.isEmpty)
        #expect(!model.hasUnsavedWork)
    }

    // MARK: Amounts

    @Test func payWithIsNotOfferedForMoreThanIsOwed() throws {
        let (fixture, debt) = try iOweSam()
        let model = model(fixture, debt: debt)
        model.method = .venmo
        #expect(model.payWithURL?.scheme == "venmo")
        model.amountMode = .partial
        model.amountText = "15"
        #expect(model.amountIssue != nil)
        #expect(!model.canRecord)
        #expect(model.payWithURL == nil)
        model.amountText = "5"
        #expect(model.payWithURL?.scheme == "venmo")
    }

    @Test func aShareThatIsNotANumberChangesNothing() throws {
        let (fixture, debt) = try samOwesMe()
        let model = model(fixture, debt: debt)
        model.setFraction(.nan)
        #expect(model.amountMode == .full)
        #expect(model.amount == usdAmount(1000))
        model.setFraction(.infinity)
        #expect(model.amount == usdAmount(1000))
        model.setFraction(-.infinity)
        #expect(model.amount == usdAmount(100))
    }
}
