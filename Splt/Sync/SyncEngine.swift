import CloudKit
import Foundation
import SpltCore

/// A group ready to be handed to the system invite sheet.
struct GroupShare {
    let share: CKShare
    let container: CKContainer
    let groupName: String

    /// The link people can open to join, once the share is saved.
    var url: URL? { share.url }
    /// True when anyone with the link can join, not only the people invited by name.
    var isOpenToAnyoneWithLink: Bool { share.publicPermission != .none }
}

/// After joining, who the person joining takes over: someone added by name the invite was made for,
/// or whoever they pick from those still waiting.
enum JoinAs: Hashable, Sendable {
    case person(PersonID)
    case askWho

    /// What an invitation the system hands over asks: a plain iCloud link, opened from a message, a
    /// code or the system's sharing sheet. Nothing in it says who it is for, so the person joining
    /// picks, as after an invite for the whole group chat. Otherwise someone the owner had added by
    /// name would land in the group as a second person.
    static let fromSystem: JoinAs = .askWho
}

/// An invitation a person opened, as the system hands it to the app.
struct ShareInvitation: Sendable {
    let metadata: CKShare.Metadata?
    /// The group's name as its share says, once the invite has been read from iCloud.
    let groupName: String?
    /// Who shared the group, as its share says. Nil when the share gives no name.
    let sharedBy: String?
    /// An iCloud invite link whose metadata is fetched before accepting, for a link that came from
    /// Splt's own invite page instead of the system.
    let shareURL: URL?
    /// Who the person joining becomes: the one the invite was made for, or whoever they pick.
    let claim: JoinAs?

    /// With no claim given this is an invitation the system handed over (`JoinAs.fromSystem`).
    init(metadata: CKShare.Metadata, claim: JoinAs? = .fromSystem) {
        self.metadata = metadata
        self.groupName = nil
        self.sharedBy = nil
        self.shareURL = nil
        self.claim = claim
    }

    /// An invite link from Splt's invite page, made for one person.
    init(shareURL: URL, claim: JoinAs?) {
        self.metadata = nil
        self.groupName = nil
        self.sharedBy = nil
        self.shareURL = shareURL
        self.claim = claim
    }

    /// An invite link that was read from iCloud, before anything is joined. The group's name and who
    /// shared it come from the share itself. A link can be written by anyone, so nothing it says about
    /// the group is shown.
    init(reading metadata: CKShare.Metadata, from url: URL, claim: JoinAs?) {
        self.metadata = metadata
        self.groupName = Self.shown(metadata.share[CKShare.SystemFieldKey.title] as? String)
        self.sharedBy = Self.shown(metadata.ownerIdentity.nameComponents?.formatted(.name(style: .medium)))
        self.shareURL = url
        self.claim = claim
    }

    /// An invite link as read, without CloudKit metadata, for fakes and tests.
    init(shareURL: URL, claim: JoinAs?, groupName: String?, sharedBy: String?) {
        self.metadata = nil
        self.groupName = Self.shown(groupName)
        self.sharedBy = Self.shown(sharedBy)
        self.shareURL = shareURL
        self.claim = claim
    }

    /// An invitation without CloudKit metadata, for fakes and tests.
    init(groupName: String?) {
        self.metadata = nil
        self.groupName = groupName
        self.sharedBy = nil
        self.shareURL = nil
        self.claim = nil
    }

    /// The link to read this invitation from again, if it has one.
    var link: URL? { shareURL ?? metadata?.share.url }

    /// One line of plain text, of a length an alert can show. Whoever shared the group wrote it, so it is
    /// cleaned first (`String.onOneLine`). Nil when there is nothing to show.
    private static func shown(_ text: String?) -> String? {
        // cut by length too: one character can carry enough combining marks to stop the app when it's drawn
        let line = String((text ?? "").onOneLine.prefix(60)).cut(toUnits: 60 * 20)
        return line.isEmpty ? nil : line
    }
}

/// What the app asks of sync. The CloudKit engine implements it for signed builds and
/// the no-op engine keeps the simulator, previews, tests and unsigned builds fully offline.
@MainActor
protocol SyncEngine: AnyObject {
    var status: SyncStatus { get }
    /// Yields the current status first, then every change.
    var statusUpdates: AsyncStream<SyncStatus> { get }

    func start() async
    func stop() async
    /// Uploads local changes now instead of waiting for the system to schedule it.
    func sendChanges() async throws
    /// Downloads remote changes now.
    func fetchChanges() async throws
    /// Prepares the group for the invite sheet, creating the share on first use. With
    /// `anyoneWithLink` the owner's share is opened so its link works for anyone who has it.
    /// Someone who joined the group only gets its share with `anyoneWithLink`, for the link.
    func share(group: GroupID, anyoneWithLink: Bool) async throws -> GroupShare
    /// The share of a group in your own iCloud that is already shared, for the sheet that manages who has
    /// access. It never makes a share: a group that is not shared any more throws `SyncError.notSharedByYou`,
    /// and a share that cannot be read throws why. Opening that sheet must not share a group again that
    /// was stopped being shared from another device.
    func existingShare(of group: GroupID) async throws -> GroupShare
    /// True when the group is in your own iCloud, already shared, and only invited people can join.
    /// Sharing it with `anyoneWithLink` would open it, so the link screen asks before it does.
    func isSharedInviteOnly(group: GroupID) async throws -> Bool
    func accept(_ invitation: ShareInvitation) async throws
    /// Reads an iCloud invite link, as the system does when someone taps one.
    func shareMetadata(for url: URL) async throws -> CKShare.Metadata
    /// Reads an iCloud invite link into an invitation that says which group it is and who shared it, so
    /// the person can be asked before anything is joined.
    func invitation(for url: URL, claim: JoinAs?) async throws -> ShareInvitation
    /// Leaves a group someone else shared. A group in your own iCloud is not affected.
    func leave(group: GroupID) async throws
    /// True when the group is in your own iCloud and shared with others. Stopping is done in the invite
    /// sheet, or by deleting the group. With no network the last known answer is used.
    func isSharedByMe(group: GroupID) async -> Bool
    /// The groups other people shared with you, as last known. You leave those; your own you delete.
    var groupsSharedWithMe: Set<GroupID> { get }
    /// The groups in your own iCloud last known to be shared with others, from what is saved here. It
    /// never asks the network, so a list can ask it for every group at once.
    var groupsSharedByMe: Set<GroupID> { get }
    /// True once this device has fetched everything iCloud holds, on this launch or an earlier one.
    /// Until then groups from iCloud may still be on their way. True for an engine that does not sync.
    var hasFetchedOnce: Bool { get }
}

extension SyncEngine {
    var hasFetchedOnce: Bool { true }

    func shareMetadata(for url: URL) async throws -> CKShare.Metadata {
        throw SyncError.unavailable
    }

    func invitation(for url: URL, claim: JoinAs?) async throws -> ShareInvitation {
        ShareInvitation(reading: try await shareMetadata(for: url), from: url, claim: claim)
    }
}
