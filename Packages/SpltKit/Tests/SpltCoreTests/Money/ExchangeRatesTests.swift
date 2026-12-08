import Foundation
import Testing
@testable import SpltCore

@Suite("Exchange rates")
struct ExchangeRatesTests {
    private let rates = ExchangeRates(
        baseCurrency: "EUR",
        rates: ["USD": Decimal(string: "1.10")!, "JPY": 160, "KWD": Decimal(string: "0.33")!, "GBP": Decimal(string: "0.85")!]
    )


    @Test func rateFromBaseAndToBase() {
        #expect(rates.rate(from: "EUR", to: "USD") == Decimal(string: "1.10"))
        #expect(rates.rate(from: "USD", to: "EUR") == 1 / Decimal(string: "1.10")!)
        #expect(rates.rate(from: "USD", to: "USD") == 1)
    }

    @Test func crossRatesGoThroughTheBase() throws {
        let rate = try #require(rates.rate(from: "USD", to: "GBP"))
        #expect(rate == Decimal(string: "0.85")! / Decimal(string: "1.10")!)
    }

    @Test func unknownCurrenciesHaveNoRate() {
        #expect(rates.rate(from: "USD", to: "CAD") == nil)
        #expect(throws: ExchangeRatesError.missingRate(from: "CAD", to: "USD")) {
            try rates.convert(money(100, "CAD"), to: "USD")
        }
    }

    @Test func convertsBetweenDifferentExponents() throws {
        // 10.00 EUR is 11.00 USD, 1600 JPY and 3.300 KWD
        #expect(try rates.convert(money(1000, "EUR"), to: "USD") == money(1100, "USD"))
        #expect(try rates.convert(money(1000, "EUR"), to: "JPY") == money(1600, "JPY"))
        #expect(try rates.convert(money(1000, "EUR"), to: "KWD") == money(3300, "KWD"))
        #expect(try rates.convert(money(1600, "JPY"), to: "EUR") == money(1000, "EUR"))
        #expect(try rates.convert(money(3300, "KWD"), to: "EUR") == money(1000, "EUR"))
    }

    @Test func sameCurrencyIsUnchanged() throws {
        #expect(try rates.convert(money(12_345, "USD"), to: "usd") == money(12_345, "USD"))
    }

    @Test func roundsHalfAwayFromZero() throws {
        let half = ExchangeRates(baseCurrency: "USD", rates: ["EUR": Decimal(string: "0.5")!])
        #expect(try half.convert(money(5, "USD"), to: "EUR") == money(3, "EUR"))
        #expect(try half.convert(money(-5, "USD"), to: "EUR") == money(-3, "EUR"))
        #expect(try half.convert(money(4, "USD"), to: "EUR") == money(2, "EUR"))
    }

    @Test func exactHalvesRoundAwayFromZeroThroughDividedRates() throws {
        // 0.27 USD is exactly 0.215 GBP through the base, and 42 paise exactly half a cent at 84 to the dollar
        let table = ExchangeRates(baseCurrency: "EUR", rates: ["USD": Decimal(string: "1.08")!, "GBP": Decimal(string: "0.86")!])
        #expect(try table.convert(money(27, "USD"), to: "GBP") == money(22, "GBP"))
        #expect(try table.convert(money(-27, "USD"), to: "GBP") == money(-22, "GBP"))
        let pinned = ExchangeRates(baseCurrency: "EUR", rates: [:], pinned: [PinnedRate(from: "USD", to: "INR", rate: 84)])
        #expect(try pinned.convert(money(42, "INR"), to: "USD") == money(1, "USD"))
        #expect(try pinned.convert(money(1218, "INR"), to: "USD") == money(15, "USD"))
    }

    @Test func pinnedRatesWinAndWorkBothWays() throws {
        let pinned = ExchangeRates(
            baseCurrency: "EUR",
            rates: ["USD": Decimal(string: "1.10")!],
            pinned: [PinnedRate(from: "EUR", to: "USD", rate: 2)]
        )
        #expect(pinned.rate(from: "EUR", to: "USD") == 2)
        #expect(pinned.rate(from: "USD", to: "EUR") == Decimal(string: "0.5"))
        #expect(try pinned.convert(money(1000, "EUR"), to: "USD") == money(2000, "USD"))
    }

    @Test func nonPositiveRatesAreIgnored() {
        let broken = ExchangeRates(baseCurrency: "EUR", rates: ["USD": 0])
        #expect(broken.rate(from: "EUR", to: "USD") == nil)
        #expect(broken.rate(from: "USD", to: "EUR") == nil)
    }

    @Test func aRateTooLargeForDecimalThrowsInsteadOfGivingAnAmount() {
        let rates = ExchangeRates(baseCurrency: "EUR", rates: ["USD": Decimal(string: "1e120")!, "JPY": Decimal(string: "1e-120")!])
        let amount = money(9_000_000_000_000_000_000, "JPY")
        #expect(throws: ExchangeRatesError.overflow) { try rates.convert(amount, to: "USD") }
    }

    @Test func codableRoundTrip() throws {
        let value = ExchangeRates(
            baseCurrency: "eur",
            rates: ["usd": Decimal(string: "1.0875")!],
            pinned: [PinnedRate(from: "gbp", to: "usd", rate: Decimal(string: "1.25")!)],
            asOf: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let decoded = try JSONDecoder().decode(ExchangeRates.self, from: JSONEncoder().encode(value))
        #expect(decoded == value)
        #expect(decoded.baseCurrency == "EUR")
        #expect(decoded.rates["USD"] == Decimal(string: "1.0875"))
    }
}
