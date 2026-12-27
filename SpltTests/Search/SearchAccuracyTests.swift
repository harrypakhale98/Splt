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

    // MARK: Amounts with a currency

    @Test func currencyWordsAreTheOnesQuickAddKnows() {
        for (query, code) in [("over 50 kr", "SEK"), ("over 50 zł", "PLN"), ("over 500 rs", "INR"), ("over Rs 500", "INR"),
                              ("over 500 rmb", "CNY"), ("over 50 ₱", "PHP")] {
            let filter = parse(query)
            #expect(filter.minAmount != nil, "\(query)")
            #expect(filter.amountCurrency == code, "\(query)")
            #expect(filter.terms.isEmpty, "\(query)")
        }
        #expect(parse("over 50 kr", locale: "nb_NO").amountCurrency == "NOK")
        #expect(parse("over Rs 500 PKR").amountCurrency == "PKR")
        // the spaces are between the thousands
        #expect(parse("over Rs 2 500").minAmount == 2500 && parse("over Rs 2 500").terms.isEmpty)
        #expect(parse("over USD 1 250,50", locale: "de_DE").minAmount == Decimal(string: "1250.5"))
        // two currencies on one number
        #expect(parse("over €50 USD").minAmount == nil && parse("over CAD 50 USD").minAmount == nil)
        let between = parse("taxi between $10 and $20")
        #expect(between.minAmount == 10 && between.maxAmount == 20 && between.amountCurrency == "USD")
        // still a word to look for
        #expect(parse("over 50 top").terms == ["top"])
        #expect(parse("over 50 top").amountCurrency == nil)
    }

    @Test func anAmountMayStartOrEndWithAMark() {
        for query in ["over $.50", "over .50", "over €.50", "over $ .50", "over (.50)"] {
            #expect(parse(query).minAmount == Decimal(string: "0.5"), "\(query)")
        }
        #expect(parse("under $.50").maxAmount == Decimal(string: "0.5") && parse("under $.50").amountCurrency == "USD")
        let between = parse("between $.50 and $5")
        #expect(between.minAmount == Decimal(string: "0.5") && between.maxAmount == 5)
        for query in ["over 50+", "over +50", "over $50,-", "over 50.-", "over Rs.50"] {
            #expect(parse(query).minAmount == 50 && parse(query).terms.isEmpty, "\(query)")
        }
        // letters after the number are no mark
        #expect(parse("over 50k").minAmount != 50)
    }

    @Test func theSettingsCurrencyIsWhatADollarSignMeans() {
        func own(_ code: String, _ query: String) -> String? {
            NaturalSearchParser(
                people: [], now: now, calendar: calendar, locale: Locale(identifier: "en_US"), ownCurrency: code
            ).parse(query).amountCurrency
        }
        #expect(own("CAD", "over $50") == "CAD")
        #expect(own("CAD", "over 50 bucks") == "CAD")
        #expect(own("EUR", "over $50") == "USD")
        #expect(own("CAD", "over US$50") == "USD")
        #expect(own("CAD", "over 50") == nil)
    }

    @Test func theModelsAmountTakesItsCentsAndCurrencyFromTheQuestion() {
        func filter(_ query: String, min: Int = 0, max: Int = 0, locale: String = "en_US") -> SearchFilter {
            var reading = SearchIntentReading()
            reading.minimumAmount = min
            reading.maximumAmount = max
            return SearchIntentValidator(people: [me, sam], now: now, calendar: calendar, locale: Locale(identifier: locale))
                .filter(from: reading, query: query)
        }
        let euros = filter("anything pricier than €50", min: 50)
        #expect(euros.minAmount == 50 && euros.amountCurrency == "EUR")
        let cents = filter("all that cost less than 12,50 €", max: 12, locale: "de_DE")
        #expect(cents.maxAmount == Decimal(string: "12.5") && cents.amountCurrency == "EUR")
        #expect(filter("what cost up to 12.50", max: 13).maxAmount == Decimal(string: "12.5"))
        let both = filter("things from HK$20 up to HK$80", min: 20, max: 80)
        #expect(both.minAmount == 20 && both.maxAmount == 80 && both.amountCurrency == "HKD")
        // what 50 of an unknown currency is worth, or which of two is meant, can't be told
        #expect(!filter("anything pricier than ₿50", min: 50).isStructured)
        #expect(!filter("things from €20 up to $80", min: 20, max: 80).isStructured)
        // digits inside other text, and thousands apart
        #expect(filter("5000以上のランチ", min: 5000).minAmount == 5000)
        #expect(filter("plus que 1 000 pour le loyer", min: 1000).minAmount == 1000)
    }

    @Test func aNameTypedWithoutItsUmlautIsFound() {
        let juergen = Person(name: "Jürgen Müller")
        let parser = NaturalSearchParser(people: [me, sam, juergen], now: now, calendar: calendar, locale: Locale(identifier: "de_DE"))
        #expect(parser.parse("dinner with juergen").participant == juergen.id)
        #expect(parser.parse("juergen mueller paid").payer == juergen.id)
        #expect(parser.parse("dinner with jurgen").participant == juergen.id)
        var reading = SearchIntentReading()
        reading.withPerson = "Juergen"
        let validator = SearchIntentValidator(people: [me, sam, juergen], now: now, calendar: calendar)
        #expect(validator.filter(from: reading, query: "essen mit juergen").participant == juergen.id)
    }
}
