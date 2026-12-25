import CloudKit
import Foundation
import SpltCore

enum DatabaseScope: String, Codable, Hashable, Sendable, CaseIterable {
    /// Groups you created.
    case privateDatabase
    /// Groups other people shared with you.
    case sharedDatabase
}

struct ZoneInfo: Codable, Hashable, Sendable {
    var ownerName: String
    var scope: DatabaseScope
}

/// A person is one local record but uploads as a copy into every group zone that mentions them.
/// This is what the last upload of one copy looked like.
struct PersonCopy: Codable, Hashable, Sendable {
    var systemFields: Data?
    var sentModifiedAt: Date
}

struct PersonCopyKey: Codable, Hashable, Sendable {
    var zoneName: String
    var recordName: String
}

/// What sync remembers between launches that the data store does not hold.
struct SyncMetadata: Codable, Equatable, Sendable {
    /// The iCloud user the local sync state belongs to.
    var userRecordName: String?
    var zones: [String: ZoneInfo] = [:]
    var personCopies: [String: [String: PersonCopy]] = [:]
    /// Person copies that still have to be uploaded.
    var personQueue: Set<PersonCopyKey> = []
    /// Groups that stay on the device as local copies and are not uploaded: left by the previous iCloud
    /// account, or gone from iCloud without this device having deleted them.
    /// Optional so that metadata saved before this field existed still loads.
    var detachedZones: Set<String>?
    /// Shared groups this person left, waiting for their last changes to reach the others.
    /// Optional for the same reason.
    var pendingLeaves: Set<String>?
    /// Groups in your own iCloud last known to be shared with others. Optional for the same reason.
    var ownedShares: Set<String>?
    /// Shared groups whose invitation was accepted on this device before the group itself was here, so
    /// joining can finish when it arrives. Optional for the same reason.
    var pendingJoins: Set<String>?
    /// Shared groups that arrived without this person, with no removal here yet. A fetch comes in pages, and
    /// the group's change can come a page before the note that the owner removed them, so the join is only
    /// repaired once the shared database's fetch has ended. A group whose invitation was accepted waits
    /// here too while only the row that made it says this person was on its list: their own join from
    /// another device may be a page behind. Optional for the same reason.
    var membershipAfterFetch: Set<String>?
    /// The photo the server holds in each asset field, per group zone and then per slot
    /// (`AttachmentSync.slot`), so an unchanged photo is not uploaded again. Optional for the same reason.
    var attachmentsOnServer: [String: [String: String]]?
    /// `RecordSchema.signature` of the version that last had every record read its way. Nil or different
    /// means the groups have to be read once more. Optional for the same reason.
    var readSchema: String?
    /// While a fetch that began with no saved state is under way: the zones this device knew were in iCloud
    /// that the server has not listed yet. Kept here so a fetch cut short by the app closing still decides
    /// which groups are gone once it finishes. Optional for the same reason.
    var unlistedZones: [DatabaseScope: Set<String>]?
    /// What each group's iCloud share last said about who accepted it, per group zone. It only ever lives
    /// here: it is not a synced field and not in a backup. A zone with no entry has not had its share read
    /// by this version yet. Optional for the same reason.
    var shareReadings: [String: ShareReading]?
    /// Names this device took off its own list because someone joined as them elsewhere. These come back
    /// when a group lists them or a record names them after all. A friend the person deleted is not one of
    /// them, and comes back another way. Optional for the same reason.
    var sweptNames: Set<String>?

    func isDetached(zoneName: String) -> Bool {
        detachedZones?.contains(zoneName) == true
    }

    func zoneID(forZoneName name: String) -> CKRecordZone.ID {
        let owner = zones[name]?.ownerName ?? CKCurrentUserDefaultName
        return CKRecordZone.ID(zoneName: name, ownerName: owner)
    }

    func scope(forZoneName name: String) -> DatabaseScope {
        zones[name]?.scope ?? .privateDatabase
    }

    /// The groups other people shared with you.
    var groupsSharedWithMe: Set<GroupID> {
        Set(zones.keys.filter { zoneID(forZoneName: $0).scope == .sharedDatabase }.compactMap {
            UUID(uuidString: $0).map(GroupID.init(rawValue:))
        })
    }

    /// The groups in your own iCloud last known to be shared with others.
    var groupsSharedByMe: Set<GroupID> {
        Set((ownedShares ?? []).compactMap { UUID(uuidString: $0).map(GroupID.init(rawValue:)) })
    }

    func isKnown(zoneName: String) -> Bool {
        zones[zoneName] != nil
    }

    func copy(zoneName: String, recordName: String) -> PersonCopy? {
        personCopies[zoneName]?[recordName]
    }

    /// True when the zone has no copy of the person yet, or the copy is older than `modifiedAt`.
    func copyNeedsUpload(zoneName: String, recordName: String, modifiedAt: Date) -> Bool {
        guard let copy = copy(zoneName: zoneName, recordName: recordName) else { return true }
        return modifiedAt.isLaterEdit(than: copy.sentModifiedAt)
    }

    mutating func setCopy(_ copy: PersonCopy?, zoneName: String, recordName: String) {
        personCopies[zoneName, default: [:]][recordName] = copy
        if personCopies[zoneName]?.isEmpty == true {
            personCopies[zoneName] = nil
        }
    }

    func zonesHoldingCopy(of recordName: String) -> [String] {
        personCopies.filter { $0.value[recordName] != nil }.map(\.key).sorted()
    }

    /// Copies in zones of your own private database. Deleting a person only removes these, never a
    /// copy in someone else's shared group.
    func privateZonesHoldingCopy(of recordName: String) -> [String] {
        zonesHoldingCopy(of: recordName).filter { scope(forZoneName: $0) == .privateDatabase }
    }

    func attachmentOnServer(zoneName: String, slot: String) -> String? {
        attachmentsOnServer?[zoneName]?[slot]
    }

    /// Records what the server now holds in some slots of a zone: a photo name, or nil when the slot is empty or unknown.
    mutating func setAttachments(_ slots: [String: String?], zoneName: String) {
        guard !slots.isEmpty else { return }
        var zone = attachmentsOnServer?[zoneName] ?? [:]
        for (slot, name) in slots {
            zone[slot] = name
        }
        var all = attachmentsOnServer ?? [:]
        all[zoneName] = zone.isEmpty ? nil : zone
        attachmentsOnServer = all.isEmpty ? nil : all
    }

    /// What this phone knows about who each group is shared with. A group kept as a local copy is not
    /// in iCloud for this account, so nothing is known about it. A group that is not listed here at all
    /// has no zone yet. `active` are, per group zone, the members whose own changes are in the group
    /// (`MemberActivity`), which is read from the store and never kept here.
    func shareStates(active: [String: Set<PersonID>] = [:]) -> [GroupID: GroupShareState] {
        var states: [GroupID: GroupShareState] = [:]
        for zone in detachedZones ?? [] {
            if let id = GroupID(uuidString: zone) { states[id] = .unknown }
        }
        for zone in zones.keys {
            guard let id = GroupID(uuidString: zone) else { continue }
            states[id] = shareReadings?[zone]?.state(active: active[zone] ?? []) ?? .unknown
        }
        return states
    }

    mutating func forget(zoneName: String) {
        shareReadings?[zoneName] = nil
        attachmentsOnServer?[zoneName] = nil
        zones[zoneName] = nil
        personCopies[zoneName] = nil
        personQueue = personQueue.filter { $0.zoneName != zoneName }
        pendingLeaves?.remove(zoneName)
        ownedShares?.remove(zoneName)
        pendingJoins?.remove(zoneName)
        membershipAfterFetch?.remove(zoneName)
    }
}
