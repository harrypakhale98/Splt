import Foundation
import SpltCore
import Testing
@testable import Splt

/// A payment split without the form ends up as the form would have saved it.
@MainActor
@Suite("Splitting a payment without the form")
struct SplitAsTheFormTests {
    private let services: DataServices
    private let me: Person
    private let sam = Person(name: "Sam")
    private let priya = Person(name: "Priya")
    /// Made first, so it is not where an expense goes when nothing says otherwise.
    private let flat: SplitGroup
    private let newest: SplitGroup
    private let inbox: PaymentInbox
    private let file: PaymentInboxFile
    private let defaults = isolatedDefaults()

    init() throws {
        services = try DataServices.inMemory()
        me = try services.people.ensureMe(name: "Me")
        try services.people.add(sam)
        try services.people.add(priya)
        flat = SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [me.id, sam.id], createdAt: Date().addingTimeInterval(-86_400))
        newest = SplitGroup(name: "Climbing", currencyCode: "USD", memberIDs: [me.id, sam.id])
        try services.groups.create(flat)
        try services.groups.create(newest)
        file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "PaymentInbox-\(UUID().uuidString).json"))
        inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        inbox.defaults = defaults
        inbox.services = services
    }

    private func pay(_ merchant: String, cents: Int64 = 4_200, code: String = "USD") throws -> PendingPayment {
        let now = Date()
        let payment = try #require(file.update {
            $0.capture(merchant: merchant, amount: Money(minorUnits: cents, currencyCode: code), date: now, source: .wallet, now: now).payment
        })
        inbox.reload()
        return payment
    }

    // MARK: What was used last

    enum Way: CaseIterable { case swipe, notification, wrapUp }

    @Test(arguments: Way.allCases)
    func theGroupIsRememberedHoweverItIsSplitAndTheCurrencyNever(_ way: Way) async throws {
        let payment = try pay("Trattoria", code: "EUR")
        let controller = InboxController(services: services, inbox: inbox, undoVisibleFor: .seconds(60), voiceOverIsRunning: { false })
        switch way {
        case .swipe:
            controller.quickSplit(InboxReview.Row(
                payment: payment, priority: .high, target: flat, category: nil, isStale: false, isInActiveTrip: false
            ))
        case .notification:
            _ = PaymentNotificationActions.handle(
                action: PaymentNotifier.Action.split, paymentID: payment.id.uuidString, groupID: flat.id.rawValue.uuidString,
                inbox: inbox, store: defaults
            )
        case .wrapUp:
            let wrapUp = InboxReview.WrapUp(trip: flat, payments: [payment], offeredUntil: .distantFuture)
            var choices = WrapUpChoices(payments: wrapUp.payments)
            #expect(controller.wrapUp(wrapUp, choices: &choices))
        }
        #expect(inbox.payment(id: payment.id)?.status == .split)

        // where "+" and Siri start next
        let lastUsed = defaults.string(forKey: ExpenseFormModel.lastGroupKey) ?? ""
        let next = AddExpenseLauncher.startingGroup(
            among: try services.groups.groups(includeArchived: false), lastUsed: lastUsed, left: LeftGroupsStore(defaults: defaults)
        )
        #expect(next == flat.id)
        // nobody was shown euros as the currency to go on in, so 500 said to Siri is still 500 of the group's own
        #expect(LastUsedStore(defaults: defaults).startingCurrency(for: flat, now: Date()) == "USD")
        let siri = IntentActions(services: services, defaults: defaults, categories: KeywordCategorySuggester())
        let said = try await siri.addExpense(title: "Groceries", amount: 500, group: flat.id.rawValue, friend: nil)
        #expect(said.amount == usdAmount(50_000))
    }

    /// The form shows the currency before you save, so the one chosen there stays, whatever is split in between.
    @Test func splittingAPaymentKeepsTheCurrencyChosenInTheForm() throws {
        LastUsedStore(defaults: defaults).rememberCurrency("EUR", in: flat)
        _ = try #require(try inbox.split(try pay("Trattoria", code: "USD"), into: flat, services: services))
        #expect(LastUsedStore(defaults: defaults).startingCurrency(for: flat, now: Date()) == "EUR")
    }

    /// Nothing starts in a friend's direct group, so one doesn't push out the group used before it.
    @Test func aFriendsDirectGroupIsNeverTheOneUsedLast() async throws {
        let direct = SplitGroup(name: "Sam", currencyCode: "USD", kind: .friend, memberIDs: [me.id, sam.id])
        try services.groups.create(direct)
        LastUsedStore(defaults: defaults).rememberGroup(flat)
        func isStillFlat() -> Bool { defaults.string(forKey: ExpenseFormModel.lastGroupKey) == flat.id.description }

        _ = try #require(try inbox.split(try pay("Cinema"), into: direct, services: services))
        #expect(isStillFlat())
        var siri = IntentActions(services: services, defaults: defaults, categories: KeywordCategorySuggester())
        siri.leftGroups = LeftGroupsStore(defaults: defaults)
        #expect(try await siri.addExpense(title: "Popcorn", amount: 9, group: nil, friend: sam.id.rawValue).isWithFriend)
        #expect(isStillFlat())
        // so one with no group said goes to it, not to the newest group
        #expect(try await siri.addExpense(title: "Milk", amount: 4, group: nil, friend: nil).groupName == "Flat")
    }

    // MARK: Who shares it

    @Test func onlyMembersShareItWhenYouAreNoLongerOne() throws {
        let others = SplitGroup(name: "Ski", currencyCode: "USD", memberIDs: [sam.id, priya.id])
        try services.groups.create(others)
        let expense = try #require(try inbox.split(try pay("Lift passes", cents: 9_000), into: others, services: services))
        #expect(expense.payers == [me.id: usdAmount(9_000)])
        #expect(expense.split == .equal(participants: [sam.id, priya.id]))
        #expect(try expense.shares().shares == [sam.id: usdAmount(4_500), priya.id: usdAmount(4_500)])
    }

    // MARK: Its category

    /// "Subway" alone says too little for the word table. Read as the title and as the shop it counted twice.
    @Test func aShopsNameCountsOnceForItsCategory() async throws {
        let form = KeywordCategorySuggester().suggestNow(title: "Subway", merchant: nil)
        #expect(form == nil)
        let payment = PendingPayment(id: UUID(), merchant: "Subway", amount: usdAmount(900), date: Date(), source: .wallet)
        #expect(PaymentScorer.kind(of: payment) == nil)
        inbox.categories = KeywordCategorySuggester()
        let caught = await inbox.capture(merchant: "Subway", amount: usdAmount(900), date: Date(), source: .wallet)
        #expect(caught != nil && caught?.category == nil)
        // a word that does say it still does
        let pizza = await inbox.capture(merchant: "Joe's Pizza", amount: usdAmount(900), date: Date(), source: .wallet)
        #expect(pizza?.category == .dining)
    }
}

/// Blocking a friend takes their direct group out of what To Split offers, in the list, the widget and the nudges.
@MainActor
@Suite("To Split and a blocked friend")
struct BlockedFriendPaymentTests {
    private let services: DataServices
    private let me: Person
    private let sam = Person(name: "Sam")
    private let direct: SplitGroup
    private let flat: SplitGroup
    private let defaults = isolatedDefaults()
    private let now = Date()

    init() throws {
        services = try DataServices.inMemory()
        me = try services.people.ensureMe(name: "Me")
        try services.people.add(sam)
        direct = SplitGroup(name: "Sam", currencyCode: "USD", kind: .friend, memberIDs: [me.id, sam.id])
        flat = SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [me.id, sam.id])
        try services.groups.create(direct)
        try services.groups.create(flat)
        // an hour before the payment, so it goes to Sam while they are not blocked
        try services.expenses.add(Expense(
            groupID: direct.id, title: "Coffee", total: usdAmount(800), date: now.addingTimeInterval(-3_600), paidBy: me.id,
            split: .equal(participants: [me.id, sam.id])
        ))
    }

    private func review(_ state: PaymentInboxState) -> InboxReview {
        InboxReview(state: state, services: services, now: now, defaults: defaults)
    }

    @Test func theirDirectGroupIsNoLongerOffered() throws {
        var state = PaymentInboxState()
        let payment = state.capture(merchant: "Taqueria", amount: usdAmount(6_480), date: now, source: .wallet, now: now).payment
        #expect(review(state).row(for: payment.id)?.target?.id == direct.id)

        let visibility = FriendVisibilityStore(defaults: defaults)
        // hiding only keeps them out of the Friends list
        visibility.set(.hidden, for: sam.id)
        #expect(review(state).row(for: payment.id)?.target?.id == direct.id)
        visibility.set(.blocked, for: sam.id)
        let blocked = review(state)
        #expect(blocked.row(for: payment.id)?.target?.id == flat.id)
        // the widget's captions, and what a nudge is written from
        let snapshot = ToSplitSnapshot(blocked, services: services, hidesDetails: false)
        #expect(snapshot.targets == [payment.id: "Flat"])
    }

    @Test func aNudgeWrittenBeforeTheBlockSplitsNothing() throws {
        let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "PaymentInbox-\(UUID().uuidString).json"))
        let payment = try #require(file.update {
            $0.capture(merchant: "Taqueria", amount: usdAmount(6_480), date: now, source: .wallet, now: now).payment
        })
        let inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        inbox.defaults = defaults
        inbox.services = services
        FriendVisibilityStore(defaults: defaults).set(.blocked, for: sam.id)
        let result = PaymentNotificationActions.handle(
            action: PaymentNotifier.Action.split, paymentID: payment.id.uuidString, groupID: direct.id.rawValue.uuidString,
            inbox: inbox, store: defaults
        )
        #expect(!result.changed)
        #expect(result.link == DeepLink.payment(payment.id).url)
        #expect(inbox.payment(id: payment.id)?.status == .pending)
        #expect(try services.expenses.expenses(in: direct.id).count == 1)
    }

    /// One typed in with them before they were blocked is still that payment, so it is never added twice.
    @Test func anExpenseWithThemStillCountsAsAdded() throws {
        var state = PaymentInboxState()
        let coffee = state.capture(merchant: "Blue Bottle", amount: usdAmount(800), date: now, source: .wallet, now: now).payment
        FriendVisibilityStore(defaults: defaults).set(.blocked, for: sam.id)
        #expect(review(state).row(for: coffee.id)?.alreadyAdded?.group.id == direct.id)

        let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "PaymentInbox-\(UUID().uuidString).json"))
        let waiting = try #require(file.update {
            $0.capture(merchant: "Blue Bottle", amount: usdAmount(800), date: now, source: .wallet, now: now).payment
        })
        let inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        inbox.defaults = defaults
        #expect(try inbox.alreadyAdded(services: services).match(for: waiting)?.group.id == direct.id)
    }
}
