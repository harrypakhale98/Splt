import Foundation
import SpltCore
import Synchronization
import Testing
@testable import Splt

@MainActor
private final class FakeReminderCenter: ReminderCenter {
    var authorized: Bool
    var grants: Bool
    var added: [ReminderRequest] = []
    /// What is waiting to fire, by identifier, as the system would hold it.
    var waiting: [String: ReminderRequest] = [:]
    var removed: [String] = []
    var removedPrefixes: [String] = []
    var asked = 0
    /// Holds up each add or read, after a read has taken its answer, as the system can.
    var addLatch: Latch?
    var pendingLatch: Latch?

    init(authorized: Bool = true, grants: Bool = true) {
        self.authorized = authorized
        self.grants = grants
    }

    func isAuthorized() async -> Bool { authorized }

    func requestAuthorization() async -> Bool {
        asked += 1
        authorized = grants
        return grants
    }

    func add(_ request: ReminderRequest) async throws {
        await addLatch?.pass()
        added.append(request)
        waiting[request.identifier] = request
    }

    func remove(identifier: String) async {
        removed.append(identifier)
        waiting[identifier] = nil
    }

    func removeAll(withPrefix prefix: String) async { removedPrefixes.append(prefix) }

    func pending(withPrefix prefix: String) async -> [ReminderRequest] {
        let answer = waiting.values.filter { $0.identifier.hasPrefix(prefix) }.sorted { $0.identifier < $1.identifier }
        await pendingLatch?.pass()
        return answer
    }
}

/// Stops whoever passes until it is opened.
@MainActor
private final class Latch {
    private(set) var isReached = false
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        isReached = true
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

@MainActor
@Suite("Reminders")
struct ReminderTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private let english = Locale(identifier: "en_US")
    private let noon = Date(timeIntervalSince1970: 1_750_000_000)

    private func scheduler(
        _ center: FakeReminderCenter, enabled: Bool = true, blocked: PersonID? = nil, gate: ReminderGate = ReminderGate()
    ) -> ReminderScheduler {
        let visibility = FriendVisibilityStore(defaults: isolatedDefaults())
        if let blocked { visibility.set(.blocked, for: blocked) }
        return ReminderScheduler(
            center: center, notificationsEnabled: { enabled }, visibility: visibility,
            now: { noon }, calendar: calendar, gate: gate
        )
    }

    @Test func messageIsFriendlyAndListsEveryAmount() {
        let text = ReminderMessage.shareText(
            friendName: "Maya Chen", amounts: [usdAmount(1250), Money(minorUnits: 300, currencyCode: "EUR")],
            locale: english
        )
        #expect(text.contains("Maya"))
        #expect(!text.contains("Chen"))
        #expect(text.contains("$12.50"))
        #expect(text.contains("\u{20AC}3.00"))
        #expect(text.contains("a reminder that I'm owed"))
    }

    @Test func messageNamesASingleGroup() {
        let text = ReminderMessage.shareText(friendName: "Sam", amounts: [usdAmount(500)], groupNames: ["Lisbon Trip"], locale: english)
        #expect(text.contains("Lisbon Trip"))
        let several = ReminderMessage.shareText(friendName: "Sam", amounts: [usdAmount(500)], groupNames: ["A", "B"], locale: english)
        #expect(!several.contains("for A"))
    }

    @Test func messageSkipsAmountsYouOwe() {
        let text = ReminderMessage.shareText(friendName: "Sam", amounts: [usdAmount(500), Money(minorUnits: -900, currencyCode: "EUR")], locale: english)
        #expect(text.contains("$5.00"))
        #expect(!text.contains("9.00"))
    }

    @Test func notificationReadsGently() {
        #expect(ReminderMessage.notificationTitle(friendName: "Sam Rivera").contains("Sam"))
        let body = ReminderMessage.notificationBody(friendName: "Sam Rivera", amounts: [usdAmount(500)], locale: english)
        #expect(body.contains("$5.00"))
    }

    @Test func firesMidMorningAfterTheChosenDelay() {
        let tomorrow = ReminderDelay.tomorrow.fireDate(from: noon, calendar: calendar)
        let parts = calendar.dateComponents([.day, .hour, .minute], from: tomorrow)
        let today = calendar.dateComponents([.day], from: noon)
        #expect(parts.hour == 10 && parts.minute == 0)
        #expect(parts.day == (today.day ?? 0) + 1)
        let week = ReminderDelay.inAWeek.fireDate(from: noon, calendar: calendar)
        #expect(calendar.dateComponents([.day], from: noon, to: week).day == 6)
        #expect(ReminderDelay.inThreeDays.days == 3)
    }

    @Test func schedulesOneReminderForTheFriend() async {
        let center = FakeReminderCenter()
        let friend = Person(name: "Sam")
        let outcome = await scheduler(center).schedule(for: friend, owed: [usdAmount(500)], after: .inThreeDays)
        guard case .scheduled(let date) = outcome else { Issue.record("expected a scheduled reminder"); return }
        let request = center.added.first
        #expect(request?.identifier == ReminderScheduler.identifier(for: friend.id))
        #expect(request?.fireDate == date)
        #expect(request?.link == DeepLink.friend(friend.id.rawValue).url)
        #expect(center.asked == 0)
    }

    @Test func staysQuietUntilNotificationsAreOnInSettings() async {
        let center = FakeReminderCenter()
        let outcome = await scheduler(center, enabled: false).schedule(for: Person(name: "Sam"), owed: [usdAmount(500)], after: .tomorrow)
        #expect(outcome == .turnedOffInSettings)
        #expect(center.added.isEmpty)
        #expect(center.asked == 0)
    }

    @Test func asksTheSystemOnceAndRespectsAnAnswerOfNo() async {
        let center = FakeReminderCenter(authorized: false, grants: false)
        let outcome = await scheduler(center).schedule(for: Person(name: "Sam"), owed: [usdAmount(500)], after: .tomorrow)
        #expect(outcome == .notAllowed)
        #expect(center.asked == 1)
        #expect(center.added.isEmpty)
    }

    @Test func asksPermissionWhenNotDecidedYet() async {
        let center = FakeReminderCenter(authorized: false, grants: true)
        let outcome = await scheduler(center).schedule(for: Person(name: "Sam"), owed: [usdAmount(500)], after: .tomorrow)
        guard case .scheduled = outcome else { Issue.record("expected a scheduled reminder"); return }
        #expect(center.added.count == 1)
    }

    @Test func doesNotRemindAboutDebtsYouOwe() async {
        let center = FakeReminderCenter()
        let outcome = await scheduler(center).schedule(for: Person(name: "Sam"), owed: [usdAmount(-500)], after: .tomorrow)
        #expect(outcome == .nothingOwed)
        #expect(center.added.isEmpty)
    }

    @Test func doesNotRemindAboutBlockedPeople() async {
        let center = FakeReminderCenter()
        let friend = Person(name: "Sam")
        let outcome = await scheduler(center, blocked: friend.id).schedule(for: friend, owed: [usdAmount(500)], after: .tomorrow)
        #expect(outcome == .blocked)
        #expect(center.added.isEmpty)
    }

    @Test func cancellingRemovesTheFriendsReminder() async {
        let center = FakeReminderCenter()
        let friend = Person(name: "Sam")
        await scheduler(center).cancel(for: friend.id)
        #expect(center.removed == [ReminderScheduler.identifier(for: friend.id)])
    }

    @Test func theSystemIsAskedToRemoveAReminderOffTheMainThread() async {
        let calls = Mutex<[(identifiers: [String], onMain: Bool)]>([])
        let center = SystemReminderCenter { identifiers in
            calls.withLock { $0.append((identifiers, Thread.isMainThread)) }
        }
        await center.remove(identifier: "reminder.x")
        let made = calls.withLock { $0 }
        #expect(made.map { $0.identifiers } == [["reminder.x"]])
        #expect(made.map { $0.onMain } == [false])
    }

    @Test func turningNotificationsOffDropsEveryReminder() async {
        let center = FakeReminderCenter()
        await scheduler(center, enabled: false).cancelAll()
        #expect(center.removedPrefixes == [ReminderScheduler.identifierPrefix])
        #expect(ReminderScheduler.identifier(for: PersonID()).hasPrefix(ReminderScheduler.identifierPrefix))
        #expect(center.removed.isEmpty)
    }

    @Test func blockingAFriendDropsTheirReminder() async throws {
        let fixture = try Fixture()
        let center = FakeReminderCenter()
        let model = FriendsViewModel(
            services: fixture.services, visibility: FriendVisibilityStore(defaults: isolatedDefaults()),
            reminders: scheduler(center)
        )
        model.setState(.hidden, for: fixture.sam.id)
        #expect(model.reminderCancellation == nil)
        model.setState(.blocked, for: fixture.sam.id)
        await model.reminderCancellation?.value
        #expect(center.removed == [ReminderScheduler.identifier(for: fixture.sam.id)])
    }

    private func waitingReminder(for friend: PersonID, body: String = "old") -> ReminderRequest {
        ReminderRequest(
            identifier: ReminderScheduler.identifier(for: friend), title: "Reminder", body: body,
            fireDate: noon.addingTimeInterval(86_400), link: DeepLink.friend(friend.rawValue).url
        )
    }

    private func sweeper(
        _ center: FakeReminderCenter, enabled: Bool = true, hiding: @escaping @MainActor () -> Bool = { false },
        visibility: FriendVisibilityStore = FriendVisibilityStore(defaults: isolatedDefaults()),
        gate: ReminderGate = ReminderGate(), observesApp: Bool = false
    ) -> ReminderSweeper {
        ReminderSweeper(
            center: center, notificationsEnabled: { enabled }, isHidingDetails: hiding,
            visibility: visibility, gate: gate, observesApp: observesApp
        )
    }

    @Test func remindersFollowTheBalancesWithoutTheFriendsTab() async throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000, splitBetween: [fixture.me.id, fixture.sam.id])
        let gone = PersonID()
        let center = FakeReminderCenter()
        for friend in [fixture.sam.id, fixture.priya.id, gone] {
            center.waiting[ReminderScheduler.identifier(for: friend)] = waitingReminder(for: friend)
        }
        let reminders = sweeper(center)
        // the store hands every refresh over, whichever screen is open
        let store = FriendsStore(people: fixture.services.people, reminders: reminders)
        await reminders.settle()
        // Priya owes nothing and the third person no longer exists
        #expect(Set(center.removed) == [ReminderScheduler.identifier(for: fixture.priya.id), ReminderScheduler.identifier(for: gone)])
        let kept = try #require(center.waiting[ReminderScheduler.identifier(for: fixture.sam.id)])
        #expect(kept.body.contains("15"))
        #expect(kept.fireDate == noon.addingTimeInterval(86_400))
        #expect(kept.link == DeepLink.friend(fixture.sam.id.rawValue).url)

        // Sam pays you back on another device; the sync save refreshes the store
        try fixture.services.payments.record(Payment(
            groupID: fixture.group.id, payer: fixture.sam.id, receiver: fixture.me.id, amount: usdAmount(1500), date: fixture.clock.start
        ))
        store.refresh()
        await reminders.settle()
        #expect(center.waiting.isEmpty)
    }

    @Test func anUnrelatedSaveLeavesRemindersAlone() async throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000, splitBetween: [fixture.me.id, fixture.sam.id])
        let center = FakeReminderCenter()
        center.waiting[ReminderScheduler.identifier(for: fixture.sam.id)] = waitingReminder(for: fixture.sam.id)
        let reminders = sweeper(center)
        let store = FriendsStore(people: fixture.services.people, reminders: reminders)
        await reminders.settle()
        let written = center.added.count
        store.refresh()
        await reminders.settle()
        #expect(center.added.count == written)
    }

    @Test func blockedFriendsLoseTheirReminderAndNothingHappensWhileTurnedOff() async throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000, splitBetween: [fixture.me.id, fixture.sam.id])
        let center = FakeReminderCenter()
        center.waiting[ReminderScheduler.identifier(for: fixture.sam.id)] = waitingReminder(for: fixture.sam.id)
        let off = sweeper(center, enabled: false)
        _ = FriendsStore(people: fixture.services.people, reminders: off)
        await off.settle()
        #expect(center.removed.isEmpty && center.added.isEmpty)

        let visibility = FriendVisibilityStore(defaults: isolatedDefaults())
        visibility.set(.blocked, for: fixture.sam.id)
        let on = sweeper(center, visibility: visibility)
        _ = FriendsStore(people: fixture.services.people, reminders: on)
        await on.settle()
        #expect(center.removed == [ReminderScheduler.identifier(for: fixture.sam.id)])
    }

    @Test func turningTheLockOnOrOffWritesPendingRemindersAgain() async throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000, splitBetween: [fixture.me.id, fixture.sam.id])
        let center = FakeReminderCenter()
        center.waiting[ReminderScheduler.identifier(for: fixture.sam.id)] = waitingReminder(for: fixture.sam.id)
        @MainActor final class Lock { var on = false }
        let lock = Lock()
        let reminders = sweeper(center, hiding: { lock.on }, observesApp: true)
        _ = FriendsStore(people: fixture.services.people, reminders: reminders)
        await reminders.settle()
        let written = center.added.count
        lock.on = true
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        #expect(await eventually { center.added.count == written + 1 })
        await reminders.settle()
        #expect(center.added.last?.identifier == ReminderScheduler.identifier(for: fixture.sam.id))
        lock.on = false
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        #expect(await eventually { center.added.count == written + 2 })
    }

    @Test func lockedRemindersSayNothingAboutAmounts() {
        let store = isolatedDefaults()
        store.set(true, forKey: Preferences.Key.biometricLockEnabled)
        let request = NotificationPrivacy.apply(to: waitingReminder(for: PersonID(), body: "Sam may still owe you $15.00."), store: store)
        #expect(request.title == "Splt")
        #expect(request.body == NotificationPrivacy.genericBody)
    }

    @Test func turningNotificationsOffFindsEveryPaymentNotification() {
        let payment = PaymentNotifier.identifier(for: UUID())
        let wrapUp = PaymentNotifier.wrapUpPrefix + UUID().uuidString
        let ids = [payment, wrapUp, PaymentNotifier.digestID, ReminderScheduler.identifier(for: PersonID()), "splt.activity.A1"]
        #expect(PaymentNotifier.scheduledByThis(among: ids) == [payment, wrapUp, PaymentNotifier.digestID])
    }

    // MARK: The reminder already set, in the Remind sheet

    @Test func theSheetShowsNoReminderWhenNoneIsSet() async {
        let model = FriendReminderModel(friend: Person(name: "Sam"), scheduler: scheduler(FakeReminderCenter()))
        await model.refresh()
        #expect(model.fireDate == nil)
        #expect(model.outcome == nil)
    }

    @Test func theSheetShowsTheReminderSetEarlierAndCancelsIt() async {
        let center = FakeReminderCenter()
        let sam = Person(name: "Sam")
        let request = waitingReminder(for: sam.id)
        center.waiting[request.identifier] = request
        let model = FriendReminderModel(friend: sam, scheduler: scheduler(center))
        await model.refresh()
        #expect(model.fireDate == request.fireDate)

        #expect(await model.cancel())
        #expect(model.fireDate == nil)
        #expect(center.waiting.isEmpty)
        await model.refresh()
        #expect(model.fireDate == nil)
    }

    @Test func settingAnotherReminderReplacesTheOneShown() async {
        let center = FakeReminderCenter()
        let sam = Person(name: "Sam")
        let model = FriendReminderModel(friend: sam, scheduler: scheduler(center))
        let first = await model.schedule(owed: [usdAmount(500)], after: .tomorrow)
        #expect(first == .scheduled(ReminderDelay.tomorrow.fireDate(from: noon, calendar: calendar)))
        _ = await model.schedule(owed: [usdAmount(500)], after: .inAWeek)
        let week = ReminderDelay.inAWeek.fireDate(from: noon, calendar: calendar)
        #expect(model.fireDate == week)
        #expect(center.waiting.values.map(\.fireDate) == [week])
        #expect(await model.cancel())
        #expect(center.waiting.isEmpty)
    }

    @Test func theSheetIgnoresAnotherFriendsReminder() async {
        let center = FakeReminderCenter()
        let sam = Person(name: "Sam")
        let priya = waitingReminder(for: PersonID())
        // starts with Sam's identifier without being it
        var longer = waitingReminder(for: sam.id)
        longer.identifier += ".extra"
        center.waiting = [priya.identifier: priya, longer.identifier: longer]
        let model = FriendReminderModel(friend: sam, scheduler: scheduler(center))
        await model.refresh()
        #expect(model.fireDate == nil)
        #expect(await model.cancel())
        #expect(Set(center.waiting.keys) == [priya.identifier, longer.identifier])
    }

    @Test func aReminderThatFiredLeavesTheSheet() async {
        let center = FakeReminderCenter()
        let sam = Person(name: "Sam")
        let model = FriendReminderModel(friend: sam, scheduler: scheduler(center))
        _ = await model.schedule(owed: [usdAmount(500)], after: .tomorrow)
        #expect(model.fireDate != nil)
        center.waiting = [:]
        await model.refresh()
        #expect(model.fireDate == nil)

        // due already, though the system still lists it
        var due = waitingReminder(for: sam.id)
        due.fireDate = noon
        center.waiting[due.identifier] = due
        await model.refresh()
        #expect(model.fireDate == nil)
    }

    @Test func noReminderShowsWhenItCouldNotArrive() async {
        let sam = Person(name: "Sam")
        let request = waitingReminder(for: sam.id)
        let center = FakeReminderCenter()
        center.waiting[request.identifier] = request
        #expect(await scheduler(center).pendingDate(for: sam.id) == request.fireDate)
        #expect(await scheduler(center, enabled: false).pendingDate(for: sam.id) == nil)
        #expect(await scheduler(center, blocked: sam.id).pendingDate(for: sam.id) == nil)
        center.authorized = false
        #expect(await scheduler(center).pendingDate(for: sam.id) == nil)
        #expect(center.asked == 0)
    }

    @Test func aReminderThatCouldNotBeSetKeepsTheEarlierOne() async {
        let sam = Person(name: "Sam")
        let request = waitingReminder(for: sam.id)
        let center = FakeReminderCenter()
        center.waiting[request.identifier] = request
        let model = FriendReminderModel(friend: sam, scheduler: scheduler(center))
        #expect(await model.schedule(owed: [], after: .tomorrow) == .nothingOwed)
        #expect(model.fireDate == request.fireDate)
    }

    @Test func theFooterStopsSayingNotificationsAreOffOnceTheyAreOn() async {
        let center = FakeReminderCenter(authorized: false, grants: false)
        let model = FriendReminderModel(friend: Person(name: "Sam"), scheduler: scheduler(center))
        _ = await model.schedule(owed: [usdAmount(500)], after: .tomorrow)
        #expect(model.outcome == .notAllowed)
        await model.refresh()
        #expect(model.outcome == .notAllowed)
        center.authorized = true
        await model.refresh()
        #expect(model.outcome == nil)
    }

    @Test func aReadBegunBeforeCancellingDoesNotBringTheDateBack() async {
        let center = FakeReminderCenter()
        let sam = Person(name: "Sam")
        let request = waitingReminder(for: sam.id)
        center.waiting[request.identifier] = request
        let model = FriendReminderModel(friend: sam, scheduler: scheduler(center))
        await model.refresh()
        #expect(model.fireDate == request.fireDate)

        let latch = Latch()
        center.pendingLatch = latch
        let read = Task { await model.refresh() }
        #expect(await eventually { latch.isReached })
        let cancel = Task { await model.cancel() }
        await letOthersRun()
        latch.open()
        #expect(await cancel.value)
        await read.value
        #expect(model.fireDate == nil)
        #expect(center.waiting.isEmpty)
    }

    @Test func aSweepUnderWayDoesNotPutBackACancelledReminder() async throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000, splitBetween: [fixture.me.id, fixture.sam.id])
        let request = waitingReminder(for: fixture.sam.id)
        let center = FakeReminderCenter()
        center.waiting[request.identifier] = request
        let latch = Latch()
        center.addLatch = latch
        let gate = ReminderGate()
        let reminders = sweeper(center, gate: gate)
        _ = FriendsStore(people: fixture.services.people, reminders: reminders)
        // the sweep has read Sam's reminder and is about to write it back
        #expect(await eventually { latch.isReached })
        let cancel = Task { await scheduler(center, gate: gate).cancel(for: fixture.sam.id) }
        await letOthersRun()
        latch.open()
        await cancel.value
        await reminders.settle()
        #expect(center.waiting.isEmpty)
    }

    @Test func aSweepUnderWayDoesNotPutAnOldDateOverANewOne() async throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000, splitBetween: [fixture.me.id, fixture.sam.id])
        let request = waitingReminder(for: fixture.sam.id)
        let center = FakeReminderCenter()
        center.waiting[request.identifier] = request
        let latch = Latch()
        // held after the sweep has read the old date
        center.pendingLatch = latch
        let gate = ReminderGate()
        let reminders = sweeper(center, gate: gate)
        _ = FriendsStore(people: fixture.services.people, reminders: reminders)
        #expect(await eventually { latch.isReached })
        let set = Task {
            await scheduler(center, gate: gate).schedule(for: fixture.sam, owed: [usdAmount(1500)], after: .inAWeek)
        }
        await letOthersRun()
        latch.open()
        let week = ReminderDelay.inAWeek.fireDate(from: noon, calendar: calendar)
        #expect(await set.value == .scheduled(week))
        await reminders.settle()
        #expect(center.waiting[request.identifier]?.fireDate == week)
    }

    /// Gives a task just started the chance to get as far as it can.
    private func letOthersRun() async {
        for _ in 0..<50 { await Task.yield() }
    }

    @Test func theFireTimeNamesTheDayAndLeavesOutThisYear() throws {
        let friday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 10)))
        let earlier = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 22)))
        let lastYear = try #require(calendar.date(from: DateComponents(year: 2025, month: 12, day: 30)))
        // the space before AM is a narrow one
        func text(now: Date) -> String {
            ReminderMessage.fireTime(friday, now: now, calendar: calendar, locale: english)
                .replacingOccurrences(of: "\u{202F}", with: " ")
        }
        #expect(text(now: earlier) == "Fri, Dec 25 at 10:00 AM")
        #expect(text(now: lastYear) == "Fri, Dec 25, 2026 at 10:00 AM")
    }

    @Test func reminderIdentifiersNameTheirFriend() {
        let friend = PersonID()
        #expect(ReminderScheduler.friend(in: ReminderScheduler.identifier(for: friend)) == friend)
        #expect(ReminderScheduler.friend(in: "splt.activity.A1") == nil)
    }
}
