import Foundation
import Observation
import SpltCore

/// Adds people to your friends: by name, from Contacts, or by accepting an invite.
@MainActor
@Observable
final class AddFriendModel {
    enum Result: Equatable {
        case created(Person)
        /// A friend with that name already exists, so nobody new was added.
        case existing(Person)

        var person: Person {
            switch self {
            case .created(let person), .existing(let person): person
            }
        }
    }

    enum Failure: Error, Equatable {
        case emptyName
        /// An invite this phone sent.
        case ownInvite
        /// Your own name, typed.
        case yourself
        /// Your own name on a contact or on an invite, where there is nothing to type a last name into.
        case sameNameAsYou
    }

    var name = ""
    var errorMessage: String?

    private(set) var me: Person?
    /// Everyone you split with, for the rows under the name field. Blocked people are left out.
    private(set) var friends: [Person] = []
    /// Never offered, only recognised by their whole name, so typing it doesn't make a second person.
    @ObservationIgnored private var blocked: [Person] = []

    /// What invites from this phone called you, which Account keeps in step with your name.
    static let inviteNameKey = "friends.inviteName"

    @ObservationIgnored private let people: any PersonRepository
    @ObservationIgnored private let visibility: FriendVisibilityStore
    /// Tells an invite of your own, opened here, from a friend's.
    @ObservationIgnored private let inviteName: String

    init(services: DataServices, defaults: UserDefaults = .standard) {
        people = services.people
        visibility = FriendVisibilityStore(defaults: defaults)
        let me = try? services.people.me()
        self.me = me
        let saved = defaults.string(forKey: Self.inviteNameKey) ?? ""
        let fallback = me.map(\.name).flatMap { $0 == String(localized: "You") ? nil : $0 } ?? ""
        inviteName = saved.isEmpty ? fallback : saved
        loadFriends()
    }

    private func loadFriends() {
        let blockedIDs = visibility.ids(in: .blocked)
        let everyone = (try? people.friends()) ?? []
        friends = everyone.filter { !blockedIDs.contains($0.id) }
        blocked = everyone.filter { blockedIDs.contains($0.id) }
    }

    var canAddByName: Bool { !name.tidied.isEmpty }

    // MARK: Suggestions

    /// Friends the half-typed name could mean, as in New Group and Group Settings.
    var suggestions: [Person] { FriendMatcher.matches(for: name, in: friends) }

    /// Whether the rows offer the typed name as a new person: only when friends match it, since otherwise
    /// Return already does that, and nobody here has that whole name.
    var offersNewPerson: Bool {
        !suggestions.isEmpty && !(friends + blocked).contains { FriendMatcher.isWholeName(name, of: $0) }
            && !OwnName.matches(name, me: me)
    }

    /// A tap on a suggested friend. They are here already, so nobody is added.
    func choose(_ friend: Person) -> Result {
        name = ""
        return addAgain(friend)
    }

    /// Return in the name field, read as everywhere else people are added: a half-typed "ruc" is Ruchita,
    /// never a new person called Ruc. The rows add someone new by that name.
    func addTyped() -> Result? {
        // a blocked person's whole name means them, never a friend whose longer name starts the same
        if let friend = suggestions.first, !blocked.contains(where: { FriendMatcher.isWholeName(name, of: $0) }) {
            return choose(friend)
        }
        return addByName()
    }

    // MARK: Adding

    /// Adds the typed name, or finds the friend who has exactly that name.
    @discardableResult
    func addByName() -> Result? {
        do {
            let result = try add(name: name, contactHint: nil, kind: .placeholder, isTyped: true)
            name = ""
            return result
        } catch {
            errorMessage = message(for: error)
            return nil
        }
    }

    func add(contacts: [MemberDraft]) -> [Result] {
        var results: [Result] = []
        for contact in contacts {
            if let existing = contact.existingID, let person = try? people.person(id: existing) {
                results.append(addAgain(person))
                continue
            }
            do {
                results.append(try add(name: contact.name, contactHint: contact.contactHint, kind: .placeholder))
            } catch {
                errorMessage = message(for: error)
            }
        }
        return results
    }

    /// Adds the person an invite is from by name, as Add by name does. They show as not on Splt yet
    /// and take the name over when they join a group with you. An older link's id only recognises
    /// someone already here, or you: a person is never made with it, since it may not be the id the
    /// sender ends up with, and a friend made with it could then never be taken over. A link with no id
    /// is yours when it carries the name your own invite does.
    func accept(_ invite: FriendInvite) -> Result? {
        do {
            if let id = invite.personID.map(PersonID.init(rawValue:)) {
                if id == me?.id { throw Failure.ownInvite }
                if let known = try people.person(id: id) { return addAgain(known) }
            } else if isMyInviteName(invite.name) {
                throw Failure.ownInvite
            }
            return try add(name: invite.name, contactHint: nil, kind: .placeholder)
        } catch {
            errorMessage = message(for: error)
            return nil
        }
    }

    private func add(name: String, contactHint: String?, kind: PersonKind, isTyped: Bool = false) throws -> Result {
        let tidy = name.tidied
        guard !tidy.isEmpty else { throw Failure.emptyName }
        let matches = try people.friends().filter { Self.sameName($0.name, tidy) }
        // of two with the same name, the one in the Friends list, then a hidden one, then a blocked one
        if let match = matches.first(where: { visibility.state(of: $0.id) == nil })
            ?? matches.first(where: { visibility.state(of: $0.id) == .hidden }) ?? matches.first {
            return addAgain(match)
        }
        if OwnName.matches(tidy, me: me) { throw isTyped ? Failure.yourself : Failure.sameNameAsYou }
        let person = Person(name: tidy, contactHint: contactHint, kind: kind)
        try people.add(person)
        loadFriends()
        return .created(person)
    }

    /// Someone already here. Adding a hidden friend shows them again. A blocked one stays blocked: that
    /// is only taken back where it says so.
    private func addAgain(_ person: Person) -> Result {
        if visibility.state(of: person.id) == .hidden { visibility.set(nil, for: person.id) }
        return .existing(person)
    }

    /// The name exactly as your own invite gave it, ignoring case and spaces at the ends.
    private func isMyInviteName(_ name: String) -> Bool {
        let mine = inviteName.tidied
        return !mine.isEmpty && mine.caseInsensitiveCompare(name.tidied) == .orderedSame
    }

    private static func sameName(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    private func message(for error: any Error) -> String {
        switch error as? Failure {
        case .emptyName: String(localized: "Enter a name first.")
        case .ownInvite: String(localized: "That invite is from you.")
        case .yourself: String(localized: "That's your own name. For someone else with the same name, add their last name too.")
        case .sameNameAsYou: String(localized: "That's your own name, so nobody was added. If it's someone else, type a name that tells you apart.")
        default: String(localized: "Something went wrong. Try again.")
        }
    }
}
