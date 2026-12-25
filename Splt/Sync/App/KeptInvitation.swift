import Foundation
import SpltCore

/// An invite link that could not be read or joined for a reason that can pass: no network, or nobody
/// signed in to iCloud. It is kept on this device so the person can try again without finding the link.
/// It is never joined from here: trying again reads it and asks them first, as opening it did.
struct KeptInvitation: Codable, Equatable, Sendable {
    var shareURL: URL
    /// The person the invite was made for, or nil when whoever joins picks.
    var person: UUID?
    /// False for an invitation that came with nobody to become.
    var asksWho = true

    init(shareURL: URL, claim: JoinAs?) {
        self.shareURL = shareURL
        switch claim {
        case .person(let id)?: person = id.rawValue
        case .askWho?: person = nil
        case nil: asksWho = false
        }
    }

    var claim: JoinAs? {
        if let person { return .person(PersonID(rawValue: person)) }
        return asksWho ? .askWho : nil
    }
}

/// Where the kept invite lives between launches. One at a time: a newer one replaces it. It is let go a
/// week after the person last opened it or asked to try it again, so an invite they have forgotten does
/// not ask them to join out of nowhere.
struct KeptInvitationStore {
    static let lifetime: TimeInterval = 7 * 24 * 60 * 60

    private struct Stored: Codable {
        var invitation: KeptInvitation
        var keptAt: Date
    }

    private static let key = "sync.keptInvitation"
    private let defaults: UserDefaults
    private let now: () -> Date

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
    }

    var invitation: KeptInvitation? { stored?.invitation }

    /// The kept invite, unless its week is over. A date more than an hour ahead is out of date too: the
    /// clock was moved back, and there is no telling how long it has been.
    private var stored: Stored? {
        guard let data = defaults.data(forKey: Self.key) else { return nil }
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data),
              (-3600..<Self.lifetime).contains(now().timeIntervalSince(stored.keptAt))
        else {
            clear()
            return nil
        }
        return stored
    }

    /// `byItself` when the app looked at the kept invite again without being asked. It keeps the date it
    /// had, or an invite that never works would start a new week with each launch.
    func keep(_ invitation: KeptInvitation, byItself: Bool = false) {
        var keptAt = now()
        if byItself, let stored, stored.invitation.shareURL == invitation.shareURL { keptAt = stored.keptAt }
        guard let data = try? JSONEncoder().encode(Stored(invitation: invitation, keptAt: keptAt)) else { return }
        defaults.set(data, forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
    }
}
