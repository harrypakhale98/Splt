import SwiftUI

/// "What's Your Name?", asked once before the first invite by someone who never gave a name. Without
/// one the people they invite see "You", and can't tell who it is from. Anyone with a name is never asked.
@MainActor
struct InviteNameQuestion {
    static let askedKey = "invite.askedName"

    private let profile: AccountProfile
    private let defaults: UserDefaults

    init(profile: AccountProfile = .shared, defaults: UserDefaults = .standard) {
        self.profile = profile
        self.defaults = defaults
    }

    func isDue(services: DataServices) -> Bool {
        !defaults.bool(forKey: Self.askedKey) && NameQuestion.isNeeded(services: services, profile: profile)
    }

    /// Answered with a name, or nil for Not Now. The invite goes on either way, and it isn't asked again.
    func answer(_ name: String?, services: DataServices) {
        defaults.set(true, forKey: Self.askedKey)
        guard let name = name?.tidied, !name.isEmpty else { return }
        try? profile.takeInvitedName(name, people: services.people)
    }
}

extension View {
    /// Asks the question while `isPresented`. `then` runs once it was answered and has left the screen,
    /// so a sheet can open next. It doesn't run when the question is taken away by clearing `isPresented`.
    func inviteNameQuestion(
        _ isPresented: Binding<Bool>, services: DataServices?, then: @escaping @MainActor () -> Void
    ) -> some View {
        modifier(InviteNameQuestionAlert(isPresented: isPresented, services: services, then: then))
    }
}

private struct InviteNameQuestionAlert: ViewModifier {
    @Binding var isPresented: Bool
    let services: DataServices?
    let then: @MainActor () -> Void
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            // an alert, as when it is asked after joining a group
            .alert("What's Your Name?", isPresented: $isPresented) {
                TextField("Your Name", text: $name)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                Button("Save") { answer(name) }
                    .disabled(name.tidied.isEmpty)
                Button("Not Now", role: .cancel) { answer(nil) }
            } message: {
                Text("So the people you invite know who you are.")
            }
            .onChange(of: isPresented) { if isPresented { name = "" } }
    }

    private func answer(_ name: String?) {
        if let services { InviteNameQuestion().answer(name, services: services) }
        Task {
            await PresentedScreens.waitForAlertToClose()
            then()
        }
    }
}
