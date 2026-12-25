import Foundation
import SpltCore

/// An invite to a group: the group's iCloud invite and, for an invite made for one person who isn't on
/// Splt yet, who that is and their name, so joining takes over that person instead of adding a second one.
/// An invite for the whole group chat has no person: whoever opens it picks themselves. Neither has an
/// invite for someone already on Splt. No link carries their id (`BalanceSnapshot.Join.noID` stands in
/// for it), and the group knows them when they join. The group chat's invite can have nobody waiting,
/// and then it is simply for anyone new.
///
/// It arrives two ways. The invite page's Join button opens
/// `splt://join?share=<iCloud link>&as=<id>&name=<name>`, with `as` and `name` only for one person.
/// Someone who installed Splt first pastes that same `splt://join` link, which the invite page copies for
/// them. A copy of the page's own link, from before, still works: it carries the same after its `#`.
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
                  let share = items.first(where: { $0.name == "share" })?.value.flatMap(URL.init(string:)),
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

    /// The first invite in pasted text, which is often the whole message with the link at the end.
    init?(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let invite = JoinInvite(url: url) {
            self = invite
            return
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        for match in detector.matches(in: trimmed, range: range) {
            if let url = match.url, let invite = JoinInvite(url: url) {
                self = invite
                return
            }
        }
        return nil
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

    private static func isInvitePage(_ url: URL) -> Bool {
        let page = BalanceLink.pageURL
        return url.scheme?.lowercased() == "https"
            && url.host()?.lowercased() == page.host()?.lowercased()
            && url.path().hasPrefix(page.path())
    }
}
