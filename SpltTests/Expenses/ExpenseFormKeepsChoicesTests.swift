import Foundation
import SpltCore
import Testing
import UIKit
@testable import Splt

/// Reads nothing until the gate opens, as a slow model does.
private struct SlowParser: QuickAddParsing {
    let gate: AsyncStream<Void>
    let draft: QuickAddDraft

    func parse(_ text: String, context: QuickAddContext) async -> QuickAddDraft {
        for await _ in gate { break }
        return draft
    }
}

/// Holds a scan until the gate opens, and then reads one item.
private struct SlowScanner: ReceiptScanning {
    let gate: AsyncStream<Void>

    func scan(_ images: [CGImage]) async -> ParsedReceipt {
        for await _ in gate { break }
        var parsed = ParsedReceipt(currencyCode: "USD")
        parsed.items = [ReceiptLineItem(name: "Pasta", quantity: 1, unitPrice: nil, total: usdAmount(2000))]
        parsed.total = usdAmount(2000)
        return parsed
    }
}

/// What the person chose or typed stays, whatever a scan, a slow reading or dictation brings.
@MainActor
@Suite("The form keeps what the person chose")
struct ExpenseFormKeepsChoicesTests {
    private func eur(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "EUR") }

    private func receipt(_ amounts: [Money], on day: Date? = nil) -> ParsedReceipt {
        let code = amounts.first?.currencyCode ?? "USD"
        var parsed = ParsedReceipt(currencyCode: code)
        parsed.items = amounts.enumerated().map { index, amount in
            ReceiptLineItem(name: "Item \(index + 1)", quantity: 1, unitPrice: nil, total: amount)
        }
        parsed.total = Money(minorUnits: amounts.reduce(0) { $0 + $1.minorUnits }, currencyCode: code)
        parsed.date = day
        return parsed
    }

    private func daysBefore(_ count: Int, _ date: Date) throws -> Date {
        try #require(Calendar.current.date(byAdding: .day, value: -count, to: date))
    }

    private func page() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 200, height: 300)).jpegData(withCompressionQuality: 0.9) { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
        }
    }

    // MARK: A scan

    @Test func aScanNeverReplacesItemsSomeoneIsOn() async throws {
        let harness = try ExpenseFormHarness()
        let (gate, open) = AsyncStream<Void>.makeStream()
        open.finish()
        var dependencies = harness.dependencies
        dependencies.scanner = { _ in SlowScanner(gate: gate) }
        let model = ExpenseFormModel(
            mode: .add(groupID: harness.fixture.group.id, prefill: nil), services: harness.fixture.services, dependencies: dependencies
        )
        model.apply(receipt: receipt([usdAmount(1800), usdAmount(900)]))
        model.assign(harness.sam, to: model.split.items[0].id)
        let split = model.split

        await model.importReceipt(imageData: page())
        #expect(model.split == split)
        #expect(model.total == usdAmount(2700))
        #expect(model.receipt.pendingImage != nil)
        #expect(model.scanNotice?.hasPrefix("The receipt is attached.") == true)
        #expect(!model.isScanning)
    }

    @Test func itemsNobodyIsOnAreReplacedByTheNextScan() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.apply(receipt: receipt([usdAmount(1800), usdAmount(900)]))
        model.apply(receipt: receipt([usdAmount(500)]))
        #expect(model.split.items.map(\.amountText) == ["5.00"])
    }

    @Test func aScanKeepsADayPickedByHand() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let picked = try daysBefore(5, model.date)
        model.date = picked
        model.apply(receipt: receipt([usdAmount(2000)], on: try daysBefore(2, picked)))
        #expect(model.date == picked)
        #expect(model.amountText == "20.00")
        #expect(model.scanNotice?.contains("The date is now") == false)
    }

    @Test func aScanMovesADayOnlyAFillSet() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let first = try daysBefore(3, model.date), second = try daysBefore(1, model.date)
        model.apply(receipt: receipt([usdAmount(2000)], on: first))
        model.apply(receipt: receipt([usdAmount(2100)], on: second))
        #expect(model.date == second)
        // putting the first day back is not a pick either
        model.undoFill()
        #expect(model.date == first)
        #expect(!model.isChosen(.date))
    }

    @Test func aScanKeepsACurrencyPickedByHandAndSaysSo() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.changeCurrency(to: "GBP")
        model.apply(receipt: receipt([eur(2000)]))
        #expect(model.currencyCode == "GBP")
        #expect(model.scanNotice?.contains("The receipt is in EUR, but the currency you chose was kept.") == true)
    }

    @Test func aScanInAnotherCurrencyNeverReplacesAnAmountInThePickedOne() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.changeCurrency(to: "GBP")
        model.amountText = "40.00"
        model.apply(receipt: receipt([eur(2000)]))
        #expect(model.total == Money(minorUnits: 4000, currencyCode: "GBP"))
        #expect(model.split.items.isEmpty)
        #expect(model.scanNotice == "The receipt is attached. It's in EUR, so its prices weren't filled in.")
    }

    @Test func aCurrencyThatFollowedAGroupSwitchIsNotAPick() throws {
        let harness = try ExpenseFormHarness()
        let trip = SplitGroup(name: "Trip", currencyCode: "GBP", memberIDs: [harness.me, harness.sam])
        try harness.fixture.services.groups.create(trip)
        let model = harness.newExpense()
        model.changeCurrency(to: "EUR")
        model.changeCurrency(to: "USD")
        #expect(model.isChosen(.currency))
        model.switchGroup(to: trip.id)
        #expect(model.currencyCode == "GBP")
        #expect(!model.isChosen(.currency))
    }

    @Test func aScanOnASavedExpenseKeepsItsDayAndCurrency() throws {
        let harness = try ExpenseFormHarness()
        let saved = try harness.fixture.addExpense("Dinner", cents: 3000)
        let model = harness.editor(for: saved.id)
        model.apply(receipt: receipt([usdAmount(3000)], on: try daysBefore(4, saved.date)))
        #expect(model.date == saved.date)
        #expect(model.split.items.count == 1)

        let foreign = harness.editor(for: saved.id)
        foreign.apply(receipt: receipt([eur(3000)]))
        #expect(foreign.total == usdAmount(3000))
        #expect(foreign.split.items.isEmpty)
    }

    @Test func aCanceledScanChangesNothingAndTheNextOneRuns() async throws {
        let harness = try ExpenseFormHarness()
        let (gate, open) = AsyncStream<Void>.makeStream()
        var dependencies = harness.dependencies
        dependencies.scanner = { _ in SlowScanner(gate: gate) }
        let model = ExpenseFormModel(
            mode: .add(groupID: harness.fixture.group.id, prefill: nil), services: harness.fixture.services, dependencies: dependencies
        )
        model.amountText = "40.00"
        model.title = "Dinner"
        let photo = page()
        let first = Task { await model.importReceipt(imageData: photo) }
        #expect(await eventually(timeout: .seconds(60)) { model.isScanning })
        #expect(!model.canSave)

        model.cancelScan()
        #expect(!model.isScanning)
        #expect(model.canSave)
        await first.value
        #expect(model.receipt.isEmpty)
        #expect(model.split.items.isEmpty)
        #expect(model.scanNotice == nil)

        open.finish()
        await model.importReceipt(imageData: photo)
        #expect(model.split.items.map(\.name) == ["Pasta"])
        #expect(!model.isScanning)
    }

    @Test func aCameraThatFailsSaysSo() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.scannerFailed()
        #expect(model.scanNotice == "That scan couldn't be read. Try again.")
        #expect(!model.isScanning)
    }

    // MARK: A slow reading

    /// Starts reading `title` with a parser that waits, runs `meanwhile`, and then lets the parser answer.
    private func read(_ title: String, as draft: QuickAddDraft, meanwhile: (ExpenseFormModel) -> Void) async throws -> ExpenseFormModel {
        let harness = try ExpenseFormHarness()
        let (gate, open) = AsyncStream<Void>.makeStream()
        var dependencies = harness.dependencies
        dependencies.parser = SlowParser(gate: gate, draft: draft)
        let model = ExpenseFormModel(
            mode: .add(groupID: harness.fixture.group.id, prefill: nil), services: harness.fixture.services, dependencies: dependencies
        )
        model.title = title
        let fill = model.describeFromTitle()
        #expect(await eventually(timeout: .seconds(60)) { model.isReading })
        meanwhile(model)
        open.finish()
        await fill?.value
        return model
    }

    private func dinner(_ amount: Money, currency: String? = nil) -> QuickAddDraft {
        var draft = QuickAddDraft()
        draft.title = "Dinner"
        draft.amount = amount
        draft.currencyHint = currency
        draft.participantNames = ["Sam"]
        return draft
    }

    @Test func anAmountTypedDuringASlowReadingStays() async throws {
        let model = try await read("Dinner 60 with Sam", as: dinner(eur(6000), currency: "EUR")) { $0.amountText = "45" }
        #expect(model.total == usdAmount(4500))
        // the rest of the reading still fills in
        #expect(model.title == "Dinner")
        #expect(model.participants.count == 2)
    }

    @Test func aSlowReadingFillsAnAmountNobodyTyped() async throws {
        let model = try await read("Dinner 60 with Sam", as: dinner(usdAmount(6000))) { _ in }
        #expect(model.total == usdAmount(6000))
    }

    @Test func aCurrencyPickedDuringASlowReadingStays() async throws {
        let bare = try await read("Dinner 60 with Sam", as: dinner(usdAmount(6000))) { $0.changeCurrency(to: "GBP") }
        #expect(bare.total == Money(minorUnits: 6000, currencyCode: "GBP"))

        // 60 euros are not 60 pounds, so no amount is filled in
        let written = try await read("Dinner 60 with Sam", as: dinner(eur(6000), currency: "EUR")) { $0.changeCurrency(to: "GBP") }
        #expect(written.currencyCode == "GBP")
        #expect(written.total == nil)
    }

    // MARK: A currency picked before the note is read

    private static let amountLeftOut = "The amount is in EUR, so it wasn't filled in. The currency you chose was kept."

    /// Types `title` in a form where GBP is picked, and fills from it.
    private func inPounds(_ title: String) async throws -> (model: ExpenseFormModel, harness: ExpenseFormHarness) {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.changeCurrency(to: "GBP")
        model.title = title
        await model.fillFromTitleIfDescribed()
        return (model, harness)
    }

    @Test func aCurrencyPickedBeforeANoteStaysAndTheFormSaysSo() async throws {
        let (dinner, harness) = try await inPounds("Dinner €60 with Sam")
        #expect(dinner.currencyCode == "GBP")
        #expect(dinner.total == nil)
        #expect(dinner.isChosen(.currency))
        // the rest of the note still fills in
        #expect(dinner.title == "Dinner")
        #expect(dinner.participants == [harness.me, harness.sam])
        #expect(dinner.showsFillNotice)
        #expect(dinner.filledNotice == "Filled in from your description. \(Self.amountLeftOut)")

        // the note names a currency and no price
        let named = try await inPounds("Dinner in euros with Sam").model
        #expect(named.currencyCode == "GBP")
        #expect(named.filledNotice?.hasSuffix("The note is in EUR, but the currency you chose was kept.") == true)

        // the same currency, or none, still fills in
        for text in ["Dinner £60 with Sam", "Dinner 60 with Sam"] {
            let same = try await inPounds(text).model
            #expect(same.total == Money(minorUnits: 6000, currencyCode: "GBP"), "\(text)")
            #expect(same.filledNotice == "Filled in from your description.", "\(text)")
        }
    }

    @Test func aPaymentInAnotherCurrencyKeepsThePickedOneToo() async throws {
        // read by the payment reader, since it names nobody
        let taxi = try await inPounds("Taxi €30").model
        #expect(taxi.currencyCode == "GBP")
        #expect(taxi.total == nil)
        #expect(taxi.title == "Taxi")
        #expect(taxi.filledNotice?.hasSuffix(Self.amountLeftOut) == true)

        let harness = try ExpenseFormHarness()
        let pasted = harness.newExpense()
        pasted.changeCurrency(to: "GBP")
        pasted.amountText = "45"
        await pasted.fill(fromPasted: "You spent €12.00 at Blue Bottle")
        #expect(pasted.total == Money(minorUnits: 4500, currencyCode: "GBP"))
        #expect(pasted.title == "Blue Bottle")
        #expect(pasted.filledNotice == "Filled in from the pasted text. \(Self.amountLeftOut)")
        #expect(pasted.canUndoFill)
    }

    /// With no shop and no day either, there is nothing to undo or to look over before saving.
    @Test func aPaymentThatFillsNothingOffersNoUndo() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.changeCurrency(to: "GBP")
        model.amountText = "45"
        let fills = model.fillCount
        await model.fill(fromPasted: "You spent €12.00")
        #expect(model.filledNotice == Self.amountLeftOut)
        #expect(model.showsFillNotice)
        #expect(!model.canUndoFill)
        #expect(model.fillCount == fills)
    }

    /// "Sam owes €10 less" is not £10 less.
    @Test func aShareInAnotherCurrencyIsLeftOutWithItsPrice() async throws {
        let (model, harness) = try await inPounds("Dinner €60 with Sam, Sam owes 10 less")
        #expect(model.total == nil)
        #expect(model.split.method == .equal)
        #expect(model.split.adjustments.isEmpty)
        #expect(model.participants == [harness.me, harness.sam])
        #expect(model.filledNotice?.contains(Self.amountLeftOut) == true)
        #expect(model.filledNotice?.hasSuffix(QuickAddDoubt.debt.notice) == true)
    }

    @Test func aCurrencyNobodyPickedStillFollowsTheNote() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.title = "Dinner €60 with Sam"
        await model.fillFromTitleIfDescribed()
        #expect(model.total == eur(6000))
        #expect(model.filledFields.contains(.currency))
    }

    // MARK: Dictation

    /// Hears what it is told to, and one last phrase after it is stopped, like the real service.
    private actor Speaker: Dictating {
        let words: [String]
        let last: String
        private var continuation: AsyncStream<DictationEvent>.Continuation?
        init(_ words: [String], last: String) {
            self.words = words
            self.last = last
        }
        func requestPermission() async -> DictationPermission { .granted }
        func start(locale: Locale) async -> AsyncStream<DictationEvent> {
            let (stream, continuation) = AsyncStream<DictationEvent>.makeStream()
            self.continuation = continuation
            continuation.yield(.listening)
            words.forEach { continuation.yield(.heard($0)) }
            return stream
        }
        func stop() async {
            guard let continuation else { return }
            self.continuation = nil
            try? await Task.sleep(for: .milliseconds(50))
            continuation.yield(.heard(last))
            continuation.finish()
        }
    }

    @Test func dictationGoesAfterATypedTitle() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.title = "Birthday "
        model.beginDictation()
        model.hear("dinner")
        model.hear("dinner with Sam")
        #expect(model.title == "Birthday dinner with Sam")
        model.hear("")
        #expect(model.title == "Birthday")

        // dictating again replaces what was heard, and still not what was typed
        model.hear("lunch")
        model.beginDictation()
        model.hear("brunch")
        #expect(model.title == "Birthday brunch")
    }

    @Test func dictationReplacesATitleTheLastFillWrote() throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        model.apply(quickAdd: dinner(usdAmount(6000)))
        #expect(model.title == "Dinner")
        model.beginDictation()
        model.hear("lunch")
        #expect(model.title == "lunch")
    }

    @Test func saveWaitsForTheLastWords() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let controller = DictationController(service: Speaker(["Team"], last: "Team lunch"))
        var finished = false
        model.beginDictation()
        controller.toggle(locale: Locale(identifier: "en_US"), update: { model.hear($0) }, finished: { finished = true })
        #expect(await eventually(timeout: .seconds(60)) { model.title == "Team" })

        await controller.finish()
        #expect(model.title == "Team lunch")
        #expect(finished)
        #expect(!controller.isActive)
    }

    @Test func saveDoesNotWaitForeverForTheLastWords() async throws {
        let controller = DictationController(service: Speaker(["Team"], last: "Team lunch"))
        var heard: [String] = []
        controller.toggle(locale: Locale(identifier: "en_US"), update: { heard.append($0) }, finished: {})
        #expect(await eventually(timeout: .seconds(60)) { heard == ["Team"] })
        await controller.finish(within: .zero)
        #expect(await eventually(timeout: .seconds(60)) { !controller.isActive })
        #expect(heard == ["Team"])
    }

    @Test func wordsThatArriveAfterACancelAreLeftOut() async throws {
        let harness = try ExpenseFormHarness()
        let model = harness.newExpense()
        let controller = DictationController(service: Speaker(["Team"], last: "Team lunch"))
        model.beginDictation()
        controller.toggle(locale: Locale(identifier: "en_US"), update: { model.hear($0) }, finished: {})
        #expect(await eventually(timeout: .seconds(60)) { model.title == "Team" })
        // the person goes back to the field and types
        controller.cancel()
        model.title = "Offsite"
        #expect(await eventually(timeout: .seconds(60)) { !controller.isActive })
        #expect(model.title == "Offsite")
    }
}
