import Foundation
import SpltCore

/// The work behind the intents, kept apart from the App Intents types so it can be tested.
@MainActor
struct IntentActions {
    enum Failure: Error, Equatable {
        case noGroup
        case badAmount
        case unknownFriend
        case unknownGroup
        case saveFailed
    }

    struct AddedExpense: Equatable {
        var title: String
        var amount: Money
        var groupName: String
        /// It went in your direct group with one friend, whose name `groupName` is.
        var isWithFriend = false

        /// What Siri says: "with Sam" for a friend, as the app says it, and "to Lisbon" for a group.
        func sentence(locale: Locale = .current) -> String {
            let total = MoneyFormatting.magnitudeString(amount, locale: locale)
            return isWithFriend
                ? String(localized: "Added \(title), \(total), with \(groupName).")
                : String(localized: "Added \(title), \(total), to \(groupName).")
        }
    }

    let services: DataServices
    var now: @Sendable () -> Date = { Date() }
    var leftGroups = LeftGroupsStore()
    /// Where the group and currency you used last are remembered.
    var defaults: UserDefaults = .standard
    /// Finds the category, as the form does.
    var categories: any CategorySuggesting = CategorySuggester()

    // MARK: The group or friend chosen

    /// What to pass on for the group and friend an intent was given. One that was chosen and can't be found any more
    /// fails, since going on without it would use the group you used last, or say your balance overall. With both,
    /// the group wins.
    static func chosen(group: GroupEntity?, friend: FriendEntity?) throws -> (group: UUID?, friend: UUID?) {
        if let group {
            guard !group.isMissing else { throw Failure.unknownGroup }
            return (group.id, nil)
        }
        guard friend?.isMissing != true else { throw Failure.unknownFriend }
        return (nil, friend?.id)
    }

    // MARK: Add expense

    /// Records an expense you paid, split the group's usual way and in the currency you used last there, as the
    /// form does. With one friend it goes in your direct group with them. With neither, it goes in the group you
    /// used last. With both, the group wins, as in `balanceSentence`.
    @discardableResult
    func addExpense(title: String, amount: Double, group: UUID?, friend: UUID?) async throws -> AddedExpense {
        let cleaned = title.tidied
        let me = try services.people.me() ?? services.people.ensureMe(name: String(localized: "You"))
        let lastUsed = LastUsedStore(defaults: defaults), date = now()
        func total(in group: SplitGroup) throws -> Money {
            guard let total = IntentAmount.money(from: amount, currencyCode: lastUsed.startingCurrency(for: group, now: date)) else {
                throw Failure.badAmount
            }
            return total
        }
        let chosen = try targetGroup(group: group, friend: friend)
        _ = try total(in: chosen)
        // only once the rest is known to work, since the language model can take seconds. Setting it on the saved
        // expense instead would show everyone in the group an edit.
        let category = await category(for: cleaned)
        // the group can change or go in those seconds, so it is read again
        guard let target = try services.groups.group(id: chosen.id) else { throw Failure.unknownGroup }
        let total = try total(in: target)
        let expense = Expense(
            groupID: target.id,
            title: cleaned.isEmpty ? String(localized: "Expense") : cleaned,
            total: total,
            date: date,
            category: category ?? .general,
            paidBy: me.id,
            split: PaymentSplitter.definition(for: target)
        )
        do {
            try services.expenses.add(expense)
        } catch {
            throw Failure.saveFailed
        }
        // Siri says the currency only once it is saved, so it doesn't become the one to go on in
        lastUsed.rememberGroup(target)
        // an expense with a friend is said to be with them, not in "Direct expenses"
        return AddedExpense(
            title: expense.title, amount: total, groupName: SplitTargetName.of(target, services: services),
            isWithFriend: target.kind == .friend
        )
    }

    /// What the form fills in for this title. Nil when it says too little or nothing fits.
    private func category(for title: String) async -> ExpenseCategory? {
        guard title.count >= 3 else { return nil }
        return await categories.suggest(title: title, merchant: nil).map { ExpenseCategory($0.category) }
    }

    private func targetGroup(group: UUID?, friend: UUID?) throws -> SplitGroup {
        if let group {
            guard let found = try services.groups.group(id: GroupID(rawValue: group)) else { throw Failure.unknownGroup }
            return found
        }
        if let friend {
            let id = PersonID(rawValue: friend)
            guard try services.people.person(id: id) != nil else { throw Failure.unknownFriend }
            let groupID = try DirectGroupResolver.group(with: id, services: services)
            guard let found = try services.groups.group(id: groupID) else { throw Failure.noGroup }
            return found
        }
        let groups = try services.groups.groups(includeArchived: false)
        let lastUsed = defaults.string(forKey: ExpenseFormModel.lastGroupKey) ?? ""
        guard let id = AddExpenseLauncher.startingGroup(among: groups, lastUsed: lastUsed, left: leftGroups),
              let found = groups.first(where: { $0.id == id }) else { throw Failure.noGroup }
        return found
    }

    // MARK: Balance

    /// One sentence about what is owed in a group, with a friend, or overall. With both a group and a friend,
    /// the group wins, as in `addExpense`, and as the Shortcuts editor shows it. It ends by saying when expenses are
    /// left out, as the group's own screen does.
    func balanceSentence(friend: UUID?, group: UUID?, locale: Locale = .current) throws -> String {
        if let group {
            let id = GroupID(rawValue: group)
            guard let found = try services.groups.group(id: id), let me = try services.people.me() else { throw Failure.unknownGroup }
            let balances = try services.groups.balances(for: id)
            // as the group's own screen: pair by pair when the group does not simplify, so a debt and a credit
            // that cancel are both said rather than "settled up"
            let totals = BalanceTotals(amounts: balances.settlingAmounts(for: me.id))
            let amounts = try totals.owedToYou + totals.youOwe.map { try $0.negated() }
            let newer = (try? services.environment.unreadableExpenseCount(inGroup: id)) ?? 0
            return Self.groupSentence(name: found.name, amounts: amounts, locale: locale)
                + Self.leftOut(uncounted: Self.uncounted(in: balances.ledger), newer: newer)
        }
        if let friend {
            let id = PersonID(rawValue: friend)
            guard let person = try services.people.person(id: id) else { throw Failure.unknownFriend }
            let balance = try services.people.friendBalance(with: id)
            // what cancels across groups is still owed in each, so it is said both ways rather than "settled up"
            let byGroup = BalanceTotals(amounts: balance.byGroup.flatMap(\.amounts))
            let amounts = try balance.total.isEmpty ? byGroup.owedToYou + byGroup.youOwe.map { try $0.negated() } : balance.total
            let newer = (try? services.people.unreadableExpenseCount(sharedWith: id)) ?? 0
            return Self.sentence(about: person.name, amounts: amounts, locale: locale)
                + Self.leftOut(uncounted: uncounted(sharedWith: id), newer: newer)
        }
        services.friendsStore.refresh()
        let totals = services.friendsStore.totals
        let position = NetPosition(owedToYou: totals.owedToYou, youOwe: totals.youOwe, unitValues: services.rates.snapshot.unitValues())
        return Self.overallSentence(totals, position: position, locale: locale)
            + Self.leftOut(uncounted: uncounted(sharedWith: nil), newer: services.friendsStore.unreadableCount)
    }

    /// Expenses that don't add up in the groups you share with this friend, or in all of yours when nil. Which groups
    /// those are goes by the same rule as `unreadableExpenseCount(sharedWith:)`. A group that can't be read counts none,
    /// so the balance is still said.
    private func uncounted(sharedWith friend: PersonID?) -> Int {
        guard let me = try? services.people.me(), let groups = try? services.groups.groups(includeArchived: true) else { return 0 }
        let pair: Set<PersonID> = friend.map { [me.id, $0] } ?? [me.id]
        return groups.reduce(0) { count, group in
            guard let ledger = try? services.environment.ledger(forGroup: group.id),
                  pair.isSubset(of: ledger.people.union(group.memberIDs)) else { return count }
            return count + Self.uncounted(in: ledger)
        }
    }

    /// The expenses a ledger skips, such as one whose payers don't add up to its total.
    private static func uncounted(in ledger: Ledger) -> Int {
        ledger.issues.count { if case .expense = $0 { true } else { false } }
    }

    /// What a balance leaves out, said after it: expenses that don't add up, in the words the group's screen uses, then
    /// those from a newer version of Splt. Empty when everything is counted.
    private static func leftOut(uncounted: Int, newer: Int) -> String {
        var notes: [String] = []
        if uncounted == 1 {
            notes.append(String(localized: "One expense can't be counted. Open it to check it."))
        } else if uncounted > 1 {
            notes.append(String(localized: "\(uncounted) expenses can't be counted. Open them to check them."))
        }
        if newer == 1 {
            notes.append(String(localized: "One expense from a newer version of Splt isn't counted yet. Update Splt to see it."))
        } else if newer > 1 {
            notes.append(String(localized: "\(newer) expenses from a newer version of Splt aren't counted yet. Update Splt to see them."))
        }
        return notes.map { " " + $0 }.joined()
    }

    static func sentence(about name: String, amounts: [Money], locale: Locale) -> String {
        let owed = list(amounts.filter(\.isPositive), locale: locale)
        let owing = list(amounts.filter(\.isNegative).map(Self.magnitude), locale: locale)
        switch (owed.isEmpty, owing.isEmpty) {
        case (true, true): return String(localized: "You and \(name) are settled up.")
        case (false, true): return String(localized: "\(name) owes you \(owed).")
        case (true, false): return String(localized: "You owe \(name) \(owing).")
        case (false, false): return String(localized: "\(name) owes you \(owed), and you owe \(name) \(owing).")
        }
    }

    static func groupSentence(name: String, amounts: [Money], locale: Locale) -> String {
        let owed = list(amounts.filter(\.isPositive), locale: locale)
        let owing = list(amounts.filter(\.isNegative).map(Self.magnitude), locale: locale)
        switch (owed.isEmpty, owing.isEmpty) {
        case (true, true): return String(localized: "You're settled up in \(name).")
        case (false, true): return String(localized: "In \(name), you're owed \(owed).")
        case (true, false): return String(localized: "In \(name), you owe \(owing).")
        case (false, false): return String(localized: "In \(name), you're owed \(owed) and owe \(owing).")
        }
    }

    /// Leads with where you stand overall, as the Friends tab hero does, then the two sides.
    static func overallSentence(_ totals: BalanceTotals, position: NetPosition? = nil, locale: Locale) -> String {
        let owed = list(totals.owedToYou, locale: locale)
        let owing = list(totals.youOwe, locale: locale)
        let position = position ?? NetPosition(owedToYou: totals.owedToYou, youOwe: totals.youOwe)
        switch (owed.isEmpty, owing.isEmpty) {
        case (true, true): return String(localized: "You're settled up.")
        case (false, true): return String(localized: "You're owed \(owed).")
        case (true, false): return String(localized: "You owe \(owing).")
        case (false, false):
            guard let primary = position.primary else {
                return String(localized: "You're even: friends owe you \(owed), and you owe \(owing).")
            }
            let net = MoneyFormatting.magnitudeString(primary, locale: locale)
            let lead = primary.isPositive ? String(localized: "You're owed \(net) overall.") : String(localized: "You owe \(net) overall.")
            return lead + " " + String(localized: "Friends owe you \(owed), and you owe \(owing).")
        }
    }

    private static func magnitude(_ money: Money) -> Money {
        Money(minorUnits: abs(money.minorUnits), currencyCode: money.currencyCode)
    }

    private static func list(_ amounts: [Money], locale: Locale) -> String {
        ListFormatter.localizedString(byJoining: amounts.map { MoneyFormatting.magnitudeString($0, locale: locale) })
    }
}

enum IntentAmount {
    /// An amount typed or spoken as a number, rounded to the currency's smallest unit. Nil if it is not a positive amount.
    static func money(from value: Double, currencyCode: String) -> Money? {
        guard value.isFinite, value > 0, value < 1e12 else { return nil }
        let exponent = Currency.minorUnitExponent(for: currencyCode)
        guard let parsed = Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var scaled = parsed * Decimal(sign: .plus, exponent: exponent, significand: 1)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        let units = NSDecimalNumber(decimal: rounded).int64Value
        guard units > 0 else { return nil }
        return Money(minorUnits: units, currencyCode: currencyCode)
    }
}
