import Foundation
import SpltCore
import Testing
@testable import Splt

/// A notification poster that keeps what it was asked to show.
@MainActor
final class FakePoster: LocalNotificationPosting {
    var authorized = true
    private(set) var posted: [LocalNotificationContent] = []
    private(set) var requested = 0

    func isAuthorized() async -> Bool { authorized }
    func requestAuthorization() async -> Bool {
        requested += 1
        return authorized
    }
    func post(_ content: LocalNotificationContent) async { posted.append(content) }

    private(set) var withdrawn: [String] = []
    func withdraw(identifiers: [String]) { withdrawn += identifiers }
}

/// Keeps every number the app put on its icon.
@MainActor
final class BadgeRecorder {
    private(set) var shown: [Int] = []

    func badge(enabled: Bool = true) -> AppIconBadge {
        AppIconBadge(isEnabled: { enabled }, apply: { [weak self] in self?.shown.append($0) })
    }
}

@MainActor
@Suite("App icon badge")
struct AppIconBadgeTests {
    @Test func showsTheUnreadCountOnlyWhileNotificationsAreOn() async {
        let recorder = BadgeRecorder()
        await recorder.badge().show(unread: 3)
        await recorder.badge(enabled: false).show(unread: 3)
        await recorder.badge().show(unread: -1)
        #expect(recorder.shown == [3, 0, 0])
    }
}

@MainActor
@Suite("Change messages")
struct ChangeMessagesTests {
    private let now = Date(timeIntervalSince1970: 1_750_000_000)
    private let sam = PersonID()
    private let me = PersonID()
    private let group = GroupID()

    private var names: ChangeMessages.Names {
        let sam = sam
        let me = me
        let group = group
        return ChangeMessages.Names(
            me: me,
            person: { $0 == sam ? "Sam" : ($0 == me ? "Me" : nil) },
            group: { $0 == group ? "Lisbon" : nil }, locale: Locale(identifier: "en_US")
        )
    }

    private func activity(
        _ event: ActivityEvent, actor: PersonID? = nil, age: TimeInterval = 60, name: String = UUID().uuidString
    ) -> SyncPayload {
        var fields = SyncFields()
        fields.set("groupID", group.rawValue)
        fields.set("actorID", (actor ?? sam).rawValue)
        fields.set("kind", event.kind.rawValue)
        fields.set("event", RecordCoding.encode(event))
        fields.set("createdAt", now.addingTimeInterval(-age))
        return SyncPayload(recordType: .activity, recordName: name, modifiedAt: now, fields: fields)
    }

    private func reference(_ title: String) -> ExpenseReference {
        ExpenseReference(id: ExpenseID(), title: title, amount: Money(minorUnits: 4200, currencyCode: "EUR"))
    }

    @Test func friendsAreToldWhatSomeoneAdded() {
        let payload = activity(.expenseAdded(reference("Dinner")), name: "A1")
        let contents = ChangeMessages.contents(for: [payload], names: names, now: now)
        #expect(contents.map(\.identifier) == ["splt.activity.A1"])
        #expect(contents.map(\.title) == ["Splt"])
        #expect(contents.map(\.body) == ["Sam added Dinner in Lisbon"])
    }

    @Test func eachKindOfEventHasASentence() {
        let events: [(ActivityEvent, String)] = [
            (.expenseEdited(reference("Taxi")), "Sam edited Taxi in Lisbon"),
            (.expenseDeleted(reference("Taxi")), "Sam deleted Taxi in Lisbon"),
            (.paymentRecorded(payment(sam, me)), "Sam paid you $20.00 in Lisbon"),
            (.paymentRecorded(payment(me, sam)), "You paid Sam $20.00 in Lisbon"),
            (.paymentRecorded(payment(PersonID(), me)), "Someone paid you $20.00 in Lisbon"),
            (.paymentRecorded(payment(sam, PersonID())), "Sam paid someone $20.00 in Lisbon"),
            (.paymentUndone(payment(me, sam)), "Sam undid you paying Sam $20.00 in Lisbon"),
            // the comment is the end of the line, so the group isn't put after it
            (.commentAdded(expense: reference("Taxi"), text: "ha"), "Sam commented on Taxi: ha"),
            (.commentAdded(expense: nil, text: "hi"), "Sam commented: hi"),
            (.memberAdded(me), "Sam added you to Lisbon"),
            (.memberRemoved(me), "Sam removed you from Lisbon"),
            (.memberAdded(sam), "Sam joined Lisbon"),
            (.memberRemoved(sam), "Sam left Lisbon"),
            (.memberAdded(PersonID()), "Sam added someone to Lisbon"),
            (.memberRemoved(PersonID()), "Sam removed someone from Lisbon"),
            (.groupArchived, "Sam archived Lisbon"),
            (.groupRestored, "Sam restored Lisbon"),
            (.groupRenamed(from: "A", to: "B"), "Sam renamed A to B"),
            (.expensesImported(expenses: 5, payments: 1), "Sam imported 5 expenses and 1 payment in Lisbon"),
            // the amount is what you owe in that group, so it is named once, right after it
            (.reminderSent(to: me, amounts: [Money(minorUnits: 1_200, currencyCode: "USD")]), "Sam reminded you: you owe $12.00 in Lisbon"),
        ]
        for (event, expected) in events {
            let contents = ChangeMessages.contents(for: [activity(event)], names: names, now: now)
            #expect(contents.first?.body == expected)
        }
    }

    private func payment(_ payer: PersonID, _ receiver: PersonID) -> PaymentReference {
        PaymentReference(id: PaymentID(), payer: payer, receiver: receiver, amount: Money(minorUnits: 2_000, currencyCode: "USD"))
    }

    @Test func nobodyIsToldThatAPhoneRecordedItsJoin() {
        #expect(ChangeMessages.contents(for: [activity(.memberJoined)], names: names, now: now).isEmpty)
    }

    @Test func aMessageSaysWhatActivitySays() {
        var names = names
        // a friend's direct group is never named, so the whole line is Activity's
        names.group = { _ in nil }
        let feed = GroupActivityText(currentPerson: me, names: [sam: "Sam", me: "Me"], locale: Locale(identifier: "en_US"))
        let events: [ActivityEvent] = [
            .expenseAdded(reference("Taxi")), .expenseRestored(reference("Taxi")), .paymentRecorded(payment(sam, me)),
            .paymentUndone(payment(sam, me)), .commentAdded(expense: reference("Taxi"), text: "ha"), .memberAdded(me),
            .memberRemoved(sam), .groupRenamed(from: "A", to: "B"), .groupArchived,
            .reminderSent(to: me, amounts: [Money(minorUnits: 1_200, currencyCode: "USD")]),
        ]
        for event in events {
            let told = ChangeMessages.contents(for: [activity(event)], names: names, now: now).first?.body
            #expect(told == feed.sentence(for: ActivityEntry(groupID: group, actorID: sam, event: event)))
        }
    }

    /// Tapping a message leads where tapping its row in Activity does.
    @Test func aMessageOpensWhatItsRowInActivityOpens() {
        let dinner = reference("Dinner")
        func link(_ event: ActivityEvent, in kind: GroupKind = .trip) -> URL? {
            var names = names
            names.details = { [me, sam] in SplitGroup(id: $0, name: "Lisbon", currencyCode: "USD", kind: kind, memberIDs: [me, sam]) }
            return ChangeMessages.contents(for: [activity(event)], names: names, now: now).first?.link
        }
        #expect(link(.expenseAdded(dinner)) == DeepLink.expense(dinner.id.rawValue).url)
        #expect(link(.commentAdded(expense: dinner, text: "ha")) == DeepLink.expense(dinner.id.rawValue).url)
        #expect(link(.paymentRecorded(payment(sam, me))) == DeepLink.friend(sam.rawValue).url)
        #expect(link(.reminderSent(to: me, amounts: [])) == DeepLink.friend(sam.rawValue).url)
        #expect(link(.groupArchived) == DeepLink.group(group.rawValue).url)
        // the hidden group behind a friend opens the friend
        #expect(link(.commentAdded(expense: nil, text: "hi"), in: .friend) == DeepLink.friend(sam.rawValue).url)
    }

    @Test func joiningAndLeavingReadWellWithoutAGroupName() {
        var names = names
        names.group = { _ in nil }
        let joined = ChangeMessages.contents(for: [activity(.memberAdded(sam))], names: names, now: now)
        #expect(joined.first?.body == "Sam joined the group")
        let left = ChangeMessages.contents(for: [activity(.memberRemoved(sam))], names: names, now: now)
        #expect(left.first?.body == "Sam left the group")
    }

    @Test func yourOwnChangesOldChangesAndStrangersAreSkipped() {
        let own = activity(.expenseAdded(reference("Mine")), actor: me)
        let old = activity(.expenseAdded(reference("Old")), age: 2 * 3600)
        let stranger = activity(.expenseAdded(reference("Who")), actor: PersonID())
        let created = activity(.groupCreated(name: "New"))
        #expect(ChangeMessages.contents(for: [own, old, stranger, created], names: names, now: now).isEmpty)
    }

    @Test func manyChangesCollapseIntoOneSummary() {
        let batch = (0..<5).map { activity(.expenseAdded(reference("Item \($0)")), age: Double(100 - $0)) }
        let contents = ChangeMessages.contents(for: batch, names: names, now: now)
        #expect(contents.count == 1)
        #expect(contents[0].body == "5 new updates in your groups.")
        // about no one thing, so it opens the list
        #expect(contents[0].link == nil)
    }

    // MARK: An expense added and deleted again before this phone had it

    /// What undoing "Split with Lisbon" sends: the expense it made, then its delete.
    @Test func anExpenseAddedAndDeletedInOneBatchIsNotMentioned() {
        let dinner = reference("Dinner")
        let added = activity(.expenseAdded(dinner), age: 30)
        let deleted = activity(.expenseDeleted(dinner), age: 20)
        #expect(ChangeMessages.contents(for: [added, deleted], names: names, now: now).isEmpty)
        // whichever way the batch lists them, and whatever two phones' clocks say
        #expect(ChangeMessages.contents(for: [deleted, added], names: names, now: now).isEmpty)
        let early = activity(.expenseDeleted(dinner), age: 40)
        #expect(ChangeMessages.contents(for: [added, early], names: names, now: now).isEmpty)
        // even when the add is too old to be told by itself: this phone never had the expense
        let old = activity(.expenseAdded(dinner), age: 2 * 3600)
        #expect(ChangeMessages.contents(for: [old, deleted], names: names, now: now).isEmpty)
    }

    /// You added it on your iPad and Sam deleted it before this phone fetched. It was your expense, on
    /// your own devices, so its delete is news here, though this phone never showed it.
    @Test func aDeleteOfAnExpenseYouAddedOnAnotherDeviceIsStillTold() {
        let dinner = reference("Dinner")
        let mine = activity(.expenseAdded(dinner), actor: me, age: 30)
        let deleted = activity(.expenseDeleted(dinner), age: 20, name: "D1")
        for batch in [[mine, deleted], [deleted, mine]] {
            let contents = ChangeMessages.contents(for: batch, names: names, now: now)
            #expect(contents.map(\.identifier) == ["splt.activity.D1"])
            #expect(contents.first?.body.contains("Dinner") == true)
        }
        #expect(ChangeMessages.expensesThatCameAndWent(in: [mine, deleted], me: me).isEmpty)
        // someone else's add and delete in the same batch are still dropped
        let lunch = reference("Lunch")
        let batch = [mine, deleted, activity(.expenseAdded(lunch), age: 15), activity(.expenseDeleted(lunch), age: 10)]
        #expect(ChangeMessages.expensesThatCameAndWent(in: batch, me: me) == [lunch.id])
        #expect(ChangeMessages.contents(for: batch, names: names, now: now).map(\.identifier) == ["splt.activity.D1"])
    }

    @Test func theRestOfTheBatchIsStillTold() {
        let dinner = reference("Dinner")
        let batch = [
            activity(.expenseAdded(dinner), age: 50),
            activity(.expenseAdded(reference("Taxi")), age: 40, name: "T1"),
            activity(.expenseDeleted(dinner), age: 30),
            activity(.commentAdded(expense: nil, text: "hi"), age: 20, name: "C1"),
        ]
        let contents = ChangeMessages.contents(for: batch, names: names, now: now)
        #expect(contents.map(\.identifier) == ["splt.activity.T1", "splt.activity.C1"])
        #expect(contents.map(\.body) == ["Sam added Taxi in Lisbon", "Sam commented: hi"])
    }

    @Test func aSummaryDoesNotCountWhatCameAndWent() {
        let dinner = reference("Dinner")
        let kept = (0..<4).map { activity(.expenseAdded(reference("Item \($0)")), age: Double(100 - $0)) }
        let batch = kept + [activity(.expenseAdded(dinner), age: 30), activity(.expenseDeleted(dinner), age: 20)]
        #expect(ChangeMessages.contents(for: batch, names: names, now: now).map(\.body) == ["4 new updates in your groups."])
        // and three real changes are still told one by one
        let three = Array(kept.prefix(3)) + [activity(.expenseAdded(dinner), age: 30), activity(.expenseDeleted(dinner), age: 20)]
        #expect(ChangeMessages.contents(for: three, names: names, now: now).count == 3)
    }

    @Test func aDeleteInALaterBatchIsStillTold() {
        let dinner = reference("Dinner")
        let first = ChangeMessages.contents(for: [activity(.expenseAdded(dinner), age: 30, name: "A1")], names: names, now: now)
        #expect(first.map(\.body) == ["Sam added Dinner in Lisbon"])
        // this phone showed the expense, so its going is news
        let later = ChangeMessages.contents(for: [activity(.expenseDeleted(dinner), age: 10, name: "D1")], names: names, now: now)
        #expect(later.map(\.identifier) == ["splt.activity.D1"])
        #expect(later.map(\.body) == ["Sam deleted Dinner in Lisbon"])
    }

    @Test func anExpenseEditedThenDeletedInOneBatchIsToldInOrder() {
        // added in an earlier batch, so both things happened to an expense this phone had
        let taxi = reference("Taxi")
        let batch = [activity(.expenseDeleted(taxi), age: 10), activity(.expenseEdited(taxi), age: 20)]
        let contents = ChangeMessages.contents(for: batch, names: names, now: now)
        #expect(contents.map(\.body) == ["Sam edited Taxi in Lisbon", "Sam deleted Taxi in Lisbon"])
    }

    @Test func nothingAboutAnExpenseThatCameAndWentIsTold() {
        let dinner = reference("Dinner")
        let batch = [
            activity(.expenseAdded(dinner), age: 50),
            activity(.expenseEdited(dinner), age: 40),
            activity(.commentAdded(expense: dinner, text: "Wrong one"), actor: me, age: 35),
            activity(.commentAdded(expense: dinner, text: "Oops"), age: 30),
            activity(.expenseDeleted(dinner), age: 20),
        ]
        #expect(ChangeMessages.contents(for: batch, names: names, now: now).isEmpty)
        #expect(ChangeMessages.expensesThatCameAndWent(in: batch) == [dinner.id])
    }

    @Test func anExpenseThatWasBroughtBackIsToldAsBefore() {
        let dinner = reference("Dinner")
        let batch = [
            activity(.expenseAdded(dinner), age: 50),
            activity(.expenseDeleted(dinner), age: 40),
            activity(.expenseRestored(dinner), age: 30),
        ]
        let contents = ChangeMessages.contents(for: batch, names: names, now: now)
        #expect(contents.map(\.body) == ["Sam added Dinner in Lisbon", "Sam deleted Dinner in Lisbon", "Sam restored Dinner in Lisbon"])
        // deleted once more after that, it is gone again
        let gone = batch + [activity(.expenseDeleted(dinner), age: 20)]
        #expect(ChangeMessages.contents(for: gone, names: names, now: now).isEmpty)
    }

    @Test func twoExpensesWithTheSameTitleAreNotConfused() {
        let kept = reference("Dinner"), undone = reference("Dinner")
        let batch = [
            activity(.expenseAdded(kept), age: 50, name: "K1"),
            activity(.expenseAdded(undone), age: 40),
            activity(.expenseDeleted(undone), age: 30),
        ]
        #expect(ChangeMessages.contents(for: batch, names: names, now: now).map(\.identifier) == ["splt.activity.K1"])
    }

    @Test func messagesAreInOrderAndNeverUseDashes() {
        let first = activity(.expenseAdded(reference("First")), age: 300, name: "X1")
        let second = activity(.expenseAdded(reference("Second")), age: 100, name: "X2")
        let contents = ChangeMessages.contents(for: [second, first], names: names, now: now)
        #expect(contents.map(\.identifier) == ["splt.activity.X1", "splt.activity.X2"])
        #expect(contents.allSatisfy { !$0.body.contains("\u{2014}") && !$0.body.contains("\u{2013}") })
    }
}

@MainActor
@Suite("Remote change notifier")
struct RemoteChangeNotifierTests {
    private func report(for populated: PopulatedDevice, actor: Person, in group: GroupID? = nil) throws -> ApplyReport {
        let event = ActivityEvent.expenseAdded(ExpenseReference(
            id: ExpenseID(), title: "Dinner", amount: Money(minorUnits: 4200, currencyCode: "USD")
        ))
        var fields = SyncFields()
        fields.set("groupID", (group ?? populated.group.id).rawValue)
        fields.set("actorID", actor.id.rawValue)
        fields.set("kind", event.kind.rawValue)
        fields.set("event", RecordCoding.encode(event))
        fields.set("createdAt", Date())
        return ApplyReport(inserted: [SyncPayload(
            recordType: .activity, recordName: UUID().uuidString, modifiedAt: Date(), fields: fields
        )])
    }

    private func notifier(
        _ poster: FakePoster, enabled: Bool = true, background: Bool = true,
        leftGroups: LeftGroupsStore = LeftGroupsStore(defaults: isolatedDefaults()),
        badges: BadgeRecorder = BadgeRecorder()
    ) -> RemoteChangeNotifier {
        RemoteChangeNotifier(
            poster: poster, isEnabled: { enabled }, isInBackground: { background }, leftGroups: leftGroups,
            iconBadge: badges.badge(enabled: enabled)
        )
    }

    @Test func postsAFriendlyNotificationInTheBackground() async throws {
        let populated = try PopulatedDevice()
        let poster = FakePoster()
        notifier(poster).notify(for: try report(for: populated, actor: populated.sam), services: populated.device.services)
        #expect(await eventually { poster.posted.count == 1 })
        #expect(poster.posted[0].body == "Sam added Dinner in Flat")
    }

    /// The two activity entries a member's phone receives when someone adds an expense and deletes it again
    /// before this phone has fetched either.
    @Test func staysQuietAboutAnExpenseThatWasUndone() async throws {
        let populated = try PopulatedDevice()
        let services = populated.device.services
        let dinner = ExpenseReference(id: ExpenseID(), title: "Dinner", amount: Money(minorUnits: 4200, currencyCode: "USD"))
        func entry(_ event: ActivityEvent, at date: Date) -> SyncPayload {
            var fields = SyncFields()
            fields.set("groupID", populated.group.id.rawValue)
            fields.set("actorID", populated.sam.id.rawValue)
            fields.set("kind", event.kind.rawValue)
            fields.set("event", RecordCoding.encode(event))
            fields.set("createdAt", date)
            return SyncPayload(recordType: .activity, recordName: UUID().uuidString, modifiedAt: date, fields: fields)
        }
        let added = entry(.expenseAdded(dinner), at: Date().addingTimeInterval(-5))
        let deleted = entry(.expenseDeleted(dinner), at: Date())
        let poster = FakePoster()
        notifier(poster).notify(for: ApplyReport(inserted: [added, deleted]), services: services)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(poster.posted.isEmpty)

        // the same delete arriving after the add was shown is still told
        let later = FakePoster()
        notifier(later).notify(for: ApplyReport(inserted: [added]), services: services)
        #expect(await eventually { later.posted.count == 1 })
        notifier(later).notify(for: ApplyReport(inserted: [deleted]), services: services)
        #expect(await eventually { later.posted.count == 2 })
        #expect(later.posted.map(\.body) == ["Sam added Dinner in Flat", "Sam deleted Dinner in Flat"])
    }

    @Test func aFriendsDirectGroupIsNotNamed() async throws {
        let populated = try PopulatedDevice()
        let services = populated.device.services
        // the direct group is named after Sam, so "in Sam" would be wrong on Sam's own phone
        let direct = try DirectGroupResolver.group(with: populated.sam.id, services: services)
        let poster = FakePoster()
        notifier(poster).notify(for: try report(for: populated, actor: populated.sam, in: direct), services: services)
        #expect(await eventually { poster.posted.count == 1 })
        #expect(poster.posted[0].body == "Sam added Dinner")
        #expect(poster.posted[0].link.flatMap(DeepLink.init(url:)) != nil)
        #expect(!poster.posted[0].body.contains(" in "))
    }

    @Test func putsTheUnreadCountOnTheIconInTheBackground() async throws {
        let populated = try PopulatedDevice()
        let services = populated.device.services
        let badges = BadgeRecorder()
        // sync stores what arrived before it reports it
        let change = try report(for: populated, actor: populated.sam)
        for payload in change.inserted { try services.makeChangeTracker().applyRemote(payload) }
        let unread = try services.activity.unreadCount()
        #expect(unread > 0)
        notifier(FakePoster(), badges: badges).notify(for: change, services: services)
        #expect(await eventually { badges.shown == [unread] })
    }

    /// What a member's phone is told when someone undoes a To Split swipe after its "added" row was shown.
    @Test func anExpenseTakenBackTakesItsMessageAndItsUnreadCountWithIt() async throws {
        let populated = try PopulatedDevice()
        let services = populated.device.services
        let change = try report(for: populated, actor: populated.sam)
        let added = try #require(change.inserted.first)
        for payload in change.inserted { try services.makeChangeTracker().applyRemote(payload) }
        let before = try services.activity.unreadCount()
        let poster = FakePoster()
        let badges = BadgeRecorder()
        notifier(poster, badges: badges).notify(for: change, services: services)
        #expect(await eventually { poster.posted.count == 1 && badges.shown == [before] })

        // the row is deleted for everyone, and no "deleted" row follows
        try services.makeChangeTracker().applyRemoteDeletion(
            recordType: .activity, recordName: added.recordName, at: added.modifiedAt.addingTimeInterval(1)
        )
        #expect(try services.activity.unreadCount() == before - 1)
        let gone = ApplyReport(removedActivity: [RemovedActivity(recordName: added.recordName, kind: .expenseAdded)])
        notifier(poster, badges: badges).notify(for: gone, services: services)
        #expect(poster.withdrawn == [poster.posted[0].identifier])
        #expect(await eventually { badges.shown == [before, before - 1] })
        #expect(poster.posted.count == 1)
    }

    @Test func aMessageIsTakenBackEvenWhileSpltIsOpen() async throws {
        let populated = try PopulatedDevice()
        let poster = FakePoster()
        let badges = BadgeRecorder()
        let name = UUID().uuidString
        let gone = ApplyReport(removedActivity: [RemovedActivity(recordName: name, kind: .expenseAdded)])
        notifier(poster, background: false, badges: badges).notify(for: gone, services: populated.device.services)
        #expect(poster.withdrawn == ["splt.activity.\(name)"])
        // the Activity tab is on screen to count for the icon
        try? await Task.sleep(for: .milliseconds(100))
        #expect(badges.shown.isEmpty)
    }

    @Test func aReminderThatRanOutKeepsItsMessageAndCorrectsTheIcon() async throws {
        let populated = try PopulatedDevice()
        let services = populated.device.services
        let poster = FakePoster()
        let badges = BadgeRecorder()
        let gone = ApplyReport(removedActivity: [RemovedActivity(recordName: UUID().uuidString, kind: .reminderSent)])
        let unread = try services.activity.unreadCount()
        notifier(poster, badges: badges).notify(for: gone, services: services)
        #expect(await eventually { badges.shown == [unread] })
        #expect(poster.withdrawn.isEmpty)
        #expect(poster.posted.isEmpty)
    }

    @Test func leavesTheIconAloneWhenDisabledOrInTheForeground() async throws {
        let populated = try PopulatedDevice()
        let services = populated.device.services
        let change = try report(for: populated, actor: populated.sam)
        let badges = BadgeRecorder()
        notifier(FakePoster(), enabled: false, badges: badges).notify(for: change, services: services)
        notifier(FakePoster(), background: false, badges: badges).notify(for: change, services: services)
        notifier(FakePoster(), badges: badges).notify(for: ApplyReport(), services: services)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(badges.shown.isEmpty)
    }

    @Test func staysQuietWhenDisabledOrInTheForegroundOrNotAllowed() async throws {
        let populated = try PopulatedDevice()
        let services = populated.device.services
        let change = try report(for: populated, actor: populated.sam)
        let poster = FakePoster()
        notifier(poster, enabled: false).notify(for: change, services: services)
        notifier(poster, background: false).notify(for: change, services: services)
        poster.authorized = false
        notifier(poster).notify(for: change, services: services)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(poster.posted.isEmpty)
    }

    @Test func staysQuietAboutAGroupYouLeft() async throws {
        let populated = try PopulatedDevice()
        let left = LeftGroupsStore(defaults: isolatedDefaults())
        left.insert(populated.group.id)
        let poster = FakePoster()
        notifier(poster, leftGroups: left).notify(for: try report(for: populated, actor: populated.sam), services: populated.device.services)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(poster.posted.isEmpty)
    }

    @Test func ignoresBatchesWithoutActivity() async throws {
        let populated = try PopulatedDevice()
        let poster = FakePoster()
        notifier(poster).notify(for: ApplyReport(), services: populated.device.services)
        notifier(poster).notify(for: ApplyReport(), services: nil)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(poster.posted.isEmpty)
    }

    @Test func requestingAuthorizationGoesToThePoster() async {
        let poster = FakePoster()
        #expect(await notifier(poster).requestAuthorization())
        #expect(poster.requested == 1)
    }
}
