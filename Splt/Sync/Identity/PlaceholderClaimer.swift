import Foundation
import SpltCore
import SwiftData

enum ClaimError: Error, Equatable {
    /// Not a name added by hand, or one a different iCloud user has already joined as in every group that has it.
    case notAPlaceholder
    case unknownPerson
    /// Both people appear in the same expense or payment, so their shares cannot be merged automatically.
    case bothInSameRecord(Int)
}

/// Lets a real participant take over a placeholder, for example "Sam" added by name before Sam joined.
/// Every reference to the placeholder is rewritten to the participant and the placeholder is deleted.
/// In a group where somebody else joined as the placeholder it is theirs, and nothing there is touched.
@MainActor
struct PlaceholderClaimer {
    let tracker: ChangeTracker

    /// Returns how many records now point at the participant.
    @discardableResult
    func claim(placeholder: PersonID, by participant: PersonID) throws -> Int {
        let context = tracker.context
        guard let old = try PersonRecord.find(recordName: placeholder.description, in: context), old.deletedAt == nil else {
            throw ClaimError.unknownPerson
        }
        guard old.kind == .placeholder else { throw ClaimError.notAPlaceholder }
        guard let new = try PersonRecord.find(recordName: participant.description, in: context), new.deletedAt == nil else {
            throw ClaimError.unknownPerson
        }
        // Someone has joined as this name already, so it is a person on Splt now, whatever its kind still says.
        // Only that same iCloud user takes it over: from a second device, after a reinstall or on joining again.
        let claimant = Person(new)
        // Only in a group still on this device. What a group that has gone said about the name is kept, and
        // is no way to take it any more: nothing is left there to move.
        let live = Set(try context.fetch(FetchDescriptor<GroupRecord>(predicate: #Predicate { $0.deletedAt == nil })).compactMap(\.zoneName))
        let joined = tracker.claimedPlaceholders.joined(as: old.recordName).filter { live.contains($0.key) }
        let groupsOfOthers = Set(joined.filter { !claimant.isCloudUser($0.value) }.keys)
        guard Person(old).canBeTakenOver(by: claimant) || groupsOfOthers.count < joined.count else {
            throw ClaimError.notAPlaceholder
        }
        // The iCloud user who is taking the name, when the claimant is one. It is written on the name, which
        // then stays in the groups other people shared, so that their phones know whose it is: nobody else
        // can take it there, and the name goes from their lists.
        let user = old.claimedByCloudUserID.flatMap { claimant.isCloudUser($0) ? $0 : nil }
            ?? new.claimedByCloudUserID ?? joined.values.first(where: claimant.isCloudUser)
        let records = groupsOfOthers.isEmpty ? nil : try tracker.allNonPersonRecords().filter { record in
            record.zoneName.map(groupsOfOthers.contains) != true
        }
        let rewrite = try ReferenceRewriter(tracker: tracker)
            .rewriteNoting(from: placeholder.rawValue, to: participant.rawValue, in: records)
        switch rewrite.result {
        case .blocked(let records):
            throw ClaimError.bothInSameRecord(records)
        case .rewritten(let count):
            if let user {
                // kept until iCloud has taken this phone's word for it: see `ClaimHandBack`
                tracker.claimedPlaceholders.noteUnconfirmed(
                    .init(claimant: participant.rawValue, user: user, moved: rewrite.moved), for: placeholder.rawValue
                )
                old.claimedByCloudUserID = user
            }
            tracker.tombstone(old)
            if new.contactHint == nil, let hint = old.contactHint {
                new.contactHint = hint
                tracker.recordEdit(new)
            }
            try tracker.save()
            // remembered here, so a record that still names the placeholder when it arrives later is moved over too
            tracker.claimedPlaceholders.record(placeholder.rawValue, claimedBy: participant.rawValue)
            return count
        }
    }
}
