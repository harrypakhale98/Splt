import Foundation
import SpltCore

/// What a balance link carries: one group's balances at one moment, for a friend without the app.
///
/// It holds names, colors and amounts only. People are short indexes into `members`, so no id,
/// contact detail or iCloud identifier ever leaves the device. The one exception is an invite link: it
/// adds the group's iCloud invite, and for each person it invites who was added by name and isn't on
/// Splt yet, the id this phone gave that name, so whoever joins can take the name over. That id is
/// random. Nobody on Splt has their id in a link, invited or not: theirs is made from their iCloud
/// user and is the same in every group, so it could tie one person across links. They need none,
/// because the group knows them when they join.
///
/// The web page at `website/b/` reads the same layout, so a change here needs a new `version` and a
/// matching change there. A new optional key keeps the version, because both sides already skip keys
/// they don't know.
///
/// The JSON keys, all short to keep links short:
/// - `v` version, `n` group name, `d` trip days `[start, end]` as `yyyy-MM-dd` (optional)
/// - `c` currencies `[[code, minor unit digits]]`, the group's own first
/// - `m` members `[name, color index, paid, 1 if they left]`. What they paid is in the currency the group
///   screen leads with and never below zero, and only sizes the strip.
/// - `x` who pays whom `[from, to, minor units, currency index]`
/// - `e` recent expenses, newest first (optional): `[title, yyyy-MM-dd, currency index, total,
///   [[payer, paid]], [[person, share]]]`
/// - `s` the member who shared it, or -1, and `t` the snapshot time in seconds since 1970
/// - `j` an invite (optional): `[iCloud invite link, the invited member, that member's id]`. The id is
///   all zeros (`Join.noID`) unless the member was added by name and isn't on Splt yet.
/// - `k` an invite for anyone, with everyone still waiting to join (optional): `[iCloud invite link,
///   [[member, id]]]`, with the same rule for each id. The list is empty, `[iCloud invite link, []]`, when
///   nobody is waiting: whoever opens it joins as someone new, with no name to pick.
/// - `r` a reply code (optional): a random string the sharing phone remembers, so the page can offer
///   to send an expense, a payment or item picks back. See `BalanceReply`. It carries no id either.
/// - `i` the items of expenses split by item (optional): `[[expense, [[name, amount, [person]]]]]`, where
///   expense is a place in `e`, the items keep the receipt's order and the people are who the split puts
///   on each item. With a reply code, the page lets someone in the expense pick the items they had,
///   starting from the ones they're on, as Pick Your Items does in the app.
/// - `a` the members who use Splt (optional): they pick their own items in the app, so the page sends
///   them there instead of offering picks the app would refuse.
struct BalanceSnapshot: Equatable, Sendable {
    static let version = 1
    /// The most recent expenses a link carries. The page reads at most this many, and the oldest are
    /// dropped first when the link would be too long.
    static let expenseLimit = 50
    /// The most items a receipt carries, the most the page reads.
    static let itemLimit = 100
    static let nameLimit = 40
    static let titleLimit = 60
    /// The most UTF-16 units a text may have for each character it may have, here and in a reply. One character
    /// can carry thousands of combining marks.
    static let unitsPerCharacter = 20

    struct Currency: Equatable, Sendable {
        var code: String
        var digits: Int
    }

    struct Member: Equatable, Sendable {
        var name: String
        /// A hue from `PersonPalette`.
        var colorIndex: Int
        /// What they paid less what they got back, which sizes the strip and is shown nowhere: in the group's
        /// own currency, or its biggest one when that has no spending, as on the group's screen. Never below zero.
        var paid: Int64
        /// Someone who left the group but still has money in it.
        var hasLeft = false
        /// Someone who has joined the group with iCloud, or may have where this phone cannot tell, and so
        /// picks their own items in the app.
        var usesSplt = false
    }

    struct Transfer: Equatable, Sendable {
        var from: Int
        var to: Int
        var amount: Int64
        var currency: Int = 0
    }

    struct Part: Equatable, Sendable {
        var person: Int
        var amount: Int64
    }

    /// An invite for one member who hasn't joined yet.
    struct Join: Equatable, Sendable {
        /// The group's iCloud invite, open to anyone with the link.
        var shareURL: URL
        /// The member it is for.
        var person: Int
        /// That member's id, so joining takes over the same person. Only for someone added by name who
        /// isn't on Splt yet. Nil for anyone on Splt, who joins as themselves.
        var personID: UUID?

        /// What a link carries in place of an id it leaves out. The invite page and older versions of
        /// Splt expect an id there, and this one is nobody's.
        static let noID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

        /// The id as a link carries it.
        static func linkText(for id: UUID?) -> String { (id ?? noID).uuidString }

        /// The id a link carries, or nil when it left one out. Throws when it isn't an id at all.
        static func id(fromLinkText text: String) throws -> UUID? {
            guard let id = UUID(uuidString: text) else { throw FormatError.invalid("join") }
            return id == noID ? nil : id
        }

        /// The only id an invite may carry for a person: the random one of a name nobody has joined as.
        static func claimableID(of person: Person?) -> UUID? {
            guard let person, person.isWithoutTheApp else { return nil }
            return person.id.rawValue
        }

        /// iCloud invite links are on icloud.com. Anything else is not one.
        static func isShareURL(_ url: URL) -> Bool {
            guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
            return (host == "icloud.com" || host.hasSuffix(".icloud.com")) && url.absoluteString.count <= 300
        }

        /// The iCloud invite without the group's name, which some versions of iOS put after a "#". Only the
        /// part before it opens the group. A long name would make the link longer than `isShareURL` allows,
        /// here and in older versions of Splt, so it is left off when a link is made and when one is read.
        static func withoutGroupName(_ url: URL) -> URL {
            guard url.fragment != nil, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
            parts.fragment = nil
            return parts.url ?? url
        }
    }

    /// One invite for the whole group chat: each person picks themselves from those still waiting. With
    /// no seats nobody is waiting, and it is for anyone new.
    struct GroupJoin: Equatable, Sendable {
        var shareURL: URL
        var seats: [Seat]
    }

    /// Someone still waiting to join. `personID` follows the rule of `Join.personID`.
    struct Seat: Equatable, Sendable {
        var person: Int
        var personID: UUID?
    }

    /// The items of one expense split by item, in the receipt's order.
    struct Receipt: Equatable, Sendable {
        /// The expense's place in `expenses`.
        var expense: Int
        var items: [Item]
    }

    struct Item: Equatable, Sendable {
        var name: String
        var amount: Int64
        /// Who the split puts on the item, in member numbers.
        var people: [Int] = []
    }

    struct ExpenseLine: Equatable, Sendable {
        var title: String
        var day: String
        var currency: Int
        var total: Int64
        var payers: [Part]
        var shares: [Part]
    }

    var groupName: String
    var tripDays: [String]?
    var currencies: [Currency]
    var members: [Member]
    var transfers: [Transfer]
    /// Nil when the person sharing left recent expenses out.
    var expenses: [ExpenseLine]?
    var sharedBy: Int
    /// Whole seconds, so a decoded snapshot equals the one encoded.
    var createdAt: Date
    /// Set only on an invite link made for one person.
    var join: Join? = nil
    /// Set only on an invite link for anyone, with everyone still waiting to join.
    var groupJoin: GroupJoin? = nil
    /// Set when the friend may send an expense, a payment or item picks back. The sharing phone keeps what it
    /// stands for in `BalanceReplyStore`.
    var replyToken: String? = nil
    /// The items of the expenses split by item. Nil when there are none or expenses are left out.
    var receipts: [Receipt]? = nil

    /// Whether the link invites someone, rather than only showing balances.
    var isInvite: Bool { join != nil || groupJoin != nil }

    /// What a reply code looks like: base64url, long enough that nobody guesses one.
    static func isReplyToken(_ text: String) -> Bool {
        (16...43).contains(text.count) && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

// MARK: Building

extension BalanceSnapshot {
    /// The snapshot of a group as its screen shows it now.
    init(
        group: SplitGroup,
        me: PersonID?,
        people: [PersonID: Person],
        expenses: [Expense],
        balances: GroupBalances?,
        includesExpenses: Bool,
        now: Date,
        calendar: Calendar = .current,
        invite: (shareURL: URL, person: PersonID)? = nil,
        inviteEveryone: (shareURL: URL, people: [PersonID])? = nil,
        replyToken: String? = nil,
        share: GroupShareState = .unknown
    ) {
        let live = expenses.filter { !$0.isDeleted }
        let recent = Self.recent(live, includesExpenses: includesExpenses)
        let debts = balances?.suggestedSettlements ?? []
        let shares = Self.shares(of: recent)
        let listed = recent.filter { shares[$0.id] != nil }
        let order = Self.memberOrder(group: group, debts: debts, recent: recent, shares: shares)
        let index = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let current = Set(group.memberIDs)
        let hues = PersonPalette.indices(for: group.memberIDs)
        let groupCode = group.currencyCode

        let spent = GroupTotals.make(expenses: live, names: [:], leadCurrency: groupCode).first?.byPerson ?? []
        // the page refuses the whole link for an amount below zero or past what its numbers hold
        let paid = Dictionary(spent.map { ($0.personID, min(max($0.paid.minorUnits, 0), Self.largestPageNumber)) }, uniquingKeysWith: +)

        var codes = [groupCode]
        func currency(_ code: String) -> Int {
            if let found = codes.firstIndex(of: code) { return found }
            codes.append(code)
            return codes.count - 1
        }

        let members = order.map { id in
            Member(
                name: Self.clipped(people[id]?.name, limit: Self.nameLimit, fallback: String(localized: "Someone")),
                colorIndex: hues[id] ?? PersonPalette.index(for: id),
                paid: paid[id] ?? 0,
                hasLeft: !current.contains(id),
                // Only a link that takes replies needs it, to send people to the app to pick. Being on Splt is
                // not enough: someone this phone knows has not joined the group cannot open it there, so they
                // pick on the page. The review goes by the same rule (`MemberStatus.picksOnlyInApp`). It still
                // refuses one kind of pick the page offers: theirs on a receipt another member added, which
                // only that member's phone could put into the split (`PickSaving`). Links stay that way by choice.
                usesSplt: replyToken != nil && (id == me || people[id].map { share.status(of: $0).picksOnlyInApp($0) } == true)
            )
        }
        let transfers = debts.compactMap { debt -> Transfer? in
            guard let from = index[debt.debtor], let to = index[debt.creditor] else { return nil }
            return Transfer(from: from, to: to, amount: debt.amount.minorUnits, currency: currency(debt.amount.currencyCode))
        }
        let lines = listed.compactMap { expense -> ExpenseLine? in
            guard let split = shares[expense.id] else { return nil }
            func parts(_ amounts: [PersonID: Money]) -> [Part] {
                amounts.compactMap { id, money in index[id].map { Part(person: $0, amount: money.minorUnits) } }
                    .sorted { $0.person < $1.person }
            }
            return ExpenseLine(
                title: Self.clipped(expense.title, limit: Self.titleLimit, fallback: String(localized: "Expense")),
                day: Self.day(expense.date, calendar: calendar),
                currency: currency(expense.total.currencyCode),
                total: expense.total.minorUnits,
                payers: parts(expense.payers),
                shares: parts(split)
            )
        }

        self.init(
            groupName: Self.clipped(group.name, limit: Self.titleLimit, fallback: String(localized: "Group")),
            tripDays: {
                guard let start = group.tripStart, let end = group.tripEnd else { return nil }
                // the days the trip was saved with, not the moments they were saved at
                let first = TripDay.startOfDay(start, calendar: calendar), last = TripDay.startOfDay(end, calendar: calendar)
                return [Self.day(first, calendar: calendar), Self.day(max(first, last), calendar: calendar)]
            }(),
            currencies: codes.map { Currency(code: $0, digits: SpltCore.Currency.minorUnitExponent(for: $0)) },
            members: members,
            transfers: transfers,
            expenses: includesExpenses ? lines : nil,
            sharedBy: me.flatMap { index[$0] } ?? -1,
            createdAt: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)),
            join: invite.flatMap { invite in
                index[invite.person].map {
                    Join(
                        shareURL: Join.withoutGroupName(invite.shareURL), person: $0,
                        personID: Join.claimableID(of: people[invite.person])
                    )
                }
            },
            groupJoin: inviteEveryone.map { invite in
                let seats = invite.people.compactMap { id in
                    index[id].map { Seat(person: $0, personID: Join.claimableID(of: people[id])) }
                }
                return GroupJoin(shareURL: Join.withoutGroupName(invite.shareURL), seats: seats)
            },
            replyToken: replyToken,
            receipts: includesExpenses ? Self.receipts(of: listed, index: index) : nil
        )
    }

    /// The items of each expense split by item, by its place in the link's list.
    private static func receipts(of listed: [Expense], index: [PersonID: Int]) -> [Receipt]? {
        let found = listed.enumerated().compactMap { place, expense -> Receipt? in
            guard case .itemized(let split) = expense.split, !split.items.isEmpty else { return nil }
            let items = split.items.prefix(itemLimit).map { item in
                Item(
                    name: clipped(item.name, limit: titleLimit, fallback: String(localized: "Item")),
                    amount: item.amount.minorUnits,
                    people: item.assignees.compactMap { index[$0] }.sorted()
                )
            }
            return Receipt(expense: place, items: Array(items))
        }
        return found.isEmpty ? nil : found
    }

    /// The expenses a link lists, in its order, with the ids of each one's items. The sharing phone
    /// keeps these next to the reply code, so a pick sent back by number finds the right items.
    static func listedExpenses(_ expenses: [Expense], includesExpenses: Bool = true) -> [BalanceReplyStore.Listed] {
        let recent = recent(expenses.filter { !$0.isDeleted }, includesExpenses: includesExpenses)
        let shares = shares(of: recent)
        return recent.filter { shares[$0.id] != nil }.map { expense in
            var items: [UUID] = []
            if case .itemized(let split) = expense.split { items = split.items.prefix(itemLimit).map(\.id) }
            return BalanceReplyStore.Listed(expense: expense.id.rawValue, items: items)
        }
    }

    /// The people a link numbers, in the order it numbers them: the group's members, then anyone in a
    /// suggested payment, then anyone else in a recent expense. A link without expenses numbers a
    /// prefix of the same list, so the order with expenses answers a reply to either.
    static func memberOrder(
        group: SplitGroup, expenses: [Expense], balances: GroupBalances?, includesExpenses: Bool = true
    ) -> [PersonID] {
        let recent = recent(expenses.filter { !$0.isDeleted }, includesExpenses: includesExpenses)
        return memberOrder(
            group: group, debts: balances?.suggestedSettlements ?? [], recent: recent, shares: shares(of: recent)
        )
    }

    private static func recent(_ live: [Expense], includesExpenses: Bool) -> [Expense] {
        includesExpenses ? Array(live.sorted { $0.date > $1.date }.prefix(expenseLimit)) : []
    }

    private static func shares(of recent: [Expense]) -> [ExpenseID: [PersonID: Money]] {
        Dictionary(uniqueKeysWithValues: recent.compactMap { expense in
            (try? expense.shares().shares).map { (expense.id, $0) }
        })
    }

    private static func memberOrder(
        group: SplitGroup, debts: [Debt], recent: [Expense], shares: [ExpenseID: [PersonID: Money]]
    ) -> [PersonID] {
        // Members in the group's order, then anyone who left but still appears.
        var order: [PersonID] = []
        var seen = Set<PersonID>()
        func note(_ id: PersonID) {
            if seen.insert(id).inserted { order.append(id) }
        }
        group.memberIDs.forEach(note)
        debts.forEach { note($0.debtor); note($0.creditor) }
        for expense in recent where shares[expense.id] != nil {
            expense.payers.keys.sorted().forEach(note)
            shares[expense.id]?.keys.sorted().forEach(note)
        }
        return order
    }

    /// Trimmed, on one line and no longer than `limit` characters, nor longer in UTF-16 units than a reply takes.
    /// Read the way the page reads it, which turns control characters into spaces and trims U+FEFF too, so
    /// nothing kept here is empty there. Nor is it empty in a reply, where marks that can't be seen are taken
    /// out of a name (`onOneLine`).
    static func clipped(_ text: String?, limit: Int, fallback: String) -> String {
        let flat = (text ?? "").components(separatedBy: .newlines.union(controls)).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        guard !flat.onOneLine.isEmpty else { return fallback }
        let units = limit * unitsPerCharacter
        guard flat.count > limit || flat.utf16.count > units else { return flat }
        let start = String(flat.prefix(limit - 1)).cut(toUnits: units - 1).trimmingCharacters(in: .whitespaces)
        return start.onOneLine.isEmpty ? fallback : start + "…"
    }

    /// `Number.MAX_SAFE_INTEGER`, the largest whole number the page takes.
    private static let largestPageNumber: Int64 = 9_007_199_254_740_991

    private static let controls = CharacterSet(charactersIn: Unicode.Scalar(0x00)!...Unicode.Scalar(0x1F)!)
        .union(CharacterSet(charactersIn: "\u{7F}"))

    /// A calendar day as `yyyy-MM-dd`, read in the sharer's time zone so it never shifts a day. Always a
    /// Gregorian date, which the page reads, even on a phone set to the Buddhist or Japanese calendar.
    static func day(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }
}

// MARK: JSON

extension BalanceSnapshot: Codable {
    private enum Key: String, CodingKey {
        case v, n, d, c, m, x, e, s, t, j, k, r, i, a
    }

    enum FormatError: Error, Equatable {
        case unsupportedVersion(Int)
        case invalid(String)
    }

    func encode(to encoder: any Encoder) throws {
        var root = encoder.container(keyedBy: Key.self)
        try root.encode(Self.version, forKey: .v)
        try root.encode(groupName, forKey: .n)
        try root.encodeIfPresent(tripDays, forKey: .d)
        var currencyList = root.nestedUnkeyedContainer(forKey: .c)
        for currency in currencies {
            var item = currencyList.nestedUnkeyedContainer()
            try item.encode(currency.code)
            try item.encode(currency.digits)
        }
        var memberList = root.nestedUnkeyedContainer(forKey: .m)
        for member in members {
            var item = memberList.nestedUnkeyedContainer()
            try item.encode(member.name)
            try item.encode(member.colorIndex)
            try item.encode(member.paid)
            if member.hasLeft { try item.encode(1) }
        }
        var transferList = root.nestedUnkeyedContainer(forKey: .x)
        for transfer in transfers {
            var item = transferList.nestedUnkeyedContainer()
            try item.encode(transfer.from)
            try item.encode(transfer.to)
            try item.encode(transfer.amount)
            try item.encode(transfer.currency)
        }
        if let expenses {
            var expenseList = root.nestedUnkeyedContainer(forKey: .e)
            for expense in expenses {
                var item = expenseList.nestedUnkeyedContainer()
                try item.encode(expense.title)
                try item.encode(expense.day)
                try item.encode(expense.currency)
                try item.encode(expense.total)
                for parts in [expense.payers, expense.shares] {
                    var partList = item.nestedUnkeyedContainer()
                    for part in parts {
                        var pair = partList.nestedUnkeyedContainer()
                        try pair.encode(part.person)
                        try pair.encode(part.amount)
                    }
                }
            }
        }
        try root.encode(sharedBy, forKey: .s)
        try root.encode(Int64(createdAt.timeIntervalSince1970), forKey: .t)
        if let join {
            var item = root.nestedUnkeyedContainer(forKey: .j)
            try item.encode(join.shareURL.absoluteString)
            try item.encode(join.person)
            try item.encode(Join.linkText(for: join.personID))
        }
        if let groupJoin {
            var item = root.nestedUnkeyedContainer(forKey: .k)
            try item.encode(groupJoin.shareURL.absoluteString)
            var seatList = item.nestedUnkeyedContainer()
            for seat in groupJoin.seats {
                var pair = seatList.nestedUnkeyedContainer()
                try pair.encode(seat.person)
                try pair.encode(Join.linkText(for: seat.personID))
            }
        }
        try root.encodeIfPresent(replyToken, forKey: .r)
        let onSplt = members.indices.filter { members[$0].usesSplt }
        if !onSplt.isEmpty { try root.encode(onSplt, forKey: .a) }
        if let receipts, !receipts.isEmpty {
            var receiptList = root.nestedUnkeyedContainer(forKey: .i)
            for receipt in receipts {
                var entry = receiptList.nestedUnkeyedContainer()
                try entry.encode(receipt.expense)
                var itemList = entry.nestedUnkeyedContainer()
                for item in receipt.items {
                    var pair = itemList.nestedUnkeyedContainer()
                    try pair.encode(item.name)
                    try pair.encode(item.amount)
                    try pair.encode(item.people)
                }
            }
        }
    }

    init(from decoder: any Decoder) throws {
        let root = try decoder.container(keyedBy: Key.self)
        let version = try root.decode(Int.self, forKey: .v)
        guard version == Self.version else { throw FormatError.unsupportedVersion(version) }
        groupName = try root.decode(String.self, forKey: .n)
        tripDays = try root.decodeIfPresent([String].self, forKey: .d)

        currencies = []
        var currencyList = try root.nestedUnkeyedContainer(forKey: .c)
        while !currencyList.isAtEnd {
            var item = try currencyList.nestedUnkeyedContainer()
            currencies.append(Currency(code: try item.decode(String.self), digits: try item.decode(Int.self)))
        }
        members = []
        var memberList = try root.nestedUnkeyedContainer(forKey: .m)
        while !memberList.isAtEnd {
            var item = try memberList.nestedUnkeyedContainer()
            let name = try item.decode(String.self)
            let hue = try item.decode(Int.self)
            let paid = try item.decode(Int64.self)
            var left = 0
            if !item.isAtEnd { left = try item.decode(Int.self) }
            members.append(Member(name: name, colorIndex: hue, paid: paid, hasLeft: left == 1))
        }
        transfers = []
        var transferList = try root.nestedUnkeyedContainer(forKey: .x)
        while !transferList.isAtEnd {
            var item = try transferList.nestedUnkeyedContainer()
            transfers.append(Transfer(
                from: try item.decode(Int.self), to: try item.decode(Int.self),
                amount: try item.decode(Int64.self), currency: try item.decode(Int.self)
            ))
        }
        if root.contains(.e) {
            var lines: [ExpenseLine] = []
            var expenseList = try root.nestedUnkeyedContainer(forKey: .e)
            while !expenseList.isAtEnd {
                var item = try expenseList.nestedUnkeyedContainer()
                let title = try item.decode(String.self)
                let day = try item.decode(String.self)
                let currency = try item.decode(Int.self)
                let total = try item.decode(Int64.self)
                var partLists: [[Part]] = []
                for _ in 0..<2 {
                    var parts: [Part] = []
                    var partList = try item.nestedUnkeyedContainer()
                    while !partList.isAtEnd {
                        var pair = try partList.nestedUnkeyedContainer()
                        parts.append(Part(person: try pair.decode(Int.self), amount: try pair.decode(Int64.self)))
                    }
                    partLists.append(parts)
                }
                lines.append(ExpenseLine(
                    title: title, day: day, currency: currency, total: total,
                    payers: partLists[0], shares: partLists[1]
                ))
            }
            expenses = lines
        } else {
            expenses = nil
        }
        sharedBy = try root.decode(Int.self, forKey: .s)
        createdAt = Date(timeIntervalSince1970: TimeInterval(try root.decode(Int64.self, forKey: .t)))
        if root.contains(.j) {
            var item = try root.nestedUnkeyedContainer(forKey: .j)
            guard let url = URL(string: try item.decode(String.self)) else { throw FormatError.invalid("join") }
            let person = try item.decode(Int.self)
            join = Join(
                shareURL: Join.withoutGroupName(url), person: person,
                personID: try Join.id(fromLinkText: try item.decode(String.self))
            )
        } else {
            join = nil
        }
        if root.contains(.k) {
            var item = try root.nestedUnkeyedContainer(forKey: .k)
            guard let url = URL(string: try item.decode(String.self)) else { throw FormatError.invalid("join") }
            var seats: [Seat] = []
            var seatList = try item.nestedUnkeyedContainer()
            while !seatList.isAtEnd {
                var pair = try seatList.nestedUnkeyedContainer()
                let person = try pair.decode(Int.self)
                seats.append(Seat(person: person, personID: try Join.id(fromLinkText: try pair.decode(String.self))))
            }
            groupJoin = GroupJoin(shareURL: Join.withoutGroupName(url), seats: seats)
        } else {
            groupJoin = nil
        }
        replyToken = try root.decodeIfPresent(String.self, forKey: .r)
        if root.contains(.i) {
            var found: [Receipt] = []
            var receiptList = try root.nestedUnkeyedContainer(forKey: .i)
            while !receiptList.isAtEnd {
                var entry = try receiptList.nestedUnkeyedContainer()
                let expense = try entry.decode(Int.self)
                var items: [Item] = []
                var itemList = try entry.nestedUnkeyedContainer()
                while !itemList.isAtEnd {
                    var pair = try itemList.nestedUnkeyedContainer()
                    items.append(Item(
                        name: try pair.decode(String.self), amount: try pair.decode(Int64.self),
                        people: try pair.decode([Int].self)
                    ))
                }
                found.append(Receipt(expense: expense, items: items))
            }
            receipts = found
        } else {
            receipts = nil
        }
        for index in try root.decodeIfPresent([Int].self, forKey: .a) ?? [] {
            guard members.indices.contains(index) else { throw FormatError.invalid("splt") }
            members[index].usesSplt = true
        }
        try validate()
    }

    /// Every index points at something, so a reader never has to guess.
    func validate() throws {
        let people = members.indices
        guard !currencies.isEmpty, !members.isEmpty else { throw FormatError.invalid("empty") }
        guard sharedBy == -1 || people.contains(sharedBy) else { throw FormatError.invalid("sharer") }
        guard BalanceReply.times.contains(createdAt.timeIntervalSince1970) else { throw FormatError.invalid("time") }
        for transfer in transfers {
            guard people.contains(transfer.from), people.contains(transfer.to),
                  currencies.indices.contains(transfer.currency) else { throw FormatError.invalid("transfer") }
        }
        for expense in expenses ?? [] {
            guard currencies.indices.contains(expense.currency),
                  (expense.payers + expense.shares).allSatisfy({ people.contains($0.person) })
            else { throw FormatError.invalid("expense") }
        }
        if let join {
            guard people.contains(join.person), Join.isShareURL(join.shareURL) else { throw FormatError.invalid("join") }
        }
        if let groupJoin {
            guard Join.isShareURL(groupJoin.shareURL),
                  groupJoin.seats.allSatisfy({ people.contains($0.person) })
            else { throw FormatError.invalid("join") }
        }
        if let replyToken, !Self.isReplyToken(replyToken) { throw FormatError.invalid("reply") }
        if let receipts {
            let listed = (expenses ?? []).indices
            guard Set(receipts.map(\.expense)).count == receipts.count,
                  receipts.allSatisfy({ listed.contains($0.expense) && (1...Self.itemLimit).contains($0.items.count) }),
                  receipts.allSatisfy({ $0.items.allSatisfy { $0.people.allSatisfy(people.contains) } })
            else { throw FormatError.invalid("receipt") }
        }
    }
}

extension Calendar {
    /// The Gregorian calendar in this calendar's time zone, for the `yyyy-MM-dd` days balance links carry.
    var gregorian: Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        return gregorian
    }
}
