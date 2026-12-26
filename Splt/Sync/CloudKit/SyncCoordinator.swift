import CloudKit
import Foundation
import SpltCore

/// What the coordinator needs from one CKSyncEngine, so the logic can be tested with a fake.
@MainActor
protocol EngineQueue: AnyObject {
    func queue(_ plan: OutgoingPlan)
    func queue(saves: [CKRecord.ID])
    func queue(zonesToSave: [CKRecordZone.ID])
    func fetchChanges() async throws
}

enum SyncAccountChange: Equatable, Sendable {
    case signedIn(user: String)
    case signedOut
    case switched(to: String)
}

/// Everything that happens between CloudKit events and the data store: what to queue, how to
/// apply what arrived, how to react to failures. The CKSyncEngine glue only translates events.
@MainActor
final class SyncCoordinator {
    let adapter: SyncStoreAdapter
    let services: DataServices
    private(set) var userRecordName: String?
    private(set) var machine = SyncStatusMachine()
    private(set) var isReady = false
    private var queues: [DatabaseScope: any EngineQueue] = [:]
    private var retry: RetryScheduler?
    /// The sends and fetches, per database, whose last attempt failed. One retry serves them all, so a
    /// success in one must not call off the retry another is waiting for.
    private var failing: Set<SyncStatusMachine.Source> = []

    /// Called with the report of every batch of remote changes, for notifications and similar.
    var onRemoteChanges: (@MainActor (ApplyReport) -> Void)?
    var onStatusChange: (@MainActor (SyncStatus) -> Void)?
    /// Called when changes arrive for a group someone else shared and this person is a member of it.
    var onMembership: (@MainActor (GroupID) -> Void)?
    /// Called when a fetch of one database finished with every zone in it.
    var onFetchSucceeded: (@MainActor (DatabaseScope) -> Void)?
    /// Called, before `onMembership`, when an invitation this person accepted is settled and the group
    /// lists them because someone else put them there: whoever shared it had added them as themselves,
    /// so they take over nobody. Not called for a group that lists them through their own join, on this
    /// device or another of theirs, or when the group's activity does not say who added them.
    var onJoinedAsKnownMember: (@MainActor (GroupID) -> Void)?
    /// Called when a different iCloud user than before is signed in, once this phone's data has been cut
    /// loose from the account it was in. Not called the first time anyone is.
    var onAccountChanged: (@MainActor () -> Void)?
    /// Called when the invite link a group had when this phone last looked no longer works, or someone who
    /// had joined was taken off its share. What was handed out with it should not count any more.
    var onLinkEnded: (@MainActor (GroupID) -> Void)?
    /// Reads who is in a share. A seam for tests: a share built on the device has only its owner.
    var participants: (CKShare) -> [ParticipantSnapshot] = ParticipantMapper.snapshots(from:)
    /// Reads when iCloud made a share. A seam for tests: a share built on the device was never saved,
    /// so it has no date.
    var shareCreatedAt: (CKShare) -> Date? = { $0.creationDate }

    init(services: DataServices, adapter: SyncStoreAdapter, retry: RetryScheduler? = nil) {
        self.services = services
        self.adapter = adapter
        self.retry = retry
        adapter.onMetadataChange = { [weak self] in
            self?.publishShares()
            self?.localCopiesMayHaveChanged()
        }
    }

    func setRetry(_ scheduler: RetryScheduler) {
        retry = scheduler
    }

    /// Plans another attempt to start after `begin` failed.
    func startFailed(_ error: any Error) {
        retry?.failed(SyncFailure(error))
    }

    func cancelRetry() {
        failing.removeAll()
        retry?.cancel()
    }

    /// Accepting an invitation makes this person a member, even if they were removed or left before.
    /// The group may not be on this device yet, so the invitation is remembered until it is.
    func joined(zoneName: String) throws {
        adapter.updateMetadata {
            $0.pendingLeaves?.remove(zoneName)
            $0.pendingJoins = ($0.pendingJoins ?? []).union([zoneName])
        }
        guard let user = userRecordName else { return }
        // the engine fetches right after an invitation is accepted, so anything unsure waits for that fetch
        try settleMembership(of: user, inZone: zoneName, waitsForFetch: true)
    }

    /// Every page of a fetch in `scope` has been applied, so a removal that was on its way has arrived,
    /// and so has every row that says who added whom.
    /// Shared groups waiting on it are settled now; each one leaves the list once it is. Then every group
    /// this person joined gets a row that says so, if it has none.
    func fetchEnded(scope: DatabaseScope) throws {
        guard scope == .sharedDatabase, let user = userRecordName else { return }
        let waiting = adapter.metadata.membershipAfterFetch ?? []
        for zone in waiting.sorted() {
            if adapter.metadata.isKnown(zoneName: zone) { try settleMembership(of: user, inZone: zone) }
            adapter.updateMetadata { $0.membershipAfterFetch?.remove(zone) }
        }
        if !waiting.isEmpty {
            adapter.updateMetadata { if $0.membershipAfterFetch?.isEmpty == true { $0.membershipAfterFetch = nil } }
        }
        let recorded = recordJoins(of: user)
        if recorded || !waiting.isEmpty { try reconcile() }
    }

    /// Records in each group someone else shared that this person has it (`ParticipantImporter.recordJoin`).
    /// Runs after every whole fetch, so people who joined before this version are recorded too. One that
    /// fails is tried again with the next fetch, so it never stops the sync. Returns true when any was.
    private func recordJoins(of user: String) -> Bool {
        let metadata = adapter.metadata
        let importer = ParticipantImporter(services: services)
        var recorded = false
        for (zone, info) in metadata.zones.sorted(by: { $0.key < $1.key })
        where info.scope == .sharedDatabase && !metadata.isDetached(zoneName: zone) && metadata.pendingLeaves?.contains(zone) != true {
            let created = metadata.shareReadings?[zone]?.createdAt
            if (try? importer.recordJoin(ofMe: user, inZone: zone, shareCreatedAt: created)) == true { recorded = true }
        }
        return recorded
    }

    private func settleMembership(of user: String, inZone zone: String, waitsForFetch: Bool = false) throws {
        let invited = adapter.metadata.pendingJoins?.contains(zone) == true
        let importer = ParticipantImporter(services: services)
        if waitsForFetch, !invited, try importer.wouldRejoin(user, inZone: zone) {
            adapter.updateMetadata { $0.membershipAfterFetch = ($0.membershipAfterFetch ?? []).union([zone]) }
            return
        }
        // Asked before the join can add them. They were added as themselves only when the group lists them
        // and its activity says someone else put them there, whenever the group reached this device. One
        // that lists them through their own join, here or on another of their devices, says nothing of the
        // kind, so they are still asked which of the people added by name they are.
        let listing = try invited ? importer.listing(of: user, inZone: zone) : .notBySomeoneElse
        if waitsForFetch, listing == .sinceSomeoneElseMadeTheGroup {
            // Only the row that made the group speaks for them, and a page still on its way may hold their
            // own join from another device. The whole fetch decides, as it does for a removal.
            adapter.updateMetadata { $0.membershipAfterFetch = ($0.membershipAfterFetch ?? []).union([zone]) }
            return
        }
        let wasListed = listing != .notBySomeoneElse
        guard try importer.ensureMembership(ofMe: user, inZone: zone, afterInvitation: invited) else { return }
        adapter.updateMetadata { $0.pendingJoins?.remove(zone) }
        // a group that is being left stays hidden while its last changes go out
        guard adapter.metadata.pendingLeaves?.contains(zone) != true, let id = UUID(uuidString: zone) else { return }
        if wasListed { onJoinedAsKnownMember?(GroupID(rawValue: id)) }
        onMembership?(GroupID(rawValue: id))
    }

    func attach(_ queue: any EngineQueue, for scope: DatabaseScope) {
        queues[scope] = queue
    }

    var status: SyncStatus { machine.status }

    // MARK: Lifecycle

    func begin(user: String) throws {
        userRecordName = user
        // the reset comes first, so the identity is taken on with the previous account's groups cut loose
        if let known = adapter.metadata.userRecordName, known != user {
            try adapter.resetForNewAccount(userRecordName: user)
            onAccountChanged?()
        } else {
            adapter.updateMetadata { $0.userRecordName = user }
        }
        try adoptIdentity()
        showsShares = true
        publishShares()
        lookAtLocalCopies()
    }

    /// Sync is stopping or nobody is signed in, so this phone can no longer tell who has which group.
    func end() {
        showsShares = false
        shownShares = nil
        services.memberStatus.clear()
        // whether anything waits is asked again once sync runs
        restartWaitingGrace()
    }

    /// Local changes are only queued once the first fetch has told us which zones are shared.
    func markReady() {
        isReady = true
    }

    func adoptIdentity() throws {
        guard let user = userRecordName else { return }
        try IdentityAdopter(tracker: adapter.tracker).adopt(userRecordName: user)
    }

    // MARK: Queueing

    /// Queues everything the data store has waiting.
    func reconcile(givingUpOn refused: Set<String> = []) throws {
        guard isReady else { return }
        try adoptIdentity()
        try finishLeaves(givingUpOn: refused)
        let plan = try adapter.collectOutgoing()
        noteOutgoing(!plan.isEmpty)
        // a group kept only on this phone may just have been deleted here, or the last expense in one
        localCopyContentsMayHaveChanged()
        guard !plan.isEmpty else { return }
        // a change made here can be the row that says someone was removed, which their older rows stop counting at
        publishShares(recordsChangedIn: Set((plan.saves + plan.deletes).map(\.zoneID.zoneName)))
        for scope in DatabaseScope.allCases {
            var part = plan.part(for: scope)
            // a group whose share record could not be deleted is left by giving up its zone instead
            let byZone = part.zonesToLeave.filter { leavingByZone.contains($0.zoneName) }
            if !byZone.isEmpty {
                part.zonesToLeave.removeAll { leavingByZone.contains($0.zoneName) }
                part.zonesToDelete += byZone
            }
            if !part.isEmpty { queues[scope]?.queue(part) }
        }
    }

    /// Shared groups for which CloudKit refused the delete of the share record. They are left the
    /// way earlier versions left, and a refusal of that too is a failure like any other.
    private var leavingByZone: Set<String> = []

    /// Remembers that this person is leaving a shared group. The zone is given up once what they
    /// still have to send, such as leaving the member list, has gone out: after that they cannot write to it.
    func requestLeave(zoneName: String) {
        adapter.updateMetadata { $0.pendingLeaves = ($0.pendingLeaves ?? []).union([zoneName]) }
    }

    private func finishLeaves(givingUpOn refused: Set<String>) throws {
        for zone in (adapter.metadata.pendingLeaves ?? []).sorted() {
            if adapter.metadata.scope(forZoneName: zone) == .sharedDatabase {
                if !refused.contains(zone), try adapter.tracker.hasUnsentChanges(inZone: zone) { continue }
                try adapter.tracker.retireForLeaving(zone: zone)
            }
            adapter.updateMetadata { $0.pendingLeaves?.remove(zone) }
        }
    }

    /// Remembers whether a group in your own iCloud is shared, for when the server cannot be asked.
    func noteOwnShare(zoneName: String, exists: Bool) {
        adapter.updateMetadata { metadata in
            var owned = metadata.ownedShares ?? []
            if exists { owned.insert(zoneName) } else { owned.remove(zoneName) }
            metadata.ownedShares = owned
        }
    }

    // MARK: Who has each group

    /// True from `begin` until `end`: only then is what the shares said shown to the screens.
    private var showsShares = false
    private var shownShares: ShownShares?
    /// True once this device has fetched everything iCloud holds. From then on a group with no zone was made
    /// here and is still on its way, so it has no share.
    private(set) var hasFetchedOnce = false

    /// What the screens' view of the shares is made from, to leave them alone while none of it changed.
    private struct ShownShares: Equatable {
        var zones: [String: ZoneInfo]
        var detached: Set<String>?
        var readings: [String: ShareReading]?
        var hasListedEverything: Bool
        /// Per group this person shared, the members its share does not list as accepted whose own
        /// changes are in it all the same (`MemberActivity`). Read from the store, never saved.
        var active: [String: Set<PersonID>] = [:]
    }

    func noteFetchedOnce() {
        guard !hasFetchedOnce else { return }
        hasFetchedOnce = true
        publishShares()
    }

    /// `changed` are the group zones whose records changed since this was last called, here or in a
    /// batch that arrived.
    private func publishShares(recordsChangedIn changed: Set<String> = []) {
        guard showsShares else { return }
        let metadata = adapter.metadata
        // while a fetch that began with nothing is still listing zones, one of them may be this very group
        var shown = ShownShares(
            zones: metadata.zones, detached: metadata.detachedZones, readings: metadata.shareReadings,
            hasListedEverything: hasFetchedOnce && metadata.unlistedZones == nil
        )
        // This runs for every batch, so activity is only read where it can change a label: in a group
        // this person shared, when its share or its records changed, and then only for the members the
        // share does not list. Everywhere else what was read before stands.
        for (zone, reading) in metadata.shareReadings ?? [:]
        where reading.isShared && reading.isOwner && metadata.isKnown(zoneName: zone) && !metadata.isDetached(zoneName: zone) {
            if !changed.contains(zone), reading == shownShares?.readings?[zone], let read = shownShares?.active[zone] {
                shown.active[zone] = read
            } else {
                shown.active[zone] = activeMembers(inZone: zone, reading: reading)
            }
        }
        guard shown != shownShares else { return }
        shownShares = shown
        services.memberStatus.publish(
            metadata.shareStates(active: shown.active), unlisted: shown.hasListedEverything ? .notShared : .unknown
        )
    }

    /// The members of a group this person shared who made a change of their own in it since this share
    /// was made, among those the share does not list as accepted. A name nobody has joined as is left
    /// out: it is "not on Splt" whatever the activity holds. If the store cannot be read nobody counts,
    /// which is what was shown before activity was looked at.
    private func activeMembers(inZone zone: String, reading: ShareReading) -> Set<PersonID> {
        guard let group = GroupID(uuidString: zone), let members = try? services.groups.group(id: group)?.memberIDs else { return [] }
        let listed = Set(reading.accepted.map(CloudIdentity.personID(forUserRecordName:)))
        var unlisted = members.filter { !listed.contains($0) }
        guard !unlisted.isEmpty else { return [] }
        // a member whose record has not arrived yet stays in: nothing says they are only a name
        let names = Set(((try? services.people.people(ids: unlisted)) ?? []).filter(\.isWithoutTheApp).map(\.id))
        unlisted.removeAll { names.contains($0) }
        let cutoff = MemberActivity.cutoff(forShareCreatedAt: reading.createdAt)
        let activity = MemberActivity(context: services.environment.context)
        return (try? activity.active(among: unlisted, in: group, after: cutoff)) ?? []
    }

    /// Keeps what a group's share says about who accepted it, or that the group has no share (nil).
    /// The share is not echoed back to the device that changed it, so one this device made or asked
    /// the server for is noted here too. With `onlyIfUnread` it only fills a gap: the answer was asked
    /// for a while ago and a fetch may have brought a newer one since.
    func noteShare(_ share: CKShare?, in zone: CKRecordZone.ID, onlyIfUnread: Bool = false) {
        guard let user = userRecordName else { return }
        let isOwner = zone.scope == .privateDatabase
        guard let share else {
            // A group of your own without a share is one nobody else has. One somebody else shared always
            // has a share, so not finding it says nothing about who is in it.
            note(isOwner ? .notShared : nil, in: zone, onlyIfUnread: onlyIfUnread)
            return
        }
        let reading = ShareReading(
            participants: participants(share), isOwner: isOwner, myUserRecordName: user,
            modifiedAt: share.modificationDate, createdAt: shareCreatedAt(share),
            isOpen: share.publicPermission != .none
        )
        note(reading, in: zone, onlyIfUnread: onlyIfUnread)
    }

    /// Stores a reading for a group this device knows is in iCloud. Nil forgets what was read.
    func note(_ reading: ShareReading?, in zone: CKRecordZone.ID, onlyIfUnread: Bool = false) {
        guard adapter.metadata.isKnown(zoneName: zone.zoneName), !adapter.isImpostor(zone) else { return }
        var change: (from: ShareReading, to: ShareReading)?
        adapter.updateMetadata { metadata in
            let old = metadata.shareReadings?[zone.zoneName]
            var reading = reading
            // A share that comes without the date it was made keeps the one already read, so the same
            // share read two ways is one reading and not a change each time. Should it be a newer
            // share after all, an older date only lets more activity count, as no date would.
            if reading?.isShared == true, reading?.createdAt == nil, old?.isShared == true {
                reading?.createdAt = old?.createdAt
            }
            if old == reading || (onlyIfUnread && old != nil) { return }
            // two answers can pass each other on the way here: the one iCloud changed later stands
            if let known = old?.modifiedAt, let new = reading?.modifiedAt, new < known { return }
            var readings = metadata.shareReadings ?? [:]
            readings[zone.zoneName] = reading
            metadata.shareReadings = readings
            if let old, let reading { change = (old, reading) }
        }
        guard let change, let group = GroupID(uuidString: zone.zoneName) else { return }
        if change.to.hasEndedLink(of: change.from) || wasSomeoneTakenOff(from: change.from, to: change.to, group: group) {
            onLinkEnded?(group)
        }
    }

    /// True when someone who had accepted a group this person shared is not on its share any more and the
    /// group still lists them: they were taken off in Manage Access. Someone who leaves goes off the list
    /// first, and someone removed in Splt is dealt with there (`DataServices.lastRemoval`).
    private func wasSomeoneTakenOff(from old: ShareReading, to new: ShareReading, group: GroupID) -> Bool {
        guard new.isOwner else { return false }
        let gone = old.accepted.subtracting(new.accepted)
        guard !gone.isEmpty, let ids = try? services.groups.group(id: group)?.memberIDs,
              let members = try? services.people.people(ids: ids) else { return false }
        let goneIDs = Set(gone.map(CloudIdentity.personID(forUserRecordName:)))
        return members.contains { goneIDs.contains($0.id) || $0.claimedByCloudUserID.map(gone.contains) == true }
    }

    /// The groups whose share this version has not read yet, as after an update: the engines hand a
    /// share over only when it changes, so these are asked for once.
    func zonesWithUnreadShare() -> [CKRecordZone.ID] {
        let metadata = adapter.metadata
        let leaving = metadata.pendingLeaves ?? []
        return metadata.zones.keys.filter { metadata.shareReadings?[$0] == nil && !leaving.contains($0) }
            .sorted().map(metadata.zoneID(forZoneName:))
    }

    func updateStatus(_ change: (inout SyncStatusMachine) -> Void) {
        let before = machine.status
        change(&machine)
        if machine.status != before { onStatusChange?(machine.status) }
    }

    // MARK: Waiting to send

    /// How long changes may wait before the status says so. A send takes a second or two, and saying
    /// "Waiting to Send" for that long would only flicker. With zero it is said at once.
    var waitingGrace: Duration = .seconds(10)
    private var waitingGraceTask: Task<Void, Never>?
    /// Tells one wait from the next, so a wait that was called off cannot speak for a later one.
    private var waitingRound = 0

    /// Keeps the status in step with whether anything made here still has to reach iCloud. Up to date
    /// is only said when nothing does. What waits is what would be sent (`collectOutgoing`), so a group
    /// kept only on this phone, which never sends, is not waiting.
    private func noteOutgoing(_ waits: Bool) {
        guard waits else {
            stopWaiting()
            return
        }
        guard !machine.isWaitingToSend, waitingGraceTask == nil else { return }
        guard waitingGrace > .zero else {
            updateStatus { $0.isWaitingToSend = true }
            return
        }
        waitingRound += 1
        let round = waitingRound
        // Detached, as the retry is: this can start inside CKSyncEngine's delegate callback.
        waitingGraceTask = Task.detached { [weak self, waitingGrace] in
            try? await Task.sleep(for: waitingGrace)
            await self?.waitingGraceEnded(round: round)
        }
    }

    private func waitingGraceEnded(round: Int) {
        guard round == waitingRound, waitingGraceTask != nil else { return }
        waitingGraceTask = nil
        // asked again: what was waiting may have gone out, or gone with its group, with no reconcile since
        guard isReady, let plan = try? adapter.collectOutgoing(), !plan.isEmpty else { return }
        updateStatus { $0.isWaitingToSend = true }
    }

    /// Nothing waits any more.
    private func stopWaiting() {
        waitingGraceTask?.cancel()
        waitingGraceTask = nil
        updateStatus { $0.isWaitingToSend = false }
    }

    /// A wait that is not showing yet starts over with the next check, as after a send that went
    /// through. One that is showing stays until nothing waits.
    private func restartWaitingGrace() {
        waitingGraceTask?.cancel()
        waitingGraceTask = nil
    }

    /// Asks the store whether anything waits, after an event that no reconcile follows.
    private func checkOutgoing() {
        guard isReady, let plan = try? adapter.collectOutgoing() else { return }
        noteOutgoing(!plan.isEmpty)
    }

    /// The same, but only while something was waiting: what arrives can end a wait, by replacing the
    /// change or taking its group away, and never starts one.
    private func checkOutgoingIfWaiting() {
        guard machine.isWaitingToSend || waitingGraceTask != nil else { return }
        checkOutgoing()
    }

    // MARK: Groups only on this phone

    /// What a look at the local copies goes by: which groups they are, and the balance cache's mark of
    /// every change to a group, expense or payment in them.
    private struct LocalCopies: Equatable {
        var zones: Set<String>
        var changes: BalanceCache.ChangeMark
    }

    /// The local copies as they were when the store was last read for them.
    private var lookedAt: LocalCopies?
    /// That read failed, so the next reconcile asks again whether or not anything changed.
    private var lookFailed = false
    /// How often the store was read for them. Tests check that a batch from iCloud adds nothing.
    private(set) var localCopyLooks = 0

    private var localCopies: LocalCopies {
        let zones = adapter.metadata.detachedZones ?? []
        let groups = Set(zones.compactMap(GroupID.init(uuidString:)))
        return LocalCopies(zones: zones, changes: services.environment.balanceCache.changeMark(for: groups))
    }

    /// Sync bookkeeping changes many times with every batch, so the store is only read again when the
    /// set of local copies did.
    private func localCopiesMayHaveChanged() {
        guard (adapter.metadata.detachedZones ?? []) != lookedAt?.zones else { return }
        lookAtLocalCopies()
    }

    /// A reconcile follows every save, a batch from iCloud as much as an edit made here. So the store is
    /// only read again when something in a local copy changed, which the balance cache hears of with
    /// every edit, delete and undo: a batch for the groups that are in iCloud reads nothing. This is how
    /// the first expense with a friend, or the last one going, changes what "Up to Date" says.
    private func localCopyContentsMayHaveChanged() {
        guard lookFailed || localCopies != lookedAt else { return }
        lookAtLocalCopies()
    }

    /// Finds out whether anything is kept on this phone only: a live group that is in no zone of this
    /// iCloud account, because another account left it here or its iCloud data was deleted. It never
    /// syncs, and "Up to Date" says so. The hidden group behind a friend has no name and is on no list,
    /// so it only counts while it holds an expense or payment that is not deleted. If the store cannot
    /// be read, nothing is said until it can be.
    private func lookAtLocalCopies() {
        // the mark is taken before the read, so a write that lands meanwhile is looked at next time
        let copies = localCopies
        lookedAt = copies
        lookFailed = false
        var found = false
        if !copies.zones.isEmpty {
            localCopyLooks += 1
            do {
                found = try services.groups.groups(includeArchived: true).contains { group in
                    guard copies.zones.contains(group.id.description) else { return false }
                    if group.kind != .friend { return true }
                    // the date of its newest live expense or payment, so nil when it holds neither
                    return try services.groups.latestEntryDate(in: group.id) != nil
                }
            } catch {
                lookFailed = true
            }
        }
        updateStatus { $0.hasLocalOnlyGroups = found }
    }

    // MARK: Fetched

    /// An engine is about to fetch with no saved state, in which the server lists every zone it holds.
    /// Only the zones this device already knew were in iCloud can be found missing: one made here
    /// afterwards is not listed back to the device that made it. The list is saved, because the engine
    /// saves its own state while it fetches: after a relaunch the fetch goes on as an ordinary one.
    func fetchFromNothingBegan(scope: DatabaseScope) {
        let known = Set(adapter.metadata.zones.filter { $0.value.scope == scope }.keys)
        adapter.updateMetadata { $0.unlistedZones = ($0.unlistedZones ?? [:]).merging([scope: known]) { $1 } }
    }

    /// True while a fetch from nothing in this scope has not finished, including one an earlier run began.
    func isFetchingFromNothing(scope: DatabaseScope) -> Bool {
        adapter.metadata.unlistedZones?[scope] != nil
    }

    /// That fetch went through. A zone this device knew was in iCloud and that was not listed is gone
    /// from there, which no event will ever say: deleted on another device while this one could not
    /// follow, or along with all of the app's iCloud data. It must not be sent back. A group of your
    /// own stays as a local copy, so nothing is lost here. One somebody else shared is theirs to
    /// remove, as when the fetch itself says so.
    func fetchFromNothingFinished(scope: DatabaseScope) throws {
        guard let unlisted = adapter.metadata.unlistedZones?[scope] else { return }
        adapter.updateMetadata {
            $0.unlistedZones?[scope] = nil
            if $0.unlistedZones?.isEmpty == true { $0.unlistedZones = nil }
        }
        for name in unlisted.sorted() {
            guard let info = adapter.metadata.zones[name], info.scope == scope else { continue }
            let zone = CKRecordZone.ID(zoneName: name, ownerName: info.ownerName)
            try zoneGone(zone, reason: scope == .privateDatabase ? .purged : .deleted)
        }
    }

    /// A zone is gone from iCloud. A group somebody else shared goes from this phone with it, and so do the
    /// links given out for it here: should it be shared again, that is with another link.
    @discardableResult
    private func zoneGone(_ id: CKRecordZone.ID, reason: ZoneDeletionReason) throws -> Bool {
        let wasSharedWithMe = adapter.metadata.zones[id.zoneName]?.scope == .sharedDatabase && !adapter.isImpostor(id)
        let needsSend = try adapter.zoneDeleted(id, reason: reason)
        if wasSharedWithMe, let group = GroupID(uuidString: id.zoneName) { onLinkEnded?(group) }
        return needsSend
    }

    func fetchedZones(
        modified: [CKRecordZone.ID], deleted: [(id: CKRecordZone.ID, reason: ZoneDeletionReason)]
    ) throws {
        modified.forEach(adapter.registerZone)
        let listed = modified.filter { adapter.metadata.unlistedZones?[$0.scope]?.contains($0.zoneName) == true }
        if !listed.isEmpty {
            adapter.updateMetadata {
                for zone in listed { $0.unlistedZones?[zone.scope]?.remove(zone.zoneName) }
            }
        }
        var needsSend = false
        for zone in deleted {
            needsSend = try zoneGone(zone.id, reason: zone.reason) || needsSend
        }
        for scope in Set(deleted.map(\.id.scope)) {
            try clearSendFailuresIfNothingIsLeft(in: scope)
        }
        if needsSend { try reconcile() }
        // a group that is gone takes what was waiting in it along
        if !deleted.isEmpty { checkOutgoingIfWaiting() }
    }

    /// A group that is gone takes the sends that failed in it along. With nothing left to send in that
    /// database, no later send would clear what they showed, such as a group you were removed from.
    private func clearSendFailuresIfNothingIsLeft(in scope: DatabaseScope) throws {
        let metadata = adapter.metadata
        let waiting = try adapter.tracker.pendingChanges().contains { change in
            guard let zone = change.zoneName, !metadata.isDetached(zoneName: zone) else { return false }
            return metadata.scope(forZoneName: zone) == scope
        }
        guard !waiting else { return }
        succeeded(SyncStatusMachine.Source(scope: scope, isSending: true))
    }

    func fetchedRecords(modifications: [CKRecord], deletions: [(id: CKRecord.ID, recordType: String)]) throws {
        let report = try adapter.applyFetched(modifications: modifications, deletions: deletions)
        // a share that is gone: the group is no longer shared, or this person is no longer in it
        for deletion in deletions where deletion.id.recordName == CKRecordNameZoneWideShare {
            noteShare(nil, in: deletion.id.zoneID)
        }
        // a row taken out of a group's activity changes what is there to go by, as a new one does
        let emptied = report.removedActivity.isEmpty ? [] : Set(deletions.map(\.id.zoneID.zoneName))
        try take(report, alsoChangedIn: emptied)
        // a record deleted elsewhere is no longer waiting to be sent from here
        if !deletions.isEmpty { checkOutgoingIfWaiting() }
        onRemoteChanges?(report)
    }

    private func take(_ report: ApplyReport, alsoChangedIn zones: Set<String> = []) throws {
        for id in report.requeue {
            queues[id.zoneID.scope]?.queue(saves: [id])
        }
        foldItemClaims(inZones: report.touchedZones)
        // someone's first change in a group clears "hasn't joined yet" as it arrives
        publishShares(recordsChangedIn: report.touchedZones.union(zones))
        try afterRemoteChanges(report)
    }

    // MARK: After an update

    /// The groups to read once more because this version reads fields or record types that the version
    /// which stored them may not have. Nil when there is nothing to catch up on.
    func zonesToReread() -> [CKRecordZone.ID]? {
        let metadata = adapter.metadata
        guard metadata.readSchema != RecordSchema.signature else { return nil }
        let leaving = metadata.pendingLeaves ?? []
        return metadata.zones.keys.filter { !leaving.contains($0) }.sorted().map(metadata.zoneID(forZoneName:))
    }

    /// Records read again. They are old news, so no notification is posted.
    func reread(_ records: [CKRecord]) throws {
        try take(try adapter.applyReread(records))
    }

    /// Every record on this device has now been read the way this version reads them.
    func noteSchemaRead() {
        adapter.updateMetadata { $0.readSchema = RecordSchema.signature }
    }

    /// Picks that arrived are folded into the expenses this person added. The edit is sent with
    /// the reconcile that follows. A fold that fails is tried again with the next change or launch,
    /// so it never stops the sync.
    private func foldItemClaims(inZones zones: Set<String>) {
        let groups = Set(zones.compactMap(GroupID.init(uuidString:)))
        guard !groups.isEmpty else { return }
        _ = try? services.claims.foldClaims(inGroups: groups)
    }

    private func afterRemoteChanges(_ report: ApplyReport) throws {
        guard let user = userRecordName else { return }
        let importer = ParticipantImporter(services: services)
        for share in report.shares {
            let zone = share.recordID.zoneID
            if zone.scope == .privateDatabase { noteOwnShare(zoneName: zone.zoneName, exists: true) }
            noteShare(share, in: zone)
            try importer.importPeople(from: participants(share), myUserRecordName: user)
        }
        for zone in report.touchedZones where adapter.metadata.scope(forZoneName: zone) == .sharedDatabase {
            try settleMembership(of: user, inZone: zone, waitsForFetch: true)
        }
        if !report.shares.isEmpty || !report.touchedZones.isEmpty { try reconcile() }
    }

    // MARK: Sent

    func sentZones(
        saved: [CKRecordZone], failedSaves: [(zone: CKRecordZone, error: CKError)],
        deleted: [CKRecordZone.ID], failedDeletes: [CKRecordZone.ID: CKError], scope: DatabaseScope
    ) throws {
        adapter.zonesSaved(saved)
        // A zone this device made, after it had seen everything iCloud holds, is new there and has no
        // share. Before that the zone may have been in iCloud all along, so its share is asked for instead.
        if scope == .privateDatabase, hasFetchedOnce {
            for zone in saved { noteShare(nil, in: zone.zoneID, onlyIfUnread: true) }
        }
        for id in deleted {
            try adapter.zoneDeleteConfirmed(id)
        }
        var failures: [SyncFailure] = failedSaves.map { SyncFailure($0.error) }
        for (id, error) in failedDeletes {
            if SyncFailure(error) == .zoneMissing {
                try adapter.zoneDeleteConfirmed(id)
            } else {
                failures.append(SyncFailure(error))
            }
        }
        noteResult(failures: failures, scope: scope)
        // no reconcile follows a zone, and a group that was deleted is no longer waiting
        checkOutgoing()
    }

    func sentRecords(
        saved: [CKRecord], failedSaves: [(record: CKRecord, error: CKError)],
        deleted: [CKRecord.ID], failedDeletes: [CKRecord.ID: CKError], scope: DatabaseScope
    ) throws {
        // A share record this device deleted is this person having left that group.
        for share in deleted where share.recordName == CKRecordNameZoneWideShare {
            try adapter.zoneDeleteConfirmed(share.zoneID)
        }
        let orphans = try adapter.didSend(saved: saved, deleted: deleted.filter { $0.recordName != CKRecordNameZoneWideShare })
        if !orphans.isEmpty { queues[scope]?.queue(OutgoingPlan(deletes: orphans)) }
        var failures: [SyncFailure] = []
        var missingZones: Set<CKRecordZone.ID> = []
        var missingRecords: [CKRecord.ID] = []
        for failed in failedSaves {
            let outcome = try adapter.saveFailed(record: failed.record, error: failed.error)
            if let zone = outcome.askServerAbout { missingZones.insert(zone) }
            if outcome.askServerAboutRecord { missingRecords.append(failed.record.recordID) }
            if outcome.requeue { queues[scope]?.queue(saves: [failed.record.recordID]) }
            if let zone = outcome.recreateZone { queues[scope]?.queue(zonesToSave: [zone]) }
            if let zone = outcome.goneZone { try fetchedZones(modified: [], deleted: [(zone, .deleted)]) }
            if let zone = outcome.purgedZone { try fetchedZones(modified: [], deleted: [(zone, .purged)]) }
            if outcome.failure != .conflict { failures.append(outcome.failure) }
        }
        for (id, error) in failedDeletes {
            guard id.recordName == CKRecordNameZoneWideShare else {
                failures.append(try adapter.deleteFailed(id: id, error: error))
                continue
            }
            let failure = SyncFailure(error)
            if failure == .itemMissing || failure == .zoneMissing {
                // the share is gone already, so there is nothing left to leave
                try adapter.zoneDeleteConfirmed(id.zoneID)
            } else if failure.isRefusal, !leavingByZone.contains(id.zoneID.zoneName) {
                // Deleting the share record is how CloudKit says a participant leaves. If it will not
                // have that, give the zone up instead, which is how earlier versions left.
                leavingByZone.insert(id.zoneID.zoneName)
                queues[scope]?.queue(OutgoingPlan(zonesToDelete: [id.zoneID]))
            } else {
                failures.append(failure)
            }
        }
        if !missingZones.isEmpty || !missingRecords.isEmpty {
            // This runs inside CKSyncEngine's delegate callback. A plain Task inherits that context, and
            // CKSyncEngine traps when a call made from it calls back into the delegate, as a fetch does.
            Task.detached { [weak self, missingZones, missingRecords] in
                await self?.settleMissing(zones: missingZones, records: missingRecords, scope: scope)
            }
        }
        noteResult(failures: failures, scope: scope)
        // No permission means the zone is no longer ours, so a leave has nothing more to wait for. In a
        // group that is not being left the same records would only be sent and refused again at once:
        // they wait for the retry, or for the fetch that says the group is gone.
        let leaving = adapter.metadata.pendingLeaves ?? []
        let refused = Set(failedSaves.filter { SyncFailure($0.error) == .noPermission }.map(\.record.recordID.zoneID.zoneName))
            .intersection(leaving)
        if failures.isEmpty || !refused.isEmpty {
            try reconcile(givingUpOn: refused)
        } else {
            // What failed still waits. A failure that is not shown as a problem, such as a busy server,
            // would otherwise leave the status at up to date.
            checkOutgoing()
        }
    }

    /// A fetch reports a zone deleted elsewhere or lost by the server, and both are handled there. If the zone
    /// is still known afterwards nothing explains it, so it is treated as lost: the whole group is uploaded
    /// again, never only the records whose save failed. In the same way the fetch deletes a record that was
    /// deleted elsewhere, and one that is still here afterwards is sent as new. If the fetch fails, the changes
    /// stay dirty and the next attempt asks again.
    private func settleMissing(zones: Set<CKRecordZone.ID>, records: [CKRecord.ID], scope: DatabaseScope) async {
        guard let queue = queues[scope], (try? await queue.fetchChanges()) != nil else { return }
        var needsSend = false
        for zone in zones where adapter.metadata.isKnown(zoneName: zone.zoneName) {
            needsSend = (try? zoneGone(zone, reason: .lost)) == true || needsSend
        }
        if needsSend { try? reconcile() }
        if let new = try? adapter.sendAsNew(records), !new.isEmpty { queues[scope]?.queue(saves: new) }
        // one that was deleted elsewhere no longer waits to be sent
        if !records.isEmpty { checkOutgoing() }
    }

    private func noteResult(failures: [SyncFailure], scope: DatabaseScope) {
        let source = SyncStatusMachine.Source(scope: scope, isSending: true)
        if let worst = failures.first(where: { $0.status != nil }) ?? failures.first {
            failed(worst, source: source)
        } else {
            succeeded(source)
            // changes are going out, so whatever still waits has not been kept waiting
            restartWaitingGrace()
        }
    }

    private func failed(_ failure: SyncFailure, source: SyncStatusMachine.Source) {
        updateStatus { $0.failed(failure, source: source) }
        failing.insert(source)
        retry?.failed(failure)
    }

    /// Clears what a source showed. The waiting times start over once nothing is failing any more.
    private func succeeded(_ source: SyncStatusMachine.Source) {
        updateStatus { $0.succeeded(source: source) }
        failing.remove(source)
        if failing.isEmpty { retry?.succeeded() }
    }

    func fetchSucceeded(scope: DatabaseScope) {
        succeeded(SyncStatusMachine.Source(scope: scope, isSending: false))
        onFetchSucceeded?(scope)
    }

    func fetchFailed(_ error: any Error, scope: DatabaseScope) {
        failed(SyncFailure(error), source: SyncStatusMachine.Source(scope: scope, isSending: false))
    }

    // MARK: Account

    func accountChanged(_ change: SyncAccountChange) throws {
        switch change {
        case .signedIn(let user):
            try begin(user: user)
            updateStatus { $0.clearProblems() }
        case .signedOut:
            end()
            updateStatus { $0.failed(.noAccount, source: .init(scope: .privateDatabase, isSending: false)) }
        case .switched(let user):
            userRecordName = user
            // Both engines report the switch. A second reset would cut loose the new account's groups
            // that the first engine has fetched in the meantime.
            if adapter.metadata.userRecordName != user {
                try adapter.resetForNewAccount(userRecordName: user)
                onAccountChanged?()
            }
            try adoptIdentity()
            updateStatus { $0.clearProblems() }
        }
        // what waited under another account has been cut loose, so it is no longer waiting
        checkOutgoing()
    }
}
