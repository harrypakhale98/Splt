import CloudKit
import Foundation
import SpltCore
import Testing
@testable import Splt

/// The live test runs on an account that may already hold groups. These stand in for it with fakes:
/// nothing may be queued for a zone the test did not make.
@MainActor
@Suite("Live test isolation")
struct LiveTestIsolationTests {
    /// What the account running the test already has: a group of its own and one somebody shared with
    /// it, both written by the developer's phone before the run.
    @MainActor
    private struct Earlier {
        let own: Zone
        let shared: Zone
        /// The person the iCloud account is, in every group.
        let account = CloudIdentity.personID(forUserRecordName: "_alice")

        struct Zone {
            var id: CKRecordZone.ID
            var records: [CKRecord]
        }

        init() throws {
            own = try Self.zone(name: "Alex", user: "_alice", owner: CKCurrentUserDefaultName)
            // the account is not on this one's member list, which the app would repair by joining
            shared = try Self.zone(name: "Robin", user: "_robin", owner: "_robin")
        }

        private static func zone(name: String, user: String, owner: String) throws -> Zone {
            let phone = try SyncDevice(start: 1_740_000_000)
            let me = try phone.services.people.ensureMe(name: name)
            let group = SplitGroup(name: "Made earlier", currencyCode: "USD", memberIDs: [me.id])
            try phone.services.groups.create(group)
            try IdentityAdopter(tracker: phone.adapter.tracker).adopt(userRecordName: user)
            let cloud = FakeCloud()
            try cloud.upload(from: phone)
            let id = CKRecordZone.ID(zoneName: group.id.description, ownerName: owner)
            let records = cloud.records.values.map { record in
                let moved = CKRecord(recordType: record.recordType, recordID: CKRecord.ID(recordName: record.recordID.recordName, zoneID: id))
                for key in record.allKeys() { moved[key] = record[key] }
                return moved
            }
            return Zone(id: id, records: records)
        }
    }

    /// The first device of a live test, on a fake server.
    @MainActor
    private struct Rig {
        let populated: PopulatedDevice
        let fake = FakeCloudKitBackend()
        let backend: OwnZonesBackend
        let engine: CloudKitSyncEngine

        init(ownProfile: Bool = true, filtered: Bool = true) async throws {
            populated = try PopulatedDevice()
            try populated.addEverythingElse()
            if ownProfile { try populated.device.ensureTestProfile() }
            backend = OwnZonesBackend(fake, groups: [populated.group.id])
            engine = CloudKitSyncEngine(
                backend: filtered ? backend : fake, services: populated.device.services, store: populated.device.store,
                connectivity: { AsyncStream { _ in } }, reconcileDelay: .milliseconds(10)
            )
            await engine.start()
            let fake = fake
            let zone = populated.zone
            #expect(await eventually { fake.privateHandle.savedRecordIDs.contains { $0.zoneID.zoneName == zone } })
        }

        /// A fetch that brings `zone`, handed over where a real engine would hand it over.
        func fetch(_ zone: Earlier.Zone, scope: DatabaseScope) throws {
            let listed = SyncEngineInput.fetchedZones(modified: [zone.id], deleted: [])
            let records = SyncEngineInput.fetchedRecords(modifications: zone.records, deletions: [])
            if let delegate = backend.delegates[scope] {
                delegate.deliver(listed)
                delegate.deliver(records)
            } else {
                let syncer = try #require(engine.syncers.first { $0.scope == scope })
                syncer.handle(listed)
                syncer.handle(records)
            }
        }

        /// Everything either engine was asked to send for a zone other than the test's own.
        var queuedElsewhere: [CKRecordZone.ID] {
            [fake.privateHandle, fake.sharedHandle].flatMap { handle in
                handle.savedRecordIDs.map(\.zoneID) + handle.deletedRecordIDs.map(\.zoneID)
                    + handle.savedZoneIDs + handle.deletedZoneIDs
            }
            .filter { $0.zoneName != populated.zone }
        }

        /// The names this store would upload for the account's person into a zone.
        func accountNames(in zone: CKRecordZone.ID, account: PersonID) throws -> Set<String> {
            let adapter = SyncStoreAdapter(tracker: populated.device.tracker, store: populated.device.store)
            let id = CKRecord.ID(recordName: account.description, zoneID: zone)
            guard fake.privateHandle.savedRecordIDs.contains(id), let record = try adapter.outgoingRecord(for: id) else { return [] }
            return [record["name"] as? String ?? ""]
        }
    }

    /// Why the live test needs the two guards below.
    @Test func aProfileCalledMeRenamesTheAccountInAGroupMadeEarlier() async throws {
        let earlier = try Earlier()
        let rig = try await Rig(ownProfile: false, filtered: false)
        try rig.fetch(earlier.own, scope: .privateDatabase)
        #expect(try rig.accountNames(in: earlier.own.id, account: earlier.account) == ["Me"])
        await rig.engine.stop()
    }

    @Test func aTestEngineQueuesNothingForGroupsItDidNotMake() async throws {
        let earlier = try Earlier()
        let rig = try await Rig()
        try rig.fetch(earlier.own, scope: .privateDatabase)
        try rig.fetch(earlier.shared, scope: .sharedDatabase)
        // an edit of its own still goes out, and takes nothing for the other zones with it
        var group = try #require(try rig.populated.device.services.groups.group(id: rig.populated.group.id))
        group.name = "Renamed"
        try rig.populated.device.services.groups.update(group)
        try await rig.engine.sendChanges()

        #expect(rig.queuedElsewhere.isEmpty)
        #expect(rig.backend.blocked.isEmpty)
        // everyone in its own group is still sent, its profile included
        let sent = Set(rig.fake.privateHandle.savedRecordIDs.map(\.recordName))
        #expect(rig.populated.group.memberIDs.allSatisfy { sent.contains($0.description) })
        for zone in [earlier.own, earlier.shared] {
            #expect(try rig.populated.device.tracker.records(inZone: zone.id.zoneName).isEmpty)
        }
        await rig.engine.stop()
    }

    /// The second guard: should something about another zone get past the first, its queue refuses it.
    @Test func theQueueRefusesAnotherZoneEvenWhenItsRecordsGetIn() async throws {
        let earlier = try Earlier()
        let rig = try await Rig(ownProfile: false)
        let syncer = try #require(rig.engine.syncers.first { $0.scope == .privateDatabase })
        syncer.handle(.fetchedZones(modified: [earlier.own.id], deleted: []))
        syncer.handle(.fetchedRecords(modifications: earlier.own.records, deletions: []))
        #expect(rig.queuedElsewhere.isEmpty)
        #expect(rig.backend.blocked.contains(earlier.own.id))
        await rig.engine.stop()
    }

    /// Without the filter, so only the profile is under test.
    @Test func theTestProfileIsNotTheAccountsPerson() async throws {
        let earlier = try Earlier()
        let rig = try await Rig(filtered: false)
        try rig.fetch(earlier.own, scope: .privateDatabase)
        #expect(try rig.accountNames(in: earlier.own.id, account: earlier.account).isEmpty)
        #expect(!rig.fake.privateHandle.savedRecordIDs.contains { $0.recordName == earlier.account.description })
        #expect(try rig.populated.device.services.people.person(id: earlier.account)?.name == "Alex")
        await rig.engine.stop()
    }
}
