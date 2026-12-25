import Foundation

/// Why a sync request could not be carried out.
enum SyncError: LocalizedError, Equatable, Sendable {
    /// This build or this account cannot sync.
    case unavailable
    case groupNotFound
    /// A group someone else shared has no share any more. Only they can share it again.
    case notShared
    /// A group in your own iCloud is not shared, so there is no access to manage.
    case notSharedByYou
    case invalidInvitation
    /// Sync is still starting or the account is not ready.
    case notReady
    /// The group is shared invite-only and only its owner can open the link to anyone.
    case linkNotOpen
    /// The system invite sheet is only for the person who shared the group.
    case ownerInvites
    /// Nobody is signed in to iCloud, so an invitation cannot be accepted.
    case noAccount
    /// iCloud is restricted on this device, so an invitation cannot be accepted.
    case restricted
    /// The group is a local copy that is never uploaded: it stayed on the device after a switch to
    /// another iCloud account, or its data was deleted in the iCloud storage settings.
    case notInThisAccount

    var errorDescription: String? {
        switch self {
        case .unavailable:
            String(localized: "iCloud sync isn't available in this build.")
        case .groupNotFound:
            String(localized: "That group couldn't be found. If someone else shared it, ask them for a new invite.")
        case .notShared:
            String(localized: "This group isn't shared anymore. Ask the person who shared it to share it again.")
        case .notSharedByYou:
            String(localized: "This group isn't shared.")
        case .invalidInvitation:
            String(localized: "This invite isn't valid anymore. Ask for a new one.")
        case .notReady:
            String(localized: "Sync is still getting ready. Try again in a moment.")
        case .linkNotOpen:
            String(localized: "Only the person who shared this group can make a link anyone can join. Ask them to send the invite.")
        case .ownerInvites:
            String(localized: "Only the person who shared this group can manage who has access. Ask them to change it.")
        case .noAccount:
            String(localized: "Sign in to iCloud in the Settings app, then open the invite again.")
        case .restricted:
            String(localized: "iCloud is restricted on this iPhone, so shared groups can't be joined here.")
        case .notInThisAccount:
            String(localized: "This group is only on this iPhone. It isn't in your iCloud, so it can't be shared.")
        }
    }
}
