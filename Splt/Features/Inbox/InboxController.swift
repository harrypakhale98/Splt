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
    var showsMarkedMine = false
    var editing: InboxEditing?
    /// A payment that looks added already, asked about before anything is added.
    var asking: AlreadyAddedQuestion?
    var wrapping: InboxReview.WrapUp?
    var showsSetup = false
    /// The last swipe, with a chance to undo it for as long as Settle Up offers its Undo.
    private(set) var undoNotice: UndoNotice?
    /// The alert's title when something fails. Nil for "Couldn't Split".
    var errorTitle: String?
    var errorMessage: String?
    /// Why a trip's wrap-up stopped. Shown on its sheet: an alert on the list behind would close the sheet and
    /// lose what was turned off.
    var wrapUpError: String?
    /// Takes back the expense a swipe made, leaving nothing about it in Activity. Tests stand in for it.
    @ObservationIgnored var deletesExpense: (ExpenseID) throws -> Void
    /// Splits one payment of a trip's wrap-up. Tests stand in for it.
    @ObservationIgnored var splitsPayment: (PendingPayment, SplitGroup) throws -> Expense?

    /// How many links had been opened when To Split last closed its sheets for one.
    @ObservationIgnored private var linksSeen = 0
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
        // one that looks added is only split when it was turned on with that said beside it, so it isn't asked again
        splitsPayment = { payment, trip in try inbox.split(payment, into: trip, services: services, evenIfAdded: true) }
        inbox.services = services
    }

    func update(now: Date = Date()) {
        // a change to the inbox from anywhere else, like the share sheet or the widget, ends the chance to undo,
        // but a category filled in by the app itself doesn't
        if let notice = undoNotice, UndoNotice.Basis(inbox.state) != notice.inboxAfter { dropUndo() }
        review = InboxReview(state: inbox.state, services: services, now: now)
    }

    /// Opens the expense form filled in from the payment, or asks first when it looks added already. The form's
    /// own check needs a similar title, so it would save the same payment twice. `held` is the group a
    /// notification's button was splitting it into. False when there is no group to put it in yet.
    @discardableResult
    func open(_ row: InboxReview.Row, splittingInto held: SplitGroup? = nil) -> Bool {
        // one whose taken-back expense was restored since is split already, so it isn't opened to be split again
        if row.payment.expenseID != nil {
            if inbox.settleRestored(services: services) { update() }
            if inbox.payment(id: row.id)?.status != .pending { return true }
        }
        guard row.target != nil else { return false }
        if let match = (try? inbox.alreadyAdded(services: services))?.match(for: row.payment) {
            ask(about: row, match: match, splittingInto: held)
        } else {
            edit(row)
        }
        return true
    }

    private func edit(_ row: InboxReview.Row) {
        guard let target = row.target else { return }
        editing = InboxEditing(payment: row.payment, groupID: target.id, category: row.category)
    }

    // MARK: Added already

    private func ask(about row: InboxReview.Row, match: AlreadyAdded.Match, splittingInto group: SplitGroup?) {
        let amount = MoneyFormatting.magnitudeString(match.expense.total)
        let name = SplitTargetName.of(match.group, services: services)
        asking = AlreadyAddedQuestion(
            row: row, match: match, group: group,
            message: String(localized: "“\(match.expense.title)” for \(amount) is already split with \(name). Is it this payment?")
        )
    }

    /// The answer comes once the alert has closed, when another payment may be asking already.
    private func answered(_ question: AlreadyAddedQuestion) {
        if asking == question { asking = nil }
    }

    /// "Already Added": the payment is that expense, so it leaves the list and nothing is added.
    func link(_ question: AlreadyAddedQuestion) {
        answered(question)
        inbox.reload()
        let payment = question.row.payment, expense = question.match.expense
        guard let waiting = inbox.payment(id: payment.id), waiting.status == .pending else { return update() }
        let before = inbox.state.memory(for: payment)
        if inbox.link(payment.id, to: expense, services: services) {
            show(notice(
                for: payment, .linked(expense.id, earlier: waiting.expenseID), before: before,
                message: String(localized: "Already added as \(expense.title)")
            ))
        } else {
            errorTitle = String(localized: "Couldn't Finish")
            errorMessage = String(localized: "“\(expense.title)” isn't there anymore, so \(payment.merchant) is still in To Split.")
        }
        update()
    }

    /// "Split Anyway": goes on with what was asked for, a split into the group it was going to or the form.
    func splitAnyway(_ question: AlreadyAddedQuestion) {
        answered(question)
        if let group = question.group {
            split(question.row, into: group, evenIfAdded: true)
        } else {
            edit(question.row)
        }
    }

    @discardableResult
    func openPayment(_ id: UUID) -> Bool {
        guard let row = review?.row(for: id) else { return false }
        return open(row)
    }

    /// Closes To Split's own sheets and its question when a link was opened since the last look, so the link's
    /// screen is seen. A link closes them only once: the form or question it then opens here stays, whichever of
    /// the list's callbacks runs first.
    func closeSheets(for router: Router) {
        guard router.openedLinks != linksSeen else { return }
        linksSeen = router.openedLinks
        editing = nil
        asking = nil
        wrapping = nil
        // it belongs to the wrap-up's sheet, so it must not show when that opens again
        wrapUpError = nil
        showsSetup = false
    }

    /// Opens the payment a widget, notification or Siri linked to. The list may not have it yet, as when the
    /// share sheet saved it while Splt was in the background, so the inbox is read again first. The link is
    /// cleared only once the payment is open, or once it is clear the payment no longer waits.
    func openLinkedPayment(router: Router) {
        closeSheets(for: router)
        guard let id = router.pendingPayment else { return }
        // asked for from a notification and held back, so the question's Split Anyway splits as that button said
        let held = inbox.heldSplit.flatMap { $0.payment == id ? $0.group : nil }
        inbox.heldSplit = nil
        if review?.row(for: id) == nil {
            inbox.reload()
            update()
        }
        guard let row = review?.row(for: id) else {
            // split or kept already, from its notification or the widget
            router.pendingPayment = nil
            return
        }
        let group = held.flatMap { held in SplitTargetPicker.offeredGroups(services: services).first { $0.id == held } }
        let opened = open(row, splittingInto: group)
        router.pendingPayment = nil
        // with no group to put it in yet, one is made first
        if !opened { router.present(.newGroup) }
    }

    /// Opens the trip's Wrap Up sheet the widget or a notification linked to. The list is worked out again first: the
    /// reminder fires the moment the wrap-up opens, so an older look has none. One no longer on offer opens nothing.
    func openLinkedWrapUp(router: Router) {
        closeSheets(for: router)
        guard let id = router.pendingWrapUp else { return }
        router.pendingWrapUp = nil
        inbox.reload()
        update()
        wrapping = review?.wrapUps.first { $0.trip.id.rawValue == id }
    }

    // The swipes below update the list straight away rather than on the screen's next pass, so a row
    // leaves in the same animation as the swipe that removed it.
    func quickSplit(_ row: InboxReview.Row) {
        guard let target = row.target else { return }
        split(row, into: target)
    }

    private func split(_ row: InboxReview.Row, into target: SplitGroup, evenIfAdded: Bool = false) {
        inbox.reload()
        let before = inbox.state.memory(for: row.payment)
        do {
            if let expense = try inbox.split(row.payment, into: target, services: services, evenIfAdded: evenIfAdded) {
                // as it was stored, so Undo can tell whether anyone has changed it since
                let saved = (try? services.expenses.expense(id: expense.id)) ?? expense
                let name = SplitTargetName.of(target, services: services)
                show(notice(for: row.payment, .split(saved), before: before, message: String(localized: "Split with \(name)")))
            }
        } catch let added as AlreadyAddedError {
            ask(about: row, match: added.match, splittingInto: target)
        } catch {
            errorTitle = nil
            errorMessage = String(localized: "Splt couldn't add \(row.payment.merchant). Try again.")
        }
        update()
    }

    func dismiss(_ row: InboxReview.Row) {
        inbox.reload()
        let before = inbox.state.memory(for: row.payment)
        let wasWaiting = inbox.payment(id: row.payment.id)?.status == .pending
        let muted = inbox.dismiss(row.payment.id)
        if wasWaiting, inbox.payment(id: row.payment.id)?.status == .pending {
            errorTitle = String(localized: "Couldn't Save")
            errorMessage = String(localized: "The payment couldn't be saved. Try again.")
        } else if wasWaiting {
            let message = muted
                ? String(localized: "Splt won't ask about \(row.payment.merchant) again.")
                : String(localized: "Marked Mine")
            show(notice(for: row.payment, .kept, before: before, message: message))
        }
        update()
    }

    /// Puts a payment from the Marked Mine list back to waiting. One too old to ask about, or from a muted shop,
    /// goes under Everything Else, which opens so it is seen to be back.
    func putBack(_ payment: PendingPayment) {
        inbox.putBack(payment.id)
        update()
        if review?.everythingElse.contains(where: { $0.id == payment.id }) == true { showsEverythingElse = true }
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
        case .linked(let expense, let earlier):
            // the expense was there before the swipe, so only the payment changes and it is never deleted
            inbox.unlink(notice.payment.id, from: expense, earlier: earlier, before: notice.before, after: notice.after)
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

    /// The expense each payment of a wrap-up looks added as already, no two of them the same one.
    func alreadyAdded(in wrapUp: InboxReview.WrapUp) -> [UUID: AlreadyAdded.Match] {
        (try? inbox.alreadyAdded(services: services))?.matches(among: wrapUp.payments) ?? [:]
    }

    /// The payments of a wrap-up still to decide. Fewer than it opened with once a try has stopped part way, or
    /// when some were split or kept elsewhere meanwhile.
    func undecided(in wrapUp: InboxReview.WrapUp, choices: WrapUpChoices) -> [PendingPayment] {
        wrapUp.payments.filter { inbox.payment(id: $0.id)?.status == .pending && choices.made[$0.id] == nil }
    }

    /// Splits the kept payments into the trip, links the ones that look added already to those expenses, and marks
    /// the rest as yours alone, without muting their merchants. Stops at the first one that can't be saved, sets
    /// `wrapUpError` and returns false. A payment already split or kept, by an earlier try or from its notification
    /// or the widget, is left as it is, so trying again adds nothing twice. It also returns false, with nothing
    /// saved, when what looks added turned one on or off in `choices` since the sheet opened, so the sheet shows
    /// that first.
    func wrapUp(_ wrapUp: InboxReview.WrapUp, choices: inout WrapUpChoices) -> Bool {
        wrapUpError = nil
        inbox.reload()
        // one an earlier try added while the inbox file couldn't be written still waits: it is marked, not added again
        for (id, expense) in choices.made where inbox.payment(id: id)?.status == .pending {
            inbox.markSplit(id, expense: expense)
        }
        inbox.settleRestored(services: services)
        let undecided = self.undecided(in: wrapUp, choices: choices)
        guard var current = undecided.first else { return true }
        do {
            // matched among all of them, so the expense made for one is never taken for another of the same amount
            let added = try inbox.alreadyAdded(services: services).matches(among: wrapUp.payments)
                .filter { choices.made[$0.key] == nil }
            guard !choices.update(added: added, waiting: Set(inbox.state.pending.map(\.id))) else { return false }
            for payment in undecided {
                guard inbox.payment(id: payment.id)?.status == .pending else { continue }
                current = payment
                if choices.kept.contains(payment.id) {
                    choices.made[payment.id] = try splitsPayment(payment, wrapUp.trip)
                } else if let match = choices.added[payment.id] {
                    inbox.link(payment.id, to: match.expense, services: services, learns: false)
                } else {
                    inbox.dismiss(payment.id, learns: false)
                }
            }
        } catch {
            wrapUpError = String(localized: "Splt couldn't add \(current.merchant). Try again.")
            return false
        }
        return true
    }
}

/// A payment that looks added already, and what was about to happen to it.
struct AlreadyAddedQuestion: Identifiable, Hashable {
    let row: InboxReview.Row
    let match: AlreadyAdded.Match
    /// The group it was being split into, by a swipe or a notification. Nil when the form was opening instead.
    let group: SplitGroup?
    let message: String

    var id: UUID { row.id }
}

/// The line after a swipe in To Split, with Undo.
struct UndoNotice: Equatable {
    enum Action: Equatable {
        /// Split into a group, with the expense as it was stored.
        case split(Expense)
        /// Marked Mine.
        case kept
        /// Linked to an expense that was there already. `earlier` is an expense the payment pointed to before,
        /// taken back by an Undo.
        case linked(ExpenseID, earlier: UUID?)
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
