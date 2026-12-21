import CloudKit
import Foundation
import SpltCore
import Testing
@testable import Splt

private func participant(_ name: String?, joined: Bool = true, current: Bool = false, owner: Bool = false) -> ParticipantSnapshot {
    ParticipantSnapshot(
        userRecordName: name, displayName: nil, contactHints: [], isCurrentUser: current, hasJoined: joined, isOwner: owner
    )
}

/// A friend on Splt as a phone knows them: their record names an iCloud user. A friend with no user
/// and an id no user could have is never said to be waiting, which `MemberStatusTests` covers.
private func onICloud(_ person: Person) -> Person {
    var person = person
    person.claimedByCloudUserID = "_friend" + person.name
    return person
}

/// Who accepted each group's share, as the coordinator keeps it and shows it to the screens.
@MainActor
@Suite("Share readings")
struct ShareReadingTests {
    /// The phone of the person who made the group, signed in as "_me", with the group in their iCloud.
    @MainActor
    private struct Owner {
        let populated: PopulatedDevice
        let cloud = FakeCloud()
        let coordinator: SyncCoordinator

        var device: SyncDevice { populated.device }
        var group: GroupID { populated.group.id }
        var zone: CKRecordZone.ID { CKRecordZone.ID(zoneName: populated.zone, ownerName: CKCurrentUserDefaultName) }
        var store: MemberStatusStore { device.services.memberStatus }
        var reading: ShareReading? { device.adapter.metadata.shareReadings?[populated.zone] }

        init(uploaded: Bool = true) throws {
            populated = try PopulatedDevice()
            coordinator = SyncCoordinator(services: populated.device.services, adapter: populated.device.adapter)
            try coordinator.begin(user: "_me")
            if uploaded { try cloud.upload(from: populated.device) }
        }

        /// The share as a fetch hands it over, with these people in it.
        func fetchShare(_ participants: [ParticipantSnapshot]) throws {
            coordinator.participants = { _ in participants }
            try coordinator.fetchedRecords(modifications: [CKShare(recordZoneID: zone)], deletions: [])
        }

        func person(_ userRecordName: String) throws -> Person {
            try #require(try device.services.people.person(id: CloudIdentity.personID(forUserRecordName: userRecordName)))
        }
    }

    private let ownerAndSam = [participant(nil, current: true, owner: true), participant("_sam"), participant("_pending", joined: false)]

    // MARK: Reading

    @Test func aShareThatArrivesSaysWhoAccepted() throws {
        let owner = try Owner()
        #expect(owner.store.share(for: owner.group) == .unknown)

        try owner.fetchShare(ownerAndSam)

        #expect(owner.reading == ShareReading(isShared: true, isOwner: true, accepted: ["_me", "_sam"], modifiedAt: nil))
        let sam = try owner.person("_sam")
        #expect(owner.store.status(of: sam, in: owner.group) == .joined)
        // a friend added to the group who has not accepted, and one iCloud is still waiting on
        #expect(owner.store.status(of: onICloud(owner.populated.priya), in: owner.group) == .notJoinedYet)
        #expect(try owner.device.services.people.person(id: CloudIdentity.personID(forUserRecordName: "_pending")) == nil)
        let me = try #require(try owner.device.services.people.me())
        #expect(owner.store.status(of: me, in: owner.group) == .joined)
    }

    @Test func theLabelGoesAwayWhenTheFriendAccepts() throws {
        let owner = try Owner()
        let priya = Person(id: CloudIdentity.personID(forUserRecordName: "_priya"), name: "Priya S", kind: .friend)
        try owner.device.services.people.add(priya)
        try owner.fetchShare(ownerAndSam)
        #expect(owner.store.status(of: priya, in: owner.group) == .notJoinedYet)

        try owner.fetchShare(ownerAndSam + [participant("_priya")])
        #expect(owner.store.status(of: priya, in: owner.group) == .joined)

        // and comes back when they leave the share
        try owner.fetchShare(ownerAndSam)
        #expect(owner.store.status(of: priya, in: owner.group) == .notJoinedYet)
    }

    @Test func aShareThatIsDeletedLeavesAGroupNobodyElseHas() throws {
        let owner = try Owner()
        try owner.fetchShare(ownerAndSam)
        let sam = try owner.person("_sam")
        try owner.coordinator.fetchedRecords(modifications: [], deletions: [(owner.zone.zoneWideShareID, "cloudkit.share")])
        #expect(owner.reading == .notShared)
        #expect(owner.store.status(of: sam, in: owner.group) == .notJoinedYet)
    }

    @Test func aPhoneThatJoinedNeverSaysAFriendHasNotJoined() throws {
        let owner = try Owner()
        let joiner = try SyncDevice()
        try joiner.services.people.ensureMe(name: "Casey")
        let coordinator = SyncCoordinator(services: joiner.services, adapter: joiner.adapter)
        try coordinator.begin(user: "_casey")
        let zone = CKRecordZone.ID(zoneName: owner.populated.zone, ownerName: "_me")
        let records = try owner.cloud.records.values.map { record -> CKRecord in
            var payload = try RecordMapper.payload(from: record)
            payload.systemFields = nil
            return RecordMapper.record(for: payload, in: zone)
        }
        coordinator.participants = { _ in [participant("_me", owner: true), participant(nil, current: true)] }
        try coordinator.fetchedZones(modified: [zone], deleted: [])
        try coordinator.fetchedRecords(modifications: records + [CKShare(recordZoneID: zone)], deletions: [])
        try coordinator.fetchEnded(scope: .sharedDatabase)

        #expect(joiner.adapter.metadata.shareReadings?[zone.zoneName]
            == ShareReading(isShared: true, isOwner: false, accepted: ["_me", "_casey"], modifiedAt: nil))
        let store = joiner.services.memberStatus
        let sharer = try #require(try joiner.services.people.person(id: CloudIdentity.personID(forUserRecordName: "_me")))
        #expect(store.status(of: sharer, in: owner.group) == .joined)
        // this phone may not be shown everyone in the share, so it says nothing about the others
        let sam = try #require(try joiner.services.people.person(id: owner.populated.sam.id))
        #expect(store.status(of: sam, in: owner.group) == .unknown)
        #expect(store.summary(of: [sharer, sam], in: owner.group) == nil)

        // being removed from the share says nothing about who is in it
        try coordinator.fetchedRecords(modifications: [], deletions: [(zone.zoneWideShareID, "cloudkit.share")])
        #expect(joiner.adapter.metadata.shareReadings?[zone.zoneName] == nil)
        #expect(store.status(of: sharer, in: owner.group) == .unknown)
    }

    @Test func aShareFromAZoneThatOnlyBorrowsAGroupsNameIsIgnored() throws {
        let owner = try Owner()
        let impostor = CKRecordZone.ID(zoneName: owner.populated.zone, ownerName: "_mallory")
        owner.coordinator.participants = { _ in [participant("_mallory", owner: true)] }
        try owner.coordinator.fetchedRecords(modifications: [CKShare(recordZoneID: impostor)], deletions: [])
        owner.coordinator.noteShare(CKShare(recordZoneID: impostor), in: impostor)
        #expect(owner.reading == nil)
    }

    // MARK: Order

    @Test func anAnswerThatWasOnItsWayLongerNeverReplacesANewerOne() throws {
        let owner = try Owner()
        func reading(_ accepted: Set<String>, at seconds: TimeInterval?) -> ShareReading {
            ShareReading(isShared: true, isOwner: true, accepted: accepted, modifiedAt: seconds.map(Date.init(timeIntervalSince1970:)))
        }
        owner.coordinator.note(reading(["_me", "_sam"], at: 20), in: owner.zone)
        owner.coordinator.note(reading(["_me"], at: 10), in: owner.zone)
        #expect(owner.reading?.accepted == ["_me", "_sam"])

        // one that only fills a gap leaves what is there
        owner.coordinator.note(.notShared, in: owner.zone, onlyIfUnread: true)
        #expect(owner.reading?.accepted == ["_me", "_sam"])

        owner.coordinator.note(reading(["_me", "_sam", "_priya"], at: 30), in: owner.zone)
        #expect(owner.reading?.accepted == ["_me", "_sam", "_priya"])
        // the group stopped being shared: there is no date to compare, and the server's word stands
        owner.coordinator.note(.notShared, in: owner.zone)
        #expect(owner.reading == .notShared)
    }

    // MARK: A group that is not in iCloud yet

    @Test func aGroupMadeHereHasNoShareOnceEverythingInICloudWasSeen() throws {
        let owner = try Owner(uploaded: false)
        let sam = onICloud(owner.populated.sam)
        // a first fetch may still bring this very group, shared and joined, as after restoring a backup
        #expect(owner.store.status(of: sam, in: owner.group) == .unknown)

        owner.coordinator.noteFetchedOnce()
        #expect(owner.store.status(of: sam, in: owner.group) == .notJoinedYet)
        #expect(owner.store.status(of: sam, in: GroupID()) == .notJoinedYet)

        // it stays so when its zone is saved, with nothing in between
        try owner.coordinator.sentZones(
            saved: [CKRecordZone(zoneID: owner.zone)], failedSaves: [], deleted: [], failedDeletes: [:], scope: .privateDatabase
        )
        #expect(owner.reading == .notShared)
        #expect(owner.store.status(of: sam, in: owner.group) == .notJoinedYet)
        #expect(owner.coordinator.zonesWithUnreadShare().isEmpty)
    }

    @Test func aZoneSavedBeforeEverythingWasSeenWaitsForItsShareToBeRead() throws {
        let owner = try Owner(uploaded: false)
        try owner.coordinator.sentZones(
            saved: [CKRecordZone(zoneID: owner.zone)], failedSaves: [], deleted: [], failedDeletes: [:], scope: .privateDatabase
        )
        #expect(owner.reading == nil)
        #expect(owner.store.status(of: owner.populated.sam, in: owner.group) == .unknown)
        #expect(owner.coordinator.zonesWithUnreadShare() == [owner.zone])
    }

    @Test func nothingIsSaidOfNewGroupsWhileAFetchFromNothingIsStillListingZones() throws {
        let owner = try Owner()
        owner.coordinator.noteFetchedOnce()
        let new = GroupID()
        #expect(owner.store.share(for: new) == .notShared)

        owner.coordinator.fetchFromNothingBegan(scope: .privateDatabase)
        #expect(owner.store.share(for: new) == .unknown)

        try owner.coordinator.fetchedZones(modified: [owner.zone], deleted: [])
        try owner.coordinator.fetchFromNothingFinished(scope: .privateDatabase)
        #expect(owner.store.share(for: new) == .notShared)
    }

    @Test func aSavedZoneNeverReplacesWhatAShareSaid() throws {
        let owner = try Owner()
        owner.coordinator.noteFetchedOnce()
        try owner.fetchShare(ownerAndSam)
        try owner.coordinator.sentZones(
            saved: [CKRecordZone(zoneID: owner.zone)], failedSaves: [], deleted: [], failedDeletes: [:], scope: .privateDatabase
        )
        #expect(owner.reading?.accepted == ["_me", "_sam"])
    }

    // MARK: When this phone can no longer tell

    @Test func nothingIsShownBeforeSyncBeginsOrAfterItEnds() throws {
        let populated = try PopulatedDevice()
        let zone = CKRecordZone.ID(zoneName: populated.zone, ownerName: CKCurrentUserDefaultName)
        var seeded = SyncMetadata(userRecordName: "_me")
        seeded.zones[populated.zone] = ZoneInfo(ownerName: zone.ownerName, scope: .privateDatabase)
        seeded.shareReadings = [populated.zone: .notShared]
        populated.device.adapter.replaceMetadata(seeded)
        let store = populated.device.services.memberStatus
        let coordinator = SyncCoordinator(services: populated.device.services, adapter: populated.device.adapter)
        #expect(store.status(of: onICloud(populated.sam), in: populated.group.id) == .unknown)

        // what an earlier launch read is shown as soon as iCloud says who is signed in
        try coordinator.begin(user: "_me")
        #expect(store.status(of: onICloud(populated.sam), in: populated.group.id) == .notJoinedYet)

        coordinator.end()
        #expect(store.status(of: onICloud(populated.sam), in: populated.group.id) == .unknown)
        // and nothing leaks out while it is stopped
        coordinator.note(ShareReading(isShared: true, isOwner: true, accepted: ["_me"], modifiedAt: nil), in: zone)
        #expect(store.shares.isEmpty)
    }

    @Test func signingOutOfICloudHidesEveryLabelAndSigningInShowsThemAgain() throws {
        let owner = try Owner()
        try owner.fetchShare(ownerAndSam)
        #expect(owner.store.status(of: onICloud(owner.populated.priya), in: owner.group) == .notJoinedYet)

        try owner.coordinator.accountChanged(.signedOut)
        #expect(owner.store.status(of: onICloud(owner.populated.priya), in: owner.group) == .unknown)

        try owner.coordinator.accountChanged(.signedIn(user: "_me"))
        #expect(owner.store.status(of: onICloud(owner.populated.priya), in: owner.group) == .notJoinedYet)
    }

    @Test func anotherICloudAccountStartsWithNothingRead() throws {
        let owner = try Owner()
        owner.coordinator.noteFetchedOnce()
        try owner.fetchShare(ownerAndSam)

        try owner.coordinator.accountChanged(.switched(to: "_other"))

        #expect(owner.device.adapter.metadata.shareReadings == nil)
        // the group stays as a local copy that is not in this account's iCloud, so nothing is known of it
        #expect(owner.store.share(for: owner.group) == .unknown)
        #expect(owner.store.status(of: onICloud(owner.populated.priya), in: owner.group) == .unknown)
    }

    @Test func aGroupThatIsGoneTakesItsReadingAlong() throws {
        let owner = try Owner()
        try owner.fetchShare(ownerAndSam)
        try owner.coordinator.fetchedZones(modified: [], deleted: [(owner.zone, .deleted)])
        #expect(owner.reading == nil)
        #expect(owner.store.shares[owner.group] == nil)
    }

    @Test func dataDeletedInTheICloudSettingsLeavesALocalCopyNothingIsKnownOf() throws {
        let owner = try Owner()
        owner.coordinator.noteFetchedOnce()
        try owner.fetchShare(ownerAndSam)
        try owner.coordinator.fetchedZones(modified: [], deleted: [(owner.zone, .purged)])
        #expect(owner.reading == nil)
        #expect(owner.store.share(for: owner.group) == .unknown)
    }

    // MARK: Joining a group that already lists you

    /// A phone that opens an invitation to the owner's group, signed in as "_casey".
    @MainActor
    private struct Invited {
        let owner: Owner
        let device: SyncDevice
        let coordinator: SyncCoordinator
        let casey = CloudIdentity.personID(forUserRecordName: "_casey")
        let events = Recorder<String>()

        /// How the group in iCloud came to list Casey, if it does.
        enum Listed {
            case no
            /// The owner added Casey, a friend on Splt, to the group.
            case byTheOwner
            /// The owner made the group with Casey in it, so nothing ever says Casey was added.
            case sinceTheGroupWasMade
            /// Another of Casey's devices joined, or repaired a join, so Casey added themselves.
            case byTheirOtherDevice
            /// A row says Casey was added and names nobody who did it.
            case byARowThatNamesNoActor
        }

        init(addedByTheOwner: Bool) throws {
            try self.init(listed: addedByTheOwner ? .byTheOwner : .no)
        }

        init(listed: Listed) throws {
            owner = try Owner(uploaded: false)
            let services = owner.device.services
            switch listed {
            case .no:
                break
            case .byTheOwner:
                try services.people.add(Person(id: casey, name: "Casey", kind: .friend))
                try services.groups.addMember(casey, to: owner.group)
            case .sinceTheGroupWasMade, .byTheirOtherDevice, .byARowThatNamesNoActor:
                try services.people.add(Person(id: casey, name: "Casey", kind: .friend, claimedByCloudUserID: "_casey"))
                let record = try #require(try services.environment.groupRecord(owner.group))
                record.memberIDs.append(casey.rawValue)
                services.environment.tracker.recordEdit(record)
                if listed == .byTheirOtherDevice {
                    // as that device's own join wrote it
                    try services.environment.log(.memberAdded(casey), groupID: owner.group, actor: casey)
                } else if listed == .byARowThatNamesNoActor {
                    try services.environment.log(.memberAdded(casey), groupID: owner.group, actor: nil)
                }
                try services.environment.save()
            }
            try owner.cloud.upload(from: owner.device)
            device = try SyncDevice()
            try device.services.people.ensureMe(name: "Casey")
            coordinator = SyncCoordinator(services: device.services, adapter: device.adapter)
            try coordinator.begin(user: "_casey")
            let events = events
            coordinator.onJoinedAsKnownMember = { _ in events.append("known") }
            coordinator.onMembership = { _ in events.append("member") }
        }

        var zone: CKRecordZone.ID { CKRecordZone.ID(zoneName: owner.populated.zone, ownerName: "_me") }

        /// Fetches the group. `without` leaves one kind of record for a later page that has not come.
        func fetch(without missing: SyncRecordType? = nil) throws {
            try fetch { $0.recordType == missing ? nil : $0 }
        }

        /// Fetches a page of the group: the records `page` lets through, as it hands them on. `ends` is
        /// false while more pages are still to come.
        func fetch(ends: Bool = true, page: (SyncPayload) -> SyncPayload?) throws {
            let records = try owner.cloud.records.values.compactMap { record -> CKRecord? in
                guard var payload = page(try RecordMapper.payload(from: record)) else { return nil }
                payload.systemFields = nil
                return RecordMapper.record(for: payload, in: zone)
            }
            try coordinator.fetchedZones(modified: [zone], deleted: [])
            try coordinator.fetchedRecords(modifications: records, deletions: [])
            if ends { try coordinator.fetchEnded(scope: .sharedDatabase) }
        }

        static func isRow(_ payload: SyncPayload, of kind: ActivityKind) -> Bool {
            payload.recordType == .activity && payload.fields.string("kind") == kind.rawValue
        }

        var members: [PersonID] {
            get throws { try #require(try device.services.groups.group(id: owner.group)).memberIDs }
        }

        /// The app around the coordinator, wired as `SyncRuntime` wires its engine, with what it opened.
        func runtime(arrivalWindow: Duration = .seconds(60)) -> (SyncRuntime, Recorder<GroupID>) {
            let services = device.services
            let runtime = SyncRuntime(liveServices: { services }, leftGroups: isolatedLeftGroups(), arrivalWindow: arrivalWindow)
            let events = events
            coordinator.onJoinedAsKnownMember = { [weak runtime] in
                events.append("known")
                runtime?.noteJoinedAsThemselves(in: $0)
            }
            coordinator.onMembership = { [weak runtime] in
                events.append("member")
                runtime?.groupArrived($0)
            }
            let opened = Recorder<GroupID>()
            runtime.onGroupJoined = { opened.append($0) }
            return (runtime, opened)
        }

        /// Opening the group chat link, in the order `SyncRuntime` works once iCloud took the invitation:
        /// sync is told, then who the invite was for is kept, then the group is opened if it is here.
        func openLink(_ runtime: SyncRuntime) throws {
            try coordinator.joined(zoneName: zone.zoneName)
            runtime.noteClaim(.askWho, in: owner.group)
            runtime.groupJoined(owner.group)
        }
    }

    @Test func aFriendTheOwnerAddedJoinsAsThemselves() throws {
        let invited = try Invited(addedByTheOwner: true)
        try invited.coordinator.joined(zoneName: invited.zone.zoneName)
        #expect(invited.events.values.isEmpty)

        try invited.fetch()

        #expect(invited.events.values == ["known", "member"])
        #expect(try invited.members.filter { $0 == invited.casey }.count == 1)
        #expect(try invited.device.services.people.me()?.id == invited.casey)
        // nothing had to be written: the group already had them
        #expect(try !invited.device.tracker.pendingChanges().contains { $0.recordType == .group })

        // later changes are ordinary ones
        try invited.fetch()
        #expect(invited.events.values == ["known", "member", "member"])
    }

    @Test func someoneTheGroupDidNotListIsAddedAndMayStillBeAsked() throws {
        let invited = try Invited(addedByTheOwner: false)
        try invited.coordinator.joined(zoneName: invited.zone.zoneName)
        try invited.fetch()
        #expect(invited.events.values == ["member"])
        #expect(try invited.members.contains(invited.casey))
    }

    @Test func aGroupThatArrivesWithoutAnInvitationOpenedHereAsksNothing() throws {
        // as on a second device of someone who joined on their first
        let invited = try Invited(addedByTheOwner: true)
        try invited.fetch()
        #expect(invited.events.values == ["member"])
    }

    /// They are on the group's list through their own join, which says nothing about who they are.
    /// Opening the link again asks, as it did the first time.
    @Test func openingTheInviteAgainWithTheGroupHereStillAsks() throws {
        let invited = try Invited(addedByTheOwner: false)
        try invited.coordinator.joined(zoneName: invited.zone.zoneName)
        try invited.fetch()
        #expect(invited.events.values == ["member"])

        try invited.coordinator.joined(zoneName: invited.zone.zoneName)
        #expect(invited.events.values == ["member", "member"])
        // and again once what the join wrote has come back
        try invited.fetch()
        try invited.coordinator.joined(zoneName: invited.zone.zoneName)
        #expect(!invited.events.values.contains("known"))
    }

    /// Nothing says they were added, only that someone else made the group. That holds once the whole
    /// fetch is in: a page still on its way could hold their own join.
    @Test func someoneOnTheListSinceTheGroupWasMadeJoinsAsThemselves() throws {
        let invited = try Invited(listed: .sinceTheGroupWasMade)
        try invited.coordinator.joined(zoneName: invited.zone.zoneName)
        try invited.fetch(ends: false) { $0 }
        #expect(invited.events.values.isEmpty)
        try invited.coordinator.fetchEnded(scope: .sharedDatabase)
        #expect(invited.events.values == ["known", "member"])

        // the same with the group already here, as on a second device: the fetch that follows decides
        let second = try Invited(listed: .sinceTheGroupWasMade)
        let (runtime, _) = second.runtime()
        try second.fetch()
        #expect(second.events.values == ["member"])
        try second.coordinator.joined(zoneName: second.zone.zoneName)
        #expect(second.events.values == ["member"])
        try second.coordinator.fetchEnded(scope: .sharedDatabase)
        #expect(second.events.values == ["member", "known", "member"])
        runtime.noteClaim(.askWho, in: second.owner.group)
        #expect(runtime.takeClaim(for: second.owner.group) == nil)
    }

    /// Their iPad joined, and the row that says so is a page behind the group and the row that made it.
    /// Going by the first page alone they would look like someone the owner put on the list, and would
    /// never be asked. Nothing is decided until the fetch has ended.
    @Test func theirOwnJoinOnALaterPageIsWaitedFor() throws {
        let invited = try Invited(listed: .byTheirOtherDevice)
        let (runtime, opened) = invited.runtime()
        try invited.openLink(runtime)
        try invited.fetch(ends: false) { Invited.isRow($0, of: .memberAdded) ? nil : $0 }
        #expect(invited.events.values.isEmpty)
        #expect(opened.values.isEmpty)

        try invited.fetch()
        #expect(!invited.events.values.contains("known"))
        #expect(invited.events.values.first == "member")
        #expect(opened.values == [invited.owner.group])
        #expect(runtime.takeClaim(for: invited.owner.group) == .askWho)
    }

    /// A row with no actor does not say who did it, so it is never taken as someone else adding them.
    @Test func aRowThatNamesNoActorLeadsToTheAsk() throws {
        let added = try Invited(listed: .byARowThatNamesNoActor)
        let (runtime, _) = added.runtime()
        try added.openLink(runtime)
        try added.fetch()
        #expect(added.events.values == ["member"])
        #expect(runtime.takeClaim(for: added.owner.group) == .askWho)

        // nor is a group that does not say who made it
        let made = try Invited(listed: .sinceTheGroupWasMade)
        let (other, _) = made.runtime()
        try made.openLink(other)
        try made.fetch { payload in
            var payload = payload
            if Invited.isRow(payload, of: .groupCreated) { payload.fields.set("actorID", nil as UUID?) }
            return payload
        }
        #expect(made.events.values == ["member"])
        #expect(other.takeClaim(for: made.owner.group) == .askWho)
    }

    /// The share was accepted on their iPad first, or the iPad repaired a join. The group then reaches
    /// the iPhone already listing them, but nobody added them: they are asked who they are.
    @Test func aJoinMadeByAnotherOfTheirDevicesDoesNotStopTheAsk() throws {
        let invited = try Invited(listed: .byTheirOtherDevice)
        let (runtime, opened) = invited.runtime()
        try invited.openLink(runtime)
        try invited.fetch()
        #expect(invited.events.values == ["member"])
        #expect(opened.values == [invited.owner.group])
        #expect(runtime.takeClaim(for: invited.owner.group) == .askWho)
        // nothing had to be written here: the other device had already joined
        #expect(try !invited.device.tracker.pendingChanges().contains { $0.recordType == .group })
    }

    /// The activity that says who added them is on a later page. Nothing here says the owner did, so
    /// they are asked, as before phones could tell.
    @Test func withoutTheGroupsActivityNothingSaysTheOwnerAddedThem() throws {
        let invited = try Invited(listed: .byTheOwner)
        let (runtime, _) = invited.runtime()
        try invited.openLink(runtime)
        try invited.fetch(without: .activity)
        #expect(invited.events.values == ["member"])
        #expect(runtime.takeClaim(for: invited.owner.group) == .askWho)
    }

    @Test func aFriendTheOwnerAddedIsNotAskedWhoTheyAre() throws {
        let invited = try Invited(listed: .byTheOwner)
        let (runtime, opened) = invited.runtime()
        try invited.openLink(runtime)
        try invited.fetch()
        #expect(invited.events.values == ["known", "member"])
        #expect(opened.values == [invited.owner.group])
        #expect(runtime.takeClaim(for: invited.owner.group) == nil)
    }

    /// The group reached this phone too late to be opened, or on another of their devices first, and the
    /// link is opened again with the group here. The owner had added them as themselves, which the
    /// group's activity still says, so they are not asked who they are.
    @Test func aFriendTheOwnerAddedIsNeverAskedHoweverLateTheGroupArrives() async throws {
        let invited = try Invited(listed: .byTheOwner)
        let (runtime, opened) = invited.runtime(arrivalWindow: .milliseconds(20))
        try invited.openLink(runtime)
        try await Task.sleep(for: .milliseconds(80))
        try invited.fetch()
        #expect(opened.values.isEmpty)
        // what the first invitation found is forgotten before the next one is answered, as `SyncRuntime` does
        _ = runtime.takeClaim(for: invited.owner.group)

        try invited.openLink(runtime)
        #expect(opened.values == [invited.owner.group])
        #expect(runtime.takeClaim(for: invited.owner.group) == nil)
        #expect(invited.events.values.filter { $0 == "known" }.count == 2)

        // and on a phone the group reached with no invitation opened there, as a second device
        let second = try Invited(listed: .byTheOwner)
        let (other, _) = second.runtime()
        try second.fetch()
        #expect(second.events.values == ["member"])
        try second.openLink(other)
        #expect(other.takeClaim(for: second.owner.group) == nil)
    }

    /// They were asked, swiped the sheet away, and opened the link again to answer.
    @Test func openingTheLinkAgainAfterTheSheetWasSwipedAwayStillAsks() throws {
        let invited = try Invited(listed: .no)
        let (runtime, opened) = invited.runtime()
        try invited.openLink(runtime)
        try invited.fetch()
        #expect(opened.values == [invited.owner.group])
        // the group's screen asks, and the sheet is swiped away
        #expect(runtime.takeClaim(for: invited.owner.group) == .askWho)
        #expect(runtime.takeClaim(for: invited.owner.group) == nil)

        try invited.openLink(runtime)
        #expect(opened.values == [invited.owner.group, invited.owner.group])
        #expect(runtime.takeClaim(for: invited.owner.group) == .askWho)
        #expect(!invited.events.values.contains("known"))

        // and however many times it is opened
        try invited.fetch()
        try invited.openLink(runtime)
        #expect(runtime.takeClaim(for: invited.owner.group) == .askWho)
        #expect(!invited.events.values.contains("known"))
    }

    /// A slow fetch: the group came after the app stopped waiting to open it, so nobody was asked. The
    /// link opened again, with the group here and them on its list by their own join, has to ask.
    @Test func aGroupThatArrivedTooLateToOpenAsksWhenTheLinkIsOpenedAgain() async throws {
        let invited = try Invited(listed: .no)
        let (runtime, opened) = invited.runtime(arrivalWindow: .milliseconds(20))
        try invited.openLink(runtime)
        try await Task.sleep(for: .milliseconds(80))
        try invited.fetch()
        #expect(opened.values.isEmpty)
        #expect(try invited.members.contains(invited.casey))

        try invited.openLink(runtime)
        #expect(opened.values == [invited.owner.group])
        #expect(runtime.takeClaim(for: invited.owner.group) == .askWho)
        #expect(!invited.events.values.contains("known"))
    }
}

/// The engine around the coordinator: asking for shares nobody handed over, and stopping.
@MainActor
@Suite("Share readings in the engine")
struct ShareReadingEngineTests {
    @MainActor
    private struct Rig {
        let populated: PopulatedDevice
        let backend = FakeCloudKitBackend()
        let engine: CloudKitSyncEngine

        var store: any SyncStateStore { populated.device.store }
        var zone: CKRecordZone.ID { CKRecordZone.ID(zoneName: populated.zone, ownerName: CKCurrentUserDefaultName) }
        var reading: ShareReading? { store.loadMetadata().shareReadings?[populated.zone] }
        var status: MemberStatusStore { populated.device.services.memberStatus }

        /// A phone that has had the group in iCloud since an earlier version, which kept nothing of its share.
        init(knowsZone: Bool = true) throws {
            populated = try PopulatedDevice()
            if knowsZone {
                var metadata = SyncMetadata(userRecordName: "_alice")
                metadata.zones[populated.zone] = ZoneInfo(ownerName: CKCurrentUserDefaultName, scope: .privateDatabase)
                populated.device.store.saveMetadata(metadata)
            }
            backend.store = populated.device.store
            engine = CloudKitSyncEngine(
                backend: backend, services: populated.device.services, store: populated.device.store,
                connectivity: { AsyncStream { _ in } }, reconcileDelay: .milliseconds(10)
            )
        }
    }

    @Test func afterAnUpdateAGroupWithNoShareIsFoundToHaveNone() async throws {
        let rig = try Rig()
        await rig.engine.start()
        #expect(await eventually { rig.reading == .notShared })
        #expect(rig.status.status(of: onICloud(rig.populated.sam), in: rig.populated.group.id) == .notJoinedYet)
        await rig.engine.stop()
    }

    @Test func afterAnUpdateAShareNobodyHandedOverIsAskedFor() async throws {
        let rig = try Rig()
        rig.backend.privateDatabase.put(CKShare(recordZoneID: rig.zone))
        await rig.engine.start()
        #expect(await eventually { rig.reading?.isShared == true })
        #expect(rig.reading?.isOwner == true)
        #expect(rig.reading?.accepted == ["_alice"])
        await rig.engine.stop()
    }

    @Test func aShareThatCannotBeReadLeavesEveryoneUnlabelledAndIsAskedForAgain() async throws {
        let rig = try Rig()
        rig.backend.privateDatabase.fetchError = CKError(.networkUnavailable)
        await rig.engine.start()
        #expect(await eventually { rig.backend.privateHandle.fetchCount >= 1 && rig.backend.sharedHandle.fetchCount >= 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.reading == nil)
        #expect(rig.status.status(of: onICloud(rig.populated.sam), in: rig.populated.group.id) == .unknown)
        await rig.engine.stop()

        rig.backend.privateDatabase.fetchError = nil
        await rig.engine.start()
        #expect(await eventually { rig.reading == .notShared })
        await rig.engine.stop()
    }

    @Test func makingTheInviteReadsTheShareItMade() async throws {
        let rig = try Rig()
        await rig.engine.start()
        #expect(await eventually { rig.reading == .notShared })
        // the fake has no container to hand to the invite sheet, which comes after the share is saved
        await #expect(throws: FakeBackendError.noContainer) {
            _ = try await rig.engine.share(group: rig.populated.group.id, anyoneWithLink: true)
        }
        #expect(rig.reading?.isShared == true)
        #expect(rig.reading?.accepted == ["_alice"])
        // the friends in the group have still not accepted it
        #expect(rig.status.status(of: onICloud(rig.populated.sam), in: rig.populated.group.id) == .notJoinedYet)
        await rig.engine.stop()
    }

    @Test func openingAGroupsSettingsRefreshesWhoHasJoined() async throws {
        let rig = try Rig()
        await rig.engine.start()
        #expect(await eventually { rig.reading == .notShared })
        rig.backend.privateDatabase.put(CKShare(recordZoneID: rig.zone))
        #expect(await rig.engine.isSharedByMe(group: rig.populated.group.id))
        #expect(rig.reading?.isShared == true)
        await rig.engine.stop()
    }

    @Test func aGroupMadeHereIsOneNobodyElseHasOnceBothDatabasesWereFetched() async throws {
        let rig = try Rig(knowsZone: false)
        let group = rig.populated.group.id
        #expect(rig.status.status(of: onICloud(rig.populated.sam), in: group) == .unknown)
        await rig.engine.start()
        #expect(await eventually { rig.status.share(for: group) == .notShared })
        #expect(rig.engine.hasFetchedOnce)
        #expect(rig.status.status(of: onICloud(rig.populated.sam), in: group) == .notJoinedYet)
        await rig.engine.stop()
    }

    @Test func stoppingSyncHidesEveryLabel() async throws {
        let rig = try Rig()
        await rig.engine.start()
        #expect(await eventually { rig.reading == .notShared })
        await rig.engine.stop()
        #expect(rig.status.shares.isEmpty)
        #expect(rig.status.status(of: onICloud(rig.populated.sam), in: rig.populated.group.id) == .unknown)
        // what was read is kept for the next start
        #expect(rig.reading == .notShared)
    }

    @Test func anAccountThatCannotBeReadShowsNothing() async throws {
        let rig = try Rig()
        rig.backend.userResult = .failure(CKError(.notAuthenticated))
        await rig.engine.start()
        #expect(rig.status.shares.isEmpty)
        #expect(rig.status.status(of: onICloud(rig.populated.sam), in: rig.populated.group.id) == .unknown)
    }
}
