import Foundation
import SpltCore
import Testing
@testable import Splt

/// Questions that used to narrow the results wrongly.
@Suite("Search accuracy")
struct SearchAccuracyTests {
    private let me = Person(name: "Me", kind: .me)
    private let sam = Person(name: "Sam Lee")
    /// Noon on 4 December 2026.
    private let now = Date(timeIntervalSince1970: 1_796_385_600)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func parse(_ query: String, locale: String = "en_US") -> SearchFilter {
        NaturalSearchParser(people: [me, sam], now: now, calendar: calendar, locale: Locale(identifier: locale)).parse(query)
    }

    @Test func comparisonsInOtherLanguagesAreRead() {
        let over = parse("über 50 Euro", locale: "de_DE")
        #expect(over.minAmount == 50)
        #expect(over.amountCurrency == "EUR")
        #expect(over.category == nil)
        #expect(parse("unter 12,50", locale: "de_DE").maxAmount == Decimal(string: "12.5"))
        #expect(parse("dîner plus de 50", locale: "fr_FR").minAmount == 50)
    }

    @Test func currencyWordsAreNotLeftAsWordsToMatch() {
        let euros = parse("under 50 euros")
        #expect(euros.maxAmount == 50)
        #expect(euros.amountCurrency == "EUR")
        #expect(euros.terms.isEmpty)
        let bucks = parse("under 20 bucks")
        #expect(bucks.amountCurrency == "USD")
        #expect(bucks.terms.isEmpty)
    }

    @Test func aPriceIsNotAYearAndSpacedThousandsAreOneNumber() {
        let rent = parse("rent 2000")
        #expect(rent.period == nil)
        #expect(rent.terms == ["2000"])
        #expect(parse("groceries 2025").period != nil)
        #expect(parse("taxi over 1 000", locale: "fr_FR").minAmount == 1000)
        let between = parse("taxi between 10 and 20")
        #expect(between.minAmount == 10 && between.maxAmount == 20)
    }

    @Test func whatDidIPaySetsThePayer() {
        let filter = parse("what did I pay last month")
        #expect(filter.payer == me.id)
        #expect(filter.terms.isEmpty)
    }

    @Test func theModelsMonthYearAndAmountsMustBeWritten() {
        let validator = SearchIntentValidator(people: [me, sam], now: now, calendar: calendar)
        var between = SearchIntentReading()
        between.month = 10
        between.minimumAmount = 10
        between.maximumAmount = 20
        let taxi = validator.filter(from: between, query: "taxi between 10 and 20")
        #expect(taxi.period == nil)
        #expect(taxi.minAmount == 10 && taxi.maxAmount == 20)

        var over = SearchIntentReading()
        over.minimumAmount = 51
        #expect(validator.filter(from: over, query: "dîner plus de 50").minAmount == nil)

        var christmas = SearchIntentReading()
        christmas.month = 12
        christmas.year = 2026
        #expect(validator.filter(from: christmas, query: "what did I pay for last christmas").period == nil)

        var march = SearchIntentReading()
        march.month = 3
        #expect(validator.filter(from: march, query: "Essen im März").period != nil)
        #expect(validator.filter(from: march, query: "ラーメン 3月").period != nil)
    }
}
