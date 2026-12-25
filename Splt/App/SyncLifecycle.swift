import SpltCore
import SwiftUI

extension View {
    /// Starts sync with the app's data, opens groups that arrive through an invitation and
    /// provides the sharing the group screens use.
    func syncLifecycle(services: DataServices?, router: Router) -> some View {
        modifier(SyncLifecycle(services: services, router: router))
    }
}

private struct SyncLifecycle: ViewModifier {
    let services: DataServices?
    let router: Router

    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppLock.self) private var lock: AppLock?
    /// Every question and alert sync raises, one at a time.
    @State private var prompts = SyncPrompts()
    /// What is typed under "What's Your Name?".
    @State private var typedName = ""

    private let takenAway = TakenAwayGroupsStore()

    func body(content: Content) -> some View {
        content
            .environment(\.groupSharing, SyncGroupSharing())
            .task {
                let runtime = SyncRuntime.shared
                runtime.onGroupJoined = { group in
                    router.open(.group(group.rawValue))
                    let invitedAs = runtime.takeClaim(for: group)
                    guard let services else { return }
                    // someone added by name may be the person joining, so that is asked first
                    prompts.joined(
                        claim: invitedAs.flatMap { JoinClaim.asking($0, in: group, services: services) },
                        name: NameQuestion(group: group, services: services)
                    )
                }
                runtime.onInvitationFailed = { prompts.failed($0, canRetry: runtime.keptInvitation != nil) }
                runtime.onInvitationRead = { invitation in
                    guard let url = invitation.shareURL else { return }
                    let person: PersonID? = if case .person(let id)? = invitation.claim { id } else { nil }
                    prompts.ask(
                        JoinInvite(shareURL: url, personID: person),
                        details: JoinDetails(groupName: invitation.groupName, sharedBy: invitation.sharedBy)
                    )
                }
                prompts.takenAway = takenAway.groups
                if let services {
                    prompts.needsName = { NameQuestion.isNeeded(services: services) }
                    try? AccountProfile.shared.applyNameIfNoProfile(to: services.people)
                    await runtime.start(services: services)
                    #if DEBUG
                    showSampleJoin(services: services)
                    showSampleStatus(services: services)
                    if let sample = SampleSyncEngine() { runtime.use(sample) }
                    #endif
                }
            }
            .onChange(of: router.pendingJoin, initial: true) { _, invite in
                guard let invite else { return }
                router.pendingJoin = nil
                // Read from iCloud before asking, so the question names the group and who shared it from
                // the share itself. Nothing is joined until the person says yes.
                SyncRuntime.shared.open(ShareInvitation(shareURL: invite.shareURL, claim: invite.joinAs))
            }
            .onChange(of: scenePhase) { _, phase in
                // back from signing in to iCloud, or online again: an invite that was kept can be asked about
                if phase == .active { SyncRuntime.shared.resumeKeptInvitation() }
            }
            .onChange(of: router.hasBrokenJoin, initial: true) { _, isBroken in
                guard isBroken else { return }
                router.hasBrokenJoin = false
                prompts.failure = String(localized: "This invite link is broken or was cut short. Ask for a new one.")
            }
            .onReceive(NotificationCenter.default.publisher(for: TakenAwayGroupsStore.didChange)) { _ in
                prompts.takenAway = takenAway.groups
            }
            .task(id: due) {
                guard let due else { return }
                while due.waitsForClearScreen, !Task.isCancelled, !PresentedScreens.isClear {
                    try? await Task.sleep(for: .milliseconds(400))
                }
                guard !Task.isCancelled else { return }
                typedName = ""
                prompts.show(due)
            }
            .modifier(JoinPrompts(prompts: prompts, services: services, typedName: $typedName, join: join))
            .modifier(TakenAwayPrompt(prompts: prompts, store: takenAway))
    }

    private var due: SyncPrompts.Prompt? {
        prompts.due(on: SyncPrompts.Screen(
            isTourUp: router.isTourUp, hasUnsavedForm: router.hasUnsavedForm, hasSheet: router.sheet != nil,
            isInFront: scenePhase == .active && lock?.isLocked != true
        ))
    }

    /// No name is taken here. The name an invite was made for becomes yours when you join as that person,
    /// in "Which One Are You?" (`JoinGroupModel.join(as:)`), and not when you pick someone new, cancel,
    /// or the join fails.
    private func join(_ invite: JoinInvite) {
        SyncRuntime.shared.receive(ShareInvitation(shareURL: invite.shareURL, claim: invite.joinAs))
    }

    #if DEBUG
    /// `-sampledata -samplejoin` opens the sample trip as if Hana had just joined from her invite,
    /// to see the "which one are you" sheet without a second iCloud account.
    private func showSampleJoin(services: DataServices) {
        guard ProcessInfo.processInfo.arguments.contains("-samplejoin"),
              let trip = (try? services.groups.groups(includeArchived: false))?.first(where: { $0.name == "Lisbon Trip" }),
              let hana = (try? services.people.people(ids: trip.memberIDs))?.first(where: { $0.isPlaceholder })
        else { return }
        router.open(.group(trip.id.rawValue))
        let everyone = ProcessInfo.processInfo.arguments.contains("-samplejoineveryone")
        prompts.joined(
            claim: JoinClaim(group: trip.id, person: everyone ? nil : hana.id),
            name: NameQuestion(group: trip.id, services: services)
        )
    }

    /// `-sampledata -samplestatus` shows who has the sample groups as the phone that owns them would:
    /// Maya has joined the Lisbon Trip and the other friends haven't, and every other group, including
    /// one made now, has no share yet. Without it, nobody on Splt gets a label, as with iCloud off.
    /// Each friend gets an iCloud user, since only someone a share could recognise is said not to have joined.
    private func showSampleStatus(services: DataServices) {
        guard ProcessInfo.processInfo.arguments.contains("-samplestatus"),
              let trip = (try? services.groups.groups(includeArchived: false))?.first(where: { $0.name == "Lisbon Trip" }),
              let members = try? services.people.people(ids: trip.memberIDs),
              let maya = members.first(where: { $0.name == "Maya Chen" })
        else { return }
        let mayasICloud = "_sampleMaya"
        for friend in members where !friend.isMe && !friend.isPlaceholder {
            try? services.people.claim(friend.id, cloudUserID: friend.id == maya.id ? mayasICloud : "_sample\(friend.avatarSeed)")
        }
        services.memberStatus.publish(
            [trip.id: .shared(accepted: AcceptedParticipants([mayasICloud]), isOwner: true)], unlisted: .notShared
        )
    }
    #endif
}

/// The join confirmation and what follows it: which one you are, your name, then notifications.
private struct JoinPrompts: ViewModifier {
    let prompts: SyncPrompts
    let services: DataServices?
    @Binding var typedName: String
    let join: (JoinInvite) -> Void

    func body(content: Content) -> some View {
        content
            // an alert, since a link asks this over any screen and no button there is the one that asked
            .alert(
                prompts.details(for: prompts.showing?.invite).title,
                isPresented: prompts.isShowing(.confirmJoin), presenting: prompts.showing?.invite
            ) { invite in
                Button("Join Group") { join(invite) }
                Button("Cancel", role: .cancel) { SyncRuntime.shared.decline(invite.shareURL) }
            } message: { invite in
                Text(prompts.details(for: invite).message)
            }
            .alert("Couldn't Join Group", isPresented: prompts.isShowing(.joinFailed)) {
                if prompts.failureCanBeRetried {
                    // the invite was kept: trying again reads it and asks before joining, as opening it did
                    Button("Try Again") { SyncRuntime.shared.tryKeptInvitation() }
                    Button("Not Now", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: {
                Text(prompts.showing?.failure ?? "")
            }
            .sheet(item: claimBinding, onDismiss: prompts.didClose) { claim in
                if let services {
                    JoinGroupSheet(claim: claim, services: services)
                }
            }
            .alert("What's Your Name?", isPresented: prompts.isShowing(.name)) {
                TextField("Your Name", text: $typedName)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                Button("Save", action: saveName)
                    .disabled(typedName.tidied.isEmpty)
                Button("Not Now", role: .cancel) {}
            } message: {
                Text(prompts.showing?.nameQuestion?.message ?? "")
            }
            .notificationAsk(isPresented: prompts.isShowing(.notifications))
    }

    private var claimBinding: Binding<JoinClaim?> {
        // the sheet says itself when it has closed, so nothing is waited for here
        Binding(get: { prompts.showing?.claim }, set: { if $0 == nil { prompts.close() } })
    }

    private func saveName() {
        guard let services else { return }
        // only asked when no name was ever chosen, which is when this takes one
        try? AccountProfile.shared.takeInvitedName(typedName, people: services.people)
    }
}

/// Says a group someone else shared is gone, which this person didn't ask for.
private struct TakenAwayPrompt: ViewModifier {
    let prompts: SyncPrompts
    let store: TakenAwayGroupsStore

    func body(content: Content) -> some View {
        content
            .alert(
                TakenAwayText.title(for: prompts.showing?.takenAwayGroups ?? []),
                isPresented: prompts.isShowing(.takenAway),
                presenting: prompts.showing?.takenAwayGroups
            ) { groups in
                Button("OK", role: .cancel) { store.acknowledge(groups.map(\.id)) }
            } message: { groups in
                Text(TakenAwayText.message(for: groups))
            }
    }
}
