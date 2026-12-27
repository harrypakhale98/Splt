import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Groups list")
struct GroupsListViewModelTests {
    @Test func showsYourBalanceInEachGroup() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000)
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())

        let summary = try #require(model.active.first)
        #expect(summary.group.id == fixture.group.id)
        #expect(summary.memberCount == 3)
        let lines = BalanceLine.lines(for: summary.myBalance)
        #expect(lines.map(\.money) == [usdAmount(2000)])
        #expect(lines.map(\.direction) == [.owed])
        #expect(model.totals.owedToYou == [usdAmount(2000)])
        #expect(model.totals.youOwe.isEmpty)
    }

    @Test func showsWhatYouOweAsNegative() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000, paidBy: fixture.sam)
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())

        let summary = try #require(model.active.first)
        #expect(BalanceLine.lines(for: summary.myBalance).map(\.direction) == [.owes])
        #expect(model.totals.youOwe == [usdAmount(1000)])
    }

    @Test func aSettledGroupHasNoBalanceLines() throws {
        let fixture = try Fixture()
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        let summary = try #require(model.active.first)
        #expect(BalanceLine.lines(for: summary.myBalance).isEmpty)
        #expect(model.totals.isSettled)
    }

    @Test func noGroupsMeansNoRows() throws {
        let services = try DataServices.inMemory()
        let model = GroupsListViewModel(services: services, leftGroups: isolatedLeftGroups())
        #expect(!model.hasGroups)
        #expect(model.active.isEmpty)
        #expect(model.archived.isEmpty)
    }

    @Test func hidesTheTwoPersonGroupsBehindFriends() throws {
        let fixture = try Fixture()
        let hidden = SplitGroup(
            name: "Sam", currencyCode: "USD", kind: .friend, memberIDs: [fixture.me.id, fixture.sam.id]
        )
        try fixture.services.groups.create(hidden)
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        #expect(model.active.map(\.group.id) == [fixture.group.id])
    }

    @Test func hidesGroupsYouLeftAndShowsThemAgainIfRestored() throws {
        let fixture = try Fixture()
        let left = isolatedLeftGroups()
        let model = GroupsListViewModel(services: fixture.services, leftGroups: left)
        #expect(model.active.count == 1)

        left.insert(fixture.group.id)
        #expect(model.active.isEmpty)
        #expect(!model.hasGroups)

        left.remove(fixture.group.id)
        #expect(model.active.count == 1)
    }

    @Test func searchFindsEveryWordInAnyOrderAsFriendsDoes() throws {
        let fixture = try Fixture()
        let trip = SplitGroup(name: "Lisbon Trip", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        for query in ["trip lisbon", "lis tri", "Lisbon  trip", "LÍSBON"] {
            model.query = query
            #expect(model.active.map(\.group.id) == [trip.id], "\(query)")
        }
        model.query = "lisbon flat"
        #expect(!model.hasResults)
    }

    @Test func searchMatchesNamesAndKeepsTotalsStable() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000)
        let trip = SplitGroup(name: "Lisbon Trip", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        #expect(model.active.count == 2)

        model.query = "lisb"
        #expect(model.isSearching)
        #expect(model.active.map(\.group.id) == [trip.id])
        #expect(model.totals.owedToYou == [usdAmount(2000)])

        model.query = "nothing like this"
        #expect(!model.hasResults)
    }

    @Test func archiveMovesAGroupToTheArchivedSectionAndRestoreBringsItBack() throws {
        let fixture = try Fixture()
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())

        model.archive(fixture.group.id)
        #expect(model.active.isEmpty)
        #expect(model.archived.map(\.group.id) == [fixture.group.id])

        model.restore(fixture.group.id)
        #expect(model.archived.isEmpty)
        #expect(model.active.map(\.group.id) == [fixture.group.id])
    }

    @Test func archivedGroupsStillCountInTheTotalsAsTheyDoForFriends() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000)
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        model.archive(fixture.group.id)
        #expect(model.archived.map(\.group.id) == [fixture.group.id])
        #expect(model.totals.owedToYou == [usdAmount(2000)])
        #expect(model.totals.youOwe.isEmpty)
        fixture.services.friendsStore.refresh()
        #expect(fixture.services.friendsStore.totals == model.totals)
    }

    @Test func aSettledGroupMovesDownOnceQuietForAWeek() throws {
        let fixture = try Fixture()
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        // just made, with nothing in it yet
        #expect(model.active.map(\.group.id) == [fixture.group.id])
        #expect(model.settled.isEmpty)

        fixture.clock.advance(by: GroupsListViewModel.settledGrace + 60)
        #expect(model.active.isEmpty)
        #expect(model.settled.map(\.group.id) == [fixture.group.id])
        // nothing else is open, so there is nothing to fold it under
        #expect(!model.foldsSettled)
    }

    @Test func anOldSettledTripAddedTodayCountsFromItsExpensesNotFromToday() throws {
        let fixture = try Fixture()
        fixture.clock.advance(by: GroupsListViewModel.settledGrace * 8)
        // like an import of a past trip: the rows are new, but the money moved weeks ago
        try fixture.addExpense(splitBetween: [fixture.me.id], date: fixture.clock.start)
        let trip = SplitGroup(name: "Lisbon", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())

        #expect(model.active.map(\.group.id) == [trip.id])
        #expect(model.settled.map(\.group.id) == [fixture.group.id])
        #expect(model.foldsSettled)
    }

    @Test func aSettledGroupWithARecentExpenseStaysUp() throws {
        let fixture = try Fixture()
        fixture.clock.advance(by: GroupsListViewModel.settledGrace * 8)
        try fixture.addExpense(splitBetween: [fixture.me.id], date: fixture.clock.now())
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        #expect(model.active.map(\.group.id) == [fixture.group.id])
        #expect(model.settled.isEmpty)
    }

    @Test func aGroupWithABalanceStaysUpHoweverQuiet() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000)
        fixture.clock.advance(by: GroupsListViewModel.settledGrace * 4)
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        #expect(model.active.map(\.group.id) == [fixture.group.id])
        #expect(model.settled.isEmpty)
    }

    @Test func settledGroupsFoldWhileOthersAreOpenButNotWhileSearching() throws {
        let fixture = try Fixture()
        fixture.clock.advance(by: GroupsListViewModel.settledGrace + 60)
        let trip = SplitGroup(name: "Lisbon", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())

        #expect(model.active.map(\.group.id) == [trip.id])
        #expect(model.settled.map(\.group.id) == [fixture.group.id])
        #expect(model.foldsSettled)

        model.query = "flat"
        #expect(model.active.isEmpty)
        #expect(model.settled.map(\.group.id) == [fixture.group.id])
        #expect(!model.foldsSettled)
    }

    @Test func archivingASettledGroupMovesItToArchived() throws {
        let fixture = try Fixture()
        fixture.clock.advance(by: GroupsListViewModel.settledGrace + 60)
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        model.archive(fixture.group.id)
        #expect(model.settled.isEmpty)
        #expect(model.archived.map(\.group.id) == [fixture.group.id])
    }

    @Test func aGroupYouJoinedIsNotDeletedFromTheList() async throws {
        let fixture = try Fixture()
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        #expect(model.listedIDs == [fixture.group.id])
        #expect(model.canDelete(fixture.group.id))
        await model.loadSharing(using: JoinedSharing(groups: [fixture.group.id]))
        #expect(!model.canDelete(fixture.group.id))

        model.delete(fixture.group.id)
        #expect(try fixture.services.groups.group(id: fixture.group.id) != nil)
        #expect(model.active.map(\.group.id) == [fixture.group.id])

        await model.loadSharing(using: LocalGroupSharing())
        #expect(model.canDelete(fixture.group.id))
    }

    @Test func deleteRemovesTheGroup() throws {
        let fixture = try Fixture()
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        model.delete(fixture.group.id)
        #expect(!model.hasGroups)
        #expect(model.errorMessage == nil)
    }

    @Test func theStripCountsOnlyTheListedGroups() throws {
        let fixture = try Fixture()
        let direct = SplitGroup(name: "Sam", currencyCode: "USD", kind: .friend, memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(direct)
        try fixture.services.expenses.add(Expense(
            groupID: direct.id, title: "Taxi", total: usdAmount(2000), date: fixture.clock.start,
            paidBy: fixture.me.id, split: .equal(participants: [fixture.me.id, fixture.sam.id])
        ))
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        #expect(model.totals.isSettled)
        #expect(model.owedBy.isEmpty)
        #expect(model.owedTo.isEmpty)
    }

    /// Sam owes you 10 and you owe Priya 10 in a group that settles pair by pair: the totals count both, as its hero does.
    @Test func totalsCountPairDebtsWhenTheGroupDoesNotSimplify() throws {
        let fixture = try Fixture(simplifies: false)
        try fixture.addExpense(cents: 1000, splitBetween: [fixture.sam.id])
        try fixture.addExpense(cents: 1000, paidBy: fixture.priya, splitBetween: [fixture.me.id])
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        #expect(model.totals == BalanceTotals(owedToYou: [usdAmount(1000)], youOwe: [usdAmount(1000)]))
        #expect(model.totals == GroupDetailViewModel(groupID: fixture.group.id, services: fixture.services).myTotals)
        #expect(model.owedBy.map(\.id) == [fixture.sam.id])
        #expect(model.owedTo.map(\.id) == [fixture.priya.id])
    }
}

@Suite("Balance presentation")
struct BalancePresentationTests {
    @Test func directionFollowsTheSign() {
        #expect(BalanceDirection(usdAmount(5)) == .owed)
        #expect(BalanceDirection(usdAmount(-5)) == .owes)
        #expect(BalanceDirection(usdAmount(0)) == .settled)
    }

    @Test func linesDropZerosAndSortByCurrency() {
        let eur = Money(minorUnits: -250, currencyCode: "EUR")
        let lines = BalanceLine.lines(for: [usdAmount(100), usdAmount(0), eur])
        #expect(lines.map(\.id) == ["EUR", "USD"])
        #expect(lines.map(\.direction) == [.owes, .owed])
    }

    @Test func nothingMeansSettled() {
        #expect(BalanceLine.lines(for: []).isEmpty)
    }
}
