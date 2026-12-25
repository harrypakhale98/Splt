import Foundation
import SpltCore
import Testing
@testable import Splt

/// The form never moves money on its own: switching methods, undoing a fill, scanning and
/// duplicating all leave everyone owing what they owed, and refunds read as refunds.
@Suite("Expense form accuracy")
@MainActor
struct ExpenseFormAccuracyTests {
    private func usd(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "USD") }

    /// What each of me, Sam and Priya owes now, in cents.
    private func owed(_ model: ExpenseFormModel, _ harness: ExpenseFormHarness) -> [Int64] {
        let byPerson = Dictionary(uniqueKeysWithValues: model.sharePreview.map { ($0.person.id, $0.amount.minorUnits) })
        return [harness.me, harness.sam, harness.priya].map { byPerson[$0] ?? 0 }
    }

    /// A form split by exact amounts between me, Sam and Priya.
    private func exactSplit(_ harness: ExpenseFormHarness, total: String, _ amounts: [String]) -> ExpenseFormModel {
        let model = harness.filledDinner()
        model.amountText = total
        model.split.method = .exact
        for (person, text) in zip([harness.me, harness.sam, harness.priya], amounts) { model.split.exact[person] = text }
        return model
    }

    // MARK: Switching to shares

    @Test func switchingToSharesGivesNoShareToSomeoneWhoOwesNothing() throws {
        let harness = try ExpenseFormHarness()
        let model = exactSplit(harness, total: "100", ["100", "0", "0"])
        model.selectMethod(.shares)
        #expect(model.split.method == .shares)
        #expect(owed(model, harness) == [10000, 0, 0])
        #expect(model.split.weights[harness.sam] == "0")
    }

    @Test func switchingToSharesKeepsAPercentSplitWithSomeoneAtZero() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.filledDinner()
        model.amountText = "100"
        model.split.method = .percentage
        model.split.percent = [harness.me: "50", harness.sam: "50", harness.priya: "0"]
        model.selectMethod(.shares)
        #expect(model.split.method == .shares)
        #expect(owed(model, harness) == [5000, 5000, 0])
    }

    @Test func sharesThatWouldMoveMoneyKeepTheMethodAndSaySo() throws {
        let harness = try ExpenseFormHarness()
        let model = exactSplit(harness, total: "100", ["55.50", "44.50", "0"])
        model.selectMethod(.shares)
        #expect(model.split.method == .exact)
        #expect(owed(model, harness) == [5550, 4450, 0])
        #expect(model.methodNotice == "These amounts don't fit a few whole shares, so the split stays as it is.")
        // the line goes once the split changes
        model.split.exact[harness.me] = "55.00"
        #expect(model.methodNotice == nil)
    }

    @Test func switchingToSharesNeverMovesMoney() throws {
        let harness = try ExpenseFormHarness()
        var moved = 0
        for total: Int64 in stride(from: 1001, through: 300_000, by: 4_999) {
            for cut in stride(from: Int64(0), through: total, by: Int(max(total / 11, 1))) {
                let model = exactSplit(
                    harness, total: AmountInput.text(for: usd(total), locale: Locale(identifier: "en_US")),
                    [usd(cut), usd(total - cut), usd(0)].map { AmountInput.text(for: $0, locale: Locale(identifier: "en_US")) }
                )
                let before = owed(model, harness)
                model.selectMethod(.shares)
                if owed(model, harness) != before { moved += 1 }
            }
        }
        #expect(moved == 0)
    }

    // MARK: Switching to percentages

    @Test func percentagesThatWouldMoveCentsKeepTheAmounts() throws {
        let harness = try ExpenseFormHarness()
        let model = exactSplit(harness, total: "2789.65", ["1000.00", "1789.65", "0"])
        model.selectMethod(.percentage)
        #expect(model.split.method == .exact)
        #expect(owed(model, harness) == [100_000, 178_965, 0])
        #expect(model.methodNotice == "These amounts don't fit exact percentages, so the split stays as it is.")
    }

    @Test func amountsThatFitPercentagesStillSwitch() throws {
        let harness = try ExpenseFormHarness()
        let model = exactSplit(harness, total: "100", ["60", "40", "0"])
        model.selectMethod(.percentage)
        #expect(model.split.method == .percentage)
        #expect(owed(model, harness) == [6000, 4000, 0])
        #expect(model.methodNotice == nil)
    }

    @Test func anEqualSplitThatPercentagesCantKeepSwitchesWithANote() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.filledDinner()
        model.amountText = "100.01"
        let before = owed(model, harness)
        // the percentages the switch would write charge someone a cent more than the equal split
        let people = model.barPeople.map(\.id)
        let percentages = try SplitCalculator.calculate(
            .percentages(basisPoints: Dictionary(uniqueKeysWithValues: zip(people, model.barFractions()))), total: usd(10_001)
        )
        let equal = try SplitCalculator.calculate(.equal(participants: Set(people)), total: usd(10_001))
        #expect(people.map { percentages.share(for: $0) } != people.map { equal.share(for: $0) })

        model.selectMethod(.percentage)
        #expect(model.split.method == .percentage)
        #expect(owed(model, harness) != before)
        #expect(model.methodNotice == "An equal split doesn't fit exact percentages, so the amounts changed by a few cents.")
        // the note goes once the split is changed again
        model.selectMethod(.equal)
        #expect(model.methodNotice == nil)
    }

    @Test func draggingAnEqualBarThatPercentagesCantKeepStillSwitches() throws {
        let harness = try ExpenseFormHarness()
        let dragged = harness.filledDinner()
        dragged.amountText = "100.01"
        #expect(dragged.dragDivider(0, toFraction: 0.5) != nil)
        #expect(dragged.split.method == .percentage)
        #expect(dragged.issue == nil)

        let stepped = harness.filledDinner()
        stepped.amountText = "100.01"
        #expect(stepped.adjustShare(of: harness.me, increase: true))
        #expect(stepped.split.method == .percentage)
        #expect(stepped.issue == nil)
    }

    @Test func switchingToPercentagesNeverMovesMoney() throws {
        let harness = try ExpenseFormHarness()
        let locale = Locale(identifier: "en_US")
        var moved = 0
        for total: Int64 in stride(from: 1001, through: 500_000, by: 9_973) {
            for cut in stride(from: Int64(1), to: total, by: Int(max(total / 13, 1))) {
                let model = exactSplit(
                    harness, total: AmountInput.text(for: usd(total), locale: locale),
                    [usd(cut), usd(total - cut), usd(0)].map { AmountInput.text(for: $0, locale: locale) }
                )
                let before = owed(model, harness)
                model.selectMethod(.percentage)
                if owed(model, harness) != before { moved += 1 }
            }
        }
        #expect(moved == 0)
    }

    // MARK: Refunds

    @Test func undoingAPasteKeepsARefundARefund() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Return", total: usd(-2000)))
        #expect(model.total == usd(-2000))
        await model.fill(fromPasted: "You spent $42.50 at NOBU MALIBU on your card ending 1234.")
        #expect(model.total == usd(4250))

        model.undoFill()
        #expect(model.isRefund)
        #expect(model.total == usd(-2000))
    }

    @Test func aDescribedAmountMakesARefundAPurchase() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Return", total: usd(-2000)))
        var draft = QuickAddDraft()
        draft.title = "Dinner"
        draft.amount = usd(6000)
        model.apply(quickAdd: draft)
        #expect(!model.isRefund)
        #expect(model.total == usd(6000))

        model.undoFill()
        #expect(model.isRefund)
        #expect(model.total == usd(-2000))
    }

    @Test func aScannedReceiptMakesARefundAPurchase() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Return", total: usd(-2000)))
        var parsed = ParsedReceipt(currencyCode: "USD")
        parsed.items = [
            ReceiptLineItem(name: "Pasta", quantity: 1, unitPrice: nil, total: usd(1800)),
            ReceiptLineItem(name: "Wine", quantity: 1, unitPrice: nil, total: usd(900))
        ]
        parsed.total = usd(2700)
        model.apply(receipt: parsed)
        #expect(!model.isRefund)
        #expect(model.total == usd(2700))

        for item in model.split.items { model.assignEveryone(to: item.id) }
        #expect(model.issue == nil)
    }

    @Test func turningARefundIntoAPurchaseIsAnEdit() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Return", total: usd(-2000)))
        #expect(!model.isDirty)
        model.isRefund = false
        #expect(model.isDirty)
    }

    @Test func aRefundSplitsByAmountsTypedWithoutAMinus() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Return", total: usd(-6000)))
        model.split.method = .exact
        model.split.exact = [harness.me: "30", harness.sam: "20", harness.priya: "10"]
        #expect(model.splitRemaining == usd(0))
        #expect(model.issue == nil)
        #expect(owed(model, harness) == [-3000, -2000, -1000])
    }

    @Test func aRefundSplitByAmountsSaves() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Return", total: usd(-6000)))
        model.split.method = .exact
        model.split.exact = [harness.me: "30", harness.sam: "20", harness.priya: "10"]
        let saved = try model.save()
        #expect(saved.total == usd(-6000))
        #expect(saved.split == .exact(amounts: [harness.me: usd(-3000), harness.sam: usd(-2000), harness.priya: usd(-1000)]))
    }

    @Test func aRefundSplitsBetweenPayersTypedWithoutAMinus() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Return", total: usd(-6000)))
        model.setMultiplePayers(true)
        model.payer.selected = [harness.me, harness.sam]
        model.setPayerAmount("40", for: harness.me)
        model.setPayerAmount("20", for: harness.sam)
        #expect(model.payerRemaining == usd(0))
        #expect(model.issue == nil)
        let saved = try model.save()
        #expect(saved.payers == [harness.me: usd(-4000), harness.sam: usd(-2000)])
    }

    @Test func adjustmentsThatWouldHaveSomeonePayOnARefundSaySo() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Return", total: usd(-6000)))
        model.split.method = .adjustment
        model.split.adjustments = [harness.priya: "50"]
        #expect(model.issue == .owingOnRefund(name: "Priya"))
        #expect(model.blockingReason == "The adjustments leave Priya owing money on a refund.")
    }

    @Test func aRefundShareReadsAsMoneyBack() throws {
        let harness = try ExpenseFormHarness()
        let locale = Locale(identifier: "en_US")
        let refund = Expense(
            title: "Return", total: usd(-4000), date: harness.fixture.clock.start, paidBy: harness.sam,
            split: .equal(participants: [harness.me, harness.sam])
        )
        // Sam has the money back, and half of it is yours
        let summary = ExpenseRowSummary(expense: refund, currentPerson: harness.me, names: [harness.sam: "Sam"])
        let spoken = ExpenseRowView.accessibilityText(expense: refund, summary: summary, locale: locale)
        #expect(spoken.contains("Sam paid refund $40.00"))
        #expect(spoken.contains("you lent $20.00"))
        #expect(SignedAmount.text(usd(-2000), locale: locale) == "\u{2212}$20.00")
        #expect(SharePreviewSection.spokenRow(name: "Sam", amount: usd(-2000), locale: locale) == "Sam pays minus $20.00")
        #expect(SharePreviewSection.spokenRow(name: "Sam", amount: usd(2000), locale: locale) == "Sam pays $20.00")
    }

    // MARK: Scanning and duplicating

    @Test func aReceiptInAnotherCurrencySaysSo() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        var parsed = ParsedReceipt(currencyCode: "EUR")
        parsed.items = [ReceiptLineItem(name: "Pasta", quantity: 1, unitPrice: nil, total: Money(minorUnits: 2000, currencyCode: "EUR"))]
        model.apply(receipt: parsed)
        #expect(model.currencyCode == "EUR")
        #expect(model.scanNotice?.contains("The currency is now EUR, from the receipt.") == true)

        model.apply(receipt: parsed)
        #expect(model.scanNotice?.contains("The currency is now") == false)
    }

    @Test func saveWaitsForAReceiptScan() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.filledDinner()
        #expect(model.canSave)
        model.isScanning = true
        #expect(!model.canSave)
        #expect(throws: (any Error).self) { try model.save() }
    }

    @Test func aDuplicateInTheOldGroupIsNotShownAfterSwitchingGroup() throws {
        let harness = try ExpenseFormHarness()
        try harness.fixture.addExpense("Dinner", cents: 6000)
        let other = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [harness.me, harness.sam, harness.priya])
        try harness.fixture.services.groups.create(other)
        let model = harness.filledDinner()
        model.refreshDuplicates()
        #expect(model.possibleDuplicates.count == 1)

        let key = model.refreshKey
        model.switchGroup(to: other.id)
        #expect(model.currencyCode == "USD")
        #expect(model.refreshKey != key)
        #expect(model.possibleDuplicates.isEmpty)
        model.refreshDuplicates()
        #expect(model.possibleDuplicates.isEmpty)
    }

    @Test func aDuplicateWhosePayerLeftAsksWhoPaid() throws {
        let harness = try ExpenseFormHarness()
        let gone = PersonID()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Taxi", total: usd(1200), payers: [gone: usd(1200)]))
        #expect(model.payer.single == nil)
        #expect(model.issue == .noPayer)
    }

    // MARK: Trip currency

    @Test func aTripThatHasEndedStartsInTheGroupCurrency() throws {
        let harness = try ExpenseFormHarness()
        let now = harness.fixture.clock.start
        let day: TimeInterval = 86_400
        let ended = SplitGroup(
            name: "Lisbon", currencyCode: "USD", kind: .trip, memberIDs: [harness.me, harness.priya],
            tripStart: now - 10 * day, tripEnd: now - 3 * day
        )
        let underway = SplitGroup(
            name: "Rome", currencyCode: "USD", kind: .trip, memberIDs: [harness.me, harness.priya],
            tripStart: now - 3 * day, tripEnd: now + 3 * day
        )
        for group in [ended, underway] {
            try harness.fixture.services.groups.create(group)
            harness.defaults.set("EUR", forKey: ExpenseFormModel.lastCurrencyKey(for: group.id))
        }
        #expect(harness.newExpense(in: ended.id).currencyCode == "USD")
        #expect(harness.newExpense(in: underway.id).currencyCode == "EUR")
    }
}
