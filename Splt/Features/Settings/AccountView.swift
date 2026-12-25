import SpltCore
import SwiftUI

/// The Account sheet: who you are, then how Splt behaves.
struct AccountView: View {
    @Environment(Router.self) private var router
    @Environment(\.dataServices) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var profile = AccountProfile.shared
    @State private var summary = AccountSummary()
    @State private var showsEditor = false
    @State private var importHoldsWork = false

    var body: some View {
        @Bindable var router = router
        let isUnsaved = importHoldsWork

        NavigationStack(path: $router.accountPath) {
            List {
                Section {
                    AccountHero(profile: profile, summary: summary) { showsEditor = true }
                        .raisedRow()
                }

                SettingsSections(importHoldsWork: $importHoldsWork)
            }
            .listStyle(.plain)
            .listRowSeparatorTint(Ink.hairline)
            .paperBackground()
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", role: .close) { dismiss() }
                }
            }
            .settingsBehavior()
            .routeDestinations()
            .navigationDestination(isPresented: $showsEditor) {
                ProfileEditorView(profile: profile)
            }
            .onAppear {
                summary = AccountSummary.load(from: services)
                // back at the top, so Import is closed
                importHoldsWork = false
            }
            .sheet(item: $router.openedBackup) { file in
                RestoreBackupSheet(file: file)
            }
        }
        .guardsUnsavedWork { isUnsaved }
        .presentationBackground(Ink.paper)
    }
}

/// You: a modest avatar, your name, and a plain way to edit it.
struct AccountHero: View {
    let profile: AccountProfile
    let summary: AccountSummary
    var onEdit: () -> Void = {}

    var body: some View {
        HStack(spacing: 14) {
            AccountAvatar(profile: profile, summary: summary, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(summary.displayName(for: profile))
                    .font(Typeface.heading)
                    .foregroundStyle(Ink.text)
                Button("Edit Profile", action: onEdit)
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
                    .buttonStyle(.plain)
                    // A full-size tap target that takes no room in the layout,
                    // so the name and this line sit together beside the avatar.
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                    .padding(.vertical, -12)
                    .accessibilityIdentifier("account.editProfile")
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }
}

/// Your avatar, in your own color before your person exists.
struct AccountAvatar: View {
    let profile: AccountProfile
    let summary: AccountSummary
    let size: CGFloat

    var body: some View {
        let name = summary.displayName(for: profile)
        if let meID = summary.meID {
            AvatarView(name: name, id: meID, size: size)
        } else {
            AvatarView(name: name, hue: PersonPalette.meIndex, size: size)
        }
    }
}

#Preview {
    AccountView()
        .environment(Router())
        .environment(AppLock())
}
