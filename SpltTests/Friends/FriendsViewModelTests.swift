import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Friends view model")
struct FriendsViewModelTests {
    private func model(_ fixture: Fixture) -> FriendsViewModel {
        FriendsViewModel(
            services: fixture.services, visibility: FriendVisibilityStore(defaults: isolatedDefaults()), reminders: idleReminders()
        )
    }

    @Test func sectionsFollowTheBalances() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        try fixture.addExpense("Taxi", cents: 1200, paidBy: fixture.sam, splitBetween: [fixture.sam.id, fixture.priya.id])
        fixture.services.friendsStore.refresh()
        let model = model(fixture)
        let sections = model.sections
        #expect(sections.owesYou.map(\.person.name) == ["Priya", "Sam"])
        #expect(sections.youOwe.isEmpty)
        #expect(model.totals.owedToYou == [usdAmount(2000)])
    }

    @Test func expensesFromANewerVersionAreCountedAcrossGroups() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        fixture.services.friendsStore.refresh()
        #expect(model(fixture).unreadableCount == 0)

        try addUnreadableExpense(in: fixture.group.id, fixture)
        try addUnreadableExpense(in: trip.id, fixture)
        fixture.services.friendsStore.refresh()
        #expect(model(fixture).unreadableCount == 2)
        // the expenses that can be read still count as before
        #expect(model(fixture).totals.owedToYou == [usdAmount(2000)])
    }

    @Test func aFriendWhoOwesYouAndIsOwedShowsBothWays() throws {
        let fixture = try Fixture()
        let other = SplitGroup(name: "Trip", currencyCode: "EUR", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(other)
        try fixture.addExpense("Dinner", cents: 3000)
        try fixture.services.expenses.add(Expense(
            groupID: other.id, title: "Hotel", total: Money(minorUnits: 4000, currencyCode: "EUR"), date: fixture.clock.start,
            paidBy: fixture.sam.id, split: .equal(participants: [fixture.me.id, fixture.sam.id])
        ))
        fixture.services.friendsStore.refresh()
        let sections = model(fixture).sections
        #expect(sections.mixed.map(\.person.name) == ["Sam"])
        #expect(sections.owesYou.map(\.person.name) == ["Priya"])
    }

    @Test func hidingAFriendRemovesThemFromTheSectionsUntilShown() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        fixture.services.friendsStore.refresh()
        let model = model(fixture)
        model.setState(.hidden, for: fixture.sam.id)
        #expect(model.sections.owesYou.map(\.person.name) == ["Priya"])
        #expect(model.hiddenSummaries.map(\.person.name) == ["Sam"])
        #expect(model.state(of: fixture.sam.id) == .hidden)
        model.setState(nil, for: fixture.sam.id)
        #expect(model.sections.owesYou.count == 2)
        #expect(model.hiddenSummaries.isEmpty)
    }

    @Test func searchNarrowsTheSections() throws {
        let fixture = try Fixture()
        fixture.services.friendsStore.refresh()
        let model = model(fixture)
        model.query = "sa"
        #expect(model.sections.allSettled.map(\.person.name) == ["Sam"])
        model.query = "nobody"
        #expect(model.sections.isEmpty)
        #expect(!model.hasNoFriends)
    }

    @Test func aFriendYouSettleWithStaysUpForAWeekFromTheLastPayment() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000, splitBetween: [fixture.me.id, fixture.sam.id])
        fixture.clock.advance(by: FriendSections.settledGrace * 3)
        let paidBack = fixture.clock.now()
        try fixture.services.payments.record(Payment(
            groupID: fixture.group.id, payer: fixture.sam.id, receiver: fixture.me.id, amount: usdAmount(1500), date: paidBack
        ))
        fixture.services.friendsStore.refresh()
        let model = model(fixture)
        #expect(model.summaries.first { $0.id == fixture.sam.id }?.lastSharedDate == paidBack)
        #expect(model.sections.justSettled.map(\.person.name).contains("Sam"))
        #expect(!model.sections.settled.map(\.person.name).contains("Sam"))

        fixture.clock.advance(by: FriendSections.settledGrace + 60)
        #expect(model.sections.settled.map(\.person.name).contains("Sam"))
        #expect(!model.sections.justSettled.map(\.person.name).contains("Sam"))
    }

    @Test func noFriendsMeansTheEmptyState() throws {
        let services = try DataServices.inMemory()
        let model = FriendsViewModel(
            services: services, visibility: FriendVisibilityStore(defaults: isolatedDefaults()), reminders: idleReminders()
        )
        #expect(model.hasNoFriends)
        #expect(model.sections.isEmpty)
    }

    @Test func settleRequestHasOneLegPerGroupAndCurrency() throws {
        let fixture = try Fixture()
        let trip = SplitGroup(name: "Trip", currencyCode: "EUR", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        try fixture.addExpense("Dinner", cents: 3000)
        try fixture.services.expenses.add(Expense(
            groupID: trip.id, title: "Hotel", total: Money(minorUnits: 4000, currencyCode: "EUR"), date: fixture.clock.start,
            paidBy: fixture.sam.id, split: .equal(participants: [fixture.me.id, fixture.sam.id])
        ))
        fixture.services.friendsStore.refresh()
        let model = model(fixture)
        let summary = try #require(model.summaries.first { $0.person.id == fixture.sam.id })
        let request = try #require(model.settleRequest(for: summary))
        #expect(request.legs.count == 2)
        let flat = try #require(request.legs.first { $0.groupID == fixture.group.id })
        #expect(flat.debt == Debt(debtor: fixture.sam.id, creditor: fixture.me.id, amount: usdAmount(1000)))
        #expect(!flat.youOwe)
        let hotel = try #require(request.legs.first { $0.groupID == trip.id })
        #expect(hotel.debt.debtor == fixture.me.id)
        #expect(hotel.youOwe)
        #expect(hotel.route.debts == [hotel.debt])
    }

    @Test func nothingToSettleGivesNoRequest() throws {
        let fixture = try Fixture()
        fixture.services.friendsStore.refresh()
        let model = model(fixture)
        let summary = try #require(model.summaries.first)
        #expect(model.settleRequest(for: summary) == nil)
    }

    @Test func expenseFriendsAreByNameAndLeaveOutHiddenAndBlocked() throws {
        let fixture = try Fixture()
        fixture.services.friendsStore.refresh()
        let model = model(fixture)
        #expect(model.expenseFriends.map(\.name) == ["Priya", "Sam"])
        model.setState(.hidden, for: fixture.sam.id)
        #expect(model.expenseFriends.map(\.name) == ["Priya"])
        model.setState(.blocked, for: fixture.priya.id)
        #expect(model.expenseFriends.isEmpty)
    }

    @Test func anExpenseWithAFriendGoesInTheirDirectGroup() throws {
        let fixture = try Fixture()
        fixture.services.friendsStore.refresh()
        let model = model(fixture)
        let id = try #require(model.expenseGroup(with: fixture.sam.id))
        let group = try #require(try fixture.services.groups.group(id: id))
        #expect(group.kind == .friend)
        #expect(Set(group.memberIDs) == [fixture.me.id, fixture.sam.id])
        // the same group the next time, not a second one
        #expect(model.expenseGroup(with: fixture.sam.id) == id)
        #expect(model.errorMessage == nil)
    }

    @Test func directGroupsAreLabelledAsDirectExpenses() {
        let direct = SplitGroup(name: "Sam", currencyCode: "USD", kind: .friend)
        let trip = SplitGroup(name: "Trip", currencyCode: "USD")
        #expect(SettleLeg.displayName(of: direct) == "Direct expenses")
        #expect(SettleLeg.displayName(of: trip) == "Trip")
    }

    /// With no header over the rows, color would be the only sign of who owes whom.
    @Test func aBalanceSaysItsDirectionUnlessAHeaderDoes() {
        let owed = BalanceLine.lines(for: [usdAmount(1_000)])
        let mixed = BalanceLine.lines(for: [usdAmount(1_000), Money(minorUnits: -500, currencyCode: "EUR")])
        #expect(FriendRow.saysDirection(owed, isUnderHeader: false))
        #expect(!FriendRow.saysDirection(owed, isUnderHeader: true))
        #expect(FriendRow.saysDirection(mixed, isUnderHeader: true))
    }

    @Test func anExpenseThatComesToNothingBetweenYouIsEven() {
        let english = Locale(identifier: "en_US")
        let me = PersonID(), sam = PersonID(), priya = PersonID()
        let expense = Expense(
            title: "Taxi", total: usdAmount(3000), date: Date(timeIntervalSince1970: 0), paidBy: priya,
            split: .equal(participants: [me, sam, priya])
        )
        func row(_ withFriend: Money?) -> ExpenseRowSummary {
            ExpenseRowSummary(expense: expense, currentPerson: me, names: [priya: "Priya"], withFriend: withFriend)
        }
        #expect(row(usdAmount(0)).detail(locale: english) == "even")
        #expect(row(nil).detail(locale: english) == nil)
        // what is between the two of you, never your net in the whole expense
        #expect(row(usdAmount(500)).detail(locale: english) == "you lent $5.00")
    }
}
