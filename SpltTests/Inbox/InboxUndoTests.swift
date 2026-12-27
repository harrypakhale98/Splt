import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("To Split swipes and links")
struct InboxUndoTests {
    private struct Setup {
        let services: DataServices
        let flat: SplitGroup
        let file: PaymentInboxFile
        let inbox: PaymentInbox
        let controller: InboxController
    }

    /// One group to split into, or none, and an inbox in its own file.
    private func setup(withGroup: Bool = true, undoVisibleFor: Duration = .seconds(60), voiceOver: Bool = false) throws -> Setup {
        let services = try DataServices.inMemory()
        let me = try services.people.ensureMe(name: "Me")
        let sam = Person(name: "Sam")
        try services.people.add(sam)
        let flat = SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [me.id, sam.id])
        if withGroup { try services.groups.create(flat) }
        let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "PaymentInbox-\(UUID().uuidString).json"))
        let inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        inbox.defaults = isolatedDefaults()
        let controller = InboxController(services: services, inbox: inbox, undoVisibleFor: undoVisibleFor, voiceOverIsRunning: { voiceOver })
        return Setup(services: services, flat: flat, file: file, inbox: inbox, controller: controller)
    }

    /// Splits a payment with the swipe and returns the expense it made.
    private func swipeSplit(_ payment: PendingPayment, in setup: Setup) throws -> Expense {
        setup.controller.quickSplit(try row(payment, in: setup))
        let id = try #require(setup.inbox.payment(id: payment.id)?.expenseID)
        return try #require(try setup.services.expenses.expense(id: ExpenseID(rawValue: id)))
    }

    private func capture(_ merchant: String, cents: Int64, in setup: Setup, hoursAgo: Double = 0) throws -> PendingPayment {
        let date = Date().addingTimeInterval(-hoursAgo * 3_600)
        return try #require(setup.file.update {
            $0.capture(merchant: merchant, amount: Money(minorUnits: cents, currencyCode: "USD"), date: date, source: .wallet, now: date).payment
        })
    }

    private func row(_ payment: PendingPayment, in setup: Setup) throws -> InboxReview.Row {
        setup.inbox.reload()
        setup.controller.update()
        return try #require(setup.controller.review?.row(for: payment.id))
    }

    @Test func undoingASplitDeletesTheExpenseAndPutsThePaymentBack() throws {
        let setup = try setup()
        let payment = try capture("Trader Joe's", cents: 6_000, in: setup)
        setup.controller.quickSplit(try row(payment, in: setup))
        #expect(setup.inbox.payment(id: payment.id)?.status == .split)
        #expect(try setup.services.expenses.expenses(in: setup.flat.id).count == 1)
        #expect(setup.controller.undoNotice?.message == "Split with Flat")

        setup.controller.undo()
        #expect(setup.controller.undoNotice == nil)
        #expect(setup.inbox.payment(id: payment.id)?.status == .pending)
        // kept, so a restore of the expense from Activity counts the payment as split again
        let expenseID = try #require(setup.inbox.payment(id: payment.id)?.expenseID)
        // deleted as any expense is, so it stays in history
        #expect(try setup.services.expenses.expenses(in: setup.flat.id, includeDeleted: false).isEmpty)
        #expect(try setup.services.expenses.expenses(in: setup.flat.id, includeDeleted: true).map(\.id.rawValue) == [expenseID])
        // and the split taught Splt nothing about the merchant
        #expect(setup.inbox.state.memory(for: payment) == nil)
        #expect(setup.controller.review?.row(for: payment.id) != nil)
    }

    /// The rows of Activity that are about one expense, on this phone.
    private func rows(about expense: ExpenseID, in setup: Setup) throws -> [ActivityKind] {
        try setup.services.activity.entries(limit: 100).compactMap { entry in
            switch entry.event {
            case .expenseAdded(let reference), .expenseEdited(let reference), .expenseDeleted(let reference),
                 .expenseRestored(let reference):
                reference.id == expense ? entry.event.kind : nil
            default: nil
            }
        }
    }

    @Test func undoingASplitLeavesNothingInActivity() throws {
        let setup = try setup()
        let payment = try capture("Trader Joe's", cents: 6_000, in: setup)
        let expense = try swipeSplit(payment, in: setup)
        #expect(try rows(about: expense.id, in: setup) == [.expenseAdded])

        setup.controller.undo()
        #expect(setup.inbox.payment(id: payment.id)?.status == .pending)
        #expect(try setup.services.expenses.expense(id: expense.id)?.isDeleted == true)
        // no "added" row that opens a deleted expense, and no "deleted" row beside it
        #expect(try rows(about: expense.id, in: setup).isEmpty)
    }

    @Test func deletingTheSameExpenseAnyOtherWayStillSaysSo() throws {
        let setup = try setup()
        let payment = try capture("Trader Joe's", cents: 6_000, in: setup)
        let expense = try swipeSplit(payment, in: setup)
        // from its own screen, after the Undo line has gone
        setup.controller.dropUndo()
        try setup.services.expenses.delete(id: expense.id)
        #expect(Set(try rows(about: expense.id, in: setup)) == [.expenseDeleted, .expenseAdded])
    }

    @Test func undoKeepsTheRowsOfAnExpenseItLeavesAlone() throws {
        let setup = try setup()
        let payment = try capture("Trader Joe's", cents: 6_000, in: setup)
        var expense = try swipeSplit(payment, in: setup)
        expense.title = "Groceries"
        try setup.services.expenses.update(expense, extras: nil)

        setup.controller.undo()
        #expect(try setup.services.expenses.expense(id: expense.id)?.isDeleted == false)
        #expect(Set(try rows(about: expense.id, in: setup)) == [.expenseEdited, .expenseAdded])
    }

    @Test func undoingMinePutsThePaymentBack() throws {
        let setup = try setup()
        let payment = try capture("Blue Bottle", cents: 640, in: setup)
        setup.controller.dismiss(try row(payment, in: setup))
        #expect(setup.inbox.payment(id: payment.id)?.status == .dismissed)
        #expect(setup.controller.undoNotice?.message == "Marked Mine")

        setup.controller.undo()
        #expect(setup.inbox.payment(id: payment.id)?.status == .pending)
        #expect(setup.inbox.state.memory(for: payment) == nil)
        #expect(setup.controller.undoNotice == nil)
    }

    @Test func undoingAMineThatMutedAlsoUnmutes() throws {
        let setup = try setup()
        let earlier = try capture("Blue Bottle", cents: 640, in: setup, hoursAgo: 30)
        let payment = try capture("Blue Bottle", cents: 710, in: setup)
        setup.controller.dismiss(try row(earlier, in: setup))
        setup.controller.dismiss(try row(payment, in: setup))
        #expect(setup.inbox.state.memory(for: payment)?.isMuted == true)
        #expect(setup.controller.undoNotice?.message == "Splt won't ask about Blue Bottle again.")

        setup.controller.undo()
        #expect(setup.inbox.payment(id: payment.id)?.status == .pending)
        #expect(setup.inbox.payment(id: earlier.id)?.status == .dismissed)
        let memory = try #require(setup.inbox.state.memory(for: payment))
        #expect(!memory.isMuted)
        // as Undo on a mute always did, so the next Mine doesn't mute at once
        #expect(memory.dismissCount == 0)
    }

    @Test func undoLeavesAPaymentThatWasSplitSinceAlone() throws {
        let setup = try setup()
        let payment = try capture("Blue Bottle", cents: 640, in: setup)
        setup.controller.dismiss(try row(payment, in: setup))
        // put back from the share sheet and split from its notification before Undo was tapped
        setup.file.update {
            $0.capture(merchant: "Blue Bottle", amount: payment.amount, date: payment.date.addingTimeInterval(60), source: .screenshot, now: Date())
        }
        let expense = try #require(try setup.inbox.split(payment, into: setup.flat, services: setup.services))

        setup.controller.undo()
        #expect(setup.inbox.payment(id: payment.id)?.status == .split)
        #expect(try setup.services.expenses.expense(id: expense.id) != nil)
        #expect(try setup.services.expenses.expenses(in: setup.flat.id).count == 1)
    }

    @Test func aLinkedPaymentTheListHasNotReadYetOpensBeforeTheLinkIsCleared() throws {
        let setup = try setup()
        setup.controller.update()
        // the share sheet saves a payment while Splt is in the background, then the widget links to it
        let shared = try #require(setup.file.update {
            $0.capture(merchant: "Taqueria", amount: Money(minorUnits: 6_480, currencyCode: "USD"), date: Date(), source: .screenshot, now: Date()).payment
        })
        let router = Router()
        router.open(.payment(shared.id))
        #expect(router.pendingPayment == shared.id)
        #expect(setup.controller.review?.row(for: shared.id) == nil)

        setup.controller.openLinkedPayment(router: router)
        #expect(setup.controller.editing?.payment.id == shared.id)
        #expect(router.pendingPayment == nil)
        #expect(router.sheet == nil)
    }

    private func hasContent(_ setup: Setup) -> Bool {
        InboxSection.hasContent(setup.controller.review, controller: setup.controller, manualAdds: 0, offerDismissed: true)
    }

    @Test func theUndoLineLastsAsLongAsSettleUpsAndTakesTheSectionWithIt() async throws {
        let setup = try setup(undoVisibleFor: .milliseconds(100))
        let payment = try capture("Trader Joe's", cents: 6_000, in: setup)
        setup.controller.quickSplit(try row(payment, in: setup))
        #expect(setup.controller.undoNotice != nil)
        #expect(hasContent(setup))

        // waits for the line's own timer, however busy the machine is
        let expiry = try #require(setup.controller.undoExpiry)
        await expiry.value
        #expect(setup.controller.undoNotice == nil)
        // nothing else waits, so the To Split header goes too
        #expect(!hasContent(setup))
        setup.controller.undo()
        #expect(setup.inbox.payment(id: payment.id)?.status == .split)
    }

    @Test func aPaymentMarkedMineCanBePutBackOnceUndoHasGone() throws {
        let setup = try setup()
        let payment = try capture("Blue Bottle", cents: 640, in: setup)
        // hidden when there is nothing to put back
        #expect(try row(payment, in: setup).id == payment.id)
        #expect(setup.controller.review?.markedMine.isEmpty == true)
        setup.controller.dismiss(try row(payment, in: setup))
        setup.controller.dropUndo()
        // the only thing left in To Split, so the section stays for it
        #expect(setup.controller.review?.rows.isEmpty == true)
        #expect(setup.controller.review?.markedMine.map(\.id) == [payment.id])
        #expect(hasContent(setup))

        setup.controller.putBack(payment)
        #expect(setup.inbox.payment(id: payment.id)?.status == .pending)
        #expect(setup.inbox.state.memory(for: payment) == nil)
        #expect(setup.controller.review?.toSplit.map(\.id) == [payment.id])
        #expect(setup.controller.review?.markedMine.isEmpty == true)
        #expect(!setup.controller.showsEverythingElse)
    }

    @Test func oneTooOldToAskAboutIsPutBackUnderEverythingElse() throws {
        let setup = try setup()
        let payment = try capture("Blue Bottle", cents: 640, in: setup, hoursAgo: 10 * 24)
        setup.controller.dismiss(try row(payment, in: setup))
        setup.controller.putBack(payment)
        #expect(setup.controller.review?.everythingElse.map(\.id) == [payment.id])
        // open, so it is seen to be back
        #expect(setup.controller.showsEverythingElse)
    }

    @Test func withVoiceOverOnTheUndoLineWaitsForTheNextSwipeOrTheBackground() async throws {
        let setup = try setup(undoVisibleFor: .milliseconds(50), voiceOver: true)
        let first = try capture("Blue Bottle", cents: 640, in: setup)
        let second = try capture("Taqueria", cents: 6_480, in: setup)
        setup.controller.dismiss(try row(first, in: setup))
        // its time is up, but VoiceOver may not have reached it yet. The timer now waits for VoiceOver to go
        // off, so this waits well past the time rather than on the timer.
        try await Task.sleep(for: .milliseconds(300))
        #expect(setup.controller.undoNotice?.payment.id == first.id)

        // the next swipe takes its place
        setup.controller.dismiss(try row(second, in: setup))
        try await Task.sleep(for: .milliseconds(300))
        #expect(setup.controller.undoNotice?.payment.id == second.id)

        // and leaving Splt ends it
        setup.controller.dropUndo()
        #expect(setup.controller.undoNotice == nil)
    }

    @Test func aChangeToTheInboxFromElsewhereEndsUndo() throws {
        let setup = try setup()
        let payment = try capture("Blue Bottle", cents: 640, in: setup)
        setup.controller.dismiss(try row(payment, in: setup))
        // the swipe's own change keeps it
        setup.controller.update()
        #expect(setup.controller.undoNotice != nil)

        // the share sheet saves another payment
        _ = try capture("Taqueria", cents: 6_480, in: setup)
        setup.inbox.reload()
        setup.controller.update()
        #expect(setup.controller.undoNotice == nil)
    }

    @Test func theAppFillingInACategoryKeepsUndo() async throws {
        let setup = try setup()
        setup.inbox.categories = FixedSuggester()
        let coffee = try capture("Blue Bottle", cents: 640, in: setup)
        let taco = try capture("Taqueria", cents: 6_480, in: setup)
        #expect(setup.inbox.payment(id: taco.id)?.category == nil)
        setup.controller.dismiss(try row(coffee, in: setup))

        // the app's own pass that works out categories for payments saved without one
        setup.inbox.fillMissingCategories()
        let deadline = ContinuousClock.now + .seconds(10)
        while setup.inbox.payment(id: taco.id)?.category == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(setup.inbox.payment(id: taco.id)?.category == .gifts)
        setup.controller.update()
        #expect(setup.controller.undoNotice != nil)

        setup.controller.undo()
        #expect(setup.inbox.payment(id: coffee.id)?.status == .pending)
    }

    @Test func splitUndoMineUndoThenARestoreIsNeverSplitTwice() throws {
        let setup = try setup()
        let payment = try capture("Trader Joe's", cents: 6_000, in: setup)
        let expense = try swipeSplit(payment, in: setup)
        setup.controller.undo()
        setup.controller.dismiss(try row(payment, in: setup))
        #expect(setup.inbox.payment(id: payment.id)?.status == .dismissed)
        // Mine keeps the taken-back expense's id, and its Undo still works
        #expect(setup.inbox.payment(id: payment.id)?.expenseID == expense.id.rawValue)
        setup.controller.undo()
        #expect(setup.inbox.payment(id: payment.id)?.status == .pending)
        #expect(setup.inbox.payment(id: payment.id)?.expenseID == expense.id.rawValue)

        // restored from Activity
        try setup.services.expenses.restore(id: expense.id)
        #expect(try setup.inbox.split(payment, into: setup.flat, services: setup.services) == nil)
        #expect(setup.inbox.payment(id: payment.id)?.status == .split)
        #expect(try setup.services.expenses.expenses(in: setup.flat.id).map(\.id) == [expense.id])
    }

    @Test func undoLeavesAnExpenseChangedSinceAndSaysSo() throws {
        let setup = try setup()
        let payment = try capture("Trader Joe's", cents: 6_000, in: setup)
        var expense = try swipeSplit(payment, in: setup)
        // edited on another iPhone before Undo was tapped
        expense.title = "Groceries"
        try setup.services.expenses.update(expense, extras: nil)

        setup.controller.undo()
        #expect(setup.inbox.payment(id: payment.id)?.status == .split)
        #expect(try setup.services.expenses.expense(id: expense.id)?.isDeleted == false)
        #expect(setup.controller.errorTitle == "Couldn't Undo")
        #expect(setup.controller.errorMessage
            == "The expense for Trader Joe's changed after it was added, so Splt kept it. You can still delete it yourself.")
    }

    @Test func undoOfAnExpenseAlreadyDeletedPutsThePaymentBack() throws {
        let setup = try setup()
        let payment = try capture("Trader Joe's", cents: 6_000, in: setup)
        let expense = try swipeSplit(payment, in: setup)
        try setup.services.expenses.delete(id: expense.id)

        setup.controller.undo()
        #expect(setup.inbox.payment(id: payment.id)?.status == .pending)
        #expect(setup.controller.errorMessage == nil)
    }

    @Test func anUndoWhoseDeleteFailsLeavesTheSplitAsItWas() throws {
        let setup = try setup()
        let payment = try capture("Trader Joe's", cents: 6_000, in: setup)
        let expense = try swipeSplit(payment, in: setup)
        let learned = setup.inbox.state.memory(for: payment)
        setup.controller.deletesExpense = { _ in throw CocoaError(.fileWriteUnknown) }

        setup.controller.undo()
        #expect(setup.inbox.payment(id: payment.id)?.status == .split)
        #expect(setup.inbox.payment(id: payment.id)?.expenseID == expense.id.rawValue)
        #expect(setup.inbox.state.memory(for: payment) == learned)
        #expect(try setup.services.expenses.expenses(in: setup.flat.id).map(\.id) == [expense.id])
        #expect(setup.controller.errorTitle == "Couldn't Undo")
        #expect(setup.controller.errorMessage == "Splt couldn't undo the split for Trader Joe's. You can delete the expense yourself.")
    }

    @Test func aPaymentWhoseExpenseIsRestoredAfterUndoIsNeverSplitTwice() throws {
        let setup = try setup()
        let payment = try capture("Trader Joe's", cents: 6_000, in: setup)
        let expense = try swipeSplit(payment, in: setup)
        setup.controller.undo()
        #expect(setup.inbox.payment(id: payment.id)?.status == .pending)
        let waiting = try row(payment, in: setup)

        // restored from Activity
        try setup.services.expenses.restore(id: expense.id)
        #expect(try setup.inbox.split(payment, into: setup.flat, services: setup.services) == nil)
        #expect(setup.inbox.payment(id: payment.id)?.status == .split)
        #expect(setup.controller.open(waiting))
        #expect(setup.controller.editing == nil)
        #expect(try setup.services.expenses.expenses(in: setup.flat.id).map(\.id) == [expense.id])
    }

    @Test func aRestoredExpenseIsFoundWhenTheInboxCatchesUp() throws {
        let setup = try setup()
        let payment = try capture("Trader Joe's", cents: 6_000, in: setup)
        let expense = try swipeSplit(payment, in: setup)
        setup.controller.undo()
        try setup.services.expenses.restore(id: expense.id)

        #expect(setup.inbox.settleRestored(services: setup.services))
        #expect(setup.inbox.payment(id: payment.id)?.status == .split)
        #expect(setup.inbox.payment(id: payment.id)?.expenseID == expense.id.rawValue)
    }

    @Test func aLinkedPaymentWithNoGroupToGoToAsksForOne() throws {
        let setup = try setup(withGroup: false)
        let payment = try capture("Taqueria", cents: 6_480, in: setup)
        let router = Router()
        router.open(.payment(payment.id))

        setup.controller.openLinkedPayment(router: router)
        #expect(setup.controller.editing == nil)
        #expect(router.sheet == .newGroup)
        #expect(router.pendingPayment == nil)
    }

    @Test func aLinkToAPaymentNoLongerWaitingIsCleared() throws {
        let setup = try setup()
        let payment = try capture("Taqueria", cents: 6_480, in: setup)
        setup.inbox.dismiss(payment.id)
        setup.controller.update()
        let router = Router()
        router.open(.payment(payment.id))

        setup.controller.openLinkedPayment(router: router)
        #expect(setup.controller.editing == nil)
        #expect(router.pendingPayment == nil)
    }

    // MARK: Links to a trip's wrap-up

    /// A trip that ended yesterday, with a payment from it still waiting.
    private func endedTrip(in setup: Setup) throws -> SplitGroup {
        var trip = SplitGroup(name: "Porto", currencyCode: "USD", kind: .trip, memberIDs: setup.flat.memberIDs)
        trip.tripStart = Date().addingTimeInterval(-4 * 86_400)
        trip.tripEnd = Date().addingTimeInterval(-86_400)
        try setup.services.groups.create(trip)
        _ = try capture("Taberna", cents: 6_480, in: setup, hoursAgo: 48)
        return trip
    }

    @Test func aLinkToATripOpensItsWrapUp() throws {
        let setup = try setup()
        // the list was worked out before the trip had anything to wrap up, as when its reminder fires
        setup.controller.update()
        #expect(setup.controller.review?.wrapUps.isEmpty == true)
        let trip = try endedTrip(in: setup)
        let router = Router()
        router.push(.group(trip.id.rawValue), in: .activity)
        // the widget's row, which can't see `DeepLink`
        #expect(router.open(SpltWidgetKind.wrapUpURL(trip.id.rawValue)))
        #expect(router.selectedTab == .activity)
        #expect(router.activityPath.isEmpty)

        setup.controller.openLinkedWrapUp(router: router)
        #expect(setup.controller.wrapping?.trip.id == trip.id)
        #expect(router.pendingWrapUp == nil)
        // the list hears of the link too, before or after, and leaves the sheet it opened
        setup.controller.closeSheets(for: router)
        #expect(setup.controller.wrapping != nil)
    }

    @Test func aLinkToATripWithNothingLeftToWrapUpOnlyShowsToSplit() throws {
        let setup = try setup()
        let trip = try endedTrip(in: setup)
        for payment in setup.file.read().pending { setup.inbox.dismiss(payment.id) }
        let router = Router()
        router.open(.wrapUp(trip.id.rawValue))

        setup.controller.openLinkedWrapUp(router: router)
        #expect(setup.controller.wrapping == nil)
        #expect(router.pendingWrapUp == nil)
        #expect(router.selectedTab == .activity)
    }

    // MARK: Links and what To Split has open

    private func wrapUp(_ payment: PendingPayment, in setup: Setup) -> InboxReview.WrapUp {
        InboxReview.WrapUp(trip: setup.flat, payments: [payment], offeredUntil: .distantFuture)
    }

    @Test func aLinkToAnotherScreenClosesWhatToSplitHasOpen() throws {
        let setup = try setup()
        let controller = setup.controller
        let payment = try capture("Taqueria", cents: 6_480, in: setup)
        let router = Router()
        controller.open(try row(payment, in: setup))
        controller.wrapping = wrapUp(payment, in: setup)
        controller.wrapUpError = "Splt couldn't add Taqueria. Try again."
        controller.showsSetup = true
        // nothing was opened yet
        controller.closeSheets(for: router)
        #expect(controller.editing != nil)
        #expect(controller.wrapping != nil)
        #expect(controller.showsSetup)

        router.open(.group(setup.flat.id.rawValue))
        controller.closeSheets(for: router)
        #expect(controller.editing == nil)
        #expect(controller.wrapping == nil)
        #expect(!controller.showsSetup)
        // or the next wrap-up would open with the old alert
        #expect(controller.wrapUpError == nil)

        // what is opened after that link is not its to close
        controller.showsSetup = true
        controller.closeSheets(for: router)
        #expect(controller.showsSetup)
    }

    /// The list can look at the payment a link asks for before or after it hears that a link was opened.
    @Test(arguments: [true, false])
    func aLinkToAPaymentClosesTheWrapUpAndKeepsTheFormItOpens(hearsOfTheLinkFirst: Bool) throws {
        let setup = try setup()
        let controller = setup.controller
        let payment = try capture("Taqueria", cents: 6_480, in: setup)
        let router = Router()
        controller.update()
        controller.wrapping = wrapUp(payment, in: setup)

        router.open(.payment(payment.id))
        if hearsOfTheLinkFirst { controller.closeSheets(for: router) }
        controller.openLinkedPayment(router: router)
        controller.closeSheets(for: router)
        #expect(controller.wrapping == nil)
        #expect(controller.editing?.payment.id == payment.id)
        #expect(router.pendingPayment == nil)
    }

    @Test func aLinkWaitsForTypedWorkInTheFormToSplitOpened() throws {
        let setup = try setup()
        let controller = setup.controller
        let payment = try capture("Taqueria", cents: 6_480, in: setup)
        controller.open(try row(payment, in: setup))
        let editing = try #require(controller.editing)
        var dependencies = ExpenseFormModel.Dependencies()
        dependencies.categories = KeywordCategorySuggester()
        dependencies.rememberedCategory = { _ in nil }
        dependencies.defaults = isolatedDefaults()
        let form = ExpenseFormModel(
            mode: .add(groupID: editing.groupID, prefill: editing.draft), services: setup.services, dependencies: dependencies
        )
        // filled in from the payment is not typed work, so a link closes it and the payment still waits
        #expect(!form.isDirty)
        form.title = "Dinner"
        #expect(form.isDirty)

        // as the form sets it
        let router = Router()
        router.hasUnsavedForm = form.isDirty
        router.open(.group(setup.flat.id.rawValue))
        controller.closeSheets(for: router)
        #expect(controller.editing == editing)

        router.hasUnsavedForm = false
        controller.closeSheets(for: router)
        #expect(controller.editing == nil)
        #expect(setup.inbox.payment(id: payment.id)?.status == .pending)
    }
}

/// Finds the same category for every payment, at once.
private struct FixedSuggester: CategorySuggesting {
    func suggest(title: String, merchant: String?) async -> CategorySuggestion? {
        CategorySuggestion(category: .gifts, source: .keyword)
    }
}
