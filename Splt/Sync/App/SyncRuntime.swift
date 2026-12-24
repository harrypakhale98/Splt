import CloudKit
import Foundation
import Observation
import SpltCore

/// The one place the app talks to sync. The app creates it at launch with the data services, and
/// the app and scene delegates reach it for push notifications and share invitations.
@MainActor
@Observable
final class SyncRuntime {
    static let shared = SyncRuntime()

    /// The engine to hand to Settings and the sharing UI. A no-op engine until `configure` runs.
    private(set) var engine: any SyncEngine = NoOpSyncEngine()
    /// Called after an invitation was accepted, with the group that arrived.
    @ObservationIgnored var onGroupJoined: (@MainActor (GroupID) -> Void)?
    /// Called when accepting an invitation failed, with text fit for an alert.
    @ObservationIgnored var onInvitationFailed: (@MainActor (String) -> Void)?
    @ObservationIgnored private let notifier = RemoteChangeNotifier()
    @ObservationIgnored private var waiting: [ShareInvitation] = []
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private let liveServices: @MainActor () -> DataServices?
    @ObservationIgnored private let leftGroups: LeftGroupsStore
    @ObservationIgnored private let invitationRetry: Duration
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private let invitationRetryLimit: Int
    @ObservationIgnored private var retriesLeft = 0
    /// Groups joined on this device that have not arrived yet, and when each was joined. One that
    /// arrives soon is opened. Later the person is doing something else and would be pulled out of it.
    @ObservationIgnored private var awaitingArrival: [GroupID: ContinuousClock.Instant] = [:]
    @ObservationIgnored private let arrivalWindow: Duration
    @ObservationIgnored private let makeEngine: (@MainActor (DataServices) -> any SyncEngine)?
    /// Who each joined group's invite was made for, until the group's screen asks.
    @ObservationIgnored private var claims: [GroupID: JoinAs] = [:]
    /// Groups joined from an invite that already listed this person, so there is nobody for them to become.
    @ObservationIgnored private var joinedAsThemselves: Set<GroupID> = []

    /// `makeEngine` replaces the engine that `start` builds, for tests.
    init(
        liveServices: @escaping @MainActor () -> DataServices? = { IntentServices.shared.live() },
        leftGroups: LeftGroupsStore = LeftGroupsStore(),
        invitationRetry: Duration = .seconds(2),
        invitationRetryLimit: Int = 30,
        arrivalWindow: Duration = .seconds(60),
        makeEngine: (@MainActor (DataServices) -> any SyncEngine)? = nil
    ) {
        self.liveServices = liveServices
        self.leftGroups = leftGroups
        self.invitationRetry = invitationRetry
        self.invitationRetryLimit = invitationRetryLimit
        self.arrivalWindow = arrivalWindow
        self.makeEngine = makeEngine
    }

    var status: SyncStatus { engine.status }

    /// True while sync is on and has not yet fetched what iCloud holds. A backup restored now can add
    /// copies of groups that are still on their way.
    var isFetchingForTheFirstTime: Bool {
        switch engine.status {
        case .unavailable(.starting): true
        case .idle, .idleWithLocalGroups, .syncing, .waitingToSend, .offline, .error: !engine.hasFetchedOnce
        case .noAccount, .restricted, .unavailable: false
        }
    }

    /// Builds the engine for these services and starts it. Safe to call once per launch.
    func start(services: DataServices) async {
        guard !isRunning else { return }
        isRunning = true
        let started = makeEngine?(services) ?? automaticEngine(services: services)
        engine = started
        await started.start()
        retriesLeft = invitationRetryLimit
        await answerWaiting()
    }

    private func automaticEngine(services: DataServices) -> any SyncEngine {
        let notifier = notifier
        return AutomaticSyncEngine(probe: CloudKitAccountProbe()) { [weak self] identifier in
            let engine = CloudKitSyncEngine(containerIdentifier: identifier, services: services, notifier: notifier)
            engine.onMembership = { self?.groupArrived($0) }
            engine.onJoinedAsKnownMember = { self?.noteJoinedAsThemselves(in: $0) }
            return engine
        }
    }

    /// Replaces the engine, for previews and tests.
    func use(_ engine: any SyncEngine) {
        self.engine = engine
    }

    func requestNotificationAuthorization() async -> Bool {
        await notifier.requestAuthorization()
    }

    // MARK: Invitations

    /// Called by the scene delegate. Invitations that arrive before launch finished are kept until sync starts.
    func receive(_ invitation: ShareInvitation) {
        waiting.append(invitation)
        retriesLeft = invitationRetryLimit
        guard isRunning else { return }
        Task { await answerWaiting() }
    }

    /// Answers the invitations that can be answered now. One that sync is not ready for goes back in the
    /// queue and is tried again shortly: at a cold launch the account is still being checked. After
    /// about a minute of that it is given up and the person is told.
    private func answerWaiting() async {
        let invitations = waiting
        waiting = []
        for invitation in invitations {
            await accept(invitation)
        }
        guard !waiting.isEmpty, retry == nil else { return }
        guard retriesLeft > 0 else {
            // sync never became ready, so say so instead of trying for ever
            waiting = []
            onInvitationFailed?(SyncFailure.message(for: SyncError.notReady))
            return
        }
        retriesLeft -= 1
        retry = Task { [weak self, invitationRetry] in
            try? await Task.sleep(for: invitationRetry)
            self?.retry = nil
            await self?.answerWaiting()
        }
    }

    private func accept(_ invitation: ShareInvitation) async {
        do {
            var answered = invitation
            if invitation.metadata == nil, let url = invitation.shareURL {
                // a link from Splt's invite page: read it the way the system reads a tapped one
                answered = ShareInvitation(metadata: try await engine.shareMetadata(for: url), claim: invitation.claim)
            }
            let joining = answered.metadata.flatMap { GroupID(uuidString: $0.share.recordID.zoneID.zoneName) }
            // what an earlier invitation to this group found says nothing about this one
            if let joining { joinedAsThemselves.remove(joining) }
            try await engine.accept(answered)
            if let metadata = answered.metadata, let group = joining {
                accepted(answered.claim, in: group, asOwner: metadata.participantRole == .owner)
            }
        } catch SyncError.notReady {
            waiting.append(invitation)
        } catch {
            onInvitationFailed?(SyncFailure.message(for: error))
        }
    }

    /// An invitation to `group` went through. Who it was for is kept until the group's screen asks,
    /// and the group is opened. The person who shared the group opening their own link has nobody to
    /// become, so nothing is kept for them.
    func accepted(_ claim: JoinAs?, in group: GroupID, asOwner: Bool) {
        if let claim, !asOwner { claims[group] = claim }
        groupJoined(group)
    }

    /// Who a group's invite was for, once. The group's screen asks right after joining.
    ///
    /// Nil when there is nobody for the person joining to become. An invite made for someone already on
    /// Splt is for them as they are: taking over a name is only for people added by name. And someone
    /// a group lists because somebody else added them was added as themselves, so neither its group
    /// chat link nor a plain iCloud link ever asks them which of the people added by name they are,
    /// however often they open it. Someone on the list by their own join is asked each time, as they
    /// may not have answered yet. Whether anyone is left to pick is for `JoinClaim.asking`.
    func takeClaim(for group: GroupID) -> JoinAs? {
        let wasListed = joinedAsThemselves.remove(group) != nil
        guard let claim = claims.removeValue(forKey: group) else { return nil }
        switch claim {
        case .person(let id):
            // someone on Splt already, which a name another iCloud user joined as is too, whatever its kind says
            if let services = liveServices(), let person = try? services.people.person(id: id),
               !person.canBeTakenOver(by: try? services.people.me()) {
                return nil
            }
            return claim
        case .askWho:
            return wasListed ? nil : claim
        }
    }

    /// The group an accepted invitation was for already listed this person when it arrived.
    func noteJoinedAsThemselves(in group: GroupID) {
        joinedAsThemselves.insert(group)
    }

    /// Notes who an invite was for, as if it had just been accepted. For tests.
    func noteClaim(_ claim: JoinAs, in group: GroupID) {
        claims[group] = claim
    }

    /// A group you left and were invited back to belongs in your list again. It is opened once it is
    /// on this device, which after a slow fetch is a little later.
    func groupJoined(_ group: GroupID) {
        leftGroups.remove(group)
        if let services = liveServices(), (try? services.groups.group(id: group)) == nil {
            awaitingArrival[group] = .now
            return
        }
        onGroupJoined?(group)
    }

    /// Changes arrived for a shared group you are a member of, so it is not one you left. You may have
    /// joined it again on another device, or its first fetch failed after the invitation was accepted.
    func groupArrived(_ group: GroupID) {
        if leftGroups.contains(group) { leftGroups.remove(group) }
        if let joined = awaitingArrival.removeValue(forKey: group), .now - joined <= arrivalWindow {
            onGroupJoined?(group)
        }
    }

    // MARK: Catching up

    /// Fetches what changed elsewhere, for work that is wrong when it starts from old data, such as adding a
    /// recurring expense that another phone has deleted. Returns once the fetch has ended. Without an answer
    /// it returns after `limit`, so with no network the work is only a little later.
    func catchUp(within limit: Duration = .seconds(5)) async {
        let deadline = ContinuousClock.now + limit
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        // On its own, so leaving early never cuts a fetch short: that would show as a sync problem.
        Task {
            while ContinuousClock.now < deadline {
                // at a cold launch the account is still being checked, and there is nothing to ask yet
                if isRunning, engine.status != .unavailable(.starting) {
                    do {
                        try await engine.fetchChanges()
                        break
                    } catch SyncError.notReady {
                        // the engine is still starting
                    } catch {
                        break
                    }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            end.finish()
        }
        let timeout = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            end.finish()
        }
        for await _ in ended {}
        timeout.cancel()
    }

    // MARK: Push

    /// Called when a silent push arrives. Returns true if it was a CloudKit change notification.
    func handleRemoteNotification(_ userInfo: [AnyHashable: Any]) async -> Bool {
        guard CKNotification(fromRemoteNotificationDictionary: userInfo) != nil else { return false }
        // a push can launch the app in the background, where no screen ever starts sync
        if !isRunning, let services = liveServices() { await start(services: services) }
        try? await engine.fetchChanges()
        return true
    }
}
