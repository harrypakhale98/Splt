import Foundation
import SpltCore
import Testing
import UserNotifications
@testable import Splt

/// Holds what would be waiting to fire and the buttons set, as the system would.
@MainActor
final class FakePaymentCenter: PaymentNotificationCenter {
    var pending: [String: UNNotificationRequest] = [:]
    var delivered: [String] = []
    var categories: Set<UNNotificationCategory> = []

    func add(_ request: UNNotificationRequest) async throws {
        pending[request.identifier] = request
    }

    func pendingNotificationRequests() async -> [UNNotificationRequest] {
        Array(pending.values)
    }

    /// Those that fire just before they can be taken back, as one due that moment can.
    var firesFirst: Set<String> = []
    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        for id in identifiers {
            if firesFirst.contains(id) { deliver(id) }
            pending[id] = nil
        }
    }

    func deliveredNotificationIdentifiers() async -> [String] {
        delivered
    }

    var deliveredCategories: [String] = []
    func deliveredNotificationCategories() async -> [String] {
        deliveredCategories
    }

    /// The group each one on screen would split into, for tests that say nothing else about it.
    var deliveredGroups: [String: String] = [:]
    private var deliveredContents: [String: UNNotificationContent] = [:]
    func shownNotifications() async -> [ShownNotification] {
        delivered.map { id in
            if let content = deliveredContents[id] { return ShownNotification(identifier: id, content: content) }
            let content = UNMutableNotificationContent()
            content.userInfo = deliveredGroups[id].map { [PaymentNotifier.groupKey: $0] } ?? [:]
            return ShownNotification(identifier: id, content: content)
        }
    }

    /// One waiting comes on screen, as when its time is up.
    func deliver(_ identifier: String) {
        guard let request = pending.removeValue(forKey: identifier) else { return }
        delivered.append(identifier)
        deliveredContents[identifier] = request.content
    }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        delivered.removeAll { identifiers.contains($0) }
    }

    func notificationCategories() async -> Set<UNNotificationCategory> {
        categories
    }

    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
        self.categories = categories
    }
}

@MainActor
@Suite("Payment notifications")
struct PaymentNotifierTests {
    private struct Fixture {
        let services: DataServices
        let me: Person
        let sam: Person
        let flat: SplitGroup
    }

    private func fixture() throws -> Fixture {
        let services = try DataServices.inMemory()
        let me = try services.people.ensureMe(name: "Me")
        let sam = Person(name: "Sam")
        try services.people.add(sam)
        let flat = SplitGroup(name: "Lisbon Trip", currencyCode: "USD", memberIDs: [me.id, sam.id])
        try services.groups.create(flat)
        return Fixture(services: services, me: me, sam: sam, flat: flat)
    }

    private func row(_ payment: PendingPayment, target: SplitGroup?) -> InboxReview.Row {
        InboxReview.Row(payment: payment, priority: .high, target: target, category: nil, isStale: false, isInActiveTrip: false)
    }

    private func payment(_ merchant: String = "Blue Bottle", cents: Int64 = 1_240) -> PendingPayment {
        PendingPayment(id: UUID(), merchant: merchant, amount: Money(minorUnits: cents, currencyCode: "USD"), date: Date(), source: .wallet)
    }

    /// An inbox in its own file, with one payment waiting.
    private func waitingInbox(with services: DataServices) throws -> (inbox: PaymentInbox, payment: PendingPayment) {
        let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "PaymentInbox-\(UUID().uuidString).json"))
        let now = Date()
        let payment = try #require(file.update {
            $0.capture(merchant: "Nobu", amount: Money(minorUnits: 9_000, currencyCode: "USD"), date: now, source: .wallet, now: now).payment
        })
        let inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        inbox.defaults = isolatedDefaults()
        inbox.services = services
        return (inbox, payment)
    }

    @Test func aNudgeStillWaitingKeepsItsButtonsWhenGroupsAreTrimmed() async throws {
        let fixture = try fixture()
        let center = FakePaymentCenter()
        let older = (0..<8).map { _ in "\(PaymentNotifier.categoryPrefix).\(UUID().uuidString)" }
        center.categories = Set(older.map { UNNotificationCategory(identifier: $0, actions: [], intentIdentifiers: []) })
        // a nudge for the first group waits, and one for the second is on screen
        let waiting = UNMutableNotificationContent()
        waiting.categoryIdentifier = older[0]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 3_600, repeats: false)
        try await center.add(UNNotificationRequest(identifier: "nudge", content: waiting, trigger: trigger))
        center.deliveredCategories = [older[1]]

        _ = await PaymentNotifier.content(
            for: row(payment(), target: fixture.flat), services: fixture.services, store: isolatedDefaults(), center: center
        )
        let kept = Set(center.categories.map(\.identifier))
        #expect(kept.contains(older[0]))
        #expect(kept.contains(older[1]))
        #expect(kept.isDisjoint(with: older[2...]))
        #expect(kept.contains("\(PaymentNotifier.categoryPrefix).\(fixture.flat.id.rawValue.uuidString)"))
    }

    @Test func aFriendsDirectGroupIsNamedAfterTheFriend() async throws {
        let fixture = try fixture()
        // made under the friend's old name, which the current one replaces
        let direct = SplitGroup(name: "Samuel", currencyCode: "USD", kind: .friend, memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(direct)
        #expect(SplitTargetName.of(direct, services: fixture.services) == "Sam")
        #expect(SplitTargetName.of(fixture.flat, services: fixture.services) == "Lisbon Trip")

        let center = FakePaymentCenter()
        let content = await PaymentNotifier.content(
            for: row(payment(), target: direct), services: fixture.services, store: isolatedDefaults(), center: center
        )
        #expect(content.body.contains("Sam"))
        #expect(!content.body.contains("Direct expenses"))
        let category = try #require(center.categories.first { $0.identifier == content.categoryIdentifier })
        let split = try #require(category.actions.first { $0.identifier == PaymentNotifier.Action.split })
        #expect(split.title.contains("Sam"))
        #expect(!split.title.contains("Direct expenses"))
    }

    @Test func turningTheLockOnHidesANudgeAlreadyWaiting() async throws {
        let fixture = try fixture()
        let store = isolatedDefaults()
        store.set(true, forKey: Preferences.Key.notificationsEnabled)
        var state = PaymentInboxState()
        let now = Date()
        let waiting = state.capture(
            merchant: "Blue Bottle", amount: Money(minorUnits: 1_240, currencyCode: "USD"), date: now, source: .wallet, now: now
        ).payment
        let center = FakePaymentCenter()
        await PaymentNotifier.nudge(
            row(waiting, target: fixture.flat), delay: PaymentNotifier.pause, services: fixture.services, store: store, center: center
        )
        let id = PaymentNotifier.identifier(for: waiting.id)
        let before = try #require(center.pending[id])
        #expect(before.content.title == "Blue Bottle")
        #expect(before.content.userInfo[PaymentNotifier.groupKey] != nil)
        let firstTrigger = try #require(before.trigger as? UNTimeIntervalNotificationTrigger)
        // a nudge for a payment that was split meanwhile
        let gone = payment()
        await PaymentNotifier.nudge(row(gone, target: fixture.flat), delay: 60, services: fixture.services, store: store, center: center)
        let goneID = PaymentNotifier.identifier(for: gone.id)
        #expect(center.pending[goneID] != nil)

        store.set(true, forKey: Preferences.Key.biometricLockEnabled)
        let review = InboxReview(state: state, services: fixture.services, now: now, defaults: store)
        await PaymentNotifier.rewritePendingNudges(review: review, services: fixture.services, store: store, center: center)

        let after = try #require(center.pending[id])
        #expect(after.content.title == "Splt")
        #expect(after.content.body == String(localized: "A payment is waiting in To Split."))
        #expect(after.content.categoryIdentifier == PaymentNotifier.categoryPrefix)
        #expect(after.content.userInfo[PaymentNotifier.groupKey] == nil)
        #expect(after.content.userInfo[PaymentNotifier.paymentKey] as? String == waiting.id.uuidString)
        let trigger = try #require(after.trigger as? UNTimeIntervalNotificationTrigger)
        #expect(trigger.timeInterval <= firstTrigger.timeInterval)
        #expect(center.pending[goneID] == nil)
    }

    @Test func turningTheLockOnClearsEveryNotificationAlreadyShown() async throws {
        let fixture = try fixture()
        let store = isolatedDefaults()
        let center = FakePaymentCenter()
        let nudge = PaymentNotifier.identifier(for: UUID())
        let wrapUp = PaymentNotifier.wrapUpPrefix + UUID().uuidString
        // a payment's, the summary, a trip's, a friend's change and a reminder set for a friend
        let change = ChangeMessages.identifier(forRecordName: "A1"), reminder = ReminderScheduler.identifier(for: fixture.sam.id)
        center.delivered = [nudge, PaymentNotifier.digestID, wrapUp, change, reminder]
        let review = InboxReview(state: PaymentInboxState(), services: fixture.services, now: Date(), defaults: store)

        // with the lock off, nothing on screen changes
        await PaymentNotifier.rewritePendingNudges(review: review, services: fixture.services, store: store, center: center)
        #expect(center.delivered.count == 5)

        store.set(true, forKey: Preferences.Key.biometricLockEnabled)
        await PaymentNotifier.rewritePendingNudges(review: review, services: fixture.services, store: store, center: center)
        #expect(center.delivered.isEmpty)
    }

    @Test func turningTheLockOnClearsWhatIsShownEvenWithoutTheStore() async {
        let store = isolatedDefaults()
        let center = FakePaymentCenter()
        center.delivered = [PaymentNotifier.identifier(for: UUID()), PaymentNotifier.digestID]
        store.set(true, forKey: Preferences.Key.biometricLockEnabled)
        await PaymentNotifier.rewritePendingNudges(review: nil, services: nil, store: store, center: center)
        #expect(center.delivered.isEmpty)
    }

    /// A nudge for one payment waiting to fire, with Notifications on.
    private func waitingNudge(in fixture: Fixture, store: UserDefaults, center: FakePaymentCenter) async throws
        -> (state: PaymentInboxState, payment: PendingPayment, request: UNNotificationRequest) {
        store.set(true, forKey: Preferences.Key.notificationsEnabled)
        var state = PaymentInboxState()
        let now = Date()
        let payment = state.capture(
            merchant: "Taqueria", amount: Money(minorUnits: 6_480, currencyCode: "USD"), date: now, source: .wallet, now: now
        ).payment
        let review = InboxReview(state: state, services: fixture.services, now: now, defaults: store)
        await PaymentNotifier.follow(review, new: payment.id, services: fixture.services, store: store, center: center)
        let request = try #require(center.pending[PaymentNotifier.identifier(for: payment.id)])
        return (state, payment, request)
    }

    @Test func aWaitingNudgeFollowsTheSuggestedGroupAndKeepsItsTime() async throws {
        let fixture = try fixture()
        let store = isolatedDefaults(), center = FakePaymentCenter()
        let (state, payment, before) = try await waitingNudge(in: fixture, store: store, center: center)
        #expect(before.content.userInfo[PaymentNotifier.groupKey] as? String == fixture.flat.id.rawValue.uuidString)
        // one already on screen is left as it is
        let shown = PaymentNotifier.identifier(for: UUID())
        center.delivered = [shown]

        // that group is archived, and another takes its place
        let home = SplitGroup(name: "Home", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(home)
        try fixture.services.groups.setArchived(true, id: fixture.flat.id)
        let review = InboxReview(state: state, services: fixture.services, now: Date(), defaults: store)
        await PaymentNotifier.follow(review, new: nil, services: fixture.services, store: store, center: center)

        let after = try #require(center.pending[PaymentNotifier.identifier(for: payment.id)])
        #expect(after.content.userInfo[PaymentNotifier.groupKey] as? String == home.id.rawValue.uuidString)
        #expect(after.content.body.contains("Home"))
        #expect(!after.content.body.contains("Lisbon Trip"))
        let split = center.categories.first { $0.identifier == after.content.categoryIdentifier }?
            .actions.first { $0.identifier == PaymentNotifier.Action.split }
        #expect(split?.title.contains("Home") == true)
        let first = try #require(before.trigger as? UNTimeIntervalNotificationTrigger)
        let second = try #require(after.trigger as? UNTimeIntervalNotificationTrigger)
        #expect(second.timeInterval <= first.timeInterval)
        #expect(second.timeInterval > first.timeInterval - 60)
        #expect(center.delivered == [shown])
    }

    @Test func aWaitingNudgeSaysTheGroupsNewName() async throws {
        let fixture = try fixture()
        let store = isolatedDefaults(), center = FakePaymentCenter()
        let (state, payment, before) = try await waitingNudge(in: fixture, store: store, center: center)
        #expect(before.content.body.contains("Lisbon Trip"))
        var renamed = fixture.flat
        renamed.name = "Porto Trip"
        try fixture.services.groups.update(renamed)

        let review = InboxReview(state: state, services: fixture.services, now: Date(), defaults: store)
        await PaymentNotifier.follow(review, new: nil, services: fixture.services, store: store, center: center)
        let after = try #require(center.pending[PaymentNotifier.identifier(for: payment.id)])
        #expect(after.content.body.contains("Porto Trip"))
        #expect(!after.content.body.contains("Lisbon Trip"))
    }

    @Test func forgettingAPaymentTakesItsNotificationsBack() async throws {
        let store = isolatedDefaults(), center = FakePaymentCenter(), fixture = try fixture()
        var state = PaymentInboxState()
        let now = Date(), usd = { Money(minorUnits: $0, currencyCode: "USD") }
        // the newer one first, since a payment coming in forgets the old ones by itself
        let kept = state.capture(merchant: "Uber", amount: usd(6_100), date: now, source: .wallet, now: now).payment
        let long = now.addingTimeInterval(-91 * 86_400)
        let old = state.capture(merchant: "Nobu", amount: usd(9_000), date: long, source: .wallet, now: long).payment
        store.set(true, forKey: Preferences.Key.notificationsEnabled)
        for payment in [old, kept] {
            await PaymentNotifier.nudge(row(payment, target: fixture.flat), delay: PaymentNotifier.pause, services: fixture.services, store: store, center: center)
        }
        let ids = [old, kept].map { PaymentNotifier.identifier(for: $0.id) }
        let others = [PaymentNotifier.digestID, PaymentNotifier.wrapUpPrefix + UUID().uuidString, "splt.reminder.rent"]
        center.delivered = ids + others
        #expect(center.pending.count == 2)

        // both are still in To Split
        await PaymentNotifier.removeForgotten(state, center: center)
        #expect(Set(center.pending.keys) == Set(ids))
        #expect(center.delivered == ids + others)

        state.prune(now: now)
        #expect(state.payments.map(\.id) == [kept.id])
        await PaymentNotifier.removeForgotten(state, center: center)
        #expect(Array(center.pending.keys) == [ids[1]])
        #expect(center.delivered == [ids[1]] + others)

        // with nothing left waiting, the evening summary has nothing to say either
        state.prune(now: now.addingTimeInterval(91 * 86_400))
        await PaymentNotifier.removeForgotten(state, center: center)
        #expect(center.pending.isEmpty)
        #expect(center.delivered == Array(others.dropFirst()))
    }

    /// One due within a second is never written again, so it is taken back before it can name a friend just blocked.
    @Test func aNudgeDueAsItsFriendIsBlockedIsTakenBack() async throws {
        let fixture = try fixture()
        let store = isolatedDefaults(), center = FakePaymentCenter()
        store.set(true, forKey: Preferences.Key.notificationsEnabled)
        let direct = SplitGroup(name: "Sam", currencyCode: "USD", kind: .friend, memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(direct)
        var state = PaymentInboxState()
        let now = Date(), usd = { Money(minorUnits: $0, currencyCode: "USD") }
        let taxi = state.capture(merchant: "Taxi", amount: usd(6_480), date: now, source: .wallet, now: now).payment
        let bar = state.capture(merchant: "Bar", amount: usd(7_200), date: now, source: .wallet, now: now).payment
        let withSam = PaymentNotifier.identifier(for: taxi.id), inFlat = PaymentNotifier.identifier(for: bar.id)
        func nudge(_ payment: PendingPayment, into group: SplitGroup) async {
            await PaymentNotifier.nudge(row(payment, target: group), delay: 0, services: fixture.services, store: store, center: center)
        }
        func refresh() async {
            let review = InboxReview(state: state, services: fixture.services, now: Date(), defaults: store)
            await PaymentNotifier.follow(review, new: nil, services: fixture.services, store: store, center: center)
        }
        await nudge(taxi, into: direct)
        await nudge(bar, into: fixture.flat)
        let flats = try #require(center.pending[inFlat])

        // hiding only keeps them out of the Friends list
        let visibility = FriendVisibilityStore(defaults: store)
        visibility.set(.hidden, for: fixture.sam.id)
        await refresh()
        #expect(center.pending[withSam]?.content.body.contains("Sam") == true)

        visibility.set(.blocked, for: fixture.sam.id)
        await refresh()
        #expect(center.pending[withSam] == nil)
        #expect(center.delivered.isEmpty)
        // one that says nothing it shouldn't is left alone, since adding it again could show it twice
        #expect(center.pending[inFlat] === flats)

        // one that fires before it can be taken back goes from the screen in the same refresh
        await nudge(taxi, into: direct)
        center.firesFirst = [withSam]
        await refresh()
        #expect(center.delivered.isEmpty)
        #expect(center.pending[withSam] == nil)
    }

    /// The same for the Face ID lock, for one that still says what was bought.
    @Test func aNudgeDueAsTheLockIsTurnedOnIsTakenBack() async throws {
        let fixture = try fixture()
        let store = isolatedDefaults(), center = FakePaymentCenter()
        store.set(true, forKey: Preferences.Key.notificationsEnabled)
        var state = PaymentInboxState()
        let now = Date(), usd = { Money(minorUnits: $0, currencyCode: "USD") }
        let taxi = state.capture(merchant: "Taxi", amount: usd(6_480), date: now, source: .wallet, now: now).payment
        let bar = state.capture(merchant: "Bar", amount: usd(7_200), date: now, source: .wallet, now: now).payment
        let named = PaymentNotifier.identifier(for: taxi.id), hidden = PaymentNotifier.identifier(for: bar.id)
        func review() -> InboxReview { InboxReview(state: state, services: fixture.services, now: Date(), defaults: store) }
        // with no group to split into, only what it says tells it from one written under the lock
        func nudge(_ payment: PendingPayment, locked: Bool) async {
            store.set(locked, forKey: Preferences.Key.biometricLockEnabled)
            await PaymentNotifier.nudge(row(payment, target: nil), delay: 0, services: fixture.services, store: store, center: center)
            store.set(true, forKey: Preferences.Key.biometricLockEnabled)
        }
        await nudge(taxi, locked: false)
        await nudge(bar, locked: true)
        let bars = try #require(center.pending[hidden])
        await PaymentNotifier.rewritePendingNudges(review: review(), services: fixture.services, store: store, center: center)
        #expect(center.pending[named] == nil)
        // one written under the lock gives nothing away, so it is left alone, waiting or on screen
        #expect(center.pending[hidden] === bars)
        center.deliver(hidden)

        // one that fires before it can be taken back goes from the screen in the same refresh
        await nudge(taxi, locked: false)
        center.firesFirst = [named]
        await PaymentNotifier.follow(review(), new: nil, services: fixture.services, store: store, center: center)
        #expect(center.delivered == [hidden])
        #expect(center.pending[named] == nil && center.pending[hidden] == nil)
    }

    /// A banner over the open app can't be taken back later, so one that may no longer say what it says never shows.
    @Test func aNudgeThatSaysTooMuchShowsNoBannerWhileSpltIsOpen() async throws {
        let fixture = try fixture()
        let store = isolatedDefaults()
        let direct = SplitGroup(name: "Sam", currencyCode: "USD", kind: .friend, memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(direct)
        func nudge(into group: SplitGroup?) async -> ShownNotification {
            let taxi = payment("Taxi")
            let content = await PaymentNotifier.content(
                for: row(taxi, target: group), services: fixture.services, store: store, center: FakePaymentCenter()
            )
            return ShownNotification(identifier: PaymentNotifier.identifier(for: taxi.id), content: content)
        }
        func options(_ shown: ShownNotification) -> UNNotificationPresentationOptions {
            NotificationCoordinator.presentation(of: shown, services: fixture.services, store: store)
        }
        let withSam = await nudge(into: direct), inFlat = await nudge(into: fixture.flat), unnamed = await nudge(into: nil)
        let change = UNMutableNotificationContent()
        change.title = "Lisbon Trip"
        let other = ShownNotification(identifier: ChangeMessages.identifier(forRecordName: "A1"), content: change)
        for shown in [withSam, inFlat, unnamed, other] { #expect(options(shown) == [.banner, .sound]) }
        // only a payment's nudge needs the store, so nothing else waits for it to open
        var opened = 0
        func open() -> DataServices? {
            opened += 1
            return fixture.services
        }
        _ = NotificationCoordinator.presentation(of: other, services: open(), store: store)
        #expect(opened == 0)
        _ = NotificationCoordinator.presentation(of: withSam, services: open(), store: store)
        #expect(opened == 1)

        let visibility = FriendVisibilityStore(defaults: store)
        visibility.set(.hidden, for: fixture.sam.id)
        #expect(options(withSam) == [.banner, .sound])
        visibility.set(.blocked, for: fixture.sam.id)
        #expect(options(withSam) == [])
        for shown in [inFlat, unnamed, other] { #expect(options(shown) == [.banner, .sound]) }

        store.set(true, forKey: Preferences.Key.biometricLockEnabled)
        for shown in [withSam, inFlat, unnamed] { #expect(options(shown) == []) }
        // written under the lock, it gives nothing away
        #expect(options(await nudge(into: fixture.flat)) == [.banner, .sound])
    }

    @Test func aPaymentThatLooksAddedAlreadyGetsNoNudge() async throws {
        let fixture = try fixture()
        let store = isolatedDefaults(), center = FakePaymentCenter()
        let (state, payment, _) = try await waitingNudge(in: fixture, store: store, center: center)
        // typed in by hand before the nudge fired, so the one waiting is dropped
        try fixture.services.expenses.add(Expense(
            groupID: fixture.flat.id, title: "Dinner", total: payment.amount, date: Date(),
            paidBy: fixture.me.id, split: .equal(participants: [fixture.me.id, fixture.sam.id])
        ))
        let review = InboxReview(state: state, services: fixture.services, now: Date(), defaults: store)
        #expect(review.row(for: payment.id)?.alreadyAdded != nil)
        await PaymentNotifier.follow(review, new: nil, services: fixture.services, store: store, center: center)
        #expect(center.pending[PaymentNotifier.identifier(for: payment.id)] == nil)

        // and one typed in before the payment was caught gets none at all
        await PaymentNotifier.follow(review, new: payment.id, services: fixture.services, store: store, center: center)
        #expect(center.pending[PaymentNotifier.identifier(for: payment.id)] == nil)
    }

    @Test func splitFromANotificationWaitsWhileTheLockIsOn() throws {
        let fixture = try fixture()
        let (inbox, payment) = try waitingInbox(with: fixture.services)
        let store = isolatedDefaults()
        store.set(true, forKey: Preferences.Key.biometricLockEnabled)

        let outcome = PaymentNotificationActions.handle(
            action: PaymentNotifier.Action.split, paymentID: payment.id.uuidString,
            groupID: fixture.flat.id.rawValue.uuidString, inbox: inbox, store: store
        )
        #expect(outcome.link == DeepLink.payment(payment.id).url)
        #expect(!outcome.changed)
        #expect(inbox.payment(id: payment.id)?.status == .pending)
        #expect(try fixture.services.expenses.expenses(in: fixture.flat.id, includeDeleted: false).isEmpty)
    }

    @Test func splitFromANotificationReportsTheSavedExpense() throws {
        let fixture = try fixture()
        let (inbox, payment) = try waitingInbox(with: fixture.services)

        let outcome = PaymentNotificationActions.handle(
            action: PaymentNotifier.Action.split, paymentID: payment.id.uuidString,
            groupID: fixture.flat.id.rawValue.uuidString, inbox: inbox, store: isolatedDefaults()
        )
        #expect(outcome.link == nil)
        #expect(outcome.changed)
        #expect(inbox.payment(id: payment.id)?.status == .split)
        #expect(try fixture.services.expenses.expenses(in: fixture.flat.id, includeDeleted: false).count == 1)
    }

    @Test func splitFromANotificationLeavesAnArchivedGroupAlone() throws {
        let fixture = try fixture()
        let (inbox, payment) = try waitingInbox(with: fixture.services)
        // archived after the nudge was written, so its button still names the group
        try fixture.services.groups.setArchived(true, id: fixture.flat.id)

        let outcome = PaymentNotificationActions.handle(
            action: PaymentNotifier.Action.split, paymentID: payment.id.uuidString,
            groupID: fixture.flat.id.rawValue.uuidString, inbox: inbox, store: isolatedDefaults()
        )
        #expect(outcome.link == DeepLink.payment(payment.id).url)
        #expect(!outcome.changed)
        #expect(inbox.payment(id: payment.id)?.status == .pending)
        #expect(try fixture.services.expenses.expenses(in: fixture.flat.id, includeDeleted: true).isEmpty)
    }

    @Test func splitFromANotificationNeverRejoinsALeftGroup() throws {
        let fixture = try fixture()
        let (inbox, payment) = try waitingInbox(with: fixture.services)
        let store = isolatedDefaults()
        LeftGroupsStore(defaults: store).insert(fixture.flat.id)

        let outcome = PaymentNotificationActions.handle(
            action: PaymentNotifier.Action.split, paymentID: payment.id.uuidString,
            groupID: fixture.flat.id.rawValue.uuidString, inbox: inbox, store: store
        )
        #expect(outcome.link == DeepLink.payment(payment.id).url)
        #expect(!outcome.changed)
        #expect(inbox.payment(id: payment.id)?.status == .pending)
        #expect(try fixture.services.expenses.expenses(in: fixture.flat.id, includeDeleted: true).isEmpty)
        #expect(LeftGroupsStore(defaults: store).contains(fixture.flat.id))
    }

    @Test func aNudgeThatWouldLandAtNightWaitsForTheMorning() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute))!
        }
        let pause = PaymentNotifier.pause
        // paid at 11:30 pm: the nudge would be at 1 am, so it comes at 8
        #expect(PaymentNotifier.fireDate(after: at(1, 23, 30), delay: pause, calendar: calendar) == at(2, 8))
        // paid at 9 pm: 10:30 pm is late too
        #expect(PaymentNotifier.fireDate(after: at(1, 21), delay: pause, calendar: calendar) == at(2, 8))
        // paid at 3 am: still that morning
        #expect(PaymentNotifier.fireDate(after: at(2, 3), delay: pause, calendar: calendar) == at(2, 8))
        // the afternoon is left alone, and so is a nudge at the till on a trip
        #expect(PaymentNotifier.fireDate(after: at(1, 14), delay: pause, calendar: calendar) == at(1, 15, 30))
        #expect(PaymentNotifier.fireDate(after: at(1, 23, 30), delay: 5, calendar: calendar) == at(1, 23, 30).addingTimeInterval(5))
    }

    // MARK: The evening summary

    /// In New York, where the clocks change on 8 March and 1 November 2026.
    private var newYork: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        newYork.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    /// An inbox whose evening summary is refreshed at a chosen time, with Notifications on.
    @MainActor
    private final class SummaryInbox {
        var state = PaymentInboxState()
        let store = isolatedDefaults()
        let center = FakePaymentCenter()
        private let services: DataServices
        private let calendar: Calendar

        init(services: DataServices, calendar: Calendar) {
            self.services = services
            self.calendar = calendar
            store.set(true, forKey: Preferences.Key.notificationsEnabled)
        }

        @discardableResult
        func add(_ merchant: String, paid: Date, caught: Date? = nil, source: PendingPayment.Source = .wallet) -> UUID {
            state.capture(
                merchant: merchant, amount: Money(minorUnits: 9_000, currencyCode: "USD"), date: paid, source: source, now: caught ?? paid
            ).payment.id
        }

        func refresh(at now: Date) async {
            let review = InboxReview(state: state, services: services, now: now, calendar: calendar, defaults: store)
            await PaymentNotifier.refreshDigest(review, calendar: calendar, store: store, center: center)
        }

        var body: String? { center.pending[PaymentNotifier.digestID]?.content.body }

        /// The month, day and hour the summary waits for.
        var fires: [Int?]? {
            (center.pending[PaymentNotifier.digestID]?.trigger as? UNCalendarNotificationTrigger).map {
                [$0.dateComponents.month, $0.dateComponents.day, $0.dateComponents.hour, $0.dateComponents.minute]
            }
        }
    }

    @Test func aPaymentAfterNineIsInTheNextEveningsSummary() async throws {
        let inbox = SummaryInbox(services: try fixture().services, calendar: newYork)
        inbox.add("Taxi", paid: at(6, 1, 14))
        await inbox.refresh(at: at(6, 1, 14))
        #expect(inbox.fires == [6, 1, 21, 0])
        #expect(inbox.body?.contains("Taxi") == true)

        // paid at 10 pm: the summary that has fired listed the taxi, so the next one is only about the bar
        inbox.add("Bar", paid: at(6, 1, 22))
        await inbox.refresh(at: at(6, 1, 22))
        #expect(inbox.fires == [6, 2, 21, 0])
        #expect(inbox.body?.contains("Bar") == true)
        #expect(inbox.body?.contains("Taxi") == false)

        // the next day's refresh replaces it, and keeps last night's payment beside the new one
        inbox.add("Lunch", paid: at(6, 2, 13))
        await inbox.refresh(at: at(6, 2, 13))
        #expect(inbox.center.pending.count == 1)
        #expect(inbox.fires == [6, 2, 21, 0])
        #expect(inbox.body?.contains("Bar") == true)
        #expect(inbox.body?.contains("Lunch") == true)
        #expect(inbox.body?.contains("Taxi") == false)

        // both have been listed once that one fires
        await inbox.refresh(at: at(6, 2, 21, 30))
        #expect(inbox.center.pending.isEmpty)
    }

    @Test func aPaymentAtNineExactlyIsInOneSummary() async throws {
        let inbox = SummaryInbox(services: try fixture().services, calendar: newYork)
        inbox.add("Before", paid: at(6, 1, 20, 59))
        await inbox.refresh(at: at(6, 1, 20, 59))
        #expect(inbox.fires == [6, 1, 21, 0])
        #expect(inbox.body?.contains("Before") == true)

        inbox.add("Nine", paid: at(6, 1, 21))
        for now in [at(6, 1, 21), at(6, 2, 20, 59)] {
            await inbox.refresh(at: now)
            #expect(inbox.fires == [6, 2, 21, 0])
            #expect(inbox.body?.contains("Nine") == true)
            #expect(inbox.body?.contains("Before") == false)
        }
        await inbox.refresh(at: at(6, 2, 21))
        #expect(inbox.center.pending.isEmpty)
    }

    @Test func aClockChangeLeavesNoPaymentOutOfTheSummaryOrInTwo() async throws {
        // the clocks go forward at 2 am on 8 March, so nine to nine is 23 hours
        let spring = SummaryInbox(services: try fixture().services, calendar: newYork)
        spring.add("Listed", paid: at(3, 7, 20, 30))
        spring.add("Late", paid: at(3, 7, 21, 30))
        for now in [at(3, 7, 21, 30), at(3, 8, 10)] {
            await spring.refresh(at: now)
            #expect(spring.fires == [3, 8, 21, 0])
            #expect(spring.body?.contains("Late") == true)
            #expect(spring.body?.contains("Listed") == false)
        }

        // they go back at 2 am on 1 November, so nine to nine is 25 hours
        let autumn = SummaryInbox(services: try fixture().services, calendar: newYork)
        autumn.add("Listed", paid: at(10, 31, 20, 30))
        autumn.add("Late", paid: at(10, 31, 21, 30))
        for now in [at(10, 31, 21, 30), at(11, 1, 10)] {
            await autumn.refresh(at: now)
            #expect(autumn.fires == [11, 1, 21, 0])
            #expect(autumn.body?.contains("Late") == true)
            #expect(autumn.body?.contains("Listed") == false)
        }
    }

    @Test func aPaymentThatComesInLateIsInTheNextSummary() async throws {
        let inbox = SummaryInbox(services: try fixture().services, calendar: newYork)
        // a bank text about a payment just before nine that arrives after it, and one from last week shared by hand
        inbox.add("Texted", paid: at(6, 10, 20, 55), caught: at(6, 10, 21, 5), source: .text)
        inbox.add("Shared", paid: at(6, 4, 12), caught: at(6, 10, 22), source: .screenshot)
        await inbox.refresh(at: at(6, 10, 22))
        #expect(inbox.fires == [6, 11, 21, 0])
        #expect(inbox.body?.contains("Texted") == true)
        #expect(inbox.body?.contains("Shared") == true)
        // and in no other
        await inbox.refresh(at: at(6, 11, 21))
        #expect(inbox.center.pending.isEmpty)
    }

    @Test func theSummaryForALatePaymentHidesDetailsWithTheLockOn() async throws {
        let inbox = SummaryInbox(services: try fixture().services, calendar: newYork)
        inbox.store.set(true, forKey: Preferences.Key.biometricLockEnabled)
        inbox.add("Bar", paid: at(6, 1, 22))
        await inbox.refresh(at: at(6, 1, 22))
        #expect(inbox.fires == [6, 2, 21, 0])
        #expect(inbox.body == String(localized: "A payment is waiting in To Split."))
        let content = try #require(inbox.center.pending[PaymentNotifier.digestID]?.content)
        // titled as every other notification is while the lock is on
        #expect(content.title == "Splt")
        let said = [content.title, content.subtitle, content.body, "\(content.userInfo)"].joined(separator: " ")
        #expect(!said.contains("Bar"))
        #expect(!said.contains("90"))

        inbox.add("Taxi", paid: at(6, 1, 22, 30))
        await inbox.refresh(at: at(6, 1, 22, 30))
        #expect(inbox.body == String(localized: "Payments are waiting in To Split."))
    }

    @Test func theSummaryListsPaymentsAsASentenceDoes() async throws {
        let inbox = SummaryInbox(services: try fixture().services, calendar: newYork)
        let amount = MoneyFormatting.magnitudeString(Money(minorUnits: 9_000, currencyCode: "USD"))
        inbox.add("Taxi", paid: at(6, 1, 10))
        await inbox.refresh(at: at(6, 1, 10))
        #expect(inbox.body == "Taxi \(amount)")
        #expect(inbox.center.pending[PaymentNotifier.digestID]?.content.title == "To Split")
        // it comes every evening, so it stays silent
        #expect(inbox.center.pending[PaymentNotifier.digestID]?.content.sound == nil)

        inbox.add("Bar", paid: at(6, 1, 11))
        await inbox.refresh(at: at(6, 1, 11))
        #expect(inbox.body == "Bar \(amount) and Taxi \(amount)")

        // the three newest by name, then how many are left
        for (hour, merchant) in [(12, "Lunch"), (13, "Museum"), (14, "Ferry")] { inbox.add(merchant, paid: at(6, 1, hour)) }
        await inbox.refresh(at: at(6, 1, 14))
        #expect(inbox.body == "Ferry \(amount), Museum \(amount), Lunch \(amount), and 2 more")
    }

    @Test func everyButtonOnANudgeHasAnIcon() async throws {
        let fixture = try fixture()
        let center = FakePaymentCenter()
        let content = await PaymentNotifier.content(
            for: row(payment(), target: fixture.flat), services: fixture.services, store: isolatedDefaults(), center: center
        )
        let category = try #require(center.categories.first { $0.identifier == content.categoryIdentifier })
        #expect(category.actions.count == 3)
        #expect(category.actions.allSatisfy { $0.icon != nil })
    }

    @Test func theSummaryLeavesOutWhatWasSplitOrKeptAndFollowsTheSwitch() async throws {
        let inbox = SummaryInbox(services: try fixture().services, calendar: newYork)
        let kept = inbox.add("Kept", paid: at(6, 1, 22))
        let split = inbox.add("Split", paid: at(6, 1, 22, 5))
        let waiting = inbox.add("Waiting", paid: at(6, 1, 22, 10))
        inbox.state.resolve(id: kept, as: .dismissed, now: at(6, 1, 22, 15))
        inbox.state.resolve(id: split, as: .split, now: at(6, 1, 22, 15))
        await inbox.refresh(at: at(6, 1, 22, 15))
        #expect(inbox.body?.contains("Waiting") == true)
        #expect(inbox.body?.contains("Kept") == false)
        #expect(inbox.body?.contains("Split") == false)

        inbox.store.set(false, forKey: Preferences.Key.notificationsEnabled)
        await inbox.refresh(at: at(6, 1, 22, 20))
        #expect(inbox.center.pending.isEmpty)
        inbox.store.set(true, forKey: Preferences.Key.notificationsEnabled)
        await inbox.refresh(at: at(6, 1, 22, 25))
        #expect(inbox.body?.contains("Waiting") == true)

        // the last one waiting is kept, so there is nothing left to say
        inbox.state.resolve(id: waiting, as: .dismissed, now: at(6, 1, 22, 30))
        await inbox.refresh(at: at(6, 1, 22, 30))
        #expect(inbox.center.pending.isEmpty)
    }

    @Test func aWrapUpReminderWithNoTripLeftToWrapUpIsTakenBack() async throws {
        let fixture = try fixture()
        let center = FakePaymentCenter()
        let stale = PaymentNotifier.wrapUpPrefix + UUID().uuidString
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 3_600, repeats: false)
        try await center.add(UNNotificationRequest(identifier: stale, content: UNMutableNotificationContent(), trigger: trigger))
        // every payment from the trip was split or kept, so nothing is waiting
        let review = InboxReview(state: PaymentInboxState(), services: fixture.services, now: Date())
        await PaymentNotifier.scheduleWrapUp(review, center: center)
        #expect(center.pending[stale] == nil)
    }

    @Test func aTripThatStartsAsAnotherEndsKeepsBothReminders() async throws {
        let fixture = try fixture()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour))!
        }
        var lisbon = SplitGroup(name: "Lisbon", currencyCode: "USD", kind: .trip, memberIDs: [fixture.me.id, fixture.sam.id])
        lisbon.tripStart = at(1, 12)
        lisbon.tripEnd = at(5, 12)
        var porto = SplitGroup(name: "Porto", currencyCode: "USD", kind: .trip, memberIDs: [fixture.me.id, fixture.sam.id])
        porto.tripStart = at(5, 12)
        porto.tripEnd = at(8, 12)
        try fixture.services.groups.create(lisbon)
        try fixture.services.groups.create(porto)
        var state = PaymentInboxState()
        _ = state.capture(merchant: "Taxi", amount: Money(minorUnits: 2_000, currencyCode: "USD"), date: at(3, 10), source: .wallet, now: at(3, 10))
        _ = state.capture(merchant: "Train", amount: Money(minorUnits: 3_000, currencyCode: "USD"), date: at(5, 9), source: .wallet, now: at(5, 9))
        let store = isolatedDefaults()
        store.set(true, forKey: Preferences.Key.notificationsEnabled)
        let center = FakePaymentCenter()
        // on the morning both trips share, Porto is the active one, and Lisbon still ends that evening
        let review = InboxReview(state: state, services: fixture.services, now: at(5, 10), calendar: calendar)
        #expect(review.activeTrip?.id == porto.id)
        await PaymentNotifier.scheduleWrapUp(review, calendar: calendar, store: store, center: center)
        #expect(Set(center.pending.keys) == [
            PaymentNotifier.wrapUpPrefix + lisbon.id.rawValue.uuidString,
            PaymentNotifier.wrapUpPrefix + porto.id.rawValue.uuidString
        ])
        // once Lisbon's evening has come, only Porto's reminder is still to come
        let later = InboxReview(state: state, services: fixture.services, now: at(5, 21), calendar: calendar)
        await PaymentNotifier.scheduleWrapUp(later, calendar: calendar, store: store, center: center)
        #expect(Set(center.pending.keys) == [PaymentNotifier.wrapUpPrefix + porto.id.rawValue.uuidString])
    }

    @Test func theWrapUpReminderHidesTheTripWithTheLockOn() async throws {
        let fixture = try fixture()
        var trip = SplitGroup(name: "Porto", currencyCode: "USD", kind: .trip, memberIDs: [fixture.me.id, fixture.sam.id])
        trip.tripStart = at(6, 1, 12)
        trip.tripEnd = at(6, 3, 12)
        try fixture.services.groups.create(trip)
        var state = PaymentInboxState()
        _ = state.capture(merchant: "Taxi", amount: Money(minorUnits: 2_000, currencyCode: "USD"), date: at(6, 2, 10), source: .wallet, now: at(6, 2, 10))
        let store = isolatedDefaults(), center = FakePaymentCenter()
        store.set(true, forKey: Preferences.Key.notificationsEnabled)
        let review = InboxReview(state: state, services: fixture.services, now: at(6, 2, 11), calendar: newYork, defaults: store)
        let id = PaymentNotifier.wrapUpPrefix + trip.id.rawValue.uuidString

        await PaymentNotifier.scheduleWrapUp(review, calendar: newYork, store: store, center: center)
        #expect(center.pending[id]?.content.title == "Wrap Up Porto")
        // it comes once for a trip, so it sounds, and a tap opens the trip's wrap-up
        #expect(center.pending[id]?.content.sound != nil)
        let link = center.pending[id]?.content.userInfo[SystemReminderCenter.linkKey] as? String
        #expect(link == DeepLink.wrapUp(trip.id.rawValue).url.absoluteString)

        // the lock is read from the store given, as the Notifications switch is
        store.set(true, forKey: Preferences.Key.biometricLockEnabled)
        await PaymentNotifier.scheduleWrapUp(review, calendar: newYork, store: store, center: center)
        #expect(center.pending[id]?.content.title == "Splt")
        #expect(center.pending[id]?.content.body == String(localized: "A trip is ready to wrap up."))
    }

    @Test func theWrapUpIsOfferedWhenItsReminderFires() throws {
        let fixture = try fixture()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour))!
        }
        var trip = SplitGroup(name: "Porto", currencyCode: "USD", kind: .trip, memberIDs: [fixture.me.id, fixture.sam.id])
        trip.tripStart = at(1, 12)
        trip.tripEnd = at(3, 12)
        try fixture.services.groups.create(trip)
        let range = try #require(SplitTargetPicker.tripRange(of: trip, calendar: calendar))
        #expect(InboxReview.wrapUpOpens(range, calendar: calendar) == at(3, InboxReview.wrapUpHour))

        var state = PaymentInboxState()
        _ = state.capture(merchant: "Taxi", amount: Money(minorUnits: 2_000, currencyCode: "USD"), date: at(2, 10), source: .wallet, now: at(2, 10))
        let before = InboxReview(state: state, services: fixture.services, now: at(3, 19), calendar: calendar)
        #expect(before.wrapUps.isEmpty)
        // the reminder fires at eight on the last evening, and tapping it finds the wrap-up waiting
        let after = InboxReview(state: state, services: fixture.services, now: at(3, 20), calendar: calendar)
        #expect(after.wrapUps.map(\.trip.id) == [trip.id])
    }

    @Test func keepingAPaymentFromANotificationSavesNoExpense() throws {
        let fixture = try fixture()
        let (inbox, payment) = try waitingInbox(with: fixture.services)

        let outcome = PaymentNotificationActions.handle(
            action: PaymentNotifier.Action.notShared, paymentID: payment.id.uuidString, groupID: nil,
            inbox: inbox, store: isolatedDefaults()
        )
        #expect(outcome.link == nil)
        #expect(!outcome.changed)
        #expect(inbox.payment(id: payment.id)?.status == .dismissed)
    }
}
