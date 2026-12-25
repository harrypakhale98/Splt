import Foundation
import SpltCore

// Kept apart from `Person` itself, which is also built where there is no sync code (Tools/TextBench).
extension Person {
    /// Whether `claimant` can take this person over, so that everything added for them moves to the claimant.
    /// A name nobody has joined as can be taken by anyone. One an iCloud user has joined as is that user's
    /// alone: they can still take it from another of their devices, after a reinstall or when they join
    /// again, and nobody else can.
    func canBeTakenOver(by claimant: Person?) -> Bool {
        guard isPlaceholder else { return false }
        guard let owner = claimedByCloudUserID else { return true }
        return claimant?.isCloudUser(owner) ?? false
    }

    /// Whether this person is that iCloud user: their record names the user, or their id is the one made
    /// from the user (`CloudIdentity`), which holds even before the record says so.
    func isCloudUser(_ userRecordName: String) -> Bool {
        claimedByCloudUserID == userRecordName || CloudIdentity.personID(forUserRecordName: userRecordName) == id
    }
}

extension DataServices {
    /// The same for one group. Who joined as a name is known group by group (`ClaimedPlaceholders.joined`): a
    /// name someone joined as in another group is still free in this one.
    func canBeTakenOver(_ person: Person, in group: GroupID, by claimant: Person?) -> Bool {
        var here = person
        here.claimedByCloudUserID = claimedPlaceholders.whoJoined(
            as: person.id.description, in: group.description, recordSays: person.claimedByCloudUserID
        )
        return here.canBeTakenOver(by: claimant)
    }
}
