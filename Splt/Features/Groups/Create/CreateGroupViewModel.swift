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
    private(set) var friends: [Person] = []
    /// You, when you are already set up, so your own disc can lead the member list.
    private(set) var me: Person?

    @ObservationIgnored private let groups: any GroupRepository
    @ObservationIgnored private let people: any PersonRepository
    @ObservationIgnored private var symbolWasChosen = false
    /// The group this form made. A second tap on Create hands it back and stores nothing.
    @ObservationIgnored private var createdID: GroupID?
    /// The calendar the date pickers show, which says what day a picked date is.
    @ObservationIgnored private let calendar: Calendar

    var hasCreated: Bool { createdID != nil }

    init(
        services: DataServices,
        defaultCurrencyCode: String,
        today: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) {
        groups = services.groups
        people = services.people
        currencyCode = defaultCurrencyCode
        self.calendar = calendar
        let start = calendar.startOfDay(for: today)
        tripStart = start
        tripEnd = calendar.date(byAdding: .day, value: 6, to: start) ?? start
        friends = (try? people.friends()) ?? []
        me = try? people.me()
    }

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canCreate: Bool {
        !trimmedName.isEmpty && (template != .trip || tripEnd >= tripStart)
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

    /// Adds a person by name. Returns false for a blank name or one that is already on the list.
    @discardableResult
    func addMember(named rawName: String, contactHint: String? = nil) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !containsName(trimmed) else { return false }
        // the same name as a friend is that friend, as in group settings
        if let friend = friends.first(where: { Self.sameName($0.name, trimmed) }) {
            members.append(MemberDraft(person: friend))
        } else {
            members.append(MemberDraft(name: trimmed, contactHint: contactHint))
        }
        return true
    }

    /// Friends a half-typed name could mean, for the rows under the name field. Someone already on
    /// the list stays in, ticked, so "ruc" never looks like nobody.
    func friendSuggestions(for query: String) -> [Person] {
        FriendMatcher.matches(for: query, in: friends)
    }

    /// Return in the name field. A name friends match adds the first of them not yet on the list,
    /// so a half-typed "ruc" is Ruchita, never a new person called Ruc. When everyone it matches is
    /// already on the list it adds nobody. A name no friend matches is a new person.
    @discardableResult
    func addTypedMember(_ query: String) -> Bool {
        let matches = friendSuggestions(for: query)
        guard !matches.isEmpty else { return addMember(named: query) }
        guard let friend = matches.first(where: { !isSelected($0) }) else { return false }
        members.append(MemberDraft(person: friend))
        return true
    }

    /// Whether the rows under the name field offer the typed name as a new person: only when friends
    /// match it, since otherwise Return already does that, and none of them has that whole name.
    func offersNewPerson(for query: String) -> Bool {
        let matches = friendSuggestions(for: query)
        return !matches.isEmpty && !matches.contains { FriendMatcher.isWholeName(query, of: $0) }
            && !containsName(query.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func addContacts(_ drafts: [MemberDraft]) {
        for draft in drafts {
            addMember(named: draft.name, contactHint: draft.contactHint)
        }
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
    func create() throws -> GroupID {
        if let createdID { return createdID }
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
