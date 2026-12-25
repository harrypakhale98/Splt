import Foundation
import SpltCore
import SwiftData

enum RewriteResult: Equatable, Sendable {
    /// The number of records that were rewritten and marked for upload.
    case rewritten(Int)
    /// Both people pay, or both have a share, in the same record, so merging them would need to combine amounts. Nothing was changed.
    /// Only records that can still be seen count: not deleted ones, and not those of a deleted group.
    case blocked(records: Int)
}

/// Replaces one person id with another in every record that mentions it. It works on the stored
/// text of each field, so it needs no knowledge of how splits, events or reactions are encoded.
@MainActor
struct ReferenceRewriter {
    let tracker: ChangeTracker

    /// Records whose amounts are keyed by person: two ids in one of them may have to be added together.
    private static let blocksMerge: Set<SyncRecordType> = [.expense, .payment, .recurringExpense]

    /// True when the two people hold amounts side by side in one record: both paid, both have a share,
    /// or one paid the other. Someone who is only its creator or in its history is simply renamed.
    private static func sharesAnAmount(_ fields: SyncFields, type: SyncRecordType, old: String, new: String) -> Bool {
        guard blocksMerge.contains(type) else { return false }
        if type == .payment {
            let ends = Set([fields.string("payerID"), fields.string("receiverID")].compactMap { $0?.uppercased() })
            return ends == [old, new]
        }
        return ["payers", "split"].contains { key in
            guard let data = fields.data(key) else { return false }
            return UUIDScanner.uuids(in: data).isSuperset(of: [old, new])
        }
    }

    /// Rewrites every record, or only `records` when given. Either all of them change or none do.
    @discardableResult
    func rewrite(from old: UUID, to new: UUID, in records: [any SyncTracked]? = nil) throws -> RewriteResult {
        try rewriteNoting(from: old, to: new, in: records).result
    }

    /// The same rewrite, and what it takes to give each changed record back: see `ClaimHandBack`.
    /// Only records that are sent on are noted. Nothing is noted when the rewrite was blocked.
    func rewriteNoting(
        from old: UUID, to new: UUID, in records: [any SyncTracked]? = nil
    ) throws -> (result: RewriteResult, moved: [ClaimedPlaceholders.Unconfirmed.Moved]) {
        let oldText = old.uuidString
        let newText = new.uuidString
        var noted: [ClaimedPlaceholders.Unconfirmed.Moved] = []
        var changes: [(record: any SyncTracked, fields: SyncFields, before: SyncFields?)] = []
        var claimMoves: [ItemClaimRecord] = []
        var blocked = 0

        for record in try records ?? tracker.allNonPersonRecords() {
            // a claim's id comes from its person, so it moves to a new record instead of being edited
            if let claim = record as? ItemClaimRecord {
                if claim.personID == old { claimMoves.append(claim) }
                continue
            }
            let fields = record.syncFields
            guard fields.referencedUUIDs.contains(oldText) else { continue }
            let bothPresent = fields.referencedUUIDs.contains(newText)
            let isGroup = record.recordType == .group
            if bothPresent && Self.sharesAnAmount(fields, type: record.recordType, old: oldText, new: newText) {
                // A deleted record cannot be edited out of the way, so it must not block.
                if try record.deletedAt == nil && !isInDeletedGroup(record) {
                    blocked += 1
                } else if let combined = combined(record, fields, old: old, new: new) {
                    changes.append((record, replaced(combined, old: oldText, new: newText, mergeMembers: false), fields))
                }
                continue
            }
            // a record that named both people cannot be given back by swapping the name again
            changes.append((record, replaced(fields, old: oldText, new: newText, mergeMembers: isGroup), bothPresent ? fields : nil))
        }
        guard blocked == 0 else { return (.blocked(records: blocked), []) }

        for change in changes {
            change.record.applySyncFields(change.fields)
            if change.record.deletedAt != nil && change.record.pendingOperation == .delete { continue }
            // a deleted or left group is history on this device: uploading it would bring its zone back
            if try isInDeletedGroup(change.record) { continue }
            tracker.recordEdit(change.record)
            noted.append(.init(
                type: change.record.recordType.rawValue, recordName: change.record.recordName,
                stamp: change.record.modifiedAt,
                undo: change.before.map { ClaimedPlaceholders.Unconfirmed.Undo.restore(StoredFields($0)) } ?? .rename
            ))
        }
        var moved = 0
        for claim in claimMoves {
            // a deleted claim stays as it is, and so does one in a group that is history here
            guard claim.deletedAt == nil, try !isInDeletedGroup(claim) else { continue }
            noted.append(try move(claim, to: new))
            moved += 2
        }
        try tracker.save()
        return (.rewritten(changes.count + moved), noted)
    }

    /// Gives a claim's items to the person it now belongs to, under the id their own claim on that
    /// expense has, and deletes the old one. When they already had a claim there, it keeps the items of both.
    /// Returns what it takes to give the items back: the claim they went to is taken away again, or
    /// goes back to the items it had before.
    private func move(_ claim: ItemClaimRecord, to person: UUID) throws -> ClaimedPlaceholders.Unconfirmed.Moved {
        let id = ItemClaimRecord.claimID(expenseID: claim.expenseID, personID: person)
        let target: ItemClaimRecord
        var undo = ClaimedPlaceholders.Unconfirmed.Undo.remove
        if let existing = try ItemClaimRecord.find(recordName: id.uuidString, in: tracker.context) {
            if existing.deletedAt != nil {
                // what a deleted claim held is no longer picked
                existing.itemIDs = claim.itemIDs
                tracker.restore(existing)
            } else {
                undo = .restore(StoredFields(existing.syncFields))
                existing.itemIDs = Array(Set(existing.itemIDs).union(claim.itemIDs))
                tracker.recordEdit(existing)
            }
            target = existing
        } else {
            let replacement = ItemClaimRecord(
                groupID: claim.groupID, expenseID: claim.expenseID, personID: person,
                itemIDs: claim.itemIDs, createdAt: claim.createdAt
            )
            tracker.context.insert(replacement)
            tracker.recordEdit(replacement)
            target = replacement
        }
        tracker.tombstone(claim)
        return .init(type: SyncRecordType.itemClaim.rawValue, recordName: target.recordName, stamp: target.modifiedAt, undo: undo)
    }

    private func isInDeletedGroup(_ record: any SyncTracked) throws -> Bool {
        guard let zone = record.zoneName else { return false }
        return try GroupRecord.find(recordName: zone, in: tracker.context)?.deletedAt != nil
    }

    /// The fields of a deleted record that names both people, with their amounts added together,
    /// or nil to leave the record as it is.
    ///
    /// A deleted expense can be restored, so it has to stay a valid expense: where both people
    /// paid, or both have a share, the two amounts become one, and the split is kept as exact
    /// amounts. A payment between the two keeps its amount; restored, it is a payment to
    /// oneself, which the ledger skips. A recurring expense is only ever deleted for good.
    private func combined(_ record: any SyncTracked, _ fields: SyncFields, old: UUID, new: UUID) -> SyncFields? {
        if record is PaymentRecord { return fields }
        guard let record = record as? ExpenseRecord, let expense = try? Expense(record) else { return nil }
        let both: Set<String> = [old.uuidString, new.uuidString]
        let from = PersonID(rawValue: old)
        let into = PersonID(rawValue: new)
        var result = fields
        if UUIDScanner.uuids(in: record.payersData).isSuperset(of: both) {
            guard let payers = Self.merged(expense.payers, from: from, into: into) else { return nil }
            result.set("payers", RecordCoding.encode(payers))
        }
        if UUIDScanner.uuids(in: record.splitData).isSuperset(of: both) {
            guard let shares = try? SplitCalculator.shares(for: expense.split, total: expense.total),
                  let amounts = Self.merged(shares, from: from, into: into) else { return nil }
            result.set("split", RecordCoding.encode(SplitDefinition.exact(amounts: amounts)))
        }
        return result
    }

    private static func merged(_ amounts: [PersonID: Money], from: PersonID, into: PersonID) -> [PersonID: Money]? {
        var result = amounts
        guard let moved = result.removeValue(forKey: from) else { return result }
        guard let sum = try? (result[into] ?? Money(minorUnits: 0, currencyCode: moved.currencyCode)).adding(moved) else {
            return nil
        }
        result[into] = sum
        return result
    }

    private func replaced(_ fields: SyncFields, old: String, new: String, mergeMembers: Bool) -> SyncFields {
        var result = fields
        for (key, value) in fields.values {
            switch value {
            case .string(let text) where text.uppercased() == old:
                result.set(key, new)
            case .data(let data):
                guard let text = String(data: data, encoding: .utf8), text.contains(old) else { continue }
                var updated = Data(text.replacingOccurrences(of: old, with: new).utf8)
                if mergeMembers && key == "memberIDs", let members = try? RecordCoding.decode([UUID].self, from: updated) {
                    var seen: Set<UUID> = []
                    updated = RecordCoding.encode(members.filter { seen.insert($0).inserted })
                }
                result.set(key, updated)
            default:
                continue
            }
        }
        return result
    }
}

extension SyncTracked {
    var recordType: SyncRecordType { Self.syncRecordType }
}

extension ChangeTracker {
    /// Every record except people, for rewriting references.
    func allNonPersonRecords() throws -> [any SyncTracked] {
        var all: [any SyncTracked] = []
        all += try context.fetch(FetchDescriptor<GroupRecord>())
        all += try context.fetch(FetchDescriptor<ExpenseRecord>())
        all += try context.fetch(FetchDescriptor<PaymentRecord>())
        all += try context.fetch(FetchDescriptor<CommentRecord>())
        all += try context.fetch(FetchDescriptor<ActivityRecord>())
        all += try context.fetch(FetchDescriptor<RecurringExpenseRecord>())
        all += try context.fetch(FetchDescriptor<ItemClaimRecord>())
        return all
    }
}
