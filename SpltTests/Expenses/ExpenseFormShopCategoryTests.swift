import Foundation
import SpltCore
import Testing
@testable import Splt

/// A shop typed in the form gets the category you chose for it in To Split, as its payments do there.
@Suite("Expense form shop categories")
@MainActor
struct ExpenseFormShopCategoryTests {
    private let harness: ExpenseFormHarness
    private let inbox: PaymentInbox

    init() throws {
        harness = try ExpenseFormHarness()
        inbox = PaymentInbox(file: PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString).json")))
        inbox.runsEffects = false
        inbox.categories = KeywordCategorySuggester()
    }

    /// Splits a payment at `shop` from To Split, filed under `category`.
    private func splitPayment(at shop: String, as category: ExpenseCategory) async throws {
        let amount = Money(minorUnits: 640, currencyCode: "USD")
        let payment = try #require(await inbox.capture(merchant: shop, amount: amount, date: Date(), source: .wallet))
        inbox.markSplit(payment.id, expense: Expense(
            groupID: harness.fixture.group.id, title: shop, total: amount, date: Date(), category: category, paidBy: harness.me,
            split: .equal(participants: harness.fixture.everyone)
        ))
    }

    private func newExpense() -> ExpenseFormModel {
        var dependencies = harness.dependencies
        dependencies.rememberedCategory = { [inbox] in inbox.rememberedCategory(merchant: $0) }
        return ExpenseFormModel(
            mode: .add(groupID: harness.fixture.group.id, prefill: nil), services: harness.fixture.services, dependencies: dependencies
        )
    }

    private func type(_ title: String, in model: ExpenseFormModel) async {
        model.title = title
        model.detectCategory(delay: .zero)
        await model.categoryTask?.value
    }

    @Test func aShopTypedInTheFormTakesTheCategoryChosenInToSplit() async throws {
        try await splitPayment(at: "STARBUCKS #1234", as: .gifts)
        try await splitPayment(at: "BP", as: .fuel)
        let model = newExpense()
        await type("Starbucks", in: model)
        #expect(model.category == .gifts)
        // the app set it, so it shows the sparkle and follows the next title
        #expect(model.autoCategory == .gifts)
        await type("BP", in: model)
        #expect(model.category == .fuel)
        await type("Pizza", in: model)
        #expect(model.category == .dining)
    }

    @Test func aDescriptionOfTheShopTakesItToo() async throws {
        try await splitPayment(at: "Starbucks", as: .gifts)
        let model = newExpense()
        model.title = "Starbucks 6 with Sam"
        await model.fillFromTitleIfDescribed()
        #expect(model.title == "Starbucks")
        #expect(model.category == .gifts)
        #expect(model.autoCategory == .gifts)
    }

    @Test func aCategoryPickedByHandStillWins() async throws {
        try await splitPayment(at: "Starbucks", as: .gifts)
        let model = newExpense()
        model.pickCategory(.health)
        await type("Starbucks", in: model)
        #expect(model.category == .health)
        #expect(model.offeredCategory == .gifts)
        #expect(model.autoCategory == nil)
    }

    /// General is what an expense has when nobody gave it a category, so the detector still gets its turn.
    @Test func aShopFiledUnderGeneralIsNotAChoice() async throws {
        try await splitPayment(at: "Starbucks", as: .general)
        let model = newExpense()
        await type("Starbucks", in: model)
        #expect(model.category == .drinks)
    }
}
