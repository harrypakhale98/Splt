import CloudKit
import Foundation
import Observation
import SpltCore
import SwiftData

/// Free, serverless sync on CloudKit. Groups live in one record zone each, in your private database
/// or, once shared, in the owner's zone through a CKShare. Create it only in a build that has the
/// iCloud entitlement, because `CKContainer` traps without it; `AutomaticSyncEngine` takes care of that.
@MainActor
@Observable
final class CloudKitSyncEngine: SyncEngine {
    private(set) var status: SyncStatus = .idle
    /// True once both databases fetched in full. Saved engine state counts too: as in `firstSync`, it
    /// means an earlier launch fetched.
    private(set) var hasFetchedOnce = false
    @ObservationIgnored private var fetchedScopes: Set<DatabaseScope> = []

    @ObservationIgnored private let backend: any CloudKitBackend
    @ObservationIgnored private let connectivity: @Sendable () -> AsyncStream<Bool>
    @ObservationIgnored private let reconcileDelay: Duration
    @ObservationIgnored private let services: DataServices
    @ObservationIgnored private let store: any SyncStateStore
    @ObservationIgnored private let broadcaster = StatusBroadcaster(initial: .idle)
    @ObservationIgnored private let notifier: RemoteChangeNotifier?
    @ObservationIgnored private let adapter: SyncStoreAdapter
    @ObservationIgnored private let coordinator: SyncCoordinator
    @ObservationIgnored private(set) var syncers: [DatabaseSyncer] = []
    @ObservationIgnored private var observer: ContainerChangeObserver?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var reconcileTask: Task<Void, Never>?
    /// Runs from the first attempt to start until `stop`, so a start that failed offline is tried again
    /// as soon as the network is back instead of at the next retry, which can be minutes away.
    @ObservationIgnored private var connectivityTask: Task<Void, Never>?
    /// The last thing the network monitor said, kept while sync is not running and handed to the status once it is.
    @ObservationIgnored private var isOnline = true
    @ObservationIgnored private var isStarted = false
    /// Moves on with every start and stop, so a start that waited for the account can tell it was overtaken.
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var isRereading = false
    @ObservationIgnored private var isReadingShares = false
    /// Called when changes arrive for a group someone else shared and this person is a member of it.
    @ObservationIgnored var onMembership: (@MainActor (GroupID) -> Void)?
    /// Called when a group joined from an invitation already listed this person. See `SyncCoordinator`.
    @ObservationIgnored var onJoinedAsKnownMember: (@MainActor (GroupID) -> Void)?
    /// Called when another iCloud user is signed in than before. See `SyncCoordinator`.
    @ObservationIgnored var onAccountChanged: (@MainActor () -> Void)?
    /// Called when a group's invite link stopped working, or someone was taken off its share. See `SyncCoordinator`.
    @ObservationIgnored var onLinkEnded: (@MainActor (GroupID) -> Void)?
    /// Called with the name this person joined as, once iCloud has taken this phone's word that it is theirs.
    @ObservationIgnored var onNameTaken: (@MainActor (String) -> Void)?

    convenience init(
        containerIdentifier: String, services: DataServices,
        store: any SyncStateStore = FileSyncStateStore(), notifier: RemoteChangeNotifier? = nil
    ) {
        self.init(
            backend: LiveCloudKitBackend(containerIdentifier: containerIdentifier), services: services,
            store: store, notifier: notifier
        )
    }

    init(
        backend: any CloudKitBackend, services: DataServices, store: any SyncStateStore,
        notifier: RemoteChangeNotifier? = nil,
        connectivity: @escaping @Sendable () -> AsyncStream<Bool> = { ConnectivityMonitor().updates() },
        reconcileDelay: Duration = .milliseconds(400),
        retryPolicy: BackoffPolicy = BackoffPolicy()
    ) {
        self.backend = backend
        self.services = services
        self.store = store
        self.notifier = notifier
        self.connectivity = connectivity
        self.reconcileDelay = reconcileDelay
        self.adapter = SyncStoreAdapter(tracker: services.makeChangeTracker(), store: store)
        self.coordinator = SyncCoordinator(services: services, adapter: adapter)
        coordinator.setRetry(RetryScheduler(policy: retryPolicy) { [weak self] in await self?.retryNow() })
        coordinator.onStatusChange = { [weak self] in self?.publish($0) }
        coordinator.onRemoteChanges = { [weak self] report in self?.notifier?.notify(for: report, services: self?.services) }
        coordinator.onMembership = { [weak self] in self?.onMembership?($0) }
        coordinator.onJoinedAsKnownMember = { [weak self] in self?.onJoinedAsKnownMember?($0) }
        coordinator.onAccountChanged = { [weak self] in self?.onAccountChanged?() }
        coordinator.onLinkEnded = { [weak self] in self?.onLinkEnded?($0) }
        coordinator.onFetchSucceeded = { [weak self] in self?.fetchSucceeded(scope: $0) }
        adapter.onNameTaken = { [weak self] in self?.onNameTaken?($0) }
    }

    var statusUpdates: AsyncStream<SyncStatus> { broadcaster.updates() }

    // MARK: Lifecycle

    func start() async {
        guard !isStarted else { return }
        isStarted = true
        run += 1
        let thisRun = run
        if connectivityTask == nil {
            connectivityTask = Task { [weak self, connectivity] in await self?.watchConnectivity(connectivity()) }
        }
        do {
            let user = try await backend.userRecordName()
            // stopped while the answer was on its way, so there is nothing to begin
            guard run == thisRun else { return }
            try coordinator.begin(user: user)
        } catch {
            guard run == thisRun else { return }
            isStarted = false
            publish(SyncFailure(error).status ?? .error(SyncFailure.genericMessage))
            coordinator.startFailed(error)
            return
        }
        coordinator.updateStatus { [isOnline] in $0.isOnline = isOnline }
        publish(coordinator.status)

        let privateSyncer = DatabaseSyncer(scope: .privateDatabase, coordinator: coordinator, store: store)
        let sharedSyncer = DatabaseSyncer(scope: .sharedDatabase, coordinator: coordinator, store: store)
        syncers = [privateSyncer, sharedSyncer]
        coordinator.attach(privateSyncer, for: .privateDatabase)
        coordinator.attach(sharedSyncer, for: .sharedDatabase)
        let hadState = privateSyncer.hasSavedState
        if hadState {
            hasFetchedOnce = true
            coordinator.noteFetchedOnce()
        }
        // with no saved state everything is about to be fetched, and read by this version
        if !syncers.contains(where: \.hasSavedState) { coordinator.noteSchemaRead() }
        for syncer in syncers {
            syncer.start(makeEngine: backend.engineFactory(for: syncer.scope))
        }

        observer = ContainerChangeObserver(container: services.container) { [weak self] in
            self?.scheduleReconcile()
        }
        tasks.append(Task { [weak self] in await self?.firstSync(alreadySynced: hadState) })
        try? adapter.purgeOldTombstones()
    }

    func stop() async {
        isStarted = false
        run += 1
        coordinator.end()
        coordinator.cancelRetry()
        connectivityTask?.cancel()
        connectivityTask = nil
        tasks.forEach { $0.cancel() }
        tasks = []
        reconcileTask?.cancel()
        reconcileTask = nil
        observer = nil
        for syncer in syncers {
            await syncer.stop()
        }
        syncers = []
    }

    private func firstSync(alreadySynced: Bool) async {
        // before anything waiting is queued: an upload from a record that has not been read again would
        // clear the fields this version has yet to see
        await rereadAfterUpdate()
        if alreadySynced { markReadyAndReconcile() }
        do {
            try await fetchChanges()
        } catch {
            // the retry scheduler picks this up; local changes stay queued on disk
        }
        markReadyAndReconcile()
        await readUnreadShares()
    }

    /// Who accepted a group's share is kept on this device, and the engines hand a share over only when it
    /// changes. So a group whose share this version has not read, as after an update, is asked for once.
    /// One that cannot be read now is asked for again at the next start or retry; until then nobody in it
    /// is said to be missing.
    private func readUnreadShares() async {
        guard !isReadingShares, isStarted else { return }
        isReadingShares = true
        defer { isReadingShares = false }
        let user = coordinator.userRecordName
        let service = backend.shareService
        for zone in coordinator.zonesWithUnreadShare() {
            let share: CKShare?
            do {
                share = try await service.share(zoneID: zone)
            } catch {
                continue
            }
            // sync was stopped or the account changed while the answer was on its way
            guard isStarted, coordinator.userRecordName == user else { return }
            coordinator.noteShare(share, in: zone, onlyIfUnread: true)
        }
    }

    /// An app only keeps the fields it knows, and the engines never hand a record over a second time.
    /// So after an update that knows more, every group is read once more. Until that has gone through
    /// for all of them, it is tried again.
    private func rereadAfterUpdate() async {
        guard !isRereading, let zones = coordinator.zonesToReread() else { return }
        isRereading = true
        defer { isRereading = false }
        let user = coordinator.userRecordName
        var complete = true
        for zone in zones {
            do {
                try await backend.records(in: zone) { records in
                    // sync was stopped or the account changed while this page was on its way
                    guard isStarted, coordinator.userRecordName == user else { throw CancellationError() }
                    try coordinator.reread(records)
                }
            } catch {
                // a group that is gone has nothing left to read, and the engine will say that it is gone
                if SyncFailure(error) != .zoneMissing { complete = false }
            }
        }
        if complete, isStarted, coordinator.userRecordName == user { coordinator.noteSchemaRead() }
    }

    private func fetchSucceeded(scope: DatabaseScope) {
        fetchedScopes.insert(scope)
        if !hasFetchedOnce, syncers.allSatisfy({ fetchedScopes.contains($0.scope) }) {
            hasFetchedOnce = true
            coordinator.noteFetchedOnce()
        }
    }

    private func markReadyAndReconcile() {
        coordinator.markReady()
        try? coordinator.reconcile()
    }

    private func watchConnectivity(_ updates: AsyncStream<Bool>) async {
        var wasOnline = true
        for await online in updates {
            // the stream can still hand over updates it held when `stop` cancelled this, and a stopped
            // engine must not start again
            guard !Task.isCancelled else { return }
            let cameBack = online && !wasOnline
            wasOnline = online
            isOnline = online
            guard isStarted else {
                // The start failed, most likely because the account could not be looked up offline, and
                // its failure is what shows. Back online, it is tried again now rather than at the next retry.
                if cameBack { await start() }
                continue
            }
            coordinator.updateStatus { $0.isOnline = online }
            if online { scheduleReconcile() }
            // A fetch that failed offline keeps showing until one goes through, and the next attempt could
            // be minutes away. Back online, one is made now.
            if cameBack {
                Task { [weak self] in
                    await self?.rereadAfterUpdate()
                    try? await self?.fetchChanges()
                    await self?.readUnreadShares()
                }
            }
        }
    }

    private func publish(_ new: SyncStatus) {
        status = new
        broadcaster.send(new)
    }

    private func scheduleReconcile() {
        guard reconcileTask == nil else { return }
        reconcileTask = Task { [weak self] in
            try? await Task.sleep(for: self?.reconcileDelay ?? .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.reconcileTask = nil
            try? self.coordinator.reconcile()
        }
    }

    private func retryNow() async {
        guard isStarted else {
            await start()
            return
        }
        await rereadAfterUpdate()
        try? coordinator.reconcile()
        try? await sendChanges()
        try? await fetchChanges()
        await readUnreadShares()
    }

    // MARK: SyncEngine

    func sendChanges() async throws {
        try coordinator.reconcile()
        for syncer in syncers {
            try await syncer.sendChanges()
        }
    }

    /// Each database is fetched even when the other fails: groups you joined must not wait for your own.
    func fetchChanges() async throws {
        // until the engines exist nothing is fetched, which is not the same as finding nothing new
        guard !syncers.isEmpty else { throw SyncError.notReady }
        var firstError: (any Error)?
        for syncer in syncers {
            do {
                try await syncer.fetchChanges()
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
    }

    func share(group: GroupID, anyoneWithLink: Bool) async throws -> GroupShare {
        guard let value = try services.groups.group(id: group) else { throw SyncError.groupNotFound }
        let zoneID = adapter.metadata.zoneID(forZoneName: group.description)
        // a group kept as a local copy is never uploaded, so it has no zone to share
        guard !adapter.metadata.isDetached(zoneName: zoneID.zoneName) else { throw SyncError.notInThisAccount }
        let service = backend.shareService
        if zoneID.scope == .sharedDatabase {
            // the system sheet lets a participant remove themselves without leaving the member list,
            // so only the owner is given it. Everyone else leaves with Leave Group.
            guard anyoneWithLink else { throw SyncError.ownerInvites }
            guard let existing = try await service.share(zoneID: zoneID) else { throw SyncError.notShared }
            coordinator.noteShare(existing, in: zoneID)
            if anyoneWithLink, existing.publicPermission == .none { throw SyncError.linkNotOpen }
            return try backend.groupShare(existing, groupName: Self.shareTitle(for: value))
        }
        guard let privateSyncer = syncers.first(where: { $0.scope == .privateDatabase }) else { throw SyncError.notReady }
        try coordinator.reconcile()
        try await privateSyncer.sendChanges()
        // a group for two made by an earlier version is titled with the friend's name, which is put right here
        let share = try await service.prepare(
            zoneID: zoneID, title: Self.shareTitle(for: value), anyoneWithLink: anyoneWithLink, retitles: value.kind == .friend
        )
        coordinator.noteOwnShare(zoneName: zoneID.zoneName, exists: true)
        coordinator.noteShare(share, in: zoneID)
        return try backend.groupShare(share, groupName: Self.shareTitle(for: value))
    }

    /// What a group's share is called. iCloud shows it to whoever opens the invite, on its own join
    /// screen, and in the sheet that manages access. A group for two is stored under the friend's name,
    /// so that friend would be asked to join a group called after themselves. It gets a title that names
    /// nobody instead. The group's own name is unchanged, and nothing new is synced.
    static func shareTitle(for group: SplitGroup) -> String {
        group.kind == .friend ? String(localized: "Shared Expenses") : group.name
    }

    func existingShare(of group: GroupID) async throws -> GroupShare {
        guard let value = try services.groups.group(id: group) else { throw SyncError.groupNotFound }
        let zoneID = adapter.metadata.zoneID(forZoneName: group.description)
        guard !adapter.metadata.isDetached(zoneName: zoneID.zoneName) else { throw SyncError.notInThisAccount }
        guard zoneID.scope == .privateDatabase else { throw SyncError.ownerInvites }
        guard !syncers.isEmpty else { throw SyncError.notReady }
        guard let existing = try await backend.shareService.share(zoneID: zoneID) else {
            // sharing was stopped on another device, and what this one remembered was out of date
            coordinator.noteOwnShare(zoneName: zoneID.zoneName, exists: false)
            coordinator.noteShare(nil, in: zoneID)
            throw SyncError.notSharedByYou
        }
        coordinator.noteOwnShare(zoneName: zoneID.zoneName, exists: true)
        coordinator.noteShare(existing, in: zoneID)
        return try backend.groupShare(existing, groupName: Self.shareTitle(for: value))
    }

    func isSharedInviteOnly(group: GroupID) async throws -> Bool {
        let zoneID = adapter.metadata.zoneID(forZoneName: group.description)
        guard zoneID.scope == .privateDatabase else { return false }
        let existing = try await backend.shareService.share(zoneID: zoneID)
        coordinator.noteShare(existing, in: zoneID)
        return existing.map { $0.publicPermission == .none } ?? false
    }

    func accept(_ invitation: ShareInvitation) async throws {
        // until the engines exist nothing can fetch the group, so the invitation has to wait
        guard !syncers.isEmpty else { throw SyncError.notReady }
        guard let metadata = invitation.metadata else { throw SyncError.invalidInvitation }
        guard metadata.containerIdentifier == backend.containerIdentifier else { throw SyncError.invalidInvitation }
        // The person who shared the group opened their own link, to try it or by mistake. There is
        // nothing to accept, and asking CloudKit to would only come back as an error.
        guard metadata.participantRole != .owner else { return }
        try await backend.accept(metadata)
        // the server has accepted, so the join stands even if the group cannot be fetched right now:
        // it arrives with the next fetch
        try coordinator.joined(zoneName: metadata.share.recordID.zoneID.zoneName)
        try? await fetchChanges()
    }

    func shareMetadata(for url: URL) async throws -> CKShare.Metadata {
        guard !syncers.isEmpty else { throw SyncError.notReady }
        let metadata = try await backend.shareMetadata(for: url)
        guard metadata.containerIdentifier == backend.containerIdentifier else { throw SyncError.invalidInvitation }
        return metadata
    }

    func isSharedByMe(group: GroupID) async -> Bool {
        let zoneID = adapter.metadata.zoneID(forZoneName: group.description)
        guard zoneID.scope == .privateDatabase else { return false }
        do {
            let share = try await backend.shareService.share(zoneID: zoneID)
            coordinator.noteOwnShare(zoneName: zoneID.zoneName, exists: share != nil)
            // this is asked whenever the group's settings open, which keeps who has joined fresh there
            coordinator.noteShare(share, in: zoneID)
            return share != nil
        } catch {
            return adapter.metadata.ownedShares?.contains(zoneID.zoneName) == true
        }
    }

    var groupsSharedWithMe: Set<GroupID> { adapter.metadata.groupsSharedWithMe }

    /// What `isSharedByMe` falls back to with no network, for every group at once.
    var groupsSharedByMe: Set<GroupID> { adapter.metadata.groupsSharedByMe }

    func leave(group: GroupID) async throws {
        guard try services.groups.group(id: group) != nil else { throw SyncError.groupNotFound }
        let zoneID = adapter.metadata.zoneID(forZoneName: group.description)
        guard zoneID.scope == .sharedDatabase else { return }
        coordinator.requestLeave(zoneName: zoneID.zoneName)
        // before sync has started the request just waits: it is stored, and the first reconcile picks it up
        guard let sharedSyncer = syncers.first(where: { $0.scope == .sharedDatabase }) else { return }
        try coordinator.reconcile()
        try? await sharedSyncer.sendChanges()
        try coordinator.reconcile()
        try await sharedSyncer.sendChanges()
    }
}
