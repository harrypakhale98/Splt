import Foundation
import Observation
import SpltCore
import SwiftUI

/// What the To Split list on the Activity tab shows and does. Owned by the Activity screen, so the
/// list's rows and the sheets they open share one source.
@MainActor
@Observable
final class InboxController {
    let services: DataServices
    let inbox: PaymentInbox

    private(set) var review: InboxReview?
    var showsEverythingElse = false
    var editing: InboxEditing?
    var wrapping: InboxReview.WrapUp?
    var showsSetup = false
    /// The last swipe, with a chance to undo it for as long as Settle Up offers its Undo.
    private(set) var undoNotice: UndoNotice?
    /// The alert's title when something fails. Nil for "Couldn't Split".
    var errorTitle: String?
    var errorMessage: String?
    /// Takes back the expense a swipe made, leaving nothing about it in Activity. Tests stand in for it.
    @ObservationIgnored var deletesExpense: (ExpenseID) throws -> Void

    @ObservationIgnored private let undoTimeout: UndoTimeout
    /// Takes the Undo line away once its time is up. Tests wait on it.
    @ObservationIgnored private(set) var undoExpiry: Task<Void, Never>?

    init(
        services: DataServices, inbox: PaymentInbox = .shared, undoVisibleFor: Duration = SettleTiming.banner,
        voiceOverIsRunning: @escaping UndoTimeout.VoiceOverCheck = UndoTimeout.systemVoiceOver
    ) {
        self.services = services
        self.inbox = inbox
        undoTimeout = UndoTimeout(visibleFor: undoVisibleFor, voiceOverIsRunning: voiceOverIsRunning)
        deletesExpense = { id in try services.expenses.takeBack(id: id) }
        inbox.services = services
    }

    func update(now: Date = Date()) {
        // a change to the inbox from anywhere else, like the share sheet or the widget, ends the chance to undo,
        // but a category filled in by the app itself doesn't
        if let notice = undoNotice, UndoNotice.Basis(inbox.state) != notice.inboxAfter { dropUndo() }
        review = InboxReview(state: inbox.state, services: services, now: now)
    }

    /// Opens the expense form filled in from the payment. False when there is no group to put it in yet.
    @discardableResult
    func open(_ row: InboxReview.Row) -> Bool {
        // one whose taken-back expense was restored since is split already, so it isn't opened to be split again
        if row.payment.expenseID != nil {
            if inbox.settleRestored(services: services) { update() }
            if inbox.payment(id: row.id)?.status != .pending { return true }
        }
        guard let target = row.target else { return false }
        editing = InboxEditing(payment: row.payment, groupID: target.id, category: row.category)
        return true
    }

    @discardableResult
    func openPayment(_ id: UUID) -> Bool {
        guard let row = review?.row(for: id) else { return false }
        return open(row)
    }

    /// Opens the payment a widget, notification or Siri linked to. The list may not have it yet, as when the
    /// share sheet saved it while Splt was in the background, so the inbox is read again first. The link is
    /// cleared only once the payment is open, or once it is clear the payment no longer waits.
    func openLinkedPayment(router: Router) {
        guard let id = router.pendingPayment else { return }
        if review?.row(for: id) == nil {
            inbox.reload()
            update()
        }
        guard let row = review?.row(for: id) else {
            // split or kept already, from its notification or the widget
            router.pendingPayment = nil
            return
        }
        let opened = open(row)
        router.pendingPayment = nil
        // with no group to put it in yet, one is made first
        if !opened { router.present(.newGroup) }
    }

    // The swipes below update the list straight away rather than on the screen's next pass, so a row
    // leaves in the same animation as the swipe that removed it.
    func quickSplit(_ row: InboxReview.Row) {
        guard let target = row.target else { return }
        inbox.reload()
        let before = inbox.state.memory(for: row.payment)
        do {
            if let expense = try inbox.split(row.payment, into: target, services: services) {
                // as it was stored, so Undo can tell whether anyone has changed it since
                let saved = (try? services.expenses.expense(id: expense.id)) ?? expense
                let name = SplitTargetName.of(target, services: services)
                show(notice(for: row.payment, .split(saved), before: before, message: String(localized: "Split with \(name).")))
            }
        } catch {
            errorTitle = nil
            errorMessage = String(localized: "Splt couldn't add \(row.payment.merchant). Please try again.")
        }
        update()
    }

    func dismiss(_ row: InboxReview.Row) {
        inbox.reload()
        let before = inbox.state.memory(for: row.payment)
        let wasWaiting = inbox.payment(id: row.payment.id)?.status == .pending
        let muted = inbox.dismiss(row.payment.id)
        if wasWaiting {
            let message = muted
                ? String(localized: "Splt won't ask about \(row.payment.merchant) again.")
                : String(localized: "Kept as yours.")
            show(notice(for: row.payment, .kept, before: before, message: message))
        }
        update()
    }

    /// The notice for a swipe just made, with the inbox as the swipe left it.
    private func notice(for payment: PendingPayment, _ action: UndoNotice.Action, before: MerchantMemory?, message: String) -> UndoNotice {
        UndoNotice(
            payment: payment, action: action, before: before, after: inbox.state.memory(for: payment),
            inboxAfter: UndoNotice.Basis(inbox.state), message: message
        )
    }

    private func show(_ notice: UndoNotice) {
        undoExpiry?.cancel()
        undoNotice = notice
        // the line and its Undo sit at the end of the list, away from VoiceOver's focus
        AccessibilityNotification.Announcement(notice.message).post()
        // it lasts as long as Settle Up's Undo, so a swipe made long ago can't take back an expense that has moved on,
        // and with VoiceOver on it stays, as that one does, until the next swipe or Splt goes to the background
        undoExpiry = undoTimeout.start { [weak self] in
            Motion.perform(Motion.smooth) { self?.undoNotice = nil }
        }
    }

    /// Takes the Undo line away early: when Splt goes to the background, or the inbox changes from elsewhere.
    func dropUndo() {
        undoExpiry?.cancel()
        undoExpiry = nil
        undoNotice = nil
    }

    /// Takes back the last swipe: the payment waits again, and what the swipe taught Splt about its merchant
    /// goes. A split also takes back the expense it made. It is soft deleted as any expense is, but Activity
    /// keeps nothing about it, here or on anyone else's phone: it was never meant to be there.
    func undo() {
        guard let notice = undoNotice else { return }
        dropUndo()
        inbox.reload()
        switch notice.action {
        case .kept:
            inbox.reopen(notice.payment.id, from: .dismissed, before: notice.before, after: notice.after)
        case .split(let made):
            undoSplit(notice, made: made)
        }
        update()
    }

    private func undoSplit(_ notice: UndoNotice, made: Expense) {
        let id = notice.payment.id, merchant = notice.payment.merchant
        // only while the payment is still the split this swipe made, never one made again since
        guard let payment = inbox.payment(id: id), payment.status == .split, payment.expenseID == made.id.rawValue else { return }
        var deleted = false
        if let stored = try? services.expenses.expense(id: made.id), !stored.isDeleted {
            // edited or moved since, here or on another iPhone: deleting it would lose that
            guard stored == made else {
                failUndo(String(
                    localized: "The expense for \(merchant) changed after it was added, so Splt kept it. You can still delete it yourself."
                ))
                return
            }
            do {
                try deletesExpense(made.id)
                deleted = true
            } catch {
                // one deleted meanwhile, say on another iPhone, is taken back all the same
                guard (try? services.expenses.expense(id: made.id))?.isDeleted != false else {
                    failUndo(String(localized: "Splt couldn't undo the split for \(merchant). You can delete the expense yourself."))
                    return
                }
            }
        }
        // an expense already gone counts as taken back, so the payment waits again either way
        guard inbox.reopen(id, from: .split, expenseID: made.id.rawValue, before: notice.before, after: notice.after) else {
            // the payment changed in between, so the expense it still points to comes back
            if deleted { try? services.expenses.restore(id: made.id) }
            failUndo(String(localized: "Splt couldn't undo the split for \(merchant). You can delete the expense yourself."))
            return
        }
    }

    private func failUndo(_ message: String) {
        errorTitle = String(localized: "Couldn't Undo")
        errorMessage = message
    }

    func saved(_ expense: Expense, for payment: PendingPayment) {
        inbox.markSplit(payment.id, expense: expense)
    }

    /// Splits the kept payments into the trip and marks the rest as yours alone, without muting their merchants.
    /// Stops at the first one that can't be saved and returns false. A payment already split or kept, by an
    /// earlier try or from its notification or the widget, is left as it is, so trying again adds nothing twice.
    func wrapUp(_ wrapUp: InboxReview.WrapUp, keeping kept: Set<UUID>) -> Bool {
        inbox.reload()
        for payment in wrapUp.payments {
            guard inbox.payment(id: payment.id)?.status == .pending else { continue }
            if kept.contains(payment.id) {
                do {
                    try inbox.split(payment, into: wrapUp.trip, services: services)
                } catch {
                    errorTitle = nil
                    errorMessage = String(localized: "Splt couldn't add \(payment.merchant). Please try again.")
                    return false
                }
            } else {
                inbox.dismiss(payment.id, learns: false)
            }
        }
        return true
    }
}

/// The line after a swipe in To Split, with Undo.
struct UndoNotice: Equatable {
    enum Action: Equatable {
        /// Split into a group, with the expense as it was stored.
        case split(Expense)
        /// Marked Mine.
        case kept
    }

    let payment: PendingPayment
    let action: Action
    /// What Splt knew about the merchant before and after the swipe. Undo takes back only the change between them.
    let before: MerchantMemory?
    let after: MerchantMemory?
    /// The inbox as the swipe left it, in what Undo depends on. Any other change to that ends the chance to undo.
    let inboxAfter: Basis
    let message: String

    /// What Undo depends on in the inbox: which payments there are, whether each waits, is split or kept and
    /// with which expense, and what Splt knows about each merchant. A category or the time a payment was shared
    /// changes none of it.
    struct Basis: Equatable {
        struct Mark: Equatable {
            let status: PendingPayment.Status
            let expenseID: UUID?
        }

        let payments: [UUID: Mark]
        let merchants: [String: MerchantMemory]

        init(_ state: PaymentInboxState) {
            payments = Dictionary(
                state.payments.map { ($0.id, Mark(status: $0.status, expenseID: $0.expenseID)) },
                uniquingKeysWith: { first, _ in first }
            )
            merchants = state.merchants
        }
    }
}

/// A payment open in the expense form.
struct InboxEditing: Identifiable, Hashable {
    let payment: PendingPayment
    let groupID: GroupID
    let category: ExpenseCategory?

    var id: UUID { payment.id }

    var draft: ExpenseDraft {
        ExpenseDraft(title: payment.merchant, total: payment.amount, date: payment.date, category: category)
    }
}
