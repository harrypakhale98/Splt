import Foundation
import SpltCore
import Testing
@testable import Splt

/// The share sheet's amount and currency, which the extension takes from `PaymentEntry`.
@Suite("Share sheet amount and currency")
struct PaymentEntryTests {
    private let english = Locale(identifier: "en_US")

    @Test func anAmountTheFormRefusesIsNeverReadAsThousands() {
        #expect(PaymentEntry.amount("12.345", currencyCode: "USD", locale: english) == nil)
        #expect(PaymentEntry.amount("12,345", currencyCode: "EUR", locale: Locale(identifier: "de_DE")) == nil)
        // three decimals are right in Kuwait, and a comma does group thousands here
        #expect(PaymentEntry.amount("12.345", currencyCode: "KWD", locale: english) == Money(minorUnits: 12_345, currencyCode: "KWD"))
        #expect(PaymentEntry.amount("12,345", currencyCode: "USD", locale: english) == usdAmount(1_234_500))
        // nothing to pay is no payment
        for text in ["", " ", "0", "0.00", "-12", "-", "12.5.0", "dinner"] {
            #expect(PaymentEntry.amount(text, currencyCode: "USD", locale: english) == nil, "\(text)")
        }
    }

    @Test(arguments: ["en_US", "de_DE", "fr_FR", "de_CH", "en_IN", "pt_BR", "ar_EG", "sv_SE"])
    func readsWhatIsTypedAsTheFormDoes(_ id: String) {
        let locale = Locale(identifier: id)
        for code in ["USD", "JPY", "KWD"] {
            for text in ["12.50", "12,50", "12.345", "12,345", "1.234,50", "1,234.50", "1 234,50", "1,23,456", "$12", " 7 ", "12.-"] {
                #expect(
                    PaymentEntry.amount(text, currencyCode: code, locale: locale) == AmountInput.money(text, currencyCode: code, locale: locale),
                    "\(text) \(code)"
                )
            }
            // an amount read from a text or screenshot is written into the field, and has to come back the same
            for units: Int64 in [5, 1_250, 12_345, 1_234_567, 123_456_789] {
                let found = Money(minorUnits: units, currencyCode: code)
                #expect(PaymentEntry.amount(found.plainString(locale: locale), currencyCode: code, locale: locale) == found, "\(units) \(code)")
            }
        }
    }

    @Test func startsInTheDefaultCurrencySetInSplt() {
        let shared = isolatedDefaults()
        #expect(PaymentEntry.startingCurrency(in: shared, region: "USD") == "USD")
        PaymentEntry.saveDefaultCurrency("EUR", in: shared)
        #expect(PaymentEntry.startingCurrency(in: shared, region: "USD") == "EUR")
        // never chosen, or no longer: the region's again, as in the app
        PaymentEntry.saveDefaultCurrency(nil, in: shared)
        #expect(PaymentEntry.startingCurrency(in: shared, region: "USD") == "USD")
    }
}
