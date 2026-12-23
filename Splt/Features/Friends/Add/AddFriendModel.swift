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
        case yourself
    }

    var name = ""
    var errorMessage: String?

    private(set) var me: Person?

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
    }

    var canAddByName: Bool { !name.tidied.isEmpty }

    // MARK: Adding

    @discardableResult
    func addByName() -> Result? {
        do {
            let result = try add(name: name, contactHint: nil, kind: .placeholder)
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
            } else if let result = try? add(name: contact.name, contactHint: contact.contactHint, kind: .placeholder) {
                results.append(result)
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
                if id == me?.id { throw Failure.yourself }
                if let known = try people.person(id: id) { return addAgain(known) }
            } else if isMyInviteName(invite.name) {
                throw Failure.yourself
            }
            return try add(name: invite.name, contactHint: nil, kind: .placeholder)
        } catch {
            errorMessage = message(for: error)
            return nil
        }
    }

    private func add(name: String, contactHint: String?, kind: PersonKind) throws -> Result {
        let tidy = name.tidied
        guard !tidy.isEmpty else { throw Failure.emptyName }
        let matches = try people.friends().filter { Self.sameName($0.name, tidy) }
        // of two with the same name, the one in the Friends list, then a hidden one, then a blocked one
        if let match = matches.first(where: { visibility.state(of: $0.id) == nil })
            ?? matches.first(where: { visibility.state(of: $0.id) == .hidden }) ?? matches.first {
            return addAgain(match)
        }
        let person = Person(name: tidy, contactHint: contactHint, kind: kind)
        try people.add(person)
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
        case .yourself: String(localized: "That invite is from you.")
        default: String(localized: "Something went wrong. Please try again.")
        }
    }
}
