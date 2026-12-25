import Foundation
import Observation
import SpltCore

/// Changes a friend's name, and the phone number or email this iPhone keeps for them.
@MainActor
@Observable
final class EditFriendModel {
    let friend: Person
    var name: String
    var contact: String
    var errorMessage: String?

    @ObservationIgnored private let people: any PersonRepository

    init(friend: Person, services: DataServices) {
        self.friend = friend
        name = friend.name
        contact = friend.contactHint ?? ""
        people = services.people
    }

    /// False for a friend on Splt. Their own iPhone sends its name out again over any other, so a new one
    /// typed here would last only until the next sync.
    var canRename: Bool { Self.canRename(friend) }

    /// Someone added by name can always be renamed while nobody has joined as them. Their id says nothing:
    /// a restored backup gives everyone in it an id with the same mark as an iCloud user's
    /// (`CloudIdentity.isDerived`). Anyone else can be renamed unless they are known to be on Splt, by
    /// their record or by that mark.
    static func canRename(_ friend: Person) -> Bool {
        friend.isWithoutTheApp || (friend.claimedByCloudUserID == nil && !CloudIdentity.isDerived(friend.id))
    }

    /// Something typed that no message could be sent to. What was saved before is left as it is.
    var isContactUnreadable: Bool {
        !contact.tidied.isEmpty && isContactChanged && InvitePersonModel.Recipient(contactHint: contact) == nil
    }

    private var isContactChanged: Bool { contact.tidied != (friend.contactHint ?? "").tidied }
    private var isNameChanged: Bool { canRename && name.tidied != friend.name }

    var hasChanges: Bool { isNameChanged || isContactChanged }
    var canSave: Bool { !(canRename && name.tidied.isEmpty) && !isContactUnreadable }

    /// Writes only what was changed, onto the friend as they are now: a new name may have synced in
    /// meanwhile. Returns true once there is nothing left to save.
    func save() -> Bool {
        guard canSave else { return false }
        do {
            if isNameChanged {
                guard var current = try people.person(id: friend.id) else { throw DataError.notFound("person \(friend.id)") }
                current.name = name.tidied
                try people.update(current)
            }
            if isContactChanged {
                try people.setContact(contact.tidied.isEmpty ? nil : contact.tidied, for: friend.id)
            }
            return true
        } catch {
            errorMessage = String(localized: "Something went wrong. Try again.")
            return false
        }
    }
}
