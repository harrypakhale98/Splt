import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Group detail")
struct GroupDetailViewModelTests {
    private func makeModel(
        _ fixture: Fixture, groupID: GroupID? = nil, now: Date = utcDate(2026, 5, 15)
    ) -> GroupDetailViewModel {
        GroupDetailViewModel(
            groupID: groupID ?? fixture.group.id, services: fixture.services,
            now: { now }, calendar: GroupsTestCalendar.utc
        )
    }

    // MARK: Header


    @Test func onlyAGroupWithNobodyElseAsksForPeople() throws {
        let fixture = try Fixture()
        #expect(!makeModel(fixture).isJustYou)
        let alone = SplitGroup(name: "Alone", currencyCode: "USD", memberIDs: [fixture.me.id])
        try fixture.services.groups.create(alone)
        let model = makeModel(fixture, groupID: alone.id)
        #expect(model.isJustYou)
        try fixture.services.groups.addMember(fixture.sam.id, to: alone.id)
        model.refresh()
        #expect(!model.isJustYou)
    }

    @Test func anExpenseThisVersionCantReadIsCountedNotHidden() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        // as an expense saved by a newer version might look: a split this version doesn't understand
        let record = ExpenseRecord(
            groupID: fixture.group.id.rawValue, title: "From the future", totalMinorUnits: 500, currencyCode: "USD",
            date: Date(), splitData: Data(#"{"futureSplit":{}}"#.utf8)
        )
        fixture.services.environment.context.insert(record)
        try fixture.services.environment.context.save()
        let model = GroupDetailViewModel(groupID: fixture.group.id, services: fixture.services)
        #expect(model.expenses.count == 1)
        #expect(model.unreadableCount == 1)
    }

    @Test func anExpenseTheBalancesSkipIsListedAndCounted() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        // read fine, but its payers don't add up to its total, so the balances can't use it
        let broken = Expense(
            groupID: fixture.group.id, title: "Taxi", total: usdAmount(1000), date: Date(),
            payers: [fixture.me.id: usdAmount(900)], split: .equal(participants: [fixture.me.id, fixture.sam.id])
        )
        fixture.services.environment.context.insert(ExpenseRecord(broken))
        try fixture.services.environment.context.save()
        let model = makeModel(fixture)
        #expect(model.expenses.count == 2)
        #expect(model.unreadableCount == 0)
        #expect(model.uncountedCount == 1)
        let row = model.rowSummary(for: try #require(model.expenses.first { $0.id == broken.id }))
        #expect(!row.isCounted)
        #expect(row.detail(locale: Locale(identifier: "en_US")) == nil)
    }
    @Test func headerShowsWhatYouAreOwed() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000)
        let model = makeModel(fixture)
        #expect(model.myBalance.map(\.money) == [usdAmount(2000)])
        #expect(model.myTotals.owedToYou == [usdAmount(2000)])
        #expect(model.myTotals.youOwe.isEmpty)
        #expect(!model.isSettled)
    }

    @Test func headerShowsWhatYouOwe() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000, paidBy: fixture.sam)
        let model = makeModel(fixture)
        #expect(model.myTotals.youOwe == [usdAmount(1000)])
        #expect(model.myTotals.owedToYou.isEmpty)
    }

    /// Sam owes you 10 and you owe Priya 10. Your net is even, but the group settles pair by pair.
    @Test func pairDebtsShowInTheHeaderWhenTheGroupDoesNotSimplify() throws {
        let fixture = try Fixture(simplifies: false)
        try fixture.addExpense(cents: 1000, splitBetween: [fixture.sam.id])
        try fixture.addExpense(cents: 1000, paidBy: fixture.priya, splitBetween: [fixture.me.id])
        let model = makeModel(fixture)
        #expect(model.myBalance.isEmpty)
        #expect(model.myTotals.owedToYou == [usdAmount(1000)])
        #expect(model.myTotals.youOwe == [usdAmount(1000)])
        #expect(!model.myTotals.isSettled)
        fixture.services.groupsStore.refresh()
        let row = fixture.services.groupsStore.summaries.first { $0.id == fixture.group.id }
        #expect(row?.isSettled == false)
        let mine = model.netRows.first { $0.person.id == fixture.me.id }
        #expect(mine?.amounts.isEmpty == true)
        #expect(mine?.isSettled == false)
        #expect(model.orbitBoard(currency: "USD").center(for: .none).kind != .settled)
    }

    @Test func aGroupWithoutExpensesIsSettled() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        #expect(model.myBalance.isEmpty)
        #expect(model.myTotals.isSettled)
        #expect(model.isSettled)
        #expect(model.settleRouteForYou() == nil)
    }

    @Test func missingGroupsLoadAsNil() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture, groupID: GroupID())
        #expect(model.group == nil)
        #expect(model.didLoad)
    }

    @Test func youAreNamedYou() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        #expect(model.name(of: fixture.me.id) == "You")
        #expect(model.name(of: fixture.sam.id) == "Sam")
    }

    // MARK: Balances

    private func chain(_ fixture: Fixture) throws {
        try fixture.addExpense("Tickets", cents: 2000, paidBy: fixture.me, splitBetween: [fixture.me.id, fixture.sam.id])
        try fixture.addExpense("Lunch", cents: 2000, paidBy: fixture.sam, splitBetween: [fixture.sam.id, fixture.priya.id])
    }

    @Test func simplifiedListHasTheFewestPayments() throws {
        let fixture = try Fixture(simplifies: true)
        try chain(fixture)
        let model = makeModel(fixture)
        #expect(model.simplifiesDebts)
        #expect(model.transfers == [Debt(debtor: fixture.priya.id, creditor: fixture.me.id, amount: usdAmount(1000))])
    }

    @Test func turningSimplifyOffShowsDirectDebtsAndSavesTheChoice() throws {
        let fixture = try Fixture(simplifies: true)
        try chain(fixture)
        let model = makeModel(fixture)

        model.setSimplifiesDebts(false)
        #expect(!model.simplifiesDebts)
        #expect(Set(model.transfers) == [
            Debt(debtor: fixture.sam.id, creditor: fixture.me.id, amount: usdAmount(1000)),
            Debt(debtor: fixture.priya.id, creditor: fixture.sam.id, amount: usdAmount(1000))
        ])
        #expect(try fixture.services.groups.group(id: fixture.group.id)?.simplifiesDebts == false)

        model.setSimplifiesDebts(true)
        #expect(model.transfers.count == 1)
    }

    @Test func settleRoutesCarryTheDebts() throws {
        let fixture = try Fixture(simplifies: false)
        try chain(fixture)
        let model = makeModel(fixture)
        #expect(model.transfers.count == 2)
        let samOwesMe = Debt(debtor: fixture.sam.id, creditor: fixture.me.id, amount: usdAmount(1000))
        let priyaOwesSam = Debt(debtor: fixture.priya.id, creditor: fixture.sam.id, amount: usdAmount(1000))
        // the hero's button covers only what you are in
        let yours = try #require(model.settleRouteForYou())
        #expect(yours.groupID == fixture.group.id)
        #expect(yours.debts == [samOwesMe])
        // Balances can still settle any one debt
        #expect(model.settleRoute(for: priyaOwesSam).debts == [priyaOwesSam])
    }

    @Test func settleUpCoversWhatYouOweAndAreOwed() throws {
        let fixture = try Fixture(simplifies: false)
        try fixture.addExpense("Tickets", cents: 1000, splitBetween: [fixture.sam.id])
        try fixture.addExpense("Lunch", cents: 700, paidBy: fixture.priya, splitBetween: [fixture.me.id])
        // between the other two, and not a circle of debts, which would cancel out
        try fixture.addExpense("Taxi", cents: 500, paidBy: fixture.priya, splitBetween: [fixture.sam.id])
        let model = makeModel(fixture)
        #expect(model.transfers.count == 3)
        let route = try #require(model.settleRouteForYou())
        #expect(Set(route.debts) == [
            Debt(debtor: fixture.sam.id, creditor: fixture.me.id, amount: usdAmount(1000)),
            Debt(debtor: fixture.me.id, creditor: fixture.priya.id, amount: usdAmount(700))
        ])
        #expect(route.debts.count == 2)
    }

    @Test(arguments: [true, false])
    func debtsBetweenOthersLeaveYouNothingToSettle(simplifies: Bool) throws {
        let fixture = try Fixture(simplifies: simplifies)
        try fixture.addExpense("Lunch", cents: 2000, paidBy: fixture.sam, splitBetween: [fixture.sam.id, fixture.priya.id])
        let model = makeModel(fixture)
        // no button, and the hero says you are settled up rather than that everyone is
        #expect(model.yourTransfers.isEmpty)
        #expect(model.settleRouteForYou() == nil)
        #expect(model.myTotals.isSettled)
        #expect(!model.transfers.isEmpty)
    }

    @Test func netRowsListWhoIsOwedFirst() throws {
        let fixture = try Fixture()
        try chain(fixture)
        let rows = makeModel(fixture).netRows
        #expect(rows.first?.person.id == fixture.me.id)
        #expect(rows.last?.person.id == fixture.priya.id)
        #expect(rows.first(where: { $0.person.id == fixture.sam.id })?.isSettled == true)
    }

    /// Sam left while even, then a bill he had paid was added: his money is still in the group.
    @Test(arguments: [true, false])
    func netRowsKeepSomeoneWhoLeftWithABalance(simplifies: Bool) throws {
        let fixture = try Fixture(simplifies: simplifies)
        try fixture.services.groups.removeMember(fixture.sam.id, from: fixture.group.id)
        #expect(makeModel(fixture).netRows.map(\.person.id).contains(fixture.sam.id) == false)
        try fixture.addExpense(cents: 3000, paidBy: fixture.sam, splitBetween: [fixture.me.id, fixture.priya.id])

        let model = makeModel(fixture)
        let rows = model.netRows
        let sam = try #require(rows.first)
        #expect(sam.person.id == fixture.sam.id)
        #expect(sam.hasLeft)
        #expect(sam.amounts == [usdAmount(3000)])
        #expect(rows.dropFirst().allSatisfy { !$0.hasLeft })
        #expect(rows.flatMap(\.amounts).map(\.minorUnits).reduce(0, +) == 0)
        // the same people as the report and the ring
        let group = try #require(model.group), balances = try #require(model.balances)
        let report = GroupReport(
            group: group, people: model.peopleByID, expenses: model.expenses, payments: [], balances: balances,
            exportedAt: utcDate(2026, 5, 20)
        )
        #expect(Set(report.members.map(\.name)) == Set(rows.map(\.person.name)))
        #expect(report.members.filter(\.isFormer).map(\.name) == ["Sam"])
        #expect(Set(model.orbitBoard(currency: "USD").nodes.map(\.id)) == Set(rows.map(\.person.id)))
    }

    /// Someone who left with an even net but a debt each way, in a group that settles pair by pair.
    @Test func netRowsKeepSomeoneWhoLeftWithDebtsThatCancel() throws {
        let fixture = try Fixture(simplifies: false)
        try fixture.services.groups.removeMember(fixture.sam.id, from: fixture.group.id)
        try fixture.addExpense(cents: 1000, paidBy: fixture.sam, splitBetween: [fixture.me.id])
        try fixture.addExpense(cents: 1000, paidBy: fixture.priya, splitBetween: [fixture.sam.id])
        let model = makeModel(fixture)
        let sam = try #require(model.netRows.first { $0.person.id == fixture.sam.id })
        #expect(sam.hasLeft && sam.amounts.isEmpty && !sam.isSettled)
        // once nothing is left between them, he is off the list
        model.setSimplifiesDebts(true)
        #expect(!model.netRows.contains { $0.person.id == fixture.sam.id })
    }

    @Test func recordingAPaymentSettlesTheGroup() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000)
        let model = makeModel(fixture)
        let route = try #require(model.settleRouteForYou())
        for debt in route.debts {
            try fixture.services.payments.settle(debt, in: route.groupID, date: utcDate(2026, 5, 15))
        }
        model.refresh()
        #expect(model.isSettled)
        #expect(model.transfers.isEmpty)
    }

    // MARK: Expenses

    @Test func expensesGroupByMonthNewestFirst() throws {
        let fixture = try Fixture()
        _ = try fixture.add("Dinner", cents: 6000, on: utcDate(2026, 5, 10))
        _ = try fixture.add("Museum", cents: 1500, on: utcDate(2026, 5, 2))
        _ = try fixture.add("Taxi", cents: 2000, on: utcDate(2026, 3, 20))
        let model = makeModel(fixture)

        let sections = model.sections
        #expect(sections.map { $0.expenses.map(\.title) } == [["Dinner", "Museum"], ["Taxi"]])
        #expect(model.grouping == .month)
        #expect(model.rowsShowDates)
        #expect(sections.map { model.sectionTitle($0, locale: GroupsTestCalendar.english) } == ["May 2026", "March 2026"])
    }

    /// As the plain search lists them. Several, since ids are random and could fall in this order by chance.
    @Test func expensesWithTheSameDateListTheLastAddedFirst() throws {
        let fixture = try Fixture()
        for index in 1...8 { _ = try fixture.add("Coffee \(index)", cents: 300, on: utcDate(2026, 5, 10)) }
        let shown = makeModel(fixture).sections.flatMap(\.expenses).map(\.title)
        #expect(shown == (1...8).reversed().map { "Coffee \($0)" })
        #expect(try fixture.services.search.search("coffee", limit: 20).expenses.map(\.title) == shown)
    }

    @Test func aShortStretchGroupsByDayEvenOutsideATrip() throws {
        let fixture = try Fixture()
        _ = try fixture.add("Breakfast", cents: 2400, on: utcDate(2026, 5, 15, hour: 9))
        _ = try fixture.add("Motel", cents: 12000, on: utcDate(2026, 5, 14))
        _ = try fixture.add("Gas", cents: 5000, on: utcDate(2026, 5, 2))
        let model = makeModel(fixture)

        #expect(fixture.group.kind != .trip)
        #expect(model.grouping == .day)
        #expect(!model.rowsShowDates)
        let titles = model.sections.map { model.sectionTitle($0, locale: GroupsTestCalendar.english) }
        #expect(titles == ["Today", "Yesterday", "Sat, May 2"])
    }

    @Test func aFilterDoesNotChangeTheHeadings() throws {
        let fixture = try Fixture()
        _ = try fixture.add("Dinner", cents: 6000, on: utcDate(2026, 5, 10))
        _ = try fixture.add("Museum", cents: 1500, on: utcDate(2026, 5, 2))
        _ = try fixture.add("Taxi", cents: 2000, on: utcDate(2026, 3, 20))
        let model = makeModel(fixture)

        model.filter.query = "museum"
        #expect(model.grouping == .month)
        #expect(model.sections.map { $0.expenses.map(\.title) } == [["Museum"]])
    }

    @Test func tripsGroupByDayWithDayNumbers() throws {
        let fixture = try Fixture()
        let trip = SplitGroup(
            name: "Lisbon", currencyCode: "USD", kind: .trip, memberIDs: [fixture.me.id, fixture.sam.id],
            tripStart: utcDate(2026, 5, 8), tripEnd: utcDate(2026, 5, 12)
        )
        try fixture.services.groups.create(trip)
        _ = try fixture.add("Airbnb", cents: 9000, on: utcDate(2026, 5, 8), in: trip)
        _ = try fixture.add("Coffee", cents: 400, on: utcDate(2026, 5, 8, hour: 18), in: trip)
        _ = try fixture.add("Fado", cents: 5000, on: utcDate(2026, 5, 10), in: trip)
        let model = makeModel(fixture, groupID: trip.id)

        #expect(model.grouping == .day)
        #expect(model.sections.map { $0.expenses.count } == [1, 2])
        let titles = model.sections.map { model.sectionTitle($0, locale: GroupsTestCalendar.english) }
        #expect(titles == ["Day 3, Sun, May 10", "Day 1, Fri, May 8"])
    }

    @Test func deletedExpensesAreHidden() throws {
        let fixture = try Fixture()
        let dinner = try fixture.addExpense("Dinner")
        try fixture.services.expenses.delete(id: dinner.id)
        #expect(makeModel(fixture).expenses.isEmpty)
    }

    // MARK: Filters

    private func filterFixture() throws -> Fixture {
        let fixture = try Fixture()
        _ = try fixture.add("Dinner", cents: 6000, on: utcDate(2026, 5, 10), category: .dining, paidBy: fixture.sam)
        _ = try fixture.add("Museum", cents: 1500, on: utcDate(2026, 5, 2), category: .entertainment, paidBy: fixture.priya)
        _ = try fixture.add("Taxi", cents: 2000, on: utcDate(2026, 4, 20), category: .transport)
        return fixture
    }

    @Test func filtersByPayer() throws {
        let fixture = try filterFixture()
        let model = makeModel(fixture)
        model.filter.payer = fixture.sam.id
        #expect(model.visibleExpenses.map(\.title) == ["Dinner"])
        #expect(model.filter.isFiltering)
        #expect(model.payers.count == 3)
    }

    @Test func filtersByCategory() throws {
        let fixture = try filterFixture()
        let model = makeModel(fixture)
        model.filter.category = .transport
        #expect(model.visibleExpenses.map(\.title) == ["Taxi"])
        #expect(Set(model.categories) == [.dining, .entertainment, .transport])
    }

    @Test func filtersByPeriod() throws {
        let fixture = try filterFixture()
        let model = makeModel(fixture)

        model.filter.period = .thisMonth
        #expect(model.visibleExpenses.map(\.title) == ["Dinner", "Museum"])
        model.filter.period = .lastMonth
        #expect(model.visibleExpenses.map(\.title) == ["Taxi"])
        model.filter.period = .last30Days
        #expect(model.visibleExpenses.count == 3)

        model.filter.period = .custom
        model.filter.customStart = utcDate(2026, 5, 1)
        model.filter.customEnd = utcDate(2026, 5, 2)
        #expect(model.visibleExpenses.map(\.title) == ["Museum"])
    }

    @Test func searchMatchesTitleAndCategory() throws {
        let fixture = try filterFixture()
        let model = makeModel(fixture)

        model.filter.query = "din"
        #expect(model.visibleExpenses.map(\.title) == ["Dinner"])
        model.filter.query = "transport"
        #expect(model.visibleExpenses.map(\.title) == ["Taxi"])
        model.filter.query = "nothing here"
        #expect(model.visibleExpenses.isEmpty)
        #expect(model.sections.isEmpty)
    }

    @Test func searchFindsAmountsAndEveryoneInTheSplit() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 4250, paidBy: fixture.sam, splitBetween: [fixture.sam.id, fixture.priya.id])
        try fixture.addExpense("Taxi", cents: 2000, splitBetween: [fixture.sam.id])
        let model = makeModel(fixture)

        model.filter.query = "42.50"
        #expect(model.visibleExpenses.map(\.title) == ["Dinner"])
        // Priya paid for neither, and shares only one
        model.filter.query = "priya"
        #expect(model.visibleExpenses.map(\.title) == ["Dinner"])
        // the Search tab finds the same ones
        #expect(try fixture.services.search.search("priya", limit: 40).expenses.map(\.title) == ["Dinner"])
        #expect(try fixture.services.search.search("42.50", limit: 40).expenses.map(\.title) == ["Dinner"])
    }

    @Test func filtersCombineAndClear() throws {
        let fixture = try filterFixture()
        let model = makeModel(fixture)
        model.filter.payer = fixture.sam.id
        model.filter.category = .transport
        #expect(model.visibleExpenses.isEmpty)

        model.filter.clearFilters()
        #expect(!model.filter.isFiltering)
        #expect(model.visibleExpenses.count == 3)
    }

    // MARK: Totals

    @Test func totalsSplitByPersonAndCategory() throws {
        let fixture = try filterFixture()
        let totals = try #require(makeModel(fixture).primaryTotals)
        #expect(totals.total == usdAmount(9500))
        #expect(totals.expenseCount == 3)
        #expect(totals.byPerson.map(\.name) == ["Sam", "You", "Priya"])
        #expect(totals.byPerson.map(\.paid) == [usdAmount(6000), usdAmount(2000), usdAmount(1500)])
        #expect(totals.byCategory.map(\.category) == [.dining, .transport, .entertainment])
    }

    @Test func refundsReduceTheTotals() throws {
        let fixture = try Fixture()
        _ = try fixture.add("Tickets", cents: 5000, on: utcDate(2026, 5, 1), category: .entertainment)
        let refund = Expense(
            groupID: fixture.group.id, title: "Refund", total: usdAmount(-1000), date: utcDate(2026, 5, 2),
            category: .entertainment, payers: [fixture.me.id: usdAmount(-1000)],
            split: .equal(participants: fixture.everyone)
        )
        try fixture.services.expenses.add(refund)
        let totals = try #require(makeModel(fixture).primaryTotals)
        #expect(totals.total == usdAmount(4000))
        #expect(totals.byCategory.first?.amount == usdAmount(4000))
    }

    @Test func noExpensesMeansNoTotalsAndNoSummaryFacts() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        #expect(model.totals.isEmpty)
        #expect(model.insightInput == nil)
    }

    @Test func summaryFactsDescribeTheSpending() throws {
        let fixture = try filterFixture()
        let input = try #require(makeModel(fixture).insightInput)
        #expect(input.groupName == "Flat")
        #expect(input.expenseCount == 3)
        #expect(input.totalByCategory == 9500)
        #expect(input.members.first?.name == "Sam")
    }

    @Test func expensesInOtherCurrenciesGetTheirOwnTotals() throws {
        let fixture = try Fixture()
        _ = try fixture.add("Lunch", cents: 3000, on: utcDate(2026, 5, 1))
        let yen = Money(minorUnits: 5000, currencyCode: "JPY")
        try fixture.services.expenses.add(Expense(
            groupID: fixture.group.id, title: "Ramen", total: yen, date: utcDate(2026, 5, 2),
            paidBy: fixture.me.id, split: .equal(participants: fixture.everyone)
        ))
        let model = makeModel(fixture)
        #expect(Set(model.totals.map(\.currencyCode)) == ["USD", "JPY"])
        #expect(model.primaryTotals?.currencyCode == "USD")
    }

    // MARK: Activity

    @Test func activityDescribesWhatHappened() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", paidBy: fixture.sam)
        let model = ActivityModel(services: fixture.services, onlyGroup: fixture.group.id)
        let sentences = model.entries.map { model.text(for: $0, locale: GroupsTestCalendar.english) }
        #expect(sentences.first == "You added Dinner")
        #expect(sentences.contains("You created Flat"))
    }

    @Test func activityNamesPaymentsAndMembers() throws {
        let text = GroupActivityText(
            currentPerson: nil, names: [PersonID(): "Ghost"], locale: GroupsTestCalendar.english
        )
        let payer = PersonID(), receiver = PersonID()
        let entry = ActivityEntry(event: .paymentRecorded(PaymentReference(
            id: PaymentID(), payer: payer, receiver: receiver, amount: usdAmount(1250)
        )))
        #expect(text.sentence(for: entry) == "Someone paid Someone $12.50")
    }

    @Test func activitySaysJoinedAndLeftAndCallsTheReaderYou() {
        let sam = PersonID(), me = PersonID(), priya = PersonID()
        let text = GroupActivityText(currentPerson: me, names: [sam: "Sam", priya: "Priya"], locale: GroupsTestCalendar.english)
        func sentence(_ actor: PersonID, _ event: ActivityEvent) -> String {
            text.sentence(for: ActivityEntry(actorID: actor, event: event))
        }
        #expect(sentence(sam, .memberAdded(sam)) == "Sam joined the group")
        #expect(sentence(sam, .memberRemoved(sam)) == "Sam left the group")
        #expect(sentence(me, .memberAdded(me)) == "You joined the group")
        #expect(sentence(me, .memberRemoved(me)) == "You left the group")
        #expect(sentence(sam, .memberAdded(me)) == "Sam added you")
        #expect(sentence(sam, .memberRemoved(me)) == "Sam removed you")
        #expect(sentence(sam, .memberAdded(priya)) == "Sam added Priya")
        #expect(sentence(me, .memberRemoved(priya)) == "You removed Priya")
    }
}
