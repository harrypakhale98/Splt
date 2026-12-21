import CryptoKit
import Foundation
import SpltCore

/// The items of an expense split by item that one person says they had.
struct ItemClaim: Hashable, Sendable, Identifiable {
    var id: UUID
    var groupID: GroupID?
    var expenseID: ExpenseID
    var personID: PersonID
    var itemIDs: Set<UUID>
    var modifiedAt: Date
}

extension ItemClaim {
    init(_ record: ItemClaimRecord) {
        self.init(
            id: record.id,
            groupID: record.groupID.map { GroupID(rawValue: $0) },
            expenseID: ExpenseID(rawValue: record.expenseID),
            personID: PersonID(rawValue: record.personID),
            itemIDs: Set(record.itemIDs),
            modifiedAt: record.modifiedAt
        )
    }

    /// Whether this is the one claim the person can have on the expense. Sync only accepts that
    /// one, but a record written some other way could carry any id.
    var hasItsOwnID: Bool {
        id == ItemClaimRecord.claimID(expenseID: expenseID.rawValue, personID: personID.rawValue)
    }
}

/// How this device can save picks for a person: its own, or ones a friend made on a balance link.
///
/// Every other phone checks who wrote a claim (`SyncStoreAdapter.isWrittenByItsClaimant`). It takes one
/// that someone else wrote only for a friend without the app. Anyone on Splt picks as themselves, whether
/// or not they have joined this group yet, so a claim saved here in their name would be refused
/// everywhere else, and this phone would show picks nobody else has. This is that rule from the writing
/// side, so nothing is saved here that another phone turns down.
enum PickSaving: Equatable, Sendable {
    /// As the person's claim. Every phone accepts it, and the devices of whoever added the expense fold it in.
    case claim
    /// Straight into the split of an expense you added, as a fold of their claim would, with no claim kept.
    /// The changed expense is all that syncs, and every phone takes that.
    case split
    /// Not from this device. The person has joined the group, or may have, and picks in the app themselves.
    /// Or they have not, and only whoever added the expense can save their picks.
    case refused

    /// `status` is the picker's in the expense's group (`MemberStatus`).
    static func of(picker: Person, status: MemberStatus, expenseCreatedBy creator: PersonID?, me: PersonID?) -> PickSaving {
        guard let me else { return .refused }
        if picker.id == me { return .claim }
        // Someone who has the group, or may have it, picks in the app: nobody saves picks for them. The
        // status comes before the record, which any member could have rewritten to look like a name
        // added by hand, while the share that says who joined is iCloud's own.
        if status.picksOnlyInApp(picker) { return .refused }
        if picker.isWithoutTheApp { return .claim }
        return creator == me ? .split : .refused
    }
}

/// Folds people's claims into an expense split by item.
///
/// A claim is applied only when it is newer than the last change to the expense's split (see
/// `lastSplitChange`), so whoever acted last wins: a change to the split the person who added the
/// expense makes after a claim stays, and a claim made after that change is applied. A fold is
/// itself a change to the split, so running it again changes nothing.
///
/// An applied claim adds the claimant to the items they picked and takes them off the other items
/// anyone picked. Items nobody picked keep their people, and nobody is taken off an item they are
/// the last one on, so every item keeps someone to pay for it. A claim does not count when it is
/// deleted, when its person is not in the expense, or when none of its items still exist. Tax, tip
/// and discount are left alone and spread by `SplitCalculator` as before.
enum ItemClaimFold {
    /// Claims newer than `since` are applied. Older ones only mark which items were picked.
    static func folded(
        _ split: ItemizedSplit, people: Set<PersonID>, claims: [ItemClaim], since: Date = .distantPast
    ) -> ItemizedSplit {
        let existing = Set(split.items.map(\.id))
        var picked = Set<UUID>()
        var applied: [PersonID: Set<UUID>] = [:]
        for claim in claims where claim.hasItsOwnID && people.contains(claim.personID) {
            let items = claim.itemIDs.intersection(existing)
            guard !items.isEmpty else { continue }
            picked.formUnion(items)
            if claim.modifiedAt.isLaterEdit(than: since) {
                applied[claim.personID, default: []].formUnion(items)
            }
        }
        var result = split
        for index in result.items.indices where picked.contains(result.items[index].id) {
            let item = result.items[index].id
            let claimants = applied.sorted(by: { $0.key < $1.key })
            // everyone who picked the item goes on first, so taking people off can never depend on
            // the order the claimants come in
            for (person, items) in claimants where items.contains(item) {
                result.items[index].assignees.insert(person)
            }
            for (person, items) in claimants where !items.contains(item) {
                if result.items[index].assignees != [person] {
                    result.items[index].assignees.remove(person)
                }
            }
        }
        return result
    }

    /// When the items, or who is on them, last changed: the latest edit to the split in the
    /// expense's history, or when it was added. Edits to anything else, such as fixing the title,
    /// don't count, so they never make a friend's picks too old to apply.
    static func lastSplitChange(history: [ExpenseEditEntry], createdAt: Date) -> Date {
        history.filter { $0.changedFields.contains(.split) }.map(\.date).reduce(createdAt, max)
    }

    /// The expense with the claims newer than its last edit folded in, or nil when it is not split
    /// by item or nothing changes.
    static func folding(_ claims: [ItemClaim], into expense: Expense, modifiedAt: Date) -> Expense? {
        guard case .itemized(let split) = expense.split, !expense.isDeleted else { return nil }
        let claims = claims.filter { $0.expenseID == expense.id }
        let result = folded(split, people: expense.participants, claims: claims, since: modifiedAt)
        guard result != split else { return nil }
        var updated = expense
        updated.split = .itemized(result)
        return updated
    }

    /// The id of a fold's edit. It depends only on the expense and who was on each item before and
    /// after, so every device that folds the same claims makes the same activity entry.
    static func editID(expense: ExpenseID, from before: ItemizedSplit, to after: ItemizedSplit) -> UUID {
        func people(_ split: ItemizedSplit) -> String {
            split.items.map { item in
                item.id.uuidString + "=" + item.assignees.map(\.rawValue.uuidString).sorted().joined(separator: ",")
            }.joined(separator: ";")
        }
        let name = "splt.claims.folded:\(expense.rawValue.uuidString):\(people(before))>\(people(after))"
        var bytes = Array(SHA256.hash(data: Data(name.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: bytes.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
    }
}
