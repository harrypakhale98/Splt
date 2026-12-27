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

    @Test func aToSplitCategoryIsMarkedAndFollowsANewTitle() async throws {
        let harness = try ExpenseFormHarness()
        // a payment from To Split brings the category the app found for its shop
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Starbucks", total: usd(640), category: .gifts))
        #expect(model.category == .gifts)
        // the category chip shows the sparkle for a category the app set
        #expect(model.autoCategory == .gifts)
        #expect(!model.isDirty)

        model.title = "Uber to the airport"
        model.detectCategory(delay: .zero)
        await model.categoryTask?.value
        #expect(model.category == .transport)
        #expect(model.autoCategory == .transport)
    }

    @Test func aCategoryPickedByHandBeatsAToSplitOne() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Starbucks", total: usd(640), category: .drinks))
        model.pickCategory(.gifts)
        model.title = "Uber to the airport"
        model.detectCategory(delay: .zero)
        await model.categoryTask?.value
        #expect(model.category == .gifts)
        #expect(model.offeredCategory == .transport)
    }

    @Test func aDuplicatedExpenseKeepsItsCategoryUnmarked() async throws {
        let harness = try ExpenseFormHarness()
        let old = Expense(
            groupID: harness.fixture.group.id, title: "Flat", total: usd(90_000), date: Date(), category: .rent,
            paidBy: harness.me, split: .equal(participants: harness.fixture.everyone)
        )
        let model = harness.newExpense(prefill: ExpenseDraft(copying: old))
        #expect(model.category == .rent)
        #expect(model.autoCategory == nil)

        model.title = "Uber to the airport"
        model.detectCategory(delay: .zero)
        await model.categoryTask?.value
        #expect(model.category == .rent)
    }

    @Test func aToSplitCategoryComesBackWithUndo() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Starbucks", total: usd(640), category: .gifts))
        // the title it came with is not read again, so the To Split category stays
        model.detectCategory(delay: .zero)
        await model.categoryTask?.value
        #expect(model.category == .gifts)

        await model.fill(fromPasted: "You spent $12.00 at Blue Bottle")
        #expect(model.title == "Blue Bottle")
        // the title field finds a category for the new title, as it does after any change
        model.detectCategory(delay: .zero)
        await model.categoryTask?.value

        model.undoFill()
        #expect(model.title == "Starbucks")
        #expect(model.category == .gifts)
        #expect(model.autoCategory == .gifts)
        // and the title put back is not read again either
        model.detectCategory(delay: .zero)
        await model.categoryTask?.value
        #expect(model.category == .gifts)
    }

    @Test func aRememberedGeneralCategoryHasNoSparkle() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense(prefill: ExpenseDraft(title: "Corner shop", total: usd(640), category: .general))
        #expect(model.category == .general)
        #expect(model.autoCategory == nil)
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

    @Test func aNamedPayerIsSetWhenPeopleWereChosenByHand() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.toggleParticipant(harness.sam)
        model.title = "Dinner 60, Sam paid"
        await model.fillFromTitleIfDescribed()

        // Sam paid without sharing, so he isn't put back in, and the other two split the whole bill
        #expect(model.payer.single == harness.sam)
        #expect(model.participants == [harness.me, harness.priya])
        #expect(model.filledNotice?.contains("Kept the people you chose") == true)
        #expect(model.sharePreview.map(\.amount) == [usd(3000), usd(3000)])
        let saved = try model.save()
        #expect(saved.payers == [harness.sam: usd(6000)])
        #expect(saved.split == .equal(participants: [harness.me, harness.priya]))
    }

    @Test func aNamedPayerLeavesASplitTypedByHandAlone() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.amountText = "60"
        model.selectMethod(.exact)
        model.split.exact = [harness.me: "10", harness.sam: "20", harness.priya: "30"]
        let typed = model.split
        var draft = QuickAddDraft()
        draft.title = "Dinner"
        draft.payer = .person("Sam")
        model.apply(quickAdd: draft)

        #expect(model.payer.single == harness.sam)
        #expect(model.split == typed)
        #expect(model.participants == harness.fixture.everyone)
        #expect(model.issue == nil)

        // Undo takes back who paid and leaves the split typed by hand
        model.undoFill()
        #expect(model.payer.single == harness.me)
        #expect(model.split == typed)
    }

    @Test func aPayerPickedByHandStays() throws {
        let harness = try ExpenseFormHarness()
        var draft = QuickAddDraft()
        draft.title = "Dinner"
        draft.amount = usd(6000)
        draft.participantNames = ["Sam"]
        draft.payer = .person("Sam")

        let other = harness.newExpense()
        other.makeSolePayer(harness.priya)
        other.apply(quickAdd: draft)
        #expect(other.payer.single == harness.priya)
        // the note names only the payer it didn't get to set, so it says nothing about who is in
        #expect(other.participants == harness.fixture.everyone)
        #expect(other.filledNotice?.contains("Kept the payer you chose") == true)
        other.undoFill()
        #expect(other.payer.single == harness.priya)
        #expect(other.participants == harness.fixture.everyone)

        // choosing yourself, who was there from the start, counts as picked too
        let same = harness.newExpense()
        same.makeSolePayer(harness.me)
        same.apply(quickAdd: draft)
        #expect(same.payer.single == harness.me)
        same.undoFill()
        same.apply(quickAdd: draft)
        #expect(same.payer.single == harness.me)
    }

    @Test func aNoteThatNamesOnlyItsPayerLeavesEveryoneInWhenThePickedPayerStays() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.makeSolePayer(harness.priya)
        model.title = "Dinner 60, Sam paid"
        await model.fillFromTitleIfDescribed()

        #expect(model.amountText == "60.00")
        #expect(model.payer.single == harness.priya)
        #expect(model.participants == harness.fixture.everyone)
        #expect(model.sharePreview.map(\.amount) == [usd(2000), usd(2000), usd(2000)])
        #expect(model.filledNotice == String(localized: "Filled in. Kept the payer you chose."))

        model.undoFill()
        #expect(model.title == "Dinner 60, Sam paid")
        #expect(model.amountText.isEmpty)
        #expect(model.payer.single == harness.priya)
        #expect(model.participants == harness.fixture.everyone)
        #expect(!model.showsFillNotice)
    }

    @Test func aNoteThatNamesSomeoneElseStillSetsWhoIsInWhenThePickedPayerStays() async throws {
        let harness = try ExpenseFormHarness()
        let alex = Person(name: "Alex")
        try harness.fixture.services.people.add(alex)
        let flat = SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [harness.me, harness.sam, harness.priya, alex.id])
        try harness.fixture.services.groups.create(flat)
        let model = harness.newExpense(in: flat.id)
        let everyone = model.participants
        model.makeSolePayer(harness.priya)
        model.title = "Dinner 60 with Alex, Sam paid"
        await model.fillFromTitleIfDescribed()

        #expect(model.payer.single == harness.priya)
        #expect(model.participants == [harness.me, harness.sam, alex.id])
        #expect(model.filledNotice == String(localized: "Filled in. Kept the payer you chose."))

        model.undoFill()
        #expect(model.payer.single == harness.priya)
        #expect(model.participants == everyone)
    }

    @Test func onlySharesInANoteNeedItsPayerInTheSplitWhenThePickedPayerStays() async throws {
        let harness = try ExpenseFormHarness()
        // an equal split names nobody, so it is between everyone who was in
        let equal = harness.newExpense()
        equal.makeSolePayer(harness.priya)
        equal.title = "Dinner 60, Sam paid, split equally"
        await equal.fillFromTitleIfDescribed()
        #expect(equal.participants == harness.fixture.everyone)
        #expect(equal.split.method == .equal)

        // what one person owes the other is only right between the two of them
        let owed = harness.newExpense()
        owed.makeSolePayer(harness.priya)
        owed.title = "I owe Sam 15 for dinner 60"
        await owed.fillFromTitleIfDescribed()
        #expect(owed.payer.single == harness.priya)
        #expect(owed.participants == [harness.me, harness.sam])
        #expect(owed.split.method == .exact)
    }

    /// A new expense between the three, with `payer` picked by hand, then filled from `title` by the rules parser.
    private func filled(from title: String, payer: PersonID, typed amount: String = "", in harness: ExpenseFormHarness) async -> ExpenseFormModel {
        let model = harness.newExpense()
        model.amountText = amount
        model.makeSolePayer(payer)
        model.title = title
        await model.fillFromTitleIfDescribed()
        return model
    }

    /// What each person owes, for an amount and split that work out.
    private func shares(_ model: ExpenseFormModel) -> [PersonID: Money] {
        Dictionary(uniqueKeysWithValues: model.sharePreview.map { ($0.person.id, $0.amount) })
    }

    @Test func aPriceForEachPersonSetsThePeopleItCountedWhenThePickedPayerStays() async throws {
        let harness = try ExpenseFormHarness()
        let keptPayer = String(localized: "Filled in. Kept the payer you chose.")
        // 40 is 20 for me and 20 for Sam, so only the two of us are in
        for title in ["Dinner 20 each, Sam paid", "Dinner 20 per person, Sam paid", "Dinner for 2 people 20 each, Sam paid"] {
            let model = await filled(from: title, payer: harness.priya, in: harness)
            #expect(model.total == usd(4000), "\(title)")
            #expect(model.payer.single == harness.priya, "\(title)")
            #expect(shares(model) == [harness.me: usd(2000), harness.sam: usd(2000)], "\(title)")
            #expect(model.filledNotice == keptPayer, "\(title)")
        }

        // three people are more than the note names, so everyone stays in, at 20 each
        let three = await filled(from: "Dinner for 3 people 20 each, Sam paid", payer: harness.priya, in: harness)
        #expect(three.total == usd(6000))
        #expect(shares(three) == [harness.me: usd(2000), harness.sam: usd(2000), harness.priya: usd(2000)])

        // an amount typed first stays, and it was not worked out from the two of us
        let typed = await filled(from: "Dinner 20 each, Sam paid", payer: harness.priya, typed: "60", in: harness)
        #expect(typed.total == usd(6000))
        #expect(shares(typed) == [harness.me: usd(2000), harness.sam: usd(2000), harness.priya: usd(2000)])
        #expect(typed.filledNotice == keptPayer)
    }

    @Test func aPriceForEachThingLeavesEveryoneInWhenThePickedPayerStays() async throws {
        let harness = try ExpenseFormHarness()
        let model = await filled(from: "4 tickets 25 each, Sam paid", payer: harness.priya, in: harness)
        #expect(model.total == usd(10_000))
        #expect(model.payer.single == harness.priya)
        #expect(model.participants == harness.fixture.everyone)
        // the spare cent goes to one of the three
        #expect(shares(model).values.map(\.minorUnits).sorted() == [3333, 3333, 3334])
        #expect(model.filledNotice == String(localized: "Filled in. Kept the payer you chose."))
    }

    @Test func fiftyFiftyIsBetweenTwoWhenThePickedPayerStays() async throws {
        let harness = try ExpenseFormHarness()
        // the amount may be in the note or typed on the number pad first
        for (title, amount) in [("Dinner 60, Sam paid, 50/50", ""), ("Dinner, Sam paid, 50/50", "60")] {
            let model = await filled(from: title, payer: harness.priya, typed: amount, in: harness)
            #expect(model.total == usd(6000), "\(title)")
            #expect(model.payer.single == harness.priya, "\(title)")
            #expect(model.split.method == .equal, "\(title)")
            #expect(shares(model) == [harness.me: usd(3000), harness.sam: usd(3000)], "\(title)")
            #expect(model.filledNotice == String(localized: "Filled in. Kept the payer you chose."), "\(title)")
        }
    }

    @Test func aNoteThatAgreesWithThePickedPayerFillsAsIfNobodyWasPicked() async throws {
        let harness = try ExpenseFormHarness()
        for (title, payer) in [("Dinner 60, Sam paid", harness.sam), ("Dinner 20 each, Sam paid", harness.sam), ("Dinner 60 with Sam, I paid", harness.me)] {
            let untouched = harness.newExpense()
            untouched.title = title
            await untouched.fillFromTitleIfDescribed()

            let picked = await filled(from: title, payer: payer, in: harness)
            #expect(picked.total == untouched.total, "\(title)")
            #expect(picked.payer.single == payer, "\(title)")
            #expect(picked.participants == [harness.me, harness.sam], "\(title)")
            #expect(shares(picked) == shares(untouched), "\(title)")
            // nothing was overruled, so the line doesn't say so
            #expect(picked.filledNotice == String(localized: "Filled in from your description."), "\(title)")
            // the payer is still the person's own pick, so it has no sparkle
            #expect(!picked.filledFields.contains(.payer), "\(title)")
            #expect(picked.payerPickedByHand, "\(title)")
        }
        let sixty = await filled(from: "Dinner 60, Sam paid", payer: harness.sam, in: harness)
        #expect(shares(sixty) == [harness.me: usd(3000), harness.sam: usd(3000)])
    }

    @Test func severalPayersPickedByHandStay() throws {
        let harness = try ExpenseFormHarness()
        var draft = QuickAddDraft()
        draft.title = "Dinner"
        draft.payer = .person("Sam")

        let even = harness.newExpense()
        even.amountText = "60"
        even.toggleAlsoPaid(harness.priya)
        let divided = even.payer
        even.apply(quickAdd: draft)
        #expect(even.payer == divided)
        #expect(even.issue == nil)

        let typed = harness.newExpense()
        typed.amountText = "60"
        typed.setMultiplePayers(true)
        typed.togglePayer(harness.priya)
        typed.setPayerAmount("45", for: harness.me)
        typed.setPayerAmount("15", for: harness.priya)
        let amounts = typed.payer
        typed.apply(quickAdd: draft)
        #expect(typed.payer == amounts)
        #expect(typed.issue == nil)
    }

    @Test func aNewGroupLetsANoteSetThePayerAgain() throws {
        let harness = try ExpenseFormHarness()
        let other = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [harness.me, harness.sam])
        try harness.fixture.services.groups.create(other)
        let model = harness.newExpense()
        model.makeSolePayer(harness.priya)
        model.switchGroup(to: other.id)
        var draft = QuickAddDraft()
        draft.title = "Dinner"
        draft.payer = .person("Sam")
        model.apply(quickAdd: draft)
        #expect(model.payer.single == harness.sam)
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

    @Test func undoKeepsACategoryPickedByHandSince() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.title = "Taxi 30 with Sam, I paid"
        await model.fillFromTitleIfDescribed()
        model.pickCategory(.gifts)
        #expect(model.canUndoFill)

        model.undoFill()
        #expect(model.amountText.isEmpty)
        #expect(model.title == "Taxi 30 with Sam, I paid")
        #expect(model.category == .gifts)
        #expect(model.categoryPickedByHand)
    }

    @Test func undoKeepsADayChangedSince() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.title = "Taxi 30 with Sam"
        await model.fillFromTitleIfDescribed()
        let picked = try #require(Calendar.current.date(byAdding: .day, value: -4, to: model.date))
        model.date = picked
        #expect(model.canUndoFill)

        model.undoFill()
        #expect(model.amountText.isEmpty)
        #expect(model.participants == harness.fixture.everyone)
        #expect(model.date == picked)
    }

    // MARK: Descriptions that read like a payment

    @Test func aTitleWithAPriceAndAPayerIsADescription() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.title = "Lunch $40, Priya paid"
        await model.fillFromTitleIfDescribed()

        #expect(model.amountText == "40.00")
        #expect(model.payer.single == harness.priya)
        #expect(model.participants.contains(harness.priya))
        #expect(model.title.localizedCaseInsensitiveContains("lunch"))
        #expect(!model.title.localizedCaseInsensitiveContains("priya"))
        #expect(model.filledNotice?.contains("pasted") == false)
    }

    @Test func aTitleInAnotherCurrencyWithPeopleIsADescription() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.title = "Dinner €60 with Sam, I paid"
        await model.fillFromTitleIfDescribed()

        #expect(model.currencyCode == "EUR")
        #expect(model.amountText == "60.00")
        #expect(model.participants == [harness.me, harness.sam])
        #expect(model.payer.single == harness.me)
        #expect(model.title.localizedCaseInsensitiveContains("dinner"))
    }

    @Test func aPastedNoteThatSaysWhoPaidIsADescription() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        await model.fill(fromPasted: "Groceries $85 paid by Sam")
        #expect(model.amountText == "85.00")
        #expect(model.payer.single == harness.sam)
        #expect(model.filledNotice?.contains("pasted") == false)
    }

    @Test func aWorkedOutTotalStaysWithTheDescription() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        // the payment reader sees $20; the note says it was $20 for each of three
        await model.fill(fromPasted: "Pizza $20 each with Sam and Priya, I paid")
        #expect(model.amountText == "60.00")
        #expect(model.participants == harness.fixture.everyone)
        #expect(model.payer.single == harness.me)
        #expect(model.filledNotice?.contains("pasted") == false)
    }

    /// The payment reader sees 500 or $150 in these. The description says it can't tell the total, so nothing is filled.
    @Test func anAmountTheDescriptionLeavesBlankStaysBlank() async throws {
        let harness = try ExpenseFormHarness()
        for text in ["Beers 2 x Rs 500, Sam paid", "Sam paid 2 x Rs 500 by card", "Hotel $150 a night, Sam paid"] {
            #expect(PaymentTextParser.parse(text, localCurrency: "USD", now: harness.fixture.clock.start) != nil, "\(text)")
            let model = harness.newExpense()
            model.title = text
            await model.fillFromTitleIfDescribed()
            #expect(model.total == nil && model.amountText.isEmpty, "\(text)")
            #expect(model.payer.single == harness.sam, "\(text)")
            #expect(model.participants == [harness.me, harness.sam], "\(text)")
            #expect(model.filledNotice?.contains("Check the amount.") == true, "\(text)")
        }
        for text in ["Beers 2 x Rs 500, Sam paid", "Sam paid 2 x Rs 500 by card", "Beers 2 x Rs 500\nSam paid"] {
            let pasted = harness.newExpense()
            await pasted.fill(fromPasted: text)
            #expect(pasted.total == nil && pasted.payer.single == harness.sam, "\(text)")
            #expect(pasted.filledNotice?.contains("Check the amount.") == true, "\(text)")
        }
        // the fee isn't in the price
        let fee = harness.newExpense()
        await fee.fill(fromPasted: "Dinner $45, Sam paid, 3% card fee")
        #expect(fee.total == nil && fee.payer.single == harness.sam)
        // nobody shares it, and the total is still not known
        let alone = harness.newExpense()
        await alone.fill(fromPasted: "Paid 2 x Rs 500 at the cafe")
        #expect(alone.total == nil && alone.filledNotice?.contains("Check the amount.") == true)
    }

    /// A percentage, a balance or a card number in a bank's or a shop's words is no reason to doubt the price beside
    /// it, pasted with the button or straight into the title.
    @Test func aBankTextKeepsItsAmountBesideOtherNumbers() async throws {
        let harness = try ExpenseFormHarness()
        for (text, cents) in [
            ("You spent $12.50 at Blue Bottle. 1% cashback earned.", 1250),
            ("Card 1234 USD 45.00 charged at Target", 4500),
            ("You spent $12.50 at Tesco. Your balance is $1.204", 1250),
            ("Purchase of $45.00 at SHELL approved. Earn 5% back with your card.", 4500),
            ("Your receipt from Sweetgreen\nKale Caesar $13.95\nTax 8% $1.12\nTotal $15.07\nPaid with Visa", 1507)
        ] as [(String, Int64)] {
            let pasted = harness.newExpense()
            await pasted.fill(fromPasted: text)
            #expect(pasted.total == usd(cents), "\(text)")
            let typed = harness.newExpense()
            typed.title = text
            await typed.fillFromTitleIfDescribed()
            #expect(typed.total == usd(cents), "\(text)")
        }
    }

    @Test func aDollarOrRupeeSignIsReadInTheGroupsOwnCurrency() async throws {
        let harness = try ExpenseFormHarness()
        let rupees = harness.newExpense()
        rupees.changeCurrency(to: "PKR")
        await rupees.fill(fromPasted: "Dinner Rs 1,200 with Sam, I paid by card")
        #expect(rupees.total == Money(minorUnits: 120_000, currencyCode: "PKR"))
        #expect(rupees.participants == [harness.me, harness.sam])
        #expect(rupees.payer.single == harness.me)

        let dollars = harness.newExpense()
        dollars.changeCurrency(to: "TWD")
        await dollars.fill(fromPasted: "Lunch $40, Sam paid")
        #expect(dollars.total == Money(minorUnits: 4000, currencyCode: "TWD"))
        #expect(dollars.payer.single == harness.sam)
    }

    /// Bank texts and receipts that say "paid", "with" or a member's name still read as payments.
    @Test func pastedBankTextsAndReceiptsStayPayments() async throws {
        let harness = try ExpenseFormHarness()
        // "Bill paid" is a member paying in a note, and a bill being paid in a bank text
        let bill = Person(name: "Bill", avatarSeed: 4)
        try harness.fixture.services.people.add(bill)
        var group = harness.fixture.group
        group.memberIDs.append(bill.id)
        try harness.fixture.services.groups.update(group)
        let texts = [
            "Bill paid: $120.00 to PG&E from your account ending 4321.",
            "Server: Sam\nPaid $45.00",
            "You paid $18.75 to Joe's Pizza with Apple Cash.",
            "Venmo: You paid Priya $25.00 for pizza",
            "PayPal: You sent $60.00 USD to Priya Nair.",
            "Chase: You made a $45.00 transaction with BLUE BOTTLE COFFEE on your card ending in 1234.",
            "Thanks for riding with Sam!\nLyft fare (12.4mi, 23m 10s) $21.30\nTip $4.00\nTotal charged $25.30\nVisa *1234",
            "Your receipt from Sweetgreen\nKale Caesar $13.95\nLemonade $4.50\nSubtotal $18.45\nTax $1.62\nTotal $20.07\nPaid with Visa",
            "Paid $12.00 at Blue Bottle with Apple Pay. Sam's Club points earned."
        ]
        for text in texts {
            let model = harness.newExpense()
            let everyone = model.participants
            let payment = try #require(PaymentTextParser.parse(text, localCurrency: "USD", now: harness.fixture.clock.start), "\(text)")
            await model.fill(fromPasted: text)
            #expect(model.total == payment.amount, "\(text)")
            #expect(model.title == (payment.merchant ?? ""), "\(text)")
            #expect(model.participants == everyone, "\(text)")
            #expect(model.payer.single == harness.me, "\(text)")
            #expect(model.filledNotice?.hasPrefix("Filled in from the pasted text.") == true, "\(text)")
        }
    }

    @Test func aPastedBankTextMovesTheDayItGives() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let calendar = Calendar.current
        let start = harness.fixture.clock.start
        let earlier = try #require(calendar.date(byAdding: .day, value: -3, to: start))
        let written = earlier.formatted(.dateTime.month(.abbreviated).day().locale(Locale(identifier: "en_US")))
        await model.fill(fromPasted: "Card ending 9921 charged $7.25 at CORNERSTORE 22 on \(written).")

        #expect(model.amountText == "7.25")
        #expect(calendar.isDate(model.date, inSameDayAs: earlier))
        #expect(model.filledNotice?.hasPrefix("Filled in from the pasted text.") == true)
        #expect(model.filledNotice?.hasSuffix("from the pasted text.") == true)
        model.undoFill()
        #expect(calendar.isDate(model.date, inSameDayAs: start))
    }

    @Test func undoingAPastedBankTextKeepsADayChangedSince() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let calendar = Calendar.current
        let start = harness.fixture.clock.start
        let earlier = try #require(calendar.date(byAdding: .day, value: -3, to: start))
        let written = earlier.formatted(.dateTime.month(.abbreviated).day().locale(Locale(identifier: "en_US")))
        await model.fill(fromPasted: "Card ending 9921 charged $7.25 at CORNERSTORE 22 on \(written).")
        let picked = try #require(calendar.date(byAdding: .day, value: -10, to: start))
        model.date = picked
        #expect(model.canUndoFill)

        model.undoFill()
        #expect(model.amountText.isEmpty)
        #expect(model.date == picked)
    }

    @Test func aPaymentTypedIntoTheTitleIsCalledADescription() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let calendar = Calendar.current
        let start = harness.fixture.clock.start
        let earlier = try #require(calendar.date(byAdding: .day, value: -3, to: start))
        let written = earlier.formatted(.dateTime.month(.abbreviated).day().locale(Locale(identifier: "en_US")))
        model.title = "Card ending 9921 charged $7.25 at CORNERSTORE 22 on \(written)."
        await model.fillFromTitleIfDescribed()

        #expect(model.amountText == "7.25")
        #expect(calendar.isDate(model.date, inSameDayAs: earlier))
        #expect(model.filledNotice?.hasPrefix("Filled in from your description.") == true)
        #expect(model.filledNotice?.hasSuffix("from your note.") == true)
        #expect(model.filledNotice?.contains("pasted") == false)
    }

    @Test func aPastedBankTextLeavesAPickedDayAlone() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let calendar = Calendar.current
        let start = harness.fixture.clock.start
        let picked = try #require(calendar.date(byAdding: .day, value: -10, to: start))
        model.date = picked
        let earlier = try #require(calendar.date(byAdding: .day, value: -3, to: start))
        let written = earlier.formatted(.dateTime.month(.abbreviated).day().locale(Locale(identifier: "en_US")))
        await model.fill(fromPasted: "Card ending 9921 charged $7.25 at CORNERSTORE 22 on \(written).")
        #expect(model.date == picked)
        #expect(model.filledNotice?.contains("The date is now") == false)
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
