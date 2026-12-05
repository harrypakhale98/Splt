import Foundation
import Observation
import SpltCore

/// Events from the groups you are in, newest first and grouped by day.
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

    var typeFilter: ActivityTypeFilter = .all { didSet { rebuildVisible() } }
    var groupFilter: GroupID? { didSet { rebuildVisible() } }
    var errorMessage: String?

    private(set) var entries: [ActivityEntry] = []
    private(set) var groups: [GroupID: SplitGroup] = [:]
    private(set) var me: Person?
    private(set) var names: [PersonID: String] = [:]
    private(set) var paymentActions: [UUID: PaymentAction] = [:]
    private(set) var didLoad = false

    // Worked out when the entries or the filters change, not on every redraw.
    private(set) var visibleEntries: [ActivityEntry] = []
    private(set) var sections: [DaySection] = []
    /// Groups that have events, for the group filter. Hidden two person groups and groups you left are left out.
    private(set) var filterGroups: [SplitGroup] = []
    private(set) var unreadCount = 0

    /// Whether Add Expense would open a form. Without a group it can only ask for one first.
    var hasGroupToAddTo: Bool {
        let open = groups.values.filter { !$0.isArchived }
        return AddExpenseLauncher.startingGroup(among: Array(open), lastUsed: "", left: leftGroups) != nil
    }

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
    /// How many entries are asked for. It grows by a page each time the list is scrolled to its end.
    @ObservationIgnored private var limit: Int

    static let pageSize = 300

    init(
        services: DataServices, calendar: Calendar = .current, leftGroups: LeftGroupsStore = LeftGroupsStore(),
        pageSize: Int = ActivityModel.pageSize
    ) {
        self.services = services
        self.calendar = calendar
        self.leftGroups = leftGroups
        self.pageSize = pageSize
        limit = pageSize
        observer = ContainerChangeObserver(container: services.container) { [weak self] in self?.scheduleRefresh() }
        dayChange = DayChangeObserver { [weak self] in self?.scheduleRefresh() }
        refresh()
    }

    func refresh() {
        do {
            me = try services.people.me()
            names = Dictionary(
                try services.people.allPeople().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }
            )
            groups = Dictionary(
                try services.groups.groups(includeArchived: true).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
            )
            entries = try services.activity.entries(in: nil, limit: limit)
            paymentActions = try loadPaymentActions()
        } catch {
            errorMessage = String(localized: "Something went wrong. Please try again.")
        }
        sentences = [:]
        filterGroups = Set(entries.compactMap(\.groupID))
            .compactMap { groups[$0] }
            .filter { $0.kind != .friend && !leftGroups.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        unreadCount = entries.filter { !$0.isRead }.count
        if let groupFilter, !filterGroups.contains(where: { $0.id == groupFilter }) {
            // the menu no longer lists this group, so the filter could not be taken off there
            self.groupFilter = nil
        } else {
            rebuildVisible()
        }
        didLoad = true
    }

    /// Loads the next page once the last entry shown is on screen. Older events exist only when
    /// the store returned as many as were asked for.
    func loadMore(after entry: ActivityEntry) {
        guard entry.id == visibleEntries.last?.id, entries.count >= limit else { return }
        limit += pageSize
        refresh()
    }

    // MARK: Showing

    private func rebuildVisible() {
        visibleEntries = entries.filter { entry in
            typeFilter.includes(entry.event.kind) && (groupFilter == nil || entry.groupID == groupFilter)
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

    var isFiltering: Bool { typeFilter != .all || groupFilter != nil }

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
        let sentence = GroupActivityText(currentPerson: me?.id, names: names, locale: locale).sentence(for: entry)
        sentences[entry.id] = sentence
        return sentence
    }

    /// The group name to show under a row. Nil for the hidden group behind a friend.
    func groupName(for entry: ActivityEntry) -> String? {
        guard let id = entry.groupID, let group = groups[id], group.kind != .friend else { return nil }
        return group.name
    }

    /// Who did it, for the avatar on the timeline. Nil when the event has no known actor.
    func actor(for entry: ActivityEntry) -> (id: PersonID, name: String, isMe: Bool)? {
        guard let id = entry.actorID else { return nil }
        let isMe = id == me?.id
        let name = isMe ? (me?.name ?? String(localized: "You")) : names[id] ?? String(localized: "Someone")
        return (id, name, isMe)
    }

    func destination(for entry: ActivityEntry) -> Route? {
        ActivityDestination.route(for: entry, me: me?.id, groups: groups)
    }

    func title(for section: DaySection, now: Date = Date(), locale: Locale = .current) -> String {
        if calendar.isDate(section.day, inSameDayAs: now) { return String(localized: "Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(section.day, inSameDayAs: yesterday) {
            return String(localized: "Yesterday")
        }
        var style = Date.FormatStyle(date: .complete, time: .omitted).locale(locale)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return section.day.formatted(style)
    }

    // MARK: Changes

    func markRead(_ entry: ActivityEntry) {
        guard !entry.isRead else { return }
        perform { try services.activity.markRead(ids: [entry.id]) }
    }

    func markAllRead() {
        perform { try services.activity.markAllRead() }
    }

    func perform(_ action: PaymentAction, on entry: ActivityEntry) {
        guard let payment = paymentID(of: entry) else { return }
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

    /// Only the newest event about a payment offers an action, so an old row never contradicts the current state.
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
            guard let payment = found[id] else { continue }
            actions[entry] = payment.isDeleted ? .restore : .undo
        }
        return actions
    }

    private func perform(_ work: () throws -> Void) {
        do {
            try work()
            errorMessage = nil
        } catch {
            errorMessage = String(localized: "Something went wrong. Please try again.")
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
