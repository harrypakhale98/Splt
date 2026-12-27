import Foundation
import SpltCore

struct OrbitNode: Identifiable, Equatable {
    var id: PersonID
    var name: String
    var isMe: Bool
    /// Someone who left the group but is still in a payment. Only VoiceOver says so here; the list beside the
    /// ring shows it.
    var hasLeft = false

    /// "Maya Chen" becomes "Maya".
    var firstName: String {
        name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? name
    }
}

/// What the middle of the ring says.
struct OrbitCenter: Equatable {
    enum Kind: Equatable {
        case owed
        case owes
        case settled
        /// No profile to measure against, so it shows what is left to pay.
        case toSettle
    }

    var kind: Kind
    /// Who the amount is about: "You", or a name.
    var subject: String
    var subjectIsMe: Bool
    /// Always positive.
    var amount: Money
}

/// The people and payments of one currency, ready for the ring and for the list beside it.
struct OrbitBoard: Equatable {
    /// You first, so you sit at the top of the ring, then everyone else in group order.
    let nodes: [OrbitNode]
    let transfers: [OrbitTransfer]
    let currencyCode: String
    private let nets: [PersonID: Money]
    private let me: PersonID?
    private let settlesPairwise: Bool

    /// `nets` is each person's balance in `currencyCode`, positive when they are owed. `settlesPairwise` is
    /// for a group that does not simplify debts: there the middle counts each person's own debts and shows
    /// the larger side, as the group's hero does, so an even net with debts left is not called settled.
    /// `memberIDs` is who is still in the group, for when a member's profile isn't on this phone yet.
    init(
        members: [Person],
        memberIDs: [PersonID]? = nil,
        me: PersonID?,
        nets: [PersonID: Money],
        debts: [Debt],
        currencyCode: String,
        extraPeople: [PersonID: Person] = [:],
        settlesPairwise: Bool = false
    ) {
        var ordered = members
        if let me, let index = ordered.firstIndex(where: { $0.id == me }), index != 0 {
            ordered.insert(ordered.remove(at: index), at: 0)
        }
        let transfers = debts.filter { $0.amount.currencyCode == currencyCode }.map(OrbitTransfer.init)
        var known = Set(ordered.map(\.id))
        let current = Set(memberIDs ?? ordered.map(\.id))
        for id in transfers.flatMap({ [$0.debtor, $0.creditor] }) where known.insert(id).inserted {
            ordered.append(extraPeople[id] ?? Person(id: id, name: String(localized: "Someone")))
        }
        nodes = ordered.map { OrbitNode(id: $0.id, name: $0.name, isMe: $0.id == me, hasLeft: !current.contains($0.id)) }
        self.transfers = transfers
        self.currencyCode = currencyCode.uppercased()
        self.nets = nets
        self.me = me
        self.settlesPairwise = settlesPairwise
    }

    var people: [PersonID] { nodes.map(\.id) }
    var isSettled: Bool { transfers.isEmpty }

    func node(_ id: PersonID) -> OrbitNode? {
        nodes.first { $0.id == id }
    }

    func name(of id: PersonID) -> String {
        guard let node = node(id) else { return String(localized: "Someone") }
        return node.isMe ? String(localized: "You") : node.name
    }

    func net(of id: PersonID) -> Money {
        nets[id] ?? .zero(currencyCode: currencyCode)
    }

    private func shortName(of id: PersonID) -> String {
        guard let node = node(id) else { return String(localized: "Someone") }
        return node.isMe ? String(localized: "You") : node.firstName
    }

    func center(for focus: OrbitFocus) -> OrbitCenter {
        let zero = Money.zero(currencyCode: currencyCode)
        let subjectID = focus.person ?? me
        guard let subjectID else {
            let total = transfers.reduce(zero) { Money(minorUnits: $0.minorUnits &+ $1.amount.minorUnits, currencyCode: currencyCode) }
            return OrbitCenter(
                kind: total.isZero ? .settled : .toSettle, subject: "", subjectIsMe: false, amount: total
            )
        }
        let owed: Int64
        let owes: Int64
        if settlesPairwise {
            // both ways can hold money at once here, so the larger side shows, as on the group's hero
            owed = transfers.filter { $0.creditor == subjectID }.reduce(0) { $0 &+ $1.amount.minorUnits }
            owes = transfers.filter { $0.debtor == subjectID }.reduce(0) { $0 &+ $1.amount.minorUnits }
        } else {
            let net = net(of: subjectID).minorUnits
            owed = max(net, 0)
            owes = net < 0 ? abs(net) : 0
        }
        // the same amount both ways shows what they are owed, as in `HeroLine.main`
        let leadsWithOwing = owes > owed
        let units = leadsWithOwing ? owes : owed
        let kind: OrbitCenter.Kind = units == 0 ? .settled : (leadsWithOwing ? .owes : .owed)
        return OrbitCenter(
            kind: kind,
            subject: shortName(of: subjectID),
            subjectIsMe: subjectID == me,
            amount: Money(minorUnits: units, currencyCode: currencyCode)
        )
    }

    /// "Sam owes you", "You owe Priya", "Sam owes Priya".
    func sentence(for transfer: OrbitTransfer) -> String {
        let debtor = name(of: transfer.debtor)
        let creditor = name(of: transfer.creditor)
        if transfer.debtor == me { return String(localized: "You owe \(creditor)") }
        if transfer.creditor == me { return String(localized: "\(debtor) owes you") }
        return String(localized: "\(debtor) owes \(creditor)")
    }

    /// The sentence with its amount, for VoiceOver.
    func spoken(_ transfer: OrbitTransfer, locale: Locale = .current) -> String {
        let amount = MoneyFormatting.magnitudeString(transfer.amount, locale: locale)
        return "\(sentence(for: transfer)) \(amount)"
    }

    /// A person on the ring and their balance, for VoiceOver. Someone who left is said to have, in the words of
    /// the Net balances list.
    func spoken(_ node: OrbitNode, locale: Locale = .current) -> String {
        let person = node.isMe ? String(localized: "You") : node.name
        let name = node.hasLeft ? String(localized: "\(person), left the group") : person
        // the same figure the middle shows when the person is focused
        let center = center(for: .person(node.id))
        let amount = MoneyFormatting.magnitudeString(center.amount, locale: locale)
        // "You" takes its own verb: "You, is owed" is not a sentence
        if node.isMe, !node.hasLeft {
            if center.kind == .owed { return String(localized: "You're owed \(amount)") }
            if center.kind == .owes { return String(localized: "You owe \(amount)") }
        }
        switch center.kind {
        case .owed: return String(localized: "\(name), is owed \(amount)")
        case .owes: return String(localized: "\(name), owes \(amount)")
        case .settled, .toSettle: return String(localized: "\(name), settled up")
        }
    }

    /// One description of the whole ring for VoiceOver.
    func summary(locale: Locale = .current) -> String {
        if transfers.isEmpty { return String(localized: "All settled up") }
        let count = transfers.count
        return String(AttributedString(localized: "^[\(count) payment](inflect: true) would settle this group.").characters)
    }
}
