import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Automatic sync engine")
struct AutomaticSyncEngineTests {
    private func make(
        environment: SyncEnvironment, account: AccountAvailability = .available,
        changes: AsyncStream<Void> = AsyncStream { _ in }, recheck: Duration = .seconds(30)
    ) -> (engine: AutomaticSyncEngine, probe: FakeAccountProbe, made: Made) {
        let probe = FakeAccountProbe(account)
        let made = Made()
        let engine = AutomaticSyncEngine(
            environment: { environment }, probe: probe, accountChanges: { changes }, recheckInterval: recheck,
            makeCloudKitEngine: { identifier in
                let fake = FakeSyncEngine(identifier: identifier)
                made.engines.append(fake)
                return fake
            }
        )
        return (engine, probe, made)
    }

    @MainActor
    final class Made {
        var engines: [FakeSyncEngine] = []
    }

    @Test func simulatorStaysOfflineAndNeverAsksCloudKit() async {
        var environment = SyncEnvironment.signedDevice()
        environment.isSimulator = true
        let (engine, probe, made) = make(environment: environment)
        await engine.start()
        #expect(engine.choice == .noOp(.simulator))
        #expect(engine.status == .unavailable(.simulator))
        #expect(probe.requests.isEmpty)
        #expect(made.engines.isEmpty)
        await engine.stop()
    }

    @Test func missingEntitlementNeverAsksCloudKit() async {
        let (engine, probe, made) = make(environment: .signedDevice(entitlements: .none))
        await engine.start()
        #expect(engine.choice == .noOp(.missingEntitlement))
        #expect(probe.requests.isEmpty)
        #expect(made.engines.isEmpty)
        await engine.stop()
    }

    @Test func signedInDeviceStartsTheCloudKitEngine() async {
        let (engine, probe, made) = make(environment: .signedDevice())
        await engine.start()
        #expect(engine.choice == .cloudKit(containerIdentifier: "iCloud.com.example.app"))
        #expect(probe.requests == ["iCloud.com.example.app"])
        #expect(made.engines.count == 1)
        #expect(made.engines[0].startCount == 1)
        made.engines[0].report(.syncing)
        #expect(await eventually { engine.status == .syncing })
        await engine.stop()
        #expect(made.engines[0].stopCount == 1)
    }

    @Test func restrictedAccountReportsRestricted() async {
        let (engine, _, made) = make(environment: .signedDevice(), account: .restricted)
        await engine.start()
        #expect(engine.status == .restricted)
        #expect(made.engines.isEmpty)
        await engine.stop()
    }

    @Test func switchesEnginesWhenTheAccountAppears() async {
        let (engine, probe, made) = make(environment: .signedDevice(), account: .noAccount)
        await engine.start()
        #expect(engine.status == .noAccount)
        probe.set(.available)
        await engine.reevaluate()
        #expect(engine.choice == .cloudKit(containerIdentifier: "iCloud.com.example.app"))
        #expect(made.engines.count == 1)
        probe.set(.noAccount)
        await engine.reevaluate()
        #expect(engine.status == .noAccount)
        #expect(made.engines[0].stopCount == 1)
        await engine.stop()
    }

    @Test func reevaluatingWithTheSameAnswerKeepsTheEngine() async {
        let (engine, _, made) = make(environment: .signedDevice())
        await engine.start()
        await engine.reevaluate()
        #expect(made.engines.count == 1)
        #expect(made.engines[0].startCount == 1)
        await engine.stop()
    }

    @Test func accountChangeNotificationsTriggerAReevaluation() async {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let (engine, probe, made) = make(environment: .signedDevice(), account: .noAccount, changes: stream)
        await engine.start()
        probe.set(.available)
        continuation.yield()
        #expect(await eventually { made.engines.count == 1 })
        continuation.finish()
        await engine.stop()
    }

    @Test func anUnreachableAccountIsCheckedAgainLater() async {
        let (engine, probe, made) = make(environment: .signedDevice(), account: .unknown, recheck: .milliseconds(20))
        await engine.start()
        #expect(engine.status == .offline)
        probe.set(.available)
        #expect(await eventually { made.engines.count == 1 })
        #expect(engine.choice == .cloudKit(containerIdentifier: "iCloud.com.example.app"))
        await engine.stop()
    }

    @Test func requestsAreForwardedToTheCurrentEngine() async throws {
        let (engine, _, made) = make(environment: .signedDevice())
        await engine.start()
        try await engine.sendChanges()
        try await engine.fetchChanges()
        try await engine.accept(ShareInvitation(groupName: "Lisbon"))
        let group = GroupID()
        try await engine.leave(group: group)
        let fake = made.engines[0]
        #expect(fake.sendCount == 1)
        #expect(fake.fetchCount == 1)
        #expect(fake.accepted.count == 1)
        #expect(fake.left == [group])
        await engine.stop()
    }

    /// iCloud did not answer at launch on a new or restored phone. Its groups are still in iCloud, so the
    /// app waits for them instead of showing a list with nothing in it.
    @Test func aPhoneThatNeverFetchedIsStillWaitingWhileTheAccountIsOutOfReach() async {
        let store = InMemorySyncStateStore()
        let probe = FakeAccountProbe(.unknown)
        let made = Made()
        let engine = AutomaticSyncEngine(
            environment: { .signedDevice() }, probe: probe, accountChanges: { AsyncStream { _ in } },
            stateStore: store,
            makeCloudKitEngine: { identifier in
                let fake = FakeSyncEngine(identifier: identifier)
                fake.hasFetchedOnce = false
                made.engines.append(fake)
                return fake
            }
        )
        let runtime = SyncRuntime()
        runtime.use(engine)
        // before the account has been looked at
        #expect(runtime.isFetchingForTheFirstTime)

        await engine.start()
        #expect(engine.choice == .noOp(.accountUnavailable))
        #expect(engine.status == .offline)
        #expect(!engine.hasFetchedOnce)
        #expect(runtime.isFetchingForTheFirstTime)

        // once iCloud answers, the CloudKit engine says for itself
        probe.set(.available)
        await engine.reevaluate()
        #expect(made.engines.count == 1)
        #expect(!engine.hasFetchedOnce)
        made.engines[0].hasFetchedOnce = true
        #expect(engine.hasFetchedOnce)
        #expect(!runtime.isFetchingForTheFirstTime)
        await engine.stop()
    }

    /// A phone that fetched everything on an earlier launch has its groups, so nothing is waited for.
    @Test func aPhoneThatFetchedBeforeIsNotWaitingWhileTheAccountIsOutOfReach() async {
        let store = InMemorySyncStateStore()
        store.saveEngineState(Data([1]), scope: .privateDatabase)
        let engine = AutomaticSyncEngine(
            environment: { .signedDevice() }, probe: FakeAccountProbe(.unknown), accountChanges: { AsyncStream { _ in } },
            stateStore: store, makeCloudKitEngine: { FakeSyncEngine(identifier: $0) }
        )
        let runtime = SyncRuntime()
        runtime.use(engine)
        await engine.start()
        #expect(engine.choice == .noOp(.accountUnavailable))
        #expect(engine.hasFetchedOnce)
        #expect(!runtime.isFetchingForTheFirstTime)
        await engine.stop()
    }

    /// Only an account that may yet answer is waited for. With nobody signed in, or a build that cannot
    /// sync, there is nothing on its way.
    @Test func nothingIsWaitedForWhenSyncCannotStart() async {
        for (account, entitlements) in [(AccountAvailability.noAccount, true), (.restricted, true), (.available, false)] {
            let engine = AutomaticSyncEngine(
                environment: { entitlements ? .signedDevice() : .signedDevice(entitlements: .none) },
                probe: FakeAccountProbe(account), accountChanges: { AsyncStream { _ in } },
                stateStore: InMemorySyncStateStore(), makeCloudKitEngine: { FakeSyncEngine(identifier: $0) }
            )
            let runtime = SyncRuntime()
            runtime.use(engine)
            await engine.start()
            #expect(engine.hasFetchedOnce)
            #expect(!runtime.isFetchingForTheFirstTime)
            await engine.stop()
        }
    }

    @Test func leavingWhileTheAccountIsOutOfReachIsRememberedForTheEngine() async {
        let store = InMemorySyncStateStore()
        let engine = AutomaticSyncEngine(
            environment: { .signedDevice() }, probe: FakeAccountProbe(.unknown), accountChanges: { AsyncStream { _ in } },
            stateStore: store, makeCloudKitEngine: { FakeSyncEngine(identifier: $0) }
        )
        await engine.start()
        #expect(engine.choice == .noOp(.accountUnavailable))
        let group = GroupID()
        try? await engine.leave(group: group)
        #expect(store.loadMetadata().pendingLeaves == [group.description])
        await engine.stop()
    }

    @Test func aBuildThatCannotSyncRemembersNoLeave() async {
        let store = InMemorySyncStateStore()
        let simulator = {
            var environment = SyncEnvironment.signedDevice()
            environment.isSimulator = true
            return environment
        }()
        let engine = AutomaticSyncEngine(
            environment: { simulator }, probe: FakeAccountProbe(.available), accountChanges: { AsyncStream { _ in } },
            stateStore: store, makeCloudKitEngine: { FakeSyncEngine(identifier: $0) }
        )
        await engine.start()
        await #expect(throws: SyncError.unavailable) { try await engine.leave(group: GroupID()) }
        #expect(store.loadMetadata().pendingLeaves == nil)
        await engine.stop()
    }

    @Test func startingAgainAfterStoppingRestartsTheEngine() async {
        let (engine, _, made) = make(environment: .signedDevice())
        await engine.start()
        await engine.stop()
        await engine.start()
        #expect(made.engines.reduce(0) { $0 + $1.startCount } == 2)
        await engine.stop()
    }

    @Test func anAccountChangeDuringASwitchIsNotMissed() async throws {
        let (engine, probe, made) = make(environment: .signedDevice())
        await engine.start()
        let first = try #require(made.engines.first)
        let (gate, open) = AsyncStream<Void>.makeStream()
        first.beforeStop = { for await _ in gate { break } }
        probe.set(.unknown)
        let switching = Task { await engine.reevaluate() }
        #expect(await eventually { first.stopCount == 1 })
        probe.set(.available)
        await engine.reevaluate()
        open.yield()
        await switching.value
        #expect(await eventually { engine.choice == .cloudKit(containerIdentifier: "iCloud.com.example.app") })
        await engine.stop()
    }

    @Test func anOwnerIsRecognizedWhileTheAccountIsOutOfReach() async {
        let store = InMemorySyncStateStore()
        let group = GroupID()
        var metadata = store.loadMetadata()
        metadata.ownedShares = [group.description]
        store.saveMetadata(metadata)
        let engine = AutomaticSyncEngine(
            environment: { .signedDevice() }, probe: FakeAccountProbe(.unknown), accountChanges: { AsyncStream { _ in } },
            stateStore: store, makeCloudKitEngine: { FakeSyncEngine(identifier: $0) }
        )
        await engine.start()
        #expect(await engine.isSharedByMe(group: group))
        #expect(await !engine.isSharedByMe(group: GroupID()))
        await engine.stop()
    }

    @Test func theGroupsYouSharedAreKnownWhileTheAccountIsOutOfReachAndComeFromCloudKitOnceChosen() async {
        let store = InMemorySyncStateStore()
        let owned = GroupID()
        var metadata = store.loadMetadata()
        metadata.ownedShares = [owned.description]
        store.saveMetadata(metadata)
        let probe = FakeAccountProbe(.unknown)
        let made = Made()
        let engine = AutomaticSyncEngine(
            environment: { .signedDevice() }, probe: probe, accountChanges: { AsyncStream { _ in } }, stateStore: store,
            makeCloudKitEngine: { identifier in
                let fake = FakeSyncEngine(identifier: identifier)
                made.engines.append(fake)
                return fake
            }
        )
        await engine.start()
        // no network: what this device last saw, for every group at once
        #expect(engine.groupsSharedByMe == [owned])

        probe.set(.available)
        await engine.reevaluate()
        let cloudKit = made.engines.first
        #expect(cloudKit != nil)
        let another = GroupID()
        cloudKit?.groupsSharedByMe = [another]
        #expect(engine.groupsSharedByMe == [another])
        await engine.stop()
    }

    @Test func anInvitationWaitsUntilTheAccountIsKnown() async throws {
        let (engine, probe, made) = make(environment: .signedDevice(), account: .unknown)
        let invitation = ShareInvitation(groupName: nil)
        await #expect(throws: SyncError.notReady) { try await engine.accept(invitation) }
        await engine.start()
        #expect(engine.choice == .noOp(.accountUnavailable))
        await #expect(throws: SyncError.notReady) { try await engine.accept(invitation) }
        probe.set(.available)
        await engine.reevaluate()
        try await engine.accept(invitation)
        #expect(made.engines.first?.accepted.count == 1)
        await engine.stop()
    }

    @Test func anInvitationIsRefusedForAReasonThatWillNotChange() async throws {
        let invitation = ShareInvitation(groupName: nil)
        let (signedOut, _, _) = make(environment: .signedDevice(), account: .noAccount)
        await signedOut.start()
        await #expect(throws: SyncError.noAccount) { try await signedOut.accept(invitation) }
        await signedOut.stop()
        let (restricted, _, _) = make(environment: .signedDevice(), account: .restricted)
        await restricted.start()
        await #expect(throws: SyncError.restricted) { try await restricted.accept(invitation) }
        await restricted.stop()
        var simulator = SyncEnvironment.signedDevice()
        simulator.isSimulator = true
        let (unavailable, _, _) = make(environment: simulator)
        await unavailable.start()
        await #expect(throws: SyncError.unavailable) { try await unavailable.accept(invitation) }
        await unavailable.stop()
    }

    @Test func aJoinedGroupIsRecognizedWhileTheAccountIsOutOfReach() async {
        let store = InMemorySyncStateStore()
        let group = GroupID()
        var metadata = store.loadMetadata()
        metadata.zones[group.description] = ZoneInfo(ownerName: "_owner", scope: .sharedDatabase)
        store.saveMetadata(metadata)
        let engine = AutomaticSyncEngine(
            environment: { .signedDevice() }, probe: FakeAccountProbe(.unknown), accountChanges: { AsyncStream { _ in } },
            stateStore: store, makeCloudKitEngine: { FakeSyncEngine(identifier: $0) }
        )
        // and already before the account has been looked at, as at a cold launch
        #expect(engine.groupsSharedWithMe == [group])
        await engine.start()
        #expect(engine.groupsSharedWithMe == [group])
        await engine.stop()
    }
}

@MainActor
@Suite("No-op sync engine")
struct NoOpSyncEngineTests {
    @Test func startsQuietlyAndRefusesSharing() async {
        let engine = NoOpSyncEngine(reason: .simulator)
        await engine.start()
        #expect(engine.status == .unavailable(.simulator))
        await #expect(throws: SyncError.unavailable) { try await engine.share(group: GroupID(), anyoneWithLink: false) }
        await #expect(throws: SyncError.unavailable) { try await engine.accept(ShareInvitation(groupName: nil)) }
        await #expect(throws: SyncError.unavailable) { try await engine.leave(group: GroupID()) }
        try? await engine.sendChanges()
        try? await engine.fetchChanges()
        await engine.stop()
    }

    @Test func statusStreamStartsWithTheCurrentStatus() async {
        let engine = NoOpSyncEngine(reason: .noAccount)
        var iterator = engine.statusUpdates.makeAsyncIterator()
        #expect(await iterator.next() == .noAccount)
    }
}

@MainActor
@Suite("Status broadcaster")
struct StatusBroadcasterTests {
    @Test func listenersSeeCurrentThenChanges() async {
        let broadcaster = StatusBroadcaster(initial: .idle)
        var first = broadcaster.updates().makeAsyncIterator()
        var second = broadcaster.updates().makeAsyncIterator()
        #expect(await first.next() == .idle)
        #expect(broadcaster.send(.syncing))
        #expect(await first.next() == .syncing)
        #expect(await second.next() == .syncing)
    }

    @Test func repeatedStatusIsNotSentTwice() {
        let broadcaster = StatusBroadcaster(initial: .idle)
        #expect(!broadcaster.send(.idle))
        #expect(broadcaster.send(.offline))
        #expect(!broadcaster.send(.offline))
    }
}

@Suite("Sync status")
struct SyncStatusTests {
    @Test func everyStatusHasFriendlyText() {
        let all: [SyncStatus] = [
            .idle, .idleWithLocalGroups(2), .syncing, .waitingToSend, .offline, .noAccount, .restricted,
            .error("Storage is full."), .unavailable(.starting), .unavailable(.simulator), .unavailable(.developerBuild), .unavailable(.notSetUp),
        ]
        for status in all {
            #expect(!status.title.isEmpty)
            #expect(!status.detail.isEmpty)
            #expect(!status.symbolName.isEmpty)
        }
        #expect(SyncStatus.error("Storage is full.").detail == "Storage is full.")
    }

    @Test func aStatusThatCanStillReachICloudCountsAsConnected() {
        #expect(SyncStatus.idle.isConnected)
        #expect(SyncStatus.syncing.isConnected)
        // changes that wait, and groups kept on this phone, do not stop an invite from being made
        #expect(SyncStatus.waitingToSend.isConnected)
        #expect(SyncStatus.idleWithLocalGroups(1).isConnected)
        #expect(!SyncStatus.offline.isConnected)
        #expect(!SyncStatus.unavailable(.notSetUp).isConnected)
    }

    @Test func waitingToSendDoesNotSayUpToDate() {
        let status = SyncStatus.waitingToSend
        #expect(status.title == "Waiting to Send")
        #expect(status.title != SyncStatus.idle.title)
        #expect(status.detail == "Some changes haven't reached iCloud yet. Splt keeps trying.")
        #expect(status.symbolName != SyncStatus.idle.symbolName)
    }

    @Test func upToDateSaysHowManyGroupsAreOnlyOnThisPhone() {
        let status = SyncStatus.idleWithLocalGroups(3)
        #expect(status.title == SyncStatus.idle.title)
        #expect(status.detail == "3 groups are only on this iPhone.")
        #expect(status.detail != SyncStatus.idle.detail)
        // one group reads as one, which the String Catalog's plural forms provide
        #expect(SyncStatus.idleWithLocalGroups(1).detail == "1 group is only on this iPhone.")
    }
}
