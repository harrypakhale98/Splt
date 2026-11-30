import Foundation
import Observation
import SpltCore

/// Reads a reply from a balance link and turns it into the expense, payment or item picks it asks for,
/// with the group's real people, so the review sheet can show it before anything is saved.
@MainActor
@Observable
final class ReplyReviewModel {
    /// One person's part of the proposed expense.
    struct ShareLine: Equatable, Identifiable {
        var person: Person
        var amount: Money
        var id: PersonID { person.id }
    }

    /// What the reply proposes, in the group's own terms.
    struct Proposal: Equatable {
        enum Item: Equatable {
            /// Shares in the group's member order.
            case expense(Expense, payer: Person, shares: [ShareLine])
            case payment(Payment, from: Person, to: Person)
            /// Someone's picks on a receipt, saved as Pick Your Items saves them. `creator` is who
            /// updates the split from everyone's picks, or nil when that is you.
            case picks(Expense, picker: Person, items: [SplitItem], creator: String?)
        }

        var group: SplitGroup
        var author: Person
        /// You on this phone, so lines can say "You" as the rest of the app does.
        var me: PersonID?
        var item: Item
        var sentAt: Date

        var groupName: String { SettleLeg.displayName(of: group) }

        /// A person's name, or "You".
        func name(of person: Person) -> String {
            person.id == me ? String(localized: "You") : person.name
        }
    }

    /// Why a reply can't be added.
    enum Problem: Equatable {
        /// Cut short, or not a reply at all.
        case unreadable
        case newerVersion
        /// Its code isn't one this phone made, or it has expired.
        case otherPhone(groupName: String)
        case groupMissing(groupName: String)
        /// It uses a number the balance link never gave anyone.
        case unknownPerson
        case personMissing(name: String, groupName: String)
        case personLeft(name: String, groupName: String)
        case cannotSplit
        /// The receipt was deleted, or its items changed, after the link was made.
        case receiptChanged(groupName: String)
        /// The person isn't in the expense, so they have nothing to pick, as in the app.
        case notInExpense(name: String)
        /// Picks that name you, or someone on Splt, who pick their own items in the app. Only a friend
        /// without the app picks from a link, so these didn't come from the person they name.
        case picksInApp(name: String, isYou: Bool)
    }

    enum State: Equatable {
        case ready(Proposal)
        /// Already added once, from this same link.
        case alreadyAdded(groupName: String, group: GroupID)
        case problem(Problem)
    }

    private(set) var state: State
    var errorMessage: String?

    private let services: DataServices
    private let store: BalanceReplyStore
    private let replyID: String
    private let token: String?

    init(fragment: String, services: DataServices, store: BalanceReplyStore = BalanceReplyStore(), now: Date = Date()) {
        self.services = services
        self.store = store
        replyID = BalanceReply.id(ofFragment: fragment)
        token = (try? BalanceReply(fragment: fragment))?.token
        state = Self.resolve(fragment: fragment, services: services, store: store, now: now)
    }

    /// Saves what the reply proposes. Returns the group it went into, or nil if saving failed.
    func add() -> GroupID? {
        guard case .ready(let proposal) = state, let token else { return nil }
        do {
            switch proposal.item {
            case .expense(let expense, _, _): try services.expenses.add(expense)
            case .payment(let payment, _, _): try services.payments.record(payment)
            case .picks(let expense, let picker, let items, _):
                try services.claims.setPicks(Set(items.map(\.id)), on: expense.id, for: picker.id)
            }
        } catch {
            errorMessage = String(localized: "It couldn't be saved. Try again.")
            return nil
        }
        store.markAdded(replyID, token: token)
        state = .alreadyAdded(groupName: proposal.groupName, group: proposal.group.id)
        return proposal.group.id
    }

    // MARK: Reading

    private static func resolve(fragment: String, services: DataServices, store: BalanceReplyStore, now: Date) -> State {
        let reply: BalanceReply
        do {
            reply = try BalanceReply(fragment: fragment)
        } catch BalanceReply.FormatError.unsupportedVersion {
            return .problem(.newerVersion)
        } catch {
            return .problem(.unreadable)
        }
        guard let entry = store.entry(for: reply.token) else {
            return .problem(.otherPhone(groupName: reply.groupName))
        }
        guard let group = try? services.groups.group(id: GroupID(rawValue: entry.group)) else {
            return .problem(.groupMissing(groupName: reply.groupName))
        }
        let groupName = SettleLeg.displayName(of: group)
        if store.wasAdded(BalanceReply.id(ofFragment: fragment), token: reply.token) {
            return .alreadyAdded(groupName: groupName, group: group.id)
        }

        // the link's numbers, back to the people they stood for
        guard reply.people.allSatisfy(entry.people.indices.contains) else { return .problem(.unknownPerson) }
        let ids = entry.people.map { PersonID(rawValue: $0) }
        let found = (try? services.people.people(ids: ids)) ?? []
        let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let members = Set(group.memberIDs)
        var people: [Int: Person] = [:]
        for index in reply.people.sorted() {
            guard let person = byID[ids[index]] else {
                let name = reply.names[index] ?? String(localized: "Someone")
                return .problem(.personMissing(name: name, groupName: groupName))
            }
            people[index] = person
        }
        // every number the reply uses was looked up above
        guard let author = people[reply.author] else { return .problem(.unknownPerson) }
        let me = (try? services.people.me())?.id
        let note = String(localized: "Sent by \(author.name) from a balance link")

        switch reply.kind {
        case .expense(let title, _, let payerIndex, let participantIndexes):
            guard let payer = people[payerIndex] else { return .problem(.unknownPerson) }
            let participants = participantIndexes.compactMap { people[$0] }
            if let gone = ([payer] + participants).first(where: { !members.contains($0.id) }) {
                return .problem(.personLeft(name: gone.name, groupName: groupName))
            }
            let expense = Expense(
                groupID: group.id,
                title: BalanceSnapshot.clipped(title, limit: BalanceReply.titleLimit, fallback: String(localized: "Expense")),
                total: reply.money,
                date: reply.date() ?? now,
                paidBy: payer.id,
                split: .equal(participants: Set(participants.map(\.id))),
                note: note
            )
            guard let split = try? expense.shares().shares else { return .problem(.cannotSplit) }
            let order = Dictionary(group.memberIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            let shares = participants
                .compactMap { person in split[person.id].map { ShareLine(person: person, amount: $0) } }
                .sorted { (order[$0.person.id] ?? .max) < (order[$1.person.id] ?? .max) }
            return .ready(Proposal(
                group: group, author: author, me: me,
                item: .expense(expense, payer: payer, shares: shares),
                sentAt: reply.createdAt
            ))
        case .payment(let fromIndex, let toIndex):
            guard let from = people[fromIndex], let to = people[toIndex] else { return .problem(.unknownPerson) }
            let payment = Payment(
                groupID: group.id, payer: from.id, receiver: to.id, amount: reply.money,
                // when they said they paid, never a time still to come
                date: min(reply.createdAt, now), note: note
            )
            return .ready(Proposal(
                group: group, author: author, me: me,
                item: .payment(payment, from: from, to: to),
                sentAt: reply.createdAt
            ))
        case .items(let place, let itemPlaces):
            if !members.contains(author.id) {
                return .problem(.personLeft(name: author.name, groupName: groupName))
            }
            // a link's picks are for friends without the app; anyone on Splt picks in the app, as themselves
            if author.id == me || author.claimedByCloudUserID != nil {
                return .problem(.picksInApp(name: author.name, isYou: author.id == me))
            }
            // the numbers point into the list this phone kept when it made the link
            guard let listed = entry.listed, listed.indices.contains(place),
                  let expense = try? services.expenses.expense(id: ExpenseID(rawValue: listed[place].expense)),
                  !expense.isDeleted, case .itemized(let split) = expense.split,
                  itemPlaces.allSatisfy(listed[place].items.indices.contains)
            else { return .problem(.receiptChanged(groupName: groupName)) }
            let byID = Dictionary(split.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let items = itemPlaces.compactMap { byID[listed[place].items[$0]] }
            guard items.count == itemPlaces.count else { return .problem(.receiptChanged(groupName: groupName)) }
            guard expense.participants.contains(author.id) else { return .problem(.notInExpense(name: author.name)) }
            let details = try? services.expenses.details(id: expense.id)
            let creator: String? = details?.createdBy.flatMap { creator in
                creator == me ? nil : ((try? services.people.people(ids: [creator]))?.first?.name ?? String(localized: "Someone"))
            }
            return .ready(Proposal(
                group: group, author: author, me: me,
                item: .picks(expense, picker: author, items: items, creator: creator),
                sentAt: reply.createdAt
            ))
        }
    }
}
