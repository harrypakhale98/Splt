import CloudKit
import Foundation
import SpltCore
import SwiftData

/// What applying a batch from the server turned up.
struct ApplyReport {
    /// Changes the local version won, to be uploaded again with fresh system fields.
    var requeue: [CKRecord.ID] = []
    /// Records that were not believed and left unapplied.
    var refused: [CKRecord.ID] = []
    var inserted: [SyncPayload] = []
    var shares: [CKShare] = []
    var touchedZones: Set<String> = []
    /// Activity rows that were showing here and that the server has now deleted, such as the "added" row of
    /// an expense taken back in To Split, or a reminder that ran out.
    var removedActivity: [RemovedActivity] = []
}

/// An activity row another device deleted for everyone.
struct RemovedActivity: Equatable, Sendable {
    var recordName: String
    var kind: ActivityKind?
}

enum ZoneDeletionReason: Equatable, Sendable {
    case deleted
    /// The zone is gone from iCloud and must not be sent back: the user deleted the app's data in
    /// their iCloud storage settings, or a fetch that listed every zone did not list this one.
    case purged
    case encryptedDataReset
    /// Saves say the zone is missing and a fetch does not say why, so the server lost it.
    case lost
}

extension SyncStoreAdapter {
    @discardableResult
    func applyFetched(modifications: [CKRecord], deletions: [(id: CKRecord.ID, recordType: String)]) throws -> ApplyReport {
        var report = ApplyReport()
        var payloads: [SyncPayload] = []
        var sources: [CKRecord.ID] = []
        var copyUpdates: [(PersonCopyKey, PersonCopy)] = []
        var queueAdds: Set<PersonCopyKey> = []
        var attachmentSlots: [String: [String: String?]] = [:]
        var photosToSend: Set<Int> = []
        /// Who joined as a name, as each group's copy of it says.
        var joined: [(key: PersonCopyKey, user: String)] = []
        /// Copies that lost to a delete made on this device, in case a group in this fetch wants the person back.
        var held: [String: HeldCopy] = [:]

        for record in modifications where !isImpostor(record.recordID.zoneID) {
            if let share = record as? CKShare {
                report.shares.append(share)
                continue
            }
            guard var payload = try? RecordMapper.payload(from: record), try belongsInItsZone(payload),
                  try isWrittenByItsClaimant(payload, record) else {
                report.refused.append(record.recordID)
                continue
            }
            registerZone(record.recordID.zoneID)
            report.touchedZones.insert(record.recordID.zoneID.zoneName)
            // the server hands over a photo only during this call, so it is kept now, whichever copy wins
            attachmentSlots[record.recordID.zoneID.zoneName, default: [:]]
                .merge(attachments.received(record, type: payload.recordType, keepFiles: true)) { $1 }
            if payload.recordType == .person {
                let key = PersonCopyKey(zoneName: record.recordID.zoneID.zoneName, recordName: payload.recordName)
                copyUpdates.append((key, PersonCopy(systemFields: payload.systemFields, sentModifiedAt: payload.modifiedAt)))
                payload.zoneName = nil
                payload.systemFields = nil
                let local = try PersonRecord.find(recordName: payload.recordName, in: tracker.context)
                // a name taken over on this device stays deleted here, whatever its copy says
                if let local, local.isNameTakenOver, tracker.claimedPlaceholders.person(for: local.id) != nil {
                    if try nameTakenHereArrived(local, copy: payload, in: record.recordID.zoneID) {
                        report.requeue.append(record.recordID)
                    }
                    continue
                }
                // Its record here is dropped a month after iCloud took the delete, while its copy stays in the
                // group for the other phones. That copy must not come back here as a name nobody joined as.
                if local == nil, let id = UUID(uuidString: payload.recordName), tracker.claimedPlaceholders.person(for: id) != nil {
                    continue
                }
                // Who joined as a name is noted even when the rest of the copy is older than what is here,
                // such as a rename made before this phone heard. It goes back out with the name.
                if let user = takeWhoJoined(from: &payload, local: local, in: key.zoneName) { joined.append((key, user)) }
                if let local {
                    if local.deletedAt != nil, local.kind != .me, !payload.modifiedAt.isLaterEdit(than: local.modifiedAt),
                       (held[payload.recordName]?.payload.modifiedAt ?? .distantPast) <= payload.modifiedAt {
                        var copy = payload
                        keepWhoTheyAre(&copy, local: local, record: record)
                        held[payload.recordName] = HeldCopy(payload: copy, key: key, id: record.recordID)
                    }
                    // one taken over elsewhere is only looked at again when its copy has changed
                    if local.isNameTakenOver, !local.isDirty, !payload.modifiedAt.isLaterEdit(than: local.modifiedAt) { continue }
                    let isForgedMe = local.kind == .me && !isFromMe(record)
                    // other devices keep a forged copy for its date and send it back, so my answer has to be later still
                    if isForgedMe, payload.modifiedAt > local.modifiedAt {
                        local.modifiedAt = payload.modifiedAt
                        tracker.recordEdit(local)
                    }
                    if isForgedMe || local.modifiedAt.isLaterEdit(than: payload.modifiedAt) {
                        queueAdds.insert(key)
                        report.requeue.append(record.recordID)
                        continue
                    }
                    keepWhoTheyAre(&payload, local: local, record: record)
                }
            }
            if try hasPhotoTheServerLacks(payload, record) { photosToSend.insert(payloads.count) }
            payloads.append(payload)
            sources.append(record.recordID)
        }

        let outcomes = try tracker.applyRemote(payloads)
        for (index, outcome) in outcomes.enumerated() {
            switch outcome {
            case .inserted:
                report.inserted.append(payloads[index])
            case .keptLocal:
                report.requeue.append(sources[index])
                if payloads[index].recordType == .person {
                    queueAdds.insert(PersonCopyKey(zoneName: sources[index].zoneID.zoneName, recordName: payloads[index].recordName))
                }
            case .replacedLocalChanges where photosToSend.contains(index):
                // the server copy won, but the photo this device was sending is still missing there
                let payload = payloads[index]
                guard let model = try payload.recordType.modelType.find(recordName: payload.recordName, in: tracker.context) else { break }
                tracker.recordBookkeeping(model)
                report.requeue.append(sources[index])
            case .updated, .replacedLocalChanges:
                break
            }
        }
        if !photosToSend.isEmpty { try tracker.save() }
        // a record added offline can still name a placeholder claimed here; the edit goes out with the reconcile that follows
        do {
            try ClaimFollowUp(tracker: tracker).rewrite(arrived: payloads)
        } catch {
            // what arrived is saved; the rewrite is tried again when the record next arrives
            tracker.rollback()
        }

        for deletion in deletions where !isImpostor(deletion.id.zoneID) {
            if let removed = try applyDeletion(id: deletion.id, recordType: deletion.recordType) {
                report.removedActivity.append(removed)
            }
        }
        if !attachmentSlots.isEmpty {
            updateMetadata { metadata in
                for (zone, slots) in attachmentSlots {
                    metadata.setAttachments(slots, zoneName: zone)
                }
            }
        }
        if !copyUpdates.isEmpty || !queueAdds.isEmpty {
            updateMetadata { metadata in
                for (key, copy) in copyUpdates {
                    metadata.setCopy(copy, zoneName: key.zoneName, recordName: key.recordName)
                }
                metadata.personQueue.formUnion(queueAdds)
            }
        }
        for (key, user) in joined {
            tracker.claimedPlaceholders.noteJoined(user, as: key.recordName, in: key.zoneName)
        }
        // a group that arrived can list someone deleted on this device, who is then a person here again
        let taken = try bringBackDeletedPeople(listedBy: payloads.filter { $0.recordType == .group }.map(\.recordName), held: held)
        if !taken.isEmpty { report.requeue.removeAll { taken.contains($0) } }
        try settleTakenNames()
        return report
    }

    /// Applies records read again after an update. One older than the version here is left alone: the
    /// engine may have brought a newer one while the zone was being read.
    func applyReread(_ records: [CKRecord]) throws -> ApplyReport {
        let current = try records.filter { record in
            guard let type = SyncRecordType(rawValue: record.recordType),
                  let modifiedAt = record[RecordSchema.modifiedAtKey] as? Date,
                  let local = try type.modelType.find(recordName: record.recordID.recordName, in: tracker.context) else {
                return true
            }
            return !local.modifiedAt.isLaterEdit(than: modifiedAt)
        }
        return try applyFetched(modifications: current, deletions: [])
    }

    /// True when a local version waiting to be sent names the same photo as the server copy, the server
    /// copy has no photo for it and the file is here. A photo from before 1.1 is queued this way.
    private func hasPhotoTheServerLacks(_ payload: SyncPayload, _ record: CKRecord) throws -> Bool {
        let kinds = RecordSchema.attachments(for: payload.recordType)
        guard !kinds.isEmpty, payload.deletedAt == nil,
              let local = try payload.recordType.modelType.find(recordName: payload.recordName, in: tracker.context),
              local.isDirty, local.pendingOperation == .save else { return false }
        let fields = local.syncPayload.fields
        return kinds.contains { kind in
            guard let name = fields.string(kind.nameKey), name == payload.fields.string(kind.nameKey) else { return false }
            return !(record[kind.assetKey] is CKAsset) && attachments.store(kind.folder).exists(name)
        }
    }

    // MARK: Untrusted records

    /// Everyone in a shared group can write any record into its zone, with any name and any fields, and
    /// not only through this app. What a record says about itself is only believed for its own zone.
    private func belongsInItsZone(_ payload: SyncPayload) throws -> Bool {
        // this far out a Double can no longer hold the two millisecond step between edits, so no edit could follow it
        guard payload.modifiedAt < tracker.now().addingTimeInterval(10 * 365 * 86_400) else { return false }
        // this app stamps a delete with its modified date. One stamped later could never be undone, as an
        // undo only wins when it is newer than the delete.
        if let deletedAt = payload.deletedAt, deletedAt > payload.modifiedAt { return false }
        // a person is deleted with a real delete, so a saved tombstone never comes from this app
        guard payload.recordType != .person else { return payload.deletedAt == nil }
        let group = payload.recordType == .group ? payload.recordName : payload.fields.uuid("groupID")?.uuidString
        guard group == payload.zoneName, payload.amountsAreEnterable else { return false }
        // a claim only picks items on an expense in its own group
        if payload.recordType == .itemClaim, let expense = payload.fields.uuid("expenseID"),
           let claimed = try ExpenseRecord.find(recordName: expense.uuidString, in: tracker.context),
           claimed.zoneName != payload.zoneName {
            return false
        }
        guard let local = try payload.recordType.modelType.find(recordName: payload.recordName, in: tracker.context) else {
            return true
        }
        // records never move between groups, so the same name in another zone is someone else's
        return local.zoneName == payload.zoneName
    }

    /// A claim says which items a person had, and anyone in the group can write one. For someone on
    /// iCloud it only counts when they wrote it: the iCloud user that person is, or this person's own
    /// devices. For a friend without the app, any member can save the picks they made on a balance link,
    /// just as any member can already change that friend's share. Nobody else writes claims for you.
    /// It must also have the one id a person's claim on that expense has, so nobody holds two.
    private func isWrittenByItsClaimant(_ payload: SyncPayload, _ record: CKRecord) throws -> Bool {
        guard payload.recordType == .itemClaim else { return true }
        guard let expense = payload.fields.uuid("expenseID"), let person = payload.fields.uuid("personID"),
              payload.recordName == ItemClaimRecord.claimID(expenseID: expense, personID: person).uuidString else {
            return false
        }
        guard !isFromMe(record), let author = lastModifier(record) else { return true }
        if CloudIdentity.personID(forUserRecordName: author).rawValue == person { return true }
        guard let local = try PersonRecord.find(recordName: person.uuidString, in: tracker.context) else { return false }
        // someone who joined in place of a person added by name keeps that person's id
        let joined = local.kind == .placeholder ? whoJoined(as: local, in: payload.zoneName) : local.claimedByCloudUserID
        if joined == author { return true }
        // a friend without the app picks from a balance link, and a member saves the picks for them.
        // Anyone else is on Splt, even before their own iCloud record arrives here, and picks as themselves.
        return local.kind == .placeholder && joined == nil && local.deletedAt == nil
    }

    /// Anyone in a group can rewrite a person in it, which is how a name added by hand gets fixed. Which
    /// iCloud user a person is, once known, only that user changes: otherwise a member could make
    /// themselves someone else, and write item claims in their name. A change from anyone else keeps
    /// what this device already had. The same goes for turning a real person into a name added by hand:
    /// a name can be picked for and taken over by others, so only the person's own devices could ever
    /// say that, and they never do. (The phone or email "Pay with" uses is never taken from a record.)
    ///
    /// For a real person this device has no iCloud user for, a record somebody else saved is only believed
    /// when it names the user their id is made from (`CloudIdentity`). Everyone on Splt has that id, in
    /// every version, and no member can make one up. Any other user is left out: kept, it would let the
    /// member who wrote it pass for that person from then on, and say they are a name someone joined as,
    /// which goes from this device once no group lists it.
    ///
    /// A name added by hand is not looked after here. Who joined as it is noted group by group
    /// (`takeWhoJoined`), before this is called.
    private func keepWhoTheyAre(_ payload: inout SyncPayload, local: PersonRecord, record: CKRecord) {
        guard !isFromMe(record), let author = lastModifier(record) else { return }
        let isThemselves = local.claimedByCloudUserID == author
            || CloudIdentity.personID(forUserRecordName: author).rawValue.uuidString == payload.recordName.uppercased()
        guard !isThemselves else { return }
        let said = payload.fields.string("claimedByCloudUserID")
        if let claimed = local.claimedByCloudUserID {
            if said != claimed { payload.fields.set("claimedByCloudUserID", claimed) }
        } else if local.kind != .placeholder, let said, CloudIdentity.personID(forUserRecordName: said).rawValue != local.id {
            payload.fields.set("claimedByCloudUserID", nil as String?)
        }
        if local.kind != .placeholder, payload.fields.string("kind") == PersonKind.placeholder.rawValue {
            payload.fields.set("kind", local.kindRaw)
        }
    }

    /// Zones are looked up by name alone, and anyone can create a zone with any name and share it.
    /// One with the name of a known group but another owner is not that group.
    func isImpostor(_ id: CKRecordZone.ID) -> Bool {
        guard let known = metadata.zones[id.zoneName] else { return false }
        return known.ownerName != id.ownerName || known.scope != id.scope
    }

    /// The server says who last saved a record. Your own devices show up under either of these names.
    private func isFromMe(_ record: CKRecord) -> Bool {
        guard let author = lastModifier(record) else { return true }
        return author == CKCurrentUserDefaultName || author == metadata.userRecordName
    }

    // MARK: Deletions

    /// Returns the activity row this took out of the feed, if it was one.
    private func applyDeletion(id: CKRecord.ID, recordType: String) throws -> RemovedActivity? {
        guard let type = SyncRecordType(rawValue: recordType) else { return nil }
        guard type == .person else {
            guard let local = try type.modelType.find(recordName: id.recordName, in: tracker.context),
                  local.zoneName == id.zoneID.zoneName else { return nil }
            let wasLive = local.deletedAt == nil
            try applyServerDeletion(type: type, recordName: id.recordName)
            guard let row = local as? ActivityRecord, wasLive, row.deletedAt != nil else { return nil }
            return RemovedActivity(recordName: row.recordName, kind: ActivityKind(rawValue: row.kindRaw))
        }
        let zone = id.zoneID.zoneName
        updateMetadata {
            $0.setCopy(nil, zoneName: zone, recordName: id.recordName)
            $0.personQueue.remove(PersonCopyKey(zoneName: zone, recordName: id.recordName))
        }
        // Someone else removing their copy from a shared group does not remove the person from this device.
        // It is what deleting a friend looks like on the phone of whoever shared the group, and the name
        // here is this person's own. A name someone joined as goes another way: its copy stays and says so.
        guard id.zoneID.scope == .privateDatabase, metadata.zonesHoldingCopy(of: id.recordName).isEmpty,
              let local = try PersonRecord.find(recordName: id.recordName, in: tracker.context),
              local.kind != .me else { return nil }
        // Anyone in a group you share can delete a record in it, and a delete does not say who made it.
        // This app only deletes a person once no group has them any more, so one still in a group stays,
        // and their copy is uploaded again with the next send.
        guard !(try isMemberOfAGroup(local.id)) else {
            if metadata.isKnown(zoneName: zone), !metadata.isDetached(zoneName: zone) {
                updateMetadata { $0.personQueue.insert(PersonCopyKey(zoneName: zone, recordName: id.recordName)) }
            }
            return nil
        }
        try applyServerDeletion(type: .person, recordName: id.recordName)
        return nil
    }

    private func isMemberOfAGroup(_ person: UUID) throws -> Bool {
        let groups = try tracker.context.fetch(FetchDescriptor<GroupRecord>(predicate: #Predicate { $0.deletedAt == nil }))
        return groups.contains { $0.memberIDs.contains(person) }
    }

    /// The server does not say when a record was deleted. A clean local copy simply follows the server,
    /// even if this device's clock runs behind; a copy with unsent edits is judged by the time it arrived.
    private func applyServerDeletion(type: SyncRecordType, recordName: String) throws {
        guard let local = try type.modelType.find(recordName: recordName, in: tracker.context) else { return }
        let received = tracker.now()
        let date = local.isDirty ? received : max(received, local.modifiedAt)
        try tracker.applyRemoteDeletion(recordType: type, recordName: recordName, at: date)
    }

    // MARK: Zones

    func registerZone(_ id: CKRecordZone.ID) {
        guard !isImpostor(id) else { return }
        let info = ZoneInfo(ownerName: id.ownerName, scope: id.scope)
        guard metadata.zones[id.zoneName] != info || metadata.isDetached(zoneName: id.zoneName) else { return }
        updateMetadata {
            $0.zones[id.zoneName] = info
            $0.detachedZones?.remove(id.zoneName)
        }
        // a group that was taken away is here again, so there is nothing left to tell the person
        if let group = GroupID(uuidString: id.zoneName) { tracker.takenAwayGroups.cameBack(group) }
    }

    func zonesSaved(_ zones: [CKRecordZone]) {
        zones.forEach { registerZone($0.zoneID) }
    }

    /// The server removed a zone. Returns true when records were marked for upload and a send should follow.
    @discardableResult
    func zoneDeleted(_ id: CKRecordZone.ID, reason: ZoneDeletionReason) throws -> Bool {
        guard !isImpostor(id) else { return false }
        let zone = id.zoneName
        guard id.scope == .privateDatabase else {
            // read first: once its records are retired the group reads as deleted here, and has no name to give
            let takenAway = try groupTakenAway(zone: zone, reason: reason)
            try tracker.retireLocally(zone: zone)
            updateMetadata { $0.forget(zoneName: zone) }
            if let takenAway { tracker.takenAwayGroups.add(takenAway) }
            return false
        }
        switch reason {
        case .deleted:
            try tracker.retireLocally(zone: zone)
            updateMetadata { $0.forget(zoneName: zone) }
            return false
        case .purged:
            // The person asked iCloud to delete this. The group stays on the device as a local copy,
            // like one left over from another account, and is never uploaded again.
            try tracker.markZoneSynced(zone: zone)
            updateMetadata {
                $0.forget(zoneName: zone)
                $0.detachedZones = ($0.detachedZones ?? []).union([zone])
            }
            return false
        case .encryptedDataReset, .lost:
            try tracker.markAllForUpload(zone: zone)
            updateMetadata { $0.forget(zoneName: zone) }
            return true
        }
    }

    /// The group to tell the person about when a zone someone else shared goes from this device, or nil
    /// when there is nothing to tell. They are only told what is known: the zone was a group shared with
    /// this iCloud account, it was still showing here, and they did not leave it.
    ///
    /// Left out: a group that is being left from this device, or was (its records are retired by then).
    /// One this person left on another of their devices (`leftElsewhere`). A group kept as a local copy
    /// after an account change, which is in no zone of this account. A zone iCloud says was purged or
    /// reset, where nothing says who did that. And the hidden group behind a friend, which has no name
    /// of its own to show.
    private func groupTakenAway(zone: String, reason: ZoneDeletionReason) throws -> TakenAwayGroup? {
        guard reason == .deleted, metadata.zones[zone]?.scope == .sharedDatabase,
              metadata.pendingLeaves?.contains(zone) != true,
              let group = try GroupRecord.find(recordName: zone, in: tracker.context),
              group.deletedAt == nil, group.kind != .friend else { return nil }
        let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if try leftElsewhere(group) { return nil }
        return TakenAwayGroup(id: group.groupID, name: name, date: tracker.now())
    }

    /// True when this person is off the group's member list and the latest word about them in its
    /// activity is their own. Leaving takes them off the list in their own name before the share is
    /// given up, so this is a group they left on another of their devices. Someone still listed, or
    /// taken off by somebody else, did not leave.
    private func leftElsewhere(_ group: GroupRecord) throws -> Bool {
        let context = tracker.context
        let kind = PersonKind.me.rawValue
        var profile = FetchDescriptor<PersonRecord>(
            predicate: #Predicate { $0.kindRaw == kind && $0.deletedAt == nil }, sortBy: [SortDescriptor(\.createdAt)]
        )
        profile.fetchLimit = 1
        guard let me = try context.fetch(profile).first?.id, !group.memberIDs.contains(me) else { return false }
        let person = PersonID(rawValue: me)
        let gid: UUID? = group.id
        let kinds = [ActivityKind.memberAdded.rawValue, ActivityKind.memberRemoved.rawValue]
        // newest first, so the first row about this person is the latest word
        let rows = try context.fetch(FetchDescriptor<ActivityRecord>(
            predicate: #Predicate { $0.groupID == gid && kinds.contains($0.kindRaw) && $0.deletedAt == nil },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        ))
        for row in rows {
            guard let event = ActivityEntry(row)?.event else { continue }
            switch event {
            case .memberRemoved(person): return row.actorID == me
            case .memberAdded(person): return false
            default: continue
            }
        }
        return false
    }

    /// A zone this device deleted, or left, is gone from the server. Its records are no longer pending.
    func zoneDeleteConfirmed(_ id: CKRecordZone.ID) throws {
        try tracker.markZoneSynced(zone: id.zoneName)
        updateMetadata { $0.forget(zoneName: id.zoneName) }
        try tracker.purgeTombstones(inZone: id.zoneName)
    }

    /// Removes tombstones the server has long known about.
    func purgeOldTombstones(olderThan days: Int = 30) throws {
        let cutoff = tracker.now().addingTimeInterval(-Double(days) * 86_400)
        try tracker.purgeConfirmedTombstones(olderThan: cutoff)
    }

    /// Sync bookkeeping belongs to one iCloud account. For a different account, local data stays
    /// on the device but is cut loose: it is not uploaded to someone else's iCloud.
    func resetForNewAccount(userRecordName: String?) throws {
        store.reset()
        // groups the last account lost are nothing to tell this one about
        tracker.takenAwayGroups.acknowledge(tracker.takenAwayGroups.groups.map(\.id))
        let context = tracker.context
        let local = try context.fetch(FetchDescriptor<GroupRecord>()).compactMap(\.zoneName)
        replaceMetadata(SyncMetadata(userRecordName: userRecordName, detachedZones: Set(local)))
        for type in SyncRecordType.allCases {
            for record in try type.modelType.dirtyRecords(in: context) {
                record.isDirty = false
                record.pendingOperation = nil
            }
        }
        for type in SyncRecordType.allCases {
            try clearSystemFields(of: type)
        }
        try tracker.save()
    }

    private func clearSystemFields(of type: SyncRecordType) throws {
        let context = tracker.context
        switch type {
        case .person: try context.fetch(FetchDescriptor<PersonRecord>()).forEach { $0.systemFields = nil }
        case .group: try context.fetch(FetchDescriptor<GroupRecord>()).forEach { $0.systemFields = nil }
        case .expense: try context.fetch(FetchDescriptor<ExpenseRecord>()).forEach { $0.systemFields = nil }
        case .payment: try context.fetch(FetchDescriptor<PaymentRecord>()).forEach { $0.systemFields = nil }
        case .comment: try context.fetch(FetchDescriptor<CommentRecord>()).forEach { $0.systemFields = nil }
        case .activity: try context.fetch(FetchDescriptor<ActivityRecord>()).forEach { $0.systemFields = nil }
        case .recurringExpense: try context.fetch(FetchDescriptor<RecurringExpenseRecord>()).forEach { $0.systemFields = nil }
        case .itemClaim: try context.fetch(FetchDescriptor<ItemClaimRecord>()).forEach { $0.systemFields = nil }
        }
    }
}

extension SyncPayload {
    /// Larger amounts cannot be typed or imported, so one that arrives was made to overflow the sums on some screen.
    var amountsAreEnterable: Bool {
        let limit = UInt64(MoneyParser.maximumMinorUnits)
        switch recordType {
        case .expense, .recurringExpense:
            guard (fields.int("totalMinorUnits")?.magnitude ?? 0) <= limit else { return false }
            return ["payers", "split"].allSatisfy { key in
                fields.data(key).flatMap { try? JSONSerialization.jsonObject(with: $0) }.map(Self.moneyIsEnterable) ?? true
            }
        case .payment:
            return (fields.int("amountMinorUnits")?.magnitude ?? 0) <= limit
        case .person, .group, .comment, .activity, .itemClaim:
            return true
        }
    }

    private static func moneyIsEnterable(in json: Any) -> Bool {
        switch json {
        case let list as [Any]:
            return list.allSatisfy(moneyIsEnterable)
        case let object as [String: Any]:
            if let units = object["minorUnits"] as? NSNumber, abs(units.doubleValue) > Double(MoneyParser.maximumMinorUnits) {
                return false
            }
            return object.values.allSatisfy(moneyIsEnterable)
        default:
            return true
        }
    }
}
