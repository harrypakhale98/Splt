import Foundation
import SpltCore
import SwiftData

/// Two people can tap the same name before either phone has heard of the other. Each phone moves the
/// name's history to its own person. The group's copy of the name is one record in iCloud, and iCloud
/// takes only one phone's save of it: that phone's person keeps the name. The other phone finds the
/// winner written on the copy, and gives back what it moved, so that the history ends up with one person
/// on every phone instead of split between two.
///
/// That is settled group by group. The copy belongs to one group, and anyone in that group can write it, so
/// it only says whose the name is there. What was moved in another group stays moved.
///
/// Only records that are still as the claim left them are given back. One that has changed since holds
/// somebody's newer version, and that version stands.
@MainActor
struct ClaimHandBack {
    let tracker: ChangeTracker

    /// Moves what `claim` took for `placeholder` in one group on to the person `user` is. The name is left
    /// deleted here. When the claim stands in no other group, this device stops treating the name as its own
    /// and nothing more is sent for it. `standsElsewhere` when another group has the name and nobody else
    /// has it there.
    func handBack(
        _ placeholder: PersonRecord, claim: ClaimedPlaceholders.Unconfirmed, to user: String, in zone: String,
        standsElsewhere: Bool
    ) throws {
        let winner = CloudIdentity.personID(forUserRecordName: user).rawValue
        let rewriter = ReferenceRewriter(tracker: tracker)
        if winner != claim.claimant, claim.wanted?.zone == zone {
            // the name went to someone else here, so it is not what this person is called
            tracker.claimedPlaceholders.dropNameWanted(for: placeholder.id)
        }
        var movedElsewhere: [ClaimedPlaceholders.Unconfirmed.Moved] = []
        for moved in claim.moved {
            guard let type = SyncRecordType(rawValue: moved.type),
                  let record = try type.modelType.find(recordName: moved.recordName, in: tracker.context) else { continue }
            guard record.zoneName == zone else {
                movedElsewhere.append(moved)
                continue
            }
            guard winner != claim.claimant, !record.modifiedAt.isLaterEdit(than: moved.stamp), !moved.stamp.isLaterEdit(than: record.modifiedAt) else {
                continue
            }
            switch moved.undo {
            case .rename:
                // blocked when the winner already has an amount of their own in it: it stays as it is
                try rewriter.rewrite(from: claim.claimant, to: winner, in: [record])
            case .restore(let before):
                record.applySyncFields(before.fields)
                tracker.recordEdit(record)
                try rewriter.rewrite(from: placeholder.id, to: winner, in: [record])
            case .remove:
                if record.deletedAt == nil { tracker.tombstone(record) }
            }
        }
        guard movedElsewhere.isEmpty, !standsElsewhere else {
            try tracker.save()
            tracker.claimedPlaceholders.keepUnconfirmed(movedElsewhere, for: placeholder.id)
            return
        }
        placeholder.claimedByCloudUserID = user
        placeholder.isDirty = false
        placeholder.pendingOperation = nil
        try tracker.save()
        tracker.claimedPlaceholders.forget(placeholder.id)
    }
}
