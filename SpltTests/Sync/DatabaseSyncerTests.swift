import CloudKit
import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Database syncer")
struct DatabaseSyncerTests {
    @MainActor
    private struct Rig {
        let populated: PopulatedDevice
        let coordinator: SyncCoordinator
        let handle = FakeEngineHandle()
        let syncer: DatabaseSyncer
        let cloud = FakeCloud()

        var device: SyncDevice { populated.device }

        init() throws {
            populated = try PopulatedDevice()
            coordinator = SyncCoordinator(services: populated.device.services, adapter: populated.device.adapter)
            syncer = DatabaseSyncer(scope: .privateDatabase, coordinator: coordinator, store: populated.device.store)
            let handle = handle
            syncer.start { _, _ in handle }
            coordinator.attach(syncer, for: .privateDatabase)
            coordinator.markReady()
        }

        /// A record the engine is about to upload for a fresh edit, as the engine would hand it back.
        func pendingExpenseRecord() throws -> CKRecord {
            try populated.addExpense("Edited \(UUID().uuidString.prefix(4))")
            return try #require(try device.outgoing().records.first { $0.recordType == "Expense" })
        }
    }

    // MARK: Queueing

    @Test func aPlanBecomesPendingChangesInTheEngine() throws {
        let rig = try Rig()
        try rig.populated.addExpense()
        let plan = try rig.device.adapter.collectOutgoing()
        rig.syncer.queue(plan)
        #expect(rig.handle.savedZoneIDs == plan.zonesToSave)
        #expect(Set(rig.handle.savedRecordIDs) == Set(plan.saves))
        #expect(rig.handle.deletedRecordIDs.isEmpty)
    }

    @Test func deletesAndZoneRemovalsAreQueuedToo() throws {
        let rig = try Rig()
        let zone = CKRecordZone.ID(zoneName: "Z", ownerName: CKCurrentUserDefaultName)
        let left = CKRecordZone.ID(zoneName: "L", ownerName: "_owner")
        let record = CKRecord.ID(recordName: "R", zoneID: zone)
        rig.syncer.queue(OutgoingPlan(deletes: [record], zonesToDelete: [zone], zonesToLeave: [left]))
        // a zone of your own is deleted, and a group you joined is left by deleting its share record
        #expect(rig.handle.deletedRecordIDs == [record, left.zoneWideShareID])
        #expect(rig.handle.deletedZoneIDs == [zone])
        #expect(rig.handle.leftZoneIDs == [left])
        rig.syncer.queue(OutgoingPlan())
        #expect(rig.handle.recordChanges.count == 2)
    }

    @Test func singleSavesAndZonesCanBeQueuedAgain() throws {
        let rig = try Rig()
        let zone = CKRecordZone.ID(zoneName: "Z", ownerName: CKCurrentUserDefaultName)
        let record = CKRecord.ID(recordName: "R", zoneID: zone)
        rig.syncer.queue(saves: [record])
        rig.syncer.queue(zonesToSave: [zone])
        rig.syncer.queue(zonesToDelete: [zone])
        #expect(rig.handle.savedRecordIDs == [record])
        #expect(rig.handle.savedZoneIDs == [zone])
        #expect(rig.handle.deletedZoneIDs == [zone])
    }

    @Test func queueingBeforeStartOrAfterStopDoesNothing() async throws {
        let rig = try Rig()
        await rig.syncer.stop()
        #expect(rig.handle.cancelCount == 1)
        rig.syncer.queue(saves: [CKRecord.ID(recordName: "R", zoneID: CKRecordZone.ID(zoneName: "Z", ownerName: CKCurrentUserDefaultName))])
        #expect(rig.handle.recordChanges.isEmpty)
        try await rig.syncer.sendChanges()
        #expect(rig.handle.sendCount == 0)
    }

    // MARK: Batches

    @Test func theBatchHoldsTheCurrentRecordsAndDeletes() async throws {
        let rig = try Rig()
        try rig.populated.addExpense()
        let plan = try rig.device.adapter.collectOutgoing()
        let tombstone = CKRecord.ID(recordName: "Gone", zoneID: plan.saves[0].zoneID)
        let pending = plan.saves.map { CKSyncEngine.PendingRecordZoneChange.saveRecord($0) } + [.deleteRecord(tombstone)]
        let batch = try #require(await rig.syncer.batch(from: pending, scope: .all))
        #expect(Set(batch.recordsToSave.map(\.recordID)) == Set(plan.saves))
        #expect(batch.recordIDsToDelete == [tombstone])
        #expect(batch.recordsToSave.allSatisfy { $0.object(forKey: RecordSchema.modifiedAtKey) != nil })
    }

    @Test func changesOutsideTheAllowedScopeOrWithoutRecordsAreLeftOut() async throws {
        let rig = try Rig()
        try rig.populated.addExpense()
        let plan = try rig.device.adapter.collectOutgoing()
        let pending = plan.saves.map { CKSyncEngine.PendingRecordZoneChange.saveRecord($0) }
        let elsewhere = CKRecordZone.ID(zoneName: "Other", ownerName: CKCurrentUserDefaultName)
        #expect(await rig.syncer.batch(from: pending, scope: .zoneIDs([elsewhere])) == nil)
        #expect(await rig.syncer.batch(from: [], scope: .all) == nil)

        let unknown = CKRecord.ID(recordName: UUID().uuidString, zoneID: plan.saves[0].zoneID)
        let batch = await rig.syncer.batch(from: [.saveRecord(unknown)], scope: .all)
        #expect(batch?.recordsToSave.isEmpty ?? true)
    }

    @Test func recordsThatAreAlreadySyncedAreDroppedFromTheBatch() async throws {
        let rig = try Rig()
        try rig.populated.addExpense()
        try rig.cloud.upload(from: rig.device)
        let ids = rig.cloud.records.keys.map { CKSyncEngine.PendingRecordZoneChange.saveRecord($0) }
        let batch = await rig.syncer.batch(from: ids, scope: .all)
        #expect(batch?.recordsToSave.isEmpty ?? true)
    }

    @Test func aPendingSaveWithNothingLeftToSendIsTakenOutOfTheEngine() async throws {
        let rig = try Rig()
        try rig.populated.addExpense()
        try rig.cloud.upload(from: rig.device)
        let synced = Array(rig.cloud.records.keys)
        let fresh = try rig.pendingExpenseRecord().recordID
        let gone = CKRecord.ID(recordName: "Gone", zoneID: fresh.zoneID)
        rig.syncer.queue(OutgoingPlan(saves: synced + [fresh], deletes: [gone]))
        #expect(rig.handle.savedRecordIDs.count == synced.count + 1)

        let batch = try #require(await rig.syncer.batch(from: rig.handle.recordChanges, scope: .all))
        #expect(batch.recordsToSave.map(\.recordID) == [fresh])
        #expect(rig.handle.savedRecordIDs == [fresh])
        #expect(rig.handle.deletedRecordIDs == [gone])
    }

    // MARK: State and status

    @Test func stateUpdatesArePersistedForTheNextLaunch() throws {
        let rig = try Rig()
        #expect(!rig.syncer.hasSavedState)
        rig.syncer.handle(.stateUpdate(Data([1, 2, 3])))
        #expect(rig.syncer.hasSavedState)
        #expect(rig.device.store.loadEngineState(.privateDatabase) == Data([1, 2, 3]))
        #expect(rig.device.store.loadEngineState(.sharedDatabase) == nil)
    }

    @Test func savedStateThatCannotBeReadStartsFresh() throws {
        let rig = try Rig()
        rig.device.store.saveEngineState(Data("garbage".utf8), scope: .privateDatabase)
        var received: [Bool] = []
        rig.syncer.start { serialization, _ in
            received.append(serialization == nil)
            return FakeEngineHandle()
        }
        #expect(received == [true])
    }

    @Test func runningOperationsShowAsSyncing() throws {
        let rig = try Rig()
        rig.syncer.handle(.operationStarted)
        #expect(rig.coordinator.status == .syncing)
        rig.syncer.handle(.operationEnded)
        #expect(rig.coordinator.status == .idle)
    }

    @Test func anExpiredChangeTokenStartsAgainFromNothing() async throws {
        let populated = try PopulatedDevice()
        let coordinator = SyncCoordinator(services: populated.device.services, adapter: populated.device.adapter)
        let syncer = DatabaseSyncer(scope: .privateDatabase, coordinator: coordinator, store: populated.device.store)
        let first = FakeEngineHandle(), second = FakeEngineHandle()
        first.fetchError = CKError(.changeTokenExpired)
        var made = 0
        syncer.start { _, _ in
            made += 1
            return made == 1 ? first : second
        }
        coordinator.attach(syncer, for: .privateDatabase)
        coordinator.markReady()
        populated.device.store.saveEngineState(Data([1]), scope: .privateDatabase)

        await #expect(throws: CKError.self) { try await syncer.fetchChanges() }
        #expect(await eventually { second.fetchCount == 1 })
        #expect(made == 2)
        #expect(first.cancelCount == 1)
        #expect(populated.device.store.loadEngineState(.privateDatabase) == nil)

        // a second expiry in the same run is only reported, so nothing can go round in circles
        second.fetchError = CKError(.changeTokenExpired)
        await #expect(throws: CKError.self) { try await syncer.fetchChanges() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(made == 2)
        await syncer.stop()
    }

    @Test func aFetchedBatchThatCouldNotBeAppliedIsFetchedAgainThisRun() async throws {
        let populated = try PopulatedDevice()
        let coordinator = SyncCoordinator(services: populated.device.services, adapter: populated.device.adapter)
        let syncer = DatabaseSyncer(scope: .privateDatabase, coordinator: coordinator, store: populated.device.store)
        let first = FakeEngineHandle(), second = FakeEngineHandle()
        var made = 0
        syncer.start { _, _ in
            made += 1
            return made == 1 ? first : second
        }
        coordinator.attach(syncer, for: .privateDatabase)
        coordinator.markReady()
        syncer.applyFault = { input in
            if case .fetchedRecords = input { throw CKError(.internalError) }
        }
        syncer.handle(.fetchedRecords(modifications: [], deletions: []))
        syncer.applyFault = nil
        // a new engine fetches everything again, and its state is kept once it is in place
        #expect(await eventually { second.fetchCount == 1 })
        #expect(made == 2)
        syncer.handle(.stateUpdate(Data([2])))
        #expect(populated.device.store.loadEngineState(.privateDatabase) == Data([2]))

        // a second failure in the same run waits for the next launch, so a full disk can't go round in circles
        syncer.applyFault = { input in
            if case .fetchedRecords = input { throw CKError(.internalError) }
        }
        syncer.handle(.fetchedRecords(modifications: [], deletions: []))
        try await Task.sleep(for: .milliseconds(50))
        #expect(made == 2)
        #expect(populated.device.store.loadEngineState(.privateDatabase) == nil)
        await syncer.stop()
    }

    /// After its saved state is lost, an engine starts from nothing and the server lists every zone.
    @Test func aGroupTheServerNoLongerListsStaysAsALocalCopyAndIsNotSentBack() async throws {
        let populated = try PopulatedDevice()
        try populated.addExpense()
        let other = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [populated.me.id])
        try populated.device.services.groups.create(other)
        let cloud = FakeCloud()
        try cloud.upload(from: populated.device)
        let kept = CKRecordZone.ID(zoneName: populated.zone, ownerName: CKCurrentUserDefaultName)
        let gone = CKRecordZone.ID(zoneName: other.id.description, ownerName: CKCurrentUserDefaultName)
        #expect(populated.device.adapter.metadata.isKnown(zoneName: gone.zoneName))

        let coordinator = SyncCoordinator(services: populated.device.services, adapter: populated.device.adapter)
        let syncer = DatabaseSyncer(scope: .privateDatabase, coordinator: coordinator, store: populated.device.store)
        let handle = FakeEngineHandle()
        syncer.start { _, _ in handle }
        coordinator.attach(syncer, for: .privateDatabase)
        coordinator.markReady()
        // a group made on this device after the fetch began is not listed back to it, and is left alone
        let fresh = SplitGroup(name: "New", currencyCode: "USD", memberIDs: [populated.me.id])
        try populated.device.services.groups.create(fresh)
        try cloud.upload(from: populated.device)

        syncer.handle(.fetchedZones(modified: [kept], deleted: []))
        try await syncer.fetchChanges()

        let metadata = populated.device.adapter.metadata
        #expect(metadata.isKnown(zoneName: kept.zoneName))
        #expect(metadata.isKnown(zoneName: fresh.id.description))
        #expect(!metadata.isKnown(zoneName: gone.zoneName))
        #expect(metadata.isDetached(zoneName: gone.zoneName))
        #expect(try populated.device.services.groups.group(id: other.id) != nil)
        try populated.device.services.groups.setArchived(true, id: other.id)
        #expect(try populated.device.adapter.collectOutgoing().isEmpty)

        // an ordinary fetch afterwards lists only what changed, and decides nothing
        try await syncer.fetchChanges()
        #expect(populated.device.adapter.metadata.isKnown(zoneName: kept.zoneName))
        await syncer.stop()
    }

    /// The engine saves its state while it fetches, so after the app closes mid fetch the next launch
    /// goes on with an ordinary fetch. Which groups the server never listed must still be decided.
    @Test func aFetchFromNothingCutShortStillFindsTheGroupsThatAreGone() throws {
        let populated = try PopulatedDevice()
        try populated.addExpense()
        let other = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [populated.me.id])
        try populated.device.services.groups.create(other)
        try FakeCloud().upload(from: populated.device)
        let kept = CKRecordZone.ID(zoneName: populated.zone, ownerName: CKCurrentUserDefaultName)
        let gone = other.id.description

        let first = SyncCoordinator(services: populated.device.services, adapter: populated.device.adapter)
        first.fetchFromNothingBegan(scope: .privateDatabase)
        try first.fetchedZones(modified: [kept], deleted: [])
        #expect(populated.device.adapter.metadata.unlistedZones?[.privateDatabase] == [gone])

        // the app closes here, and the next launch finishes the fetch
        let next = SyncCoordinator(services: populated.device.services, adapter: populated.device.adapter)
        #expect(next.isFetchingFromNothing(scope: .privateDatabase))
        #expect(!next.isFetchingFromNothing(scope: .sharedDatabase))
        try next.fetchFromNothingFinished(scope: .privateDatabase)

        let metadata = populated.device.adapter.metadata
        #expect(metadata.isKnown(zoneName: kept.zoneName))
        #expect(!metadata.isKnown(zoneName: gone))
        #expect(metadata.isDetached(zoneName: gone))
        #expect(metadata.unlistedZones == nil)
        #expect(!next.isFetchingFromNothing(scope: .privateDatabase))
    }

    /// The first engine's fetch comes back fine although one zone's token had expired, by which time a
    /// new engine is on its way. That return says nothing about what the server lists.
    @Test func aFetchThatLostAZoneDecidesNothingAboutWhichGroupsAreGone() async throws {
        let populated = try PopulatedDevice()
        try populated.addExpense()
        let cloud = FakeCloud()
        try cloud.upload(from: populated.device)
        let zone = CKRecordZone.ID(zoneName: populated.zone, ownerName: CKCurrentUserDefaultName)
        let coordinator = SyncCoordinator(services: populated.device.services, adapter: populated.device.adapter)
        let syncer = DatabaseSyncer(scope: .privateDatabase, coordinator: coordinator, store: populated.device.store)
        let first = FakeEngineHandle(), second = FakeEngineHandle()
        first.onFetch = { [weak syncer] in syncer?.handle(.zoneFetchFailed(CKError(.changeTokenExpired))) }
        second.onFetch = { [weak syncer] in syncer?.handle(.fetchedZones(modified: [zone], deleted: [])) }
        var made = 0
        syncer.start { _, _ in
            made += 1
            return made == 1 ? first : second
        }
        coordinator.attach(syncer, for: .privateDatabase)
        coordinator.markReady()

        try await syncer.fetchChanges()
        #expect(populated.device.adapter.metadata.isKnown(zoneName: zone.zoneName))
        #expect(await eventually { second.fetchCount == 1 })
        #expect(made == 2)
        #expect(populated.device.adapter.metadata.isKnown(zoneName: zone.zoneName))
        #expect(!populated.device.adapter.metadata.isDetached(zoneName: zone.zoneName))
        await syncer.stop()
    }

    @Test func aStoppedSyncerHasFetchedNothingAndSaysSo() async throws {
        let populated = try PopulatedDevice()
        try populated.addExpense()
        let cloud = FakeCloud()
        try cloud.upload(from: populated.device)
        let coordinator = SyncCoordinator(services: populated.device.services, adapter: populated.device.adapter)
        let syncer = DatabaseSyncer(scope: .privateDatabase, coordinator: coordinator, store: populated.device.store)
        syncer.start { _, _ in FakeEngineHandle() }
        await syncer.stop()
        await #expect(throws: SyncError.notReady) { try await syncer.fetchChanges() }
        #expect(populated.device.adapter.metadata.isKnown(zoneName: populated.zone))
        #expect(!populated.device.adapter.metadata.isDetached(zoneName: populated.zone))
    }

    @Test func aZoneThatFailedStillShowsAfterTheFetchAsAWholeWentThrough() async throws {
        let rig = try Rig()
        rig.handle.onFetch = { [weak syncer = rig.syncer] in syncer?.handle(.zoneFetchFailed(CKError(.quotaExceeded))) }
        try await rig.syncer.fetchChanges()
        guard case .error = rig.coordinator.status else {
            Issue.record("expected the failure to stay, got \(rig.coordinator.status)")
            return
        }
        // the next fetch that loses nothing clears it
        rig.handle.onFetch = nil
        try await rig.syncer.fetchChanges()
        #expect(rig.coordinator.status == .idle)
    }

    @Test func aZoneThatCouldNotBeFetchedDoesNotReadAsUpToDate() throws {
        let rig = try Rig()
        rig.syncer.handle(.zoneFetchFailed(CKError(.quotaExceeded)))
        guard case .error = rig.coordinator.status else {
            Issue.record("expected an error status, got \(rig.coordinator.status)")
            return
        }
    }

    @Test func anAccountThatIsNotReadyYetIsAWaitAndNotAMissingAccount() {
        #expect(SyncFailure(CKError(.accountTemporarilyUnavailable)) == .transient(retryAfter: nil))
        #expect(SyncFailure(CKError(.notAuthenticated)) == .noAccount)
    }

    @Test func aSignOutShowsNoAccount() throws {
        let rig = try Rig()
        rig.syncer.handle(.account(.signedOut))
        #expect(rig.coordinator.status == .noAccount)
    }

    @Test func fetchesReportSuccessAndFailure() async throws {
        let rig = try Rig()
        try await rig.syncer.fetchChanges()
        #expect(rig.handle.fetchCount == 1)
        rig.handle.fetchError = CKError(.networkUnavailable)
        await #expect(throws: CKError.self) { try await rig.syncer.fetchChanges() }
        #expect(rig.coordinator.status == .offline)
        rig.handle.fetchError = nil
        try await rig.syncer.fetchChanges()
        #expect(rig.coordinator.status == .idle)
    }

    // MARK: Fetched changes

    @Test func fetchedRecordsAreAppliedToTheStore() throws {
        let source = try PopulatedDevice()
        try source.addExpense("Taxi")
        let cloud = FakeCloud()
        try cloud.upload(from: source.device)
        let rig = try Rig()
        rig.syncer.handle(.fetchedRecords(modifications: Array(cloud.records.values), deletions: []))
        let titles = try rig.device.services.expenses.expenses(in: source.group.id).map(\.title)
        #expect(titles == ["Taxi"])
    }

    @Test func fetchedZonesAreRememberedAndDeletedZonesRetireTheirGroup() throws {
        let rig = try Rig()
        let owner = CKRecordZone.ID(zoneName: rig.populated.zone, ownerName: "_owner")
        rig.syncer.handle(.fetchedZones(modified: [owner], deleted: []))
        #expect(rig.device.adapter.metadata.zones[rig.populated.zone]?.scope == .sharedDatabase)
        rig.syncer.handle(.fetchedZones(modified: [], deleted: [(owner, .deleted)]))
        #expect(try rig.device.services.groups.group(id: rig.populated.group.id) == nil)
    }

    // MARK: Failed saves

    private func fail(_ rig: Rig, _ record: CKRecord, _ error: CKError) {
        rig.syncer.handle(.sentRecords(saved: [], failedSaves: [(record, error)], deleted: [], failedDeletes: [:]))
    }

    @Test func fullStorageKeepsTheChangeAndShowsAFriendlyError() throws {
        let rig = try Rig()
        let record = try rig.pendingExpenseRecord()
        fail(rig, record, CKError(.quotaExceeded))
        guard case .error(let message) = rig.coordinator.status else {
            Issue.record("expected an error status")
            return
        }
        #expect(message.contains("storage"))
        #expect(try rig.device.tracker.pendingChanges().contains { $0.recordName == record.recordID.recordName })
        #expect(rig.handle.savedRecordIDs.isEmpty)
    }

    @Test func noNetworkKeepsTheChangeAndShowsOffline() throws {
        let rig = try Rig()
        let record = try rig.pendingExpenseRecord()
        fail(rig, record, CKError(.networkUnavailable))
        #expect(rig.coordinator.status == .offline)
        #expect(try rig.device.tracker.pendingChanges().contains { $0.recordName == record.recordID.recordName })
    }

    @Test func aNewerServerVersionReplacesTheLocalOneWithoutAResend() throws {
        let rig = try Rig()
        let record = try rig.pendingExpenseRecord()
        var payload = try RecordMapper.payload(from: record)
        payload.modifiedAt = payload.modifiedAt.addingTimeInterval(1_000)
        payload.fields.set("title", "From the server")
        let server = RecordMapper.record(for: payload, in: record.recordID.zoneID, systemFields: payload.systemFields)
        fail(rig, record, CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server]))
        let id = ExpenseID(rawValue: try #require(UUID(uuidString: record.recordID.recordName)))
        #expect(try rig.device.services.expenses.expense(id: id)?.title == "From the server")
        #expect(!rig.handle.savedRecordIDs.contains(record.recordID))
        #expect(rig.coordinator.status == .idle)
    }

    @Test func aNewerLocalVersionIsQueuedAgainAfterAConflict() throws {
        let rig = try Rig()
        let record = try rig.pendingExpenseRecord()
        var payload = try RecordMapper.payload(from: record)
        payload.modifiedAt = payload.modifiedAt.addingTimeInterval(-1_000)
        payload.fields.set("title", "Stale server title")
        let server = RecordMapper.record(for: payload, in: record.recordID.zoneID, systemFields: payload.systemFields)
        fail(rig, record, CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server]))
        #expect(rig.handle.savedRecordIDs.contains(record.recordID))
        #expect(rig.coordinator.status == .idle)
    }

    @Test func aMissingZoneIsCreatedAgainAndTheRecordSentAfterIt() throws {
        let rig = try Rig()
        let record = try rig.pendingExpenseRecord()
        fail(rig, record, CKError(.zoneNotFound))
        #expect(rig.handle.savedZoneIDs == [record.recordID.zoneID])
        #expect(rig.handle.savedRecordIDs == [record.recordID])
    }

    @Test func aRecordMissingOnTheServerIsSentAsNewWithoutOldSystemFields() throws {
        let rig = try Rig()
        let record = try rig.pendingExpenseRecord()
        let stored = try #require(try ExpenseRecord.find(recordName: record.recordID.recordName, in: rig.device.tracker.context))
        stored.systemFields = Data([9])
        fail(rig, record, CKError(.unknownItem))
        #expect(stored.systemFields == nil)
        #expect(stored.isDirty)
        #expect(rig.handle.savedRecordIDs == [record.recordID])
    }

    /// A recurring expense that is in iCloud, and the save this phone is about to send for it after adding what came due.
    private func pendingTemplate(_ rig: Rig) throws -> (stored: RecurringExpenseRecord, sent: CKRecord) {
        try rig.populated.addEverythingElse()
        try rig.cloud.upload(from: rig.device)
        let start = rig.device.clock.start
        try rig.device.services.recurring.createDueExpenses(through: start.addingTimeInterval(40 * 86_400))
        let sent = try #require(try rig.device.outgoing().records.first { $0.recordType == "RecurringExpense" })
        let stored = try #require(
            try RecurringExpenseRecord.find(recordName: sent.recordID.recordName, in: rig.device.tracker.context)
        )
        return (stored, sent)
    }

    @Test func aRecurringExpenseDeletedOnAnotherPhoneIsNotSentBack() async throws {
        let rig = try Rig()
        let (stored, sent) = try pendingTemplate(rig)
        // the phone hadn't heard of the delete yet, and hears of it in the fetch that asks why the record is gone
        rig.handle.onFetch = { [syncer = rig.syncer, id = sent.recordID] in
            syncer.handle(.fetchedRecords(modifications: [], deletions: [(id: id, recordType: "RecurringExpense")]))
        }
        fail(rig, sent, CKError(.unknownItem))
        #expect(!rig.handle.savedRecordIDs.contains(sent.recordID))
        #expect(await eventually { stored.deletedAt != nil })
        try await Task.sleep(for: .milliseconds(50))
        #expect(!stored.isDirty)
        #expect(!rig.handle.savedRecordIDs.contains(sent.recordID))
        #expect(try rig.device.services.recurring.templates(in: rig.populated.group.id).isEmpty)
    }

    @Test func aRecurringExpenseTheServerLostIsSentAsNewOnceAFetchSaysNothing() async throws {
        let rig = try Rig()
        let (stored, sent) = try pendingTemplate(rig)
        #expect(stored.systemFields != nil)
        fail(rig, sent, CKError(.unknownItem))
        #expect(await eventually { rig.handle.savedRecordIDs.contains(sent.recordID) })
        #expect(rig.handle.fetchCount == 1)
        #expect(stored.systemFields == nil)
        #expect(stored.isDirty)
    }

    @Test func aMissingRecurringExpenseWaitsWhileTheServerCannotBeAsked() async throws {
        let rig = try Rig()
        let (stored, sent) = try pendingTemplate(rig)
        rig.handle.fetchError = CKError(.networkUnavailable)
        fail(rig, sent, CKError(.unknownItem))
        #expect(await eventually { rig.handle.fetchCount == 1 })
        try await Task.sleep(for: .milliseconds(50))
        // still waiting and still known to iCloud, so the next attempt asks again
        #expect(stored.isDirty)
        #expect(stored.systemFields != nil)
        #expect(!rig.handle.savedRecordIDs.contains(sent.recordID))
    }

    @Test func aSuccessfulSendClearsAnEarlierProblem() throws {
        let rig = try Rig()
        let record = try rig.pendingExpenseRecord()
        fail(rig, record, CKError(.networkUnavailable))
        #expect(rig.coordinator.status == .offline)
        rig.syncer.handle(.sentRecords(saved: [record], failedSaves: [], deleted: [], failedDeletes: [:]))
        #expect(rig.coordinator.status == .idle)
        #expect(try rig.device.tracker.pendingChanges().filter { $0.recordType == .expense }.isEmpty)
    }

    @Test func zoneSavesAndDeletesAreRecorded() throws {
        let rig = try Rig()
        let zone = CKRecordZone.ID(zoneName: rig.populated.zone, ownerName: CKCurrentUserDefaultName)
        rig.syncer.handle(.sentZones(saved: [CKRecordZone(zoneID: zone)], failedSaves: [], deleted: [], failedDeletes: [:]))
        #expect(rig.device.adapter.metadata.zones[rig.populated.zone] != nil)
        rig.syncer.handle(.sentZones(saved: [], failedSaves: [], deleted: [zone], failedDeletes: [:]))
        #expect(rig.device.adapter.metadata.zones[rig.populated.zone] == nil)
    }

    @Test func aFailedZoneSaveIsShown() throws {
        let rig = try Rig()
        let zone = CKRecordZone(zoneID: CKRecordZone.ID(zoneName: "Z", ownerName: CKCurrentUserDefaultName))
        rig.syncer.handle(.sentZones(saved: [], failedSaves: [(zone, CKError(.quotaExceeded))], deleted: [], failedDeletes: [:]))
        if case .error = rig.coordinator.status {} else { Issue.record("expected an error status") }
    }

    @Test func aFailedDeleteOfAMissingRecordCountsAsDone() throws {
        let rig = try Rig()
        let zone = CKRecordZone.ID(zoneName: "Z", ownerName: CKCurrentUserDefaultName)
        let id = CKRecord.ID(recordName: UUID().uuidString, zoneID: zone)
        rig.syncer.handle(.sentRecords(saved: [], failedSaves: [], deleted: [], failedDeletes: [id: CKError(.unknownItem)]))
        #expect(rig.coordinator.status == .idle)
        rig.syncer.handle(.sentRecords(saved: [], failedSaves: [], deleted: [], failedDeletes: [id: CKError(.networkFailure)]))
        #expect(rig.coordinator.status == .offline)
    }

    @Test func signingBackInFetchesEverythingAgainAndLooksForGroupsThatWent() throws {
        let rig = try Rig()
        // the first fetch has listed every group
        let zone = CKRecordZone.ID(zoneName: rig.populated.zone, ownerName: CKCurrentUserDefaultName)
        rig.syncer.handle(.fetchedZones(modified: [zone], deleted: []))
        rig.device.adapter.updateMetadata { $0.unlistedZones = nil }
        #expect(!rig.coordinator.isFetchingFromNothing(scope: .privateDatabase))

        // the engine starts again from nothing after a sign in, so a group missing from it is gone
        rig.syncer.handle(.account(.signedIn(user: "_me")))
        #expect(rig.coordinator.isFetchingFromNothing(scope: .privateDatabase))
        #expect(rig.device.adapter.metadata.unlistedZones?[.privateDatabase]?.contains(rig.populated.zone) == true)
    }

    @Test func aFetchedBatchThatCouldNotBeAppliedIsFetchedAgainNextLaunch() throws {
        let rig = try Rig()
        rig.device.store.saveEngineState(Data([1]), scope: .privateDatabase)
        rig.syncer.applyFault = { input in
            if case .fetchedRecords = input { throw CKError(.internalError) }
        }
        rig.syncer.handle(.fetchedRecords(modifications: [], deletions: []))
        rig.syncer.applyFault = nil
        rig.syncer.handle(.stateUpdate(Data([2])))
        #expect(rig.device.store.loadEngineState(.privateDatabase) == nil)
    }
}
