import Foundation
import Testing
@testable import Splt

@Suite("Currency catalog")
struct UICurrencyCatalogTests {
    private let english = Locale(identifier: "en_US")

    @Test func listsCommonCurrenciesWithNames() {
        let options = CurrencyCatalog.options(locale: english)
        let usd = options.first { $0.code == "USD" }
        #expect(usd?.name == "US Dollar")
        #expect(options.contains { $0.code == "EUR" })
        #expect(options.contains { $0.code == "JPY" })
    }

    @Test func namesFollowTheLocale() {
        #expect(CurrencyCatalog.name(for: "EUR", locale: Locale(identifier: "fr_FR")) == "euro")
    }

    @Test func unknownCodeFallsBackToCode() {
        #expect(CurrencyCatalog.name(for: "ZZZ", locale: english) == "ZZZ")
    }

    @Test func optionsAreSortedByName() {
        let names = CurrencyCatalog.options(locale: english).map(\.name)
        let sorted = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        #expect(names == sorted)
    }

    @Test func filterMatchesCodeAndNameIgnoringCase() {
        let options = CurrencyCatalog.options(locale: english)
        #expect(CurrencyCatalog.filter(options, query: "usd").contains { $0.code == "USD" })
        #expect(CurrencyCatalog.filter(options, query: "swiss").contains { $0.code == "CHF" })
        #expect(CurrencyCatalog.filter(options, query: "  ").count == options.count)
        #expect(CurrencyCatalog.filter(options, query: "qqqqqq").isEmpty)
    }

    /// The list opens on the choice made before, so its tick is always in sight.
    @Test func theChosenCurrencyComesFirstAndOnlyOnce() {
        let options = CurrencyCatalog.options(locale: english)
        let plain = CurrencySections(options: options, chosen: "USD", group: nil, isSearching: false)
        #expect(plain.chosen?.code == "USD")
        #expect(plain.group == nil)
        #expect(plain.rest.count == options.count - 1)
        #expect(!plain.rest.contains { $0.code == "USD" })

        let inGroup = CurrencySections(options: options, chosen: "USD", group: "EUR", isSearching: false)
        #expect(inGroup.chosen?.code == "USD")
        #expect(inGroup.group?.code == "EUR")
        #expect(inGroup.rest.count == options.count - 2)

        // one row, under its own heading, when they are the same
        let same = CurrencySections(options: options, chosen: "EUR", group: "EUR", isSearching: false)
        #expect(same.chosen == nil)
        #expect(same.group?.code == "EUR")

        let searching = CurrencySections(options: options, chosen: "USD", group: "EUR", isSearching: true)
        #expect(searching.chosen == nil && searching.group == nil)
        #expect(searching.rest == options)
    }
}
