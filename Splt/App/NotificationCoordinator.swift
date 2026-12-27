import SwiftUI
import UserNotifications

/// The only delegate of the notification center, which accepts just one. It decides how a
/// notification shows while the app is open and which screen a tap opens, for every feature that
/// posts notifications: friend reminders and changes from friends.
@MainActor
final class NotificationCoordinator: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationCoordinator()

    /// Opens a `splt://` address. The app sets it to the router, and a tap that arrived earlier,
    /// such as the one that launched the app, is delivered then.
    var open: (@MainActor (URL) -> Void)? {
        didSet {
            guard let open, let url = pending else { return }
            pending = nil
            open(url)
        }
    }

    private var pending: URL?

    /// Takes over as the delegate. Call once at launch, before the app finishes starting.
    func install(on center: UNUserNotificationCenter = .current()) {
        center.delegate = self
    }

    /// The screen a notification leads to, from what it carries.
    nonisolated static func destination(identifier: String, userInfo: [AnyHashable: Any]) -> URL? {
        if let link = userInfo[SystemReminderCenter.linkKey] as? String, let url = URL(string: link),
           DeepLink(url: url) != nil {
            return url
        }
        if identifier.hasPrefix("splt.activity.") || identifier.hasPrefix("splt.summary.") {
            return DeepLink.activity.url
        }
        return nil
    }

    /// How a notification shows while Splt is open. A payment nudge due just as its friend was blocked, or as the
    /// Face ID lock was turned on, still says what it was written with, so it isn't shown. Its payment waits in To Split.
    static func presentation(
        of shown: ShownNotification, services: @autoclosure () -> DataServices?, store: UserDefaults = .standard
    ) -> UNNotificationPresentationOptions {
        // the store is opened only for a nudge
        guard PaymentNotifier.isNudge(shown.identifier) else { return [.banner, .sound] }
        let blocked = services().map { SplitTargetPicker.blockedGroups(services: $0, defaults: store) } ?? []
        return PaymentNotifier.saysTooMuch(shown, blocked: blocked, store: store) ? [] : [.banner, .sound]
    }

    // The completion-handler forms, not the async ones: an async delegate method here runs off the
    // main thread, and the handler Swift then calls for it makes UIKit update the app's snapshot
    // there, which aborts the app when a tap launches it.

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let shown = ShownNotification(identifier: notification.request.identifier, content: notification.request.content)
        let done = UncheckedCompletion(completionHandler)
        Task { @MainActor in
            done.call(Self.presentation(of: shown, services: PaymentInbox.shared.services ?? IntentServices.shared.live()))
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let tap = Tap(response)
        let done = UncheckedCompletion(completionHandler)
        Task { @MainActor in
            let changed = self.respond(to: tap)
            // a button can save an expense with the app in the background, where no screen starts sync,
            // so it is sent before iOS suspends the app again
            if changed { await IntentServices.shared.sendChanges() }
            done.call(())
        }
    }

    /// Does what the notification asked. True when it saved a change to the store.
    private func respond(to tap: Tap) -> Bool {
        if let payment = tap.payment {
            // a payment's buttons can finish without opening the app
            let outcome = PaymentNotificationActions.handle(
                action: tap.action, paymentID: payment.paymentID, groupID: payment.groupID
            )
            if let url = outcome.link {
                handle(url)
            }
            return outcome.changed
        }
        if let url = tap.destination {
            handle(url)
        }
        return false
    }

    private func handle(_ url: URL) {
        if let open {
            open(url)
        } else {
            pending = url
        }
    }
}

/// What a tapped notification asked for, read off the response before leaving the thread it came on.
private struct Tap: Sendable {
    struct Payment: Sendable {
        let paymentID: String?
        let groupID: String?
    }

    let action: String
    /// Set for a payment notification, whose buttons are handled in place.
    let payment: Payment?
    /// The screen any other notification opens.
    let destination: URL?

    init(_ response: UNNotificationResponse) {
        let request = response.notification.request
        let info = request.content.userInfo
        action = response.actionIdentifier
        if request.content.categoryIdentifier.hasPrefix(PaymentNotifier.categoryPrefix) {
            payment = Payment(
                paymentID: info[PaymentNotifier.paymentKey] as? String,
                groupID: info[PaymentNotifier.groupKey] as? String
            )
            destination = nil
        } else {
            payment = nil
            destination = NotificationCoordinator.destination(identifier: request.identifier, userInfo: info)
        }
    }
}

/// The system's completion handler, carried to the main actor and called there.
private struct UncheckedCompletion<Value>: @unchecked Sendable {
    let call: (Value) -> Void

    init(_ call: @escaping (Value) -> Void) {
        self.call = call
    }
}

extension View {
    /// Lets a tapped notification open the matching screen.
    func notificationRouting(router: Router) -> some View {
        task {
            NotificationCoordinator.shared.open = { router.open($0) }
        }
    }
}
