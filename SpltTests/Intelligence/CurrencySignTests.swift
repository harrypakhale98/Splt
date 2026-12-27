import CoreGraphics
import Foundation
import SpltCore
import Testing
@testable import Splt

/// A written currency sign is the same money to quick add, receipts, search and the payment reader.
@Suite("Currency signs")
struct CurrencySignTests {
    private let now = Date(timeIntervalSince1970: 1_796_385_600)

    private func note(_ text: String, group: String = "USD", locale: String = "en_US") -> QuickAddDraft {
        let context = QuickAddContext(
            candidateNames: ["Sam Carter"], defaultCurrencyCode: group, year: 2026, locale: Locale(identifier: locale), now: now
        )
        return RuleBasedQuickAddParser().parseNow(text, context: context)
    }

    private func receipt(_ rows: [String], group: String = "USD", locale: String = "en_US") -> ParsedReceipt {
        let lines = rows.enumerated().map { index, text in
            ReceiptTextLine(text: text, boundingBox: CGRect(x: 0.1, y: 0.95 - Double(index) * 0.03, width: 0.6, height: 0.02))
        }
        let options = ReceiptParsingOptions(defaultCurrencyCode: group, locale: Locale(identifier: locale), referenceDate: now)
        return ReceiptRowParser.parse(lines: lines, options: options)
    }

    private func search(_ query: String, own: String? = nil, locale: String = "en_US") -> SearchFilter {
        NaturalSearchParser(people: [], now: now, locale: Locale(identifier: locale), ownCurrency: own).parse(query)
    }

    private func money(_ minor: Int64, _ code: String) -> Money { Money(minorUnits: minor, currencyCode: code) }

    @Test(arguments: [
        ("US$", "USD"), ("A$", "AUD"), ("AU$", "AUD"), ("S$", "SGD"), ("HK$", "HKD"), ("C$", "CAD"), ("CA$", "CAD"),
        ("NZ$", "NZD"), ("NT$", "TWD"), ("R$", "BRL"), ("MX$", "MXN"), ("U$S", "USD")
    ])
    func aCountrysLettersBesideADollarCount(sign: String, code: String) {
        // a euro group, so no "$" can be right by chance
        for group in ["EUR", "USD", "CAD"] {
            let dinner = note("Dinner \(sign)200 with Sam", group: group)
            #expect(dinner.amount == money(20_000, code), "\(sign) in \(group)")
            #expect(dinner.title == "Dinner")
            #expect(dinner.participantNames == ["Sam Carter"])
            let paper = receipt(["Harbour Cafe", "Noodles \(sign)45.00", "Total \(sign)45.00"], group: group)
            #expect(paper.items.map(\.total) == [money(4500, code)], "\(sign) in \(group)")
            #expect(paper.total == money(4500, code))
        }
        let over = search("over \(sign)50")
        #expect(over.minAmount == 50 && over.amountCurrency == code)
    }

    @Test func lettersThatAreAWordStayOne() {
        #expect(note("cost us $45").amount == money(4500, "USD"))
        #expect(note("cost us $45", group: "CAD").amount == money(4500, "CAD"))
        #expect(note("Dinner$45", group: "CAD").amount == money(4500, "CAD"))
        #expect(note("mom's$20 lunch").amount == money(2000, "USD"))
    }

    @Test func aCodeBesideASharedSignDecides() {
        #expect(note("Dinner $45 USD with Sam", group: "CAD").amount == money(4500, "USD"))
        #expect(note("Dinner USD $45 with Sam", group: "CAD").amount == money(4500, "USD"))
        #expect(note("Dinner $45 (CAD) with Sam").amount == money(4500, "CAD"))
        #expect(note("Taxi Rs 500 PKR with Sam").amount == money(50_000, "PKR"))
        // the code belongs to the number after it as much as to this one
        #expect(note("Dinner $45 CAD 60").amount?.currencyCode == "USD")
        // a sign that can't be that code's: nobody can say which is right
        let mixed = note("Dinner €45 USD with Sam")
        #expect(mixed.amount == nil && mixed.currencyHint == nil && mixed.doubts == [.unclearAmount])

        let total = receipt(["Corner Store", "Bagel $5.00", "Soup $40.00", "TOTAL $45.00 USD"], group: "CAD")
        #expect(total.currencyCode == "USD")
        #expect(total.total == money(4500, "USD"))
        #expect(total.items.count == 2)
        #expect(receipt(["Corner Store", "Soup $45.00", "TOTAL USD $45.00"], group: "CAD").currencyCode == "USD")

        // a cup of coffee, not the Cuban peso
        #expect(receipt(["Corner Store", "Refill $2.50 CUP", "Total $2.50"]).currencyCode == "USD")
        #expect(receipt(["Corner Store", "Soup $45.00", "Total $45.00 TWD"]).currencyCode == "TWD")

        let over = search("over $50 CAD")
        #expect(over.minAmount == 50 && over.amountCurrency == "CAD" && over.terms.isEmpty)
    }

    @Test(arguments: ["UYU", "TWD", "COP", "ARS", "DOP", "CAD"])
    func aDollarSignIsTheGroupsOwn(code: String) {
        #expect(note("Lunch $40 with Sam", group: code).amount?.currencyCode == code)
        #expect(receipt(["Cafe", "Soup $40.00", "Total $40.00"], group: code).currencyCode == code)
        #expect(search("over $50", own: code).amountCurrency == code)
        #expect(search("over 50 bucks", own: code).amountCurrency == code)
    }

    @Test(arguments: ["PKR", "LKR", "NPR"])
    func aRupeeSignIsTheGroupsOwn(code: String) {
        #expect(note("Dinner Rs 1,200 with Sam", group: code).amount?.currencyCode == code)
        #expect(note("Dinner 1200 rupees with Sam", group: code).amount?.currencyCode == code)
        #expect(receipt(["Cafe", "Biryani Rs 1,200.00", "Total Rs 1,200.00"], group: code).currencyCode == code)
        #expect(search("over Rs 500", own: code).amountCurrency == code)
    }

    @Test(arguments: [
        ("₪45", "ILS"), ("₽45", "RUB"), ("₱45", "PHP"), ("₦45", "NGN"), ("₴45", "UAH"), ("￥1200", "JPY"), ("￡45", "GBP")
    ])
    func everyKnownSignIsRead(amount: String, code: String) {
        #expect(note("Beer \(amount) with Sam").amount?.currencyCode == code)
        #expect(search("over \(amount)").amountCurrency == code)
        #expect(search("over \(amount)").minAmount != nil)
    }

    @Test func aSignThatIsNotKnownLeavesTheAmountBlank() {
        for text in ["Beer ₿45 with Sam", "Beer 45 ₿ with Sam", "Beer XY$45 with Sam"] {
            let draft = note(text)
            #expect(draft.amount == nil, "\(text)")
            #expect(draft.currencyHint == nil, "\(text)")
            #expect(draft.doubts == [.unclearAmount], "\(text)")
            #expect(draft.participantNames == ["Sam Carter"], "\(text)")
        }
        #expect(note("Beer ₿45, Sam owes 20").splitHint == nil)

        let paper = receipt(["Corner Store", "Beer ₿45.00", "Total ₿45.00"])
        #expect(paper.merchant == "Corner Store")
        #expect(paper.items.isEmpty && paper.total == nil && !paper.isConsistent)
        #expect(search("over ₿50").minAmount == nil)
    }

    /// Vision reads the "@" in "2 @ 0.99" as a hryvnia sign now and then.
    @Test func aMisreadAtSignOnAReceiptIsNoCurrency() {
        let rows = ["Corner Store", "Bananas 1.98", "2 ₴ 0.99", "Apples 3.00", "3 ₴ 1.00", "Pears ₴4.00", "Total 8.98"]
        let paper = receipt(rows)
        #expect(paper.currencyCode == "USD" && paper.total == money(898, "USD"))
        #expect(receipt(["Corner Store", "Pears ¢4.00", "Total 4.00"]).total == money(400, "USD"))
        #expect(receipt(["Lviv Cafe", "Coffee 45.00", "Total ₴45.00"]).currencyCode == "UAH")
        #expect(receipt(["Lviv Cafe", "Coffee ₴45.00", "Cake 60.00 ₴", "To pay 105.00"]).currencyCode == "UAH")
    }

    /// The model can't fill in an amount that was left blank because its currency can't be told.
    @Test func theModelDoesNotFillAnUnclearAmount() async {
        struct Reader: QuickAddReader {
            var isAvailable = true
            func read(_ text: String, context: QuickAddContext) async throws -> QuickAddReading {
                QuickAddReading(title: "Beer", amount: "45", currency: "USD")
            }
        }
        let context = QuickAddContext(candidateNames: [], defaultCurrencyCode: "USD", locale: Locale(identifier: "en_US"))
        let draft = await SmartQuickAddParser(reader: Reader()).parse("Beer ₿45", context: context)
        #expect(draft.amount == nil && draft.currencyHint == nil)
        #expect(draft.doubts == [.unclearAmount])
    }

    /// The payment reader's own answer, for every sign it reads and people from many countries.
    @Test func quickAddAndReceiptsAgreeWithThePaymentReader() {
        var agreed = 0
        let signs = [
            "$", "US$", "A$", "AU$", "S$", "HK$", "C$", "CA$", "NZ$", "NT$", "R$", "MX$", "MEX$", "Rs ", "₹", "£", "€", "¥", "₩"
        ]
        for own in ["USD", "CAD", "TWD", "UYU", "NIO", "PKR", "INR", "CNY", "JPY", "EUR", "SEK"] {
            for sign in signs {
                let payment = PaymentTextParser.parse("You paid \(sign)1200 at Blue Bottle", localCurrency: own, now: now)
                // a whole number of yuan is one it leaves blank
                guard let code = payment?.amount.currencyCode else { continue }
                agreed += 1
                #expect(note("Coffee \(sign)1200", group: own).amount?.currencyCode == code, "\(sign) in \(own)")
                #expect(CurrencyDetector.printed(in: "Coffee \(sign)1200", defaultCode: own).codes == [code], "\(sign) in \(own)")
            }
        }
        #expect(agreed == 11 * signs.count - 1)
    }

    // MARK: Three decimals

    @Test func theRegionsDecimalMarkDecidesThreeDigitsAfterIt() throws {
        // as the amount field reads it
        let field = AmountInput.money("12,500", currencyCode: "TND", locale: Locale(identifier: "fr_TN"))
        #expect(field == money(12_500, "TND"))
        #expect(note("Hotel 12,500 with Sam", group: "TND", locale: "fr_TN").amount == field)
        #expect(note("Hotel 12,500 with Sam", group: "KWD", locale: "en_KW").amount == money(12_500_000, "KWD"))
        #expect(note("Hotel 12.500 with Sam", group: "KWD", locale: "en_KW").amount == money(12_500, "KWD"))
        // the point groups thousands here, so this is twelve and a half or twelve thousand
        let unclear = note("Hotel 12.500 with Sam", group: "TND", locale: "ar_TN")
        #expect(unclear.amount == nil && unclear.doubts == [.unclearAmount])

        let rows = ["Cafe Sidi", "Couscous 12,500", "Total 12,500"]
        #expect(receipt(rows, group: "TND", locale: "fr_TN").total == field)
        #expect(receipt(rows, group: "TND", locale: "en_US").total == nil)
        #expect(receipt(["Cafe", "Tea 12.500", "Total 12.500"], group: "KWD").total == money(12_500, "KWD"))
    }

    @Test func aCentSignIsNoCurrencyOfItsOwn() {
        let rows = ["Corner Store", "Milk 3.50", "Bread 2.25", "Bag fee 10¢", "Subtotal 5.85", "Tax 0.40", "Total 6.25", "You saved 75¢"]
        let paper = receipt(rows)
        #expect(paper.currencyCode == "USD" && paper.items.count == 2 && paper.total == money(625, "USD"))
        #expect(receipt(rows.map { $0.replacingOccurrences(of: "¢", with: "￠") }).total == money(625, "USD"))
        // in a note, 50 of them are not 50 dollars
        #expect(note("Candy 50¢ with Sam").amount == nil)
    }

    @Test func theModelNeverSharesAnAmountWhoseCurrencyIsNotKnown() async {
        struct Reader: QuickAddReader {
            var isAvailable = true
            func read(_ text: String, context: QuickAddContext) async throws -> QuickAddReading {
                QuickAddReading(title: "Beer", split: .adjustments, adjustments: [.init(name: "Sam", amount: "20", isLess: true)])
            }
        }
        let context = QuickAddContext(
            candidateNames: ["Sam Carter"], defaultCurrencyCode: "USD", year: 2026, locale: Locale(identifier: "en_US"), now: now
        )
        for text in ["Beer ₿45, Sam pays 20 less", "Beer 2 500, Sam pays 20 less"] {
            let draft = await SmartQuickAddParser(reader: Reader()).parse(text, context: context)
            #expect(draft.amount == nil && draft.splitHint == nil && draft.doubts == [.unclearAmount], "\(text)")
        }
    }

    @Test func aLongNumberWithThreeDecimalsIsAPrice() {
        #expect(note("Hotel 1234.500 with Sam", group: "KWD").amount == money(1_234_500, "KWD"))
        #expect(note("Hotel 1,234.500 with Sam", group: "KWD").amount == money(1_234_500, "KWD"))
        #expect(note("Hotel 1234.500 with Sam", group: "KWD").title == "Hotel")
    }

    @Test func otherCurrenciesReadTheSameInEveryRegion() {
        for locale in ["en_US", "de_DE", "fr_FR"].map(Locale.init(identifier:)) {
            #expect(MinorUnitParser.minorUnits(from: "3.499", fractionDigits: 2, locale: locale) == 349_900)
            #expect(MinorUnitParser.minorUnits(from: "1,234.50", fractionDigits: 2, locale: locale) == 123_450)
            #expect(MinorUnitParser.minorUnits(from: "23.50", fractionDigits: 2, locale: locale) == 2350)
            #expect(MinorUnitParser.minorUnits(from: "3.499", currencyCode: "EUR", locale: locale) == 349_900)
            #expect(MinorUnitParser.minorUnits(from: "3.499", currencyCode: "USD", locale: locale) == nil)
            #expect(MinorUnitParser.minorUnits(from: "1,234.50", currencyCode: "USD", locale: locale) == 123_450)
            #expect(MinorUnitParser.minorUnits(from: "23.50", currencyCode: "USD", locale: locale) == 2350)
        }
    }
}
