import Foundation
import SpltCore

/// Finds the expense a waiting payment may be in Splt as already, typed in by hand, so that splitting the
/// payment doesn't add it a second time.
///
/// It is a live expense in any open group, paid by you alone, for the same amount in the same currency, dated
/// within a day of the payment, and not the expense of another caught payment. The titles don't have to match,
/// since people type "Dinner" for "Taqueria". So it is only ever a guess to ask about, never one to act on.
@MainActor
struct AlreadyAdded {
    struct Match: Hashable, Sendable {
        let expense: Expense
        let group: SplitGroup
    }

    /// How far from the payment the expense may be dated, either way.
    static let window: TimeInterval = 86_400

    /// The expenses each waiting payment may be, the likeliest first.
    private let candidates: [UUID: [Match]]
    /// One expense for each waiting payment that has one of its own.
    private let paired: [UUID: Match]

    /// Reads the store once for every payment waiting in `state`, and only the days around them.
    init(state: PaymentInboxState, groups: [SplitGroup], services: DataServices) throws {
        let pending = state.pending
        guard !pending.isEmpty, let me = try services.people.me()?.id else {
            candidates = [:]
            paired = [:]
            return
        }
        let groupsByID = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let amounts = Set(pending.map(\.amount))
        var found: [Match] = []
        for days in Self.days(around: pending) {
            for expense in try services.expenses.expenses(in: Set(groupsByID.keys), dated: days)
            where amounts.contains(expense.total) && Self.isPaid(expense, onlyBy: me) {
                guard let group = expense.groupID.flatMap({ groupsByID[$0] }) else { continue }
                found.append(Match(expense: expense, group: group))
            }
        }
        var likely: [UUID: [Match]] = [:]
        for payment in pending {
            likely[payment.id] = found
                .filter { Self.mayBe($0.expense, payment, in: state) }
                .sorted { Self.rank($0, for: payment) < Self.rank($1, for: payment) }
        }
        candidates = likely
        paired = Self.pair(pending, with: likely)
    }

    /// The expense this payment looks added as, or nil. Two payments may both look like the one expense typed in:
    /// each is asked about until one of them is said to be it, since only you know which it is.
    func match(for payment: PendingPayment) -> Match? {
        paired[payment.id] ?? candidates[payment.id]?.first
    }

    /// The expense for each of these payments that has one of its own. Unlike `match(for:)`, no expense is given
    /// to two payments, for deciding about several at once: of two equal payments and one expense typed in, one
    /// is that expense and the other still has to be added.
    func matches(among payments: [PendingPayment]) -> [UUID: Match] {
        Self.pair(payments, with: candidates)
    }

    // MARK: How they are matched

    /// The days to read: a day either side of each payment, joined where they overlap.
    private static func days(around payments: [PendingPayment]) -> [Range<Date>] {
        var days: [Range<Date>] = []
        for payment in payments.sorted(by: { $0.date < $1.date }) {
            // a second more, since a range leaves out its end
            let start = payment.date.addingTimeInterval(-window), end = payment.date.addingTimeInterval(window + 1)
            if let last = days.last, start <= last.upperBound {
                days[days.count - 1] = last.lowerBound..<max(last.upperBound, end)
            } else {
                days.append(start..<end)
            }
        }
        return days
    }

    private static func isPaid(_ expense: Expense, onlyBy me: PersonID) -> Bool {
        expense.payers[me] == expense.total && expense.payers.allSatisfy { $0.key == me || $0.value.isZero }
    }

    private static func mayBe(_ expense: Expense, _ payment: PendingPayment, in state: PaymentInboxState) -> Bool {
        expense.total == payment.amount
            && abs(expense.date.timeIntervalSince(payment.date)) <= window
            && !state.payments.contains { $0.id != payment.id && $0.expenseID == expense.id.rawValue }
    }

    /// Lower is likelier: a title like the shop's name first, then the closest in time.
    private static func rank(_ match: Match, for payment: PendingPayment) -> (Int, TimeInterval, String) {
        (
            TitleSimilarity.areSimilar(match.expense.title, payment.merchant) ? 0 : 1,
            abs(match.expense.date.timeIntervalSince(payment.date)),
            match.expense.id.rawValue.uuidString
        )
    }

    /// Gives as many payments as possible an expense of their own, the likeliest pairs first. A payment gives up
    /// its expense to one with no other choice when it has another itself. So the same fare paid every morning and
    /// typed in every evening matches day for day, and none of them is left looking new.
    private static func pair(_ payments: [PendingPayment], with candidates: [UUID: [Match]]) -> [UUID: Match] {
        var pairs: [UUID: Match] = [:]
        var holder: [ExpenseID: UUID] = [:]

        func claim(for payment: UUID, tried: inout Set<ExpenseID>) -> Bool {
            for match in candidates[payment] ?? [] where tried.insert(match.expense.id).inserted {
                if let other = holder[match.expense.id], !claim(for: other, tried: &tried) { continue }
                holder[match.expense.id] = payment
                pairs[payment] = match
                return true
            }
            return false
        }

        let likeliestFirst = payments
            .compactMap { payment in candidates[payment.id]?.first.map { (id: payment.id, rank: rank($0, for: payment)) } }
            .sorted { $0.rank < $1.rank }
        for payment in likeliestFirst {
            var tried: Set<ExpenseID> = []
            _ = claim(for: payment.id, tried: &tried)
        }
        return pairs
    }
}

/// Thrown by a split that would add a payment that looks added already, so none is ever added twice unasked.
struct AlreadyAddedError: Error {
    let match: AlreadyAdded.Match
}
