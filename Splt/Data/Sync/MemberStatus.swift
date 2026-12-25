import Foundation
import SpltCore

/// Whether a member has the group on their own phone, as far as this phone can tell.
enum MemberStatus: Equatable, Sendable {
    /// They have the group: it is you, or they accepted its iCloud share.
    case joined
    /// Added by name. They are not on Splt, or have not taken over this name yet.
    case notOnSplt
    /// On Splt, but they have not accepted this group's share, and no change of their own is in the
    /// group. Only the phone of the person who owns the group ever says this, because only it is sure
    /// to see everyone the share has.
    case notJoinedYet
    /// This phone cannot tell, so it says nothing.
    case unknown
}

/// The people who accepted a group's iCloud share, by iCloud user id. A person is one of them when their
/// id is the one made from such a user (`CloudIdentity`), or when their record names that user.
struct AcceptedParticipants: Equatable, Sendable {
    let userRecordNames: Set<String>
    private let personIDs: Set<PersonID>

    init(_ userRecordNames: Set<String>) {
        self.userRecordNames = userRecordNames
        personIDs = Set(userRecordNames.map(CloudIdentity.personID(forUserRecordName:)))
    }

    func contains(_ person: Person) -> Bool {
        if personIDs.contains(person.id) { return true }
        guard let user = person.claimedByCloudUserID else { return false }
        return userRecordNames.contains(user)
    }
}

/// What this phone knows about who a group is shared with. It comes from the group's iCloud share, stays
/// on this phone, and is never synced or put in a backup.
enum GroupShareState: Equatable, Sendable {
    /// Nothing to go on: iCloud is off, the share has not been read yet, or the group is only a local copy.
    case unknown
    /// The group is in your own iCloud and has no share, so nobody else has it.
    case notShared
    /// The group is shared. `isOwner` is true on the phone of the person whose iCloud holds it.
    /// `active` are the members the share does not list as accepted whose own changes are in the group
    /// all the same (`MemberActivity`). Sync fills it in on the owner's phone only, the one phone that
    /// would otherwise say they have not joined.
    case shared(accepted: AcceptedParticipants, isOwner: Bool, active: Set<PersonID> = [])
}

/// How many of a group's members have it, for a line such as "2 of 5 joined".
struct JoinedSummary: Equatable, Sendable {
    var joined: Int
    var total: Int

    var isEveryone: Bool { joined == total }
}

extension MemberStatus {
    /// The one rule for every member row. A wrong "not joined" is worse than saying nothing, so a real
    /// person only counts as not joined where this phone is sure: it owns the group and has either read
    /// the share or knows there is none. And a share that does not list someone is not believed over
    /// their own changes in the group: it may not list everyone who joined by a link.
    static func of(_ person: Person, share: GroupShareState) -> MemberStatus {
        if person.isMe { return .joined }
        // The share comes first. It is iCloud's own word on who accepted, while any member can rewrite a
        // person's record, so a record made to look like a name nobody joined as never hides someone
        // the share has.
        if case .shared(let accepted, _, _) = share, accepted.contains(person) { return .joined }
        // only a name nobody has joined as: someone who joined as a name is a person on iCloud like any
        // other, and is judged by the share
        if person.isWithoutTheApp { return .notOnSplt }
        switch share {
        case .unknown:
            return .unknown
        case .notShared:
            return person.canBeFoundInAShare ? .notJoinedYet : .unknown
        case .shared(let accepted, let isOwner, let active):
            if accepted.contains(person) { return .joined }
            // someone who joined may not be shown every other participant, so their phone stays quiet
            guard isOwner, person.canBeFoundInAShare else { return .unknown }
            // Their own changes are in the group, so they have had it on their phone, whatever the share
            // lists. That is not proof they still do, as access may have been taken away since, so it
            // never makes them joined. It only stops this phone saying they have not.
            return active.contains(person.id) ? .unknown : .notJoinedYet
        }
    }

    /// Still waiting to get the group: added by name, or on Splt without having joined it.
    var isWaiting: Bool { self == .notOnSplt || self == .notJoinedYet }

    /// Whether this person's item picks can only come from them, in the app, so picks sent in their name
    /// from a balance link are refused. A link's picks are for people who cannot open the group in Splt:
    /// someone added by name, or someone on Splt this phone knows has not joined. Where this phone cannot
    /// tell who has joined (iCloud off, the share not read yet, a phone that joined the group itself, or
    /// someone the share does not list whose own changes are in the group), anyone who may be on iCloud
    /// is taken to have joined, so a forged reply can never change the picks of a member who has the
    /// group. That is checked on the person, not the status: their record names an iCloud user
    /// (`claimedByCloudUserID`), or their id is one made from an iCloud user, which no member can take
    /// away by rewriting the record.
    func picksOnlyInApp(_ person: Person) -> Bool {
        switch self {
        case .joined: true
        case .notJoinedYet, .notOnSplt: false
        case .unknown: person.claimedByCloudUserID != nil || CloudIdentity.isDerived(person.id)
        }
    }
}

private extension Person {
    /// Whether a share's participant could ever be recognised as this person: by the iCloud user their
    /// record names, or by an id made from one. An older friend record with neither can never be matched,
    /// so "not joined yet" would stay on it for good, even after the friend joined as someone new.
    var canBeFoundInAShare: Bool {
        claimedByCloudUserID != nil || CloudIdentity.isDerived(id)
    }
}

extension GroupShareState {
    func status(of person: Person) -> MemberStatus {
        MemberStatus.of(person, share: self)
    }

    /// The members still waiting to get the group, in the order given.
    func waiting(among members: [Person]) -> [Person] {
        members.filter { status(of: $0).isWaiting }
    }

    /// Nil when this phone cannot tell for at least one member, since the count would be a guess.
    func summary(of members: [Person]) -> JoinedSummary? {
        let statuses = members.map(status(of:))
        guard !statuses.contains(.unknown) else { return nil }
        return JoinedSummary(joined: statuses.filter { $0 == .joined }.count, total: statuses.count)
    }
}

/// What was last read from a group's iCloud share, kept with sync's own bookkeeping (`SyncMetadata`).
struct ShareReading: Codable, Hashable, Sendable {
    /// False when the group is in your own iCloud and has no share.
    var isShared: Bool
    /// True when the group is in this person's own iCloud.
    var isOwner: Bool
    /// The iCloud user ids of everyone who accepted, with the owner and this phone's own user.
    var accepted: Set<String>
    /// When iCloud last changed the share, so a reading that was on its way longer never replaces a newer one.
    var modifiedAt: Date?
    /// When iCloud made the share, by its own clock. A group that was shared, stopped and shared again has
    /// a new share, and what people did under the old one says nothing about who has this one
    /// (`MemberActivity`). Nil for a reading saved before this was kept, which is read as before.
    var createdAt: Date?
    /// True when anyone with the link can join. Nil when only invited people can, and for a reading saved
    /// before this was kept, so a link is only ever said to have closed when it was read as open.
    var isOpen: Bool?

    /// A group in your own iCloud that has no share.
    static let notShared = ShareReading(isShared: false, isOwner: true, accepted: [], modifiedAt: nil)

    init(
        isShared: Bool, isOwner: Bool, accepted: Set<String>, modifiedAt: Date?, createdAt: Date? = nil,
        isOpen: Bool = false
    ) {
        self.isOpen = isOpen ? true : nil
        self.isShared = isShared
        self.isOwner = isOwner
        self.accepted = accepted
        self.modifiedAt = modifiedAt
        self.createdAt = createdAt
    }

    /// Reads a share's participants. The owner always counts, and so does this phone's own user, who has
    /// the group or the share would not be here.
    init(
        participants: [ParticipantSnapshot], isOwner: Bool, myUserRecordName: String, modifiedAt: Date?,
        createdAt: Date? = nil, isOpen: Bool = false
    ) {
        var accepted: Set<String> = [myUserRecordName]
        for participant in participants where participant.hasJoined || participant.isOwner {
            if let name = participant.userRecordName { accepted.insert(name) }
        }
        self.init(
            isShared: true, isOwner: isOwner, accepted: accepted, modifiedAt: modifiedAt, createdAt: createdAt,
            isOpen: isOpen
        )
    }

    /// Whether the invite link people were given has stopped working since `earlier` was read: the group
    /// is not shared any more, its link was closed, or it was shared anew, which gives it another link.
    func hasEndedLink(of earlier: ShareReading) -> Bool {
        guard earlier.isShared else { return false }
        if !isShared || (earlier.isOpen == true && isOpen != true) { return true }
        // two answers about one share can give its date a hair apart
        guard let old = earlier.createdAt, let new = createdAt else { return false }
        return abs(new.timeIntervalSince(old)) > 1
    }

    var state: GroupShareState { state(active: []) }

    /// `active` are the members whose own changes are in the group (`MemberActivity`). It only counts
    /// for a shared group: with no share nobody else has it, whatever its activity holds.
    func state(active: Set<PersonID>) -> GroupShareState {
        isShared ? .shared(accepted: AcceptedParticipants(accepted), isOwner: isOwner, active: active) : .notShared
    }
}
