import Foundation
import Testing
@testable import SpltCore

@Suite("Money parser")
struct MoneyParserTests {
    private let us = Locale(identifier: "en_US")
    private let germany = Locale(identifier: "de_DE")
    private let france = Locale(identifier: "fr_FR")
    private let swiss = Locale(identifier: "de_CH")

    private func parse(_ text: String, _ code: String = "USD", _ locale: Locale? = nil) throws -> Int64 {
        try MoneyParser.parse(text, currencyCode: code, locale: locale ?? us).minorUnits
    }

    @Test func plainNumbers() throws {
        #expect(try parse("12") == 1200)
        #expect(try parse("12.5") == 1250)
        #expect(try parse("12.50") == 1250)
        #expect(try parse("0.07") == 7)
        #expect(try parse(".5") == 50)
        #expect(try parse("12.") == 1200)
        #expect(try parse("0") == 0)
        #expect(try parse("007.25") == 725)
    }

    @Test func commaAsDecimalSeparator() throws {
        #expect(try parse("12,50") == 1250)
        #expect(try parse("12,5") == 1250)
        #expect(try parse("0,99") == 99)
        #expect(try parse("12,50", "EUR", germany) == 1250)
        #expect(try parse("12,5", "EUR", germany) == 1250)
    }

    @Test func thousandsSeparators() throws {
        #expect(try parse("1,234.50") == 123_450)
        #expect(try parse("1,234,567.89") == 123_456_789)
        #expect(try parse("1.234,50", "EUR", germany) == 123_450)
        #expect(try parse("1.234.567,89", "EUR", germany) == 123_456_789)
        #expect(try parse("1,234") == 123_400)
        #expect(try parse("1.234", "EUR", germany) == 123_400)
        #expect(try parse("1,234,567") == 123_456_700)
    }

    @Test func indianGrouping() throws {
        #expect(try parse("1,23,456.50", "INR") == 12_345_650)
    }

    @Test func spaceAndApostropheGrouping() throws {
        #expect(try parse("1 234,56", "EUR", france) == 123_456)
        #expect(try parse("1\u{202F}234,56", "EUR", france) == 123_456)
        #expect(try parse("1\u{00A0}234.56") == 123_456)
        #expect(try parse("1'234.50", "CHF", swiss) == 123_450)
        #expect(try parse("1\u{2019}234.50", "CHF", swiss) == 123_450)
        #expect(try parse("12 345 678") == 1_234_567_800)
    }

    @Test func lonelySeparatorFollowsTheLocale() throws {
        #expect(try parse("1.234", "KWD", us) == 1_234)
        #expect(try parse("1,234", "KWD", us) == 1_234_000)
        #expect(try parse("1,234", "KWD", germany) == 1_234)
        #expect(try parse("0.500", "KWD") == 500)
    }

    @Test func zeroDecimalCurrencies() throws {
        #expect(try parse("1234", "JPY") == 1234)
        #expect(try parse("1,234", "JPY") == 1234)
        #expect(try parse("1.234", "JPY", germany) == 1234)
        #expect(try parse("12.0", "JPY") == 12)
        #expect(try parse("\u{00A5}1,234,567", "JPY") == 1_234_567)
        #expect(throws: MoneyParseError.tooManyFractionDigits) { try parse("12.5", "JPY") }
        #expect(throws: MoneyParseError.tooManyFractionDigits) { try parse("12,50", "KRW") }
    }

    @Test func threeDecimalCurrencies() throws {
        #expect(try parse("1.5", "KWD") == 1_500)
        #expect(try parse("12.345", "BHD") == 12_345)
        #expect(throws: MoneyParseError.tooManyFractionDigits) { try parse("12.3456", "KWD") }
    }

    @Test func tooManyDecimalsIsRejectedButTrailingZerosAreFine() throws {
        #expect(throws: MoneyParseError.tooManyFractionDigits) { try parse("12.505") }
        #expect(throws: MoneyParseError.tooManyFractionDigits) { try parse("12,505", "USD", germany) }
        #expect(try parse("12.500") == 1250)
        #expect(try parse("12.5000000") == 1250)
    }

    @Test func aDashForNoCentsIsNotAMinus() throws {
        #expect(try parse("12.-", "CHF", swiss) == 1200)
        #expect(try parse("Fr. 12.\u{2013}", "CHF", swiss) == 1200)
        #expect(try parse("12,-", "EUR", germany) == 1200)
        #expect(try parse("-12.-", "CHF", swiss) == -1200)
        #expect(try parse("12.50-", "CHF", swiss) == -1250)
        #expect(try parse("12-", "CHF", swiss) == -1200)
    }

    @Test func ignoresSymbolsAndCodes() throws {
        #expect(try parse("$12.50") == 1250)
        #expect(try parse("$ 12.50") == 1250)
        #expect(try parse("12.50 USD") == 1250)
        #expect(try parse("USD 12.50") == 1250)
        #expect(try parse("12,50 \u{20AC}", "EUR", germany) == 1250)
        #expect(try parse("\u{20AC}1.234,50", "EUR", germany) == 123_450)
        #expect(try parse("  12.50  ") == 1250)
        #expect(try parse("Rs. 12.50", "INR") == 1250)
        #expect(try parse("Rs.12", "INR") == 1200)
    }

    @Test func symbolsStartingWithOneLetter() throws {
        #expect(try parse("A$12.50", "AUD") == 1250)
        #expect(try parse("R$12.50", "BRL") == 1250)
        #expect(try parse("R$ 12,50", "BRL", Locale(identifier: "pt_BR")) == 1250)
        #expect(try parse("R 50,00", "ZAR", Locale(identifier: "en_ZA")) == 5000)
        #expect(throws: MoneyParseError.invalidFormat) { try parse("1.5k") }
        #expect(throws: MoneyParseError.invalidFormat) { try parse("5k") }
    }

    @Test func negativeAmounts() throws {
        #expect(try parse("-12.50") == -1250)
        #expect(try parse("-$12.50") == -1250)
        #expect(try parse("$-12.50") == -1250)
        #expect(try parse("12.50-") == -1250)
        #expect(try parse("(12.50)") == -1250)
        #expect(try parse("\u{2212}12.50") == -1250)
        #expect(try parse("-0") == 0)
        #expect(try parse("+12.50") == 1250)
    }

    @Test func negativeCanBeForbidden() {
        #expect(throws: MoneyParseError.negativeNotAllowed) {
            try MoneyParser.parse("-5", currencyCode: "USD", locale: us, allowNegative: false)
        }
        #expect(throws: MoneyParseError.negativeNotAllowed) {
            try MoneyParser.parse("(5)", currencyCode: "USD", locale: us, allowNegative: false)
        }
    }

    @Test func nonAsciiDigits() throws {
        #expect(try parse("\u{0661}\u{0662}.\u{0665}") == 1250)
        #expect(try parse("\u{FF11}\u{FF12}") == 1200)
        // any script's decimal digits read, as on the website: Myanmar, Gujarati, mathematical bold
        #expect(try parse("\u{1041}\u{1042}") == 1200)
        #expect(try parse("\u{0AE7}\u{0AE8}.\u{0AEB}\u{0AE6}") == 1250)
        #expect(try parse("\u{1D7CF}\u{1D7D0}") == 1200)
    }

    @Test func emptyInput() {
        #expect(throws: MoneyParseError.empty) { try parse("") }
        #expect(throws: MoneyParseError.empty) { try parse("   ") }
    }

    @Test(arguments: [
        "abc", "$", "-", ".", ",", "12.3.4", "1,2,3", "1,23,4567", "12a5", "1.5k", "--5",
        "1,234.567,89", "12,50.30,10", "1 2 3", "0,500,000", "12 34", "5 %", "12.50!", "1,,234"
    ])
    func rejectsGarbage(text: String) {
        #expect(throws: MoneyParseError.self) { try parse(text) }
    }

    @Test func rejectsHugeAmounts() {
        #expect(throws: MoneyParseError.outOfRange) { try parse("99999999999999999999") }
        #expect(throws: MoneyParseError.outOfRange) { try parse("92233720368547758.08") }
        #expect(throws: MoneyParseError.outOfRange) { try parse("92233720368547758.07") }
        #expect(throws: MoneyParseError.outOfRange) { try parse("10000000000000.01") }
        #expect(throws: Never.self) { try parse("10000000000000") }
        #expect(throws: MoneyParseError.outOfRange) { try parse("1000000000000001", "JPY") }
        #expect(throws: Never.self) { try parse("1000000000000000", "JPY") }
    }

    @Test func directionMarksAreIgnored() throws {
        #expect(try parse("\u{200F}-12.50", "USD", Locale(identifier: "he_IL")) == -1250)
        #expect(try parse("\u{061C}-12.50", "USD", Locale(identifier: "ar_SA")) == -1250)
        #expect(try parse("12.50\u{200E}") == 1250)
    }

    @Test func plainStringRoundTripsInEveryLocale() throws {
        for identifier in Locale.availableIdentifiers {
            let locale = Locale(identifier: identifier)
            for code in ["USD", "JPY", "KWD"] {
                for units: Int64 in [-123_456, -1, 1_500, 123_456] {
                    let money = Money(minorUnits: units, currencyCode: code)
                    let parsed = try? MoneyParser.parse(money.plainString(locale: locale), currencyCode: code, locale: locale)
                    #expect(parsed == money, "\(identifier) \(code) \(units)")
                }
            }
        }
    }

    @Test func groupedAmountsParseInEveryLocale() throws {
        // Toki Pona groups digits in twos with spaces. It is refused rather than misread, and iOS does not offer it.
        for identifier in Locale.availableIdentifiers where !identifier.hasPrefix("tok") {
            let locale = Locale(identifier: identifier)
            for code in ["USD", "JPY", "KWD"] {
                let money = Money(minorUnits: 123_456_789, currencyCode: code)
                let text = money.decimalValue.formatted(.number.locale(locale).grouping(.automatic).precision(.fractionLength(money.exponent)))
                let parsed = try? MoneyParser.parse(text, currencyCode: code, locale: locale)
                #expect(parsed == money, "\(identifier) \(code) \(text)")
            }
        }
    }

    /// Some system versions group Geez with the Ethiopic letter wa, others with a comma. Both have to read.
    @Test func aLocalesOwnGroupingMarkIsRead() throws {
        let geez = MoneyParser.Separators(decimal: ".", grouping: "\u{12C8}")
        func parse(_ text: String, _ code: String) throws -> Int64 {
            try MoneyParser.parse(text, currencyCode: code, separators: geez).minorUnits
        }
        #expect(try parse("1\u{12C8}234\u{12C8}567.89", "USD") == 123_456_789)
        #expect(try parse("123\u{12C8}456\u{12C8}789", "JPY") == 123_456_789)
        #expect(try parse("123\u{12C8}456.789", "KWD") == 123_456_789)
        #expect(try parse("1\u{12C8}234", "USD") == 123_400)
        // the letter means nothing in a locale that does not group with it
        let english = MoneyParser.Separators(decimal: ".", grouping: ",")
        #expect(throws: MoneyParseError.self) {
            try MoneyParser.parse("1\u{12C8}234", currencyCode: "USD", separators: english)
        }
    }

    @Test func arabicGroupingIsNotReadAsADecimal() throws {
        let arabic = Locale(identifier: "ar_SA")
        #expect(try parse("\u{0661}\u{066C}\u{0662}\u{0663}\u{0664}", "KWD", arabic) == 1_234_000)
        #expect(try parse("\u{0661}\u{066C}\u{0662}\u{0663}\u{0664}", "USD", arabic) == 123_400)
        #expect(try parse("\u{0661}\u{066B}\u{0662}\u{0663}\u{0664}", "KWD", arabic) == 1_234)
    }

    /// U+066B is the Arabic decimal mark. It is the decimal point whatever the locale groups with.
    @Test func anArabicDecimalMarkNeverGroupsThousands() throws {
        #expect(try parse("1\u{066B}500", "EUR", germany) == 150)
        #expect(try parse("\u{0661}\u{066B}\u{0665}\u{0660}\u{0660}", "EUR", germany) == 150)
        #expect(try parse("1\u{066B}234", "KWD", germany) == 1_234)
        #expect(try parse("\u{20AC}1\u{066B}500", "EUR", germany) == 150)
        #expect(try parse("1\u{066B}000", "JPY") == 1)
        #expect(throws: MoneyParseError.tooManyFractionDigits) { try parse("1\u{066B}500", "JPY") }
        #expect(throws: MoneyParseError.tooManyFractionDigits) { try parse("1\u{066B}234", "EUR", germany) }
        // the point and the Arabic thousands mark still group where they did
        #expect(try parse("1.500", "EUR", germany) == 150_000)
        #expect(try parse("1.500", "JPY") == 1_500)
        #expect(try parse("1\u{066C}500", "EUR", Locale(identifier: "ar_SA")) == 150_000)
        #expect(try parse("1\u{066C}234\u{066B}50", "EUR", germany) == 123_450)
    }

    @Test func anArabicDecimalMarkReadsTheSameInEveryLocale() throws {
        // text, then what it reads as in USD, KWD and JPY; nil is refused
        let cases: [(String, [Int64?])] = [
            ("1\u{066B}500", [150, 1_500, nil]),
            ("1\u{066B}000", [100, 1_000, 1]),
            ("12\u{066B}345", [nil, 12_345, nil]),
            ("123\u{066B}000", [12_300, 123_000, 123]),
            ("999\u{066B}999", [nil, 999_999, nil]),
            ("1\u{066B}5", [150, 1_500, nil]),
            ("\u{0661}\u{066B}\u{0665}\u{0660}\u{0660}", [150, 1_500, nil]),
            ("\u{06F1}\u{06F2}\u{06F3}\u{066B}\u{06F0}\u{06F0}\u{06F0}", [12_300, 123_000, 123])
        ]
        for identifier in Locale.availableIdentifiers {
            let locale = Locale(identifier: identifier)
            for (text, expected) in cases {
                for (code, minorUnits) in zip(["USD", "KWD", "JPY"], expected) {
                    let parsed = try? MoneyParser.parse(text, currencyCode: code, locale: locale).minorUnits
                    #expect(parsed == minorUnits, "\(identifier) \(code) \(text)")
                }
            }
        }
    }

    /// ".0" has no digits left once a currency without minor units drops the zeros. It is zero, as ".00" is in dollars.
    @Test func aSeparatorAndZerosIsZeroWithoutMinorUnits() throws {
        #expect(try parse(".0", "JPY") == 0)
        #expect(try parse(",0", "JPY") == 0)
        #expect(try parse(".00", "KRW") == 0)
        #expect(try parse(",000", "JPY", germany) == 0)
        #expect(try parse("\u{00A5}.0", "JPY") == 0)
        #expect(try parse("-.0", "JPY") == 0)
        #expect(try parse(".00") == 0)
        #expect(try parse("0.0", "JPY") == 0)
        #expect(throws: MoneyParseError.tooManyFractionDigits) { try parse(".5", "JPY") }
        #expect(throws: MoneyParseError.tooManyFractionDigits) { try parse(".05", "JPY") }
        #expect(throws: MoneyParseError.invalidFormat) { try parse(".", "JPY") }
    }

    @Test func theLastThousandsGroupHasThreeDigits() {
        #expect(throws: MoneyParseError.self) { try parse("1,234,56") }
        #expect(throws: MoneyParseError.self) { try parse("12,34,56") }
        #expect(throws: MoneyParseError.self) { try parse("1.234.56", "EUR", germany) }
    }
}
