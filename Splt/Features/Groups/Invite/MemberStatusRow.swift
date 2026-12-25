import SpltCore
import SwiftUI

/// A group member, with what this phone knows about whether they have the group (`MemberStatus`), and
/// for someone still waiting, Invite. Group Settings and the step after Create show members this one way.
/// VoiceOver reads the row as one element: the name, the status, then Invite.
struct MemberStatusRow: View {
    let person: Person
    /// "You" on your own row, the person's name on any other.
    let name: String
    /// The group's members in order, so the disc keeps the color it has everywhere in the group.
    let memberIDs: [PersonID]
    let status: MemberStatus
    /// Opens this person's invite. Shown only while they are waiting; nil never shows it.
    var invite: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let invite, status.isWaiting {
            Button(action: invite) {
                if typeSize.isAccessibilitySize {
                    // Invite goes under the status, so the name keeps the row's width instead of
                    // breaking word by word
                    label(inviteBelow: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                } else {
                    HStack {
                        label(inviteBelow: false)
                        Spacer()
                        inviteCue
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint("Shows an invite made for \(person.name)")
            .accessibilityIdentifier("member.invite")
        } else {
            label(inviteBelow: false)
                .accessibilityElement(children: .combine)
        }
    }

    private var inviteCue: some View {
        HStack {
            Text("Invite")
                .foregroundStyle(Ink.secondary)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Ink.tertiary)
                .accessibilityHidden(true)
        }
    }

    /// The disc, then the name and the status. VoiceOver reads them in that order, then Invite, either way.
    private func label(inviteBelow: Bool) -> some View {
        HStack(spacing: 12) {
            // the name follows, so the disc would only repeat it
            AvatarView(person: person, members: memberIDs, size: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(name)
                    .foregroundStyle(Ink.text)
                statusLine
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
                if inviteBelow {
                    inviteCue
                        .padding(.top, 2)
                }
            }
        }
    }

    /// Nothing for someone who has the group, or where this phone can't tell.
    @ViewBuilder
    private var statusLine: some View {
        switch status {
        case .notOnSplt:
            Text("Added by name")
        case .notJoinedYet:
            Text("Hasn't joined yet", comment: "Member status: this person uses Splt but hasn't accepted this group yet.")
        case .joined, .unknown:
            EmptyView()
        }
    }
}

enum GroupInvites {
    /// Invites go through iCloud, so without it there is nothing to send. The sample trip shows them
    /// anyway, unless `-samplesync` asks for a sync status to look at.
    @MainActor
    static var canSend: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-sampledata"), !arguments.contains("-samplesync") { return true }
        #endif
        return SyncRuntime.shared.status.isConnected
    }

    /// Why nobody can be invited now, or nil while people can be.
    @MainActor
    static var unavailableReason: String? {
        GroupInviteSection.footer(for: SyncRuntime.shared.status, canInvite: canSend, isSharedByMe: false)
    }
}
