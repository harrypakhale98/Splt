import Foundation

/// A parsed `splt://` address.
///
/// Supported forms: `splt://group/<uuid>`, `splt://friend/<uuid>`, `splt://expense/<uuid>`, `splt://settle/<friend uuid>`,
/// `splt://add-expense`, `splt://activity`, `splt://friends`, `splt://payment/<uuid>`, `splt://wrap-up/<trip uuid>`,
/// `splt://invite?name=<name>&id=<uuid>`,
/// `splt://join?share=<iCloud invite link>&as=<person uuid>` and `splt://reply?d=<balance reply>`.
/// Two links on the web open Splt too: an invite, `https://join.splt-app.com/#<invite>`, and a reply,
/// `https://splt-app.com/b/#r.<reply>`.
enum DeepLink: Hashable, Sendable {
    static let scheme = "splt"

    case group(UUID)
    case friend(UUID)
    /// Opens an expense over Activity, from a notification about a friend's change.
    case expense(UUID)
    /// Opens a friend with the settle up sheet ready.
    case settle(UUID)
    case addExpense
    /// Opens the Activity tab.
    case activity
    /// Opens the Friends tab, where the Your Balance widget's total is.
    case friends
    /// Opens a payment from To Split in the expense form, from a notification or Siri.
    case payment(UUID)
    /// Opens a trip's Wrap Up sheet over To Split, from the widget or the trip's notification.
    case wrapUp(UUID)
    case invite(FriendInvite)
    /// Joins a group as the person the invite was made for.
    case join(JoinInvite)
    /// A `splt://join` link that can't be read. It says so instead of doing nothing.
    case brokenJoin
    /// An expense or a payment a friend sent back from a balance link, still packed. It is read in the
    /// review sheet, so a broken one says so there instead of doing nothing.
    case reply(String)

    /// Splt's own website. A reply link there, `https://splt-app.com/b/#r.<reply>`, opens in Splt
    /// when it's installed, through the site's apple-app-site-association file.
    static let webHosts: Set<String> = ["splt-app.com", "www.splt-app.com"]

    init?(url: URL) {
        if let packed = Self.webReply(url) {
            self = .reply(packed)
            return
        }
        if url.scheme?.lowercased() == "https", let invite = JoinInvite(url: url) {
            self = .join(invite)
            return
        }
        guard url.scheme?.lowercased() == Self.scheme else { return nil }
        var parts = [url.host(percentEncoded: false)].compactMap { $0 }.filter { !$0.isEmpty }
        parts += url.pathComponents.filter { $0 != "/" }
        guard let head = parts.first?.lowercased() else { return nil }
        switch (head, parts.count) {
        case ("add-expense", 1):
            self = .addExpense
        case ("group", 2):
            guard let id = UUID(uuidString: parts[1]) else { return nil }
            self = .group(id)
        case ("friend", 2):
            guard let id = UUID(uuidString: parts[1]) else { return nil }
            self = .friend(id)
        case ("expense", 2):
            guard let id = UUID(uuidString: parts[1]) else { return nil }
            self = .expense(id)
        case ("settle", 2):
            guard let id = UUID(uuidString: parts[1]) else { return nil }
            self = .settle(id)
        case ("activity", 1):
            self = .activity
        case ("friends", 1):
            self = .friends
        case ("payment", 2):
            guard let id = UUID(uuidString: parts[1]) else { return nil }
            self = .payment(id)
        case ("wrap-up", 2):
            guard let id = UUID(uuidString: parts[1]) else { return nil }
            self = .wrapUp(id)
        case ("invite", 1):
            guard let invite = FriendInvite(url: url) else { return nil }
            self = .invite(invite)
        case ("join", _):
            self = JoinInvite(url: url).map(DeepLink.join) ?? .brokenJoin
        case ("reply", 1):
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let packed = items.first(where: { $0.name == "d" })?.value, !packed.isEmpty,
                  packed.count <= BalanceReply.maxFragmentLength
            else { return nil }
            self = .reply(packed)
        default:
            return nil
        }
    }

    /// The link to a screen, or nil for one that has none.
    init?(_ route: Route) {
        switch route {
        case .group(let id): self = .group(id)
        case .friend(let id): self = .friend(id)
        case .expense(let id): self = .expense(id)
        case .recurringExpenses, .groupActivity, .spending: return nil
        }
    }

    /// The page that shows a link on Splt's website when the app can't read it, or nil for a link anywhere else.
    /// The page says what is wrong, and it can read an invite from a newer version, whose Join button then
    /// opens this one.
    static func webPage(for url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https", let host = url.host(percentEncoded: false)?.lowercased() else { return nil }
        let isInvite = host == BalanceLink.invitePageURL.host()
        guard isInvite || webHosts.contains(host),
              var page = URLComponents(url: isInvite ? BalanceLink.pageURL : url, resolvingAgainstBaseURL: false)
        else { return nil }
        // iOS hands a reply's address to Splt, so without its reply it can't come straight back here
        let fragment = url.fragment(percentEncoded: false)
        page.fragment = fragment?.hasPrefix(BalanceLink.replyPrefix) == true ? nil : fragment
        return page.url
    }

    /// The reply in a balance page link, or nil for any other link. A balance link itself stays in the
    /// browser, so a friend with the app still sees the page.
    private static func webReply(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", let host = url.host(percentEncoded: false)?.lowercased(),
              webHosts.contains(host), url.path(percentEncoded: false) == "/b/",
              let fragment = url.fragment(percentEncoded: false), fragment.hasPrefix(BalanceLink.replyPrefix)
        else { return nil }
        let packed = String(fragment.dropFirst(BalanceLink.replyPrefix.count))
        guard !packed.isEmpty, packed.count <= BalanceReply.maxFragmentLength else { return nil }
        return packed
    }

    var url: URL {
        switch self {
        case .group(let id): URL(string: "\(Self.scheme)://group/\(id.uuidString)")!
        case .friend(let id): URL(string: "\(Self.scheme)://friend/\(id.uuidString)")!
        case .expense(let id): URL(string: "\(Self.scheme)://expense/\(id.uuidString)")!
        case .settle(let id): URL(string: "\(Self.scheme)://settle/\(id.uuidString)")!
        case .addExpense: URL(string: "\(Self.scheme)://add-expense")!
        case .activity: URL(string: "\(Self.scheme)://activity")!
        case .friends: URL(string: "\(Self.scheme)://friends")!
        case .payment(let id): URL(string: "\(Self.scheme)://payment/\(id.uuidString)")!
        case .wrapUp(let id): URL(string: "\(Self.scheme)://wrap-up/\(id.uuidString)")!
        case .invite(let invite): invite.url
        case .join(let invite): invite.url
        case .brokenJoin: URL(string: "\(Self.scheme)://join")!
        case .reply(let packed): Self.replyURL(packed)
        }
    }

    /// Built from parts, since the packed reply arrives from someone else and may hold any character.
    private static func replyURL(_ packed: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "reply"
        components.queryItems = [URLQueryItem(name: "d", value: packed)]
        return components.url ?? URL(string: "\(scheme)://reply")!
    }
}
