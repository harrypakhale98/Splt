import Foundation
import Observation
import SpltCore

/// Shapes the groups store for the Groups tab: search, sections and the quick actions.
@MainActor
@Observable
final class GroupsListViewModel {
    var query = ""
    var errorMessage: String?

    /// Groups other people shared with you. They are left from their settings, never deleted here.
    private(set) var joined: Set<GroupID> = []
    /// Groups you shared with others, as last known here, so archiving one asks first even before
    /// sync has read its share, or all session when Splt opened offline.
    private(set) var sharedByMe: Set<GroupID> = []

    /// Friends who owe you something, and friends you owe, with how much, for the hero at the top.
    private(set) var owedBy: [BalanceParty] = []
    private(set) var owedTo: [BalanceParty] = []

    @ObservationIgnored private let store: GroupsStore
    @ObservationIgnored private let people: any PersonRepository
    @ObservationIgnored private let groups: any GroupRepository
    @ObservationIgnored private let leftGroups: LeftGroupsStore
    @ObservationIgnored private let memberStatus: MemberStatusStore
    @ObservationIgnored private var observer: ContainerChangeObserver?
    @ObservationIgnored private let now: () -> Date

    init(services: DataServices, leftGroups: LeftGroupsStore = LeftGroupsStore()) {
        store = services.groupsStore
        people = services.people
        groups = services.groups
        self.leftGroups = leftGroups
        memberStatus = services.memberStatus
        now = services.environment.now
        refresh()
        // the totals come from the store, which follows every save; the avatars beside them follow too,
        // so a sheet's save or a friend's synced payment moves both together
        observer = ContainerChangeObserver(container: services.container, watching: WatchedRecords.balances) { [weak self] in self?.refreshPeople() }
    }

    func refresh() {
        store.refresh()
        refreshPeople()
    }

    /// Looks people up once per refresh so rows do not query while they scroll.
    private func refreshPeople() {
        let everyone = (try? people.allPeople()) ?? []
        let byID = Dictionary(everyone.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // only the money in the groups listed here, as the totals beside them count it: not the hidden two
        // person groups behind friends, nor groups you left
        let shown = listedIDs
        let parties = ((try? people.friendBalances()) ?? []).compactMap { balance -> BalanceParty? in
            let amounts = balance.byGroup.filter { shown.contains($0.groupID) }.flatMap(\.amounts)
            guard !amounts.isEmpty, let person = byID[balance.friendID] else { return nil }
            return BalanceParty(person: person, amounts: MoneyTotals.sum(amounts))
        }
        owedBy = parties.filter { $0.amounts.contains(where: \.isPositive) }
        owedTo = parties.filter { !$0.amounts.contains(where: \.isPositive) }
    }

    /// Groups people made and you have not left. The hidden two person groups behind friends are not among them.
    private var listed: [GroupSummary] {
        store.summaries.filter { $0.group.kind != .friend && !leftGroups.contains($0.group.id) }
    }

    var hasGroups: Bool { !listed.isEmpty }

    /// What the list shows when it has nothing to list.
    enum EmptyState: Equatable {
        /// iCloud is still bringing this person's groups, as on a new or reinstalled phone. Offering to
        /// create or import now could make a second copy of a group that is on its way.
        case waitingForICloud
        /// Nothing to list. `iCloudNote` says why iCloud couldn't be checked for groups yet, when it
        /// couldn't: offline or in trouble, nothing is on its way, so waiting would never end.
        case noGroups(iCloudNote: String?)
        case noResults
    }

    /// Nil while there is something to list. `fetchingFirstTime` is sync's `isFetchingForTheFirstTime`,
    /// `status` its status now.
    func emptyState(fetchingFirstTime: Bool, status: SyncStatus) -> EmptyState? {
        if !hasGroups {
            guard fetchingFirstTime else { return .noGroups(iCloudNote: nil) }
            if let note = OfflineNote.groupsNotChecked(for: status) { return .noGroups(iCloudNote: note) }
            return .waitingForICloud
        }
        if isSearching && !hasResults { return .noResults }
        return nil
    }
    var isSearching: Bool { !trimmedQuery.isEmpty }
    /// Groups with money still to sort out, and settled ones that are new or just settled.
    var active: [GroupSummary] { matching(listed.filter { !$0.group.isArchived && !isResting($0) }) }
    /// Groups you are square in where nothing has happened for a while. They sit below the rest.
    var settled: [GroupSummary] { matching(listed.filter { !$0.group.isArchived && isResting($0) }) }
    var archived: [GroupSummary] { matching(listed.filter(\.group.isArchived)) }
    var hasResults: Bool { !active.isEmpty || !settled.isEmpty || !archived.isEmpty }
    /// Settled groups fold away under their header while others are still open, as settled friends do.
    var foldsSettled: Bool { !settled.isEmpty && !isSearching && !active.isEmpty }

    /// How long a settled group stays among the others. A group you just made has nothing in it
    /// yet, and one you just settled is worth seeing settled, so neither moves straight away.
    static let settledGrace: TimeInterval = 7 * 24 * 60 * 60

    private func isResting(_ summary: GroupSummary) -> Bool {
        guard summary.isSettled, let last = summary.lastEntryDate else { return false }
        return now().timeIntervalSince(last) > Self.settledGrace
    }

    /// What you owe and are owed across the groups, whatever the search says. Archived groups count:
    /// putting a group away does not settle it, and the Friends tab counts the same money. A group that
    /// does not simplify debts counts pair by pair, as its own screen does.
    var totals: BalanceTotals {
        BalanceTotals(amounts: listed.flatMap(\.settlingAmounts))
    }

    func archive(_ id: GroupID) {
        perform { try groups.setArchived(true, id: id) }
    }

    /// True when other people have the group, so archiving it, which puts it away for them too, asks first.
    func asksBeforeArchiving(_ id: GroupID) -> Bool {
        GroupArchiving.asksFirst(share: memberStatus.share(for: id), sharedWithMe: joined.contains(id), sharedByMe: sharedByMe.contains(id))
    }

    func restore(_ id: GroupID) {
        perform { try groups.setArchived(false, id: id) }
    }

    /// Finds out which groups are someone else's. Call it again when the groups change.
    func loadSharing(using sharing: any GroupSharing) async {
        joined = await sharing.groupsSharedWithMe()
        sharedByMe = await sharing.groupsSharedByMe()
    }

    /// Every listed group, so the screen can ask about sharing again when one comes or goes.
    var listedIDs: Set<GroupID> { Set(listed.map(\.group.id)) }

    func canDelete(_ id: GroupID) -> Bool {
        !joined.contains(id)
    }

    /// Returns true once the group is gone.
    @discardableResult
    func delete(_ id: GroupID) -> Bool {
        guard canDelete(id) else { return false }
        return perform { try groups.delete(id: id) }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matching(_ summaries: [GroupSummary]) -> [GroupSummary] {
        guard isSearching else { return summaries }
        let words = NameSearch.words(in: query)
        return summaries.filter { NameSearch.matches($0.group.name, words) }
    }

    @discardableResult
    private func perform(_ work: () throws -> Void) -> Bool {
        defer { refresh() }
        do {
            try work()
            errorMessage = nil
            return true
        } catch {
            errorMessage = GroupErrorMessage.text(for: error)
            return false
        }
    }
}
