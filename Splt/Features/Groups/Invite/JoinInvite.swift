import Foundation
import SpltCore

/// An invite to a group: the group's iCloud invite and, for an invite made for one person who isn't on
/// Splt yet, who that is and their name, so joining takes over that person instead of adding a second one.
/// An invite for the whole group chat has no person: whoever opens it picks themselves. Neither has an
/// invite for someone already on Splt. No link carries their id (`BalanceSnapshot.Join.noID` stands in
/// for it), and the group knows them when they join. The group chat's invite can have nobody waiting,
/// and then it is simply for anyone new.
///
/// It arrives three ways. The link itself opens Splt when it's installed (`BalanceLink.invitePageURL`), and
/// carries the invite after its `#`. Without Splt it shows the invite page, whose Join button opens
/// `splt://join?share=<iCloud link>&as=<id>&name=<name>`, with `as` and `name` only for one person.
/// And someone who installed Splt first pastes one: that same `splt://join` link, which the invite page
/// copies for them, the link they were sent, or a plain iCloud link.
struct JoinInvite: Hashable, Sendable {
    var shareURL: URL
    /// Who the invite was made for, or nil when the person joining picks themselves.
    var personID: PersonID?
    /// The name the group knows that person by, which someone who never chose a name takes.
    var name: String?

    init(shareURL: URL, personID: PersonID?, name: String? = nil) {
        self.shareURL = shareURL
        self.personID = personID
        self.name = name.flatMap { Self.tidy($0) }
    }

    init?(url: URL) {
        if url.scheme?.lowercased() == DeepLink.scheme {
            guard url.host(percentEncoded: false)?.lowercased() == "join",
                  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  let share = items.first(where: { $0.name == "share" })?.value.flatMap(URL.init(string:))
                      .map(BalanceSnapshot.Join.withoutGroupName),
                  BalanceSnapshot.Join.isShareURL(share)
            else { return nil }
            let person = items.first(where: { $0.name == "as" })?.value
            let read = person.flatMap(UUID.init(uuidString:))
            // a person that doesn't read as an id is a broken link, not an invite for anyone
            guard person == nil || read != nil else { return nil }
            // the id a link carries for someone already on Splt is nobody's
            let id = read == BalanceSnapshot.Join.noID ? nil : read
            self.init(
                shareURL: share, personID: id.map(PersonID.init(rawValue:)),
                name: id == nil ? nil : items.first(where: { $0.name == "name" })?.value
            )
            return
        }
        guard Self.isInvitePage(url), let fragment = url.fragment(percentEncoded: false), !fragment.isEmpty,
              let snapshot = try? BalanceLink.snapshot(fromFragment: fragment)
        else { return nil }
        if let join = snapshot.join {
            self.init(
                shareURL: join.shareURL, personID: join.personID.map(PersonID.init(rawValue:)),
                name: join.personID == nil ? nil : snapshot.members[join.person].name
            )
        } else if let group = snapshot.groupJoin {
            self.init(shareURL: group.shareURL, personID: nil)
        } else {
            return nil
        }
    }

    /// The first invite in pasted text, which is often the whole message with the link at the end. A link has
    /// no spaces in it, so the text is read word by word: what follows the link never ends up in its name.
    init?(text: String) {
        for word in text.split(whereSeparator: \.isWhitespace) {
            // words can run into the link, as in "(https://" or "link:https://"
            for start in word.ranges(of: /(?:https|splt):\/\//.ignoresCase()).map(\.lowerBound) {
                if let invite = Self.invite(startingAt: start, in: word) {
                    self = invite
                    return
                }
                // the iCloud link inside a broken Splt link is part of it, not an invite for anyone
                if word[start...].lowercased().hasPrefix(DeepLink.scheme) { break }
            }
        }
        return nil
    }

    /// The invite whose link starts at `start`. What can follow a link in a sentence is left off it.
    private static func invite(startingAt start: Substring.Index, in word: Substring) -> JoinInvite? {
        let text = word[start...]
        // the packed invite and iCloud's code hold only these characters, so a link ends at the first other one,
        // and never at a "-" inside it
        if let page = text.prefixMatch(of: /https:\/\/[^#]+#[A-Za-z0-9_-]+/.ignoresCase()),
           let invite = URL(string: String(page.output)).flatMap(JoinInvite.init(url:)) {
            return invite
        }
        if let plain = text.prefixMatch(of: /https:\/\/[^\/#]+\/share\/[A-Za-z0-9_-]+/.ignoresCase()),
           let share = URL(string: String(plain.output)), BalanceSnapshot.Join.isShareURL(share) {
            // nothing in it says who it is for, as when iCloud opens it
            return JoinInvite(shareURL: share, personID: nil)
        }
        func read(without punctuation: String) -> JoinInvite? {
            let link = text.trimmingCharacters(in: CharacterSet(charactersIn: punctuation))
            return URL(string: link).flatMap(JoinInvite.init(url:))
        }
        // a name can end in a full stop or a bracket, as "Sam Jr." does, unless something stood before the link too
        if start == word.startIndex, let named = read(without: ",;:?\"<>[]"), named.name != nil { return named }
        return read(without: ",;:?\"<>[]().!'*“”‘’«»…")
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = DeepLink.scheme
        components.host = "join"
        var items = [URLQueryItem(name: "share", value: shareURL.absoluteString)]
        if let personID {
            items.append(URLQueryItem(name: "as", value: personID.rawValue.uuidString))
            if let name { items.append(URLQueryItem(name: "name", value: name)) }
        }
        components.queryItems = items
        return components.url ?? URL(string: "\(DeepLink.scheme)://join")!
    }

    /// Who sync should claim once the group arrives.
    var joinAs: JoinAs {
        personID.map(JoinAs.person) ?? .askWho
    }

    private static func tidy(_ name: String) -> String? {
        let flat = name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !flat.isEmpty else { return nil }
        // cut by length too: one character can carry enough combining marks to stop the app when it's drawn
        let cut = String(flat.prefix(BalanceSnapshot.nameLimit)).cut(toUnits: BalanceSnapshot.nameLimit * 20)
        return cut.isEmpty ? nil : cut
    }

    /// The invite address, or the balance page, where invites from before it had one point.
    private static func isInvitePage(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
        return host == BalanceLink.invitePageURL.host()
            || DeepLink.webHosts.contains(host) && url.path().hasPrefix(BalanceLink.pageURL.path())
    }
}
