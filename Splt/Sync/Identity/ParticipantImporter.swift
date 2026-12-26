import CloudKit
import Foundation
import SpltCore

/// A person in a CloudKit share, reduced to what Splt needs.
struct ParticipantSnapshot: Equatable, Sendable {
    var userRecordName: String?
    var displayName: String?
    /// Email addresses and phone numbers the person was invited with.
    var contactHints: [String]
    var isCurrentUser: Bool
    var hasJoined: Bool
    /// The person whose iCloud holds the group. They have it whatever the share says of them.
    var isOwner = false
}

enum ParticipantMapper {
    static func snapshots(from share: CKShare) -> [ParticipantSnapshot] {
        share.participants.map { participant in
            let identity = participant.userIdentity
            let recordName = identity.userRecordID?.recordName
            let isCurrent = participant == share.currentUserParticipant || recordName == CKCurrentUserDefaultName
            let hints = [identity.lookupInfo?.emailAddress, identity.lookupInfo?.phoneNumber].compactMap { $0 }
            return ParticipantSnapshot(
                userRecordName: recordName == CKCurrentUserDefaultName ? nil : recordName,
                displayName: identity.nameComponents.map { $0.formatted(.name(style: .medium)) }.flatMap { $0.isEmpty ? nil : $0 },
                contactHints: hints,
                isCurrentUser: isCurrent,
                hasJoined: participant.acceptanceStatus == .accepted,
                isOwner: participant.role == .owner
            )
        }
    }
}

/// Makes sure everyone who joined a shared group exists as a person on this device.
@MainActor
struct ParticipantImporter {
    let services: DataServices

    /// Adds people for new participants.
    func importPeople(from snapshots: [ParticipantSnapshot], myUserRecordName: String?) throws {
        for snapshot in snapshots where snapshot.hasJoined && !snapshot.isCurrentUser {
            guard let recordName = snapshot.userRecordName, recordName != myUserRecordName else { continue }
            let id = CloudIdentity.personID(forUserRecordName: recordName)
            if let known = try PersonRecord.find(recordName: id.rawValue.uuidString, in: services.environment.context) {
                // Their id is the one made from this iCloud user, so the share has just said who they are.
                // It is kept on this device only, as what the share says is: nothing is sent for it, and
                // from then on only that user changes it (`keepWhoTheyAre`).
                if known.claimedByCloudUserID == nil, known.kind != .me, known.deletedAt == nil {
                    known.claimedByCloudUserID = recordName
                    try services.environment.save()
                }
                continue
            }
            try addStandIn(Person(
                id: id,
                name: snapshot.displayName ?? String(localized: "Friend"),
                contactHint: snapshot.contactHints.first,
                kind: .friend,
                claimedByCloudUserID: recordName
            ))
        }
    }

    /// A person known only from the share until their own record arrives. The oldest possible date means
    /// that record wins whenever it comes, so the name they chose is never replaced by this one.
    private func addStandIn(_ person: Person) throws {
        let record = PersonRecord(person)
        record.modifiedAt = .distantStandIn
        services.environment.context.insert(record)
        try services.environment.save()
    }

    /// Adds this person to a group they joined through a share, so everyone sees them as a member.
    /// It also repairs a join lost to a conflict, but it respects being removed: only a new invitation
    /// (`afterInvitation`) brings back someone whose latest word in the group's activity is a removal.
    /// Returns true when this person is a member of the group afterwards.
    @discardableResult
    func ensureMembership(ofMe userRecordName: String, inZone zoneName: String, afterInvitation: Bool = false) throws -> Bool {
        guard let groupID = UUID(uuidString: zoneName).map(GroupID.init(rawValue:)),
              let group = try services.groups.group(id: groupID) else { return false }
        let me = CloudIdentity.personID(forUserRecordName: userRecordName)
        guard !group.memberIDs.contains(me) else { return true }
        if !afterInvitation, try wasRemoved(me, from: groupID) { return false }
        if try services.people.me() == nil {
            // joined before choosing a name: the others know them from the share until they pick one
            try services.people.ensureMe(name: String(localized: "You"))
        }
        // a profile made just now, such as the name taken from an invite, uses the iCloud id from the start
        try IdentityAdopter(tracker: services.makeChangeTracker()).adopt(userRecordName: userRecordName)
        guard try services.people.person(id: me) != nil else { return false }
        try services.groups.addMember(me, to: groupID)
        return true
    }

    /// Leaves a row of this person's own in a group someone else shared, unless one is there already
    /// (`ActivityEvent.memberJoined`). iCloud's share does not always list everyone who joined with its
    /// link, and someone who was on the member list before they joined changes nothing there by joining.
    /// Without this, the phone of whoever shared the group would say they haven't joined until they
    /// change something. Only for someone the group lists, once a whole fetch has brought its activity.
    /// Returns true when a row was written.
    @discardableResult
    func recordJoin(ofMe userRecordName: String, inZone zoneName: String, shareCreatedAt: Date?) throws -> Bool {
        guard let groupID = UUID(uuidString: zoneName).map(GroupID.init(rawValue:)),
              let group = try services.groups.group(id: groupID) else { return false }
        let me = CloudIdentity.personID(forUserRecordName: userRecordName)
        guard group.memberIDs.contains(me) else { return false }
        let environment = services.environment
        guard let date = try MemberActivity(context: environment.context).dateToRecordJoin(
            of: me, in: groupID, shareCreatedAt: shareCreatedAt, now: environment.now()
        ) else { return false }
        try environment.log(.memberJoined, groupID: groupID, actor: me, at: date)
        try environment.save()
        return true
    }

    /// How the group here came to list this person, as far as its activity says.
    enum Listing: Equatable {
        /// Not listed, or listed through their own join, on this device or another of theirs, or nothing
        /// says. They are asked who they are, as ever.
        case notBySomeoneElse
        /// The latest row about them says someone else added them: whoever shared the group added them
        /// as themselves.
        case addedBySomeoneElse
        /// No row is about them, and someone else made the group: they were on its list from the start.
        /// This is only as good as the activity that has arrived. A page still on its way may hold their
        /// own join, so it is not acted on until the fetch has ended.
        case sinceSomeoneElseMadeTheGroup
    }

    /// A row that names no actor says nothing about who did it, so it never counts as someone else.
    func listing(of userRecordName: String, inZone zoneName: String) throws -> Listing {
        guard let groupID = UUID(uuidString: zoneName).map(GroupID.init(rawValue:)),
              let group = try services.groups.group(id: groupID) else { return .notBySomeoneElse }
        let me = CloudIdentity.personID(forUserRecordName: userRecordName)
        guard group.memberIDs.contains(me) else { return .notBySomeoneElse }
        func isSomeoneElse(_ actor: PersonID?) -> Bool { actor != nil && actor != me }
        // newest first, so the first word about this person is the latest
        var madeBySomeoneElse = false
        for entry in try services.activity.entries(in: groupID, limit: 1_000) {
            switch entry.event {
            case .memberAdded(me): return isSomeoneElse(entry.actorID) ? .addedBySomeoneElse : .notBySomeoneElse
            case .memberRemoved(me): return .notBySomeoneElse
            case .groupCreated: madeBySomeoneElse = isSomeoneElse(entry.actorID)
            default: continue
            }
        }
        return madeBySomeoneElse ? .sinceSomeoneElseMadeTheGroup : .notBySomeoneElse
    }

    /// True when the group is here without this person and nothing here says they were removed, so
    /// `ensureMembership` would add them back.
    func wouldRejoin(_ userRecordName: String, inZone zoneName: String) throws -> Bool {
        guard let groupID = UUID(uuidString: zoneName).map(GroupID.init(rawValue:)),
              let group = try services.groups.group(id: groupID) else { return false }
        let me = CloudIdentity.personID(forUserRecordName: userRecordName)
        return try !group.memberIDs.contains(me) && !wasRemoved(me, from: groupID)
    }

    private func wasRemoved(_ person: PersonID, from group: GroupID) throws -> Bool {
        for entry in try services.activity.entries(in: group, limit: 1_000) {
            switch entry.event {
            case .memberRemoved(person): return true
            case .memberAdded(person): return false
            default: continue
            }
        }
        return false
    }
}

extension Date {
    /// The modified date of a stand in. Any real edit is later, and CloudKit can store it.
    static let distantStandIn = Date(timeIntervalSince1970: 0)
}
