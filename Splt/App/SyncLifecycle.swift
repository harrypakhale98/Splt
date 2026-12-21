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
    @Bindable var router: Router

    @State private var failure: String?
    @State private var asksForNotifications = false
    /// A join link waiting for the person to say yes. Anyone can send one, so nothing is joined, and
    /// no name is taken from it, until they do.
    @State private var confirmingJoin: JoinInvite?

    func body(content: Content) -> some View {
        content
            .environment(\.groupSharing, SyncGroupSharing())
            .task {
                let runtime = SyncRuntime.shared
                runtime.onGroupJoined = { group in
                    router.open(.group(group.rawValue))
                    if let claim = runtime.takeClaim(for: group) {
                        // the invite was for someone added by name: ask first, notifications after
                        switch claim {
                        case .person(let person): router.joinClaim = JoinClaim(group: group, person: person)
                        case .askWho: router.joinClaim = JoinClaim(group: group, person: nil)
                        }
                    } else if NotificationAsk.shouldAsk() {
                        // joining is when changes from other people start to arrive
                        asksForNotifications = true
                    }
                }
                runtime.onInvitationFailed = { failure = $0 }
                if let services {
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
                confirmingJoin = invite
            }
            .confirmationDialog("Join This Group?", isPresented: confirmingJoinBinding, titleVisibility: .visible,
                                presenting: confirmingJoin) { invite in
                Button("Join Group") { join(invite) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Only join groups from people you know. They'll see your iCloud name, and the group's expenses will appear in Splt.")
            }
            .sheet(item: joinClaimBinding, onDismiss: {
                if NotificationAsk.shouldAsk() { asksForNotifications = true }
            }) { claim in
                if let services {
                    JoinGroupSheet(claim: claim, services: services)
                }
            }
            .notificationAsk(isPresented: notificationAskBinding)
            .alert("Couldn't Join Group", isPresented: failureBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }

    private var confirmingJoinBinding: Binding<Bool> {
        Binding(get: { confirmingJoin != nil && !router.isTourUp }, set: { if !$0 { confirmingJoin = nil } })
    }

    private func join(_ invite: JoinInvite) {
        confirmingJoin = nil
        // someone who never chose a name joins with the one the group already knows them by, so
        // "Hana joined Lisbon Trip" says Hana from the first moment, on every device
        if let name = invite.name, let services {
            try? AccountProfile.shared.takeInvitedName(name, people: services.people)
        }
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
        router.joinClaim = JoinClaim(group: trip.id, person: everyone ? nil : hana.id)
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

    // Nothing can show over the welcome tour's cover, so these wait until it has closed.

    private var joinClaimBinding: Binding<JoinClaim?> {
        Binding(get: { router.isTourUp ? nil : router.joinClaim }, set: { router.joinClaim = $0 })
    }

    private var notificationAskBinding: Binding<Bool> {
        Binding(get: { asksForNotifications && !router.isTourUp }, set: { asksForNotifications = $0 })
    }

    private var failureBinding: Binding<Bool> {
        Binding(get: { failure != nil && !router.isTourUp }, set: { if !$0 { failure = nil } })
    }
}
