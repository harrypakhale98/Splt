import Foundation
import SpltCore

/// What each reply code in a balance link or an invite stands for, kept on the phone that shared the link.
///
/// A link numbers people instead of naming their ids, so a reply means something only next to the
/// list it was numbered from. That list stays here and never leaves the device. It lives in
/// `UserDefaults`, not the synced store, so a reply is checked on the phone that sent the link.
///
/// A code stops being accepted when the group's invite link is closed or someone is taken out of the
/// group: whoever still has a link from before then may be exactly who that was meant for. It covers every
/// link made for the group so far, balance links too, because the same code can be in both. A closed code
/// is remembered as closed, so opening a reply to it can say what happened.
struct BalanceReplyStore {
    struct Entry: Codable, Equatable, Sendable {
        var token: String
        var group: UUID
        /// The people in the link's own order.
        var people: [UUID]
        /// When a link with this code was last made, which the code's lifetime counts from.
        var createdAt: Date
        /// When the code was first given out. Nil for codes made before this was kept.
        var issuedAt: Date? = nil
        /// Replies already added, by `BalanceReply.id(ofFragment:)`.
        var added: [String] = []
        /// The expenses the link listed, in its order. Nil for codes made before links carried items.
        var listed: [Listed]? = nil
        /// True once the group's invite link was closed. Nil until then.
        var isClosed: Bool? = nil

        /// Whether replies to this code are still taken. `lastRemoval` is when someone was last taken out
        /// of the group (`DataServices.lastRemoval`). Sharing the same link again doesn't count: whoever got
        /// it the first time still has it, and this phone may not have heard of the removal yet.
        func isAccepted(afterRemoval lastRemoval: Date?) -> Bool {
            isClosed != true && (issuedAt ?? createdAt) >= lastRemoval ?? .distantPast
        }
    }

    /// One expense a link listed, and its items in the receipt's order, so picks sent back by
    /// number find the same items.
    struct Listed: Codable, Equatable, Sendable {
        var expense: UUID
        var items: [UUID]
    }

    /// How long a link can still be answered.
    static let lifetime: TimeInterval = 180 * 24 * 60 * 60
    static let maxEntries = 200
    /// Replies remembered per link, enough for a long trip.
    static let maxAdded = 500
    private static let key = "balanceLink.replies"

    private let defaults: UserDefaults
    private let now: () -> Date

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
    }

    /// A new reply code.
    static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return BalanceLink.base64URL(Data(bytes))
    }

    /// The code for a link to this group numbered this way. A link shared again unchanged keeps its
    /// code, so opening the share sheet over and over doesn't fill the list. A different list of
    /// expenses gets a new code, since an older link's numbers would point at other items. So does a link
    /// made after the ones before it stopped being accepted: `lastRemoval` is when someone was last taken
    /// out of the group.
    @discardableResult
    func token(
        for group: GroupID, people: [PersonID], listed: [Listed] = [], afterRemoval lastRemoval: Date? = nil
    ) -> String {
        var entries = live()
        let ids = people.map(\.rawValue)
        // the removal may be dated by another phone, whose clock is ahead of this one
        let createdAt = max(now(), lastRemoval ?? .distantPast)
        if let index = entries.firstIndex(where: {
            $0.group == group.rawValue && $0.people == ids && ($0.listed ?? []) == listed
                && $0.isAccepted(afterRemoval: lastRemoval)
        }) {
            entries[index].createdAt = createdAt
            save(entries)
            return entries[index].token
        }
        let token = Self.makeToken()
        entries.append(Entry(
            token: token, group: group.rawValue, people: ids, createdAt: createdAt, issuedAt: createdAt, listed: listed
        ))
        save(entries)
        return token
    }

    /// Stops accepting every code given out for a group so far.
    func close(_ group: GroupID) {
        var entries = live()
        guard entries.contains(where: { $0.group == group.rawValue && $0.isClosed != true }) else { return }
        for index in entries.indices where entries[index].group == group.rawValue { entries[index].isClosed = true }
        save(entries)
    }

    func entry(for token: String) -> Entry? {
        live().first { $0.token == token }
    }

    func wasAdded(_ replyID: String, token: String) -> Bool {
        entry(for: token)?.added.contains(replyID) == true
    }

    func markAdded(_ replyID: String, token: String) {
        var entries = live()
        guard let index = entries.firstIndex(where: { $0.token == token }) else { return }
        guard !entries[index].added.contains(replyID) else { return }
        entries[index].added = Array((entries[index].added + [replyID]).suffix(Self.maxAdded))
        save(entries)
    }

    /// Entries still young enough to answer.
    private func live() -> [Entry] {
        guard let data = defaults.data(forKey: Self.key),
              let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { return [] }
        let oldest = now().addingTimeInterval(-Self.lifetime)
        return entries.filter { $0.createdAt >= oldest }
    }

    private func save(_ entries: [Entry]) {
        let kept = entries.sorted { $0.createdAt < $1.createdAt }.suffix(Self.maxEntries)
        guard let data = try? JSONEncoder().encode(Array(kept)) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
