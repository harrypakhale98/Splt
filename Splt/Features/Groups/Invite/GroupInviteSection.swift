import SpltCore
import SwiftUI

/// The Invite section of group settings. Invite People opens the invite sheet, for the owner and for
/// anyone who joined. The owner of a group that is shared also gets Manage Access, the system sheet for
/// who can join, removing people and stopping sharing. With iCloud off there is nothing to tap, only why.
struct GroupInviteSection: View {
    enum Row: Hashable {
        case invite
        case manageAccess
    }

    /// Whether iCloud can send an invite now (`GroupInvites.canSend`).
    let canInvite: Bool
    let isSharedByMe: Bool
    /// Manage Access is on its way (`ManageAccess.isPreparing`).
    let isPreparingAccess: Bool
    let invite: () -> Void
    let manageAccess: () -> Void

    private let runtime = SyncRuntime.shared

    init(
        canInvite: Bool, isSharedByMe: Bool, isPreparingAccess: Bool,
        invite: @escaping () -> Void, manageAccess: @escaping () -> Void
    ) {
        self.canInvite = canInvite
        self.isSharedByMe = isSharedByMe
        self.isPreparingAccess = isPreparingAccess
        self.invite = invite
        self.manageAccess = manageAccess
    }

    var body: some View {
        let rows = Self.rows(canInvite: canInvite, isSharedByMe: isSharedByMe)
        Section {
            if !rows.isEmpty {
                RaisedRows {
                    if rows.contains(.invite) {
                        Button("Invite People", systemImage: "paperplane", action: invite)
                            // Manage Access is on its way: two sheets can't open at once
                            .disabled(isPreparingAccess)
                            .accessibilityIdentifier("invite.people")
                    }
                    if rows.contains(.manageAccess) {
                        Button(action: manageAccess) {
                            HStack {
                                Label("Manage Access", systemImage: "person.badge.key")
                                if isPreparingAccess {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(isPreparingAccess)
                        .accessibilityIdentifier("invite.manageAccess")
                    }
                }
            }
        } header: {
            SectionHeader("Invite")
                .padding(.horizontal, Depth.pageMargin + 4)
        } footer: {
            if let footer = Self.footer(for: runtime.status, canInvite: canInvite, isSharedByMe: isSharedByMe) {
                Text(footer)
                    .sectionFooterStyle()
                    .padding(.horizontal, Depth.pageMargin + 4)
            }
        }
        .raisedSection()
    }

    /// What the section offers. Someone who joined invites people like the owner does, but only the owner
    /// can change who may join, and only once there is a share to change.
    static func rows(canInvite: Bool, isSharedByMe: Bool) -> [Row] {
        guard canInvite else { return [] }
        return isSharedByMe ? [.invite, .manageAccess] : [.invite]
    }

    /// Why nobody can be invited, in words that fit the reason: only an iCloud that is really off is asked
    /// to be turned on. While people can be, what Manage Access does, for the owner who has it.
    static func footer(for status: SyncStatus, canInvite: Bool, isSharedByMe: Bool) -> String? {
        if canInvite {
            return isSharedByMe
                ? String(localized: "Use Manage Access to choose who can join, remove people or stop sharing. Letting only invited people join removes everyone who joined with a link.")
                : nil
        }
        switch status {
        case .idle, .idleWithLocalGroups, .syncing, .waitingToSend:
            return nil
        case .noAccount:
            return String(localized: "Sign in to iCloud in the Settings app to invite people.")
        case .offline:
            return String(localized: "You're offline. You can invite people when you're back online.")
        case .restricted:
            return String(localized: "iCloud is restricted on this iPhone, so people can't be invited.")
        case .error:
            return String(localized: "iCloud sync needs attention, so people can't be invited now. Account says what to do.")
        case .unavailable:
            // checking the account at launch, or a build that can't sync: what Account says about it
            return status.detail
        }
    }
}

#Preview {
    Form {
        GroupInviteSection(
            canInvite: true, isSharedByMe: true, isPreparingAccess: false, invite: {}, manageAccess: {}
        )
    }
}
