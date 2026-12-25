import SpltCore
import SwiftUI

/// The welcome tour on first launch: what Splt is, your name and currency, then the real Split Bar on a
/// sample dinner. There is no sign in. It can be skipped and is reachable again from Account.
///
/// Each page is pushed like any other screen, so it has the system back button and transition, and the
/// edge swipe back. There is no swipe forward: a swipe between pages would fight the bar's dragging.
struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dataServices) private var services
    @Environment(Router.self) private var router: Router?

    @State private var path: [OnboardingPage] = []
    @State private var profile = AccountProfile.shared
    @State private var demo: OnboardingDemoModel
    private let preferences = Preferences()

    init() {
        let preferences = Preferences()
        _demo = State(initialValue: OnboardingDemoModel(
            currencyCode: preferences.defaultCurrencyCode, myName: AccountProfile.shared.effectiveName
        ))
    }

    var body: some View {
        NavigationStack(path: $path) {
            screen(.welcome)
                .navigationDestination(for: OnboardingPage.self) { screen($0) }
        }
        .accessibilityIdentifier("onboarding")
        // an invite opened now ends the tour, as a pasted one does, instead of waiting unseen behind it
        .task(id: router?.inviteDuringTour) {
            guard let invite = router?.inviteDuringTour else { return }
            // the invite can be what launched Splt, and the tour can't close while it is still opening
            await PresentedScreens.waitUntilOpened()
            if !Task.isCancelled { accept(invite) }
        }
    }

    private func screen(_ page: OnboardingPage) -> some View {
        pageView(page)
            .accessibilityIdentifier(page.identifier)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 12) {
                    Button { advance(from: page) } label: {
                        Text(page.isLast ? "Start Splitting" : "Continue")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("onboarding.continue")
                    if page.isLast {
                        // someone moving over brings their groups instead of starting empty
                        Button("Import", action: importInstead)
                            .buttonStyle(QuietButtonStyle())
                            .accessibilityIdentifier("onboarding.import")
                    }
                }
                .padding(.horizontal, OnboardingLayout.margin)
                .padding(.vertical, 16)
                // it stays on screen, so at the largest sizes it must leave room for the page above it
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .background(Ink.paper)
                .overlay(alignment: .top) { Rectangle().fill(Ink.hairline).frame(height: 1) }
            }
            .toolbar {
                if page.showsSkip {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Skip", action: finish)
                            .accessibilityIdentifier("onboarding.skip")
                    }
                }
            }
            .paperBackground()
    }

    @ViewBuilder
    private func pageView(_ page: OnboardingPage) -> some View {
        switch page {
        case .welcome: OnboardingWelcomePage(onInvite: accept)
        case .profile: OnboardingProfilePage(profile: profile, preferences: preferences)
        case .demo: OnboardingDemoPage(demo: demo)
        }
    }

    private func advance(from page: OnboardingPage) {
        guard let next = page.next else {
            finish()
            return
        }
        if next == .demo {
            // the sample split is in the currency just chosen, with your name on your avatar
            demo.currencyCode = preferences.defaultCurrencyCode
            demo.myName = profile.effectiveName
        }
        path.append(next)
    }

    /// A pasted invite skips the rest of the tour: joining, or adding the friend who sent it, is what
    /// this person came for.
    private func accept(_ invite: PastedInvite) {
        switch invite {
        case .group(let invite):
            join(invite)
        case .friend(let invite):
            finish()
            router?.open(.invite(invite))
        }
    }

    private func join(_ invite: JoinInvite) {
        // The name page was skipped, so no name is saved: not the one the invite was made for, which is
        // only theirs once they have joined as that person, and not a guess from the device, which
        // would count as chosen and keep that name from being taken then.
        finish(savingName: false)
        router?.open(.join(invite))
    }

    /// Ends the tour and opens the import once the tour has closed.
    private func importInstead() {
        router?.presentAfterTour(.importGroup)
        finish()
    }

    private func finish() {
        finish(savingName: true)
    }

    private func finish(savingName: Bool) {
        profile.endTour(savingName: savingName, people: services?.people)
        preferences.onboardingCompleted = true
        dismiss()
    }
}

extension View {
    /// Shows the welcome tour whenever the router asks for it. The router starts with it showing on
    /// first launch, see `OnboardingGate.shouldShowAtLaunch`.
    func onboardingTour(router: Router) -> some View {
        modifier(OnboardingTour(router: router))
    }
}

private struct OnboardingTour: ViewModifier {
    @Bindable var router: Router

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $router.showsOnboarding, onDismiss: router.onboardingDidDismiss) {
                OnboardingView()
            }
    }
}

#Preview {
    OnboardingView()
}
