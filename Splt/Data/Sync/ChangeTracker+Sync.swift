import Foundation
import SpltCore
import SwiftData

/// The hooks the sync engine uses. Nothing here marks a record dirty except what the engine asks for.
extension ChangeTracker {
    /// Local changes waiting to be uploaded, oldest first.
    func pendingChanges() throws -> [PendingChange] {
        var changes: [PendingChange] = []
        for type in SyncRecordType.allCases {
            for record in try type.modelType.dirtyRecords(in: context) {
                guard let operation = record.pendingOperation else { continue }
                changes.append(PendingChange(
                    recordType: type, recordName: record.recordName, zoneName: record.zoneName,
                    operation: operation, modifiedAt: record.modifiedAt
                ))
            }
        }
        return changes.sorted { lhs, rhs in
            lhs.modifiedAt != rhs.modifiedAt ? lhs.modifiedAt < rhs.modifiedAt : lhs.recordName < rhs.recordName
        }
    }

    // payload, markSynced and applyRemoteDeletion are @inline(never) to avoid an optimizer crash in release builds.
    /// The current state of a record, or nil if it is gone.
    @inline(never)
    func payload(recordType: SyncRecordType, recordName: String) throws -> SyncPayload? {
        try recordType.modelType.find(recordName: recordName, in: context)?.syncPayload
    }

    /// Call when the server accepted an upload. `sentModifiedAt` is the modified date of the
    /// payload that was sent: if the record changed again meanwhile it stays dirty. Pass `saves: false` when
    /// marking a whole batch, then save once, so every screen hears about the upload once rather than per record.
    @inline(never)
    func markSynced(
        recordType: SyncRecordType, recordName: String, sentModifiedAt: Date, systemFields: Data?, saves: Bool = true
    ) throws {
        guard let record = try recordType.modelType.find(recordName: recordName, in: context) else { return }
        if let systemFields {
            record.systemFields = systemFields
        }
        if !record.modifiedAt.isLaterEdit(than: sentModifiedAt) {
            record.isDirty = false
            record.pendingOperation = nil
        }
        if saves { try save() }
    }

    /// Applies versions received from the server and saves once. Nothing is marked dirty.
    @discardableResult
    func applyRemote(_ payloads: [SyncPayload]) throws -> [RemoteApplyOutcome] {
        do {
            let outcomes = try payloads.map(applyWithoutSaving)
            try save()
            return outcomes
        } catch {
            // half a batch is never left in memory; the engine fetches it again
            rollback()
            throw error
        }
    }

    @discardableResult
    func applyRemote(_ payload: SyncPayload) throws -> RemoteApplyOutcome {
        try applyRemote([payload])[0]
    }

    /// Applies a record the server deleted outright. The local copy becomes a tombstone that is not dirty.
    @discardableResult
    @inline(never)
    func applyRemoteDeletion(
        recordType: SyncRecordType, recordName: String, at date: Date? = nil
    ) throws -> RemoteApplyOutcome? {
        guard let local = try recordType.modelType.find(recordName: recordName, in: context) else { return nil }
        noteBalanceChange(local)
        let deletedAt = date ?? now()
        let remote = SyncStamp(modifiedAt: deletedAt, deletedAt: deletedAt, tieBreaker: "")
        let outcome: RemoteApplyOutcome
        if MergePolicy.winner(local: local.syncStamp, remote: remote) == .remote {
            let wasDirty = local.isDirty
            local.deletedAt = deletedAt
            local.modifiedAt = deletedAt
            local.isDirty = false
            local.pendingOperation = nil
            outcome = wasDirty ? .replacedLocalChanges : .updated
        } else {
            outcome = .keptLocal
        }
        try save()
        return outcome
    }

    /// Drops tombstones the server already knows about once they are older than `cutoff`.
    /// Expenses and payments are kept because their soft delete is part of history, unless the
    /// group they belonged to is gone.
    @discardableResult
    func purgeConfirmedTombstones(olderThan cutoff: Date) throws -> Int {
        var count = 0
        for type in SyncRecordType.allCases {
            for record in try type.modelType.tombstones(in: context) {
                guard !record.isDirty, let deletedAt = record.deletedAt, deletedAt < cutoff else { continue }
                if !type.modelType.purgesConfirmedTombstones {
                    guard try isInGoneGroup(record) else { continue }
                }
                context.delete(record)
                count += 1
            }
        }
        try save()
        return count
    }

    private func isInGoneGroup(_ record: some SyncTracked) throws -> Bool {
        guard let zone = record.zoneName else { return false }
        guard let group = try GroupRecord.find(recordName: zone, in: context) else { return true }
        return group.deletedAt != nil
    }

    private func isCurrentUser(_ id: UUID) throws -> Bool {
        let me = PersonKind.me.rawValue
        let name = id.uuidString
        var descriptor = FetchDescriptor<PersonRecord>(
            predicate: #Predicate { $0.recordName == name && $0.kindRaw == me && $0.deletedAt == nil }
        )
        descriptor.fetchLimit = 1
        return try !context.fetch(descriptor).isEmpty
    }

    private func applyWithoutSaving(_ payload: SyncPayload) throws -> RemoteApplyOutcome {
        let existing = try payload.recordType.modelType.find(recordName: payload.recordName, in: context)
        if let existing { noteBalanceChange(existing) }
        noteBalanceChange(type: payload.recordType, zone: payload.zoneName ?? payload.fields.string("groupID"))
        guard let local = existing else {
            let record = payload.recordType.modelType.blank(recordName: payload.recordName)
            adopt(payload, into: record)
            // what you did on another device is not news to you
            if let entry = record as? ActivityRecord, let actor = entry.actorID, try isCurrentUser(actor) {
                entry.isRead = true
            }
            // a reminder between two other people is theirs: it never shows here, so it isn't news either
            if let entry = record as? ActivityRecord, let recipient = entry.reminderRecipient, try !isCurrentUser(recipient) {
                entry.isRead = true
            }
            context.insert(record)
            return .inserted
        }
        if let systemFields = payload.systemFields {
            local.systemFields = systemFields
        }
        guard local.isDirty else {
            if let expense = local as? ExpenseRecord { noteLostEdit(to: expense, by: payload) }
            adopt(payload, into: local)
            return .updated
        }
        let localWins = MergePolicy.winner(local: local.syncStamp, remote: payload.stamp) == .local
        // the merge keeps one whole version, so tell the person when what they typed lost or undid a delete
        if let expense = local as? ExpenseRecord,
           let note = SyncConflictNotes.note(local: expense, remote: payload, localWins: localWins, now: now()) {
            conflictNotes.record(note, for: ExpenseID(rawValue: expense.id))
        }
        if let payment = local as? PaymentRecord,
           let note = SyncConflictNotes.note(
               local: payment, remote: payload, localWins: localWins, now: now(), claims: claimedPlaceholders.all
           ) {
            conflictNotes.record(note, for: PaymentID(rawValue: payment.id))
        }
        guard !localWins else { return .keptLocal }
        adopt(payload, into: local)
        return .replacedLocalChanges
    }

    /// A copy with nothing waiting to be sent holds what iCloud accepted, so an edit typed here did get
    /// there. It can still have lost since: a phone that never saw it saved its own version over it
    /// later. That phone won, so it says nothing, and this one has to. Call before the version is adopted.
    private func noteLostEdit(to expense: ExpenseRecord, by payload: SyncPayload) {
        // the same version arriving again, as in a fetch of everything, is not looked at any further
        guard payload.modifiedAt > expense.modifiedAt else { return }
        // a profile that cannot be read leaves no note, and never stops what arrived from being applied
        guard let me = try? currentUserID(),
              let note = SyncConflictNotes.note(sent: expense, remote: payload, me: me, now: now()) else { return }
        conflictNotes.record(note, for: ExpenseID(rawValue: expense.id))
    }

    private func currentUserID() throws -> PersonID? {
        let me = PersonKind.me.rawValue
        var descriptor = FetchDescriptor<PersonRecord>(
            predicate: #Predicate { $0.kindRaw == me && $0.deletedAt == nil }, sortBy: [SortDescriptor(\.createdAt)]
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first.map { PersonID(rawValue: $0.id) }
    }

    private func adopt(_ payload: SyncPayload, into record: some SyncTracked) {
        record.applySyncFields(payload.fields)
        record.zoneName = payload.zoneName
        record.systemFields = payload.systemFields ?? record.systemFields
        record.modifiedAt = payload.modifiedAt
        record.deletedAt = payload.deletedAt
        record.isDirty = false
        record.pendingOperation = nil
    }
}
