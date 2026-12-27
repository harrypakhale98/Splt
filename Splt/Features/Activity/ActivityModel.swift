import Foundation
import Observation
import SpltCore

/// Events from the groups you are in, or from one of them, newest first and grouped by day.
@MainActor
@Observable
final class ActivityModel {
    struct DaySection: Identifiable, Equatable {
        var day: Date
        var entries: [ActivityEntry]

        var id: Date { day }
    }

    enum PaymentAction: Equatable, Sendable {
        case undo
        case restore
    }

    var typeFilter: ActivityTypeFilter = .all { didSet { filtersChanged() } }
    var groupFilter: GroupID? { didSet { filtersChanged() } }
    var errorMessage: String?

    private(set) var entries: [ActivityEntry] = []
    private(set) var groups: [GroupID: SplitGroup] = [:]
    private(set) var me: Person?
    private(set) var names: [PersonID: String] = [:]
    private(set) var paymentActions: [UUID: PaymentAction] = [:]
    /// Rows that offer Restore Expense: the newest event about an expense that is deleted now.
    private(set) var restorableExpenses: Set<UUID> = []
    private(set) var didLoad = false

    // Worked out when the entries or the filters change, not on every redraw.
    private(set) var visibleEntries: [ActivityEntry] = []
    private(set) var sections: [DaySection] = []
    /// Every group, for the group filter, even one whose events are older than the loaded page.
    /// Hidden two person groups and groups you left are left out.
    private(set) var filterGroups: [SplitGroup] = []
    private(set) var unreadCount = 0

    /// Whether Add Expense would open a form. Without a group it can only ask for one first.
    var hasGroupToAddTo: Bool {
        let open = groups.values.filter { !$0.isArchived }
        return AddExpenseLauncher.startingGroup(among: Array(open), lastUsed: "", left: leftGroups) != nil
    }

    /// The one group this feed is about, on a group's own Activity screen. It isn't a filter: it can't be
    /// taken off, and it may be a group the filter menu leaves out, such as the one behind a friend.
    @ObservationIgnored private let onlyGroup: GroupID?
    @ObservationIgnored private let services: DataServices
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let leftGroups: LeftGroupsStore
    @ObservationIgnored private var observer: ContainerChangeObserver?
    /// "Today" and "Yesterday" move at midnight.
    @ObservationIgnored private var dayChange: DayChangeObserver?
    @ObservationIgnored private var refreshScheduled = false
    @ObservationIgnored private var sentences: [UUID: String] = [:]
    @ObservationIgnored private var sentenceLocale: Locale?
    @ObservationIgnored private let pageSize: Int
    /// How many entries are asked for. It grows by a page each time the list is scrolled to its end,
    /// or when a filter needs older rows.
    @ObservationIgnored private var limit: Int

    static let pageSize = 300
    /// How many more pages one change may load to find rows a filter matches, so a huge store can't spin.
    private static let fillPages = 20

    init(
        services: DataServices, onlyGroup: GroupID? = nil, calendar: Calendar = .autoupdatingCurrent,
        leftGroups: LeftGroupsStore = LeftGroupsStore(), pageSize: Int = ActivityModel.pageSize
    ) {
        self.services = services
        self.onlyGroup = onlyGroup
        self.calendar = calendar
        self.leftGroups = leftGroups
        self.pageSize = pageSize
        limit = pageSize
        observer = ContainerChangeObserver(container: services.container) { [weak self] in self?.scheduleRefresh() }
        dayChange = DayChangeObserver { [weak self] in self?.scheduleRefresh() }
        refresh()
    }

    func refresh() {
        // keeps what is shown. Only a new filter, or scrolling to the end, reaches for older pages.
        reload(showingAtLeast: didLoad ? visibleEntries.count : pageSize)
    }

    /// A new filter starts again from the first page, so rows an earlier filter loaded don't stay in memory.
    private func filtersChanged() {
        limit = pageSize
        // a group's events come from the store for that group alone, so a quiet group fills in one read
        do {
            entries = try services.activity.entries(in: shownGroup, limit: limit)
            try loadRowActions()
        } catch {
            errorMessage = String(localized: "Something went wrong. Try again.")
        }
        showMatches(atLeast: pageSize)
    }

    private func reload(showingAtLeast wanted: Int) {
        do {
            me = try services.people.me()
            names = Dictionary(
                try services.people.allPeople().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }
            )
            groups = Dictionary(
                try services.groups.groups(includeArchived: true).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
            )
            entries = try services.activity.entries(in: shownGroup, limit: limit)
            try loadRowActions()
        } catch {
            errorMessage = String(localized: "Something went wrong. Try again.")
        }
        sentences = [:]
        filterGroups = groups.values
            .filter { $0.kind != .friend && !leftGroups.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // the whole store, as the tab badge counts it, not just the loaded page
        unreadCount = (try? services.activity.unreadCount()) ?? 0
        if let groupFilter, !filterGroups.contains(where: { $0.id == groupFilter }) {
            // the menu no longer lists this group, so the filter could not be taken off there
            self.groupFilter = nil
        } else {
            showMatches(atLeast: wanted)
        }
        didLoad = true
    }

    /// Loads the next page once the last entry shown is on screen. Older events exist only when
    /// the store returned as many as were asked for.
    func loadMore(after entry: ActivityEntry) {
        guard entry.id == visibleEntries.last?.id, entries.count >= limit else { return }
        limit += pageSize
        // with a filter on, keep going until a new row shows, so the new last row can ask for more
        reload(showingAtLeast: visibleEntries.count + 1)
    }

    // MARK: Showing

    /// The group whose events are read from the store, or nil for all of them.
    private var shownGroup: GroupID? { onlyGroup ?? groupFilter }

    /// True while a filter is on. A quiet group then has no entries at all, which isn't the same as no activity.
    var isFiltering: Bool {
        typeFilter != .all || groupFilter != nil
    }

    /// Shows what the filters match. Rows that never show can't ask for the next page, so with a
    /// filter on, older pages are loaded here until enough rows match or there are no older events.
    private func showMatches(atLeast wanted: Int) {
        rebuildVisible()
        var extraPages = 0
        while isFiltering, visibleEntries.count < wanted, entries.count >= limit, extraPages < Self.fillPages {
            limit += pageSize
            extraPages += 1
            do {
                entries = try services.activity.entries(in: shownGroup, limit: limit)
            } catch {
                errorMessage = String(localized: "Something went wrong. Try again.")
                break
            }
            rebuildVisible()
        }
        guard extraPages > 0 else { return }
        do {
            try loadRowActions()
        } catch {
            errorMessage = String(localized: "Something went wrong. Try again.")
        }
    }

    private func rebuildVisible() {
        visibleEntries = entries.filter { entry in
            typeFilter.includes(entry.event.kind) && (shownGroup == nil || entry.groupID == shownGroup)
        }
        var result: [DaySection] = []
        for entry in visibleEntries {
            let day = calendar.startOfDay(for: entry.createdAt)
            if let last = result.last, last.day == day {
                result[result.count - 1].entries.append(entry)
            } else {
                result.append(DaySection(day: day, entries: [entry]))
            }
        }
        sections = result
    }

    func clearFilters() {
        typeFilter = .all
        groupFilter = nil
    }

    /// The row's sentence, kept until the next refresh so redraws don't rebuild it.
    func text(for entry: ActivityEntry, locale: Locale = .current) -> String {
        if sentenceLocale != locale {
            sentences = [:]
            sentenceLocale = locale
        }
        if let sentence = sentences[entry.id] { return sentence }
        let pairs = groups.filter { $0.value.kind == .friend }.mapValues(\.memberIDs)
        // on a group's own screen every row is about that group
        let groupNames = onlyGroup == nil ? groups.filter { $0.value.kind != .friend }.mapValues(\.name) : [:]
        let sentence = GroupActivityText(
            currentPerson: me?.id, names: names, pairs: pairs, groupNames: groupNames, locale: locale
        ).sentence(for: entry).drawable
        sentences[entry.id] = sentence
        return sentence
    }

    /// The group name to show under a row. Nil for the hidden group behind a friend, and for a reminder, whose
    /// sentence says the group next to its amount.
    func groupName(for entry: ActivityEntry) -> String? {
        guard entry.event.kind != .reminderSent, let id = entry.groupID, let group = groups[id], group.kind != .friend else { return nil }
        return group.name
    }

    func destination(for entry: ActivityEntry) -> Route? {
        ActivityDestination.route(for: entry, me: me?.id, groups: groups)
    }

    /// "Today", "Yesterday" or "Sat, Nov 14", as an expense list's day headings say it.
    func title(for section: DaySection, now: Date = Date(), locale: Locale = .current) -> String {
        ListDates.dayTitle(section.day, now: now, calendar: calendar, locale: locale)
    }

    // MARK: Changes

    func markRead(_ entry: ActivityEntry) {
        guard !entry.isRead else { return }
        perform { try services.activity.markRead(ids: [entry.id]) }
    }

    func markAllRead() {
        perform { try services.activity.markAllRead() }
    }

    /// Brings back the deleted expense the row is about, as Undo on its own screen does. It syncs as an edit.
    func restoreExpense(on entry: ActivityEntry) {
        guard restorableExpenses.contains(entry.id), let expense = expenseID(of: entry) else { return }
        perform { try services.expenses.restore(id: expense) }
    }

    func perform(_ action: PaymentAction, on entry: ActivityEntry) {
        guard paymentActions[entry.id] == action, let payment = paymentID(of: entry) else { return }
        perform {
            switch action {
            case .undo: try services.payments.undo(id: payment)
            case .restore: try services.payments.restore(id: payment)
            }
        }
    }

    // MARK: Helpers

    private func paymentID(of entry: ActivityEntry) -> PaymentID? {
        switch entry.event {
        case .paymentRecorded(let payment), .paymentUndone(let payment): payment.id
        default: nil
        }
    }

    private func expenseID(of entry: ActivityEntry) -> ExpenseID? {
        switch entry.event {
        case .expenseAdded(let expense), .expenseEdited(let expense), .expenseDeleted(let expense), .expenseRestored(let expense):
            expense.id
        default: nil
        }
    }

    private func loadRowActions() throws {
        paymentActions = try loadPaymentActions()
        restorableExpenses = try loadRestorableExpenses()
    }

    /// As with payments, only the newest event about an expense offers Restore, and only while it is deleted.
    /// Never in a group you left or are leaving: the expense would come back where you no longer are.
    private func loadRestorableExpenses() throws -> Set<UUID> {
        var newest: [(entry: UUID, expense: ExpenseID)] = []
        var seen = Set<ExpenseID>()
        for entry in entries {
            guard let id = expenseID(of: entry), seen.insert(id).inserted else { continue }
            newest.append((entry.id, id))
        }
        // only the deleted ones are read: most rows are about an expense that is still there
        let deleted = Set(try services.expenses.deletedExpenses(ids: seen).filter { expense in
            !(expense.groupID.map(leftGroups.contains) ?? false)
        }.map(\.id))
        return Set(newest.filter { deleted.contains($0.expense) }.map(\.entry))
    }

    /// Only the newest event about a payment offers an action, so an old row never contradicts the current state.
    /// Never in a group you left or are leaving, as with expenses.
    private func loadPaymentActions() throws -> [UUID: PaymentAction] {
        // the newest entry for each payment, then every payment in one query rather than one per row
        var newest: [(entry: UUID, payment: PaymentID)] = []
        var seen = Set<PaymentID>()
        for entry in entries {
            guard let id = paymentID(of: entry), seen.insert(id).inserted else { continue }
            newest.append((entry.id, id))
        }
        let found = Dictionary(
            try services.payments.payments(ids: seen).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        var actions: [UUID: PaymentAction] = [:]
        for (entry, id) in newest {
            guard let payment = found[id], !(payment.groupID.map(leftGroups.contains) ?? false) else { continue }
            actions[entry] = payment.isDeleted ? .restore : .undo
        }
        return actions
    }

    private func perform(_ work: () throws -> Void) {
        do {
            try work()
            errorMessage = nil
        } catch {
            errorMessage = String(localized: "Something went wrong. Try again.")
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

/// How many events are unread, for the badge on the Activity tab and on the app icon.
@MainActor
@Observable
final class UnreadActivityStore {
    private(set) var count = 0

    @ObservationIgnored private let activity: any ActivityRepository
    @ObservationIgnored private let iconBadge: AppIconBadge
    @ObservationIgnored private var observer: ContainerChangeObserver?
    @ObservationIgnored private var refreshScheduled = false
    @ObservationIgnored private var sentToIcon: Int?

    init(services: DataServices, iconBadge: AppIconBadge = AppIconBadge()) {
        activity = services.activity
        self.iconBadge = iconBadge
        observer = ContainerChangeObserver(container: services.container) { [weak self] in self?.scheduleRefresh() }
        refresh()
    }

    func refresh() {
        count = (try? activity.unreadCount()) ?? 0
        // the first refresh always goes out, so a number left on the icon from before is corrected at launch
        guard count != sentToIcon else { return }
        sentToIcon = count
        let unread = count
        let iconBadge = iconBadge
        Task { await iconBadge.show(unread: unread) }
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
