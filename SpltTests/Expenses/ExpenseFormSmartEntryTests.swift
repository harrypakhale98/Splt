import Foundation
import SpltCore
import Testing
import UIKit
@testable import Splt

@Suite("Expense form smart entry")
@MainActor
struct ExpenseFormSmartEntryTests {
    private func usd(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "USD") }

    @Test func aNoteFillsTheForm() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.describeText = "Taxi 30 with Sam, I paid"
        await model.fillFromNote()

        #expect(model.amountText == "30.00")
        #expect(model.title.localizedCaseInsensitiveContains("taxi"))
        #expect(model.participants == [harness.me, harness.sam])
        #expect(model.payer.single == harness.me)
        #expect(model.filledNotice != nil)
        #expect(model.canSave)
    }

    @Test func aNamedPayerIsChosen() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.describeText = "Dinner 90 with Sam and Priya, Sam paid"
        await model.fillFromNote()
        #expect(model.payer.single == harness.sam)
        #expect(model.participants == harness.fixture.everyone)
    }

    @Test func peopleOutsideTheGroupAreReported() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        var draft = QuickAddDraft()
        draft.title = "Pizza"
        draft.amount = usd(2400)
        draft.participantNames = ["Sam", "Zed"]
        model.apply(quickAdd: draft)
        #expect(model.unmatchedNames == ["Zed"])
        #expect(model.participants == [harness.me, harness.sam])
    }

    @Test func exactAmountsFromANoteShareTheRestEqually() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        var draft = QuickAddDraft()
        draft.title = "Dinner"
        draft.amount = usd(9000)
        draft.participantNames = ["Sam", "Priya"]
        draft.splitHint = .exactAmounts([QuickAddShare(name: "Priya", amount: usd(2000))])
        model.apply(quickAdd: draft)

        #expect(model.split.method == .exact)
        #expect(model.issue == nil)
        let byPerson = Dictionary(uniqueKeysWithValues: model.sharePreview.map { ($0.person.id, $0.amount) })
        #expect(byPerson[harness.priya] == usd(2000))
        #expect(byPerson[harness.me] == usd(3500))
        #expect(byPerson[harness.sam] == usd(3500))
    }

    @Test func adjustmentsFromANoteAreApplied() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        var draft = QuickAddDraft()
        draft.title = "Dinner"
        draft.amount = usd(6000)
        draft.splitHint = .adjustments([QuickAddShare(name: "Priya", amount: usd(-1000))])
        model.apply(quickAdd: draft)
        #expect(model.split.method == .adjustment)
        #expect(model.split.adjustments[harness.priya] == "-10.00")
        #expect(model.issue == nil)
    }

    @Test func anEmptyNoteChangesNothing() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.apply(quickAdd: QuickAddDraft())
        #expect(model.amountText.isEmpty)
        #expect(model.filledNotice != nil)
    }

    @Test func theTitleSetsTheCategoryByItself() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.title = "Uber to the airport"
        model.titleDidChange()
        // waits for the detector itself: it may ask the on-device model, so a fixed sleep was sometimes too short
        await model.categoryTask?.value
        #expect(model.category == .transport)
        #expect(model.autoCategory == .transport)
        #expect(model.offeredCategory == nil)
    }

    @Test func aNewTitleReplacesAnAutomaticCategory() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.title = "Pizza"
        model.detectCategory(delay: .zero)
        await model.categoryTask?.value
        #expect(model.category == .dining)

        model.title = "Hotel night"
        model.detectCategory(delay: .zero)
        await model.categoryTask?.value
        #expect(model.category == .lodging)

        // nothing fits the new title, so the old guess does not stay
        model.title = "Qwxz"
        model.detectCategory(delay: .zero)
        await model.categoryTask?.value
        #expect(model.category == .general)
        #expect(model.autoCategory == nil)
    }

    @Test func aCategoryPickedByHandIsOnlyOfferedTo() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.pickCategory(.gifts)
        model.title = "Uber to the airport"
        model.detectCategory(delay: .zero)
        await model.categoryTask?.value
        #expect(model.category == .gifts)
        #expect(model.offeredCategory == .transport)
        model.acceptSuggestedCategory()
        #expect(model.category == .transport)
        #expect(model.offeredCategory == nil)
    }

    @Test func aDescriptionOnlyOffersACategoryPickedByHand() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.pickCategory(.gifts)
        var draft = QuickAddDraft()
        draft.title = "Taxi"
        draft.amount = usd(3000)
        draft.category = .transport
        model.apply(quickAdd: draft)
        #expect(model.category == .gifts)
        #expect(model.categoryPickedByHand)
        #expect(model.offeredCategory == .transport)
    }

    @Test func aDescriptionSetsACategoryNobodyPicked() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        var draft = QuickAddDraft()
        draft.title = "Taxi"
        draft.amount = usd(3000)
        draft.category = .transport
        model.apply(quickAdd: draft)
        #expect(model.category == .transport)
        #expect(model.autoCategory == .transport)
        #expect(!model.categoryPickedByHand)
        #expect(model.offeredCategory == nil)
    }

    @Test func aPrefilledTitleGetsACategoryWithoutCountingAsAnEdit() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Starbucks", total: usd(640)))
        await model.categoryTask?.value
        #expect(model.category == .drinks)
        #expect(!model.isDirty)
    }

    @Test func aPrefilledCategoryIsKept() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Starbucks", total: usd(640), category: .gifts))
        await model.categoryTask?.value
        #expect(model.category == .gifts)
    }

    @Test func categoryHintsMapOntoAppCategories() {
        #expect(ExpenseCategory(.food) == .dining)
        #expect(ExpenseCategory(.lodging) == .lodging)
        #expect(ExpenseCategory(.other) == .other)
        #expect(Set(ExpenseCategoryHint.allCases.map { ExpenseCategory($0) }).count >= 10)
    }

    @Test func aScannedReceiptOpensTheItemizedEditor() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        var receipt = ParsedReceipt(currencyCode: "USD")
        receipt.merchant = "Corner Cafe"
        receipt.items = [
            ReceiptLineItem(name: "Pasta", quantity: 1, unitPrice: nil, total: usd(1200)),
            ReceiptLineItem(name: "Wine", quantity: 1, unitPrice: nil, total: usd(800))
        ]
        receipt.tax = usd(200)
        receipt.tip = usd(300)
        receipt.total = usd(2500)
        model.apply(receipt: receipt)

        #expect(model.split.method == .itemized)
        #expect(model.title == "Corner Cafe")
        #expect(model.amountText == "25.00")
        #expect(model.split.items.count == 2)
        #expect(model.split.taxText == "2.00")
        #expect(model.issue == .itemWithoutPeople(name: "Pasta"))

        for item in model.split.items { model.assignEveryone(to: item.id) }
        #expect(model.issue == nil)
    }

    @Test func extraChargesBecomeTaxOrDiscount() throws {
        let harness = try ExpenseFormHarness()
        let fee = harness.newExpense()
        var receipt = ParsedReceipt(currencyCode: "USD")
        receipt.items = [ReceiptLineItem(name: "Soup", quantity: 1, unitPrice: nil, total: usd(1000))]
        receipt.otherCharges = usd(150)
        receipt.total = usd(1150)
        fee.apply(receipt: receipt)
        #expect(fee.split.taxText == "1.50")

        let discount = harness.newExpense()
        receipt.otherCharges = usd(-200)
        receipt.total = usd(800)
        discount.apply(receipt: receipt)
        #expect(discount.split.discountText == "2.00")
        #expect(discount.split.taxText.isEmpty)
    }

    private struct BlankScanner: ReceiptScanning {
        func scan(_ images: [CGImage]) async -> ParsedReceipt { ParsedReceipt(currencyCode: "USD") }
    }

    private func page(height: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 200, height: height), format: format).jpegData(withCompressionQuality: 0.9) { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: height))
        }
    }

    @Test func aScanOfSeveralPagesKeepsEveryPageInThePhoto() async throws {
        let harness = try ExpenseFormHarness()
        var dependencies = harness.dependencies
        dependencies.scanner = { _ in BlankScanner() }
        let model = ExpenseFormModel(
            mode: .add(groupID: harness.fixture.group.id, prefill: nil), services: harness.fixture.services, dependencies: dependencies
        )
        await model.importReceipt(pages: [page(height: 300), page(height: 200)])
        let photo = try #require(model.receipt.pendingImage.flatMap { UIImage(data: $0)?.cgImage })
        #expect(photo.width == 200)
        #expect(photo.height == 500)
    }

    @Test func aReceiptWithNoItemsOnlyAddsANotice() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.apply(receipt: ParsedReceipt(currencyCode: "USD"))
        #expect(model.split.method == .equal)
        #expect(model.scanNotice != nil)
    }

    @Test func otherCurrenciesShowTheGroupValue() throws {
        let harness = try ExpenseFormHarness()
        var group = harness.fixture.group
        group.pinnedRate = PinnedRate(from: "EUR", to: "USD", rate: Decimal(string: "1.1")!)
        try harness.fixture.services.groups.update(group)

        let model = harness.newExpense()
        #expect(model.convertedTotal == nil)
        model.changeCurrency(to: "eur")
        model.amountText = "100"
        #expect(model.currencyCode == "EUR")
        #expect(model.convertedTotal == usd(11_000))
        #expect(model.rateText != nil)
        #expect(!model.lacksRate)

        model.changeCurrency(to: "GBP")
        #expect(model.convertedTotal == nil)
        #expect(model.lacksRate)
    }

    // MARK: The title as "Describe it"

    @Test func aDescribedTitleFillsTheForm() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.title = "Taxi 30 with Sam, I paid"
        await model.fillFromTitleIfDescribed()

        #expect(model.amountText == "30.00")
        #expect(model.title.localizedCaseInsensitiveContains("taxi"))
        #expect(!model.title.contains("30"))
        #expect(model.participants == [harness.me, harness.sam])
        #expect(model.filledNotice != nil)
    }

    @Test func aPlainTitleIsLeftAlone() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let everyone = model.participants
        model.title = "Groceries"
        await model.fillFromTitleIfDescribed()

        #expect(model.title == "Groceries")
        #expect(model.amountText.isEmpty)
        #expect(model.participants == everyone)
        #expect(model.filledNotice == nil)
    }

    @Test func aNumberInTheTitleKeepsATypedAmount() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.amountText = "12.00"
        model.title = "Room 101"
        await model.fillFromTitleIfDescribed()
        #expect(model.title == "Room 101")
        #expect(model.amountText == "12.00")

        model.title = "Dinner 60 with Sam"
        await model.fillFromTitleIfDescribed()
        #expect(model.amountText == "12.00")
        #expect(model.participants == [harness.me, harness.sam])
        #expect(model.title.localizedCaseInsensitiveContains("dinner"))
    }

    @Test func aNameAloneIsStillATitle() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.amountText = "40.00"
        #expect(!model.titleReadsAsDescription("Sam's birthday"))
        #expect(model.titleReadsAsDescription("Cake with Sam"))
        #expect(!model.titleReadsAsDescription("Cake with Zed"))
    }

    @Test func plainTitlesWithNumbersStayTitles() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        for title in ["7-Eleven", "2 coffees", "Uber to Terminal 2", "Room 101", "Pizza for 4"] {
            #expect(!model.titleReadsAsDescription(title), "\(title) should stay a title")
        }
        #expect(model.titleReadsAsDescription("Taxi €30"))
        #expect(model.titleReadsAsDescription("Taxi 30 EUR"))
        #expect(model.titleReadsAsDescription("Dinner 60 with Bob"))
    }

    @Test func peopleChosenByHandStay() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.amountText = "40.00"
        model.toggleParticipant(harness.priya)
        let chosen = model.participants
        model.title = "Pizza with Sam"
        await model.fillFromTitleIfDescribed()

        #expect(model.participants == chosen)
        #expect(model.amountText == "40.00")
        #expect(model.filledNotice?.contains("Kept the people you chose") == true)
    }

    @Test func aTitleFillsOnlyOnce() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.amountText = "40.00"
        model.title = "Cake with Sam"
        await model.fillFromTitleIfDescribed()
        #expect(model.participants == [harness.me, harness.sam])
        let fills = model.fillCount

        // leaving the field again, with the title the fill left, reads nothing a second time
        model.selectEveryone()
        await model.fillFromTitleIfDescribed()
        #expect(model.fillCount == fills)
        #expect(model.participants == harness.fixture.everyone)
    }

    @Test func goingBackIntoTheTitleStopsAFill() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.title = "Taxi 30 with Sam"
        let task = model.describeFromTitle()
        model.cancelTitleFill()
        await task?.value

        #expect(model.amountText.isEmpty)
        #expect(model.title == "Taxi 30 with Sam")
        #expect(model.fillCount == 0)
        // leaving the field later reads it afresh
        await model.fillFromTitleIfDescribed()
        #expect(model.amountText == "30.00")
    }

    @Test func undoPutsBackWhatWasTyped() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let everyone = model.participants
        model.title = "Taxi 30 with Sam, I paid"
        await model.fillFromTitleIfDescribed()
        #expect(model.amountText == "30.00")
        #expect(model.canUndoFill)

        model.undoFill()
        #expect(model.title == "Taxi 30 with Sam, I paid")
        #expect(model.amountText.isEmpty)
        #expect(model.participants == everyone)
        #expect(!model.showsFillNotice)
        // the restored text counts as read, so leaving the field does not fill it again
        await model.fillFromTitleIfDescribed()
        #expect(model.amountText.isEmpty)
    }

    @Test func theNoticeGoesOnceTheFormChanges() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.title = "Taxi 30 with Sam"
        await model.fillFromTitleIfDescribed()
        #expect(model.showsFillNotice)

        model.amountText = "32.00"
        #expect(!model.showsFillNotice)
        #expect(!model.canUndoFill)
    }
}
