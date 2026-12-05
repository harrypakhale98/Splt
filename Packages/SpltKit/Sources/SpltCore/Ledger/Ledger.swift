import Foundation
import Synchronization

/// Balances for a set of expenses and payments.
///
/// The ledger never throws. Entries it cannot use (an invalid split, payers that do not add
/// up, a payment to yourself) are skipped and reported in `issues`, so one bad record cannot
/// hide everyone's balances. Deleted entries are ignored.
///
/// Amounts are kept per currency. Positive net balances mean a person is owed money,
/// negative means they owe.
public struct Ledger: Sendable {
    /// Net balance per person, keyed by currency code. Each currency's balances add up to zero.
    public let netBalances: [String: [PersonID: Money]]
    /// Direct debts between pairs of people, netted in both directions, never zero.
    /// Loops (A owes B, B owes C, C owes A) are cancelled, which leaves every net as it was, so a
    /// settled group has no debts left, also after paying the shortcuts from `simplifiedDebts`.
    /// Sorted by currency, then debtor, then creditor.
    public let debts: [Debt]
    /// Entries that were skipped, in the order they were found.
    public let issues: [LedgerIssue]
    /// Everyone on an entry the ledger read, settled or not, so a caller can tell which groups two people share.
    public let people: Set<PersonID>
    /// When each entry the ledger read happened and who was on it, for `latestDates(sharedWith:)`.
    private let marks: [EntryMark]
    /// `simplifiedDebts`, worked out the first time it is asked for. A cached ledger is read again and again,
    /// and simplifying is the slowest thing it does.
    let simplified = SimplifiedDebts()

    public init(expenses: [Expense] = [], payments: [Payment] = []) {
        var accumulator = LedgerAccumulator()
        var issues: [LedgerIssue] = []
        var people = Set<PersonID>()
        var marks: [EntryMark] = []

        for expense in expenses where !expense.isDeleted {
            people.formUnion(expense.participants)
            marks.append(EntryMark(date: expense.date, people: expense.participants))
            do {
                let balances = try expense.netBalances()
                let net = balances.mapValues(\.minorUnits)
                let flows = try PairwiseFlows.flows(for: net)
                if !accumulator.apply(currency: expense.total.currencyCode, net: net, flows: flows) {
                    issues.append(.expense(expense.id, .overflow))
                }
            } catch let error as ExpenseError {
                issues.append(.expense(expense.id, error))
            } catch {
                issues.append(.expense(expense.id, .overflow))
            }
        }

        for payment in payments where !payment.isDeleted {
            people.insert(payment.payer)
            people.insert(payment.receiver)
            marks.append(EntryMark(date: payment.date, people: [payment.payer, payment.receiver]))
            do {
                try payment.validate()
            } catch let error as PaymentError {
                issues.append(.payment(payment.id, error))
                continue
            } catch {
                continue
            }
            let units = payment.amount.minorUnits
            let net = [payment.payer: units, payment.receiver: -units]
            let flow = DebtFlow(debtor: payment.receiver, creditor: payment.payer, amount: units)
            if !accumulator.apply(currency: payment.amount.currencyCode, net: net, flows: [flow]) {
                issues.append(.payment(payment.id, .overflow))
            }
        }

        self.netBalances = accumulator.net.reduce(into: [:]) { result, entry in
            result[entry.key] = entry.value.mapValues { Money(minorUnits: $0, currencyCode: entry.key) }
        }
        self.debts = Ledger.debts(from: accumulator)
        self.issues = issues
        self.people = people
        self.marks = marks
    }

    /// For everyone who shares an entry with `person`, the date of the newest one they share: when
    /// money last moved between the two of them here. People who share nothing with `person` are left out.
    public func latestDates(sharedWith person: PersonID) -> [PersonID: Date] {
        var latest: [PersonID: Date] = [:]
        for mark in marks where mark.people.contains(person) {
            for other in mark.people where other != person {
                if let known = latest[other], known >= mark.date { continue }
                latest[other] = mark.date
            }
        }
        return latest
    }

    private static func debts(from accumulator: LedgerAccumulator) -> [Debt] {
        var debts: [Debt] = []
        for (currency, table) in accumulator.pairs {
            var owed: DebtCycles.Owed = [:]
            for (pair, signed) in table where signed != 0 {
                let amount = Int64(clamping: signed.magnitude)
                if signed > 0 {
                    owed[pair.low, default: [:]][pair.high] = amount
                } else {
                    owed[pair.high, default: [:]][pair.low] = amount
                }
            }
            for (debtor, creditors) in DebtCycles.cancel(owed) {
                for (creditor, amount) in creditors {
                    debts.append(Debt(debtor: debtor, creditor: creditor, amount: Money(minorUnits: amount, currencyCode: currency)))
                }
            }
        }
        return debts.sorted { lhs, rhs in
            if lhs.amount.currencyCode != rhs.amount.currencyCode { return lhs.amount.currencyCode < rhs.amount.currencyCode }
            if lhs.debtor != rhs.debtor { return lhs.debtor < rhs.debtor }
            return lhs.creditor < rhs.creditor
        }
    }
}

/// One entry as `latestDates(sharedWith:)` needs it: when, and who was on it.
private struct EntryMark: Sendable {
    let date: Date
    let people: Set<PersonID>
}
