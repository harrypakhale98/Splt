import Foundation
import Observation
import SpltCore

/// Reads a reply from a balance link or an invite's page and turns it into the expense, payment or item picks it asks for,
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
            /// Someone's picks on a receipt, saved as Pick Your Items saves them, or straight into the
            /// split when they are on Splt and you added the expense. `creator` is who updates the split
            /// from everyone's picks, or nil when that is you.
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
        /// Its code isn't one this phone made, or it has expired. `sender` is who the reply says sent it,
        /// which nothing here can check.
        case otherPhone(groupName: String, sender: String?)
        /// The group's invite link was closed, or someone was taken out of the group, after the link this
        /// answers was made (`BalanceReplyStore`).
        case linkEnded(groupName: String)
        case groupMissing(groupName: String)
        /// It uses a number the link never gave anyone.
        case unknownPerson
        case personMissing(name: String, groupName: String)
        case personLeft(name: String, groupName: String)
        case cannotSplit
        /// The receipt was deleted, or its items changed, after the link was made.
        case receiptChanged(groupName: String)
        /// The person isn't in the expense, so they have nothing to pick, as in the app.
        case notInExpense(name: String)
        /// Picks that name you, or someone who has joined the group or may have, who pick their own items in the app.
        /// Only a friend who can't open the group in Splt picks from a link, so these didn't come from the
        /// person they name.
        case picksInApp(name: String, isYou: Bool)
        /// Picks for someone on Splt, on an expense someone else added. Every other phone would refuse them
        /// if they were saved here (`PickSaving`), and only the phone of whoever added an expense changes
        /// its split. `adder` is nil when the expense doesn't say who added it.
        case picksNeedAdder(name: String, adder: String?)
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
    private let fragment: String
    private let now: Date

    init(fragment: String, services: DataServices, store: BalanceReplyStore = BalanceReplyStore(), now: Date = Date()) {
        self.services = services
        self.store = store
        self.fragment = fragment
        self.now = now
        replyID = BalanceReply.id(ofFragment: fragment)
        token = (try? BalanceReply(fragment: fragment))?.token
        state = Self.resolve(fragment: fragment, services: services, store: store, now: now)
    }

    /// The group whose share should be read again before these picks are added: they are for someone on
    /// Splt this phone takes not to have joined, which it knows from the last time it read the share.
    /// They may have joined since, and then they pick in the app. Nil for anything else.
    var groupToReadAgain: GroupID? {
        guard case .ready(let proposal) = state, case .picks(_, let picker, _, _) = proposal.item,
              services.memberStatus.status(of: picker, in: proposal.group.id) == .notJoinedYet else { return nil }
        return proposal.group.id
    }

    /// Reads that group's share from iCloud, which records who has accepted it, and reads the reply again
    /// with what was found. Offline, or when the read fails, nothing new is known and the review stays as
    /// it is, for you to check. Saving looks at who has joined once more either way.
    func readShareAgain(using sharing: any GroupSharing) async {
        guard let group = groupToReadAgain else { return }
        _ = await sharing.isSharedByMe(groupID: group)
        // only a review still waiting: one added meanwhile has said so already
        guard case .ready = state else { return }
        state = Self.resolve(fragment: fragment, services: services, store: store, now: now)
    }

    /// Saves what the reply proposes. Returns the group it went into, or nil if saving failed.
    func add() -> GroupID? {
        guard case .ready(let proposal) = state, let token else { return nil }
        // the link can have ended while this was on the screen
        guard Self.isAccepted(token, for: proposal.group.id, services: services, store: store) else {
            state = .problem(.linkEnded(groupName: proposal.groupName))
            return nil
        }
        do {
            switch proposal.item {
            case .expense(let expense, _, _): try services.expenses.add(expense)
            case .payment(let payment, _, _): try services.payments.record(payment)
            case .picks(let expense, let picker, let items, _):
                try services.claims.setPicks(Set(items.map(\.id)), on: expense.id, for: picker.id)
            }
        } catch {
            errorMessage = switch proposal.item {
            case .expense: String(localized: "The expense couldn't be saved. Try again.")
            case .payment: String(localized: "The payment couldn't be saved. Try again.")
            case .picks: String(localized: "The picks couldn't be saved. Try again.")
            }
            return nil
        }
        store.markAdded(replyID, token: token)
        state = .alreadyAdded(groupName: proposal.groupName, group: proposal.group.id)
        return proposal.group.id
    }

    // MARK: Reading

    private static func isAccepted(_ token: String, for group: GroupID, services: DataServices, store: BalanceReplyStore) -> Bool {
        store.entry(for: token)?.isAccepted(afterRemoval: services.lastRemoval(in: group)) == true
    }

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
            return .problem(.otherPhone(groupName: reply.groupName, sender: reply.names[reply.author]))
        }
        guard let group = try? services.groups.group(id: GroupID(rawValue: entry.group)) else {
            return .problem(.groupMissing(groupName: reply.groupName))
        }
        let groupName = SettleLeg.displayName(of: group)
        if store.wasAdded(BalanceReply.id(ofFragment: fragment), token: reply.token) {
            return .alreadyAdded(groupName: groupName, group: group.id)
        }
        guard isAccepted(reply.token, for: group.id, services: services, store: store) else {
            return .problem(.linkEnded(groupName: groupName))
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
        // anyone who has the link can write a reply in anyone's name on it, so the note says who it claims to be from
        let note = String(localized: "Added from a link. It says \(author.name) sent it, which Splt can't check.")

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
            // A link's picks are for friends who can't open the group in Splt: someone added by name, or
            // someone on Splt this phone knows has not joined. Anyone who has joined picks in the app, as
            // themselves, and so does anyone on iCloud where this phone cannot tell, so a reply made up in
            // their name never changes their picks (`MemberStatus.picksOnlyInApp`).
            let status = services.memberStatus.status(of: author, in: group.id)
            if author.id == me || status.picksOnlyInApp(author) {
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
            // Nothing is saved here that another phone would turn down. Picks for a friend without the app
            // count from any member. For someone on Splt they count only from that person, so this phone
            // can put them into an expense you added, and into nobody else's.
            if PickSaving.of(picker: author, status: status, expenseCreatedBy: details?.createdBy, me: me) == .refused {
                return .problem(.picksNeedAdder(name: author.name, adder: creator))
            }
            return .ready(Proposal(
                group: group, author: author, me: me,
                item: .picks(expense, picker: author, items: items, creator: creator),
                sentAt: reply.createdAt
            ))
        }
    }
}
