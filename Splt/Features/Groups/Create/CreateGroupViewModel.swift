import Foundation
import Observation
import SpltCore

/// The state behind the new group sheet.
@MainActor
@Observable
final class CreateGroupViewModel {
    var name = ""
    private(set) var template: GroupTemplate = .standard
    private(set) var symbol = GroupTemplate.standard.defaultSymbol
    var currencyCode: String
    var tripStart: Date
    var tripEnd: Date
    var simplifiesDebts = true
    private(set) var members: [MemberDraft] = []
    /// Everyone you split with, for the picker and the suggestions. Blocked people are left out.
    private(set) var friends: [Person] = []
    /// Never offered, only recognised by their whole name, so typing it doesn't make a second person.
    @ObservationIgnored private var blocked: [Person] = []
    /// Why nobody was added for the last name typed or contact picked.
    var alreadyAddedMessage: String?
    /// You, when you are already set up, so your own disc can lead the member list.
    private(set) var me: Person?

    @ObservationIgnored private let groups: any GroupRepository
    @ObservationIgnored private let people: any PersonRepository
    @ObservationIgnored private var symbolWasChosen = false
    /// The group this form made. A second tap on Create hands it back and stores nothing.
    @ObservationIgnored private var createdID: GroupID?
    /// The calendar the date pickers show, which says what day a picked date is.
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let startingCurrencyCode: String

    var hasCreated: Bool { createdID != nil }

    init(
        services: DataServices,
        defaultCurrencyCode: String,
        today: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        visibility: FriendVisibilityStore = FriendVisibilityStore()
    ) {
        groups = services.groups
        people = services.people
        currencyCode = defaultCurrencyCode
        startingCurrencyCode = defaultCurrencyCode
        self.calendar = calendar
        let start = calendar.startOfDay(for: today)
        tripStart = start
        tripEnd = calendar.date(byAdding: .day, value: 6, to: start) ?? start
        let blockedIDs = visibility.ids(in: .blocked)
        let everyone = (try? people.friends()) ?? []
        friends = everyone.filter { !blockedIDs.contains($0.id) }
        blocked = everyone.filter { blockedIDs.contains($0.id) }
        me = try? people.me()
    }

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canCreate: Bool {
        !trimmedName.isEmpty && (template != .trip || tripEnd >= tripStart)
    }

    /// Whether closing the sheet would lose something: anything typed, added or changed since it opened,
    /// with `typing` the text still in the name field for members. Nothing once the group is made.
    func hasUnsavedWork(typing: String = "") -> Bool {
        guard !hasCreated else { return false }
        return !trimmedName.isEmpty || !members.isEmpty
            || !typing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || template != .standard || symbol != GroupTemplate.standard.defaultSymbol
            || currencyCode != startingCurrencyCode || !simplifiesDebts
    }

    // MARK: Appearance

    func selectTemplate(_ newValue: GroupTemplate) {
        template = newValue
        applyAutomaticSymbol()
    }

    /// Call when the name changes. A symbol the person picked is never replaced.
    func nameChanged() {
        applyAutomaticSymbol()
    }

    func chooseSymbol(_ newValue: String) {
        symbol = newValue
        symbolWasChosen = true
    }

    /// Keeps the end date from falling before the start date.
    func tripStartChanged() {
        if tripEnd < tripStart { tripEnd = tripStart }
    }

    private func applyAutomaticSymbol() {
        guard !symbolWasChosen else { return }
        symbol = GroupSymbolSuggester.symbol(for: name) ?? template.defaultSymbol
    }

    // MARK: Members

    /// Adds a person by name. Returns false for a blank name, and for someone who is on the list already
    /// with the reason in `alreadyAddedMessage`. You are always on it, so your own name adds nobody.
    @discardableResult
    func addMember(named rawName: String, contactHint: String? = nil) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let listed = members.first(where: { Self.sameName($0.name, trimmed) }) {
            sayAlreadyAdded(listed.name)
            return false
        }
        // the same name as a friend is that friend, as in group settings
        if let friend = friends.first(where: { Self.sameName($0.name, trimmed) }) ?? blockedPerson(named: trimmed) {
            members.append(MemberDraft(person: friend))
        } else if isMe(trimmed) {
            alreadyAddedMessage = String(localized: "You're already in this group.")
            return false
        } else {
            members.append(MemberDraft(name: trimmed, contactHint: contactHint))
        }
        return true
    }

    private func sayAlreadyAdded(_ name: String) {
        alreadyAddedMessage = String(localized: "\(name) is already in this group.")
    }

    /// Your own name, and nobody you split with has it too.
    private func isMe(_ name: String) -> Bool {
        OwnName.matches(name, me: me) && !(friends + blocked).contains { FriendMatcher.isWholeName(name, of: $0) }
    }

    /// Friends a half-typed name could mean, for the rows under the name field. Someone already on
    /// the list stays in, ticked, so "ruc" never looks like nobody.
    func friendSuggestions(for query: String) -> [Person] {
        FriendMatcher.matches(for: query, in: friends)
    }

    /// Return in the name field. A name friends match adds the first of them not yet on the list,
    /// so a half-typed "ruc" is Ruchita, never a new person called Ruc. When everyone it matches is
    /// already on the list it adds nobody and says so. A name no friend matches is a new person, unless it
    /// is the whole name of someone blocked, who is then added themselves.
    @discardableResult
    func addTypedMember(_ query: String) -> Bool {
        let matches = friendSuggestions(for: query)
        // a blocked person's whole name means them, never a friend whose longer name starts the same
        guard let first = matches.first, blockedPerson(named: query) == nil else { return addMember(named: query) }
        guard let friend = matches.first(where: { !isSelected($0) }) else {
            sayAlreadyAdded(first.name)
            return false
        }
        members.append(MemberDraft(person: friend))
        return true
    }

    /// Whether the rows under the name field offer the typed name as a new person: only when friends
    /// match it, since otherwise Return already does that, and none of them has that whole name.
    func offersNewPerson(for query: String) -> Bool {
        let matches = friendSuggestions(for: query)
        return !matches.isEmpty && !matches.contains { FriendMatcher.isWholeName(query, of: $0) }
            && !containsName(query.trimmingCharacters(in: .whitespacesAndNewlines))
            && blockedPerson(named: query) == nil && !isMe(query)
    }

    /// The blocked person whose whole name this is, unless a friend who isn't blocked has it too.
    private func blockedPerson(named name: String) -> Person? {
        guard !friends.contains(where: { FriendMatcher.isWholeName(name, of: $0) }) else { return nil }
        return blocked.first { FriendMatcher.isWholeName(name, of: $0) }
    }

    /// Adds a contact. Returns false, with the reason in `alreadyAddedMessage`, for someone on the list.
    /// Their number stays as it is: the same name can be someone else, and the number decides who gets paid.
    func addContact(_ contact: MemberDraft) -> Bool {
        addMember(named: contact.name, contactHint: contact.contactHint)
    }

    func isSelected(_ person: Person) -> Bool {
        members.contains { $0.existingID == person.id }
    }

    func toggle(_ person: Person) {
        if let index = members.firstIndex(where: { $0.existingID == person.id }) {
            members.remove(at: index)
        } else {
            members.append(MemberDraft(person: person))
        }
    }

    func removeMembers(at offsets: IndexSet) {
        members.remove(atOffsets: offsets)
    }

    private func containsName(_ candidate: String) -> Bool {
        members.contains { Self.sameName($0.name, candidate) }
    }

    private static func sameName(_ lhs: String, _ rhs: String) -> Bool {
        lhs.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    // MARK: Saving

    /// Creates the group with you and the listed people in it. People without the app become placeholders.
    /// `leftoverName` is what is still typed in the name field, added first as Return would. Nobody is
    /// added twice, and someone already listed is no reason to stop.
    func create(leftoverName: String = "") throws -> GroupID {
        if let createdID { return createdID }
        // a whole name that is listed, or yours, means them, never a friend whose longer name starts the same
        if !containsName(leftoverName.trimmingCharacters(in: .whitespacesAndNewlines)), !isMe(leftoverName) {
            addTypedMember(leftoverName)
            alreadyAddedMessage = nil
        }
        let me = try people.me() ?? people.ensureMe(name: String(localized: "You"))
        var memberIDs = [me.id]
        for draft in members {
            let id: PersonID
            if let existing = draft.existingID {
                id = existing
            } else {
                let person = Person(name: draft.name, contactHint: draft.contactHint, kind: .placeholder)
                try people.add(person)
                id = person.id
            }
            if !memberIDs.contains(id) { memberIDs.append(id) }
        }
        let isTrip = template == .trip
        let group = SplitGroup(
            name: trimmedName,
            symbol: symbol,
            currencyCode: currencyCode,
            kind: template.kind,
            memberIDs: memberIDs,
            simplifiesDebts: simplifiesDebts,
            tripStart: isTrip ? TripDay.stored(tripStart, calendar: calendar) : nil,
            tripEnd: isTrip ? TripDay.stored(tripEnd, calendar: calendar) : nil
        )
        try groups.create(group)
        createdID = group.id
        return group.id
    }
}
