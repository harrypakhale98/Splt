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
    @ObservationIgnored var conflictNotes = SyncConflictNotes()
    private(set) var people: [PersonID: Person] = [:]
    private(set) var groupNames: [GroupID: String] = [:]
    /// Groups people made that you and the friend are both in, newest first.
    private(set) var sharedGroups: [SplitGroup] = []
    private(set) var didLoad = false

    @ObservationIgnored private let services: DataServices
    @ObservationIgnored private var observer: ContainerChangeObserver?
    @ObservationIgnored private var refreshScheduled = false
    /// Your net in each expense, kept once a row has asked, so a redraw doesn't split every expense again.
    @ObservationIgnored private var nets: [ExpenseID: Money?] = [:]

    /// "November 2026", "Today" or "Sat, Nov 14".
    func timelineTitle(_ section: ExpenseSection, now: Date = Date(), locale: Locale = .current) -> String {
        ExpenseSectioning.title(
            for: section, grouping: timelineGrouping, tripStart: nil, now: now, calendar: .current, locale: locale
        )
    }

    init(friendID: PersonID, services: DataServices) {
        self.friendID = friendID
        self.services = services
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
            groupNames = byID.mapValues(SettleLeg.displayName(of:))
            if let me {
                let pair: Set<PersonID> = [me.id, friendID]
                sharedGroups = allGroups.filter { $0.kind != .friend && !$0.isArchived && pair.isSubset(of: $0.memberIDs) }
            } else {
                sharedGroups = []
            }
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
        for group in groups where pair.isSubset(of: group.memberIDs) {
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

    var groupNamesOwedToYou: [String] {
        var seen = Set<String>()
        return legs.filter { !$0.youOwe }.map(\.groupName).filter { seen.insert($0).inserted }
    }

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

    /// Who paid for an expense, in words: one name, or the first two.
    /// Who paid, for after "Paid by": you first and in lowercase, then up to one other person.
    func payerText(for expense: Expense) -> String {
        let payers = expense.payers.keys.sorted { ($0 == me?.id ? 0 : 1, $0) < ($1 == me?.id ? 0 : 1, $1) }
        let names = payers.map { $0 == me?.id ? String(localized: "you") : name(of: $0) }
        return ListFormatter.localizedString(byJoining: Array(names.prefix(2)))
    }

    func name(of id: PersonID) -> String {
        if id == me?.id { return String(localized: "You") }
        return people[id]?.name ?? String(localized: "Someone")
    }

    // MARK: Changes

    /// The group a new expense with this friend goes into.
    func expenseGroup() -> GroupID? {
        do {
            return try DirectGroupResolver.group(with: friendID, services: services)
        } catch {
            errorMessage = SettleErrorMessage.text(for: error)
            return nil
        }
    }

    func rename(to name: String) {
        let trimmed = name.tidied
        guard var friend, !trimmed.isEmpty, trimmed != friend.name else { return }
        friend.name = trimmed
        perform { try services.people.update(friend) }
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
