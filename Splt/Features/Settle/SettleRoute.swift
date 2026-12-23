import Foundation
import SpltCore

/// What to settle, handed from the group screens to whichever sheet records the payment.
struct SettleRoute: Identifiable, Hashable, Sendable {
    let id = UUID()
    var groupID: GroupID
    /// One debt when someone tapped a row, or every debt you are in for Settle Up on a group.
    var debts: [Debt]
}

extension Debt {
    /// Whether this person pays it or is paid by it.
    func involves(_ person: PersonID) -> Bool {
        debtor == person || creditor == person
    }
}
