import Foundation
import SpltCore

/// The group you added an expense to last, and the currency you used last in each group, so the next one starts
/// there. Everything that adds an expense of yours remembers the group: the form, To Split and Siri. Only the form
/// remembers the currency, since only there do you see it before you save. Kept on this device.
struct LastUsedStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Remembers the group an expense was just added to. Your direct group with a friend is not, since a new
    /// expense never starts there, and the group used before it would be forgotten.
    func rememberGroup(_ group: SplitGroup) {
        guard group.kind != .friend else { return }
        defaults.set(group.id.description, forKey: ExpenseFormModel.lastGroupKey)
    }

    /// Remembers the currency chosen in the form. The group's own is not stored, so a group whose currency
    /// changes later is not held to the old one.
    func rememberCurrency(_ code: String, in group: SplitGroup) {
        let key = ExpenseFormModel.lastCurrencyKey(for: group.id)
        if code == group.currencyCode {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(code, forKey: key)
        }
    }

    /// The currency a new expense in `group` starts in: the one the last expense the form added there used,
    /// so a trip abroad does not cost a currency change on every expense, else the group's own.
    func startingCurrency(for group: SplitGroup, now: Date) -> String {
        // once a trip group's last day is over, its expenses start in the group's own currency again
        if group.kind == .trip, let end = group.tripEnd,
           let after = Calendar.current.date(byAdding: .day, value: 1, to: TripDay.startOfDay(end)),
           now >= after {
            return group.currencyCode
        }
        return defaults.string(forKey: ExpenseFormModel.lastCurrencyKey(for: group.id)) ?? group.currencyCode
    }
}
