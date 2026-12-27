import Foundation
import Observation
import SpltCore
import SwiftUI
import UIKit
import WidgetKit

/// The To Split list in the app. It reads and writes `PaymentInboxFile`, then brings notifications,
/// and widgets in line with it.
@MainActor
@Observable
final class PaymentInbox {
    static let shared = PaymentInbox(file: launchFile)

    /// UI tests start on an empty store, and screenshots on the sample trip, so both get an inbox of their own
    /// for this launch too, whatever an earlier run left behind, and never touch the real one.
    static let launchFile: PaymentInboxFile = {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-uitesting") || arguments.contains("-sampledata") {
            return PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "PaymentInbox-\(UUID().uuidString).json"))
        }
        #endif
        return .shared
    }()

    /// How many manual expenses you have added, so setup is offered once it would help.
    static let manualAddsKey = "inbox.manualAdds"
    static let offerDismissedKey = "inbox.setupOfferDismissed"

    private(set) var state: PaymentInboxState
    @ObservationIgnored private let file: PaymentInboxFile
    @ObservationIgnored var now: () -> Date = { Date() }
    /// The data the app runs on, set wherever it is opened: the window, an intent or a sync wake-up. To Split follows
    /// what is saved to it.
    @ObservationIgnored var services: DataServices? {
        didSet {
            guard services !== oldValue else { return }
            storeObserver = services.map { services in
                ContainerChangeObserver(container: services.container, watching: [GroupRecord.self, ExpenseRecord.self, PersonRecord.self]) { [weak self] in self?.storeChanged() }
            }
        }
    }
    @ObservationIgnored private var storeObserver: ContainerChangeObserver?
    @ObservationIgnored private var pendingStoreChange: Task<Void, Never>?
    /// Off in tests, so nothing is posted or reloaded.
    @ObservationIgnored var runsEffects = true
    /// This device's settings: the groups you left, the friends you blocked, the group you used last, the Face ID lock.
    @ObservationIgnored var defaults: UserDefaults = .standard
    /// Where the widgets read what the app last decided.
    @ObservationIgnored var widgetDefaults: UserDefaults = PaymentInboxFile.sharedDefaults
    @ObservationIgnored var center: any PaymentNotificationCenter = SystemPaymentNotificationCenter()
    /// Opens the app's store when nothing has yet. Nil when it can't be opened.
    @ObservationIgnored var openStore: () -> DataServices? = { IntentServices.shared.live() }
    @ObservationIgnored var isActive: () -> Bool = { UIApplication.shared.applicationState == .active }
    /// Works out each payment's category on this iPhone: the word table, then the system language model.
    @ObservationIgnored var categories: any CategorySuggesting = CategorySuggester()
    /// Payments already looked at, so one the detector can't place is not asked about on every refresh.
    @ObservationIgnored private var categoryTried: Set<UUID> = []
    @ObservationIgnored private var categoryFill: Task<Void, Never>?
    /// A split asked for from a notification that To Split asks about first, since it looks added already.
    @ObservationIgnored var heldSplit: HeldSplit?
    /// The last change to the payment notifications, which the next one waits for.
    @ObservationIgnored private var notifying: Task<Void, Never>?

    /// The payment, and the group the notification's button named.
    struct HeldSplit: Equatable {
        let payment: UUID
        let group: GroupID
    }

    init(file: PaymentInboxFile = .shared) {
        self.file = file
        self.state = file.read()
    }

    /// False when the file can't be read right now. What was read before is kept, so nothing takes the payments for gone.
    @discardableResult
    func reload() -> Bool {
        guard let latest = file.readIfPossible() else { return false }
        if latest != state { state = latest }
        return true
    }

    func payment(id: UUID) -> PendingPayment? {
        state.payment(id: id)
    }

    /// Saves a payment, then works out its category. It is saved first, since the language model can take seconds
    /// and the system may stop the intent that caught the payment before then. Nil when it couldn't be saved.
    @discardableResult
    func capture(
        merchant: String, amount: Money, date: Date, source: PendingPayment.Source, timeKnown: Bool = true
    ) async -> PendingPayment? {
        let now = now()
        let remembered = rememberedCategory(merchant: merchant)
        guard let result = file.update({
            $0.capture(
                merchant: merchant, amount: amount, date: date, source: source, category: remembered, timeKnown: timeKnown, now: now
            )
        }) else { return nil }
        let before = state.payments
        reload()
        guard result.isNew else {
            // a payment caught again can give the time an earlier capture didn't have
            if state.payments != before { afterChange() }
            return result.payment
        }
        let isNudged = afterChange(new: result.payment)
        guard result.payment.category == nil, let category = await detectCategory(merchant: merchant) else { return result.payment }
        file.update { $0.setCategory(category, for: result.payment.id) }
        reload()
        // the category can make it one worth a nudge. One nudged already isn't nudged again, as on a trip, where
        // the first may be on screen by now.
        afterChange(new: isNudged ? nil : payment(id: result.payment.id))
        return payment(id: result.payment.id) ?? result.payment
    }

    /// Marks a payment as yours alone. Returns true when its merchant has just been muted.
    /// `learns` is false when a whole trip is wrapped up, where leaving one out says nothing about the merchant.
    /// `canMute` is false where nothing could say the merchant was muted or offer Undo.
    @discardableResult
    func dismiss(_ id: UUID, learns: Bool = true, canMute: Bool = true) -> Bool {
        let now = now()
        let muted = file.update { $0.resolve(id: id, as: .dismissed, learns: learns, canMute: canMute, now: now) }
        reload()
        // one that couldn't be saved still waits, so its nudge stays
        afterChange(resolved: muted == nil ? nil : id)
        return muted ?? false
    }

    /// Records the expense made from a payment, by the form or a quick split.
    func markSplit(_ id: UUID, expense: Expense) {
        let now = now()
        file.update {
            $0.resolve(
                id: id, as: .split, expenseID: expense.id.rawValue, groupID: expense.groupID?.rawValue,
                category: expense.category, now: now
            )
        }
        reload()
        afterChange(resolved: id)
    }

    /// Puts a payment you just split or kept back to waiting, taking back what the swipe taught Splt about its
    /// merchant, the change from `before` to `after`. For Undo. False when it is no longer as the swipe left it.
    @discardableResult
    func reopen(
        _ id: UUID, from status: PendingPayment.Status, expenseID: UUID? = nil, before: MerchantMemory?, after: MerchantMemory?
    ) -> Bool {
        let reopened = file.update { $0.reopen(id: id, from: status, expenseID: expenseID, before: before, after: after) } ?? false
        reload()
        afterChange()
        return reopened
    }

    /// Puts a payment marked Mine back to waiting, from the Marked Mine list, and takes back what that taught
    /// Splt about its merchant. False when it is no longer marked Mine.
    @discardableResult
    func putBack(_ id: UUID) -> Bool {
        let now = now()
        let back = file.update { $0.putBack(id: id, now: now) } ?? false
        reload()
        afterChange()
        return back
    }

    /// Which waiting payments look added already, as an expense typed in by hand.
    func alreadyAdded(services: DataServices) throws -> AlreadyAdded {
        try AlreadyAdded(state: state, groups: SplitTargetPicker.openGroups(services: services, defaults: defaults), services: services)
    }

    /// Marks a payment split because `expense` is it already. It adds nothing, and never changes the expense.
    /// False when the expense is gone, another payment has it, or the payment no longer waits.
    /// `learns` is false when the app chose the expense and nobody was asked, as in a trip's wrap-up.
    @discardableResult
    func link(_ id: UUID, to expense: Expense, services: DataServices, learns: Bool = true) -> Bool {
        guard let stored = try? services.expenses.expense(id: expense.id), !stored.isDeleted else { return false }
        let now = now()
        let linked = file.update {
            $0.link(
                id: id, to: stored.id.rawValue, groupID: stored.groupID?.rawValue, category: stored.category, learns: learns, now: now
            )
        } ?? false
        reload()
        if linked { afterChange(resolved: id) }
        return linked
    }

    /// Takes back a link, for Undo. The payment waits again and the expense, there before the link, stays.
    @discardableResult
    func unlink(_ id: UUID, from expense: ExpenseID, earlier: UUID?, before: MerchantMemory?, after: MerchantMemory?) -> Bool {
        let unlinked = file.update {
            $0.unlink(id: id, from: expense.rawValue, earlier: earlier, before: before, after: after)
        } ?? false
        reload()
        afterChange()
        return unlinked
    }

    /// A payment put back by Undo keeps the id of the expense taken back. Undo leaves no row in Activity to
    /// restore it from, but the expense can still come back: an edit another member made after the Undo wins
    /// over the delete, and someone with the expense still open, or with a row of their own about it, can
    /// restore it. Once it is live again the payment counts as split, so it is never split twice.
    /// Returns true when any payment changed.
    @discardableResult
    func settleRestored(services: DataServices) -> Bool {
        let taken = Set(state.pending.compactMap { $0.expenseID.map(ExpenseID.init(rawValue:)) })
        guard !taken.isEmpty, let found = try? services.expenses.expenses(ids: taken) else { return false }
        let live = Set(found.filter { !$0.isDeleted }.map(\.id.rawValue))
        guard !live.isEmpty else { return false }
        let now = now()
        let changed = file.update { $0.settleRestored(isLive: live.contains, now: now) } ?? false
        reload()
        return changed
    }

    /// Adds a payment to a group with its usual split, paid by you. Nil when the payment is no longer
    /// waiting, because it was split or kept already here, from its notification or from the widget.
    /// Throws `AlreadyAddedError` and adds nothing when it looks added already, unless `evenIfAdded`, for once
    /// someone has seen that and said to split it anyway.
    @discardableResult
    func split(
        _ payment: PendingPayment, into group: SplitGroup, services: DataServices, evenIfAdded: Bool = false
    ) throws -> Expense? {
        reload()
        settleRestored(services: services)
        guard state.payment(id: payment.id)?.status == .pending else { return nil }
        if !evenIfAdded, let match = try alreadyAdded(services: services).match(for: payment) {
            throw AlreadyAddedError(match: match)
        }
        let expense = try PaymentSplitter(services: services, defaults: defaults)
            .split(payment, into: group, category: state.memory(for: payment)?.category)
        markSplit(payment.id, expense: expense)
        return expense
    }

    func setMuted(_ muted: Bool, merchantKey: String) {
        file.update { $0.setMuted(muted, merchantKey: merchantKey) }
        reload()
        afterChange()
    }

    /// Picks up what an extension added, forgets what is too old and brings everything that shows the inbox up to date.
    func refresh() {
        let isRead = reload()
        forgetOld()
        if let services = services ?? openStore() { settleRestored(services: services) }
        // whatever forgot a payment, this or the share sheet, a widget or a new payment coming in. Only after a good
        // read: an inbox that couldn't be read looks empty, and would clear notifications for payments still waiting.
        if isRead, runsEffects {
            notify { [weak self] in if let self { await PaymentNotifier.removeForgotten(self.state, center: self.center) } }
        }
        afterChange()
        fillMissingCategories()
    }

    /// After a friend was hidden, blocked or shown again. The list, the widget and the nudges still waiting go to
    /// another group than a blocked friend's, and a nudge on screen that names them goes. Its payment still waits.
    func friendVisibilityChanged() {
        refresh()
        guard runsEffects, let services = services ?? openStore() else { return }
        let offered = Set(SplitTargetPicker.offeredGroups(services: services, defaults: defaults).map(\.id))
        notify { [center] in await PaymentNotifier.removeShownNudges(offering: offered, center: center) }
    }

    /// Old payments are otherwise forgotten only as one comes in or is split or marked Mine, so opening Splt forgets
    /// them too, as the privacy page says. It writes only when there is something to forget.
    private func forgetOld() {
        let now = now()
        file.forgetAside(now: now)
        var kept = state
        kept.prune(now: now)
        guard kept != state else { return }
        file.update { $0.prune(now: now) }
        reload()
    }

    /// The category you chose for this merchant last time. Nil for a payment with no merchant name.
    private func rememberedCategory(merchant: String) -> ExpenseCategory? {
        PendingPayment.isUnnamed(merchant) ? nil : state.merchants[MerchantKey.make(merchant)]?.category
    }

    /// The merchant's category: what you chose for it last time, else what the detector finds.
    /// Nil for a payment with no merchant name, or when nothing fits.
    private func detectCategory(merchant: String) async -> ExpenseCategory? {
        guard !PendingPayment.isUnnamed(merchant) else { return nil }
        if let remembered = rememberedCategory(merchant: merchant) { return remembered }
        let name = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        // once, as the form reads it: as the shop too, every word would count twice
        return await categories.suggest(title: name, merchant: nil).map { ExpenseCategory($0.category) }
    }

    /// Payments saved by the share extension, or before detection existed, get a category in the background.
    func fillMissingCategories() {
        let missing = state.pending.filter { $0.category == nil && !$0.isUnnamed && !categoryTried.contains($0.id) }.prefix(20)
        guard !missing.isEmpty, categoryFill == nil else { return }
        categoryFill = Task { [weak self] in
            defer { self?.categoryFill = nil }
            var found: [UUID: ExpenseCategory] = [:]
            for payment in missing {
                guard !Task.isCancelled, let self else { return }
                self.categoryTried.insert(payment.id)
                if let category = await self.detectCategory(merchant: payment.merchant) { found[payment.id] = category }
            }
            guard let self, !found.isEmpty else { return }
            self.file.update { state in
                for (id, category) in found { state.setCategory(category, for: id) }
            }
            self.reload()
            self.afterChange()
        }
    }

    /// A trip's dates, an archived or deleted trip or a left group change which payments count and what the
    /// trip shows, a new name changes what a nudge says, and an expense typed in may be a payment waiting here,
    /// so To Split follows the store too. A burst of saves catches up once. In the background, after a silent push
    /// or a Siri add, iOS may suspend the app inside that second, so there it catches up straight away.
    private func storeChanged() {
        pendingStoreChange?.cancel()
        guard isActive() else {
            // the share sheet or the widget's Mine can have changed the inbox since the app was last in front
            reload()
            followStore()
            return
        }
        pendingStoreChange = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.followStore()
        }
    }

    private func followStore() {
        guard !state.pending.isEmpty else {
            takeOutNamesUnderLock()
            return
        }
        // an expense that came back, by a later edit or a restore, may be one an Undo took back
        if let services { settleRestored(services: services) }
        afterChange(inboxChanged: false)
    }

    /// With nothing waiting there is nothing to look at again, but an older build saved names under the Face ID lock.
    private func takeOutNamesUnderLock() {
        guard runsEffects, NotificationPrivacy.isHidingDetails(store: defaults) else { return }
        let stored = ToSplitSnapshot.stored(in: widgetDefaults)
        var hidden = stored
        hidden.setHidesDetails(true)
        guard hidden != stored else { return }
        hidden.save(to: widgetDefaults)
        WidgetCenter.shared.reloadTimelines(ofKind: SpltWidgetKind.inbox)
    }

    /// Writes the nudges still waiting again, after the Face ID lock was turned on or off. Turning it on also takes
    /// every notification of Splt's off the screen, even when the store can't be opened to write the others again.
    func rewritePendingNudges() {
        guard runsEffects else { return }
        let services = services ?? openStore()
        let review = services.map { InboxReview(state: state, services: $0, now: now(), defaults: defaults) }
        notify { [defaults, center] in
            await PaymentNotifier.rewritePendingNudges(review: review, services: services, store: defaults, center: center)
        }
    }

    /// Changes the payment notifications once the change before this one is done, so what an older look at the
    /// inbox writes never lands on top of a newer one, such as a nudge for a payment split a moment ago.
    private func notify(_ change: @escaping @MainActor () async -> Void) {
        notifying = Task { [previous = notifying] in
            await previous?.value
            await change()
        }
    }

    /// Brings the notifications and widgets in line with the inbox. True when `new` is one worth a nudge.
    /// `inboxChanged` is false when only the store did, and then the widget redraws only if what it reads is new.
    @discardableResult
    private func afterChange(new: PendingPayment? = nil, resolved: UUID? = nil, inboxChanged: Bool = true) -> Bool {
        guard runsEffects else { return false }
        if let resolved { PaymentNotifier.cancel(resolved) }
        let hidesDetails = NotificationPrivacy.isHidingDetails(store: defaults)
        // as it is stored, so names an older build left there under the lock count as a change
        let saved = ToSplitSnapshot.stored(in: widgetDefaults)
        guard let services = services ?? openStore() else {
            var snapshot = saved
            snapshot.setHidesDetails(hidesDetails)
            snapshot.save(to: widgetDefaults)
            WidgetCenter.shared.reloadTimelines(ofKind: SpltWidgetKind.inbox)
            return false
        }
        let review = InboxReview(state: state, services: services, now: now(), defaults: defaults)
        let snapshot = ToSplitSnapshot(review, services: services, hidesDetails: hidesDetails)
        if inboxChanged || snapshot != saved {
            snapshot.save(to: widgetDefaults)
            WidgetCenter.shared.reloadTimelines(ofKind: SpltWidgetKind.inbox)
        }
        notify { [defaults, center] in
            await PaymentNotifier.follow(review, new: new?.id, services: services, store: defaults, center: center)
        }
        return new.flatMap { review.row(for: $0.id) }?.priority == .high
    }
}

extension PaymentInboxFile {
    /// Forgets the copy of a damaged inbox once it is more than 90 days old, since every payment in it would have
    /// been forgotten by then. Only the app does, as it opens. A copy whose age can't be told is kept.
    func forgetAside(now: Date) {
        let aside = Self.aside(of: url)
        func isOld() -> Bool {
            let attributes = try? FileManager.default.attributesOfItem(atPath: aside.path(percentEncoded: false))
            guard let putAside = attributes?[.modificationDate] as? Date else { return false }
            return now.timeIntervalSince(putAside) > PaymentInboxState.keepPendingFor
        }
        guard isOld() else { return }
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &error) { url in
            // an extension can put a new copy there while this waits its turn
            guard isOld() else { return }
            // Nothing was caught since, so the inbox itself is still the damaged one and would be copied again as
            // new. It starts empty, as it does when the next payment comes in.
            if let copy = try? Data(contentsOf: aside), copy == (try? Data(contentsOf: url)),
               !Self.write(PaymentInboxState(), to: url) { return }
            try? FileManager.default.removeItem(at: aside)
        }
    }
}

private struct PaymentInboxRefresh: ViewModifier {
    let services: DataServices?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Preferences.Key.biometricLockEnabled) private var lockEnabled = false
    @AppStorage(Preferences.Key.defaultCurrency) private var defaultCurrency: String?

    func body(content: Content) -> some View {
        content
            .task {
                PaymentInbox.shared.services = services
                PaymentInbox.shared.refresh()
            }
            // the share sheet starts in it, and can't read the app's own settings
            .onChange(of: defaultCurrency, initial: true) { PaymentEntry.saveDefaultCurrency(defaultCurrency) }
            // a blocked friend's name leaves the widget and the nudges straight away
            .onReceive(NotificationCenter.default.publisher(for: FriendVisibilityStore.didChange)) { _ in
                PaymentInbox.shared.friendVisibilityChanged()
            }
            .onChange(of: scenePhase) { _, phase in
                // payments shared from another app and the evening summary catch up here
                if phase == .active { PaymentInbox.shared.refresh() }
            }
            // the widgets hide what was bought while the Face ID lock is on
            .onChange(of: lockEnabled) {
                PaymentInbox.shared.refresh()
                // a nudge scheduled before the lock was on hides what was bought too, and what is on screen goes
                PaymentInbox.shared.rewritePendingNudges()
                BalanceWidgetPublisher.refresh()
            }
    }
}

extension ToSplitSnapshot {
    /// What the widgets need from a review: which payments to ask about and which trips to wrap up.
    @MainActor
    init(_ review: InboxReview, services: DataServices, hidesDetails: Bool) {
        self.init(
            reviewed: Set(review.rows.map(\.id)),
            counted: Set(review.toSplit.map(\.id)),
            // those still to come too, so the widget shows each on time while the app is closed
            wrapUps: review.wrapUpOffers.map {
                WrapUp(
                    groupID: $0.trip.id.rawValue, tripName: $0.trip.name, paymentIDs: $0.wrapUp.payments.map(\.id),
                    offeredFrom: $0.opens, offeredUntil: $0.wrapUp.offeredUntil
                )
            },
            // named as the list's caption names it
            targets: Dictionary(
                review.toSplit.compactMap { row in row.target.map { (row.id, SplitTargetName.of($0, services: services)) } },
                uniquingKeysWith: { first, _ in first }
            ),
            hidesDetails: hidesDetails
        )
    }
}

extension View {
    /// Keeps To Split, its notifications and widgets current whenever the app comes forward.
    func paymentInboxRefresh(services: DataServices?) -> some View {
        modifier(PaymentInboxRefresh(services: services))
    }
}
