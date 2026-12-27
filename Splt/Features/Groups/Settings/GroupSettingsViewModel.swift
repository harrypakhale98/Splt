import Foundation
import Observation
import SpltCore

/// The state behind the group settings sheet. Text fields, dates and the default split are saved together
/// with `save()`, which the sheet's one button, Done, calls; the cover photo, members, archive, leave and
/// delete act straight away.
@MainActor
@Observable
final class GroupSettingsViewModel {
    struct MemberRow: Identifiable, Equatable {
        var person: Person
        var isMe: Bool
        /// Positive means the person is owed. Empty when square.
        var balance: [Money]
        /// False when the net is zero but debts with single members remain, in a group that does
        /// not simplify debts.
        var isSquare = true
        /// A recurring expense that would keep charging the person, which has to change first.
        var recurringExpense: String?

        var id: PersonID { person.id }
        var canRemove: Bool { !isMe && balance.isEmpty && isSquare && recurringExpense == nil }
    }

    /// Being off the member list doesn't take the group from someone's phone. Only its iCloud share does.
    struct KeptAccess: Equatable {
        let name: String
        /// False when this phone can't tell whether they joined, so the alert only says they may have it.
        let isCertain: Bool
        /// Only the person who shared the group can end anyone's access.
        let canManageAccess: Bool

        var title: String {
            isCertain
                ? String(localized: "\(name) Still Has This Group")
                : String(localized: "\(name) May Still Have This Group")
        }

        var message: String {
            guard canManageAccess else {
                return String(localized: "Removing someone here doesn't take the group off their phone. Only the person who shared the group can do that.")
            }
            return isCertain
                ? String(localized: "They can see and change it until you remove them in Manage Access. They could still join again while anyone with the link can join.")
                : String(localized: "If they joined, they can see and change it until you remove them in Manage Access. They could still join again while anyone with the link can join.")
        }
    }

    let groupID: GroupID

    var name = ""
    var currencyCode = ""
    var tripStart = Date()
    var tripEnd = Date()
    var pinsRate = false
    /// The other currency of the pinned rate: one unit of it is worth `rateText` of the group currency.
    var rateCurrencyCode = ""
    var rateText = ""
    var locale: Locale = .current
    var errorMessage: String?
    var blockedMessage: String?
    /// Why you can't leave, shown under its own title.
    var leaveBlockedMessage: String?
    /// How new expenses in the group start out split.
    var splitDraft = DefaultSplitDraft(split: nil, members: [])
    /// The default split as the sheet opened, to tell an edit from what is saved.
    private(set) var savedSplitDraft = DefaultSplitDraft(split: nil, members: [])
    private(set) var isChangingCover = false

    private(set) var group: SplitGroup?
    private(set) var symbol = ""
    private(set) var memberRows: [MemberRow] = []
    private(set) var friendsToAdd: [Person] = []
    /// Everyone you split with, in the group or not, for the friend picker. Blocked people are left out,
    /// though one who is in the group stays on the member list.
    private(set) var friends: [Person] = []
    /// Never offered, only recognised by their whole name, so typing it doesn't make a second person.
    @ObservationIgnored private var blocked: [Person] = []
    /// Someone just taken off the member list who has, or may have, the group on their phone all the same.
    var keptAccess: KeptAccess?
    private(set) var didLoad = false

    @ObservationIgnored private let groups: any GroupRepository
    @ObservationIgnored private let people: any PersonRepository
    @ObservationIgnored private let expenses: any ExpenseRepository
    @ObservationIgnored private let payments: any PaymentRepository
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let leftGroups: LeftGroupsStore
    @ObservationIgnored private let visibility: FriendVisibilityStore
    /// The Default Currency setting, which a trip's rate starts with.
    @ObservationIgnored private let defaultCurrencyCode: String
    /// Who has the group, as far as this phone can tell. Read live, so a share iCloud reads while the
    /// sheet is open updates the rows.
    @ObservationIgnored private let memberStatus: MemberStatusStore
    /// The calendar the date pickers show, which says what day a picked date is.
    @ObservationIgnored private let calendar: Calendar
    /// The group as the fields were filled from it. Saving writes only what differs from this.
    @ObservationIgnored private var filledFrom: SplitGroup?

    init(
        groupID: GroupID,
        services: DataServices,
        leftGroups: LeftGroupsStore = LeftGroupsStore(),
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .autoupdatingCurrent,
        visibility: FriendVisibilityStore = FriendVisibilityStore(),
        defaultCurrencyCode: String = DirectGroupResolver.defaultCurrencyCode()
    ) {
        self.groupID = groupID
        self.defaultCurrencyCode = defaultCurrencyCode
        self.leftGroups = leftGroups
        self.visibility = visibility
        self.calendar = calendar
        groups = services.groups
        people = services.people
        expenses = services.expenses
        payments = services.payments
        memberStatus = services.memberStatus
        self.now = now
        load()
    }

    private func load() {
        do {
            guard let loaded = try groups.group(id: groupID) else {
                didLoad = true
                return
            }
            group = loaded
            filledFrom = loaded
            name = loaded.name
            symbol = loaded.symbol
            currencyCode = loaded.currencyCode
            // noon on the saved day, so the pickers show the day the trip was saved with here too
            tripStart = loaded.tripStart.map { TripDay.noon($0, calendar: calendar) } ?? now()
            tripEnd = (loaded.tripEnd ?? loaded.tripStart).map { TripDay.noon($0, calendar: calendar) } ?? tripStart
            // a trip without dates shows today, which isn't an edit until it is changed
            if loaded.tripStart == nil { filledFrom?.tripStart = TripDay.stored(tripStart, calendar: calendar) }
            if let pinned = loaded.pinnedRate {
                pinsRate = true
                rateCurrencyCode = pinned.from == loaded.currencyCode ? pinned.to : pinned.from
                rateText = RateInput.string(pinned.rate, locale: locale)
            } else {
                rateCurrencyCode = suggestedRateCurrency(excluding: loaded.currencyCode)
            }
            splitDraft = DefaultSplitDraft(split: loaded.defaultSplit, members: loaded.memberIDs, locale: locale)
            savedSplitDraft = splitDraft
            try reloadMembers()
        } catch {
            errorMessage = GroupErrorMessage.text(for: error)
        }
        didLoad = true
    }

    /// Re-reads members and their balances after a change.
    private func reloadMembers() throws {
        guard let current = try groups.group(id: groupID) else { return }
        group = current
        splitDraft.setMembers(current.memberIDs)
        savedSplitDraft.setMembers(current.memberIDs)
        let me = try people.me()?.id
        let balances = try groups.balances(for: groupID)
        memberRows = try people.people(ids: current.memberIDs).map { person in
            MemberRow(
                person: person, isMe: person.id == me, balance: balances.net(for: person.id),
                isSquare: balances.isSquare(person.id),
                recurringExpense: try groups.recurringExpenseTitle(involving: person.id, in: groupID)
            )
        }
        let members = Set(current.memberIDs)
        let blockedIDs = visibility.ids(in: .blocked)
        let everyone = try people.friends()
        friends = everyone.filter { !blockedIDs.contains($0.id) }
        blocked = everyone.filter { blockedIDs.contains($0.id) }
        friendsToAdd = friends.filter { !members.contains($0.id) }
    }

    private func suggestedRateCurrency(excluding code: String) -> String {
        guard defaultCurrencyCode == code else { return defaultCurrencyCode }
        return code == "USD" ? "EUR" : "USD"
    }

    // MARK: Fields

    var isTrip: Bool { group?.kind == .trip }

    /// Your one-to-one expenses with a friend. It is always the two of you, called after the other person,
    /// so nobody is added or removed and it has no name to type.
    var isDirect: Bool { group?.kind == .friend }

    /// What the group is called: its name, or for a one-to-one group the other person's.
    var title: String {
        guard let group else { return "" }
        let members = Dictionary(memberRows.map { ($0.id, $0.person) }, uniquingKeysWith: { first, _ in first })
        return DirectGroupName.title(of: group, me: myRow?.id, people: members)
    }

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var rate: Decimal? {
        RateInput.parse(rateText, locale: locale)
    }

    var canSave: Bool {
        guard !trimmedName.isEmpty else { return false }
        // a saved split that stopped adding up can stay as it is, but an edited one has to work
        if hasSplitEdits, !splitDraft.isValid(locale: locale) { return false }
        if isTrip, tripEnd < tripStart { return false }
        if isTrip, pinsRate, rate == nil || rateCurrencyCode == currencyCode { return false }
        return true
    }

    /// True when a field was changed here, so the sheet isn't swiped away with the edit lost. Like `save()`, it
    /// compares with what the fields were filled from: a name that synced in since isn't an edit.
    var hasFieldEdits: Bool {
        guard self.group != nil, let group = filledFrom else { return false }
        if trimmedName != group.name || symbol != group.symbol || currencyCode.uppercased() != group.currencyCode {
            return true
        }
        if hasSplitEdits { return true }
        guard isTrip else { return false }
        if let start = group.tripStart, !isSameDay(start, tripStart) { return true }
        // a trip with no end shows its start there
        if let end = group.tripEnd ?? group.tripStart, !isSameDay(end, tripEnd) { return true }
        return rateEdited(since: group)
    }

    /// Whether the pinned rate fields differ from the rate `group` has.
    private func rateEdited(since group: SplitGroup) -> Bool {
        if pinsRate != (group.pinnedRate != nil) { return true }
        if let pinned = group.pinnedRate, pinsRate {
            let other = pinned.from == group.currencyCode ? pinned.to : pinned.from
            return other != rateCurrencyCode || rate != pinned.rate
        }
        return false
    }

    func chooseSymbol(_ value: String) {
        symbol = value
    }

    var hasSplitEdits: Bool { splitDraft != savedSplitDraft }

    // MARK: Cover photo

    /// A friend group is hidden behind a person, so it never has a cover.
    var canHaveCover: Bool { group != nil && !isDirect }

    var coverFileName: String? { group?.shownCoverFileName }

    func setCover(_ photo: Data) async {
        isChangingCover = true
        defer { isChangingCover = false }
        do {
            try await groups.setCover(photo, for: groupID)
            try reloadMembers()
        } catch is UnreadablePhotoError {
            errorMessage = String(localized: "That photo couldn't be read. Try another one.")
        } catch {
            errorMessage = GroupErrorMessage.text(for: error)
        }
    }

    func removeCover() {
        perform { try groups.removeCover(for: groupID) }
    }

    func tripStartChanged() {
        if tripEnd < tripStart { tripEnd = tripStart }
    }

    /// Whether a saved trip date and a picked one are the same day, whichever way the saved one was stored.
    private func isSameDay(_ saved: Date, _ picked: Date) -> Bool {
        TripDay.normalized(saved, calendar: calendar) == TripDay.stored(picked, calendar: calendar)
    }

    /// False once the group is gone, as when another phone deleted it while the sheet was open. There is nothing
    /// left to save onto, so the sheet then says so and can be closed, instead of holding on to the edits.
    func checkGroupExists() -> Bool {
        do {
            guard try groups.group(id: groupID) == nil else { return true }
            group = nil
            return false
        } catch {
            // it couldn't be read, which says nothing about the group; saving reports it
            return true
        }
    }

    /// Saves the name, symbol, currency, trip dates, pinned rate and default split. Writes nothing when none of
    /// them was changed here.
    func save() throws {
        guard let opened = filledFrom, canSave else { return }
        // only the fields changed here go onto the group as it is now, so whatever synced in while the
        // sheet was open, like archiving, Simplify Debts or another member's new dates, is kept
        let current = try groups.group(id: groupID) ?? opened
        var edited = current
        let code = currencyCode.uppercased()
        if trimmedName != opened.name { edited.name = trimmedName }
        if symbol != opened.symbol { edited.symbol = symbol }
        // the currency and its pinned rate only make sense together, and so do the two trip days,
        // so an edit to either half saves both as this sheet shows them
        let currencyEdited = code != opened.currencyCode || (isTrip && rateEdited(since: opened))
        if currencyEdited { edited.currencyCode = code }
        if isTrip {
            let startEdited = opened.tripStart.map { !isSameDay($0, tripStart) } ?? true
            let endEdited = (opened.tripEnd ?? opened.tripStart).map { !isSameDay($0, tripEnd) } ?? true
            if startEdited || endEdited {
                edited.tripStart = TripDay.stored(tripStart, calendar: calendar)
                edited.tripEnd = TripDay.stored(tripEnd, calendar: calendar)
            }
            if currencyEdited {
                edited.pinnedRate = pinsRate ? rate.map { PinnedRate(from: rateCurrencyCode, to: code, rate: $0) } : nil
            }
        }
        // a write stamps the whole group as changed now, which beats another member's rename or new person that
        // hasn't arrived here yet, so Done with nothing changed must not write
        if edited != current { try groups.update(edited) }
        // what the sheet shows now is the new starting point: a second save then only writes what changes after
        // this one, and leaves alone what synced in, which the sheet doesn't show
        var shown = opened
        shown.name = trimmedName
        shown.symbol = symbol
        shown.currencyCode = code
        if isTrip {
            shown.tripStart = TripDay.stored(tripStart, calendar: calendar)
            shown.tripEnd = TripDay.stored(tripEnd, calendar: calendar)
            shown.pinnedRate = pinsRate ? rate.map { PinnedRate(from: rateCurrencyCode, to: code, rate: $0) } : nil
        }
        filledFrom = shown
        if hasSplitEdits {
            try groups.setDefaultSplit(splitDraft.split(locale: locale), for: groupID)
            savedSplitDraft = splitDraft
        }
        invalidateExports()
        group = try groups.group(id: groupID) ?? edited
    }

    // MARK: Members

    func removalBlock(for row: MemberRow) -> String? {
        guard !row.balance.isEmpty else {
            let name = row.person.name
            if !row.isSquare {
                return String(localized: "\(name) still has debts with other members. Settle up before removing them.")
            }
            return row.recurringExpense.map {
                String(localized: "\(name) is part of the recurring expense “\($0)”. Change or delete it before removing them.")
            }
        }
        let amounts = row.balance.map { MoneyFormatting.magnitudeString($0, locale: locale) }.joined(separator: ", ")
        let name = row.person.name
        return row.balance.contains { $0.minorUnits > 0 }
            ? String(localized: "\(name) is owed \(amounts) in this group. Settle up before removing them.")
            : String(localized: "\(name) owes \(amounts) in this group. Settle up before removing them.")
    }

    /// Removes the person if they are square, otherwise explains why not. Someone who keeps the group on
    /// their phone is said to, in `keptAccess`.
    func remove(_ row: MemberRow) {
        guard !row.isMe, !isDirect else { return }
        if let reason = removalBlock(for: row) {
            blockedMessage = reason
            return
        }
        // worked out first: once they are off the list there is nobody to ask about
        let kept = accessKept(by: row)
        if perform({ try groups.removeMember(row.person.id, from: groupID) }) { keptAccess = kept }
    }

    /// Nil when they never had the group: it isn't shared, they were only added by name, or this phone
    /// knows they haven't joined.
    private func accessKept(by row: MemberRow) -> KeptAccess? {
        let isCertain: Bool
        switch status(of: row) {
        case .notOnSplt, .notJoinedYet: return nil
        case .joined: isCertain = true
        // changes of their own say they had it once, not that they have it now
        case .unknown: isCertain = false
        }
        let isMine: Bool
        switch memberStatus.share(for: groupID) {
        case .notShared: return nil
        case .shared(_, let isOwner, _):
            isMine = isOwner
        case .unknown:
            // the share hasn't been read here yet, but sync may already know whose it is
            guard isSharedByMe || isSharedWithMe == true else { return nil }
            isMine = isSharedByMe
        }
        return KeptAccess(name: row.person.name, isCertain: isCertain, canManageAccess: isMine)
    }

    /// Returns true when someone was added. A contact's number is only kept for a new person: a friend of
    /// the same name can be someone else, and the number decides who gets paid.
    @discardableResult
    func addMember(named rawName: String, contactHint: String? = nil) -> Bool {
        let tidy = rawName.tidied
        guard !tidy.isEmpty, !isDirect else { return false }
        let same = { (person: Person) in FriendMatcher.isWholeName(tidy, of: person) }
        if let member = memberRows.first(where: { same($0.person) }) {
            errorMessage = String(localized: "\(member.person.name) is already in this group.")
            return false
        }
        // the same name as a friend is that friend, as everywhere else people are added, and of several the one
        // Add Friend would take
        if let friend = visibility.preferred(among: friendsToAdd.filter(same)) ?? blockedPerson(named: tidy) {
            return addMember(friend)
        }
        return perform {
            let person = Person(name: tidy, contactHint: contactHint, kind: .placeholder)
            try people.add(person)
            try groups.addMember(person.id, to: groupID)
        }
    }

    /// Friends a half-typed name could mean, for the rows under the name field. Someone already in
    /// the group stays in, ticked, so "ruc" never looks like nobody.
    func friendSuggestions(for query: String) -> [Person] {
        FriendMatcher.matches(for: query, in: visibility.preferredFirst(friends))
    }

    /// Return in the name field. A name friends match adds the first of them not yet in the group,
    /// so a half-typed "ruc" is Ruchita, never a new person called Ruc. When everyone it matches is
    /// already in, it says so. A name no friend matches is a new person, unless it is the whole name of
    /// someone blocked, who is then added themselves. Returns true when someone was added.
    @discardableResult
    func addTypedMember(_ query: String) -> Bool {
        let matches = friendSuggestions(for: query)
        // a blocked person's whole name means them, never a friend whose longer name starts the same
        guard let first = matches.first, blockedPerson(named: query) == nil else {
            return addMember(named: query)
        }
        if let friend = matches.first(where: { !isMember($0) }) { return addMember(friend) }
        errorMessage = String(localized: "\(first.name) is already in this group.")
        return false
    }

    /// What is still typed in the name field when Done is tapped, added as Return would. Someone already
    /// in is no reason to stop. False when adding failed, with the reason in `errorMessage`.
    func addLeftoverMember(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // a member's whole name means them, never a friend whose longer name starts the same
        guard !isDirect, !trimmed.isEmpty, !memberRows.contains(where: { FriendMatcher.isWholeName(trimmed, of: $0.person) }) else { return true }
        if blockedPerson(named: trimmed) != nil { return addMember(named: trimmed) }
        let matches = friendSuggestions(for: trimmed)
        if let friend = matches.first(where: { !isMember($0) }) { return addMember(friend) }
        return matches.isEmpty ? addMember(named: trimmed) : true
    }

    /// Whether the rows under the name field offer the typed name as a new person: only when friends
    /// match it, since otherwise Return already does that, and none of them has that whole name.
    func offersNewPerson(for query: String) -> Bool {
        let matches = friendSuggestions(for: query)
        return !matches.isEmpty && !matches.contains { FriendMatcher.isWholeName(query, of: $0) }
            && !memberRows.contains { FriendMatcher.isWholeName(query, of: $0.person) }
            && blockedPerson(named: query) == nil
    }

    /// The blocked person whose whole name this is, unless a friend who isn't blocked has it too.
    private func blockedPerson(named name: String) -> Person? {
        guard !friends.contains(where: { FriendMatcher.isWholeName(name, of: $0) }) else { return nil }
        return blocked.first { FriendMatcher.isWholeName(name, of: $0) }
    }

    @discardableResult
    func addMember(_ person: Person) -> Bool {
        guard !isDirect else { return false }
        return perform { try groups.addMember(person.id, to: groupID) }
    }

    func isMember(_ person: Person) -> Bool {
        memberRows.contains { $0.id == person.id }
    }

    /// Whether a member has the group, by the one rule every member row follows.
    func status(of row: MemberRow) -> MemberStatus {
        memberStatus.status(of: row.person, in: groupID)
    }

    /// Adds a friend from the picker. Removing stays a swipe on the member list, where a
    /// "settle up first" message can be seen; the picker sits over it and would hide that alert.
    func addFriend(_ person: Person) {
        guard !isMember(person) else { return }
        addMember(person)
    }

    // MARK: Group actions

    var myRow: MemberRow? { memberRows.first(where: \.isMe) }

    /// Set by `loadSharing`.
    private(set) var isSharedByMe = false
    /// True when someone else shared the group with you. Nil until `loadSharing` has answered.
    private(set) var isSharedWithMe: Bool?

    /// You leave a group you joined. One of your own stays in your iCloud, so leaving it would
    /// only hide it on this device.
    var canLeave: Bool { isSharedWithMe == true }
    /// You delete a group of your own. Deleting one you joined would only leave it, without the
    /// settle up check and with you still on the others' member list.
    var canDelete: Bool { isSharedWithMe == false }

    /// Leaving needs the group to be someone else's and you to be square. A group you joined can
    /// always be left in the end, since it cannot be deleted from here: also when its owner already
    /// took you off the member list, or when you are the last one in it.
    var leaveBlock: String? {
        if isSharedByMe {
            return String(localized: "You shared this group, so you can't leave it. Stop sharing in Manage Access to keep it just for you, or delete it to remove it for everyone.")
        }
        if !canLeave {
            return String(localized: "You can only leave a group someone else shared with you. Delete this group instead.")
        }
        guard let myRow else { return nil }
        if !myRow.balance.isEmpty {
            let amounts = myRow.balance.map { MoneyFormatting.magnitudeString($0, locale: locale) }.joined(separator: ", ")
            return myRow.balance.contains { $0.minorUnits > 0 }
                ? String(localized: "You're owed \(amounts). Settle up before leaving.")
                : String(localized: "You owe \(amounts). Settle up before leaving.")
        }
        if !myRow.isSquare {
            return String(localized: "You still have debts with other members. Settle up before leaving.")
        }
        if let title = myRow.recurringExpense {
            return String(localized: "You're part of the recurring expense “\(title)”. Change or delete it before leaving.")
        }
        return nil
    }

    /// Finds out whose group this is, which decides between leaving and deleting.
    func loadSharing(using sharing: any GroupSharing) async {
        isSharedWithMe = await sharing.groupsSharedWithMe().contains(groupID)
        isSharedByMe = await sharing.isSharedByMe(groupID: groupID)
    }

    /// Returns true when you left.
    func leave(using sharing: any GroupSharing) async -> Bool {
        await loadSharing(using: sharing)
        guard leaveBlock == nil else {
            leaveBlockedMessage = leaveBlock
            return false
        }
        if let myRow {
            do {
                // first, because sync hides the group once it has left, and the others need to see this
                try groups.removeMember(myRow.person.id, from: groupID)
            } catch {
                errorMessage = GroupErrorMessage.text(for: error)
                return false
            }
        }
        leftGroups.insert(groupID)
        try? await sharing.leave(groupID: groupID)
        return true
    }

    /// True when other people have the group, so archiving it, which puts it away for them too, asks first.
    var asksBeforeArchiving: Bool {
        GroupArchiving.asksFirst(
            share: memberStatus.share(for: groupID), sharedWithMe: isSharedWithMe == true, sharedByMe: isSharedByMe
        )
    }

    func toggleArchived() {
        guard let group else { return }
        perform { try groups.setArchived(!group.isArchived, id: groupID) }
    }

    /// Returns true when the group was deleted.
    func delete() -> Bool {
        if canLeave {
            errorMessage = String(localized: "You joined this group, so you can't delete it. Leave it instead.")
            return false
        }
        do {
            try groups.delete(id: groupID)
            return true
        } catch {
            errorMessage = GroupErrorMessage.text(for: error)
            return false
        }
    }

    // MARK: Export

    private(set) var exportStates: [GroupExportKind: GroupExportState] = [:]
    /// Expenses from a newer version of Splt that the last export left out, because this version can't
    /// read them. The Share rows say so, as the group screen does for its balances.
    private(set) var exportLeftOut = 0
    /// Where export files are written. Tests point it somewhere else.
    @ObservationIgnored var exportDirectory = GroupExportFile.defaultDirectory

    func exportState(_ kind: GroupExportKind) -> GroupExportState {
        exportStates[kind] ?? .idle
    }

    func report() throws -> GroupReport {
        guard var group = try groups.group(id: groupID) else { throw DataError.notFound("group \(groupID)") }
        if isDirect { group.name = title }
        let everyone = Dictionary(try people.allPeople().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return GroupReport(
            group: group,
            people: everyone,
            expenses: try expenses.expenses(in: groupID, includeDeleted: false),
            payments: try payments.payments(in: groupID),
            balances: try groups.balances(for: groupID),
            exportedAt: now()
        )
    }

    /// Builds one export when asked. The data is read here and the file is drawn and written off the
    /// main actor. The state shows progress, the finished file or why it failed.
    func prepareExport(_ kind: GroupExportKind) async {
        if exportState(kind) == .preparing { return }
        exportStates[kind] = .preparing
        // every format reads the expenses this version can read, so all of them leave out the same ones
        let stored = (try? expenses.storedCount(in: groupID)) ?? 0
        let readable = (try? expenses.expenses(in: groupID).count) ?? stored
        exportLeftOut = max(0, stored - readable)
        do {
            let url = try await exportJob(kind).run()
            exportStates[kind] = .ready(url)
        } catch {
            exportStates[kind] = .failed(GroupErrorMessage.exportText(for: error))
        }
    }

    private func exportJob(_ kind: GroupExportKind) throws -> GroupExportJob {
        let content: GroupExportJob.Content
        let name: String
        if let format = kind.format {
            content = .data(try groups.export(group: groupID, format: format))
            name = isDirect ? title : try groups.group(id: groupID)?.name ?? ""
        } else {
            let report = try report()
            content = .pdf(report, locale)
            name = report.groupName
        }
        return GroupExportJob(content: content, groupName: name, fileExtension: kind.fileExtension, directory: exportDirectory)
    }

    /// Shared files no longer match once the group changes.
    private func invalidateExports() {
        exportStates = [:]
    }

    @discardableResult
    private func perform(_ work: () throws -> Void) -> Bool {
        do {
            try work()
            invalidateExports()
            try reloadMembers()
            return true
        } catch {
            errorMessage = GroupErrorMessage.text(for: error)
            return false
        }
    }
}
