import Foundation
import SpltCore

/// Turns a payment into an expense you paid, split the way the group usually splits.
@MainActor
struct PaymentSplitter {
    let services: DataServices
    /// Where the group you used last is remembered.
    var defaults: UserDefaults = .standard

    func split(_ payment: PendingPayment, into group: SplitGroup, category: ExpenseCategory?) throws -> Expense {
        let me = try services.people.me() ?? services.people.ensureMe(name: String(localized: "You"))
        let expense = Expense(
            groupID: group.id,
            title: payment.merchant,
            total: payment.amount,
            date: payment.date,
            category: category ?? PaymentScorer.kind(of: payment) ?? .general,
            payers: [me.id: payment.amount],
            split: Self.definition(for: group)
        )
        try services.expenses.add(expense)
        // not the payment's currency, which nobody was shown as the one to go on in
        LastUsedStore(defaults: defaults).rememberGroup(group)
        return expense
    }

    /// The group's default split for its members today, or an equal split when it has none that still works. Only
    /// members share the cost, as in the form: you can pay for a group you are no longer in and owe nothing.
    static func definition(for group: SplitGroup) -> SplitDefinition {
        guard let resolved = group.defaultSplit?.resolved(for: group.memberIDs) else {
            return .equal(participants: Set(group.memberIDs))
        }
        switch resolved.method {
        case .equal: return .equal(participants: Set(resolved.participants))
        case .percentages: return .percentages(basisPoints: resolved.weights)
        case .shares: return .shares(weights: resolved.weights)
        }
    }
}
