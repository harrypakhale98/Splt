import CloudKit
import Foundation
import SwiftData

/// A copy of a person that lost to their delete on this device, kept for the length of one fetch.
struct HeldCopy {
    var payload: SyncPayload
    var key: PersonCopyKey
    var id: CKRecord.ID
}

/// Deleting a friend only removes them from this person's own iCloud data, so the groups other people
/// share keep their copy. A copy is older than the delete and loses to it, which is right while nothing
/// needs the person. It is wrong once a group lists them again: a group this person left and joined
/// again, or one where another phone, offline at the time, added them back. Its expenses would be shown
/// with nobody's name. So the group arriving brings the person back, not the copy.
extension SyncStoreAdapter {
    /// Brings back the people deleted on this device that one of `groups`, which arrived in this fetch and is
    /// live here, lists. Nothing is sent for it: every phone that gets the group does the same. Returns the
    /// copies that were taken as they are, which need no answer.
    ///
    /// Left deleted are a name taken over on this device, whose history is with someone else now, and a
    /// name this device let go when someone joined as it, which `settleTakenNames` looks after.
    func bringBackDeletedPeople(listedBy groups: [String], held: [String: HeldCopy]) throws -> [CKRecord.ID] {
        guard !groups.isEmpty else { return [] }
        let context = tracker.context
        var members: Set<UUID> = []
        for name in Set(groups) {
            guard let group = try GroupRecord.find(recordName: name, in: context), group.deletedAt == nil else { continue }
            members.formUnion(group.memberIDs)
        }
        let swept = metadata.sweptNames ?? []
        let claims = tracker.claimedPlaceholders
        var taken: [HeldCopy] = []
        var changed = false
        for member in members.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let person = try PersonRecord.find(recordName: member.uuidString, in: context), person.deletedAt != nil,
                  person.kind != .me, claims.person(for: person.id) == nil, !swept.contains(person.recordName) else { continue }
            if person.isDirty {
                // the delete never left this device: it is taken back, and the person goes out as they are here
                person.deletedAt = nil
                person.pendingOperation = .save
                changed = true
            } else if let copy = held[person.recordName] {
                // the group's own copy came with it, and is what the others see
                taken.append(copy)
            } else {
                person.deletedAt = nil
                // The date on them is that of the delete, which says nothing about the person. Left as it is,
                // it would send this device's version over every copy the groups hold.
                let copies = metadata.zonesHoldingCopy(of: person.recordName)
                    .compactMap { metadata.copy(zoneName: $0, recordName: person.recordName)?.sentModifiedAt }
                if let newest = copies.max(), person.modifiedAt.isLaterEdit(than: newest) {
                    person.modifiedAt = newest
                }
                changed = true
            }
        }
        if changed { try tracker.save() }
        guard !taken.isEmpty else { return [] }
        try tracker.applyRemote(taken.map(\.payload))
        let keys = Set(taken.map(\.key))
        updateMetadata { $0.personQueue.subtract(keys) }
        return taken.map(\.id)
    }
}
