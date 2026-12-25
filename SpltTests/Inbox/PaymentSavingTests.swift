import Foundation
import SpltCore
import Testing
@testable import Splt

/// Works out a category only once let go, as the language model answers seconds later.
private actor SlowSuggester: CategorySuggesting {
    private(set) var wasAsked = false
    private var isLetGo = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func suggest(title: String, merchant: String?) async -> CategorySuggestion? {
        wasAsked = true
        if !isLetGo { await withCheckedContinuation { waiting.append($0) } }
        return CategorySuggestion(category: .gifts, source: .model)
    }

    func letGo() {
        isLetGo = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

/// A payment is either saved or said not to be.
@MainActor
@Suite("Saving payments to To Split")
struct PaymentSavingTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "saving-\(UUID().uuidString)")
    private var file: PaymentInboxFile { PaymentInboxFile(url: folder.appending(path: "PaymentInbox.json")) }

    private func usd(_ dollars: Int64) -> Money { Money(minorUnits: dollars * 100, currencyCode: "USD") }

    /// One payment waiting, in the file.
    private func waitingPayment(date: Date = Date()) throws -> PendingPayment {
        try #require(file.update {
            $0.capture(merchant: "Nobu", amount: usd(90), date: date, source: .wallet, now: date).payment
        })
    }

    /// Whether anything can be saved in the folder. Reading still works, as when there is no space left.
    private func setWritable(_ isWritable: Bool) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: isWritable ? 0o755 : 0o555], ofItemAtPath: folder.path(percentEncoded: false)
        )
    }

    private func cleanUp() {
        try? setWritable(true)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func aPaymentThatCouldNotBeSavedIsNeverReportedAsSaved() async throws {
        defer { cleanUp() }
        let waiting = try waitingPayment()
        let inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        try setWritable(false)

        let updated = file.update { $0.capture(merchant: "Taxi", amount: usd(20), date: Date(), source: .wallet, now: Date()).isNew }
        #expect(updated == nil)
        // as the share sheet saves it
        let shared = file.captureByHand(
            merchant: "Taxi", amount: usd(20), date: Date(), timeKnown: true, now: Date(), defaults: isolatedDefaults()
        )
        #expect(shared == nil)
        // as the Shortcuts actions save it
        let caught = await inbox.capture(merchant: "Taxi", amount: usd(20), date: Date(), source: .wallet)
        #expect(caught == nil)
        // what was there before is untouched
        #expect(file.read().payments.map(\.id) == [waiting.id])
    }

    @Test func aMineThatCouldNotBeSavedSaysSo() throws {
        defer { cleanUp() }
        let services = try DataServices.inMemory()
        let waiting = try waitingPayment()
        let inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        let controller = InboxController(services: services, inbox: inbox, undoVisibleFor: .seconds(60), voiceOverIsRunning: { false })
        controller.update()
        let row = try #require(controller.review?.row(for: waiting.id))
        try setWritable(false)

        controller.dismiss(row)
        #expect(controller.undoNotice == nil)
        #expect(controller.errorTitle == "Couldn't Save")
        #expect(controller.errorMessage == "The payment couldn't be saved. Try again.")
        #expect(controller.review?.row(for: waiting.id) != nil)
    }

    @Test func sharingASplitPaymentSaysItIsSplit() throws {
        defer { cleanUp() }
        let now = Date()
        let paid = try waitingPayment(date: now)
        file.update { $0.resolve(id: paid.id, as: .split, expenseID: UUID(), now: now) }

        let shared = file.captureByHand(
            merchant: "NOBU", amount: usd(90), date: now.addingTimeInterval(60), timeKnown: true, now: now, defaults: isolatedDefaults()
        )
        // the share sheet reads this to say that nothing was added
        #expect(shared?.id == paid.id)
        #expect(shared?.status == .split)
        #expect(file.read().pending.isEmpty)
    }

    @Test func aPaymentIsSavedBeforeItsCategoryIsWorkedOut() async throws {
        defer { cleanUp() }
        let inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        let model = SlowSuggester()
        inbox.categories = model

        let catching = Task { await inbox.capture(merchant: "Luigi's", amount: usd(60), date: Date(), source: .wallet) }
        let deadline = ContinuousClock.now + .seconds(10)
        while await !model.wasAsked, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        // the system could stop the Wallet automation here, and the payment is kept
        let early = file.read().payments
        #expect(early.map(\.merchant) == ["Luigi's"])
        #expect(early.first?.category == nil)

        await model.letGo()
        let caught = await catching.value
        #expect(caught?.category == .gifts)
        #expect(file.read().payments.map(\.category) == [.gifts])
        let id = try #require(caught?.id)
        #expect(inbox.payment(id: id)?.category == .gifts)
    }
}
