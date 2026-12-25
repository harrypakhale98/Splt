import Observation
import SwiftUI
import UserNotifications

/// Asks once whether to turn on notifications, at a moment they start to matter: right after you
/// invite people or join a group. Never at launch. Someone who has already set the toggle in Account,
/// either way, is not asked.
@MainActor
enum NotificationAsk {
    static let askedKey = "preferences.notificationsAsked"

    /// True when notifications are off because nobody ever chose, and this hasn't been asked before.
    static func shouldAsk(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: Preferences.Key.notificationsEnabled) == nil && !defaults.bool(forKey: askedKey)
    }

    /// True when closing an invite sheet is the moment to ask: there was a link to send, and the sheet
    /// wasn't closed by a link the person opened, whose own screen or sheet is on its way.
    static func shouldAsk(afterInviteWithLink: Bool, openedAnotherLink: Bool, defaults: UserDefaults = .standard) -> Bool {
        afterInviteWithLink && !openedAnotherLink && shouldAsk(defaults: defaults)
    }

    static func markAsked(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: askedKey)
    }

    /// Turns the toggle on and asks the system. If the system says no, the toggle goes back off.
    static func turnOn(
        defaults: UserDefaults = .standard,
        requestAuthorization: @MainActor () async -> Bool = { await SyncRuntime.shared.requestNotificationAuthorization() }
    ) async {
        markAsked(defaults: defaults)
        defaults.set(true, forKey: Preferences.Key.notificationsEnabled)
        if await !requestAuthorization() {
            defaults.set(false, forKey: Preferences.Key.notificationsEnabled)
        }
    }
}

extension View {
    /// The one-time question about notifications. Set `isPresented` only when `NotificationAsk.shouldAsk()`.
    func notificationAsk(isPresented: Binding<Bool>) -> some View {
        alert("Turn On Notifications?", isPresented: isPresented) {
            Button("Turn On") { Task { await NotificationAsk.turnOn() } }
            Button("Not Now", role: .cancel) { NotificationAsk.markAsked() }
        } message: {
            Text("Splt can tell you when someone in a shared group adds an expense or reminds you to pay.")
        }
    }
}

/// Whether Splt's notifications are off in the Settings app. Only the person can turn them on again, there, so a
/// switch or a button here can do nothing until they have.
@MainActor
@Observable
final class NotificationPermission {
    private(set) var isBlocked = false
    @ObservationIgnored private let status: @MainActor () async -> UNAuthorizationStatus

    init(
        status: @escaping @MainActor () async -> UNAuthorizationStatus = {
            await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    ) {
        self.status = status
    }

    func check() async {
        isBlocked = await status() == .denied
    }
}

/// Says that notifications are off in the Settings app, with the way there. Show it only while they are: the
/// screen checks again when the person comes back to Splt, and it goes.
struct NotificationsOffNote: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Notifications are turned off in the Settings app.")
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                Link("Open Settings", destination: url)
                    .font(.footnote)
                    .foregroundStyle(Ink.text)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
    }
}
