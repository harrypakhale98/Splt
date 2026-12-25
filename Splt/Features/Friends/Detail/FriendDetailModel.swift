import Foundation
import Observation
import SpltCore

/// One friend: what is owed in each currency and group, the expenses you share and the payments between you.
@MainActor
@Observable
final class FriendDetailModel {
    struct GroupRow: Identifiable, Equatable {
        var groupID: GroupID
        var name: String
        var amounts: [Money]

        var id: GroupID { groupID }
    }

    let friendID: PersonID
    var errorMessage: String?

    private(set) var friend: Person?
    private(set) var me: Person?
    private(set) var balance: [Money] = []
    /// Expenses from a newer version of Splt in groups you share, which the balance leaves out.
    private(set) var unreadableCount = 0
    private(set) var groupRows: [GroupRow] = []
    private(set) var legs: [SettleLeg] = []
    /// Live expenses that you and the friend both take part in, newest first.
    private(set) var expenses: [Expense] = [] {
        // worked out once per load, not on every redraw of the timeline
        didSet {
            timelineGrouping = ExpenseSectioning.grouping(for: expenses, isTrip: false, calendar: .current)
            timeline = ExpenseSectioning.sections(expenses, grouping: timelineGrouping, calendar: .current)
            nets = [:]
            summaries = [:]
        }
    }
    /// Days when the shared expenses fall within about a month, months otherwise, as in a group.
    private(set) var timelineGrouping: ExpenseGrouping = .month
    /// The shared expenses by day or month, newest first.
    private(set) var timeline: [ExpenseSection] = []
    /// Payments between the two of you, newest first. Undone ones stay in the list.
    private(set) var payments: [Payment] = []
    /// Payments where a change made on this device lost to another device's version, or undid an undo.
    private(set) var paymentNotes: [PaymentID: SyncConflictNotes.Note] = [:]
    @ObservationIgnored var conflictNotes: SyncConflictNotes
    private(set) var people: [PersonID: Person] = [:]
    private(set) var groupNames: [GroupID: String] = [:]
    /// Every group the friend is in, archived ones too, newest first.
    private(set) var friendGroups: [SplitGroup] = []
    /// Whether you hid or blocked them on this phone.
    private(set) var visibility: FriendVisibilityStore.State?
    /// They share nothing with you, so deleting them takes nothing from anyone.
    private(set) var canDelete = false
    private(set) var didLoad = false

    @ObservationIgnored private let services: DataServices
    @ObservationIgnored private let visibilityStore: FriendVisibilityStore
    @ObservationIgnored private let reminders: ReminderScheduler
    /// The reminder cancellation a block or delete started last, so tests can wait for it.
    @ObservationIgnored private(set) var reminderCancellation: Task<Void, Never>?
    @ObservationIgnored private var observer: ContainerChangeObserver?
    @ObservationIgnored private var refreshScheduled = false
    /// Your net in each expense, kept once a row has asked, so a redraw doesn't split every expense again.
    @ObservationIgnored private var nets: [ExpenseID: Money?] = [:]
    /// What each expense's row says, kept the same way.
    @ObservationIgnored private var summaries: [ExpenseID: ExpenseRowSummary] = [:]
    /// Who is in each group, so a payer's color in a row is the one they have there.
    @ObservationIgnored private var membersByGroup: [GroupID: [PersonID]] = [:]

    /// "November 2026", "Today" or "Sat, Nov 14".
    func timelineTitle(_ section: ExpenseSection, now: Date = Date(), locale: Locale = .current) -> String {
        ExpenseSectioning.title(
            for: section, grouping: timelineGrouping, tripStart: nil, tripEnd: nil, now: now, calendar: .current, locale: locale
        )
    }

    init(
        friendID: PersonID, services: DataServices, visibility: FriendVisibilityStore = FriendVisibilityStore(),
        reminders: ReminderScheduler = ReminderScheduler()
    ) {
        self.friendID = friendID
        self.services = services
        self.visibilityStore = visibility
        self.reminders = reminders
        self.conflictNotes = services.conflictNotes
        observer = ContainerChangeObserver(container: services.container, watching: WatchedRecords.balances) { [weak self] in self?.scheduleRefresh() }
        refresh()
    }

    func refresh() {
        do {
            friend = try services.people.person(id: friendID)
            me = try services.people.me()
            people = Dictionary(try services.people.allPeople().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let allGroups = try services.groups.groups(includeArchived: true)
            let byID = Dictionary(allGroups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            groupNames = SettleLeg.displayNames(of: allGroups)
            membersByGroup = byID.mapValues(\.memberIDs)
            friendGroups = allGroups.filter { $0.memberIDs.contains(friendID) }
            visibility = visibilityStore.state(of: friendID)
            let summary = try services.people.friendBalance(with: friendID)
            balance = summary.total
            unreadableCount = try services.people.unreadableExpenseCount(sharedWith: friendID)
            groupRows = summary.byGroup.map {
                GroupRow(groupID: $0.groupID, name: groupNames[$0.groupID] ?? String(localized: "Group"), amounts: $0.amounts)
            }
            legs = me.map { SettleLeg.make(from: summary.byGroup, friend: friendID, me: $0.id, groups: byID) } ?? []
            expenses = try services.expenses.sharedExpenses(with: friendID).filter { !$0.isDeleted }
            payments = try loadPayments(in: allGroups)
            paymentNotes = Dictionary(uniqueKeysWithValues: payments.compactMap { payment in
                conflictNotes.note(for: payment.id).map { (payment.id, $0) }
            })
            // looks through everything stored, so only once nothing on this page rules it out
            canDelete = try friendGroups.isEmpty && expenses.isEmpty && payments.isEmpty && services.people.canDelete(friendID)
        } catch {
            // as on the group screen: a background refresh that fails keeps what is shown, without an alert
            if !didLoad { errorMessage = SettleErrorMessage.text(for: error) }
        }
        didLoad = true
    }

    private func loadPayments(in groups: [SplitGroup]) throws -> [Payment] {
        guard let me else { return [] }
        let pair: Set<PersonID> = [me.id, friendID]
        var found: [Payment] = []
        // every group, not only ones you are both still in: someone who left keeps their payments,
        // and the balance on this screen still counts that group
        for group in groups {
            found += try services.payments.payments(in: group.id, includeDeleted: true)
                .filter { Set([$0.payer, $0.receiver]) == pair }
        }
        return found.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    // MARK: Balance

    /// True only when no group holds a debt between you, as on the Friends tab.
    var isSettled: Bool { groupRows.isEmpty }
    var owedToYou: [Money] { balance.filter(\.isPositive) }

    var settleRequest: SettleRequest? {
        guard let friend, !legs.isEmpty else { return nil }
        return SettleRequest(friendName: friend.name, legs: legs)
    }

    var groupNamesOwedToYou: [String] { SettleLeg.groupNamesForReminder(legs) }

    /// What this friend owes you for one expense (positive), or you owe them (negative), not your net in the
    /// whole expense. Nil when you are not part of it or the balances can't use it.
    func netWithFriend(in expense: Expense) -> Money? {
        if let known = nets[expense.id] { return known }
        let net: Money? = me.flatMap { me in
            guard expense.participants.contains(me.id) else { return nil }
            let ledger = Ledger(expenses: [expense])
            guard ledger.issues.isEmpty else { return nil }
            return ledger.balances(with: me.id)[friendID]?.first ?? .zero(currencyCode: expense.total.currencyCode)
        }
        nets[expense.id] = net
        return net
    }

    /// What the expense's row says, as in the group's list, with what it left between the two of you.
    func rowSummary(for expense: Expense) -> ExpenseRowSummary {
        if let known = summaries[expense.id] { return known }
        let summary = ExpenseRowSummary(
            expense: expense, currentPerson: me?.id, names: people.mapValues(\.name), withFriend: netWithFriend(in: expense)
        )
        summaries[expense.id] = summary
        return summary
    }

    /// Everyone in the group the expense is in, for the color of who paid.
    func memberIDs(of expense: Expense) -> [PersonID] {
        expense.groupID.flatMap { membersByGroup[$0] } ?? []
    }

    func name(of id: PersonID) -> String {
        if id == me?.id { return String(localized: "You") }
        return people[id]?.name ?? String(localized: "Someone")
    }

    // MARK: Changes

    /// The group a new expense with this friend goes into.
    func expenseGroup() -> GroupID? {
        do {
            let group = try DirectGroupResolver.group(with: friendID, services: services)
            // made just now, so the page knows it at once and never offers an older group instead
            if !friendGroups.contains(where: { $0.id == group }) { refresh() }
            return group
        } catch {
            errorMessage = SettleErrorMessage.text(for: error)
            return nil
        }
    }

    /// What the line about not being on Splt offers.
    enum InviteOffer: Equatable {
        /// On Splt already, so there is no line.
        case none
        /// Not on Splt, and nothing to send with iCloud off: the line only says so.
        case unavailable
        /// You share no group yet, so it is for your direct group, made only once Invite is tapped.
        case direct
        /// The groups this person is in, to pick from when there are several. Archived ones only when
        /// there is no other, since that is where what you share is.
        case groups([SplitGroup])

        /// The groups to choose between, empty when a tap goes straight to one.
        var choices: [SplitGroup] {
            if case .groups(let groups) = self, groups.count > 1 { groups } else { [] }
        }

        /// The one group a tap is for, or nil for your direct group.
        var onlyGroup: GroupID? {
            if case .groups(let groups) = self { groups.first?.id } else { nil }
        }
    }

    /// Only for a name nobody has joined as: someone who joined as a name is on Splt, like any other friend.
    /// Asking makes nothing, so it is safe while the page is drawn.
    func inviteOffer(canSend: Bool) -> InviteOffer {
        guard let friend, friend.isWithoutTheApp else { return .none }
        guard canSend else { return .unavailable }
        guard !friendGroups.isEmpty else { return .direct }
        let open = friendGroups.filter { !$0.isArchived }
        return .groups(open.isEmpty ? friendGroups : open)
    }

    /// The invite for this friend, to one of the groups offered, or with none given to your direct group,
    /// which is made now if there isn't one. Nil when that failed, with the reason in `errorMessage`.
    func inviteRequest(for group: GroupID? = nil) -> InviteRequest? {
        guard let friend, let target = group ?? expenseGroup() else { return nil }
        return InviteRequest(groupID: target, invitee: .person(friend))
    }

    // MARK: Hiding, blocking and deleting

    enum VisibilityAction: Hashable, CaseIterable {
        case show, unblock, hide, block
    }

    /// What the menu offers, by what they are now, as on Hidden and Blocked. Never Hide for someone blocked:
    /// it would take the block back.
    var visibilityActions: [VisibilityAction] {
        switch visibility {
        case nil: [.hide, .block]
        case .hidden: [.show, .block]
        case .blocked: [.show, .unblock]
        }
    }

    /// Block is only asked for here: the screen confirms it first.
    func perform(_ action: VisibilityAction) {
        let state: FriendVisibilityStore.State? = switch action {
        case .show: nil
        // out of the Friends list still, until you say otherwise
        case .hide, .unblock: .hidden
        case .block: .blocked
        }
        // the store tells the Friends list, which refreshes by itself
        visibilityStore.set(state, for: friendID)
        visibility = state
        // a reminder that is already scheduled must not arrive for someone you blocked
        if state == .blocked { cancelReminder() }
    }

    /// Returns true when the friend was deleted.
    func delete() -> Bool {
        do {
            try services.people.delete(friendID)
        } catch {
            errorMessage = SettleErrorMessage.text(for: error)
            refresh()
            return false
        }
        if visibility != nil { visibilityStore.set(nil, for: friendID) }
        cancelReminder()
        return true
    }

    private func cancelReminder() {
        reminderCancellation = Task { [reminders, friendID] in await reminders.cancel(for: friendID) }
    }

    func undo(_ payment: Payment) {
        perform { try services.payments.undo(id: payment.id) }
    }

    func restore(_ payment: Payment) {
        perform { try services.payments.restore(id: payment.id) }
    }

    /// What happened to the change made here to a payment, in a sentence.
    func conflictText(for payment: PaymentID) -> String? {
        guard let note = paymentNotes[payment] else { return nil }
        switch note.kind {
        case .replaced:
            return String(localized: "Your change to this payment was replaced by a newer edit.")
        case .revived:
            return String(localized: "This payment was undone on another device, but your change brought it back.")
        case .deletedElsewhere:
            return String(localized: "This payment was undone on another device, so your change wasn't kept.")
        case .claimBlocked:
            return MergeError.sharedRecord(1).message
        }
    }

    func dismissConflictNote(for payment: PaymentID) {
        conflictNotes.dismiss(payment)
        paymentNotes[payment] = nil
    }

    private func perform(_ work: () throws -> Void) {
        do {
            try work()
            errorMessage = nil
        } catch {
            errorMessage = SettleErrorMessage.text(for: error)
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
