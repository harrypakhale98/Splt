import CloudKit
import Foundation
import SwiftData

/// Joins the data layer and CloudKit without touching the network. It reads what changed locally,
/// builds the records to send, and applies what came back, so the whole round trip can be tested
/// with in memory records.
@MainActor
final class SyncStoreAdapter {
    let tracker: ChangeTracker
    private(set) var metadata: SyncMetadata
    let store: any SyncStateStore
    private var knownTypes: [CKRecord.ID: SyncRecordType] = [:]
    /// Who last saved a record, as the server reports it. A seam for tests: a record built on the device has no author.
    var lastModifier: (CKRecord) -> String? = { $0.lastModifiedUserRecordID?.recordName }
    let attachments: AttachmentSync

    init(tracker: ChangeTracker, store: any SyncStateStore, attachments: AttachmentSync = .live) {
        self.tracker = tracker
        self.store = store
        self.attachments = attachments
        self.metadata = store.loadMetadata()
    }

    /// Called after the metadata changed, so what the screens are shown of it can follow.
    var onMetadataChange: (@MainActor () -> Void)?

    /// Called with the name someone joined as, once it is theirs for certain and their profile carries it
    /// (`takeWantedName`).
    var onNameTaken: (@MainActor (String) -> Void)?

    func replaceMetadata(_ new: SyncMetadata) {
        metadata = new
        store.saveMetadata(new)
        onMetadataChange?()
    }

    func updateMetadata(_ change: (inout SyncMetadata) -> Void) {
        var copy = metadata
        change(&copy)
        guard copy != metadata else { return }
        metadata = copy
        store.saveMetadata(copy)
        onMetadataChange?()
    }

    // MARK: Outgoing

    /// Works out what to send. Person records are copied into every zone that mentions them.
    func collectOutgoing() throws -> OutgoingPlan {
        var plan = OutgoingPlan()
        let changes = try tracker.pendingChanges()
        var retired: Set<String> = []

        for change in changes where change.recordType == .group && change.operation == .delete {
            guard let zone = change.zoneName else { continue }
            retired.insert(zone)
            let id = metadata.zoneID(forZoneName: zone)
            if id.scope == .privateDatabase {
                plan.zonesToDelete.append(id)
            } else {
                plan.zonesToLeave.append(id)
            }
        }

        var references: [(zone: String, uuids: Set<String>)] = []
        var personChanges: [PendingChange] = []
        for change in changes {
            if change.recordType == .person {
                personChanges.append(change)
                continue
            }
            guard let zone = change.zoneName, !retired.contains(zone), !metadata.isDetached(zoneName: zone) else { continue }
            let id = RecordMapper.recordID(recordName: change.recordName, zoneID: metadata.zoneID(forZoneName: zone))
            knownTypes[id] = change.recordType
            switch change.operation {
            case .save:
                plan.saves.append(id)
                if let payload = try tracker.payload(recordType: change.recordType, recordName: change.recordName) {
                    references.append((zone, payload.fields.referencedUUIDs))
                }
            case .delete:
                plan.deletes.append(id)
            }
            if !metadata.isKnown(zoneName: zone), id.zoneID.scope == .privateDatabase, !plan.zonesToSave.contains(id.zoneID) {
                plan.zonesToSave.append(id.zoneID)
            }
        }

        try planPersonCopies(&plan, personChanges: personChanges, references: references, retired: retired)
        return plan
    }

    private func planPersonCopies(
        _ plan: inout OutgoingPlan, personChanges: [PendingChange],
        references: [(zone: String, uuids: Set<String>)], retired: Set<String>
    ) throws {
        let people = Dictionary(
            try tracker.context.fetch(FetchDescriptor<PersonRecord>()).map { ($0.recordName, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var queue = metadata.personQueue
        for (zone, uuids) in references where !retired.contains(zone) {
            for name in uuids {
                guard let person = people[name], person.deletedAt == nil else { continue }
                if metadata.copyNeedsUpload(zoneName: zone, recordName: name, modifiedAt: person.modifiedAt) {
                    queue.insert(PersonCopyKey(zoneName: zone, recordName: name))
                }
            }
        }

        var deleting: Set<String> = []
        // A name someone joined as stays in the groups other people are in, saying who took it.
        var handovers: Set<PersonCopyKey> = []
        for change in personChanges {
            switch change.operation {
            case .save:
                let zones = (metadata.zonesHoldingCopy(of: change.recordName) + (try zonesOfMe(change.recordName, people: people)))
                    .filter { !retired.contains($0) }
                for zone in zones where metadata.copyNeedsUpload(
                    zoneName: zone, recordName: change.recordName, modifiedAt: change.modifiedAt
                ) {
                    queue.insert(PersonCopyKey(zoneName: zone, recordName: change.recordName))
                }
            case .delete:
                deleting.insert(change.recordName)
                let zones = copiesADeleteRemoves(of: people[change.recordName], recordName: change.recordName)
                    .filter { !retired.contains($0) }
                for zone in zones {
                    plan.deletes.append(RecordMapper.recordID(
                        recordName: change.recordName, zoneID: metadata.zoneID(forZoneName: zone)
                    ))
                }
                queue = queue.filter { $0.recordName != change.recordName }
                guard let person = people[change.recordName], isHandedOver(person) else { continue }
                for zone in handoverZones(of: person, modifiedAt: change.modifiedAt) where !retired.contains(zone) {
                    handovers.insert(PersonCopyKey(zoneName: zone, recordName: change.recordName))
                }
            }
        }

        queue = queue.filter { key in
            !retired.contains(key.zoneName) && people[key.recordName]?.deletedAt == nil && !deleting.contains(key.recordName)
                && people[key.recordName]?.hasNameToShare == true
        }
        for key in queue.sorted(by: { ($0.zoneName, $0.recordName) < ($1.zoneName, $1.recordName) }) {
            let id = RecordMapper.recordID(recordName: key.recordName, zoneID: metadata.zoneID(forZoneName: key.zoneName))
            knownTypes[id] = .person
            plan.saves.append(id)
            if !metadata.isKnown(zoneName: key.zoneName), id.zoneID.scope == .privateDatabase, !plan.zonesToSave.contains(id.zoneID) {
                plan.zonesToSave.append(id.zoneID)
            }
        }
        for key in handovers.sorted(by: { ($0.zoneName, $0.recordName) < ($1.zoneName, $1.recordName) }) {
            let id = RecordMapper.recordID(recordName: key.recordName, zoneID: metadata.zoneID(forZoneName: key.zoneName))
            knownTypes[id] = .person
            plan.saves.append(id)
        }
        updateMetadata { $0.personQueue = queue }

        for change in personChanges {
            let waiting = queue.contains { $0.recordName == change.recordName } || handovers.contains { $0.recordName == change.recordName }
            let removing = change.operation == .delete
                && !copiesADeleteRemoves(of: people[change.recordName], recordName: change.recordName).isEmpty
            if !waiting && !removing {
                forgetCopies(of: change.recordName, onlyIf: change.operation == .delete)
                try tracker.markSynced(
                    recordType: .person, recordName: change.recordName, sentModifiedAt: change.modifiedAt, systemFields: nil
                )
                // iCloud has this phone's word on a name taken over here, so there is nothing left to give back
                if change.operation == .delete, let id = UUID(uuidString: change.recordName) {
                    try takeWantedName(of: id, confirmedIn: nil)
                    tracker.claimedPlaceholders.confirm(id)
                }
            }
        }
    }

    /// True for a name that was taken over on this device. Only that is written to a group someone else
    /// shared. A friend who is simply deleted, even a name someone joined as, is only ever removed from
    /// your own groups, and nothing about them is sent anywhere else.
    func isHandedOver(_ person: PersonRecord) -> Bool {
        person.isNameTakenOver && tracker.claimedPlaceholders.person(for: person.id) != nil
    }

    /// True for a group other people are in: one someone else shared, or one of your own that you share.
    /// Their phones only hear that a name was taken over from the group's copy of it. A copy that is
    /// deleted says nothing: it is also what deleting a friend looks like, which is no reason for anyone
    /// else to lose the name.
    func isSharedWithOthers(_ zone: String) -> Bool {
        metadata.scope(forZoneName: zone) == .sharedDatabase || metadata.ownedShares?.contains(zone) == true
    }

    /// The groups of your own whose copy of a person a delete removes. For a name taken over here those
    /// are only the groups nobody else is in: in the others the copy stays, to say who took it.
    func copiesADeleteRemoves(of person: PersonRecord?, recordName: String) -> [String] {
        let stays = person.map { isHandedOver($0) } ?? false
        return metadata.privateZonesHoldingCopy(of: recordName).filter { !(stays && isSharedWithOthers($0)) }
    }

    /// The groups other people are in whose copy of a name taken over here does not say so yet. Copies in
    /// groups that are only yours are deleted instead, as any person's are. One where somebody else joined
    /// as the name is left as it is: the name is theirs there.
    func handoverZones(of person: PersonRecord, modifiedAt: Date) -> [String] {
        let leaving = metadata.pendingLeaves ?? []
        return metadata.zonesHoldingCopy(of: person.recordName).filter { zone in
            isSharedWithOthers(zone) && !metadata.isDetached(zoneName: zone) && !leaving.contains(zone)
                && metadata.copyNeedsUpload(zoneName: zone, recordName: person.recordName, modifiedAt: modifiedAt)
                && !isSomeoneElses(person, in: zone)
        }
    }

    /// Groups you are in. A profile that stayed back until it had a name has no copies to follow yet.
    private func zonesOfMe(_ recordName: String, people: [String: PersonRecord]) throws -> [String] {
        guard let person = people[recordName], person.kind == .me, metadata.zonesHoldingCopy(of: recordName).isEmpty else { return [] }
        return try tracker.context.fetch(FetchDescriptor<GroupRecord>())
            .filter { $0.deletedAt == nil && $0.memberIDs.contains(person.id) }
            .compactMap(\.zoneName)
            .filter { !metadata.isDetached(zoneName: $0) }
    }

    private func forgetCopies(of recordName: String, onlyIf condition: Bool) {
        guard condition else { return }
        updateMetadata { metadata in
            for zone in metadata.zonesHoldingCopy(of: recordName) {
                metadata.setCopy(nil, zoneName: zone, recordName: recordName)
            }
        }
    }

    /// The record to upload for a pending change, or nil when there is nothing to send any more.
    func outgoingRecord(for id: CKRecord.ID) throws -> CKRecord? {
        guard let type = try resolveType(of: id),
              let model = try type.modelType.find(recordName: id.recordName, in: tracker.context) else {
            return nil
        }
        let zone = id.zoneID.zoneName
        // a group kept as a local copy sends nothing, also not what was queued before it became one
        guard !metadata.isDetached(zoneName: zone) else { return nil }
        if type == .person {
            if let person = model as? PersonRecord, person.deletedAt != nil {
                // A name taken over here is deleted on this device, and its copy in a group other people
                // are in is saved once more to say who took it. Other phones read it as a person, so it
                // goes without the delete.
                guard isHandedOver(person), person.isDirty, person.pendingOperation == .delete,
                      handoverZones(of: person, modifiedAt: person.modifiedAt).contains(zone) else { return nil }
                var payload = person.syncPayload
                payload.deletedAt = nil
                let systemFields = metadata.copy(zoneName: zone, recordName: id.recordName)?.systemFields
                return RecordMapper.record(for: payload, in: id.zoneID, systemFields: systemFields)
            }
            guard model.deletedAt == nil, (model as? PersonRecord)?.hasNameToShare != false else { return nil }
            let queued = metadata.personQueue.contains(PersonCopyKey(zoneName: zone, recordName: id.recordName))
            guard queued || metadata.copyNeedsUpload(zoneName: zone, recordName: id.recordName, modifiedAt: model.modifiedAt) else {
                return nil
            }
            var payload = model.syncPayload
            if let person = model as? PersonRecord, person.kind == .placeholder {
                // each group is only told who joined as the name in it
                payload.fields.set("claimedByCloudUserID", whoJoined(as: person, in: zone))
            }
            let systemFields = metadata.copy(zoneName: zone, recordName: id.recordName)?.systemFields
            return RecordMapper.record(for: payload, in: id.zoneID, systemFields: systemFields)
        }
        guard model.isDirty, model.pendingOperation == .save else { return nil }
        let payload = model.syncPayload
        let record = RecordMapper.record(for: payload, in: id.zoneID, systemFields: model.systemFields)
        // a record the server has never seen holds no photo yet, whatever was remembered before
        let isNew = model.systemFields == nil
        attachments.attach(to: record, type: type, fields: payload.fields) { slot in
            isNew ? nil : metadata.attachmentOnServer(zoneName: zone, slot: slot)
        }
        return record
    }

    func resolveType(of id: CKRecord.ID) throws -> SyncRecordType? {
        if let known = knownTypes[id] { return known }
        for type in SyncRecordType.allCases {
            if try type.modelType.find(recordName: id.recordName, in: tracker.context) != nil {
                knownTypes[id] = type
                return type
            }
        }
        return nil
    }
}

extension PersonRecord {
    /// A name added by hand that an iCloud user joined as, deleted on this device.
    var isNameTakenOver: Bool {
        kind == .placeholder && claimedByCloudUserID != nil && deletedAt != nil
    }

    /// False for a profile still called "You", which would show to friends as a person named "You"
    /// and could replace the name this person chose on another device.
    fileprivate var hasNameToShare: Bool {
        kind != .me || name != String(localized: "You")
    }
}
