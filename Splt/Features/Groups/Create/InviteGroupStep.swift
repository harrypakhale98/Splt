import SpltCore
import SwiftUI

/// The step after Create that offers to invite the people who don't have the new group yet. There is
/// one only when someone is waiting and iCloud can send the invite; otherwise Create goes straight into
/// the group.
struct InviteStep: Hashable {
    let groupID: GroupID
    /// The group's members in order. Nothing on the step adds or removes anyone, so they are read once.
    let members: [Person]

    /// Nil when Create should go straight into the group: iCloud is off, so there is nothing to send, or
    /// nobody is waiting for the group.
    @MainActor
    init?(groupID: GroupID, services: DataServices, canInvite: Bool) {
        guard canInvite,
              let group = try? services.groups.group(id: groupID),
              let members = try? services.people.people(ids: group.memberIDs),
              !services.memberStatus.waiting(among: members, in: groupID).isEmpty
        else { return nil }
        self.groupID = groupID
        self.members = members
    }

    /// Everyone still waiting, in member order. Asked each time, so a share iCloud reads meanwhile shows.
    @MainActor
    func waiting(in status: MemberStatusStore) -> [Person] {
        status.waiting(among: members, in: groupID)
    }

    /// The step's one button: Invite and the first name when one person is waiting, Invite People for
    /// more, and none once nobody is.
    static func primary(for waiting: [Person]) -> (title: String, invitee: Invitee)? {
        switch waiting.count {
        case 0: nil
        case 1: (String(localized: "Invite \(ReminderMessage.firstName(waiting[0].name))"), .person(waiting[0]))
        default: (String(localized: "Invite People"), .everyone)
        }
    }
}

/// "Invite Your Group", in the New Group sheet right after Create. The group is already saved, so Done
/// and swiping the sheet away both open it.
struct InviteGroupStepView: View {
    let step: InviteStep
    let services: DataServices
    let onDone: () -> Void

    @State private var inviteRequest: InviteRequest?

    var body: some View {
        let status = services.memberStatus
        let waiting = step.waiting(in: status)
        Form {
            // everyone may get the group while this shows, and then there is nobody left to list
            if !waiting.isEmpty {
                Section {
                    RaisedRows {
                        ForEach(waiting) { person in
                            MemberStatusRow(
                                person: person,
                                name: person.name,
                                memberIDs: step.members.map(\.id),
                                status: status.status(of: person, in: step.groupID),
                                // one person waiting is invited by the button below, so their row only says who
                                invite: waiting.count > 1 ? { invite(.person(person)) } : nil
                            )
                        }
                    }
                } footer: {
                    Text("You can also invite from Group Settings.")
                        .sectionFooterStyle()
                        .padding(.horizontal, Depth.pageMargin + 4)
                }
                .raisedSection()
            }
        }
        .paperBackground()
        // the footer fades under Invite People rather than meeting a hard edge
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .navigationTitle("Invite Your Group")
        .navigationBarTitleDisplayMode(.inline)
        // the group is made, so there is no going back to the form
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: onDone)
                    .accessibilityIdentifier("inviteStep.done")
            }
        }
        .safeAreaBar(edge: .bottom) {
            if let primary = InviteStep.primary(for: waiting) {
                Button(primary.title) { invite(primary.invitee) }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.horizontal, Depth.pageMargin + 4)
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("inviteStep.everyone")
            }
        }
        .inviteSheet($inviteRequest, services: services)
    }

    private func invite(_ invitee: Invitee) {
        inviteRequest = InviteRequest(groupID: step.groupID, invitee: invitee)
    }
}
