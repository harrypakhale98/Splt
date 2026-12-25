import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Activity model")
struct ActivityModelTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Dinner added, then a payment from Sam, in one group.
    private func scene() throws -> (fixture: Fixture, model: ActivityModel, payment: Payment) {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        let payment = Payment(groupID: fixture.group.id, payer: fixture.sam.id, receiver: fixture.me.id, amount: usdAmount(1000), date: fixture.clock.start)
        try fixture.services.payments.record(payment)
        return (fixture, ActivityModel(services: fixture.services, calendar: calendar), payment)
    }

    @Test func listsNewestFirstWithText() throws {
        let (_, model, _) = try scene()
        let kinds = model.visibleEntries.map(\.event.kind)
        #expect(kinds.first == .paymentRecorded)
        #expect(kinds.contains(.expenseAdded))
        let payment = try #require(model.visibleEntries.first)
        #expect(model.text(for: payment, locale: Locale(identifier: "en_US")) == "Sam paid you $10.00")
    }

    /// A friend's one-to-one group is stored under the friend's name, so "You created Sam" read as if you made them.
    @Test func splittingWithAFriendIsNotSaidAsCreatingThem() throws {
        let fixture = try Fixture()
        let direct = SplitGroup(name: "Sam", currencyCode: "USD", kind: .friend, memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(direct)
        let model = ActivityModel(services: fixture.services, calendar: calendar)
        let english = Locale(identifier: "en_US")
        let created = try #require(model.entries.first { $0.groupID == direct.id && $0.event.kind == .groupCreated })
        #expect(model.text(for: created, locale: english) == "You started splitting with Sam")

        // the friend's side of it, and an ordinary group
        let text = GroupActivityText(
            currentPerson: fixture.me.id, names: [fixture.sam.id: "Sam"], pairs: [direct.id: direct.memberIDs], locale: english
        )
        let theirs = ActivityEntry(groupID: direct.id, actorID: fixture.sam.id, event: .groupCreated(name: "Me"))
        #expect(text.sentence(for: theirs) == "Sam started splitting with you")
        let group = ActivityEntry(groupID: fixture.group.id, actorID: fixture.me.id, event: .groupCreated(name: "Flat"))
        #expect(text.sentence(for: group) == "You created Flat")
    }

    @Test func aGroupYouLeftIsNotOfferedAsAFilter() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        let leftGroups = isolatedLeftGroups()
        let model = ActivityModel(services: fixture.services, calendar: calendar, leftGroups: leftGroups)
        #expect(model.filterGroups.map(\.id) == [fixture.group.id])
        leftGroups.insert(fixture.group.id)
        model.refresh()
        #expect(model.filterGroups.isEmpty)
    }

    @Test func addExpenseIsOfferedOnlyWithAGroupToAddTo() throws {
        let fixture = try Fixture()
        let leftGroups = isolatedLeftGroups()
        let model = ActivityModel(services: fixture.services, calendar: calendar, leftGroups: leftGroups)
        #expect(model.hasGroupToAddTo)

        // with no group left, Add Expense could only ask for one, so the empty state offers Create Group
        leftGroups.insert(fixture.group.id)
        model.refresh()
        #expect(!model.hasGroupToAddTo)
    }

    @Test func aFilterOnAGroupThatDropsOutOfTheMenuIsCleared() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        let leftGroups = isolatedLeftGroups()
        let model = ActivityModel(services: fixture.services, calendar: calendar, leftGroups: leftGroups)
        model.groupFilter = fixture.group.id
        model.refresh()
        #expect(model.groupFilter == fixture.group.id)
        #expect(!model.visibleEntries.isEmpty)

        leftGroups.insert(fixture.group.id)
        model.refresh()
        #expect(model.groupFilter == nil)
        #expect(!model.visibleEntries.isEmpty)
    }

    @Test func clearingFiltersShowsEverythingAgain() throws {
        let (_, model, _) = try scene()
        model.typeFilter = .payments
        model.groupFilter = GroupID()
        #expect(model.sections.isEmpty)
        model.clearFilters()
        #expect(model.typeFilter == .all)
        #expect(model.groupFilter == nil)
        #expect(model.visibleEntries.count == model.entries.count)
    }

    /// The screen tells "nothing matches" from "no activity yet" by the filter, since a quiet group has no entries.
    @Test func aFilterOnAQuietGroupIsStillAFilter() throws {
        let (_, model, _) = try scene()
        #expect(!model.isFiltering)
        model.groupFilter = GroupID()
        #expect(model.entries.isEmpty)
        #expect(model.isFiltering)
        model.clearFilters()
        #expect(!model.isFiltering)
        #expect(!model.entries.isEmpty)
    }

    @Test func aGroupYouLeftOffersNoPaymentAction() throws {
        let (fixture, _, payment) = try scene()
        let leftGroups = isolatedLeftGroups()
        leftGroups.insert(fixture.group.id)
        let model = ActivityModel(services: fixture.services, calendar: calendar, leftGroups: leftGroups)
        let recorded = try #require(model.visibleEntries.first { $0.event.kind == .paymentRecorded })
        #expect(model.paymentActions.isEmpty)
        model.perform(.undo, on: recorded)
        #expect(try fixture.services.payments.payment(id: payment.id)?.isDeleted == false)
    }

    @Test func reachingTheEndLoadsOlderEntries() throws {
        let fixture = try Fixture()
        for title in ["Dinner", "Taxi", "Snacks", "Coffee", "Lunch"] {
            fixture.clock.advance(by: 60)
            try fixture.addExpense(title, cents: 900)
        }
        let total = try fixture.services.activity.entries(in: nil, limit: 100).count
        #expect(total >= 5)
        let model = ActivityModel(services: fixture.services, calendar: calendar, pageSize: 2)
        #expect(model.entries.count == 2)
        // a row that is not the last one loads nothing
        model.loadMore(after: try #require(model.entries.first))
        #expect(model.entries.count == 2)

        var loaded = 2
        while loaded < total {
            model.loadMore(after: try #require(model.entries.last))
            loaded = min(loaded + 2, total)
            #expect(model.entries.count == loaded)
        }
        model.loadMore(after: try #require(model.entries.last))
        #expect(model.entries.count == total)
    }

    @Test func aFilterLoadsOlderPagesUntilSomethingMatches() throws {
        let fixture = try Fixture()
        let payment = Payment(groupID: fixture.group.id, payer: fixture.sam.id, receiver: fixture.me.id, amount: usdAmount(1000), date: fixture.clock.start)
        try fixture.services.payments.record(payment)
        for title in ["Dinner", "Taxi", "Snacks"] {
            fixture.clock.advance(by: 60)
            try fixture.addExpense(title, cents: 900)
        }
        let model = ActivityModel(services: fixture.services, calendar: calendar, pageSize: 2)
        #expect(!model.entries.contains { $0.event.kind == .paymentRecorded })

        // the payment is older than the first page, and no row would show to ask for the next one
        model.typeFilter = .payments
        #expect(!model.sections.isEmpty)
        #expect(model.sections.flatMap(\.entries).contains { $0.event.kind == .paymentRecorded })
    }

    @Test func refreshingWithAFilterOnDoesntKeepLoadingOlderPages() throws {
        let fixture = try Fixture()
        let payment = Payment(groupID: fixture.group.id, payer: fixture.sam.id, receiver: fixture.me.id, amount: usdAmount(1000), date: fixture.clock.start)
        try fixture.services.payments.record(payment)
        for index in 0..<12 {
            fixture.clock.advance(by: 60)
            try fixture.addExpense("Lunch \(index)", cents: 900)
        }
        let model = ActivityModel(services: fixture.services, calendar: calendar, pageSize: 2)
        model.typeFilter = .payments
        let loaded = model.entries.count
        for _ in 0..<3 { model.refresh() }
        #expect(model.entries.count == loaded)
        // clearing the filter goes back to one page
        model.typeFilter = .all
        #expect(model.entries.count == 2)
    }

    @Test func aGroupWithOnlyOlderEventsIsStillOfferedAsAFilter() throws {
        let fixture = try Fixture()
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        _ = try fixture.add("Hotel", cents: 12_000, on: fixture.clock.start, in: trip)
        for title in ["Dinner", "Taxi", "Snacks"] {
            fixture.clock.advance(by: 60)
            try fixture.addExpense(title, cents: 900)
        }
        let model = ActivityModel(services: fixture.services, calendar: calendar, leftGroups: isolatedLeftGroups(), pageSize: 2)
        #expect(!model.entries.contains { $0.groupID == trip.id })
        #expect(model.filterGroups.contains { $0.id == trip.id })

        model.groupFilter = trip.id
        #expect(!model.visibleEntries.isEmpty)
        #expect(model.visibleEntries.allSatisfy { $0.groupID == trip.id })
    }

    // MARK: Inside a group

    @Test func aGroupsOwnFeedHoldsOnlyThatGroupAndLoadsMore() throws {
        let fixture = try Fixture()
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        for index in 0..<4 {
            fixture.clock.advance(by: 60)
            _ = try fixture.add("Hotel \(index)", cents: 900, on: fixture.clock.start, in: trip)
            try fixture.addExpense("Lunch \(index)", cents: 900)
        }
        let total = try fixture.services.activity.entries(in: trip.id, limit: 100).count
        let model = ActivityModel(services: fixture.services, onlyGroup: trip.id, calendar: calendar, pageSize: 2)
        #expect(model.entries.count == 2)
        for _ in 0..<total { model.loadMore(after: try #require(model.visibleEntries.last)) }
        #expect(model.visibleEntries.count == total)
        #expect(model.visibleEntries.allSatisfy { $0.groupID == trip.id })
    }

    /// The filter menu leaves out the group behind a friend and a group you left. Their own Activity
    /// screens must still show that group and not everything.
    @Test func aFriendsGroupKeepsItsOwnFeed() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        let direct = SplitGroup(name: "Sam", currencyCode: "USD", kind: .friend, memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(direct)
        _ = try fixture.add("Coffee", cents: 400, on: fixture.clock.start, in: direct)
        let model = ActivityModel(
            services: fixture.services, onlyGroup: direct.id, calendar: calendar, leftGroups: isolatedLeftGroups()
        )
        model.refresh()
        #expect(!model.visibleEntries.isEmpty)
        #expect(model.visibleEntries.allSatisfy { $0.groupID == direct.id })
        #expect(model.groupFilter == nil)
    }

    @Test func aGroupsOwnFeedUndoesRestoresAndMarksReadAsTheTabDoes() throws {
        let (fixture, _, payment) = try scene()
        let expense = try fixture.addExpense("Taxi", cents: 900)
        try fixture.services.expenses.delete(id: expense.id)
        let note = ActivityRecord(ActivityEntry(
            groupID: fixture.group.id, actorID: fixture.sam.id, event: .groupRenamed(from: "Old", to: "Flat"),
            createdAt: fixture.clock.now()
        ))
        try fixture.services.makeChangeTracker().applyRemote(note.syncPayload)
        let model = ActivityModel(
            services: fixture.services, onlyGroup: fixture.group.id, calendar: calendar, leftGroups: isolatedLeftGroups()
        )
        // opening the screen reads nothing
        #expect(model.unreadCount == 1)
        model.markRead(try #require(model.entries.first { !$0.isRead }))
        #expect(model.unreadCount == 0)

        let deleted = try #require(model.entries.first { $0.event.kind == .expenseDeleted })
        #expect(model.restorableExpenses == [deleted.id])
        model.restoreExpense(on: deleted)
        #expect(try fixture.services.expenses.expense(id: expense.id)?.isDeleted == false)

        let recorded = try #require(model.entries.first { $0.event.kind == .paymentRecorded })
        #expect(model.paymentActions[recorded.id] == .undo)
        model.perform(.undo, on: recorded)
        #expect(try fixture.services.payments.payment(id: payment.id)?.isDeleted == true)
    }

    @Test func unreadCountIncludesEventsPastTheLoadedPage() throws {
        let fixture = try Fixture()
        // these two came from Sam's device, so they start out unread
        for name in ["Home", "Flat"] {
            let record = ActivityRecord(ActivityEntry(
                groupID: fixture.group.id, actorID: fixture.sam.id, event: .groupRenamed(from: "Old", to: name),
                createdAt: fixture.clock.now()
            ))
            try fixture.services.makeChangeTracker().applyRemote(record.syncPayload)
        }
        let model = ActivityModel(services: fixture.services, calendar: calendar, pageSize: 1)
        let newest = try #require(model.entries.first)
        model.markRead(newest)
        model.refresh()
        #expect(model.entries.allSatisfy { $0.isRead })
        // the older event is still unread, as the tab badge says, so Mark All Read stays on
        #expect(model.unreadCount == 1)
    }

    @Test func groupsEntriesByDay() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        fixture.clock.advance(by: 2 * 86_400)
        try fixture.addExpense("Taxi", cents: 900)
        try fixture.addExpense("Snacks", cents: 300)
        let model = ActivityModel(services: fixture.services, calendar: calendar)
        let sections = model.sections
        #expect(sections.count == 2)
        #expect(sections[0].day > sections[1].day)
        #expect(sections[0].entries.count == 2)
        #expect(sections[1].entries.contains { $0.event.kind == .expenseAdded })
    }

    @Test func everyFilterHasAShortTitle() {
        for filter in ActivityTypeFilter.allCases {
            #expect(!filter.shortTitle.isEmpty)
            #expect(filter.shortTitle.count <= filter.title.count)
        }
    }

    @Test func titlesTodayAndYesterday() throws {
        let fixture = try Fixture()
        let model = ActivityModel(services: fixture.services, calendar: calendar)
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let today = ActivityModel.DaySection(day: calendar.startOfDay(for: now), entries: [])
        let yesterday = ActivityModel.DaySection(day: calendar.startOfDay(for: now.addingTimeInterval(-86_400)), entries: [])
        let older = ActivityModel.DaySection(day: calendar.startOfDay(for: now.addingTimeInterval(-5 * 86_400)), entries: [])
        let english = Locale(identifier: "en_US")
        #expect(model.title(for: today, now: now, locale: english) == "Today")
        #expect(model.title(for: yesterday, now: now, locale: english) == "Yesterday")
        // the same day headings as an expense list: no year this year, the year before then
        #expect(model.title(for: older, now: now, locale: english) == "Tue, Jun 10")
        let lastYear = ActivityModel.DaySection(day: calendar.startOfDay(for: now.addingTimeInterval(-370 * 86_400)), entries: [])
        #expect(model.title(for: lastYear, now: now, locale: english).contains("2024"))
    }

    @Test func filtersByTypeAndGroup() throws {
        let (fixture, model, _) = try scene()
        model.typeFilter = .payments
        #expect(model.visibleEntries.allSatisfy { $0.event.kind == .paymentRecorded })
        #expect(!model.visibleEntries.isEmpty)
        model.typeFilter = .comments
        #expect(model.visibleEntries.isEmpty)
        model.clearFilters()
        model.groupFilter = GroupID()
        #expect(model.visibleEntries.isEmpty)
        model.groupFilter = fixture.group.id
        #expect(!model.visibleEntries.isEmpty)
        #expect(model.filterGroups.map(\.id) == [fixture.group.id])
    }

    @Test func everyKindBelongsToATypeFilter() {
        for kind in ActivityKind.allCases {
            let owners = ActivityTypeFilter.allCases.filter { $0 != .all && $0.includes(kind) }
            #expect(owners.count == 1, "\(kind) should be in exactly one filter")
            #expect(ActivityTypeFilter.all.includes(kind))
        }
    }

    @Test func tracksAndClearsUnreadEntries() async throws {
        let (fixture, model, _) = try scene()
        #expect(model.unreadCount == 0)
        // what you did yourself starts out read; these two came from Sam's device
        for name in ["Home", "Flat"] {
            let record = ActivityRecord(ActivityEntry(
                groupID: fixture.group.id, actorID: fixture.sam.id, event: .groupRenamed(from: "Old", to: name),
                createdAt: fixture.clock.now()
            ))
            try fixture.services.makeChangeTracker().applyRemote(record.syncPayload)
        }
        model.refresh()
        let unread = model.unreadCount
        #expect(unread == 2)
        let badges = BadgeRecorder()
        let store = UnreadActivityStore(services: fixture.services, iconBadge: badges.badge())
        #expect(store.count == unread)

        let first = try #require(model.visibleEntries.first)
        model.markRead(first)
        #expect(model.unreadCount == unread - 1)
        model.markAllRead()
        #expect(model.unreadCount == 0)
        store.refresh()
        #expect(store.count == 0)
        // the icon follows the tab, and an unchanged count is not sent again
        store.refresh()
        #expect(await eventually { badges.shown == [unread, 0] })
    }

    @Test func onlyTheNewestEventAboutAPaymentOffersAnAction() throws {
        let (fixture, model, payment) = try scene()
        let recorded = try #require(model.visibleEntries.first { $0.event.kind == .paymentRecorded })
        #expect(model.paymentActions[recorded.id] == .undo)

        model.perform(.undo, on: recorded)
        #expect(try fixture.services.payments.payment(id: payment.id)?.isDeleted == true)
        let undone = try #require(model.visibleEntries.first { $0.event.kind == .paymentUndone })
        #expect(model.paymentActions[undone.id] == .restore)
        #expect(model.paymentActions[recorded.id] == nil)

        model.perform(.restore, on: undone)
        #expect(try fixture.services.payments.payment(id: payment.id)?.isDeleted == false)
        let newest = try #require(model.visibleEntries.first)
        #expect(model.paymentActions[newest.id] == .undo)
    }

    @Test func undoingBringsTheDebtBack() throws {
        let (fixture, model, _) = try scene()
        #expect(try fixture.services.people.friendBalance(with: fixture.sam.id).isSettled)
        let recorded = try #require(model.visibleEntries.first { $0.event.kind == .paymentRecorded })
        model.perform(.undo, on: recorded)
        #expect(try fixture.services.people.friendBalance(with: fixture.sam.id).total == [usdAmount(1000)])
    }
}

@Suite("Activity destinations")
struct ActivityDestinationTests {
    private let me = PersonID()
    private let sam = PersonID()
    private let group = SplitGroup(name: "Flat", currencyCode: "USD")

    private func entry(_ event: ActivityEvent, in group: SplitGroup? = nil) -> ActivityEntry {
        ActivityEntry(groupID: (group ?? self.group).id, event: event)
    }

    private func route(_ entry: ActivityEntry, groups: [SplitGroup]? = nil) -> Route? {
        ActivityDestination.route(for: entry, me: me, groups: Dictionary(uniqueKeysWithValues: (groups ?? [group]).map { ($0.id, $0) }))
    }

    @Test func expenseEventsOpenTheExpense() {
        let reference = ExpenseReference(id: ExpenseID(), title: "Dinner", amount: usdAmount(100))
        #expect(route(entry(.expenseAdded(reference))) == .expense(reference.id.rawValue))
        #expect(route(entry(.expenseEdited(reference))) == .expense(reference.id.rawValue))
        #expect(route(entry(.commentAdded(expense: reference, text: "hi"))) == .expense(reference.id.rawValue))
    }

    @Test func deletedExpensesOpenTheExpense() {
        let reference = ExpenseReference(id: ExpenseID(), title: "Dinner", amount: usdAmount(100))
        #expect(route(entry(.expenseDeleted(reference))) == .expense(reference.id.rawValue))
    }

    @Test func paymentsOpenTheOtherPerson() {
        let toMe = PaymentReference(id: PaymentID(), payer: sam, receiver: me, amount: usdAmount(100))
        let fromMe = PaymentReference(id: PaymentID(), payer: me, receiver: sam, amount: usdAmount(100))
        #expect(route(entry(.paymentRecorded(toMe))) == .friend(sam.rawValue))
        #expect(route(entry(.paymentUndone(fromMe))) == .friend(sam.rawValue))
    }

    @Test func paymentsBetweenOthersOpenTheGroup() {
        let other = PaymentReference(id: PaymentID(), payer: sam, receiver: PersonID(), amount: usdAmount(100))
        #expect(route(entry(.paymentRecorded(other))) == .group(group.id.rawValue))
    }

    @Test func memberEventsOpenThatPerson() {
        #expect(route(entry(.memberAdded(sam))) == .friend(sam.rawValue))
        #expect(route(entry(.memberAdded(me))) == .group(group.id.rawValue))
    }

    @Test func groupEventsOpenTheGroup() {
        #expect(route(entry(.groupCreated(name: "Flat"))) == .group(group.id.rawValue))
        #expect(route(entry(.groupRenamed(from: "a", to: "b"))) == .group(group.id.rawValue))
        #expect(route(entry(.expensesImported(expenses: 1, payments: 0))) == .group(group.id.rawValue))
    }

    @Test func hiddenFriendGroupsOpenTheFriend() {
        let direct = SplitGroup(name: "Sam", currencyCode: "USD", kind: .friend, memberIDs: [me, sam])
        #expect(route(entry(.groupArchived, in: direct), groups: [direct]) == .friend(sam.rawValue))
    }

    @Test func entriesWithoutAGroupGoNowhere() {
        let loose = ActivityEntry(event: .groupArchived)
        #expect(ActivityDestination.route(for: loose, me: me, groups: [:]) == nil)
    }
}
