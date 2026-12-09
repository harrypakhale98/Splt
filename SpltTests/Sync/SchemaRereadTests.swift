import CloudKit
import Foundation
import SpltCore
import Testing
@testable import Splt

/// A newer version reads fields an older one dropped. The engines never hand a record over twice, so
/// after an update every group is read once more, or the next edit here would clear what was missed.
@MainActor
@Suite("Reading groups again after an update")
struct SchemaRereadTests {
    @MainActor
    private struct Rig {
        let populated: PopulatedDevice
        let cloud = FakeCloud()
        let backend = FakeCloudKitBackend()
        let engine: CloudKitSyncEngine
        let zone: CKRecordZone.ID

        var device: SyncDevice { populated.device }
        var groupID: CKRecord.ID { CKRecord.ID(recordName: populated.zone, zoneID: zone) }

        /// A phone that has synced its group. With `updated`, an older version of the app did the syncing.
        init(updated: Bool = true) throws {
            populated = try PopulatedDevice()
            zone = CKRecordZone.ID(zoneName: populated.zone, ownerName: CKCurrentUserDefaultName)
            // a phone that has synced has long taken on its iCloud identity, which is itself an edit
            try IdentityAdopter(tracker: populated.device.adapter.tracker).adopt(userRecordName: "_alice")
            try cloud.upload(from: populated.device)
            if updated {
                for scope in DatabaseScope.allCases {
                    populated.device.store.saveEngineState(Data("saved".utf8), scope: scope)
                }
            }
            backend.store = populated.device.store
            engine = CloudKitSyncEngine(
                backend: backend, services: populated.device.services, store: populated.device.store,
                connectivity: { AsyncStream { _ in } }, reconcileDelay: .milliseconds(10)
            )
        }

        /// The server's copy of the group, holding a trip date that this phone never read.
        func serverGroup(tripStart: Date, modifiedAt: Date? = nil) throws -> CKRecord {
            let record = try #require(cloud.records[groupID])
            let copy = try #require(record.copy() as? CKRecord)
            copy["tripStart"] = tripStart as NSDate
            if let modifiedAt { copy[RecordSchema.modifiedAtKey] = modifiedAt as NSDate }
            backend.zoneRecords[zone] = [copy]
            return copy
        }

        func localGroup() throws -> GroupRecord {
            try #require(try GroupRecord.find(recordName: populated.zone, in: device.tracker.context))
        }

        /// Starts and waits for the first fetch, which comes after any reading again.
        func started() async {
            let before = backend.sharedHandle.fetchCount
            await engine.start()
            #expect(await eventually { backend.sharedHandle.fetchCount > before })
        }
    }

    private let tripStart = Date(timeIntervalSince1970: 1_760_000_000)

    @Test func aFieldThatWasNotReadBeforeIsFilledInAndKeptByTheNextEdit() async throws {
        let rig = try Rig()
        _ = try rig.serverGroup(tripStart: tripStart)
        await rig.started()
        #expect(try rig.localGroup().tripStart == tripStart)

        var group = try #require(try rig.device.services.groups.group(id: rig.populated.group.id))
        group.name = "Renamed"
        try rig.device.services.groups.update(group)
        let upload = try #require(try rig.device.adapter.outgoingRecord(for: rig.groupID))
        #expect(upload["tripStart"] as? Date == tripStart)
        await rig.engine.stop()
    }

    @Test func theGroupsAreReadOnlyOnce() async throws {
        let rig = try Rig()
        await rig.started()
        #expect(rig.backend.zoneReads == [rig.zone])
        await rig.engine.stop()
        await rig.started()
        #expect(rig.backend.zoneReads == [rig.zone])
        await rig.engine.stop()
    }

    @Test func aPhoneThatFetchesEverythingAnywayReadsNothingTwice() async throws {
        let rig = try Rig(updated: false)
        await rig.started()
        #expect(rig.backend.zoneReads.isEmpty)
        #expect(rig.device.store.loadMetadata().readSchema == RecordSchema.signature)
        await rig.engine.stop()
    }

    @Test func aReadThatFailsIsTriedAgain() async throws {
        let rig = try Rig()
        _ = try rig.serverGroup(tripStart: tripStart)
        rig.backend.zoneReadError = CKError(.networkUnavailable)
        await rig.started()
        #expect(rig.device.store.loadMetadata().readSchema == nil)
        await rig.engine.stop()

        rig.backend.zoneReadError = nil
        await rig.started()
        #expect(try rig.localGroup().tripStart == tripStart)
        #expect(rig.device.store.loadMetadata().readSchema == RecordSchema.signature)
        await rig.engine.stop()
    }

    @Test func aGroupThatIsGoneFromTheServerDoesNotHoldItUp() async throws {
        let rig = try Rig()
        rig.backend.zoneReadError = CKError(.zoneNotFound)
        await rig.started()
        #expect(rig.device.store.loadMetadata().readSchema == RecordSchema.signature)
        #expect(try rig.localGroup().deletedAt == nil)
        await rig.engine.stop()
    }

    @Test func anOlderCopyDoesNotReplaceTheVersionHere() async throws {
        let rig = try Rig()
        let before = try rig.localGroup().modifiedAt
        let old = try rig.serverGroup(tripStart: tripStart, modifiedAt: before.addingTimeInterval(-60))
        old["name"] = "Old name" as NSString
        await rig.started()
        #expect(try rig.localGroup().name == "Flat")
        #expect(try rig.localGroup().tripStart == nil)
        await rig.engine.stop()
    }
}
