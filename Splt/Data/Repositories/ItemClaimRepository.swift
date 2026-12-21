import Foundation
import SpltCore
import SwiftData

@MainActor
protocol ItemClaimRepository {
    /// The live claims on an expense, at most one per person.
    func claims(on expense: ExpenseID) throws -> [ItemClaim]
    /// Stores the items you had. Only your own claim is written, never the expense, so people
    /// picking at the same time cannot overwrite each other. On the device of the person who
    /// added the expense, the picks are folded into the split straight away.
    func setMyPicks(_ itemIDs: Set<UUID>, on expense: ExpenseID) throws
    /// Stores the picks a friend made on a balance link, once you have checked them. For a friend
    /// without the app they are kept as that friend's claim, the same way as your own. For someone on
    /// Splt who this phone knows has not joined the group, they go straight into the split of an expense
    /// you added. Anything else is refused with `DataError.picksNotYoursToSave`: picks for someone who has
    /// the group, or may have, and picks on an expense someone else added. Nothing is saved that another
    /// phone would turn down, or that the person could have picked themselves (`PickSaving`).
    func setPicks(_ itemIDs: Set<UUID>, on expense: ExpenseID, for person: PersonID) throws
    /// Folds claims into the expenses you added, in the given groups or all of them.
    /// Expenses whose split would not change are left untouched. Returns how many changed.
    @discardableResult
    func foldClaims(inGroups groups: Set<GroupID>?) throws -> Int
}

@MainActor
final class SwiftDataItemClaimRepository: ItemClaimRepository {
    private let env: RepositoryContext
    private let expenses: any ExpenseRepository
    /// Who has joined each group, which decides whose picks can be saved for them.
    private let memberStatus: MemberStatusStore

    init(_ env: RepositoryContext, expenses: any ExpenseRepository, memberStatus: MemberStatusStore) {
        self.env = env
        self.expenses = expenses
        self.memberStatus = memberStatus
    }

    /// The picks on an expense. Only claims in the expense's own group count: anyone in another group
    /// could write a claim that names this expense.
    func claims(on expense: ExpenseID) throws -> [ItemClaim] {
        let id = expense.rawValue
        guard let group = try env.expenseRecord(expense)?.groupID else { return [] }
        let descriptor = FetchDescriptor<ItemClaimRecord>(
            predicate: #Predicate { $0.expenseID == id && $0.deletedAt == nil },
            sortBy: [SortDescriptor(\.createdAt)]
        )
        return try env.context.fetch(descriptor).filter { $0.groupID == group }.map(ItemClaim.init).filter(\.hasItsOwnID)
    }

    func setMyPicks(_ itemIDs: Set<UUID>, on expenseID: ExpenseID) throws {
        guard let me = try env.currentUser()?.personID else { throw DataError.notFound("me") }
        try setPicks(itemIDs, on: expenseID, for: me)
    }

    func setPicks(_ itemIDs: Set<UUID>, on expenseID: ExpenseID, for person: PersonID) throws {
        guard let me = try env.currentUser()?.personID else { throw DataError.notFound("me") }
        let picker = person.rawValue
        guard let record = try env.expenseRecord(expenseID), record.deletedAt == nil else {
            throw DataError.notFound("expense \(expenseID)")
        }
        let id = ItemClaimRecord.claimID(expenseID: expenseID.rawValue, personID: picker)
        switch try saving(picksOf: person, on: record, me: me) {
        case .claim:
            break
        case .split:
            // an item that is gone, or someone who is not in the expense, would be passed over without a word
            guard try splitCanHold(itemIDs, for: person, on: expenseID) else { throw DataError.picksNotApplied(person) }
            let changed = try fold(expenseID, replacingClaimWith: ItemClaim(
                id: id, groupID: record.groupID.map { GroupID(rawValue: $0) }, expenseID: expenseID,
                // checked and saved just now, so newer than any change to the split
                personID: person, itemIDs: itemIDs, modifiedAt: .distantFuture
            ))
            // a fold that changed nothing is only a save when the split already says what was picked
            if !changed, try !splitHolds(itemIDs, for: person, on: expenseID) {
                throw DataError.picksNotApplied(person)
            }
            return
        case .refused:
            throw DataError.picksNotYoursToSave(person)
        }
        if let claim = try ItemClaimRecord.find(recordName: id.uuidString, in: env.context) {
            let unchanged = Set(claim.itemIDs) == itemIDs && claim.deletedAt == nil
            guard !unchanged else { return }
            claim.itemIDs = Array(itemIDs)
            if claim.deletedAt != nil {
                env.tracker.restore(claim)
            } else {
                env.tracker.recordEdit(claim)
            }
        } else {
            let claim = ItemClaimRecord(
                groupID: record.groupID, expenseID: expenseID.rawValue, personID: picker,
                itemIDs: Array(itemIDs), createdAt: env.now()
            )
            env.context.insert(claim)
            env.tracker.recordEdit(claim)
        }
        try env.save()
        if record.createdByID == me.rawValue {
            try fold(expenseID)
        }
    }

    func foldClaims(inGroups groups: Set<GroupID>?) throws -> Int {
        guard let me = try env.currentUser()?.id else { return 0 }
        let descriptor = FetchDescriptor<ItemClaimRecord>(predicate: #Predicate { $0.deletedAt == nil })
        var expenseIDs = Set<UUID>()
        for claim in try env.context.fetch(descriptor) {
            if let groups, !groups.contains(where: { $0.rawValue == claim.groupID }) { continue }
            expenseIDs.insert(claim.expenseID)
        }
        var changed = 0
        for id in expenseIDs.sorted() {
            guard let record = try env.expenseRecord(ExpenseID(rawValue: id)), record.createdByID == me else { continue }
            if try fold(ExpenseID(rawValue: id)) { changed += 1 }
        }
        return changed
    }

    /// How picks for a person can be saved from this device. The person is read as sync reads them when
    /// it decides whether to believe a claim, so the two always agree.
    private func saving(picksOf person: PersonID, on expense: ExpenseRecord, me: PersonID) throws -> PickSaving {
        let creator = expense.createdByID.map { PersonID(rawValue: $0) }
        if person == me { return .claim }
        guard let record = try PersonRecord.find(recordName: person.rawValue.uuidString, in: env.context),
              record.deletedAt == nil else {
            throw DataError.notFound("person \(person)")
        }
        let picker = Person(record)
        let share = expense.groupID.map { memberStatus.share(for: GroupID(rawValue: $0)) } ?? .unknown
        let status = share.status(of: picker)
        return PickSaving.of(picker: picker, status: status, expenseCreatedBy: creator, me: me)
    }

    /// Whether the expense is live, has the person in it, and still has every one of these items.
    private func splitCanHold(_ itemIDs: Set<UUID>, for person: PersonID, on id: ExpenseID) throws -> Bool {
        guard !itemIDs.isEmpty, let expense = try expenses.expense(id: id), !expense.isDeleted,
              case .itemized(let split) = expense.split, expense.participants.contains(person) else { return false }
        return itemIDs.isSubset(of: Set(split.items.map(\.id)))
    }

    /// Whether the person is already on every one of these items, all of which the expense still has.
    private func splitHolds(_ itemIDs: Set<UUID>, for person: PersonID, on id: ExpenseID) throws -> Bool {
        guard !itemIDs.isEmpty, let expense = try expenses.expense(id: id), case .itemized(let split) = expense.split else {
            return false
        }
        let assignees = Dictionary(split.items.map { ($0.id, $0.assignees) }, uniquingKeysWith: { first, _ in first })
        return itemIDs.allSatisfy { assignees[$0]?.contains(person) == true }
    }

    /// Only the devices of the person who added an expense call this, so the expense has one editor.
    /// Each of their devices may fold the same claims, so the edit's id comes from what it changed.
    /// Returns whether the split changed. `picks` stands in for that person's stored claim without being
    /// stored itself. Stored claims that would leave the expense invalid are passed over. Picks being
    /// saved now throw instead when the result is invalid, and when they change nothing the caller
    /// checks that the split already holds them, so they are never reported as saved when they were not.
    @discardableResult
    private func fold(_ id: ExpenseID, replacingClaimWith picks: ItemClaim? = nil) throws -> Bool {
        guard let record = try env.expenseRecord(id), let expense = try expenses.expense(id: id) else { return false }
        var claims = try claims(on: id)
        if let picks {
            claims.removeAll { $0.personID == picks.personID }
            claims.append(picks)
        }
        guard let updated = ItemClaimFold.folding(
                  claims, into: expense,
                  modifiedAt: ItemClaimFold.lastSplitChange(history: record.history, createdAt: record.createdAt)
              ),
              case .itemized(let before) = expense.split, case .itemized(let after) = updated.split else { return false }
        if picks == nil, (try? updated.validate()) == nil { return false }
        try expenses.update(updated, extras: nil, editID: ItemClaimFold.editID(expense: id, from: before, to: after))
        return true
    }
}
