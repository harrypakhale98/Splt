import CloudKit
import Foundation
import SpltCore
import Synchronization
import Testing
@testable import Splt

/// Records what a coordinator asked an engine to queue.
@MainActor
final class FakeQueue: EngineQueue {
    private(set) var plans: [OutgoingPlan] = []
    private(set) var savedAgain: [CKRecord.ID] = []
    private(set) var zonesRequested: [CKRecordZone.ID] = []

    func queue(_ plan: OutgoingPlan) { plans.append(plan) }
    func queue(saves: [CKRecord.ID]) { savedAgain += saves }
    func queue(zonesToSave: [CKRecordZone.ID]) { zonesRequested += zonesToSave }
    private(set) var fetchCount = 0
    var onFetch: (() throws -> Void)?
    func fetchChanges() async throws {
        fetchCount += 1
        try onFetch?()
    }
}

/// A thread safe list that closures can append to.
final class Recorder<Element: Sendable>: Sendable {
    private let box = Mutex<[Element]>([])

    func append(_ element: Element) {
        box.withLock { $0.append(element) }
    }

    var values: [Element] { box.withLock { $0 } }
    var count: Int { values.count }
}

@MainActor
@Suite("Sync coordinator")
struct SyncCoordinatorTests {
    @MainActor
    private struct Rig {
        let populated: PopulatedDevice
        let coordinator: SyncCoordinator
        let privateQueue = FakeQueue()
        let sharedQueue = FakeQueue()
        let delays = Recorder<TimeInterval>()
        let retryRuns = Recorder<Int>()

        var device: SyncDevice { populated.device }

        init(populated: PopulatedDevice) {
            self.populated = populated
            let delays = self.delays
            let runs = self.retryRuns
            let coordinator = SyncCoordinator(services: populated.device.services, adapter: populated.device.adapter)
            coordinator.setRetry(RetryScheduler(
                sleep: { seconds in delays.append(seconds) },
                action: { runs.append(1) }
            ))
            coordinator.attach(privateQueue, for: .privateDatabase)
            coordinator.attach(sharedQueue, for: .sharedDatabase)
            self.coordinator = coordinator
        }
    }

    private func rig(expenses: Bool = true) throws -> Rig {
        let populated = try PopulatedDevice()
        if expenses { try populated.addExpense() }
        return Rig(populated: populated)
    }

    @Test func nothingIsQueuedBeforeTheFirstFetch() throws {
        let rig = try rig()
        try rig.coordinator.reconcile()
        #expect(rig.privateQueue.plans.isEmpty)
        rig.coordinator.markReady()
        try rig.coordinator.reconcile()
        #expect(rig.privateQueue.plans.count == 1)
        #expect(rig.sharedQueue.plans.isEmpty)
    }

    @Test func plansAreSplitByDatabase() throws {
        let rig = try rig()
        let shared = CKRecordZone.ID(zoneName: rig.populated.zone, ownerName: "_owner")
        rig.device.adapter.registerZone(shared)
        rig.coordinator.markReady()
        try rig.coordinator.reconcile()
        #expect(rig.privateQueue.plans.isEmpty)
        #expect(rig.sharedQueue.plans.count == 1)
        #expect(rig.sharedQueue.plans[0].saves.allSatisfy { $0.zoneID == shared })
    }

    @Test func startingAdoptsTheIdentityOfTheICloudUser() throws {
        let rig = try rig(expenses: false)
        try rig.coordinator.begin(user: "_alice")
        let expected = CloudIdentity.personID(forUserRecordName: "_alice")
        #expect(try rig.device.services.people.me()?.id == expected)
        #expect(rig.device.adapter.metadata.userRecordName == "_alice")
        #expect(try rig.device.services.groups.group(id: rig.populated.group.id)?.memberIDs.contains(expected) == true)
    }

    @Test func aDifferentICloudUserStartsWithCleanSyncState() throws {
        let rig = try rig()
        try rig.coordinator.begin(user: "_alice")
        rig.coordinator.markReady()
        try rig.coordinator.reconcile()
        try rig.coordinator.begin(user: "_bob")
        #expect(rig.device.adapter.metadata.userRecordName == "_bob")
        #expect(try rig.device.tracker.pendingChanges().isEmpty)
    }

    @Test func aConflictWonLocallyIsQueuedAgainOnTheRightDatabase() throws {
        let rig = try rig()
        let expense = try #require(try rig.device.services.expenses.expenses(in: rig.populated.group.id).first)
        let cloud = FakeCloud()
        try cloud.upload(from: rig.device)
        var edited = expense
        edited.title = "Newer local title"
        try rig.device.services.expenses.update(edited)
        let sent = try #require(try rig.device.outgoing().records.first { $0.recordType == "Expense" })
        var older = try RecordMapper.payload(from: sent)
        older.modifiedAt = older.modifiedAt.addingTimeInterval(-1_000)
        let server = RecordMapper.record(for: older, in: sent.recordID.zoneID, systemFields: older.systemFields)
        let error = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server])
        try rig.coordinator.sentRecords(
            saved: [], failedSaves: [(sent, error)], deleted: [], failedDeletes: [:], scope: .privateDatabase
        )
        #expect(rig.privateQueue.savedAgain == [sent.recordID])
        #expect(rig.sharedQueue.savedAgain.isEmpty)
        #expect(rig.coordinator.status == .idle)
    }

    /// A server copy this device does not believe. Anyone in a shared group can save one.
    enum RefusedCopy: CaseIterable {
        case noModifiedDate, dateFarAhead, amountAboveTheLimit

        func spoil(_ record: CKRecord) {
            switch self {
            case .noModifiedDate: record[RecordSchema.modifiedAtKey] = nil
            case .dateFarAhead: record[RecordSchema.modifiedAtKey] = Date(timeIntervalSinceReferenceDate: 1e14) as NSDate
            case .amountAboveTheLimit: record["totalMinorUnits"] = NSNumber(value: Int64.max)
            }
        }
    }

    /// An edited expense as it was just sent, and the copy the server answers the conflict with.
    private func conflict(_ rig: Rig, serverType: String = "Expense") throws -> (sent: CKRecord, server: CKRecord, marker: CKRecord.ID) {
        rig.coordinator.markReady()
        let expense = try #require(try rig.device.services.expenses.expenses(in: rig.populated.group.id).first)
        try FakeCloud().upload(from: rig.device)
        var edited = expense
        edited.title = "Newer local title"
        try rig.device.services.expenses.update(edited)
        let sent = try #require(try rig.device.outgoing().records.first { $0.recordType == "Expense" })
        let server = CKRecord(recordType: serverType, recordID: sent.recordID)
        for key in sent.allKeys() { server[key] = sent[key] }
        server["title"] = "Forged" as NSString
        // the parent is a system field, so it shows which copy the next upload is built on
        let marker = CKRecord.ID(recordName: "marker", zoneID: sent.recordID.zoneID)
        server.parent = CKRecord.Reference(recordID: marker, action: .none)
        return (sent, server, marker)
    }

    @Test(arguments: RefusedCopy.allCases)
    func aConflictWithACopyThatIsRefusedEndsAfterOneMoreSend(refused: RefusedCopy) throws {
        let rig = try rig()
        let (sent, server, marker) = try conflict(rig)
        refused.spoil(server)
        let error = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server])
        try rig.coordinator.sentRecords(
            saved: [], failedSaves: [(sent, error)], deleted: [], failedDeletes: [:], scope: .privateDatabase
        )
        #expect(rig.privateQueue.savedAgain == [sent.recordID])

        let next = try #require(try rig.device.adapter.outgoingRecord(for: sent.recordID))
        #expect(next.parent?.recordID == marker)
        #expect(next["title"] as? String == "Newer local title")
        try rig.coordinator.sentRecords(saved: [next], failedSaves: [], deleted: [], failedDeletes: [:], scope: .privateDatabase)
        #expect(try rig.device.tracker.pendingChanges().filter { $0.recordType == .expense }.isEmpty)
        #expect(try rig.device.services.expenses.expense(id: ExpenseID(rawValue: try #require(UUID(uuidString: sent.recordID.recordName))))?.title == "Newer local title")
        #expect(rig.coordinator.status == .idle)
    }

    @Test func aConflictWithARecordOfAnotherTypeIsShownInsteadOfSentAgainAtOnce() throws {
        let rig = try rig()
        let (sent, server, _) = try conflict(rig, serverType: "Payment")
        RefusedCopy.noModifiedDate.spoil(server)
        let error = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server])
        try rig.coordinator.sentRecords(
            saved: [], failedSaves: [(sent, error)], deleted: [], failedDeletes: [:], scope: .privateDatabase
        )
        #expect(rig.privateQueue.savedAgain.isEmpty)
        #expect(rig.privateQueue.plans.isEmpty)
        #expect(rig.coordinator.status == .error(SyncFailure.genericMessage))
        #expect(try rig.device.tracker.pendingChanges().contains { $0.recordType == .expense })
    }

    @Test func fullStorageIsShownAndRetriedLaterWithoutLosingChanges() async throws {
        let rig = try rig()
        let sent = try #require(try rig.device.outgoing().records.first)
        try rig.coordinator.sentRecords(
            saved: [], failedSaves: [(sent, CKError(.quotaExceeded))], deleted: [], failedDeletes: [:], scope: .privateDatabase
        )
        guard case .error(let message) = rig.coordinator.status else {
            Issue.record("expected an error status")
            return
        }
        #expect(message.contains("storage"))
        #expect(try rig.device.tracker.pendingChanges().isEmpty == false)
        #expect(await eventually { rig.retryRuns.count == 1 })
        #expect(rig.delays.values == [600])

        try rig.coordinator.sentRecords(
            saved: [], failedSaves: [], deleted: [], failedDeletes: [:], scope: .privateDatabase
        )
        #expect(rig.coordinator.status == .idle)
    }

    @Test func offlineFailuresReportOfflineAndBackOffGradually() async throws {
        let rig = try rig()
        let sent = try #require(try rig.device.outgoing().records.first)
        for _ in 0..<3 {
            try rig.coordinator.sentRecords(
                saved: [], failedSaves: [(sent, CKError(.networkUnavailable))], deleted: [], failedDeletes: [:],
                scope: .privateDatabase
            )
            let before = rig.retryRuns.count
            #expect(await eventually { rig.retryRuns.count > before })
        }
        #expect(rig.coordinator.status == .offline)
        #expect(rig.delays.values == [15, 30, 60])
    }

    @Test func aMissingZoneIsUploadedAgainWithEveryRecordOfItsGroup() async throws {
        let rig = try rig()
        rig.coordinator.markReady()
        try rig.populated.addEverythingElse()
        let cloud = FakeCloud()
        try cloud.upload(from: rig.device)
        let everything = Set(cloud.records.keys)
        try rig.populated.addExpense("Another")
        let sent = try #require(try rig.device.outgoing().records.first { $0.recordType == "Expense" })
        try rig.coordinator.sentRecords(
            saved: [], failedSaves: [(sent, CKError(.zoneNotFound))], deleted: [], failedDeletes: [:], scope: .privateDatabase
        )
        #expect(await eventually { rig.privateQueue.plans.contains { !$0.zonesToSave.isEmpty } })
        let plan = try #require(rig.privateQueue.plans.last)
        #expect(plan.zonesToSave.map(\.zoneName) == [rig.populated.zone])
        // the group, the people in it and every expense, not only the one whose save failed
        #expect(Set(plan.saves).isSuperset(of: everything.union([sent.recordID])))
        #expect(plan.saves.contains { $0.recordName == rig.populated.zone })
        #expect(plan.saves.contains { $0.recordName == rig.populated.sam.id.description })
        for id in plan.saves {
            #expect(try rig.device.adapter.outgoingRecord(for: id) != nil)
        }
    }

    /// An edit that the server refuses because the zone it belongs to is gone.
    private func failWithMissingZone(_ rig: Rig) throws -> CKRecordZone.ID {
        rig.coordinator.markReady()
        try FakeCloud().upload(from: rig.device)
        try rig.populated.addExpense("Edited offline")
        let sent = try #require(try rig.device.outgoing().records.first { $0.recordType == "Expense" })
        try rig.coordinator.sentRecords(
            saved: [], failedSaves: [(sent, CKError(.zoneNotFound))], deleted: [], failedDeletes: [:], scope: .privateDatabase
        )
        return sent.recordID.zoneID
    }

    @Test func aGroupDeletedOnAnotherDeviceIsNotBroughtBackByAnOfflineEdit() async throws {
        let rig = try rig()
        let zone = CKRecordZone.ID(zoneName: rig.populated.zone, ownerName: CKCurrentUserDefaultName)
        rig.privateQueue.onFetch = { try rig.coordinator.fetchedZones(modified: [], deleted: [(zone, .deleted)]) }
        _ = try failWithMissingZone(rig)
        #expect(await eventually { rig.privateQueue.fetchCount == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.privateQueue.zonesRequested.isEmpty)
        #expect(rig.privateQueue.savedAgain.isEmpty)
        #expect(try rig.device.services.groups.group(id: rig.populated.group.id) == nil)
        #expect(try rig.device.tracker.pendingChanges().allSatisfy { $0.recordType == .person })
    }

    @Test func aMissingZoneWaitsWhenTheFetchFails() async throws {
        let rig = try rig()
        rig.privateQueue.onFetch = { throw CKError(.networkUnavailable) }
        _ = try failWithMissingZone(rig)
        #expect(await eventually { rig.privateQueue.fetchCount == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.privateQueue.zonesRequested.isEmpty)
        #expect(try rig.device.services.groups.group(id: rig.populated.group.id) != nil)
    }

    @Test func aZoneTheServerNeverConfirmedIsRequestedWithoutAFetch() throws {
        let rig = try rig()
        rig.coordinator.markReady()
        let sent = try #require(try rig.device.outgoing().records.first { $0.recordType == "Expense" })
        try rig.coordinator.sentRecords(
            saved: [], failedSaves: [(sent, CKError(.zoneNotFound))], deleted: [], failedDeletes: [:], scope: .privateDatabase
        )
        #expect(rig.privateQueue.zonesRequested.map(\.zoneName) == [rig.populated.zone])
        #expect(rig.privateQueue.savedAgain == [sent.recordID])
        #expect(rig.privateQueue.fetchCount == 0)
    }

    @Test func remoteChangesAreReportedToTheNotifier() throws {
        let rig = try rig()
        let cloud = FakeCloud()
        try cloud.upload(from: rig.device)
        let other = try SyncDevice()
        let coordinator = SyncCoordinator(services: other.services, adapter: other.adapter)
        var reports: [ApplyReport] = []
        coordinator.onRemoteChanges = { reports.append($0) }
        try coordinator.fetchedRecords(modifications: Array(cloud.records.values), deletions: [])
        #expect(reports.count == 1)
        #expect(reports[0].inserted.contains { $0.recordType == .activity })
    }

    @Test func joiningASharedGroupAddsYouAsAMemberAndImportsNobodyElseTwice() throws {
        let owner = try PopulatedDevice()
        try owner.addExpense()
        let cloud = FakeCloud()
        try cloud.upload(from: owner.device)

        let joiner = try SyncDevice()
        let joinerMe = try joiner.services.people.ensureMe(name: "Casey")
        let coordinator = SyncCoordinator(services: joiner.services, adapter: joiner.adapter)
        try coordinator.begin(user: "_casey")
        let sharedZone = CKRecordZone.ID(zoneName: owner.zone, ownerName: "_owner")
        let moved = try cloud.records.values.map { record -> CKRecord in
            var payload = try RecordMapper.payload(from: record)
            payload.systemFields = nil
            return RecordMapper.record(for: payload, in: sharedZone)
        }
        try coordinator.fetchedZones(modified: [sharedZone], deleted: [])
        try coordinator.fetchedRecords(modifications: moved, deletions: [])
        try coordinator.fetchEnded(scope: .sharedDatabase)

        let casey = CloudIdentity.personID(forUserRecordName: "_casey")
        let group = try #require(try joiner.services.groups.group(id: owner.group.id))
        #expect(group.memberIDs.contains(casey))
        #expect(try joiner.services.people.me()?.id == casey)
        #expect(joinerMe.id != casey)
        let dirty = try joiner.tracker.pendingChanges()
        #expect(dirty.contains { $0.recordType == .group })
    }

    @Test func aZoneLostToAnEncryptionResetIsQueuedForUploadAgain() throws {
        let rig = try rig()
        rig.coordinator.markReady()
        let cloud = FakeCloud()
        try cloud.upload(from: rig.device)
        let zone = CKRecordZone.ID(zoneName: rig.populated.zone, ownerName: CKCurrentUserDefaultName)
        try rig.coordinator.fetchedZones(modified: [], deleted: [(zone, .encryptedDataReset)])
        #expect(rig.privateQueue.plans.count == 1)
        #expect(rig.privateQueue.plans[0].zonesToSave == [zone])
    }

    @Test func dataDeletedInTheICloudSettingsIsNotSentBack() throws {
        let rig = try rig()
        rig.coordinator.markReady()
        let cloud = FakeCloud()
        try cloud.upload(from: rig.device)
        let zone = CKRecordZone.ID(zoneName: rig.populated.zone, ownerName: CKCurrentUserDefaultName)
        let before = rig.privateQueue.plans.count
        try rig.coordinator.fetchedZones(modified: [], deleted: [(zone, .purged)])
        #expect(rig.privateQueue.plans.count == before)
        #expect(try rig.device.services.groups.group(id: rig.populated.group.id) != nil)
    }

    // MARK: Waiting to send

    /// Every status the coordinator goes through from here on.
    private func statuses(of rig: Rig) -> Recorder<SyncStatus> {
        let seen = Recorder<SyncStatus>()
        rig.coordinator.onStatusChange = { seen.append($0) }
        return seen
    }

    /// One send that went through, with everything that was waiting.
    private func sendEverything(_ rig: Rig) throws {
        try FakeCloud().upload(from: rig.device)
        try rig.coordinator.sentRecords(saved: [], failedSaves: [], deleted: [], failedDeletes: [:], scope: .privateDatabase)
    }

    @Test func changesThatHaveNotReachedICloudAreNotUpToDate() throws {
        let rig = try rig()
        rig.coordinator.waitingGrace = .zero
        rig.coordinator.markReady()
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .waitingToSend)
        // inviting and sharing go on while they wait
        #expect(rig.coordinator.status.isConnected)

        try sendEverything(rig)
        #expect(try rig.device.adapter.collectOutgoing().isEmpty)
        #expect(rig.coordinator.status == .idle)
    }

    @Test func aSendTheServerWasTooBusyForLeavesChangesWaiting() throws {
        let rig = try rig()
        rig.coordinator.waitingGrace = .zero
        rig.coordinator.markReady()
        let sent = try #require(try rig.device.outgoing().records.first)
        try rig.coordinator.sentRecords(
            saved: [], failedSaves: [(sent, CKError(.zoneBusy))], deleted: [], failedDeletes: [:], scope: .privateDatabase
        )
        // a busy server is still not shown as a problem, and it is not "Up to Date" either
        #expect(rig.coordinator.status == .waitingToSend)
    }

    @Test func aSendOfASecondOrTwoIsNeverCalledWaiting() throws {
        let rig = try rig()
        let seen = statuses(of: rig)
        rig.coordinator.markReady()
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .idle)
        try sendEverything(rig)
        #expect(rig.coordinator.status == .idle)
        #expect(!seen.values.contains(.waitingToSend))
    }

    @Test func changesThatKeepWaitingAreSaidAfterAMoment() async throws {
        let rig = try rig()
        rig.coordinator.waitingGrace = .milliseconds(50)
        rig.coordinator.markReady()
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .idle)
        #expect(await eventually { rig.coordinator.status == .waitingToSend })
    }

    @Test func aWaitThatEndsInTimeIsNeverSaid() async throws {
        let rig = try rig()
        let seen = statuses(of: rig)
        rig.coordinator.waitingGrace = .milliseconds(50)
        rig.coordinator.markReady()
        try rig.coordinator.reconcile()
        try sendEverything(rig)
        try await Task.sleep(for: .milliseconds(250))
        #expect(rig.coordinator.status == .idle)
        #expect(!seen.values.contains(.waitingToSend))
    }

    @Test func aSendThatWentThroughDoesNotHideWhatStillWaits() throws {
        let rig = try rig()
        rig.coordinator.waitingGrace = .zero
        rig.coordinator.markReady()
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .waitingToSend)
        let seen = statuses(of: rig)

        // one record of several goes through
        let (plan, records) = try rig.device.outgoing()
        #expect(records.count > 1)
        rig.device.adapter.zonesSaved(plan.zonesToSave.map { CKRecordZone(zoneID: $0) })
        try rig.coordinator.sentRecords(
            saved: [records[0]], failedSaves: [], deleted: [], failedDeletes: [:], scope: .privateDatabase
        )
        #expect(try !rig.device.adapter.collectOutgoing().isEmpty)
        #expect(rig.coordinator.status == .waitingToSend)
        #expect(!seen.values.contains(.idle))
    }

    @Test func aGroupThatIsGoneIsNoLongerWaiting() throws {
        let rig = try rig()
        let shared = CKRecordZone.ID(zoneName: rig.populated.zone, ownerName: "_owner")
        rig.device.adapter.registerZone(shared)
        rig.coordinator.waitingGrace = .zero
        rig.coordinator.markReady()
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .waitingToSend)
        // the owner deleted the group, and what was waiting in it went with it
        try rig.coordinator.fetchedZones(modified: [], deleted: [(shared, .deleted)])
        #expect(rig.coordinator.status == .idle)
    }

    @Test func signedOutSaysNoAccountAndNothingAboutWaiting() async throws {
        let rig = try rig()
        let seen = statuses(of: rig)
        rig.coordinator.waitingGrace = .milliseconds(50)
        rig.coordinator.markReady()
        try rig.coordinator.reconcile()
        try rig.coordinator.accountChanged(.signedOut)
        try await Task.sleep(for: .milliseconds(250))
        #expect(rig.coordinator.status == .noAccount)
        #expect(!seen.values.contains(.waitingToSend))
    }

    // MARK: Groups only on this phone

    @Test func groupsAnotherAccountLeftHereAreSaidUnderUpToDate() throws {
        let rig = try rig(expenses: false)
        let services = rig.device.services
        try rig.coordinator.begin(user: "_alice")
        rig.coordinator.markReady()
        let me = try #require(try services.people.me()).id
        // not counted: the hidden group behind a friend with nothing in it, and a group deleted before the switch
        try services.groups.create(SplitGroup(
            name: "Sam", symbol: "person.fill", currencyCode: "USD", kind: .friend, memberIDs: [me, rig.populated.sam.id]
        ))
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [me])
        try services.groups.create(trip)
        try services.groups.delete(id: trip.id)
        #expect(rig.coordinator.status == .idle)

        try rig.coordinator.accountChanged(.switched(to: "_bob"))
        #expect(rig.device.adapter.metadata.isDetached(zoneName: rig.populated.zone))
        #expect(rig.coordinator.status == .idleWithLocalGroups)

        // deleted here, it is no longer a group on this phone, and the friend's empty one is still nothing to say
        try services.groups.delete(id: rig.populated.group.id)
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .idle)
    }

    @Test func aGroupWhoseICloudDataWasDeletedIsSaidAndItsEditsAreNotWaiting() throws {
        let rig = try rig()
        rig.coordinator.waitingGrace = .zero
        rig.coordinator.markReady()
        try sendEverything(rig)
        #expect(rig.coordinator.status == .idle)

        let zone = CKRecordZone.ID(zoneName: rig.populated.zone, ownerName: CKCurrentUserDefaultName)
        try rig.coordinator.fetchedZones(modified: [], deleted: [(zone, .purged)])
        #expect(rig.coordinator.status == .idleWithLocalGroups)

        // a later edit stays on this phone, so it waits for nothing
        try rig.populated.addExpense("Lunch", cents: 800)
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .idleWithLocalGroups)
    }

    @Test func aLocalCopyThatICloudReportsDeletedIsNoLongerSaid() throws {
        let rig = try rig()
        rig.coordinator.waitingGrace = .zero
        rig.coordinator.markReady()
        try sendEverything(rig)
        let zone = CKRecordZone.ID(zoneName: rig.populated.zone, ownerName: CKCurrentUserDefaultName)
        try rig.coordinator.fetchedZones(modified: [], deleted: [(zone, .purged)])
        #expect(rig.coordinator.status == .idleWithLocalGroups)

        // as after a phone still on 1.0.0 sent the group back and it was deleted there: its records are
        // retired here without an edit, and the reconcile that follows the save sees that they are
        try rig.coordinator.fetchedZones(modified: [], deleted: [(zone, .deleted)])
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .idle)
    }

    /// The hidden group behind Sam, kept on this phone only since its iCloud data was deleted. The
    /// group everyone sees is still in iCloud, and nothing waits to be sent.
    private func friendGroupOnlyOnThisPhone(_ rig: Rig) throws -> (group: SplitGroup, me: PersonID) {
        let services = rig.device.services
        try rig.coordinator.begin(user: "_alice")
        rig.coordinator.waitingGrace = .zero
        rig.coordinator.markReady()
        let me = try #require(try services.people.me()).id
        let friend = SplitGroup(
            name: "Sam", symbol: "person.fill", currencyCode: "USD", kind: .friend, memberIDs: [me, rig.populated.sam.id]
        )
        try services.groups.create(friend)
        try sendEverything(rig)
        let zone = CKRecordZone.ID(zoneName: friend.id.description, ownerName: CKCurrentUserDefaultName)
        try rig.coordinator.fetchedZones(modified: [], deleted: [(zone, .purged)])
        #expect(rig.device.adapter.metadata.isDetached(zoneName: friend.id.description))
        #expect(!rig.device.adapter.metadata.isDetached(zoneName: rig.populated.zone))
        return (friend, me)
    }

    @Test func aFriendsHiddenGroupIsSaidOnlyWhileItHoldsALiveExpense() throws {
        let rig = try rig()
        let services = rig.device.services
        let (friend, me) = try friendGroupOnlyOnThisPhone(rig)
        // empty, it is on no list and holds nothing the person could miss
        #expect(rig.coordinator.status == .idle)

        // the first expense with that friend never reaches iCloud
        let coffee = Expense(
            groupID: friend.id, title: "Coffee", total: usdAmount(900), date: rig.device.clock.start,
            paidBy: me, split: .equal(participants: [me, rig.populated.sam.id])
        )
        try services.expenses.add(coffee)
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .idleWithLocalGroups)
        #expect(SyncStatus.idleWithLocalGroups.detail == "Some groups or expenses are only on this iPhone.")

        // a second one changes nothing, and neither does deleting one of the two
        let tea = Expense(
            groupID: friend.id, title: "Tea", total: usdAmount(400), date: rig.device.clock.start,
            paidBy: me, split: .equal(participants: [me, rig.populated.sam.id])
        )
        try services.expenses.add(tea)
        try services.expenses.delete(id: coffee.id)
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .idleWithLocalGroups)

        // the last one goes: a deleted expense is history, not something still to sync
        try services.expenses.delete(id: tea.id)
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .idle)

        // and comes back with Restore
        try services.expenses.restore(id: tea.id)
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .idleWithLocalGroups)
    }

    @Test func aFriendsHiddenGroupIsSaidWhileItHoldsALivePayment() throws {
        let rig = try rig()
        let services = rig.device.services
        let (friend, me) = try friendGroupOnlyOnThisPhone(rig)
        #expect(rig.coordinator.status == .idle)

        let payment = Payment(
            groupID: friend.id, payer: rig.populated.sam.id, receiver: me, amount: usdAmount(500), date: rig.device.clock.start
        )
        try services.payments.record(payment)
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .idleWithLocalGroups)

        try services.payments.undo(id: payment.id)
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .idle)

        try services.payments.restore(id: payment.id)
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .idleWithLocalGroups)
    }

    @Test func whatIsOnlyOnThisPhoneIsSaidAgainAtTheNextLaunch() throws {
        let rig = try rig()
        let (friend, me) = try friendGroupOnlyOnThisPhone(rig)
        try rig.device.services.payments.record(Payment(
            groupID: friend.id, payer: me, receiver: rig.populated.sam.id, amount: usdAmount(250), date: rig.device.clock.start
        ))

        let relaunched = SyncCoordinator(services: rig.device.services, adapter: rig.device.adapter)
        #expect(relaunched.status == .idle)
        try relaunched.begin(user: "_alice")
        #expect(relaunched.status == .idleWithLocalGroups)
    }

    @Test func aBatchForAGroupInICloudDoesNotReadTheLocalCopiesAgain() throws {
        let rig = try rig()
        let services = rig.device.services
        let (friend, me) = try friendGroupOnlyOnThisPhone(rig)
        let coffee = Expense(
            groupID: friend.id, title: "Coffee", total: usdAmount(900), date: rig.device.clock.start,
            paidBy: me, split: .equal(participants: [me, rig.populated.sam.id])
        )
        try services.expenses.add(coffee)
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.status == .idleWithLocalGroups)
        let looks = rig.coordinator.localCopyLooks

        // another phone renames the dinner in the group that is in iCloud: the batch is applied and reconciled
        let dinner = try #require(try services.expenses.expenses(in: rig.populated.group.id).first)
        var newer = try #require(try rig.device.tracker.payload(recordType: .expense, recordName: dinner.id.description))
        newer.modifiedAt = newer.modifiedAt.addingTimeInterval(3_600)
        newer.fields.set("title", "Brunch")
        let zone = rig.device.adapter.metadata.zoneID(forZoneName: rig.populated.zone)
        let record = RecordMapper.record(for: newer, in: zone, systemFields: newer.systemFields)
        let plans = rig.privateQueue.plans.count
        try rig.coordinator.fetchedRecords(modifications: [record], deletions: [])
        try rig.coordinator.reconcile()
        #expect(try services.expenses.expenses(in: rig.populated.group.id).map(\.title) == ["Brunch"])
        #expect(rig.privateQueue.plans.count == plans)
        #expect(rig.coordinator.localCopyLooks == looks)
        #expect(rig.coordinator.status == .idleWithLocalGroups)

        // a change in the local copy itself is looked at, once
        try services.expenses.delete(id: coffee.id)
        try rig.coordinator.reconcile()
        try rig.coordinator.reconcile()
        #expect(rig.coordinator.localCopyLooks == looks + 1)
        #expect(rig.coordinator.status == .idle)
    }

    @Test func signingOutShowsNoAccountAndSigningBackInClearsIt() throws {
        let rig = try rig(expenses: false)
        try rig.coordinator.accountChanged(.signedOut)
        #expect(rig.coordinator.status == .noAccount)
        try rig.coordinator.accountChanged(.signedIn(user: "_alice"))
        #expect(rig.coordinator.status == .idle)
    }

    @Test func switchingAccountsAdoptsTheNewIdentity() throws {
        let rig = try rig(expenses: false)
        try rig.coordinator.begin(user: "_alice")
        try rig.coordinator.accountChanged(.switched(to: "_bob"))
        #expect(try rig.device.services.people.me()?.id == CloudIdentity.personID(forUserRecordName: "_bob"))
        #expect(rig.device.adapter.metadata.userRecordName == "_bob")
    }

    @Test func aRecordDeletedDuringItsFirstUploadIsDeletedOnTheServer() throws {
        let rig = try rig()
        let device = rig.device
        let cloud = FakeCloud()
        try cloud.upload(from: device)
        let expense = try #require(try device.services.expenses.expenses(in: rig.populated.group.id).first)
        let comment = ExpenseComment(
            groupID: rig.populated.group.id, expenseID: expense.id, authorID: rig.populated.me.id, text: "Soon gone",
            createdAt: device.clock.start
        )
        try device.services.comments.add(comment)
        let (_, sending) = try device.outgoing()
        let inFlight = try #require(sending.first { $0.recordID.recordName == comment.id.uuidString })

        try device.services.comments.delete(id: comment.id)
        try rig.coordinator.sentRecords(saved: sending, failedSaves: [], deleted: [], failedDeletes: [:], scope: .privateDatabase)
        #expect(rig.privateQueue.plans.flatMap(\.deletes) == [inFlight.recordID])
    }

    @Test func aDeleteInAZoneThatIsGoneIsDone() throws {
        let rig = try rig()
        let device = rig.device
        let expense = try #require(try device.services.expenses.expenses(in: rig.populated.group.id).first)
        let comment = ExpenseComment(
            groupID: rig.populated.group.id, expenseID: expense.id, authorID: rig.populated.me.id, text: "Soon gone",
            createdAt: device.clock.start
        )
        try device.services.comments.add(comment)
        try FakeCloud().upload(from: device)
        try device.services.comments.delete(id: comment.id)
        let id = try #require(try device.adapter.collectOutgoing().deletes.first)
        try rig.coordinator.sentRecords(
            saved: [], failedSaves: [], deleted: [], failedDeletes: [id: CKError(.zoneNotFound)], scope: .privateDatabase
        )
        #expect(try device.tracker.pendingChanges().isEmpty)
    }

    /// A device that has joined the owner's group through a share, and the records as its zone holds them.
    @MainActor
    private struct Joiner {
        let owner: PopulatedDevice
        let cloud = FakeCloud()
        let device: SyncDevice
        let coordinator: SyncCoordinator
        let me = CloudIdentity.personID(forUserRecordName: "_casey")

        init(fetching: Bool = true) throws {
            owner = try PopulatedDevice()
            try cloud.upload(from: owner.device)
            device = try SyncDevice()
            try device.services.people.ensureMe(name: "Casey")
            coordinator = SyncCoordinator(services: device.services, adapter: device.adapter)
            try coordinator.begin(user: "_casey")
            guard fetching else { return }
            try coordinator.fetchedZones(modified: [sharedZone], deleted: [])
            try fetch()
        }

        var sharedZone: CKRecordZone.ID { CKRecordZone.ID(zoneName: owner.zone, ownerName: "_owner") }

        /// Fetches every record, in one page or one page per kind of record, and ends the fetch.
        func fetch(pagedByType: Bool = false) throws {
            let records = try cloud.records.values.map { record -> CKRecord in
                var payload = try RecordMapper.payload(from: record)
                payload.systemFields = nil
                return RecordMapper.record(for: payload, in: sharedZone)
            }
            if pagedByType {
                // the group first, as a page break can put it before the note that says why it changed
                let pages = Dictionary(grouping: records, by: \.recordType)
                    .sorted { ($0.key == "Group" ? 0 : 1, $0.key) < ($1.key == "Group" ? 0 : 1, $1.key) }
                for (_, page) in pages {
                    try coordinator.fetchedRecords(modifications: page, deletions: [])
                }
            } else {
                try coordinator.fetchedRecords(modifications: records, deletions: [])
            }
            try coordinator.fetchEnded(scope: .sharedDatabase)
        }

        var isMember: Bool {
            get throws { try device.services.groups.group(id: owner.group.id)?.memberIDs.contains(me) == true }
        }

        func ownerRemovesMe() throws {
            let services = owner.device.services
            try services.people.add(Person(id: me, name: "Casey", kind: .friend))
            try services.groups.addMember(me, to: owner.group.id)
            owner.device.clock.advance(by: 1_000)
            try services.groups.removeMember(me, from: owner.group.id)
            try cloud.upload(from: owner.device)
        }
    }

    @Test func someoneTheOwnerRemovedDoesNotAddThemselvesBack() throws {
        let joiner = try Joiner()
        #expect(try joiner.isMember)
        try joiner.ownerRemovesMe()
        try joiner.fetch()
        #expect(try !joiner.isMember)
    }

    @Test func aRemovalSplitAcrossPagesStillKeepsThemOut() throws {
        let joiner = try Joiner()
        #expect(try joiner.isMember)
        try joiner.ownerRemovesMe()
        try joiner.fetch(pagedByType: true)
        #expect(try !joiner.isMember)
        #expect(joiner.device.adapter.metadata.membershipAfterFetch == nil)
    }

    @Test func onlyTheSharedFetchEndingSettlesAJoin() throws {
        let joiner = try Joiner()
        // another member's older copy of the group replaced this device's join
        try joiner.device.tracker.markSynced(
            recordType: .group, recordName: joiner.owner.zone, sentModifiedAt: .distantFuture, systemFields: nil
        )
        let records = try joiner.cloud.records.values.map { record -> CKRecord in
            var payload = try RecordMapper.payload(from: record)
            payload.systemFields = nil
            return RecordMapper.record(for: payload, in: joiner.sharedZone)
        }
        try joiner.coordinator.fetchedRecords(modifications: records, deletions: [])
        // your own database finishing says nothing about the shared one, whose pages may still be coming
        try joiner.coordinator.fetchEnded(scope: .privateDatabase)
        #expect(joiner.device.adapter.metadata.membershipAfterFetch == [joiner.owner.zone])
        try joiner.coordinator.fetchEnded(scope: .sharedDatabase)
        #expect(try joiner.isMember)
        #expect(joiner.device.adapter.metadata.membershipAfterFetch == nil)
    }

    @Test func aFetchThatFellShortLeavesAJoinForTheNextWholeOne() throws {
        let joiner = try Joiner()
        let syncer = DatabaseSyncer(scope: .sharedDatabase, coordinator: joiner.coordinator, store: joiner.device.store)
        let handle = FakeEngineHandle()
        syncer.start { _, _ in handle }
        joiner.coordinator.attach(syncer, for: .sharedDatabase)
        try joiner.device.tracker.markSynced(
            recordType: .group, recordName: joiner.owner.zone, sentModifiedAt: .distantFuture, systemFields: nil
        )
        let records = try joiner.cloud.records.values.map { record -> CKRecord in
            var payload = try RecordMapper.payload(from: record)
            payload.systemFields = nil
            return RecordMapper.record(for: payload, in: joiner.sharedZone)
        }
        // the group arrives, then another zone fails: a removal may be in what did not come
        syncer.handle(.fetchStarted)
        syncer.handle(.fetchedRecords(modifications: records, deletions: []))
        syncer.handle(.zoneFetchFailed(CKError(.networkFailure)))
        syncer.handle(.fetchEnded)
        #expect(joiner.device.adapter.metadata.membershipAfterFetch == [joiner.owner.zone])
        #expect(try !joiner.isMember)
        syncer.handle(.fetchStarted)
        syncer.handle(.fetchEnded)
        #expect(try joiner.isMember)
        #expect(joiner.device.adapter.metadata.membershipAfterFetch == nil)
    }

    @Test func noFetchIsWholeOnceABatchWasLostForTheRun() async throws {
        let joiner = try Joiner()
        let syncer = DatabaseSyncer(scope: .sharedDatabase, coordinator: joiner.coordinator, store: joiner.device.store)
        let first = FakeEngineHandle(), second = FakeEngineHandle()
        var made = 0
        syncer.start { _, _ in
            made += 1
            return made == 1 ? first : second
        }
        joiner.coordinator.attach(syncer, for: .sharedDatabase)
        let failing: (SyncEngineInput) throws -> Void = { input in
            if case .fetchedRecords = input { throw CKError(.internalError) }
        }
        // the first lost batch brings a new engine; the second is lost until the next launch
        syncer.applyFault = failing
        syncer.handle(.fetchedRecords(modifications: [], deletions: []))
        syncer.applyFault = nil
        #expect(await eventually { second.fetchCount == 1 })
        syncer.applyFault = failing
        syncer.handle(.fetchedRecords(modifications: [], deletions: []))
        syncer.applyFault = nil

        try joiner.device.tracker.markSynced(
            recordType: .group, recordName: joiner.owner.zone, sentModifiedAt: .distantFuture, systemFields: nil
        )
        let records = try joiner.cloud.records.values.map { record -> CKRecord in
            var payload = try RecordMapper.payload(from: record)
            payload.systemFields = nil
            return RecordMapper.record(for: payload, in: joiner.sharedZone)
        }
        // a later fetch goes through, but the lost batch may have held the removal: the join keeps waiting
        syncer.handle(.fetchStarted)
        syncer.handle(.fetchedRecords(modifications: records, deletions: []))
        syncer.handle(.fetchEnded)
        #expect(joiner.device.adapter.metadata.membershipAfterFetch == [joiner.owner.zone])
        #expect(try !joiner.isMember)
    }

    @Test func aJoinLostToAConflictIsRepaired() throws {
        let joiner = try Joiner()
        // another member's older copy of the group replaced this device's join, with no removal anywhere
        try joiner.device.tracker.markSynced(
            recordType: .group, recordName: joiner.owner.zone, sentModifiedAt: .distantFuture, systemFields: nil
        )
        try joiner.fetch()
        #expect(try joiner.isMember)
    }

    @Test func aNewInvitationBringsBackSomeoneWhoWasRemoved() throws {
        let joiner = try Joiner()
        try joiner.ownerRemovesMe()
        try joiner.fetch()
        try joiner.coordinator.joined(zoneName: joiner.owner.zone)
        #expect(try joiner.isMember)
    }

    @Test func anInvitationAcceptedBeforeTheGroupArrivesStillBringsBackSomeoneWhoWasRemoved() throws {
        let joiner = try Joiner(fetching: false)
        try joiner.ownerRemovesMe()
        try joiner.coordinator.joined(zoneName: joiner.owner.zone)
        #expect(try !joiner.isMember)
        #expect(joiner.device.adapter.metadata.pendingJoins == [joiner.owner.zone])

        try joiner.coordinator.fetchedZones(modified: [joiner.sharedZone], deleted: [])
        try joiner.fetch()
        #expect(try joiner.isMember)
        #expect(joiner.device.adapter.metadata.pendingJoins?.isEmpty == true)
    }

    @Test func changesInASharedGroupYouAreInSayThatYouAreAMember() throws {
        let joiner = try Joiner()
        var groups: [GroupID] = []
        joiner.coordinator.onMembership = { groups.append($0) }
        try joiner.fetch()
        #expect(groups == [joiner.owner.group.id])

        // while leaving, the group stays hidden
        groups = []
        joiner.coordinator.requestLeave(zoneName: joiner.owner.zone)
        try joiner.fetch()
        #expect(groups.isEmpty)
    }

    @Test func aShareRecordThisDeviceDeletedMeansTheGroupHasBeenLeft() throws {
        let joiner = try Joiner()
        try joiner.fetch()
        let share = joiner.sharedZone.zoneWideShareID
        #expect(joiner.device.adapter.metadata.isKnown(zoneName: joiner.owner.zone))
        try joiner.coordinator.sentRecords(saved: [], failedSaves: [], deleted: [share], failedDeletes: [:], scope: .sharedDatabase)
        #expect(!joiner.device.adapter.metadata.isKnown(zoneName: joiner.owner.zone))
    }

    @Test func aRefusedShareDeleteFallsBackToGivingUpTheZone() throws {
        let joiner = try Joiner()
        try joiner.fetch()
        let queue = FakeQueue()
        joiner.coordinator.attach(queue, for: .sharedDatabase)
        let share = joiner.sharedZone.zoneWideShareID
        // being offline is not a refusal: the leave is simply tried again later
        try joiner.coordinator.sentRecords(
            saved: [], failedSaves: [], deleted: [], failedDeletes: [share: CKError(.networkUnavailable)], scope: .sharedDatabase
        )
        #expect(queue.plans.allSatisfy { $0.zonesToDelete.isEmpty })
        try joiner.coordinator.sentRecords(
            saved: [], failedSaves: [], deleted: [], failedDeletes: [share: CKError(.permissionFailure)], scope: .sharedDatabase
        )
        #expect(queue.plans.last?.zonesToDelete == [joiner.sharedZone])
        #expect(joiner.device.adapter.metadata.isKnown(zoneName: joiner.owner.zone))

        // a second refusal is a failure to show and wait on, not another round of the same two tries
        let before = queue.plans.count
        try joiner.coordinator.sentRecords(
            saved: [], failedSaves: [], deleted: [], failedDeletes: [share: CKError(.permissionFailure)], scope: .sharedDatabase
        )
        #expect(queue.plans.count == before)
        guard case .error = joiner.coordinator.status else {
            Issue.record("expected a failure to show, got \(joiner.coordinator.status)")
            return
        }
    }

    @Test func aShareThatIsAlreadyGoneHasBeenLeftToo() throws {
        let joiner = try Joiner()
        try joiner.fetch()
        let share = joiner.sharedZone.zoneWideShareID
        try joiner.coordinator.sentRecords(
            saved: [], failedSaves: [], deleted: [], failedDeletes: [share: CKError(.unknownItem)], scope: .sharedDatabase
        )
        #expect(!joiner.device.adapter.metadata.isKnown(zoneName: joiner.owner.zone))
    }

    @Test func changesInAGroupYouWereRemovedFromDoNotSayThatYouAreAMember() throws {
        let joiner = try Joiner()
        var groups: [GroupID] = []
        joiner.coordinator.onMembership = { groups.append($0) }
        try joiner.ownerRemovesMe()
        try joiner.fetch()
        #expect(groups.isEmpty)
    }

    @Test func someoneWithNoProfileYetStillBecomesAMemberWhenTheyJoin() throws {
        let owner = try PopulatedDevice()
        let cloud = FakeCloud()
        try cloud.upload(from: owner.device)
        let device = try SyncDevice()
        let coordinator = SyncCoordinator(services: device.services, adapter: device.adapter)
        try coordinator.begin(user: "_casey")
        let zone = CKRecordZone.ID(zoneName: owner.zone, ownerName: "_owner")
        try coordinator.fetchedZones(modified: [zone], deleted: [])
        let records = try cloud.records.values.map { record -> CKRecord in
            var payload = try RecordMapper.payload(from: record)
            payload.systemFields = nil
            return RecordMapper.record(for: payload, in: zone)
        }
        try coordinator.fetchedRecords(modifications: records, deletions: [])
        try coordinator.fetchEnded(scope: .sharedDatabase)
        let casey = CloudIdentity.personID(forUserRecordName: "_casey")
        #expect(try device.services.groups.group(id: owner.group.id)?.memberIDs.contains(casey) == true)
        #expect(try device.services.people.me()?.id == casey)
    }
}

@MainActor
@Suite("Retry scheduler")
struct RetrySchedulerTests {
    @Test func unrecoverableFailuresAreNotRetried() {
        let scheduler = RetryScheduler(sleep: { _ in }, action: {})
        scheduler.failed(.conflict)
        scheduler.failed(.restricted)
        #expect(!scheduler.isScheduled)
    }

    @Test func successResetsTheCountAndCancelsTheWait() {
        let scheduler = RetryScheduler(sleep: { _ in try? await Task.sleep(for: .seconds(60)) }, action: {})
        scheduler.failed(.offline)
        #expect(scheduler.isScheduled)
        #expect(scheduler.failureCount == 1)
        scheduler.failed(.offline)
        #expect(scheduler.failureCount == 1)
        scheduler.succeeded()
        #expect(!scheduler.isScheduled)
        #expect(scheduler.failureCount == 0)
    }
}

@Suite("Status machine")
struct SyncStatusMachineTests {
    private let send = SyncStatusMachine.Source(scope: .privateDatabase, isSending: true)
    private let fetch = SyncStatusMachine.Source(scope: .sharedDatabase, isSending: false)

    @Test func idleSyncingAndBack() {
        var machine = SyncStatusMachine()
        #expect(machine.status == .idle)
        machine.began()
        machine.began()
        #expect(machine.status == .syncing)
        machine.ended()
        #expect(machine.status == .syncing)
        machine.ended()
        machine.ended()
        #expect(machine.status == .idle)
    }

    @Test func problemsWinOverSyncingAndClearOnSuccess() {
        var machine = SyncStatusMachine()
        machine.began()
        machine.failed(.offline, source: send)
        #expect(machine.status == .offline)
        machine.succeeded(source: send)
        #expect(machine.status == .syncing)
    }

    @Test func accountProblemsOutrankOtherProblems() {
        var machine = SyncStatusMachine()
        machine.failed(.quotaExceeded, source: send)
        machine.failed(.noAccount, source: fetch)
        #expect(machine.status == .noAccount)
        machine.clearProblems()
        #expect(machine.status == .idle)
    }

    @Test func noNetworkPathMeansOffline() {
        var machine = SyncStatusMachine()
        machine.isOnline = false
        #expect(machine.status == .offline)
        machine.isOnline = true
        #expect(machine.status == .idle)
    }

    @Test func transientFailuresAreNotShown() {
        var machine = SyncStatusMachine()
        machine.failed(.transient(retryAfter: 5), source: send)
        machine.failed(.conflict, source: fetch)
        #expect(machine.status == .idle)
    }

    @Test func aTransientFailureWithChangesWaitingIsNotUpToDate() {
        var machine = SyncStatusMachine()
        machine.failed(.transient(retryAfter: 5), source: send)
        machine.isWaitingToSend = true
        #expect(machine.status == .waitingToSend)
    }

    @Test func waitingToSendIsSaidWhenNothingSaysMore() {
        var machine = SyncStatusMachine()
        machine.isWaitingToSend = true
        #expect(machine.status == .waitingToSend)
        // a send or fetch that is running says more
        machine.began()
        #expect(machine.status == .syncing)
        machine.ended()
        // and so does a problem the person can do something about
        machine.failed(.offline, source: send)
        #expect(machine.status == .offline)
        machine.succeeded(source: send)
        #expect(machine.status == .waitingToSend)
        machine.isWaitingToSend = false
        #expect(machine.status == .idle)
    }

    @Test func groupsOnlyOnThisPhoneAreSaidOnlyWhenUpToDate() {
        var machine = SyncStatusMachine()
        machine.hasLocalOnlyGroups = true
        #expect(machine.status == .idleWithLocalGroups)
        machine.isWaitingToSend = true
        #expect(machine.status == .waitingToSend)
        machine.isWaitingToSend = false
        machine.began()
        #expect(machine.status == .syncing)
        machine.ended()
        machine.isOnline = false
        #expect(machine.status == .offline)
        machine.isOnline = true
        machine.hasLocalOnlyGroups = false
        #expect(machine.status == .idle)
    }
}
