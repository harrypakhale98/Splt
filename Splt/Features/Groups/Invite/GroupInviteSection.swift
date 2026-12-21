import SpltCore
import SwiftUI

/// The Invite section of group settings. With iCloud sync available it opens the system invite
/// sheet. Without it, only the plain link and QR code are offered. The system sheet belongs to
/// the person who shared the group, so someone who joined is only offered the link.
struct GroupInviteSection: View {
    let groupID: GroupID
    let groupName: String
    /// The group's symbol and cover photo, for the picture on the iCloud invite sheet.
    let symbol: String
    var coverFileName: String?
    var isSharedWithMe = false
    /// Sends one link for the group chat, where each person still waiting picks themselves. Nil hides it.
    var inviteEveryone: (() -> Void)?

    private let runtime = SyncRuntime.shared
    @State private var sharing: GroupSharingModel?
    @State private var thumbnail: Data?
    @State private var didShare = false
    @State private var asksForNotifications = false

    var body: some View {
        Section {
            RaisedRows {
                if let inviteEveryone {
                    Button(action: inviteEveryone) {
                        Label("Invite Everyone", systemImage: "person.3")
                    }
                    .accessibilityIdentifier("invite.everyone")
                }
                if runtime.status.isConnected, !isSharedWithMe {
                    Button(action: prepare) {
                        HStack {
                            Label("Invite with iCloud", systemImage: "person.badge.plus")
                            if sharing?.phase == .preparing {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(sharing?.phase == .preparing)
                }
                NavigationLink {
                    InviteGroupView(groupID: groupID, groupName: groupName, isSharedWithMe: isSharedWithMe)
                } label: {
                    Label("Link or QR Code", systemImage: "qrcode")
                }
            }
        } header: {
            SectionHeader("Invite")
                .padding(.horizontal, Depth.pageMargin + 4)
        } footer: {
            if let footer = Self.footer(for: runtime.status, isSharedWithMe: isSharedWithMe) {
                Text(footer)
                    .padding(.horizontal, Depth.pageMargin + 4)
            }
        }
        .raisedSection()
        .sheet(item: preparedBinding, onDismiss: {
            // once the invite sheet is gone, the people invited will start adding things
            if didShare, NotificationAsk.shouldAsk() { asksForNotifications = true }
            didShare = false
        }) { prepared in
            CloudSharingView(
                groupShare: prepared.groupShare, thumbnail: thumbnail, onSaved: { didShare = true }, onStopped: { sharing?.prepared = nil }
            )
            .ignoresSafeArea()
        }
        .notificationAsk(isPresented: $asksForNotifications)
        .alert("Couldn't Invite", isPresented: failureBinding) {
            Button("OK", role: .cancel) { sharing?.dismissError() }
        } message: {
            Text(failureMessage)
        }
    }

    /// Why Invite with iCloud is missing, in words that fit the reason. Only an iCloud that is really
    /// off is asked to be turned on. Nil when there is nothing to explain.
    static func footer(for status: SyncStatus, isSharedWithMe: Bool) -> String? {
        let linkOnly = String(localized: "A link only opens the group on a device that already has it.")
        switch status {
        case .idle, .syncing:
            return isSharedWithMe ? String(localized: "Only the person who shared this group can invite people with iCloud.") : nil
        case .noAccount:
            return String(localized: "Sign in to iCloud in the Settings app to invite people.") + " " + linkOnly
        case .offline:
            return String(localized: "You're offline. Invite with iCloud comes back when you're online.") + " " + linkOnly
        case .restricted:
            return String(localized: "iCloud is restricted on this device, so people can't be invited with it.") + " " + linkOnly
        case .error:
            return String(localized: "iCloud sync needs attention, so people can't be invited with it now. Account says what to do.") + " " + linkOnly
        case .unavailable:
            // checking the account at launch, or a build that can't sync: what Account says about it
            return status.detail + " " + linkOnly
        }
    }

    private func prepare() {
        let model = GroupSharingModel(engine: runtime.engine)
        sharing = model
        Task {
            // drawn first, so the sheet opens with it rather than gaining it a moment later
            thumbnail = await GroupShareThumbnail.png(symbol: symbol, coverFileName: coverFileName)
            await model.prepare(group: groupID)
        }
    }

    private var preparedBinding: Binding<GroupSharingModel.Prepared?> {
        Binding(get: { sharing?.prepared }, set: { sharing?.prepared = $0 })
    }

    private var failureMessage: String {
        if case .failed(let message) = sharing?.phase { message } else { "" }
    }

    private var failureBinding: Binding<Bool> {
        Binding(
            get: { if case .failed = sharing?.phase { true } else { false } },
            set: { if !$0 { sharing?.dismissError() } }
        )
    }
}

#Preview {
    Form {
        GroupInviteSection(groupID: GroupID(), groupName: "Lisbon Trip", symbol: "airplane")
    }
}
