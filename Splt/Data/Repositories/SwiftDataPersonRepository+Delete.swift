import Foundation
import SpltCore
import SwiftData

extension SwiftDataPersonRepository {
    func canDelete(_ id: PersonID) throws -> Bool {
        guard let person = try env.personRecord(id), person.kind != .me else { return false }
        let groups = try env.context.fetch(FetchDescriptor<GroupRecord>())
        // the cheap question first: nearly every friend is in a group
        guard !groups.contains(where: { $0.deletedAt == nil && $0.memberIDs.contains(id.rawValue) }) else { return false }
        let deletedGroups = Set(groups.filter { $0.deletedAt != nil }.map(\.recordName))
        return try !env.tracker.allNonPersonRecords().contains { record in
            guard !(record is GroupRecord), Self.countsAsShared(record) else { return false }
            // what a deleted group held is gone with it
            if let zone = record.zoneName, deletedGroups.contains(zone) { return false }
            return record.syncFields.referencedUUIDs.contains(id.description)
        }
    }

    /// Whether naming someone in this record keeps them. A deleted expense and an undone payment do, since
    /// both can be put back. In the activity, being added to a group, joining it or being taken off it doesn't:
    /// that is all a name added by mistake leaves behind. A reminder they were sent, or anything they did, does.
    private static func countsAsShared(_ record: any SyncTracked) -> Bool {
        switch record {
        case is ExpenseRecord, is PaymentRecord:
            return true
        case let entry as ActivityRecord:
            let kind = ActivityKind(rawValue: entry.kindRaw)
            return entry.deletedAt == nil && kind != .memberAdded && kind != .memberJoined && kind != .memberRemoved
        default:
            return record.deletedAt == nil
        }
    }

    func delete(_ id: PersonID) throws {
        guard let record = try env.personRecord(id) else { return }
        // looked at again: something with them in it may have synced in since the button was shown
        guard try canDelete(id) else { throw DataError.personInUse(id) }
        env.tracker.tombstone(record)
        try env.save()
    }
}
