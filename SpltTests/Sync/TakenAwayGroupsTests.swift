import CloudKit
import Foundation
import SpltCore
import SwiftData
import Testing
@testable import Splt

/// A group someone else shared goes from this phone. The person is told when they did not leave it,
/// and only then.
@MainActor
@Suite("Taken away groups")
struct TakenAwayGroupsTests {
    /// A phone with the group "Flat", which someone else shared with this person.
    @MainActor
    private struct Joined {
        let populated: PopulatedDevice
        let zone: CKRecordZone.ID

        init() throws {
            populated = try PopulatedDevice()
            zone = CKRecordZone.ID(zoneName: populated.zone, ownerName: "_owner")
            populated.device.adapter.registerZone(zone)
        }

        var device: SyncDevice { populated.device }
        var adapter: SyncStoreAdapter { populated.device.adapter }
        var store: TakenAwayGroupsStore { populated.device.services.takenAwayGroups }
        var remembered: [GroupID] { store.groups.map(\.id) }
    }

    @Test func aSharedGroupThatGoesIsRememberedByItsName() throws {
        let joined = try Joined()
        try joined.populated.addExpense()
        try joined.adapter.zoneDeleted(joined.zone, reason: .deleted)

        // the group is gone from the lists, and its name was read before that
        #expect(try joined.device.services.groups.group(id: joined.populated.group.id) == nil)
        let taken = try #require(joined.store.groups.first)
        #expect(joined.store.groups.count == 1)
        #expect(taken.id == joined.populated.group.id)
        #expect(taken.name == "Flat")
        #expect(taken.date > joined.device.clock.start)
    }

    @Test func aGroupOfYourOwnIsNotRemembered() throws {
        let populated = try PopulatedDevice()
        let zone = CKRecordZone.ID(zoneName: populated.zone, ownerName: CKCurrentUserDefaultName)
        populated.device.adapter.registerZone(zone)
        // deleted on another of this person's devices
        try populated.device.adapter.zoneDeleted(zone, reason: .deleted)
        #expect(try populated.device.services.groups.group(id: populated.group.id) == nil)
        #expect(populated.device.services.takenAwayGroups.groups.isEmpty)
    }

    @Test func aGroupThisPhoneIsLeavingIsNotRemembered() throws {
        let joined = try Joined()
        // Leave Group was tapped, and its last changes are still going out
        joined.adapter.updateMetadata { $0.pendingLeaves = [joined.zone.zoneName] }
        try joined.adapter.zoneDeleted(joined.zone, reason: .deleted)
        #expect(joined.remembered.isEmpty)
    }

    @Test func aGroupThisPhoneHasLeftIsNotRemembered() throws {
        let joined = try Joined()
        // the leave went as far as hiding the group here, and then iCloud says the zone is gone
        try joined.device.tracker.retireForLeaving(zone: joined.zone.zoneName)
        try joined.adapter.zoneDeleted(joined.zone, reason: .deleted)
        #expect(joined.remembered.isEmpty)

        // and once the leave is confirmed nothing of the group is left to name
        let other = try Joined()
        try other.device.tracker.retireForLeaving(zone: other.zone.zoneName)
        try other.adapter.zoneDeleteConfirmed(other.zone)
        try other.adapter.zoneDeleted(other.zone, reason: .deleted)
        #expect(other.remembered.isEmpty)
    }

    @Test func aGroupLeftOnAnotherOfYourDevicesIsNotRemembered() throws {
        let joined = try Joined()
        let services = joined.device.services
        // leaving takes this person off the member list in their own name, and that arrives here first
        try services.groups.removeMember(joined.populated.me.id, from: joined.populated.group.id)
        try joined.adapter.zoneDeleted(joined.zone, reason: .deleted)
        #expect(joined.remembered.isEmpty)
    }

    @Test func aGroupSomeoneElseTookYouOffIsRemembered() throws {
        let joined = try Joined()
        let me = joined.populated.me.id
        let context = joined.device.tracker.context
        // Sam took this person off the member list, and then their access went
        let group = try #require(try GroupRecord.find(recordName: joined.zone.zoneName, in: context))
        group.memberIDs.removeAll { $0 == me.rawValue }
        context.insert(ActivityRecord(ActivityEntry(
            groupID: joined.populated.group.id, actorID: joined.populated.sam.id, event: .memberRemoved(me),
            createdAt: joined.device.clock.now()
        )))
        try context.save()

        try joined.adapter.zoneDeleted(joined.zone, reason: .deleted)
        #expect(joined.remembered == [joined.populated.group.id])
    }

    @Test func leavingAndBeingAddedBackAndThenTakenAwayIsRemembered() throws {
        let joined = try Joined()
        let services = joined.device.services
        let me = joined.populated.me.id
        try services.groups.removeMember(me, from: joined.populated.group.id)
        // joined again since, so the latest word about this person is not their leaving
        try services.groups.addMember(me, to: joined.populated.group.id)
        try joined.adapter.zoneDeleted(joined.zone, reason: .deleted)
        #expect(joined.remembered == [joined.populated.group.id])
    }

    @Test func theHiddenGroupBehindAFriendIsNotRemembered() throws {
        let populated = try PopulatedDevice()
        let direct = SplitGroup(
            name: "Me", symbol: "person.fill", currencyCode: "USD", kind: .friend,
            memberIDs: [populated.me.id, populated.sam.id]
        )
        try populated.device.services.groups.create(direct)
        let zone = CKRecordZone.ID(zoneName: direct.id.description, ownerName: "_owner")
        populated.device.adapter.registerZone(zone)
        try populated.device.adapter.zoneDeleted(zone, reason: .deleted)
        // it has no name of its own to show: here it is called what the friend's phone called this person
        #expect(populated.device.services.takenAwayGroups.groups.isEmpty)
    }

    @Test func aGroupWithNoNameIsNotRemembered() throws {
        let joined = try Joined()
        let context = joined.device.tracker.context
        let group = try #require(try GroupRecord.find(recordName: joined.zone.zoneName, in: context))
        group.name = "  "
        try context.save()
        try joined.adapter.zoneDeleted(joined.zone, reason: .deleted)
        #expect(joined.remembered.isEmpty)
    }

    @Test(arguments: [ZoneDeletionReason.purged, .encryptedDataReset, .lost])
    func aZoneThatWentForAReasonNobodyCanNameIsNotRemembered(reason: ZoneDeletionReason) throws {
        let joined = try Joined()
        try joined.adapter.zoneDeleted(joined.zone, reason: reason)
        #expect(joined.remembered.isEmpty)
    }

    @Test func anotherICloudAccountRemembersNothing() throws {
        let joined = try Joined()
        let coordinator = SyncCoordinator(services: joined.device.services, adapter: joined.adapter)
        try coordinator.begin(user: "_alice")
        try coordinator.accountChanged(.switched(to: "_bob"))
        // the group stays as a local copy, in no zone of the new account
        #expect(joined.adapter.metadata.isDetached(zoneName: joined.zone.zoneName))
        #expect(joined.remembered.isEmpty)
        // nothing the new account's iCloud says about that name is about this person losing the group
        try coordinator.fetchedZones(modified: [], deleted: [(joined.zone, .deleted)])
        #expect(joined.remembered.isEmpty)
    }

    @Test func whatTheLastAccountLostIsNotToldToTheNextOne() throws {
        let joined = try Joined()
        let coordinator = SyncCoordinator(services: joined.device.services, adapter: joined.adapter)
        try coordinator.begin(user: "_alice")
        try coordinator.fetchedZones(modified: [], deleted: [(joined.zone, .deleted)])
        #expect(joined.remembered == [joined.populated.group.id])
        try coordinator.accountChanged(.switched(to: "_bob"))
        #expect(joined.remembered.isEmpty)
    }

    @Test func aGroupThatComesBackIsDropped() throws {
        let joined = try Joined()
        try joined.adapter.zoneDeleted(joined.zone, reason: .deleted)
        #expect(joined.remembered == [joined.populated.group.id])
        // invited again and joined: the zone is in iCloud for this person once more
        joined.adapter.registerZone(joined.zone)
        #expect(joined.remembered.isEmpty)
    }

    // MARK: Every way a shared zone is found gone

    @Test func aSharedGroupMissingAfterAFetchOfEverythingIsRemembered() throws {
        let joined = try Joined()
        let coordinator = SyncCoordinator(services: joined.device.services, adapter: joined.adapter)
        // this phone was away so long that iCloud lists everything again, and the group is not on the list
        coordinator.fetchFromNothingBegan(scope: .sharedDatabase)
        try coordinator.fetchFromNothingFinished(scope: .sharedDatabase)
        #expect(try joined.device.services.groups.group(id: joined.populated.group.id) == nil)
        #expect(joined.remembered == [joined.populated.group.id])
    }

    @Test func aSharedGroupFoundGoneByAFailedSaveIsRemembered() throws {
        let joined = try Joined()
        try joined.populated.addExpense()
        let coordinator = SyncCoordinator(services: joined.device.services, adapter: joined.adapter)
        coordinator.markReady()
        let sent = try #require(try joined.device.outgoing().records.first)
        try coordinator.sentRecords(
            saved: [], failedSaves: [(sent, CKError(.zoneNotFound))], deleted: [], failedDeletes: [:], scope: .sharedDatabase
        )
        #expect(joined.remembered == [joined.populated.group.id])
    }

    @Test func aFetchThatSaysTheZoneIsDeletedIsRemembered() throws {
        let joined = try Joined()
        let coordinator = SyncCoordinator(services: joined.device.services, adapter: joined.adapter)
        try coordinator.fetchedZones(modified: [], deleted: [(joined.zone, .deleted)])
        #expect(joined.remembered == [joined.populated.group.id])
    }

    @Test func aZoneWithAKnownGroupsNameButAnotherOwnerRemembersNothing() throws {
        let joined = try Joined()
        let impostor = CKRecordZone.ID(zoneName: joined.zone.zoneName, ownerName: "_someone_else")
        try joined.adapter.zoneDeleted(impostor, reason: .deleted)
        #expect(try joined.device.services.groups.group(id: joined.populated.group.id) != nil)
        #expect(joined.remembered.isEmpty)
    }
}
