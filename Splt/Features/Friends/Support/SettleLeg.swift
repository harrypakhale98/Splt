import Foundation
import SpltCore

/// One payment that would square you with a friend inside one group and currency.
struct SettleLeg: Identifiable, Hashable, Sendable {
    var groupID: GroupID
    var groupName: String
    var debt: Debt
    /// True when you are the one who owes.
    var youOwe: Bool
    /// True for the hidden group behind a friend.
    var isDirect = false

    var id: String { "\(groupID)-\(debt.amount.currencyCode)" }

    var route: SettleRoute { SettleRoute(groupID: groupID, debts: [debt]) }

    /// Builds the legs from a friend's per group balance. Positive amounts mean the friend owes you.
    static func make(
        from byGroup: [GroupAmounts], friend: PersonID, me: PersonID, groups: [GroupID: SplitGroup]
    ) -> [SettleLeg] {
        let names = displayNames(of: Array(groups.values))
        return byGroup.flatMap { entry -> [SettleLeg] in
            let name = names[entry.groupID] ?? String(localized: "Group")
            let isDirect = groups[entry.groupID]?.kind == .friend
            return entry.amounts.compactMap { amount in
                guard !amount.isZero else { return nil }
                let magnitude = Money(minorUnits: abs(amount.minorUnits), currencyCode: amount.currencyCode)
                let debt = amount.isPositive
                    ? Debt(debtor: friend, creditor: me, amount: magnitude)
                    : Debt(debtor: me, creditor: friend, amount: magnitude)
                return SettleLeg(groupID: entry.groupID, groupName: name, debt: debt, youOwe: amount.isNegative, isDirect: isDirect)
            }
        }
    }

    /// The groups a reminder can name: those where the friend owes you. None when you owe them in any
    /// group, because the reminder asks for the net across every group, which no one group explains.
    static func groupNamesForReminder(_ legs: [SettleLeg]) -> [String] {
        guard !legs.contains(where: \.youOwe) else { return [] }
        var seen = Set<String>()
        // the friend reads it, and never knew them as anyone they were merged with
        return legs.map { $0.isDirect ? directName : $0.groupName }.filter { seen.insert($0).inserted }
    }

    private static var directName: String { String(localized: "Direct expenses") }

    /// The hidden two person group behind a friend is shown as direct expenses.
    static func displayName(of group: SplitGroup) -> String {
        group.kind == .friend ? directName : group.name
    }

    /// The same for all your groups at once, telling apart two hidden groups with the same friend. Merging
    /// two people you had direct expenses with leaves both. Expenses and payments can't move from one group
    /// to another, so each keeps its own row and says who it was made for.
    static func displayNames(of groups: [SplitGroup]) -> [GroupID: String] {
        var names = Dictionary(groups.map { ($0.id, displayName(of: $0)) }, uniquingKeysWith: { first, _ in first })
        let direct = Dictionary(grouping: groups.filter { $0.kind == .friend && $0.memberIDs.count == 2 }) { Set($0.memberIDs) }
        for same in direct.values where same.count > 1 {
            let made = same.map(\.name.tidied)
            let areDistinct = !made.contains("") && Set(made.map(\.matchKey)).count == made.count
            // the oldest first, so a number stays with its group
            let byAge = same.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
            for (index, group) in byAge.enumerated() {
                let label = areDistinct ? group.name.tidied : (index + 1).formatted()
                names[group.id] = String(localized: "Direct expenses (\(label))")
            }
        }
        return names
    }
}

/// A request to settle with a friend. The flow asks which group when there is more than one.
struct SettleRequest: Identifiable, Hashable, Sendable {
    let id = UUID()
    var friendName: String
    var legs: [SettleLeg]
}
