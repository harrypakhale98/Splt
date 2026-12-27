import Foundation
import SpltCore
import UserNotifications

/// Payment nudges, the evening summary and the trip wrap-up reminder. They follow the Notifications
/// switch, and with the Face ID lock on they say nothing about what was bought.
@MainActor
enum PaymentNotifier {
    nonisolated static let categoryPrefix = "splt.payment"
    nonisolated static let paymentKey = "paymentID"
    nonisolated static let groupKey = "groupID"
    static let digestID = PendingPayment.digestNotificationID
    static let wrapUpPrefix = "splt.trip.wrapup."
    /// Long enough that the nudge doesn't arrive at the till.
    static let pause: TimeInterval = 90 * 60

    enum Action {
        nonisolated static let split = "splt.payment.split"
        nonisolated static let choose = "splt.payment.choose"
        nonisolated static let notShared = "splt.payment.notShared"
    }

    static func identifier(for id: UUID) -> String { PendingPayment.notificationID(for: id) }

    private static var center: UNUserNotificationCenter { .current() }
    /// When a nudge was set to fire, so rewriting it later keeps its time.
    static let fireKey = "fireAt"

    private static func isOn(_ store: UserDefaults) -> Bool {
        store.bool(forKey: Preferences.Key.notificationsEnabled)
    }

    /// Brings every payment notification in line with the inbox after a change: a nudge for the payment just
    /// caught, the nudges still waiting, those on screen that say too much, the evening summary and the trip
    /// reminders.
    static func follow(
        _ review: InboxReview, new: UUID?, services: DataServices, store: UserDefaults = .standard,
        center: any PaymentNotificationCenter = SystemPaymentNotificationCenter()
    ) async {
        if let new, let row = review.row(for: new), row.priority == .high {
            await nudge(row, delay: row.isInActiveTrip ? 5 : pause, services: services, store: store, center: center)
        }
        await refreshPendingNudges(review: review, services: services, store: store, center: center)
        // after the nudges still waiting, so one that fired before it could be taken back goes too
        await removeShownNudges(services: services, store: store, center: center)
        await refreshDigest(review, store: store, center: center)
        await scheduleWrapUp(review, store: store, center: center)
    }

    /// A payment that looks added already gets none: there is most likely nothing left to do.
    static func nudge(
        _ row: InboxReview.Row, delay: TimeInterval, services: DataServices, store: UserDefaults = .standard,
        center: any PaymentNotificationCenter = SystemPaymentNotificationCenter()
    ) async {
        guard isOn(store), row.alreadyAdded == nil else { return }
        let made = await content(for: row, services: services, store: store, center: center)
        let now = Date.now
        let wait = max(fireDate(after: now, delay: delay).timeIntervalSince(now), 1)
        made.userInfo[fireKey] = now.addingTimeInterval(wait).timeIntervalSince1970
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: identifier(for: row.payment.id), content: made, trigger: trigger))
    }

    /// The hours a later nudge waits through, so it never wakes anyone. One sent at once, on a trip, is at the till.
    static let quietHours = (start: 22, end: 8)

    /// When a nudge `delay` from `now` fires: at the end of the night when it would land in it.
    static func fireDate(after now: Date, delay: TimeInterval, calendar: Calendar = .current) -> Date {
        let fire = now.addingTimeInterval(delay)
        guard delay > 60 else { return fire }
        let hour = calendar.component(.hour, from: fire)
        guard hour >= quietHours.start || hour < quietHours.end else { return fire }
        let day = hour < quietHours.end ? fire : calendar.date(byAdding: .day, value: 1, to: fire) ?? fire
        return calendar.date(bySettingHour: quietHours.end, minute: 0, second: 0, of: day) ?? fire
    }

    /// What a nudge says with the Face ID lock on.
    private static let hiddenTitle = "Splt"
    private static var hiddenBody: String { String(localized: "A payment is waiting in To Split.") }

    /// What a nudge says and which buttons it has. With the Face ID lock on it names no merchant, amount or
    /// group, and has no button that splits without opening the app.
    static func content(
        for row: InboxReview.Row, services: DataServices, store: UserDefaults = .standard,
        center: any PaymentNotificationCenter = SystemPaymentNotificationCenter()
    ) async -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.sound = .default
        content.threadIdentifier = categoryPrefix
        var info = [
            paymentKey: row.payment.id.uuidString,
            SystemReminderCenter.linkKey: DeepLink.payment(row.payment.id).url.absoluteString
        ]
        if NotificationPrivacy.isHidingDetails(store: store) {
            content.title = hiddenTitle
            content.body = hiddenBody
            content.categoryIdentifier = await category(for: nil, services: services, center: center)
        } else {
            let amount = MoneyFormatting.magnitudeString(row.payment.amount)
            content.title = row.payment.merchant
            if let group = row.target {
                content.body = String(localized: "Split \(amount) with \(SplitTargetName.of(group, services: services))?")
                info[groupKey] = group.id.rawValue.uuidString
            } else {
                content.body = String(localized: "Split \(amount)?")
            }
            content.categoryIdentifier = await category(for: row.target, services: services, center: center)
        }
        content.userInfo = info
        return content
    }

    /// Hides what was bought once the Face ID lock is on: everything Splt has on screen goes, a friend's change and
    /// a reminder included, and the nudges still waiting are written again. Without the app's store there is nothing
    /// to write those from, but what is on screen still goes.
    static func rewritePendingNudges(
        review: InboxReview?, services: DataServices?, store: UserDefaults = .standard,
        center: any PaymentNotificationCenter = SystemPaymentNotificationCenter()
    ) async {
        if NotificationPrivacy.isHidingDetails(store: store) {
            // ones already on screen can't be rewritten, so they go; what they were about stays in Splt
            let shown = await center.deliveredNotificationIdentifiers()
            if !shown.isEmpty { await center.removeDeliveredNotifications(withIdentifiers: shown) }
        }
        guard let review, let services else { return }
        await refreshPendingNudges(review: review, services: services, store: store, center: center)
    }

    /// Writes the nudges still waiting again, with the group each payment would go to now and that group's name now.
    /// A nudge keeps its time. One whose payment no longer waits, or looks added already, is dropped, and so is one
    /// due now that says too much. Nothing already on screen changes.
    static func refreshPendingNudges(
        review: InboxReview, services: DataServices, store: UserDefaults = .standard,
        center: any PaymentNotificationCenter = SystemPaymentNotificationCenter()
    ) async {
        for request in await center.pendingNotificationRequests() {
            guard isNudge(request.identifier),
                  let trigger = request.trigger as? UNTimeIntervalNotificationTrigger else { continue }
            guard let id = (request.content.userInfo[paymentKey] as? String).flatMap(UUID.init(uuidString:)),
                  let row = review.row(for: id), row.alreadyAdded == nil else {
                await center.removePendingNotificationRequests(withIdentifiers: [request.identifier])
                continue
            }
            let fire = (request.content.userInfo[fireKey] as? TimeInterval).map(Date.init(timeIntervalSince1970:))
                ?? trigger.nextTriggerDate() ?? .now
            // one firing now is never written again, since it could show twice. It is left alone, or taken back when
            // it says too much: its payment still waits in To Split.
            guard fire.timeIntervalSinceNow > 1 else {
                let due = ShownNotification(identifier: request.identifier, content: request.content)
                if saysTooMuch(due, blocked: SplitTargetPicker.blockedGroups(services: services, defaults: store), store: store) {
                    await center.removePendingNotificationRequests(withIdentifiers: [request.identifier])
                }
                continue
            }
            let made = await content(for: row, services: services, store: store, center: center)
            guard !saysTheSame(made, as: request.content) else { continue }
            made.userInfo[fireKey] = fire.timeIntervalSince1970
            let next = UNTimeIntervalNotificationTrigger(timeInterval: max(fire.timeIntervalSinceNow, 1), repeats: false)
            // the same identifier replaces the pending one
            try? await center.add(UNNotificationRequest(identifier: request.identifier, content: made, trigger: next))
        }
    }

    private static func saysTheSame(_ made: UNNotificationContent, as waiting: UNNotificationContent) -> Bool {
        made.title == waiting.title && made.body == waiting.body && made.categoryIdentifier == waiting.categoryIdentifier
    }

    /// A payment's own nudge, not the evening summary or a trip wrap-up.
    static func isNudge(_ identifier: String) -> Bool {
        identifier.hasPrefix("\(categoryPrefix).") && identifier != digestID && !identifier.hasPrefix(wrapUpPrefix)
    }

    static func cancel(_ id: UUID) {
        let ids = [identifier(for: id)]
        NotificationRemovals.shared.start(pending: ids, delivered: ids)
    }

    /// Takes back the nudges, waiting or on screen, about payments To Split has forgotten, since they name the shop and
    /// the amount. The evening summary on screen goes too once nothing waits: all it lists is split, yours or forgotten.
    static func removeForgotten(
        _ state: PaymentInboxState, center: any PaymentNotificationCenter = SystemPaymentNotificationCenter()
    ) async {
        let known = Set(state.payments.map { identifier(for: $0.id) })
        let waiting = await center.pendingNotificationRequests().map(\.identifier).filter { isNudge($0) && !known.contains($0) }
        if !waiting.isEmpty { await center.removePendingNotificationRequests(withIdentifiers: waiting) }
        let shown = await center.deliveredNotificationIdentifiers().filter {
            $0 == digestID ? state.pending.isEmpty : isNudge($0) && !known.contains($0)
        }
        if !shown.isEmpty { await center.removeDeliveredNotifications(withIdentifiers: shown) }
    }

    /// Takes back the nudges on screen that say too much. The payments still wait in To Split.
    static func removeShownNudges(
        services: DataServices, store: UserDefaults = .standard,
        center: any PaymentNotificationCenter = SystemPaymentNotificationCenter()
    ) async {
        let blocked = SplitTargetPicker.blockedGroups(services: services, defaults: store)
        guard !blocked.isEmpty || NotificationPrivacy.isHidingDetails(store: store) else { return }
        let gone = await center.shownNotifications().filter { saysTooMuch($0, blocked: blocked, store: store) }.map(\.identifier)
        if !gone.isEmpty { await center.removeDeliveredNotifications(withIdentifiers: gone) }
    }

    /// Whether a nudge says what it no longer may: what was bought, now that the Face ID lock is on, or the name of a
    /// friend you blocked, when it would split into one of `blocked`, your direct groups with them.
    static func saysTooMuch(_ shown: ShownNotification, blocked: Set<GroupID>, store: UserDefaults = .standard) -> Bool {
        guard isNudge(shown.identifier) else { return false }
        if NotificationPrivacy.isHidingDetails(store: store), shown.title != hiddenTitle || shown.body != hiddenBody { return true }
        return blocked.contains { $0.rawValue.uuidString == shown.groupID }
    }

    /// One list at nine in the evening of what came in since nine the evening before, replaced whenever the
    /// inbox changes.
    static func refreshDigest(
        _ review: InboxReview, calendar: Calendar = .current, store: UserDefaults = .standard,
        center: any PaymentNotificationCenter = SystemPaymentNotificationCenter()
    ) async {
        await center.removePendingNotificationRequests(withIdentifiers: [digestID])
        guard isOn(store), let day = PendingPayment.digestDay(at: review.now, calendar: calendar) else { return }
        // by when it came in, not when it was paid, so one that comes in late is still in a summary, and only one
        let listed = review.toSplit.filter { day.contains($0.payment.arrivedAt) }
        guard !listed.isEmpty else { return }
        // no sound, unlike Splt's other notifications: it comes every evening, about payments that can wait
        let content = UNMutableNotificationContent()
        if NotificationPrivacy.isHidingDetails(store: store) {
            content.title = "Splt"
            content.body = listed.count == 1
                ? String(localized: "A payment is waiting in To Split.")
                : String(localized: "Payments are waiting in To Split.")
        } else {
            content.title = String(localized: "To Split")
            var parts = listed.prefix(3).map { "\($0.payment.merchant) \(MoneyFormatting.magnitudeString($0.payment.amount))" }
            let rest = listed.count - parts.count
            if rest > 0 { parts.append(String(localized: "\(rest) more")) }
            content.body = ListFormatter.localizedString(byJoining: parts)
        }
        content.userInfo = [SystemReminderCenter.linkKey: DeepLink.activity.url.absoluteString]
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: day.upperBound)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: digestID, content: content, trigger: trigger))
    }

    /// On the evening each trip ends, a reminder to split what was paid on it. Any other wrap-up reminder goes:
    /// its trip has ended, moved or been archived, or its payments were all split or dismissed.
    static func scheduleWrapUp(
        _ review: InboxReview, calendar: Calendar = .current, store: UserDefaults = .standard,
        center: any PaymentNotificationCenter = SystemPaymentNotificationCenter()
    ) async {
        let wanted = isOn(store) ? review.upcomingWrapUps : []
        let keep = Set(wanted.map { wrapUpPrefix + $0.trip.id.rawValue.uuidString })
        // a reminder whose trip has nothing left to wrap up is taken back; the others stay, one for each trip
        let stale = await center.pendingNotificationRequests().map(\.identifier)
            .filter { $0.hasPrefix(wrapUpPrefix) && !keep.contains($0) }
        if !stale.isEmpty { await center.removePendingNotificationRequests(withIdentifiers: stale) }
        for upcoming in wanted {
            let content = UNMutableNotificationContent()
            // it comes once for a trip, so it sounds as a reminder does
            content.sound = .default
            if NotificationPrivacy.isHidingDetails(store: store) {
                content.title = "Splt"
                content.body = String(localized: "A trip is ready to wrap up.")
            } else {
                content.title = String(localized: "Wrap Up \(upcoming.trip.name)")
                content.body = String(localized: "Split what you paid on the trip in one go.")
            }
            content.userInfo = [SystemReminderCenter.linkKey: DeepLink.wrapUp(upcoming.trip.id.rawValue).url.absoluteString]
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: upcoming.opens)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            let id = wrapUpPrefix + upcoming.trip.id.rawValue.uuidString
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }

    /// Drops every nudge, evening summary and trip wrap-up still waiting, for when Notifications is turned off.
    static func cancelAll() async {
        let pending = await center.pendingNotificationRequests().map(\.identifier)
        await NotificationRemovals.shared.finish(pending: scheduledByThis(among: pending))
    }

    /// The identifiers among `identifiers` that this notifier posts.
    static func scheduledByThis(among identifiers: [String]) -> [String] {
        identifiers.filter { $0 == digestID || $0.hasPrefix(wrapUpPrefix) || $0.hasPrefix("\(categoryPrefix).") }
    }

    /// The buttons that fit: "Split with <group>" only when there is a group to split into. They say and look
    /// like the To Split list's swipe actions and the widget: "Split with <group>" with two people, "Mine" with one.
    private static func category(
        for group: SplitGroup?, services: DataServices, center: any PaymentNotificationCenter
    ) async -> String {
        let choose = UNNotificationAction(
            identifier: Action.choose, title: String(localized: "Choose"), options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "pencil")
        )
        let notShared = UNNotificationAction(
            identifier: Action.notShared, title: String(localized: "Mine"), options: [],
            icon: UNNotificationActionIcon(systemImageName: "person")
        )
        var actions = [choose, notShared]
        var identifier = categoryPrefix
        if let group {
            identifier = "\(categoryPrefix).\(group.id.rawValue.uuidString)"
            let split = UNNotificationAction(
                identifier: Action.split,
                title: String(localized: "Split with \(SplitTargetName.of(group, services: services))"),
                options: [.authenticationRequired],
                icon: UNNotificationActionIcon(systemImageName: "person.2")
            )
            actions.insert(split, at: 0)
        }
        var kept = await center.notificationCategories().filter { $0.identifier != identifier }
        // one category per group, so only a few are kept: past that, the ones no notification still uses go,
        // as a nudge waiting or on screen keeps the buttons its category had when it was posted
        let perGroup = kept.filter { $0.identifier.hasPrefix("\(categoryPrefix).") }
        if perGroup.count >= 8 {
            let pending = await center.pendingNotificationRequests().map(\.content.categoryIdentifier)
            let inUse = Set(pending + (await center.deliveredNotificationCategories()))
            kept.subtract(perGroup.filter { !inUse.contains($0.identifier) })
        }
        kept.insert(UNNotificationCategory(identifier: identifier, actions: actions, intentIdentifiers: []))
        center.setNotificationCategories(kept)
        return identifier
    }
}

/// What a payment notification's buttons do.
@MainActor
enum PaymentNotificationActions {
    /// Does what the button asked. `link` is set when the app should show something instead, and `changed`
    /// is true when an expense was saved, so it can be sent to iCloud before the app is suspended.
    static func handle(
        action: String, paymentID: String?, groupID: String?, inbox: PaymentInbox = .shared, store: UserDefaults = .standard
    ) -> (link: URL?, changed: Bool) {
        inbox.reload()
        let quiet = action == PaymentNotifier.Action.split || action == PaymentNotifier.Action.notShared
        guard let id = paymentID.flatMap(UUID.init(uuidString:)), let payment = inbox.payment(id: id),
              payment.status == .pending else { return (quiet ? nil : DeepLink.activity.url, false) }
        let link = DeepLink.payment(id).url
        switch action {
        case PaymentNotifier.Action.notShared:
            // a notification can't say the merchant was muted or offer Undo, so only the app mutes
            inbox.dismiss(id, canMute: false)
            return (nil, false)
        case PaymentNotifier.Action.split:
            // a nudge written before the Face ID lock was on still has this button. The lock blocks splitting
            // from it, so the payment waits in To Split and shows the next time Splt opens.
            guard !NotificationPrivacy.isHidingDetails(store: store) else { return (link, false) }
            // the group may have been archived or left since the nudge was written. Only a group To Split would
            // still offer is split into, so leaving a group stays left; otherwise the payment waits in the app.
            guard let services = inbox.services ?? IntentServices.shared.live(),
                  let groupID = groupID.flatMap(UUID.init(uuidString:)),
                  let group = SplitTargetPicker.offeredGroups(services: services, defaults: store)
                      .first(where: { $0.id.rawValue == groupID }) else { return (link, false) }
            do {
                guard try inbox.split(payment, into: group, services: services) != nil else { return (link, false) }
                return (nil, true)
            } catch {
                // one that looks added already isn't split: To Split asks about it when Splt opens, and "Split
                // Anyway" there still means the group this button named
                if error is AlreadyAddedError { inbox.heldSplit = PaymentInbox.HeldSplit(payment: id, group: group.id) }
                return (link, false)
            }
        default:
            return (link, false)
        }
    }
}

/// What a notification on screen, or about to be, says, and the group its button would split into when it names one.
struct ShownNotification: Sendable {
    let identifier: String
    let title: String
    let body: String
    let groupID: String?

    init(identifier: String, content: UNNotificationContent) {
        self.identifier = identifier
        title = content.title
        body = content.body
        groupID = content.userInfo[PaymentNotifier.groupKey] as? String
    }
}

/// The parts of the notification center the payment nudges use, so tests can stand in for it.
@MainActor
protocol PaymentNotificationCenter {
    func add(_ request: UNNotificationRequest) async throws
    func pendingNotificationRequests() async -> [UNNotificationRequest]
    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) async
    func deliveredNotificationIdentifiers() async -> [String]
    /// The categories of the notifications on screen, whose buttons need them kept.
    func deliveredNotificationCategories() async -> [String]
    /// What each notification on screen says.
    func shownNotifications() async -> [ShownNotification]
    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) async
    func notificationCategories() async -> Set<UNNotificationCategory>
    func setNotificationCategories(_ categories: Set<UNNotificationCategory>)
}

@MainActor
struct SystemPaymentNotificationCenter: PaymentNotificationCenter {
    private var center: UNUserNotificationCenter { .current() }

    func add(_ request: UNNotificationRequest) async throws {
        try await center.add(request)
    }

    func pendingNotificationRequests() async -> [UNNotificationRequest] {
        await center.pendingNotificationRequests()
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) async {
        await NotificationRemovals.shared.finish(pending: identifiers)
    }

    func deliveredNotificationIdentifiers() async -> [String] {
        await center.deliveredNotifications().map(\.request.identifier)
    }

    func deliveredNotificationCategories() async -> [String] {
        await center.deliveredNotifications().map(\.request.content.categoryIdentifier)
    }

    func shownNotifications() async -> [ShownNotification] {
        await center.deliveredNotifications().map { ShownNotification(identifier: $0.request.identifier, content: $0.request.content) }
    }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) async {
        await NotificationRemovals.shared.finish(delivered: identifiers)
    }

    func notificationCategories() async -> Set<UNNotificationCategory> {
        await center.notificationCategories()
    }

    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
        center.setNotificationCategories(categories)
    }
}
