import CloudKit
import Foundation
import SpltCore
import Testing
@testable import Splt

/// Keeps a store on real iCloud to the groups its test made.
///
/// An engine fetches everything the signed in account has, which includes groups made before the test
/// run, and the app rightly writes into some of what it fetches: a newer name for its own person, a
/// missing membership, item picks folded into an expense. So a test engine is not told about other
/// zones, and nothing for them gets into its queue.
@MainActor
final class OwnZonesBackend: CloudKitBackend {
    private let base: any CloudKitBackend
    private let zones: Set<String>
    /// Zones that something tried to queue a change for. Empty unless the filter on what arrives missed something.
    private(set) var blocked: [CKRecordZone.ID] = []
    private(set) var delegates: [DatabaseScope: OwnZonesDelegate] = [:]

    init(_ base: any CloudKitBackend, groups: [GroupID]) {
        self.base = base
        zones = Set(groups.map(\.description))
    }

    var containerIdentifier: String { base.containerIdentifier }
    var shareService: ShareService { base.shareService }

    func userRecordName() async throws -> String { try await base.userRecordName() }
    func accept(_ metadata: CKShare.Metadata) async throws { try await base.accept(metadata) }
    func shareMetadata(for url: URL) async throws -> CKShare.Metadata { try await base.shareMetadata(for: url) }

    func groupShare(_ share: CKShare, groupName: String) throws -> GroupShare {
        try base.groupShare(share, groupName: groupName)
    }

    func records(in zone: CKRecordZone.ID, receive: @MainActor ([CKRecord]) throws -> Void) async throws {
        guard zones.contains(zone.zoneName) else { return }
        try await base.records(in: zone, receive: receive)
    }

    func engineFactory(for scope: DatabaseScope) -> DatabaseSyncer.EngineFactory {
        let make = base.engineFactory(for: scope)
        return { serialization, syncer in
            // the app only ever hands over its DatabaseSyncer, and going on without the filter is not an option
            let delegate = OwnZonesDelegate(zones: self.zones, syncer: syncer as! DatabaseSyncer)
            self.delegates[scope] = delegate
            return OwnZonesHandle(make(serialization, delegate), delegate: delegate, zones: self.zones) {
                self.blocked.append($0)
            }
        }
    }
}

/// Stands between a CKSyncEngine and its `DatabaseSyncer`, and leaves out what is about other zones.
@MainActor
final class OwnZonesDelegate: CKSyncEngineDelegate {
    private let zones: Set<String>
    private weak var syncer: DatabaseSyncer?

    init(zones: Set<String>, syncer: DatabaseSyncer) {
        self.zones = zones
        self.syncer = syncer
    }

    /// What `DatabaseSyncer.handle` gets, without anything about other zones.
    func deliver(_ input: SyncEngineInput) {
        switch input {
        case .fetchedZones(let modified, let deleted):
            syncer?.handle(.fetchedZones(
                modified: modified.filter { zones.contains($0.zoneName) },
                deleted: deleted.filter { zones.contains($0.id.zoneName) }
            ))
        case .fetchedRecords(let modifications, let deletions):
            syncer?.handle(.fetchedRecords(
                modifications: modifications.filter { zones.contains($0.recordID.zoneID.zoneName) },
                deletions: deletions.filter { zones.contains($0.id.zoneID.zoneName) }
            ))
        default:
            syncer?.handle(input)
        }
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        if case .didFetchRecordZoneChanges(let fetched) = event, !zones.contains(fetched.zoneID.zoneName) { return }
        guard let input = SyncEngineInput(event) else { return }
        deliver(input)
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        await syncer?.nextRecordZoneChangeBatch(context, syncEngine: syncEngine)
    }
}

/// An engine whose queue only takes changes for the test's own zones.
@MainActor
final class OwnZonesHandle: SyncEngineHandle {
    private let engine: any SyncEngineHandle
    /// Held here because the engine is not relied on to keep its delegate alive.
    private let delegate: OwnZonesDelegate
    private let zones: Set<String>
    private let block: (CKRecordZone.ID) -> Void

    init(
        _ engine: any SyncEngineHandle, delegate: OwnZonesDelegate, zones: Set<String>,
        block: @escaping (CKRecordZone.ID) -> Void
    ) {
        self.engine = engine
        self.delegate = delegate
        self.zones = zones
        self.block = block
    }

    private func allows(_ zone: CKRecordZone.ID) -> Bool {
        if zones.contains(zone.zoneName) { return true }
        block(zone)
        return false
    }

    func add(pendingRecordZoneChanges changes: [CKSyncEngine.PendingRecordZoneChange]) {
        engine.add(pendingRecordZoneChanges: changes.filter { change in
            switch change {
            case .saveRecord(let id), .deleteRecord(let id): allows(id.zoneID)
            @unknown default: false
            }
        })
    }

    func add(pendingDatabaseChanges changes: [CKSyncEngine.PendingDatabaseChange]) {
        engine.add(pendingDatabaseChanges: changes.filter { change in
            switch change {
            case .saveZone(let zone): allows(zone.zoneID)
            case .deleteZone(let id): allows(id)
            @unknown default: false
            }
        })
    }

    func remove(pendingRecordZoneChanges changes: [CKSyncEngine.PendingRecordZoneChange]) {
        engine.remove(pendingRecordZoneChanges: changes)
    }

    func sendChanges() async throws { try await engine.sendChanges() }
    func fetchChanges() async throws { try await engine.fetchChanges() }
    func cancelOperations() async { await engine.cancelOperations() }
}

extension SyncDevice {
    /// A profile of this device's own, which does not become the iCloud account running the test.
    ///
    /// A new profile takes the account's person id. A copy of it called "Me" would then be a newer
    /// version of the developer, in this store and on any other device of theirs that reads the test's
    /// group. A profile that already belongs to someone else is left as that person.
    @discardableResult
    func ensureTestProfile() throws -> Person {
        let me = try services.people.ensureMe(name: "Me")
        let tracker = tracker
        let record = try #require(try PersonRecord.find(recordName: me.id.description, in: tracker.context))
        record.claimedByCloudUserID = "_splt-live-test"
        tracker.recordEdit(record)
        try tracker.save()
        return me
    }
}
