import Foundation
import Observation
import SpltCore

/// People, groups and expenses that match what was typed, including questions in plain language.
@MainActor
@Observable
final class SearchModel {
    var query = ""

    private(set) var people: [Person] = []
    private(set) var groups: [SplitGroup] = []
    private(set) var expenses: [Expense] = []
    private(set) var recents: [String] = []
    /// What each expense's row says. Built once per search, not per row.
    private(set) var rowSummaries: [ExpenseID: ExpenseRowSummary] = [:]
    private var me: Person?
    private var peopleByID: [PersonID: Person] = [:]
    /// Who is in each group, so a payer's color in a row is the one they have there.
    private var membersByGroup: [GroupID: [PersonID]] = [:]
    private(set) var hasSearched = false

    @ObservationIgnored private let services: DataServices
    @ObservationIgnored private let recentStore: RecentSearchesStore
    @ObservationIgnored private let visibility: FriendVisibilityStore
    @ObservationIgnored private let leftGroups: LeftGroupsStore
    @ObservationIgnored private let reader: any SearchIntentReader
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let locale: Locale
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var observer: ContainerChangeObserver?
    @ObservationIgnored private var refreshScheduled = false
    /// How the model read the current question, kept so a refresh does not have to ask it again.
    @ObservationIgnored private var modelReading: (text: String, filter: SearchFilter)?
    /// The expenses whose own words match the current text, newest first.
    @ObservationIgnored private var textMatches: [Expense] = []

    /// How many results show at first, and how many more each Show More adds.
    static let resultLimit = 40
    @ObservationIgnored private var limit = SearchModel.resultLimit
    /// The text `limit` was raised for. A new query starts again from the first results.
    @ObservationIgnored private var limitQuery = ""
    private var hasMoreNames = false
    private var hasMoreExpenses = false
    /// True while the search found more than is shown.
    var hasMore: Bool { hasMoreNames || hasMoreExpenses }

    /// Questions that show what the search understands.
    static let examples = [
        String(localized: "dinners paid last month"),
        String(localized: "rent over 500"),
        String(localized: "coffee this week")
    ]

    init(
        services: DataServices,
        recentStore: RecentSearchesStore = RecentSearchesStore(),
        visibility: FriendVisibilityStore = FriendVisibilityStore(),
        leftGroups: LeftGroupsStore = LeftGroupsStore(),
        reader: any SearchIntentReader = FoundationModelsSearchReader(),
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .current,
        defaults: UserDefaults = .standard
    ) {
        self.services = services
        self.recentStore = recentStore
        self.visibility = visibility
        self.leftGroups = leftGroups
        self.reader = reader
        self.now = now
        self.calendar = calendar
        self.locale = locale
        self.defaults = defaults
        recents = recentStore.queries
        observer = ContainerChangeObserver(container: services.container) { [weak self] in self?.scheduleRefresh() }
    }

    var trimmedQuery: String { query.tidied }
    var isEmpty: Bool { people.isEmpty && groups.isEmpty && expenses.isEmpty }

    /// Runs the search for the current text. Plain words answer at once; a question the rules
    /// could not read is offered to the on-device model afterwards, when it is available.
    func search() async {
        let text = trimmedQuery
        modelReading = nil
        startAgain(for: text)
        guard let known = searchByRules(text) else { return }
        await askModel(text, known: known)
    }

    /// Runs the current search again after the data changed, so a deleted expense or a renamed
    /// person does not linger in the results. The model is not asked again.
    func refresh() {
        let text = trimmedQuery
        guard hasSearched, !text.isEmpty else { return }
        startAgain(for: text)
        _ = searchByRules(text)
        if let modelReading, modelReading.text == text { apply(modelReading.filter, keeping: textMatches) }
    }

    /// Shows the next results of the current search, with what the model read kept.
    func showMore() {
        guard hasMore else { return }
        limit += Self.resultLimit
        refresh()
    }

    /// The same text keeps its limit, so coming back from a result finds the list as it was.
    private func startAgain(for text: String) {
        guard text != limitQuery else { return }
        limitQuery = text
        limit = Self.resultLimit
    }

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        Task { @MainActor [weak self] in
            self?.refreshScheduled = false
            self?.refresh()
        }
    }

    /// The part of a search that needs no model. Returns everyone known when the rules could not
    /// read the text as a question, which is when the model may be asked.
    private func searchByRules(_ text: String) -> [Person]? {
        guard !text.isEmpty else {
            clearResults()
            return nil
        }
        do {
            let known = try services.people.allPeople()
            peopleByID = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            me = known.first(where: \.isMe)
            // a group you left is still in the shared data, but it is no longer yours to find; it is
            // skipped before the result limit, so its expenses can't crowd out the ones you can open
            let allGroups = try services.groups.groups(includeArchived: true)
            membersByGroup = Dictionary(allGroups.map { ($0.id, $0.memberIDs) }, uniquingKeysWith: { first, _ in first })
            let left = Set(allGroups.map(\.id).filter(leftGroups.contains))
            // one more than is shown, to know whether there are more
            let base = try services.search.search(text, limit: limit + 1, excludingGroups: left)
            hasMoreNames = base.people.count > limit || base.groups.count > limit
            let blocked = visibility.ids(in: .blocked)
            people = base.people.prefix(limit).filter { !$0.isMe && !blocked.contains($0.id) }
            groups = base.groups.prefix(limit).filter { $0.kind != .friend }
            textMatches = base.expenses
            let filter = NaturalSearchParser(
                people: known, now: now(), calendar: calendar, locale: locale, ownCurrency: chosenCurrency
            ).parse(text)
            if filter.isStructured {
                apply(filter)
                if expenses.isEmpty, !textMatches.isEmpty { show(textMatches) }
            } else {
                show(textMatches)
            }
            hasSearched = true
            return filter.isStructured ? nil : known
        } catch {
            clearResults()
            return nil
        }
    }

    func remember() {
        recentStore.add(trimmedQuery)
        recents = recentStore.queries
    }

    func clearRecents() {
        recentStore.clear()
        recents = []
    }

    // MARK: Questions

    private func askModel(_ text: String, known: [Person]) async {
        guard text.split(whereSeparator: \.isWhitespace).count >= 3, reader.isAvailable else { return }
        let names = known.filter { !$0.isMe }.map(\.name)
        guard let reading = try? await reader.read(text, names: names), trimmedQuery == text else { return }
        let filter = SearchIntentValidator(
            people: known, now: now(), calendar: calendar, locale: locale, ownCurrency: chosenCurrency
        ).filter(from: reading, query: text)
        guard filter.isStructured else { return }
        modelReading = (text, filter)
        apply(filter, keeping: textMatches)
    }

    /// Shows what the filter matches. The model can misread a question, so what it finds is shown together with
    /// the expenses in `keeping`, which the plain words had found already.
    private func apply(_ filter: SearchFilter, keeping kept: [Expense] = []) {
        let allGroups = (try? services.groups.groups(includeArchived: true)) ?? []
        let groupNames = Dictionary(allGroups.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let names = peopleByID.mapValues(\.name)
        let yours = allGroups.filter { !leftGroups.contains($0.id) }
        let scale = SearchFilter.AmountScale(
            currency: filter.amountCurrency ?? amountCurrency(among: yours),
            unitValues: services.rates.snapshot.unitValues()
        )
        var found: [Expense] = []
        for group in yours {
            let inGroup = (try? services.expenses.expenses(in: group.id, includeDeleted: false)) ?? []
            found += inGroup.filter { filter.matches($0, groupName: groupNames[group.id], names: names, scale: scale, locale: locale) }
        }
        let matched = Set(found.map(\.id))
        found += kept.filter { !matched.contains($0.id) }
        show(newestFirst(found))
    }

    /// Newest first, and of expenses with the same date the one added last first, as in every other list. When one
    /// was added is only looked up for the dates that repeat among those shown.
    private func newestFirst(_ found: [Expense]) -> [Expense] {
        let byDate = found.sorted { $0.date > $1.date }
        guard let last = byDate.prefix(limit).last else { return [] }
        let repeated = Dictionary(grouping: byDate.prefix { $0.date >= last.date }, by: \.date).values.filter { $0.count > 1 }
        let added = (try? services.expenses.dateAdded(ids: Set(repeated.joined().map(\.id)))) ?? [:]
        return byDate.enumerated().sorted { lhs, rhs in
            let left = lhs.element, right = rhs.element
            if left.date != right.date { return left.date > right.date }
            let leftAdded = added[left.id] ?? .distantPast, rightAdded = added[right.id] ?? .distantPast
            return leftAdded != rightAdded ? leftAdded > rightAdded : lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Shows as many of the expenses found as the limit allows, newest first.
    private func show(_ found: [Expense]) {
        expenses = Array(found.prefix(limit))
        hasMoreExpenses = found.count > limit
        let names = peopleByID.mapValues(\.name)
        rowSummaries = Dictionary(expenses.map {
            ($0.id, ExpenseRowSummary(expense: $0, currentPerson: me?.id, names: names))
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Everyone in the group the expense is in, for the color of who paid.
    func memberIDs(of expense: Expense) -> [PersonID] {
        expense.groupID.flatMap { membersByGroup[$0] } ?? []
    }

    /// The Default Currency picked in Settings.
    private var chosenCurrency: String? {
        defaults.string(forKey: Preferences.Key.defaultCurrency)?.uppercased()
    }

    /// The currency "over 50" means when the question names none: the one picked in Settings, else your region's when
    /// a group of yours uses it, else the one most of your groups use.
    private func amountCurrency(among groups: [SplitGroup]) -> String {
        if let chosenCurrency { return chosenCurrency }
        let own = locale.currency?.identifier
        let counts = Dictionary(groups.map { ($0.currencyCode.uppercased(), 1) }, uniquingKeysWith: +)
        if let own, counts[own] != nil { return own }
        let common = counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        return common ?? own ?? "USD"
    }

    private func clearResults() {
        people = []
        groups = []
        expenses = []
        rowSummaries = [:]
        textMatches = []
        hasMoreNames = false
        hasMoreExpenses = false
        hasSearched = false
    }
}
