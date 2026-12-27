import Foundation
import Observation
import SpltCore
import SwiftData

/// Everything the group screen shows, loaded from the repositories and kept current as the data changes.
@MainActor
@Observable
final class GroupDetailViewModel {
    enum Segment: String, CaseIterable, Identifiable, Sendable {
        case expenses
        case balances
        case totals

        var id: String { rawValue }

        var title: String {
            switch self {
            case .expenses: String(localized: "Expenses")
            case .balances: String(localized: "Balances")
            case .totals: String(localized: "Spending")
            }
        }
    }

    let groupID: GroupID
    var segment: Segment = .expenses
    /// Goes up each time a chart opens the expenses behind a bar, so the screen can scroll back to the list.
    private(set) var drillRevision = 0
    var filter = ExpenseFilter()
    var errorMessage: String?
    /// Expenses stored in the group that this version can't read, such as ones added with a newer version.
    /// They are left out of the list and the balances, so the screen says so.
    private(set) var unreadableCount = 0
    /// Expenses in the list that the balances skip, such as one whose payers don't add up to its total.
    var uncountedCount: Int {
        balances?.ledger.issues.count { if case .expense = $0 { true } else { false } } ?? 0
    }

    private(set) var group: SplitGroup?
    private(set) var me: Person?
    private(set) var members: [Person] = []
    private(set) var peopleByID: [PersonID: Person] = [:]
    /// Live expenses, newest first.
    private(set) var expenses: [Expense] = []
    private(set) var balances: GroupBalances?
    private(set) var didLoad = false

    @ObservationIgnored private let groups: any GroupRepository
    @ObservationIgnored private let people: any PersonRepository
    @ObservationIgnored private let expenseRepository: any ExpenseRepository
    /// Who has the group, as far as this phone can tell. Read live, so the joined line follows sync.
    @ObservationIgnored private let memberStatus: MemberStatusStore
    /// Whether anyone could be invited now. Without iCloud nobody can, so the joined line has nothing to offer.
    @ObservationIgnored private let canInvite: @MainActor () -> Bool
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var observer: ContainerChangeObserver?
    /// The "This month" filter and day headings move at midnight.
    @ObservationIgnored private var dayChange: DayChangeObserver?
    @ObservationIgnored private var refreshScheduled = false
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var memo = Memo()

    /// Work that depends only on the loaded data, kept until the next refresh so a screen that reads
    /// it again while it redraws does not repeat it for thousands of expenses.
    private struct Memo {
        struct SectionsKey: Equatable {
            var revision: Int
            var filter: ExpenseFilter
            var grouping: ExpenseGrouping
        }

        var totalsRevision = -1
        var totals: [GroupTotals] = []
        var spendingKey: SpendingKey?
        var spending: SpendingSummary?
        var recapRevision = -1
        var recapStats: RecapStats?
        struct SpendingKey: Equatable {
            var revision: Int
            var range: SpendingRange
        }

        var groupingKey: GroupingKey?
        var grouping: ExpenseGrouping = .month
        struct GroupingKey: Equatable {
            var revision: Int
            var isTrip: Bool
        }

        var sectionsKey: SectionsKey?
        var sections: [ExpenseSection] = []
        var summariesRevision = -1
        var summaries: [ExpenseID: ExpenseRowSummary] = [:]
        var summaryNames: [PersonID: String] = [:]
        var searchTextsRevision = -1
        var searchTexts: [ExpenseID: String] = [:]
    }

    init(
        groupID: GroupID,
        services: DataServices,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .autoupdatingCurrent,
        canInvite: @escaping @MainActor () -> Bool = { GroupInvites.canSend }
    ) {
        self.groupID = groupID
        self.canInvite = canInvite
        groups = services.groups
        people = services.people
        expenseRepository = services.expenses
        memberStatus = services.memberStatus
        self.now = now
        self.calendar = calendar
        observer = ContainerChangeObserver(container: services.container) { [weak self] in self?.scheduleRefresh() }
        dayChange = DayChangeObserver { [weak self] in self?.scheduleRefresh() }
        refresh()
    }

    /// True for a group with nobody in it but you, which has no one to split with yet.
    var isJustYou: Bool {
        guard let group, let me, group.kind != .friend else { return false }
        return group.memberIDs.allSatisfy { $0 == me.id }
    }

    func refresh() {
        revision += 1
        do {
            guard let loaded = try groups.group(id: groupID) else {
                group = nil
                didLoad = true
                return
            }
            group = loaded
            me = try people.me()
            peopleByID = Dictionary(try people.allPeople().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            members = loaded.memberIDs.compactMap { peopleByID[$0] }
            expenses = try expenseRepository.expenses(in: groupID, includeDeleted: false)
            unreadableCount = max(0, try expenseRepository.storedCount(in: groupID) - expenses.count)
            balances = try groups.balances(for: groupID)
        } catch {
            // a refresh after a sync or another screen's save that fails keeps what is shown, quietly;
            // only a screen that never loaded says so, since an alert out of nowhere explains nothing
            if !didLoad { errorMessage = GroupErrorMessage.text(for: error) }
        }
        didLoad = true
    }

    // MARK: Names

    /// What the screen is called: the group's name, or the other person's for a one-to-one group.
    var title: String {
        group.map { DirectGroupName.title(of: $0, me: me?.id, people: peopleByID) } ?? ""
    }

    var names: [PersonID: String] {
        peopleByID.mapValues(\.name)
    }

    /// Names as charts show them, with you as "You".
    var chartNames: [PersonID: String] {
        var all = names
        if let me { all[me.id] = String(localized: "You") }
        return all
    }

    func name(of id: PersonID) -> String {
        if id == me?.id { return String(localized: "You") }
        return peopleByID[id]?.name ?? String(localized: "Someone")
    }

    // MARK: Header

    /// Your balance, one line per currency. Empty when you are square.
    var myBalance: [BalanceLine] {
        guard let me, let balances else { return [] }
        return BalanceLine.lines(for: balances.net(for: me.id))
    }

    /// What you are owed and owe in the group. A group that does not simplify debts settles pair by
    /// pair, so a debt to one person and a credit from another both count there, even when they cancel.
    var myTotals: BalanceTotals {
        guard let me, let balances else { return .zero }
        return BalanceTotals(amounts: balances.settlingAmounts(for: me.id))
    }

    var isSettled: Bool {
        balances?.isSettled ?? true
    }

    /// How many members have the group, for "2 of 5 joined". Nil hides the line: iCloud sync isn't
    /// connected so nobody can be invited, everyone has it, this phone can't tell for someone, or it is
    /// your one-to-one group with a friend.
    var joinedSummary: JoinedSummary? {
        guard canInvite(), let group, group.kind != .friend,
              let summary = memberStatus.summary(of: members, in: groupID), !summary.isEveryone
        else { return nil }
        return summary
    }

    // MARK: Expenses

    /// Days for a trip or a short stretch of expenses, months for anything longer.
    var grouping: ExpenseGrouping {
        let key = Memo.GroupingKey(revision: revision, isTrip: group?.kind == .trip)
        _ = expenses
        if memo.groupingKey == key { return memo.grouping }
        let built = ExpenseSectioning.grouping(for: expenses, isTrip: key.isTrip, calendar: calendar)
        memo.groupingKey = key
        memo.grouping = built
        return built
    }

    /// Rows carry their day only when no day heading above them already says it.
    var rowsShowDates: Bool { grouping == .month }

    var visibleExpenses: [Expense] {
        filter.apply(to: expenses, names: names, now: now(), calendar: calendar, searchTexts: searchTexts)
    }

    /// Each expense's search text, built once per load and only once a search has started.
    private var searchTexts: [ExpenseID: String] {
        guard !filter.trimmedQuery.isEmpty else { return [:] }
        if memo.searchTextsRevision == revision { return memo.searchTexts }
        let names = names
        memo.searchTexts = Dictionary(
            expenses.map { ($0.id, ExpenseFilter.searchText(of: $0, names: names)) }, uniquingKeysWith: { first, _ in first }
        )
        memo.searchTextsRevision = revision
        return memo.searchTexts
    }

    var sections: [ExpenseSection] {
        let key = Memo.SectionsKey(revision: revision, filter: filter, grouping: grouping)
        _ = expenses
        if memo.sectionsKey == key { return memo.sections }
        let built = ExpenseSectioning.sections(visibleExpenses, grouping: grouping, calendar: calendar)
        memo.sectionsKey = key
        memo.sections = built
        return built
    }

    /// What an expense row says, worked out once per load rather than every time the row redraws.
    func rowSummary(for expense: Expense) -> ExpenseRowSummary {
        _ = expenses
        if memo.summariesRevision != revision {
            memo.summaries = [:]
            memo.summaryNames = names
            memo.summariesRevision = revision
        }
        if let cached = memo.summaries[expense.id] { return cached }
        let built = ExpenseRowSummary(expense: expense, currentPerson: me?.id, names: memo.summaryNames)
        memo.summaries[expense.id] = built
        return built
    }

    func sectionTitle(_ section: ExpenseSection, locale: Locale) -> String {
        ExpenseSectioning.title(
            for: section, grouping: grouping, tripStart: group?.tripStart, tripEnd: group?.tripEnd, now: now(),
            calendar: calendar, locale: locale
        )
    }

    /// Opens the expenses a person paid for, from their bar on Spending, over the dates the tab covers.
    func showExpenses(paidBy person: PersonID, during dates: Range<Date>? = nil) {
        drill(dates) { $0.payer = person }
    }

    /// Opens the expenses in a category, from its bar on Spending, over the dates the tab covers.
    func showExpenses(in category: ExpenseCategory, during dates: Range<Date>? = nil) {
        drill(dates) { $0.category = category }
    }

    private func drill(_ dates: Range<Date>? = nil, _ change: (inout ExpenseFilter) -> Void) {
        var next = filter
        next.clearFilters()
        next.query = ""
        if let dates {
            // the filter's custom range counts whole days, up to and including its last one
            next.period = .custom
            next.customStart = dates.lowerBound
            next.customEnd = calendar.date(byAdding: .day, value: -1, to: dates.upperBound) ?? dates.upperBound
        }
        change(&next)
        // the screen animates every change of segment the same way, so this needs no animation of its own
        filter = next
        segment = .expenses
        drillRevision += 1
    }

    /// What a filtered list is showing, in words: "Paid by Maya Chen · Dining · This Month".
    func filterDescription(locale: Locale) -> String? {
        guard filter.isFiltering else { return nil }
        var parts: [String] = []
        if let payer = filter.payer {
            if payer == me?.id {
                parts.append(String(localized: "Paid by you"))
            } else {
                parts.append(String(localized: "Paid by \(names[payer] ?? String(localized: "someone"))"))
            }
        }
        if let category = filter.category {
            parts.append(category.title)
        }
        switch filter.period {
        case .anytime:
            break
        case .custom:
            parts.append(ListDates.range(filter.customStart, filter.customEnd, calendar: calendar, locale: locale))
        default:
            parts.append(filter.period.title)
        }
        return parts.joined(separator: " · ")
    }

    /// People who paid for at least one expense, for the payer filter.
    var payers: [Person] {
        let ids = Set(expenses.flatMap { $0.payers.keys })
        return ids.compactMap { peopleByID[$0] }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Categories in use, for the category filter.
    var categories: [ExpenseCategory] {
        Set(expenses.map(\.category)).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// The numbers for the recap story, in the same currency the totals lead with. Nil when nothing was spent.
    var recapStats: RecapStats? {
        _ = expenses
        if memo.recapRevision == revision { return memo.recapStats }
        let built = group.flatMap { RecapStats(group: $0, expenses: expenses, names: names, now: now(), calendar: calendar) }
        memo.recapRevision = revision
        memo.recapStats = built
        return built
    }

    // MARK: Balances

    var simplifiesDebts: Bool {
        group?.simplifiesDebts ?? true
    }

    /// The payments that would settle the group, in the way the group settles.
    var transfers: [Debt] {
        balances?.suggestedSettlements ?? []
    }

    /// The payments you are part of, as the one paying or the one being paid.
    var yourTransfers: [Debt] {
        guard let me else { return [] }
        return transfers.filter { $0.involves(me.id) }
    }

    /// Everyone's net position, largest owed first, with anyone who left but still has money in the group, so the
    /// amounts add up to zero. Positive means the person is owed.
    var netRows: [NetBalanceRow] {
        guard let balances else { return [] }
        func row(_ person: Person, hasLeft: Bool) -> NetBalanceRow {
            NetBalanceRow(
                person: person, amounts: BalanceLine.lines(for: balances.net(for: person.id)).map(\.money),
                isSquare: balances.isSquare(person.id), hasLeft: hasLeft
            )
        }
        let former = balances.formerMembers(besides: group?.memberIDs ?? []).map { id in
            peopleByID[id] ?? Person(id: id, name: String(localized: "Someone"))
        }
        let rows = members.map { row($0, hasLeft: false) } + former.map { row($0, hasLeft: true) }
        return rows.sorted { lhs, rhs in
            let left = lhs.amounts.first?.minorUnits ?? 0, right = rhs.amounts.first?.minorUnits ?? 0
            return left != right ? left > right : lhs.person.name.localizedStandardCompare(rhs.person.name) == .orderedAscending
        }
    }

    /// Currencies that have payments to make, or the group's own when everyone is square.
    var balanceCurrencies: [String] {
        let codes = Set(transfers.map(\.amount.currencyCode))
        guard !codes.isEmpty else { return [group?.currencyCode ?? "USD"] }
        return codes.sorted { lhs, rhs in
            if lhs == group?.currencyCode { return true }
            if rhs == group?.currencyCode { return false }
            return lhs < rhs
        }
    }

    /// The ring for one currency: everyone in the group and the payments in that currency.
    func orbitBoard(currency: String) -> OrbitBoard {
        OrbitBoard(
            members: members,
            memberIDs: group?.memberIDs,
            me: me?.id,
            nets: balances?.netBalances[currency] ?? [:],
            debts: transfers,
            currencyCode: currency,
            extraPeople: peopleByID,
            settlesPairwise: !simplifiesDebts
        )
    }

    func setSimplifiesDebts(_ value: Bool) {
        guard var group, group.simplifiesDebts != value else { return }
        group.simplifiesDebts = value
        perform { try groups.update(group) }
    }

    /// One debt, picked on Balances. It may be between two other people.
    func settleRoute(for debt: Debt) -> SettleRoute {
        SettleRoute(groupID: groupID, debts: [debt])
    }

    /// Every debt you are in, for the button on the hero, and never one between others: this phone
    /// can't know that they paid each other. Nil when you have none.
    func settleRouteForYou() -> SettleRoute? {
        let debts = yourTransfers
        guard !debts.isEmpty else { return nil }
        return SettleRoute(groupID: groupID, debts: debts)
    }

    // MARK: Totals

    var totals: [GroupTotals] {
        _ = expenses
        if memo.totalsRevision == revision { return memo.totals }
        let built = GroupTotals.make(expenses: expenses, names: chartNames, leadCurrency: group?.currencyCode)
        memo.totalsRevision = revision
        memo.totals = built
        return built
    }

    /// Your share and the group's spending over a range, a bucket per currency with the group's own first.
    func spending(in range: SpendingRange) -> SpendingSummary {
        _ = expenses
        let key = Memo.SpendingKey(revision: revision, range: range)
        if memo.spendingKey == key, let cached = memo.spending { return cached }
        let built = SpendingSummary.make(
            expenses: expenses, me: me?.id, range: range, now: now(), calendar: calendar, lead: group?.currencyCode
        )
        memo.spendingKey = key
        memo.spending = built
        return built
    }

    /// The dates a range covers, for opening the expenses behind a bar. Nil for all time.
    func dates(of range: SpendingRange) -> Range<Date>? {
        range.dateRange(now: now(), calendar: calendar)
    }

    /// The totals in the group's own currency, or the biggest one when that has no spending.
    var primaryTotals: GroupTotals? {
        let all = totals
        return all.first { $0.currencyCode == group?.currencyCode } ?? all.first
    }

    /// The facts for the on-device summary, read off the group's main currency. Nil when nothing was spent.
    var insightInput: InsightInput? {
        guard let group, let totals = primaryTotals else { return nil }
        return totals.insightInput(groupName: title, kind: group.kind, members: group.memberIDs, names: chartNames)
    }

    // MARK: Changes

    private func perform(_ work: () throws -> Void) {
        do {
            try work()
            errorMessage = nil
        } catch {
            errorMessage = GroupErrorMessage.text(for: error)
        }
        refresh()
    }

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        Task { @MainActor [weak self] in
            self?.refreshScheduled = false
            self?.refresh()
        }
    }
}

/// One member's net position in the group.
struct NetBalanceRow: Identifiable, Equatable {
    var person: Person
    /// Positive means the person is owed. Empty when the net is even.
    var amounts: [Money]
    /// False while a group that settles pair by pair still has a debt of theirs, even when their net is even.
    var isSquare = true
    /// Someone who left the group but still has money in it.
    var hasLeft = false

    var id: PersonID { person.id }
    var isSettled: Bool { amounts.isEmpty && isSquare }
}
