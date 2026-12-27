import Foundation
import SpltCore
import Testing
@testable import Splt

/// Every field a fill sets shows the sparkle until the person changes it. A default never does.
@Suite("Expense form filled fields")
@MainActor
struct ExpenseFormFilledFieldsTests {
    private func usd(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "USD") }
    private func eur(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "EUR") }

    private func day(_ offset: Int, from date: Date) throws -> Date {
        try #require(Calendar.current.date(byAdding: .day, value: offset, to: date))
    }

    /// "Dinner €60 on that day, Sam paid", as the parser would read it.
    private func note(paidBy payer: QuickAddPayer? = .person("Sam"), amount: Money? = nil, on day: Date? = nil) -> QuickAddDraft {
        var draft = QuickAddDraft()
        draft.title = "Dinner"
        draft.amount = amount ?? eur(6000)
        draft.payer = payer
        draft.date = day
        return draft
    }

    private func receipt(_ total: Money, on day: Date? = nil) -> ParsedReceipt {
        var parsed = ParsedReceipt(currencyCode: total.currencyCode)
        parsed.items = [ReceiptLineItem(name: "Pasta", quantity: 1, unitPrice: nil, total: total)]
        parsed.total = total
        parsed.date = day
        return parsed
    }

    /// Says one sentence, then waits for a stop.
    private actor Speaker: Dictating {
        let words: String
        private var continuation: AsyncStream<DictationEvent>.Continuation?
        init(_ words: String) {
            self.words = words
        }
        func requestPermission() async -> DictationPermission { .granted }
        func start(locale: Locale) async -> AsyncStream<DictationEvent> {
            let (stream, continuation) = AsyncStream<DictationEvent>.makeStream()
            self.continuation = continuation
            continuation.yield(.heard(words))
            return stream
        }
        func stop() async {
            continuation?.finish()
            continuation = nil
        }
    }

    // MARK: Each way to fill

    @Test func aDescriptionMarksWhatItSets() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        #expect(model.filledFields.isEmpty)
        model.apply(quickAdd: note(on: try day(-3, from: model.date)))
        #expect(model.filledFields == [.date, .currency, .payer])
    }

    @Test func aTypedTitleMarksWhatItSets() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.title = "Dinner €60, Sam paid"
        await model.fillFromTitleIfDescribed()
        #expect(model.currencyCode == "EUR")
        #expect(model.payer.single == harness.sam)
        #expect(model.filledFields == [.currency, .payer])
    }

    @Test func aPastedBankTextMarksWhatItSets() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let written = try day(-3, from: model.date).formatted(.dateTime.month(.abbreviated).day().locale(Locale(identifier: "en_US")))
        await model.fill(fromPasted: "Card ending 9921 charged €7.25 at CORNERSTORE 22 on \(written).")
        #expect(model.total == eur(725))
        #expect(model.filledFields == [.date, .currency])

        model.undoFill()
        #expect(model.currencyCode == "USD")
        #expect(model.filledFields.isEmpty)
    }

    @Test func aScanMarksWhatItSetsAndUndoClearsIt() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let opened = model.date
        model.amountText = "40.00"
        model.apply(receipt: receipt(eur(2000), on: try day(-2, from: opened)))
        #expect(model.filledFields == [.date, .currency])

        model.undoFill()
        #expect(model.date == opened)
        #expect(model.currencyCode == "USD")
        #expect(model.filledFields.isEmpty)
    }

    @Test func dictationMarksWhatItSets() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let controller = DictationController(service: Speaker("Dinner €60, Sam paid"))
        // as the title field does it: the words land in the title, and the end of dictation fills from it
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            controller.toggle(locale: Locale(identifier: "en_US"), update: { words in
                model.title = words
                controller.stop()
            }, finished: { done.resume() })
        }
        await model.fillFromTitleIfDescribed()
        #expect(model.payer.single == harness.sam)
        #expect(model.filledFields == [.currency, .payer])
    }

    @Test func aToSplitPaymentMarksWhatItSets() throws {
        let harness = try ExpenseFormHarness()
        let now = harness.fixture.clock.start
        func form(paying amount: Money, on date: Date) -> ExpenseFormModel {
            let payment = PendingPayment(id: UUID(), merchant: "Blue Bottle", amount: amount, date: date, source: .wallet)
            let editing = InboxEditing(payment: payment, groupID: harness.fixture.group.id, category: .drinks)
            return harness.newExpense(prefill: editing.draft)
        }
        let abroad = form(paying: eur(640), on: try day(-3, from: now))
        #expect(abroad.filledFields == [.date, .currency])
        #expect(abroad.autoCategory == .drinks)
        // opening it is not an edit
        #expect(!abroad.isDirty)

        // paid earlier today in the group's currency: the form would have said the same by itself
        let home = form(paying: usd(640), on: Calendar.current.startOfDay(for: now))
        #expect(home.filledFields.isEmpty)
    }

    // MARK: What shows none

    @Test func aFillThatChangesNothingMarksNothing() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.apply(quickAdd: note(paidBy: .me, amount: usd(6000), on: model.date))
        #expect(model.payer.single == harness.me)
        #expect(model.filledFields.isEmpty)
        model.apply(receipt: receipt(usd(2700), on: model.date))
        #expect(model.filledFields.isEmpty)
    }

    @Test func aSavedOrCopiedExpenseOpensWithoutMarks() throws {
        let harness = try ExpenseFormHarness()
        let old = Expense(
            groupID: harness.fixture.group.id, title: "Dinner", total: eur(6000),
            date: try day(-3, from: harness.fixture.clock.start), category: .dining, paidBy: harness.sam,
            split: .equal(participants: harness.fixture.everyone)
        )
        try harness.fixture.services.expenses.add(old)
        #expect(harness.editor(for: old.id).filledFields.isEmpty)

        let copy = harness.newExpense(prefill: ExpenseDraft(copying: old))
        #expect(copy.currencyCode == "EUR")
        #expect(copy.payer.single == harness.sam)
        #expect(copy.filledFields.isEmpty)
    }

    @Test func aMarkIsNotAnUnsavedChange() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.filledFields = [.date, .currency, .payer]
        #expect(!model.isDirty)
    }

    // MARK: Changes by hand

    @Test func changingAFieldByHandClearsItsMarkOnly() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let filledDay = try day(-3, from: model.date)
        model.apply(quickAdd: note(on: filledDay))

        model.date = try day(-5, from: model.date)
        #expect(model.filledFields == [.currency, .payer])
        // picking the filled day again is still the person's pick
        model.date = filledDay
        #expect(model.filledFields == [.currency, .payer])

        model.changeCurrency(to: "GBP")
        #expect(model.filledFields == [.payer])
        model.makeSolePayer(harness.priya)
        #expect(model.filledFields.isEmpty)
    }

    @Test func everyWayToChangeWhoPaidClearsTheMark() throws {
        let harness = try ExpenseFormHarness()
        let changes: [(String, (ExpenseFormModel) -> Void)] = [
            ("paid by", { $0.makeSolePayer(harness.sam) }),
            ("picker", { $0.selectPayer(harness.priya) }),
            ("also paid", { $0.toggleAlsoPaid(harness.priya) }),
            ("several", { $0.setMultiplePayers(true) })
        ]
        for (name, change) in changes {
            let model = harness.newExpense()
            model.apply(quickAdd: note())
            #expect(model.filledFields.contains(.payer), "\(name)")
            change(model)
            #expect(!model.filledFields.contains(.payer), "\(name)")
        }
    }

    // MARK: Undo and a group switch

    @Test func undoKeepsTheMarkOfAnEarlierFill() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let noted = try day(-3, from: model.date)
        model.apply(quickAdd: note(on: noted))
        model.apply(receipt: receipt(usd(2700), on: try day(-1, from: model.date)))
        #expect(model.currencyCode == "USD")

        // the note's day, currency and payer are back, and all three came from the note
        model.undoFill()
        #expect(Calendar.current.isDate(model.date, inSameDayAs: noted))
        #expect(model.currencyCode == "EUR")
        #expect(model.filledFields == [.date, .currency, .payer])
    }

    @Test func undoLeavesAFieldChangedSinceUnmarked() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.apply(quickAdd: note(on: try day(-3, from: model.date)))
        let picked = try day(-5, from: model.date)
        model.date = picked
        // choosing the filled payer again makes them the person's own choice
        model.makeSolePayer(harness.sam)
        #expect(model.canUndoFill)

        model.undoFill()
        #expect(model.date == picked)
        #expect(model.payer.single == harness.sam)
        #expect(model.currencyCode == "USD")
        #expect(model.filledFields.isEmpty)
    }

    @Test func aGroupSwitchKeepsTheMarkOfWhatItKeeps() throws {
        let harness = try ExpenseFormHarness()
        let other = SplitGroup(name: "Trip", currencyCode: "GBP", memberIDs: [harness.me, harness.sam])
        try harness.fixture.services.groups.create(other)
        let model = harness.newExpense()
        model.apply(quickAdd: note(on: try day(-3, from: model.date)))
        model.switchGroup(to: other.id)
        // the day and the euros came along; who paid starts over as you
        #expect(model.currencyCode == "EUR")
        #expect(model.payer.single == harness.me)
        #expect(model.filledFields == [.date, .currency])
    }
}
