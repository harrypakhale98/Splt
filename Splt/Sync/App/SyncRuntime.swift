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
    /// Called when accepting an invitation failed, with text fit for an alert. `keptInvitation` says
    /// whether it can be tried again.
    @ObservationIgnored var onInvitationFailed: (@MainActor (String) -> Void)?
    /// Called when an invite link the person opened has been read from iCloud, with the group's name and
    /// who shared it. Nothing is joined until the person says yes and it is handed to `receive`.
    @ObservationIgnored var onInvitationRead: (@MainActor (ShareInvitation) -> Void)?
    /// An invite link to read. A quiet one is the kept invite being looked at again by itself: when it
    /// still cannot be read the person is not told a second time.
    private struct OpenedLink {
        let id = UUID()
        let invitation: ShareInvitation
        let isQuiet: Bool
    }

    /// Invite links waiting to be read.
    @ObservationIgnored private var opened: [OpenedLink] = []
    /// The links being read from iCloud right now, or about to be, each with the opening it is read for. An
    /// answer only counts for that opening: a link opened again meanwhile is asked about once, and one that
    /// was let go not at all.
    @ObservationIgnored private var reading: [URL: OpenedLink] = [:]
    /// The links being joined right now.
    @ObservationIgnored private var joining: Set<URL> = []
    /// Links that were read and are waiting for the person's answer, so joining does not read them twice.
    @ObservationIgnored private var readLinks: [URL: ShareInvitation] = [:]
    @ObservationIgnored private let kept: KeptInvitationStore
    /// The reply codes in the links this phone gave out.
    @ObservationIgnored private let replies: BalanceReplyStore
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
        keptInvitations: KeptInvitationStore = KeptInvitationStore(),
        replies: BalanceReplyStore = BalanceReplyStore(),
        makeEngine: (@MainActor (DataServices) -> any SyncEngine)? = nil
    ) {
        self.liveServices = liveServices
        self.leftGroups = leftGroups
        self.kept = keptInvitations
        self.replies = replies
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
        // an invite kept from an earlier launch is read again now, and the person is asked if it can be
        resumeKeptInvitation()
    }

    private func automaticEngine(services: DataServices) -> any SyncEngine {
        let notifier = notifier
        return AutomaticSyncEngine(probe: CloudKitAccountProbe()) { [weak self] identifier in
            let engine = CloudKitSyncEngine(containerIdentifier: identifier, services: services, notifier: notifier)
            engine.onMembership = { self?.groupArrived($0) }
            engine.onJoinedAsKnownMember = { self?.noteJoinedAsThemselves(in: $0) }
            engine.onAccountChanged = { self?.accountChanged() }
            engine.onLinkEnded = { self?.linkEnded(in: $0) }
            // The name they joined as is theirs now, so it is the name they chose on this device too. Until
            // then it counted as never chosen: they were asked for one, and the next name could replace it.
            engine.onNameTaken = { try? AccountProfile.shared.takeInvitedName($0, people: services.people) }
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

    /// Joins. Called by the scene delegate with an invitation the person accepted in the system's own
    /// question, and with one they said yes to in Splt's. Invitations that arrive before launch finished
    /// are kept until sync starts.
    func receive(_ invitation: ShareInvitation) {
        waiting.append(invitation)
        retriesLeft = invitationRetryLimit
        guard isRunning else { return }
        Task { await answerWaiting() }
    }

    /// The person opened a join link. It is read from iCloud and handed to `onInvitationRead`, so they
    /// can be asked with the group's name and who shared it. Nothing is joined here.
    func open(_ invitation: ShareInvitation) {
        look(at: invitation, quietly: false)
    }

    private func look(at invitation: ShareInvitation, quietly: Bool) {
        guard let url = invitation.shareURL else { return }
        // the same link opened twice is asked about once, for the latest opening
        opened.removeAll { $0.invitation.shareURL == url }
        opened.append(OpenedLink(invitation: invitation, isQuiet: quietly))
        reading[url] = nil
        retriesLeft = invitationRetryLimit
        guard isRunning else { return }
        Task { await answerWaiting() }
    }

    /// The person said no to an invite they were asked about, so it is not kept or asked about again.
    func decline(_ url: URL) {
        settled(url)
    }

    /// The invite behind a link was joined or turned down, so nothing about it is kept.
    private func settled(_ url: URL) {
        readLinks[url] = nil
        reading[url] = nil
        if kept.invitation?.shareURL == url { kept.clear() }
    }

    // MARK: An invite to try again

    /// The invite that could not be read or joined, for a reason that can pass, if there is one.
    var keptInvitation: ShareInvitation? {
        kept.invitation.map { ShareInvitation(shareURL: $0.shareURL, claim: $0.claim) }
    }

    /// The person asked to try the kept invite again. It is read and they are asked, as when they opened it.
    func tryKeptInvitation() {
        guard let invitation = keptInvitation else { return }
        open(invitation)
    }

    /// Looks at the kept invite again at launch and when the app comes back to the front, which is where
    /// someone returns from signing in to iCloud. When it can be read the person is asked whether to join.
    /// When it still cannot, nothing is said: they were told already.
    func resumeKeptInvitation() {
        guard let invitation = keptInvitation, let url = invitation.shareURL, readLinks[url] == nil,
              reading[url] == nil, !joining.contains(url),
              !opened.contains(where: { $0.invitation.shareURL == url }),
              !waiting.contains(where: { $0.link == url }) else { return }
        look(at: invitation, quietly: true)
    }

    /// Someone else signed in to iCloud. The kept invite was sent to whoever used this phone before, so
    /// it is not offered to them, and what was read under the other account is read again if it is needed.
    /// A link opened a moment ago is not lost: whoever opened it is holding the phone.
    func accountChanged() {
        kept.clear()
        readLinks = [:]
        opened.removeAll(where: \.isQuiet)
        reading = reading.filter { !$0.value.isQuiet }
    }

    /// True when the same invite may go through later, so it is worth keeping: iCloud could not be reached,
    /// nobody is signed in, or sync is still starting. An invite that is no longer valid, a group that is
    /// gone and a build that cannot sync will not get better by waiting. Nor is an invite kept when it
    /// failed for a reason this version does not know: nothing says it would ever pass.
    static func mayWorkLater(_ error: any Error) -> Bool {
        if let known = error as? SyncError { return known == .notReady || known == .noAccount }
        switch SyncFailure(error) {
        case .offline, .transient, .noAccount, .quotaExceeded: return true
        case .conflict, .zoneMissing, .itemMissing, .restricted, .noPermission, .other: return false
        }
    }

    /// An invite could not be read or joined. It is kept when it may work later. `byItself` when the app
    /// looked at the kept invite again without being asked. The person is told why unless `quietly`.
    private func failed(_ invitation: ShareInvitation, _ error: any Error, byItself: Bool = false, quietly: Bool = false) {
        if let url = invitation.link {
            readLinks[url] = nil
            if Self.mayWorkLater(error) {
                kept.keep(KeptInvitation(shareURL: url, claim: invitation.claim), byItself: byItself)
            } else if kept.invitation?.shareURL == url {
                kept.clear()
            }
        }
        if !quietly { onInvitationFailed?(SyncFailure.message(for: error)) }
    }

    /// Answers the invitations that can be answered now, and reads the links that can be read. One that
    /// sync is not ready for goes back in the queue and is tried again shortly: at a cold launch the
    /// account is still being checked. After about a minute of that it is given up and the person is told.
    private func answerWaiting() async {
        let invitations = waiting
        waiting = []
        joining.formUnion(invitations.compactMap(\.link))
        for invitation in invitations {
            await accept(invitation)
            if let url = invitation.link { joining.remove(url) }
        }
        let links = opened
        opened = []
        // noted before the first is read, since the others wait for it here where nothing else sees them
        for link in links {
            if let url = link.invitation.shareURL { reading[url] = link }
        }
        for link in links {
            await read(link)
        }
        guard !waiting.isEmpty || !opened.isEmpty, retry == nil else { return }
        guard retriesLeft > 0 else {
            // sync never became ready, so say so instead of trying for ever. It is not tried again behind
            // the person's back: an invite with a link is kept for them to try.
            let givenUp = waiting.map { ($0, false) } + opened.map { ($0.invitation, $0.isQuiet) }
            waiting = []
            opened = []
            var tells = false
            for (invitation, isQuiet) in givenUp {
                failed(invitation, SyncError.notReady, byItself: isQuiet, quietly: true)
                tells = tells || !isQuiet
            }
            if tells { onInvitationFailed?(SyncFailure.message(for: SyncError.notReady)) }
            return
        }
        retriesLeft -= 1
        retry = Task { [weak self, invitationRetry] in
            try? await Task.sleep(for: invitationRetry)
            self?.retry = nil
            await self?.answerWaiting()
        }
    }

    private func read(_ link: OpenedLink) async {
        guard let url = link.invitation.shareURL, reading[url]?.id == link.id else { return }
        let answer: Result<ShareInvitation, any Error>
        do {
            answer = .success(try await engine.invitation(for: url, claim: link.invitation.claim))
        } catch {
            answer = .failure(error)
        }
        guard reading[url]?.id == link.id else { return }
        reading[url] = nil
        switch answer {
        case .success(let found):
            readLinks[url] = found
            onInvitationRead?(found)
        case .failure(SyncError.notReady):
            opened.append(link)
        case .failure(let error):
            failed(link.invitation, error, byItself: link.isQuiet, quietly: link.isQuiet)
        }
    }

    private func accept(_ invitation: ShareInvitation) async {
        do {
            var answered = invitation
            if invitation.metadata == nil, let url = invitation.shareURL {
                // a link from Splt's invite page: read it the way the system reads a tapped one, unless
                // it was read already to ask the person about it
                if let found = readLinks[url] {
                    answered = found
                } else {
                    answered = try await engine.invitation(for: url, claim: invitation.claim)
                }
            }
            let joining = answered.metadata.flatMap { GroupID(uuidString: $0.share.recordID.zoneID.zoneName) }
            // what an earlier invitation to this group found says nothing about this one
            if let joining { joinedAsThemselves.remove(joining) }
            try await engine.accept(answered)
            if let url = invitation.link { settled(url) }
            if let metadata = answered.metadata, let group = joining {
                accepted(answered.claim, in: group, asOwner: metadata.participantRole == .owner)
            }
        } catch SyncError.notReady {
            waiting.append(invitation)
        } catch {
            failed(invitation, error)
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
               !services.canBeTakenOver(person, in: group, by: try? services.people.me()) {
                return nil
            }
            return claim
        case .askWho:
            return wasListed ? nil : claim
        }
    }

    /// The links given out for a group have stopped working, or someone was taken out of it. What is sent
    /// back from one made before that is not added any more.
    func linkEnded(in group: GroupID) {
        replies.close(group)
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
