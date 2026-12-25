import AppIntents
import Foundation
import UserNotifications
import WidgetKit

// Built into the app and the widgets, so a widget or control can run them and the app opens where it should.

/// Opens a new expense, for the Add Expense control. Siri and Shortcuts use `AddExpenseIntent` instead.
struct OpenAddExpenseIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Expense"
    static let description = IntentDescription("Opens a new expense in the group you used last.")
    static let openAppWhenRun = true
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(SpltWidgetKind.addExpenseURL))
    }
}

/// Opens Splt on your last payment waiting to be split, or on To Split when none is waiting. For Siri,
/// Shortcuts and the Split Last Payment control.
struct SplitLastPaymentIntent: AppIntent {
    static let title: LocalizedStringResource = "Split Last Payment"
    static let description = IntentDescription(
        "Opens your last payment waiting in To Split, ready to split, or To Split when none is waiting."
    )
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & OpensIntent {
        let pending = PaymentInboxFile.shared.read().pending
        let snapshot = ToSplitSnapshot.load(from: PaymentInboxFile.sharedDefaults)
        return .result(opensIntent: OpenURLIntent(Self.destination(pending: pending, snapshot: snapshot, now: Date())))
    }

    /// The payment the To Split list and widget would show first, so the control never opens one they leave out:
    /// a week old, muted, or one the app decided not to ask about. To Split itself when nothing is waiting.
    static func destination(pending: [PendingPayment], snapshot: ToSplitSnapshot, now: Date) -> URL {
        snapshot.toSplit(in: pending, at: now).first.map { SpltWidgetKind.paymentURL($0.id) } ?? SpltWidgetKind.activityURL
    }
}

/// Marks a payment as yours alone ("Mine" in the app's list), from the To Split widget, without opening the
/// app. It changes only the inbox file, so it works in the widget, and the app catches up when it comes forward.
struct NotSharedIntent: AppIntent {
    static let title: LocalizedStringResource = "Mine"
    static let description = IntentDescription("Marks a payment in To Split as yours alone.")
    static let isDiscoverable = false
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication

    @Parameter(title: "Payment")
    var paymentID: String

    init() {}

    init(paymentID: UUID) {
        self.paymentID = paymentID.uuidString
    }

    func perform() async throws -> some IntentResult {
        let now = Date()
        guard let id = UUID(uuidString: paymentID), Self.markMine(id, in: .shared, now: now) else { return .result() }
        let nudge = [PendingPayment.notificationID(for: id)]
        // the next evening summary names what came in since the last one. With none of those left it has nothing
        // to say, so it goes. Otherwise it stays as a reminder, and the app writes a fresh one when it comes forward.
        let waiting = Self.othersWaitToday(
            pending: PaymentInboxFile.shared.read().pending, snapshot: ToSplitSnapshot.load(from: PaymentInboxFile.sharedDefaults), now: now
        )
        let summary = waiting ? [] : [PendingPayment.digestNotificationID]
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: nudge + summary)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: nudge)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

extension NotSharedIntent {
    /// Whether To Split still shows a payment the next evening summary lists, so it still has something to say.
    static func othersWaitToday(
        pending: [PendingPayment], snapshot: ToSplitSnapshot, now: Date, calendar: Calendar = .current
    ) -> Bool {
        guard let day = PendingPayment.digestDay(at: now, calendar: calendar) else { return false }
        return snapshot.toSplit(in: pending, at: now).contains { day.contains($0.arrivedAt) }
    }

    /// Marks the payment as yours alone, as the list's Mine swipe does, and learns from it. False when it
    /// was already split or kept, say from the app a moment before, so nothing else needs doing.
    @discardableResult
    static func markMine(_ id: UUID, in file: PaymentInboxFile, now: Date) -> Bool {
        file.update { state -> Bool in
            guard state.payment(id: id)?.status == .pending else { return false }
            // the widget can't say the merchant was muted or offer Undo, so only the app mutes
            state.resolve(id: id, as: .dismissed, canMute: false, now: now)
            return true
        } ?? false
    }
}

extension PendingPayment {
    /// The nudge about one payment, so whoever resolves it can take the nudge back.
    static func notificationID(for id: UUID) -> String { "splt.payment.\(id.uuidString)" }
    /// The nine o'clock summary of what came in since the last one. The widget's Mine takes it back, as it may name the payment.
    static let digestNotificationID = "splt.payments.digest"
    static let digestHour = 21

    /// The day the next evening summary covers: from the last nine in the evening up to the one it fires at. A
    /// payment that comes in at nine exactly is in the next evening's. Counted by the calendar, not in hours, so
    /// it is right on a day the clocks change.
    static func digestDay(at now: Date, calendar: Calendar = .current) -> Range<Date>? {
        guard let nine = calendar.date(bySettingHour: digestHour, minute: 0, second: 0, of: now),
              let other = calendar.date(byAdding: .day, value: nine > now ? -1 : 1, to: nine) else { return nil }
        return min(nine, other)..<max(nine, other)
    }
}
