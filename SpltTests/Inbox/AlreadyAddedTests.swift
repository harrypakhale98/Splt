import Foundation
import SpltCore
import Testing
@testable import Splt

/// A To Split with one open group, Flat, to split into, and an inbox in its own file.
@MainActor
private struct Setup {
    let services: DataServices
    let me: Person
    let sam: Person
    let flat: SplitGroup
    let file: PaymentInboxFile
    let inbox: PaymentInbox
    let controller: InboxController
    let now = Date()

    init() throws {
        services = try DataServices.inMemory()
        me = try services.people.ensureMe(name: "Me")
        sam = Person(name: "Sam")
        try services.people.add(sam)
        flat = SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [me.id, sam.id])
        try services.groups.create(flat)
        file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "PaymentInbox-\(UUID().uuidString).json"))
        inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        controller = InboxController(services: services, inbox: inbox, undoVisibleFor: .seconds(60), voiceOverIsRunning: { false })
    }

    /// A payment caught from Wallet.
    func pay(_ merchant: String, cents: Int64 = 6_480, code: String = "USD", hoursAgo: Double = 2) throws -> PendingPayment {
        let date = now.addingTimeInterval(-hoursAgo * 3_600)
        let payment = try #require(file.update {
            $0.capture(merchant: merchant, amount: Money(minorUnits: cents, currencyCode: code), date: date, source: .wallet, now: date).payment
        })
        inbox.reload()
        controller.update()
        return payment
    }

    /// An expense typed in by hand.
    @discardableResult
    func typeIn(
        _ title: String, cents: Int64 = 6_480, hoursAgo: Double = 1, payers: [PersonID: Money]? = nil, in group: SplitGroup? = nil
    ) throws -> Expense {
        let expense = Expense(
            groupID: (group ?? flat).id, title: title, total: usdAmount(cents), date: now.addingTimeInterval(-hoursAgo * 3_600),
            payers: payers ?? [me.id: usdAmount(cents)], split: .equal(participants: [me.id, sam.id])
        )
        try services.expenses.add(expense)
        return expense
    }

    func match(_ payment: PendingPayment) throws -> ExpenseID? {
        inbox.reload()
        return try inbox.alreadyAdded(services: services).match(for: payment)?.expense.id
    }

    func matches(_ payments: [PendingPayment]) throws -> [UUID: ExpenseID] {
        inbox.reload()
        return try inbox.alreadyAdded(services: services).matches(among: payments).mapValues(\.expense.id)
    }

    func row(_ payment: PendingPayment) throws -> InboxReview.Row {
        inbox.reload()
        controller.update()
        return try #require(controller.review?.row(for: payment.id))
    }

    func status(_ payment: PendingPayment) -> PendingPayment.Status? {
        inbox.payment(id: payment.id)?.status
    }

    func live() throws -> Set<ExpenseID> {
        Set(try services.expenses.expenses(in: flat.id, includeDeleted: false).map(\.id))
    }
}

@MainActor
@Suite("Payments added already")
struct AlreadyAddedTests {
    // MARK: What counts as the same

    @Test func anExpenseTypedInUnderAnotherTitleIsFound() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria")
        #expect(try setup.match(payment) == nil)
        let dinner = try setup.typeIn("Dinner")
        #expect(try setup.match(payment) == dinner.id)
    }

    @Test func itIsFoundInAnyOpenGroup() throws {
        let setup = try Setup()
        let trip = SplitGroup(name: "Lisbon", currencyCode: "USD", memberIDs: [setup.me.id, setup.sam.id])
        try setup.services.groups.create(trip)
        let payment = try setup.pay("Taqueria")
        let dinner = try setup.typeIn("Dinner", in: trip)
        #expect(try setup.match(payment) == dinner.id)
    }

    @Test func anotherAmountOrCurrencyIsNot() throws {
        let setup = try Setup()
        let euros = try setup.pay("Taqueria", code: "EUR")
        let close = try setup.pay("Taqueria", cents: 6_481)
        try setup.typeIn("Dinner")
        #expect(try setup.match(euros) == nil)
        #expect(try setup.match(close) == nil)
    }

    @Test func oneSomeoneElsePaidIsNot() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria")
        try setup.typeIn("Dinner", payers: [setup.sam.id: usdAmount(6_480)])
        #expect(try setup.match(payment) == nil)
        // nor one paid by both of you
        try setup.typeIn("Dinner", payers: [setup.me.id: usdAmount(6_000), setup.sam.id: usdAmount(480)])
        #expect(try setup.match(payment) == nil)
    }

    @Test func aDeletedExpenseIsNot() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria")
        let dinner = try setup.typeIn("Dinner")
        try setup.services.expenses.delete(id: dinner.id)
        #expect(try setup.match(payment) == nil)
        try setup.services.expenses.restore(id: dinner.id)
        #expect(try setup.match(payment) == dinner.id)
    }

    @Test func oneInAnArchivedGroupIsNot() throws {
        let setup = try Setup()
        let old = SplitGroup(name: "Old Flat", currencyCode: "USD", memberIDs: [setup.me.id, setup.sam.id])
        try setup.services.groups.create(old)
        let payment = try setup.pay("Taqueria")
        try setup.typeIn("Dinner", in: old)
        try setup.services.groups.setArchived(true, id: old.id)
        #expect(try setup.match(payment) == nil)
    }

    @Test func itMustBeWithinADayEitherWay() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria", hoursAgo: 48)
        try setup.typeIn("Dinner", hoursAgo: 48 + 25)
        try setup.typeIn("Dinner", hoursAgo: 48 - 25)
        #expect(try setup.match(payment) == nil)
        let before = try setup.typeIn("Dinner", hoursAgo: 48 + 23)
        #expect(try setup.match(payment) == before.id)
        let after = try setup.typeIn("Dinner", hoursAgo: 48 - 22)
        #expect(try setup.match(payment) == after.id)
    }

    @Test func aTitleLikeTheShopsNameComesFirst() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria", hoursAgo: 10)
        try setup.typeIn("Dinner", hoursAgo: 10)
        let named = try setup.typeIn("Taqueria El Sol", hoursAgo: 1)
        #expect(try setup.match(payment) == named.id)
    }

    // MARK: Equal payments

    @Test func twoEqualPaymentsAreBothSplit() throws {
        let setup = try Setup()
        let first = try setup.pay("Taqueria", hoursAgo: 5)
        let second = try setup.pay("Taqueria", hoursAgo: 2)
        setup.controller.quickSplit(try setup.row(first))
        // the first one's expense is the first payment, so it isn't taken for the second
        #expect(try setup.match(second) == nil)
        setup.controller.quickSplit(try setup.row(second))
        #expect(setup.controller.asking == nil)
        #expect(setup.status(first) == .split)
        #expect(setup.status(second) == .split)
        #expect(try setup.live().count == 2)
    }

    @Test func oneExpenseIsOnlyEverOnePayment() throws {
        let setup = try Setup()
        let first = try setup.pay("Taqueria", hoursAgo: 5)
        let second = try setup.pay("Taqueria", hoursAgo: 2)
        let dinner = try setup.typeIn("Dinner", hoursAgo: 2)
        // only you know which of them it is, so both are asked about
        #expect(try setup.match(first) == dinner.id)
        #expect(try setup.match(second) == dinner.id)
        // but deciding about both at once gives it to one
        #expect(try setup.matches([first, second]) == [second.id: dinner.id])

        #expect(setup.inbox.link(first.id, to: dinner, services: setup.services))
        #expect(try setup.match(second) == nil)
        #expect(!setup.inbox.link(second.id, to: dinner, services: setup.services))
        #expect(setup.status(second) == .pending)
        setup.controller.quickSplit(try setup.row(second))
        #expect(setup.status(second) == .split)
        #expect(try setup.live().count == 2)
    }

    @Test func theSameFareEveryDayMatchesDayForDay() throws {
        let setup = try Setup()
        // paid each morning and typed in each evening, so every fare is also near the evening before
        let fares = try [58.0, 34.0, 10.0].map { try setup.pay("Metro", cents: 500, hoursAgo: $0) }
        let typed = try [48.0, 24.0, 0.0].map { try setup.typeIn("Train", cents: 500, hoursAgo: $0) }
        #expect(try setup.matches(fares) == [fares[0].id: typed[0].id, fares[1].id: typed[1].id, fares[2].id: typed[2].id])
    }

    @Test func aPaymentGivesUpItsExpenseWhenItHasAnother() throws {
        let setup = try Setup()
        let early = try setup.pay("Metro", cents: 500, hoursAgo: 40)
        let late = try setup.pay("Metro", cents: 500, hoursAgo: 20)
        // the late one is closest to the first expense, which is the only one the early one can be
        let first = try setup.typeIn("Train", cents: 500, hoursAgo: 21)
        let second = try setup.typeIn("Train", cents: 500, hoursAgo: 1)
        #expect(try setup.matches([early, late]) == [early.id: first.id, late.id: second.id])
    }

    // MARK: The swipe

    @Test func aSwipeAsksAndAddsNothing() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria")
        let dinner = try setup.typeIn("Dinner")
        setup.controller.quickSplit(try setup.row(payment))

        let question = try #require(setup.controller.asking)
        #expect(question.match.expense.id == dinner.id)
        #expect(question.message
            == "“Dinner” for \(MoneyFormatting.magnitudeString(usdAmount(6_480))) is already split with Flat. Is it this payment?")
        // nothing is added and nothing is cleared until someone answers
        #expect(try setup.live() == [dinner.id])
        #expect(setup.status(payment) == .pending)
        #expect(setup.controller.undoNotice == nil)
        #expect(setup.controller.errorMessage == nil)
    }

    @Test func alreadyAddedLinksThePaymentAndAddsNothing() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria")
        let dinner = try setup.typeIn("Dinner")
        setup.controller.quickSplit(try setup.row(payment))
        setup.controller.link(try #require(setup.controller.asking))

        #expect(setup.controller.asking == nil)
        #expect(setup.status(payment) == .split)
        #expect(setup.inbox.payment(id: payment.id)?.expenseID == dinner.id.rawValue)
        #expect(try setup.live() == [dinner.id])
        #expect(setup.controller.undoNotice?.message == "Already added as Dinner.")
    }

    @Test func splitAnywayAddsItOnce() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria")
        let dinner = try setup.typeIn("Dinner")
        setup.controller.quickSplit(try setup.row(payment))
        setup.controller.splitAnyway(try #require(setup.controller.asking))

        #expect(setup.controller.asking == nil)
        #expect(setup.status(payment) == .split)
        #expect(try setup.live().count == 2)
        #expect(try setup.live().contains(dinner.id))
    }

    @Test func anOldAnswerNeverClearsAPaymentWhoseExpenseIsGone() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria")
        let dinner = try setup.typeIn("Dinner")
        setup.controller.quickSplit(try setup.row(payment))
        let question = try #require(setup.controller.asking)
        // deleted on another iPhone while the question was open
        try setup.services.expenses.delete(id: dinner.id)

        setup.controller.link(question)
        #expect(setup.status(payment) == .pending)
        #expect(setup.controller.errorTitle == "Couldn't Finish")
        #expect(setup.controller.errorMessage == "“Dinner” isn't there anymore, so Taqueria is still in To Split.")
    }

    @Test func anExpenseDeletedAfterLinkingIsNotMatchedAgain() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria", hoursAgo: 5)
        let dinner = try setup.typeIn("Dinner")
        #expect(setup.inbox.link(payment.id, to: dinner, services: setup.services))
        try setup.services.expenses.delete(id: dinner.id)
        // the payment was dealt with, as one whose own expense is deleted is, and it stays so
        #expect(!setup.inbox.settleRestored(services: setup.services))
        #expect(setup.status(payment) == .split)

        // the next equal payment isn't taken for it, even once it is restored
        let next = try setup.pay("Taqueria", hoursAgo: 1)
        #expect(try setup.match(next) == nil)
        try setup.services.expenses.restore(id: dinner.id)
        #expect(try setup.match(next) == nil)
    }

    // MARK: Undo

    @Test func undoingALinkNeverTouchesTheExpense() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria")
        let dinner = try setup.typeIn("Dinner")
        let stored = try #require(try setup.services.expenses.expense(id: dinner.id))
        setup.controller.quickSplit(try setup.row(payment))
        setup.controller.link(try #require(setup.controller.asking))

        setup.controller.undo()
        // typed in by hand, so an Undo here must never delete it
        #expect(try setup.services.expenses.expense(id: dinner.id) == stored)
        #expect(try setup.live() == [dinner.id])
        #expect(setup.status(payment) == .pending)
        #expect(setup.inbox.state.memory(for: payment) == nil)
        // and it stays waiting: the expense being there doesn't count it as split again
        #expect(!setup.inbox.settleRestored(services: setup.services))
        #expect(setup.status(payment) == .pending)
        // so the next swipe asks again
        setup.controller.quickSplit(try setup.row(payment))
        #expect(setup.controller.asking?.match.expense.id == dinner.id)
    }

    @Test func undoingALinkKeepsAnExpenseAnEarlierUndoTookBack() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria")
        setup.controller.quickSplit(try setup.row(payment))
        let made = try #require(setup.inbox.payment(id: payment.id)?.expenseID)
        setup.controller.undo()
        try setup.typeIn("Dinner")
        setup.controller.quickSplit(try setup.row(payment))
        setup.controller.link(try #require(setup.controller.asking))
        setup.controller.undo()
        // restored later, that expense still counts the payment as split
        #expect(setup.inbox.payment(id: payment.id)?.expenseID == made)
        try setup.services.expenses.restore(id: ExpenseID(rawValue: made))
        #expect(setup.inbox.settleRestored(services: setup.services))
        #expect(setup.status(payment) == .split)
    }

    @Test func undoAfterSplitAnywayDeletesOnlyTheNewExpense() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria")
        let dinner = try setup.typeIn("Dinner")
        setup.controller.quickSplit(try setup.row(payment))
        setup.controller.splitAnyway(try #require(setup.controller.asking))
        #expect(try setup.live().count == 2)

        setup.controller.undo()
        #expect(try setup.live() == [dinner.id])
        #expect(setup.status(payment) == .pending)
    }

    // MARK: Opening the form

    @Test func openingThePaymentAsksBeforeTheForm() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria")
        try setup.typeIn("Dinner")
        #expect(setup.controller.open(try setup.row(payment)))
        // the form only compares similar titles, so it would have saved this twice
        #expect(setup.controller.editing == nil)
        let question = try #require(setup.controller.asking)
        #expect(question.group == nil)

        setup.controller.splitAnyway(question)
        #expect(setup.controller.editing?.payment.id == payment.id)
        #expect(setup.status(payment) == .pending)
        #expect(try setup.live().count == 1)
    }

    @Test func aPaymentThatIsNewOpensTheFormAsBefore() throws {
        let setup = try Setup()
        let payment = try setup.pay("Taqueria")
        #expect(setup.controller.open(try setup.row(payment)))
        #expect(setup.controller.asking == nil)
        #expect(setup.controller.editing?.payment.id == payment.id)
    }

    // MARK: The notification's button

    @Test func aNotificationsSplitAddsNothingAndAsksInSplt() throws {
        let setup = try Setup()
        let other = SplitGroup(name: "Lisbon", currencyCode: "USD", memberIDs: [setup.me.id, setup.sam.id])
        try setup.services.groups.create(other)
        let payment = try setup.pay("Taqueria")
        let dinner = try setup.typeIn("Dinner")

        let outcome = PaymentNotificationActions.handle(
            action: PaymentNotifier.Action.split, paymentID: payment.id.uuidString,
            groupID: other.id.rawValue.uuidString, inbox: setup.inbox, store: isolatedDefaults()
        )
        #expect(outcome.link == DeepLink.payment(payment.id).url)
        #expect(!outcome.changed)
        #expect(setup.status(payment) == .pending)
        #expect(try setup.live() == [dinner.id])

        let router = Router()
        router.open(.payment(payment.id))
        setup.controller.openLinkedPayment(router: router)
        #expect(router.pendingPayment == nil)
        #expect(setup.controller.editing == nil)
        let question = try #require(setup.controller.asking)
        #expect(question.match.expense.id == dinner.id)
        // Split Anyway still means the group the button named
        setup.controller.splitAnyway(question)
        #expect(try setup.services.expenses.expenses(in: other.id, includeDeleted: false).map(\.title) == ["Taqueria"])
        #expect(try setup.live() == [dinner.id])
    }

    // MARK: Wrapping up a trip

    private func wrapUp(_ payments: [PendingPayment], in setup: Setup) -> InboxReview.WrapUp {
        InboxReview.WrapUp(trip: setup.flat, payments: payments, offeredUntil: setup.now.addingTimeInterval(14 * 86_400))
    }

    private func choices(for wrapUp: InboxReview.WrapUp, in setup: Setup) -> WrapUpChoices {
        WrapUpChoices(payments: wrapUp.payments, added: setup.controller.alreadyAdded(in: wrapUp))
    }

    @Test func aWrapUpLinksWhatLooksAddedAndNeverMarksItMine() throws {
        let setup = try Setup()
        let taxi = try setup.pay("Taxi", cents: 2_400)
        let taqueria = try setup.pay("Taqueria")
        let coffee = try setup.pay("Blue Bottle", cents: 640)
        let dinner = try setup.typeIn("Dinner")
        let wrapUp = wrapUp([taxi, taqueria, coffee], in: setup)
        var choices = choices(for: wrapUp, in: setup)
        #expect(choices.kept == [taxi.id, coffee.id])
        #expect(choices.added[taqueria.id]?.expense.id == dinner.id)
        choices.kept.remove(coffee.id)

        let done = setup.controller.wrapUp(wrapUp, choices: &choices)
        #expect(done)
        #expect(setup.status(taqueria) == .split)
        #expect(setup.inbox.payment(id: taqueria.id)?.expenseID == dinner.id.rawValue)
        #expect(setup.status(coffee) == .dismissed)
        #expect(try setup.services.expenses.expenses(in: setup.flat.id, includeDeleted: false).map(\.title).sorted() == ["Dinner", "Taxi"])
        // nobody chose where the taqueria goes, so nothing is learned about it
        #expect(setup.inbox.state.memory(for: taqueria) == nil)
    }

    @Test func tickingOneThatLooksAddedSplitsItAllTheSame() throws {
        let setup = try Setup()
        let taqueria = try setup.pay("Taqueria")
        try setup.typeIn("Dinner")
        let wrapUp = wrapUp([taqueria], in: setup)
        var choices = choices(for: wrapUp, in: setup)
        #expect(choices.kept.isEmpty)
        choices.kept.insert(taqueria.id)
        let done = setup.controller.wrapUp(wrapUp, choices: &choices)
        #expect(done)
        #expect(try setup.live().count == 2)
    }

    @Test func aWrapUpWithTwoEqualPaymentsAndOneExpenseStillAddsTheOther() throws {
        let setup = try Setup()
        let first = try setup.pay("Taqueria", hoursAgo: 5)
        let second = try setup.pay("Taqueria", hoursAgo: 2)
        let dinner = try setup.typeIn("Dinner", hoursAgo: 2)
        let wrapUp = wrapUp([second, first], in: setup)
        var choices = choices(for: wrapUp, in: setup)
        #expect(choices.kept == [first.id])
        let done = setup.controller.wrapUp(wrapUp, choices: &choices)
        #expect(done)
        #expect(setup.inbox.payment(id: second.id)?.expenseID == dinner.id.rawValue)
        #expect(setup.status(first) == .split)
        #expect(try setup.live().count == 2)
    }

    @Test func anExpenseThatCameOrWentWhileTheWrapUpWasOpenIsShownFirst() throws {
        let setup = try Setup()
        let taqueria = try setup.pay("Taqueria")
        let wrapUp = wrapUp([taqueria], in: setup)
        var choices = choices(for: wrapUp, in: setup)
        #expect(choices.kept == [taqueria.id])

        // your other iPhone syncs the dinner in: nothing is saved and the sheet unticks it
        let dinner = try setup.typeIn("Dinner")
        let first = setup.controller.wrapUp(wrapUp, choices: &choices)
        #expect(!first)
        #expect(choices.kept.isEmpty)
        #expect(choices.added[taqueria.id]?.expense.id == dinner.id)
        #expect(try setup.live() == [dinner.id])
        #expect(setup.controller.errorMessage == nil)

        // and gone again: it is ticked, never marked Mine unasked
        try setup.services.expenses.delete(id: dinner.id)
        let second = setup.controller.wrapUp(wrapUp, choices: &choices)
        #expect(!second)
        #expect(choices.kept == [taqueria.id])
        #expect(choices.added.isEmpty)
        #expect(setup.status(taqueria) == .pending)

        let third = setup.controller.wrapUp(wrapUp, choices: &choices)
        #expect(third)
        #expect(setup.status(taqueria) == .split)
    }
}
