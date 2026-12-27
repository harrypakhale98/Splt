import Foundation
import SpltCore

/// A payment typed into the share sheet: the currency it starts in, and how the amount is read. It is here and not
/// in the extension so the app can save its Default Currency for it, and the tests can reach it.
enum PaymentEntry {
    /// The app's Default Currency, copied to where the extensions can read it.
    static let defaultCurrencyKey = "inbox.defaultCurrency"

    /// Called by the app. Nil when none was chosen, so the share sheet follows the iPhone's region as the app does.
    static func saveDefaultCurrency(_ code: String?, in shared: UserDefaults = PaymentInboxFile.sharedDefaults) {
        guard shared.string(forKey: defaultCurrencyKey) != code else { return }
        shared.set(code, forKey: defaultCurrencyKey)
    }

    /// The currency the sheet starts in until a payment is read or another is picked: the Default Currency set in
    /// Splt, or the region's. What a "$" or a bare number means in a text or screenshot is the reader's to say, and
    /// it goes by the region alone.
    static func startingCurrency(
        in shared: UserDefaults = PaymentInboxFile.sharedDefaults, region: String = PaymentAmount.localCurrencyCode
    ) -> String {
        shared.string(forKey: defaultCurrencyKey) ?? region
    }

    /// The amount as the expense form reads it. Nil for one it refuses, such as "12.345" in dollars, which must
    /// never be taken for twelve thousand.
    static func amount(_ text: String, currencyCode: String, locale: Locale = .current) -> Money? {
        guard let typed = try? MoneyParser.parse(text, currencyCode: currencyCode, locale: locale, allowNegative: false),
              typed.isPositive else { return nil }
        return typed
    }
}
