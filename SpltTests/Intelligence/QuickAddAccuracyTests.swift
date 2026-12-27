import Foundation
import SpltCore
import Testing
@testable import Splt

/// Notes that used to fill something in wrong without a word. Each is now read right, or left blank and said.
@Suite("Quick add accuracy")
struct QuickAddAccuracyTests {
    private let parser = RuleBasedQuickAddParser()
    /// Noon on Friday 4 December 2026.
    private let now = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12))!
    private let calendar = Calendar(identifier: .gregorian)

    private func context(_ names: [String] = ["Sam Carter", "Priya Shah", "Alex"], currency: String = "USD",
                         locale: String = "en_US") -> QuickAddContext {
        QuickAddContext(
            candidateNames: names, defaultCurrencyCode: currency, year: 2026, locale: Locale(identifier: locale),
            now: now, calendar: calendar
        )
    }

    private func parse(_ text: String, _ context: QuickAddContext? = nil) -> QuickAddDraft {
        parser.parseNow(text, context: context ?? self.context())
    }

    private func usd(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "USD") }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    // MARK: Names

    @Test func aMemberIsTakenOnlyWhenTheNoteWritesWordsThatFitThemAlone() {
        let resolver = NameResolver(candidates: ["Sam Lee", "Sam Patel", "Jo", "Jo Park"])
        #expect(resolver.validatedName("Sam Patel", writtenIn: "dinner 60 with Sam Patel") == "Sam Patel")
        #expect(resolver.validatedName("Sam Lee", writtenIn: "dinner 60 with Sam Patel") == "Sam")
        #expect(resolver.validatedName("Jo Park", writtenIn: "taxi 30 with Jo") == "Jo")
        #expect(resolver.validatedName("Sam Lee", writtenIn: "dinner 60 with sam") == "Sam")

        let alone = NameResolver(candidates: ["Sam Lee", "Priya"])
        #expect(alone.validatedName("Sam Lee", writtenIn: "dinner 60 with sam") == "Sam Lee")
    }

    @Test func aModelNeverAddsASecondMemberWithTheSameFirstName() {
        let members = context(["Sam Lee", "Sam Patel", "Jo", "Jo Park"])
        var reading = QuickAddReading()
        reading.participants = ["Sam Lee", "Sam Patel"]
        #expect(QuickAddValidator.validate(reading, text: "dinner 60 with Sam Patel", context: members).participantNames == ["Sam Patel"])
        reading.participants = ["Jo", "Jo Park"]
        #expect(QuickAddValidator.validate(reading, text: "taxi 30 with Jo", context: members).participantNames == ["Jo"])
        reading.participants = ["Sam Lee"]
        #expect(QuickAddValidator.validate(reading, text: "dinner 60 with sam", context: members).participantNames == ["Sam"])
    }

    @Test func aLowercaseNameThatFitsSeveralMembersIsKeptForTheFormToAsk() {
        let draft = parse("dinner 60 with sam and priya", context(["Sam Lee", "Sam Patel", "Priya"]))
        #expect(draft.participantNames == ["Sam", "Priya"])
    }

    @Test func peopleAfterPaidForWithoutAndOrAfterWAreRead() {
        let paidFor = parse("Priya paid for Sam and me, 45 dinner")
        #expect(paidFor.payer == .person("Priya Shah"))
        #expect(Set(paidFor.participantNames) == ["Priya Shah", "Sam Carter"])
        #expect(Set(parse("movie 28 with Sam Priya").participantNames) == ["Sam Carter", "Priya Shah"])
        #expect(parse("groceries 64 w Priya").participantNames == ["Priya Shah"])
        // a capitalised word after "paid for" is what was bought, not a person
        #expect(parse("Sam paid for Pizza 30").participantNames == ["Sam Carter"])
    }

    @Test func germanAndFrenchNotesNameTheirPeople() {
        let german = context(["Lukas", "Anna", "Jürgen"], currency: "EUR", locale: "de_DE")
        #expect(parse("Abendessen 60 mit Lukas und Anna", german).participantNames == ["Lukas", "Anna"])
        #expect(parse("Tanken 45,90 mit juergen", german).participantNames == ["Jürgen"])
        let french = context(["Camille", "Louis"], currency: "EUR", locale: "fr_FR")
        #expect(parse("dîner 60 avec Camille et Louis", french).participantNames == ["Camille", "Louis"])
    }

    // MARK: Who owes whom

    @Test func debtsSetThePayerAndAnExactShare() {
        let iOwe = parse("I owe Sam 15 for lunch")
        #expect(iOwe.payer == .person("Sam Carter"))
        #expect(iOwe.amount == usd(1500))
        // Sam's share is nothing, so the 15 is the writer's
        #expect(iOwe.splitHint == .exactAmounts([QuickAddShare(name: "Sam Carter", amount: usd(0))]))

        let owesMe = parse("Sam owes me 20 for tickets")
        #expect(owesMe.payer == .me)
        #expect(owesMe.amount == usd(2000))
        #expect(owesMe.splitHint == .exactAmounts([QuickAddShare(name: "Sam Carter", amount: usd(2000))]))

        let rupees = parse("Rahul owes me 500 for the tickets", context(["Rahul", "Neha"], currency: "INR", locale: "en_IN"))
        #expect(rupees.payer == .me)
        #expect(rupees.splitHint == .exactAmounts([QuickAddShare(name: "Rahul", amount: Money(minorUnits: 50_000, currencyCode: "INR"))]))

        let theirs = parse("I paid 60 for Sam's dinner")
        #expect(theirs.payer == .me)
        #expect(theirs.amount == usd(6000))
        #expect(theirs.splitHint == .exactAmounts([QuickAddShare(name: "Sam Carter", amount: usd(6000))]))
        #expect(theirs.title == "Dinner")
    }

    @Test func aDebtThatIsNotUnderstoodLeavesTheSplitAndSaysSo() {
        let german = parse("Lea schuldet mir 20 für Kino", context(["Lea", "Anna"], currency: "EUR", locale: "de_DE"))
        #expect(german.splitHint == nil)
        #expect(german.doubts.contains(.debt))
        // with someone else in it too, who has the rest is not known
        let crowded = parse("Sam owes me 20 for tickets with Priya")
        #expect(crowded.splitHint == nil)
        #expect(crowded.doubts.contains(.debt))
    }

    @Test func moneyPaidBackIsNotAnExpense() {
        for note in ["Sam paid back 20", "Sam paid me 20", "settled up with Alex 75"] {
            let draft = parse(note)
            #expect(draft.doubts == [.repayment])
            #expect(draft.amount == nil && draft.payer == nil && draft.participantNames.isEmpty)
            #expect(!draft.isEmpty)
        }
        #expect(parse("Sam paid for dinner 40").doubts.isEmpty)
    }

    // MARK: Who paid

    @Test func payersInOtherLanguagesAndPronounsArePlacedOrFlagged() {
        let french = parse("Hugo a payé 80 pour le dîner", context(["Hugo", "Chloé"], currency: "EUR", locale: "fr_FR"))
        #expect(french.payer == .person("Hugo"))
        #expect(french.amount?.minorUnits == 8000)
        let german = parse("Lukas hat 80 für das Essen bezahlt", context(["Lukas", "Anna"], currency: "EUR", locale: "de_DE"))
        #expect(german.payer == .person("Lukas"))
        #expect(german.amount?.minorUnits == 8000)
        #expect(parse("dinner 60 with Sam, he paid").payer == .person("Sam Carter"))

        let unclear = parse("dinner 60 with Sam and Priya, she paid")
        #expect(unclear.payer == nil)
        #expect(unclear.doubts.contains(.payer))
        #expect(parse("we each paid 20 for lunch with Sam").doubts.contains(.payer))
    }

    // MARK: Amounts

    @Test func spaceGroupedThousandsAreOneNumber() {
        #expect(parse("loyer 1 200 avec Chloé", context(["Chloé"], currency: "EUR", locale: "fr_FR")).amount?.minorUnits == 120_000)
        #expect(parse("vacances 2 500 € avec Louis").amount == Money(minorUnits: 250_000, currencyCode: "EUR"))
        #expect(parse("loyer 1\u{202F}200 with Sam").amount?.minorUnits == 120_000)
        #expect(parse("rent 3\u{00A0}400 with Sam").amount?.minorUnits == 340_000)
    }

    @Test func aCurrencyInFrontOfSpacedThousandsIsForTheWholeNumber() {
        for (text, minorUnits, code) in [
            ("taxi Rs 2 500", 250_000, "INR"), ("taxi Rs. 2 500 with Sam", 250_000, "INR"), ("taxi USD 1 200", 120_000, "USD"),
            ("taxi USD 1 200.50 with Sam", 120_050, "USD"), ("taxi CHF1 200", 120_000, "CHF"), ("taxi kr 1 200", 120_000, "SEK"),
            ("taxi IDR 1 250 000", 125_000_000, "IDR"), ("taxi $1 200 CAD", 120_000, "CAD"), ("taxi USD $1 200", 120_000, "USD"),
            ("on Dec 3 taxi USD 1 200", 120_000, "USD"), ("Dec 3 Rs 2 500 taxi", 250_000, "INR"),
            ("taxi IDR 250 000", 25_000_000, "IDR"), ("taxi Rs 1 25 000", 12_500_000, "INR")
        ] as [(String, Int64, String)] {
            let draft = parse(text)
            #expect(draft.amount == Money(minorUnits: minorUnits, currencyCode: code), "\(text)")
            #expect(draft.title == "Taxi", "\(text)")
            #expect(draft.doubts.isEmpty, "\(text)")
        }
        #expect(parse("Rs 1 200 x 3 tickets").amount == Money(minorUnits: 360_000, currencyCode: "INR"))
        #expect(parse("hotel USD 1 200 a night for 2 nights").amount == usd(240_000))
    }

    @Test func aSpacedNumberThatCouldBeTwoIsLeftBlank() {
        for text in [
            // a count and a price, or one number
            "tickets 2 500 with Sam", "3 x 1 200", "order 7 250", "taxi 15 100 with Sam",
            "dinner at 8 120.50", "pizza for 6 120.50", "hotel for 2 500 €",
            // a price and a count, or one number
            "Rs 2 500 day trip", "$20 100 guests", "cola Rs 2 500 500 ml",
            // the currency of the number before it, or two currencies
            "hotel 60 EUR 2 500", "hotel USD 20 249 INR",
            // two prices
            "lunch Rs 500 200 tip",
            // a price and an address
            "lunch USD 45 100 Main St", "lunch $45 100 North Main Street",
            // a table, and a price with spaces of its own
            "table 4 250 000 €"
        ] {
            let draft = parse(text)
            #expect(draft.amount == nil, "\(text)")
            #expect(draft.doubts == [.unclearAmount], "\(text)")
        }
        // nothing costs 000, so that is no price of its own
        #expect(parse("tickets 2 000 with Sam").amount == usd(200_000))
        // the numbers stay in the title for the person to see
        #expect(parse("tickets 2 500 with Sam").title == "Tickets 2 500")
        // a price written with its currency is still read
        #expect(parse("puzzle 2 500 for $40").amount == usd(4000))
    }

    @Test func aNumberAfterAWordForPayingIsNoCount() {
        #expect(parse("I paid 2 500 for the hotel").amount == usd(250_000))
        #expect(parse("spent 2 500 on the hotel").amount == usd(250_000))
        #expect(parse("hotel total 2 500").amount == usd(250_000))
    }

    @Test func aDayATableOrATimeIsNotJoinedToThePrice() {
        #expect(parse("dinner table 4 249").amount == usd(24_900))
        #expect(parse("dinner 8:30 500 €").amount == Money(minorUnits: 50_000, currencyCode: "EUR"))
        #expect(parse("cola 9 for 2 500 ml bottles").amount == usd(900))
        #expect(parse("cola Rs 120 500 ml").amount == Money(minorUnits: 12_000, currencyCode: "INR"))
        #expect(parse("cola $4 500 ml").amount == usd(400))
        let table = parse("dinner table 4 Rs 2 500")
        #expect(table.amount == Money(minorUnits: 250_000, currencyCode: "INR") && table.title == "Dinner table 4")
        #expect(parse("NYE 2026 Rs 2 500").amount == Money(minorUnits: 250_000, currencyCode: "INR"))
        // a day and a count
        let party = parse("party Dec 3 100 guests 500")
        #expect(party.amount == usd(50_000) && party.date == day(2026, 12, 3))
        // no single number is written like these
        #expect(parse("hotel Dec 3 2025 249").amount == usd(24_900))
        #expect(parse("hotel Dec 3, 249 €").amount == Money(minorUnits: 24_900, currencyCode: "EUR"))
        #expect(parse("hotel Dec 3 €249").amount == Money(minorUnits: 24_900, currencyCode: "EUR"))
    }

    @Test func aSpacedPriceAfterAFullDateIsWhole() {
        let swedish = context(currency: "SEK", locale: "sv_SE")
        for region in [context(currency: "GBP", locale: "en_GB"), swedish] {
            for (text, minorUnits, code, date) in [
                ("hotel 3 Dec 1 200 €", 120_000, "EUR", day(2026, 12, 3)), ("hotel 3 Dec 2 000 €", 200_000, "EUR", day(2026, 12, 3)),
                ("hotel 15 Nov 12 500 kr", 1_250_000, "SEK", day(2026, 11, 15)), ("hotel 3rd of Dec. 1 200 €", 120_000, "EUR", day(2026, 12, 3)),
                ("hotel Dec 3 12 500 €", 1_250_000, "EUR", day(2026, 12, 3)), ("hotel Dec 3 2025 1 200 €", 120_000, "EUR", day(2025, 12, 3))
            ] as [(String, Int64, String, Date)] {
                let draft = parse(text, region)
                #expect(draft.amount == Money(minorUnits: minorUnits, currencyCode: code), "\(text)")
                #expect(draft.date == date && draft.title == "Hotel", "\(text)")
            }
        }
        // a year has no space in it
        let hotel = parse("hotel 3 Dec 2 020", swedish)
        #expect(hotel.amount == Money(minorUnits: 202_000, currencyCode: "SEK") && hotel.date == day(2026, 12, 3))
        #expect(parse("hyra 2 026", swedish).amount == Money(minorUnits: 202_600, currencyCode: "SEK"))
    }

    @Test func aNumberThatCannotBeADayOrATableIsPartOfThePrice() {
        for (text, minorUnits, code) in [
            ("ski trip Dec 45 000 yen", 45_000, "JPY"), ("flight Dec 25 000 INR", 2_500_000, "INR"), ("flight Dec 45 500 INR", 4_550_000, "INR"),
            ("room 12 000 yen", 12_000, "JPY"), ("locker 2 000 yen", 2000, "JPY"), ("dinner with April 1 200 €", 120_000, "EUR"),
            ("hotel Dec 2 050 €", 205_000, "EUR"), ("room 2 050 €", 205_000, "EUR"), ("row 25 000 €", 2_500_000, "EUR")
        ] as [(String, Int64, String)] {
            let draft = parse(text)
            #expect(draft.amount == Money(minorUnits: minorUnits, currencyCode: code), "\(text)")
            #expect(draft.date == nil && draft.doubts.isEmpty, "\(text)")
        }
    }

    @Test func aDayAndAPriceOrAPriceWithThousandsIsLeftBlank() {
        let swedish = context(currency: "SEK", locale: "sv_SE")
        let german = context(currency: "EUR", locale: "de_DE")
        for (text, region) in [
            // a day and a price, or one price, in every region
            ("rent Dec 1 200 €", context()), ("hotel Dec 3 249 €", context()), ("lunch Dec 3 249", context()),
            ("hotel Dec 3 249.50 €", context()), ("hotel Dec 3 249 €", german), ("rent Dec 1 200 €", swedish),
            ("rent Dec 12 500 kr", swedish), ("rent Dec 1 200", swedish),
            // spaces between the thousands are how prices are written there
            ("table 4 249", swedish),
            ("rent for Dec 1 200 €", context()), ("rent Dec 3 250 000 yen", context()),
            ("room 1 200 euros", context()), ("dinner at table 4 249 €", context())
        ] {
            let draft = parse(text, region)
            #expect(draft.amount == nil && draft.doubts == [.unclearAmount], "\(text)")
            // the day can't be told either
            #expect(draft.date == nil, "\(text)")
        }
        // here the day is written before the month
        let hotel = parse("hotel 3 Dec 1 200")
        #expect(hotel.amount == nil && hotel.doubts == [.unclearAmount] && hotel.date == day(2026, 12, 3))
    }

    @Test func lakhsAreReadWholeWhereThousandsHaveSpaces() {
        for region in [context(currency: "EUR", locale: "fr_FR"), context(currency: "SEK", locale: "sv_SE"), context()] {
            for text in ["hotel INR 2 00 000", "hotel 2 00 000 INR", "hotel 3 Dec 2 00 000 INR"] {
                let draft = parse(text, region)
                #expect(draft.amount == Money(minorUnits: 20_000_000, currencyCode: "INR"), "\(text)")
                #expect(draft.title == "Hotel" && draft.doubts.isEmpty, "\(text)")
            }
            #expect(parse("hotel 3 Dec 2 00 000 INR", region).date == day(2026, 12, 3))
        }
        let swedish = context(currency: "SEK", locale: "sv_SE")
        // no other currency goes in lakhs
        for text in ["hotel 2 00 000", "hotel kr 2 25 000"] {
            let draft = parse(text, swedish)
            #expect(draft.amount == nil && draft.doubts == [.unclearAmount], "\(text)")
        }
        // a count or a day, and then thousands
        #expect(parse("tickets 2 25 000 kr", swedish).amount == Money(minorUnits: 2_500_000, currencyCode: "SEK"))
        #expect(parse("hotel Dec 3 12 500", swedish).amount == Money(minorUnits: 1_250_000, currencyCode: "SEK"))
        #expect(parse("hotel Dec 3 12 500 000", swedish).amount == Money(minorUnits: 1_250_000_000, currencyCode: "SEK"))
    }

    // MARK: Two numbers or one that can't be told

    @Test func aPointBeforeThreeDigitsIsLeftBlankWhereItIsTheDecimalMark() {
        let german = context(currency: "EUR", locale: "de_DE")
        for (text, region) in [
            ("hotel $3.499", context()), ("hotel 1.000", context()), ("hotel £3.499", context(currency: "GBP", locale: "en_GB")),
            ("hotel $3.499", german), ("gas $3.499 a gallon, total $45.00", context()), ("hotel 1.200, taxi 45", context())
        ] {
            let draft = parse(text, region)
            #expect(draft.amount == nil && draft.doubts == [.unclearAmount], "\(text)")
        }
        #expect(parse("Miete 1.200", german).amount == Money(minorUnits: 120_000, currencyCode: "EUR"))
        #expect(parse("hotel €3.499").amount == Money(minorUnits: 349_900, currencyCode: "EUR"))
        // a share that can't be read is no share, and is said
        let less = parse("dinner 60 with Sam, Sam pays 1.000 less")
        #expect(less.amount == usd(6000) && less.splitHint == nil && less.doubts == [.debt])
    }

    @Test func aCurrencyBetweenTwoNumbersIsLeftBlankUnlessItIsClearlyOnes() {
        for text in [
            "taxi 5 USD 45", "taxi 5 € 45", "taxi 5€45", "taxi 5€ 45", "tickets 3 Rs. 500", "taxi 12.30 EUR 45", "tickets 3 EUR 12.50"
        ] {
            let draft = parse(text)
            #expect(draft.amount == nil && draft.doubts == [.unclearAmount], "\(text)")
        }
        for (text, minorUnits, code) in [
            // it touches one of them
            ("taxi 5 USD45", 4500, "USD"), ("taxi 5USD 45", 500, "USD"), ("taxi 5 €45", 4500, "EUR"),
            // the other is a count, a year or a table
            ("dinner 60 USD 4 people", 6000, "USD"), ("dinner 60 € 2026", 6000, "EUR"), ("dinner 60 USD 3 Dec", 6000, "USD"),
            ("table 4 € 20", 2000, "EUR"), ("table 4 USD 20", 2000, "USD"),
            // no count has cents
            ("hotel 552.27 EUR 2 rooms", 55_227, "EUR"),
            // these are written on one side only
            ("dinner 20 euros 2 pizzas", 2000, "EUR"), ("tickets 5 £ 45", 4500, "GBP"), ("pizza for 4 HK$ 2027", 202_700, "HKD")
        ] as [(String, Int64, String)] {
            let draft = parse(text)
            #expect(draft.amount == Money(minorUnits: minorUnits, currencyCode: code) && draft.doubts.isEmpty, "\(text)")
        }
    }

    @Test func aCountTimesAPriceInACurrencyWordIsLeftBlank() {
        for text in ["2 x Rs 500", "tickets 2 x EUR 500", "500 INR x 2", "500€ x 2"] {
            let draft = parse(text)
            #expect(draft.amount == nil && draft.doubts == [.amount], "\(text)")
        }
        #expect(parse("2 x $500").amount == usd(100_000))
        #expect(parse("Rs 500 x 2").amount == Money(minorUnits: 100_000, currencyCode: "INR"))
    }

    @Test func aNumberWithItsSignAfterItIsThePriceAndNotTheYearBeforeIt() async {
        for year in 2025...2027 {
            let draft = parse("hotel \(year) 45€")
            #expect(draft.amount == Money(minorUnits: 4500, currencyCode: "EUR"), "\(year)")
            #expect(draft.title == "Hotel \(year)" && draft.doubts.isEmpty, "\(year)")
        }
        #expect(parse("tacos 9€ each with Sam").amount == Money(minorUnits: 1800, currencyCode: "EUR"))
        // the model can't pick the year either
        var reading = QuickAddReading()
        reading.amount = "2026"
        reading.currency = "EUR"
        let smart = SmartQuickAddParser(reader: FixedReader(reading: reading), categories: StubSuggester(result: nil))
        #expect(await smart.parse("hotel 2026 45€", context: context()).amount == Money(minorUnits: 4500, currencyCode: "EUR"))
    }

    /// Only this year and the ones beside it are surely no price. An older one may be either, so nothing is filled.
    @Test func anOlderYearBesideASmallerPriceIsLeftBlank() {
        for text in ["rent 2020 deposit 300$", "laptop 2019 warranty 99€", "hotel 2024 45€"] {
            let draft = parse(text)
            #expect(draft.amount == nil && draft.doubts == [.unclearAmount], "\(text)")
        }
        // the years are counted from the day of the note
        let later = QuickAddContext(
            candidateNames: [], defaultCurrencyCode: "EUR", locale: Locale(identifier: "en_US"), now: day(2031, 6, 1), calendar: calendar
        )
        #expect(later.year == 2031)
        #expect(parse("hotel 2032 45€", later).amount == Money(minorUnits: 4500, currencyCode: "EUR"))
        #expect(parse("hotel 2026 45€", later).amount == nil)
    }

    @Test func aSignAfterANumberDoesNotBeatALargerOneThatIsNoYear() {
        let german = context(currency: "EUR", locale: "de_DE")
        for (text, minorUnits, code, region) in [
            // a tip or a deposit beside the price
            ("dinner 60 tip 5€", 6000, "EUR", context()), ("Einkauf 84,20 Pfand 3€", 8420, "EUR", german),
            ("hotel 240 parking 20 €", 24_000, "EUR", context()), ("rent 1200 deposit 300$", 120_000, "USD", context()),
            ("hotel 240 2 nights 120€ each", 24_000, "EUR", context()),
            // a year, and a count right after the price
            ("hotel 2026 45€", 4500, "EUR", context()), ("beer 3€ 12 beers", 300, "EUR", context()),
            // the price itself
            ("laptop 2019€", 201_900, "EUR", context()), ("laptop 2019 € case 45", 201_900, "EUR", context()),
            // beside another price with its sign
            ("dinner 60€ tip $5", 6000, "EUR", context()), ("dinner 60$ tip $5", 6000, "USD", context())
        ] as [(String, Int64, String, QuickAddContext)] {
            let draft = parse(text, region)
            #expect(draft.amount == Money(minorUnits: minorUnits, currencyCode: code) && draft.doubts.isEmpty, "\(text)")
        }
        // 1.500 pounds can't be read, and a tip is not the price; the larger number may be how many, or a year
        for text in ["deposit 3€ 84.20", "hotel 1.500 tip 5£", "lunch 8 beers 2€", "lunch 45 drinks 8€", "lunch 12€ on Dec 9 25"] {
            #expect(parse(text).amount == nil && parse(text).doubts == [.unclearAmount], "\(text)")
        }
    }

    @Test func aTimeOrADateAfterThePriceIsNoPrice() {
        let german = context(currency: "EUR", locale: "de_DE")
        for (text, minorUnits, code, region) in [
            ("Paid 249,00 SEK 14.32 ICA Maxi", 24_900, "SEK", context(currency: "SEK", locale: "sv_SE")),
            ("Paid 249 kr 14.32 ICA", 24_900, "SEK", context()), ("Paid 45.50 CHF 12.03. Migros", 4550, "CHF", context()),
            ("Spent 500.00 INR 05.12 at Swiggy", 50_000, "INR", context(currency: "INR", locale: "en_IN")),
            ("Kartenzahlung 45,00 EUR 03.12. REWE", 4500, "EUR", german), ("Kartenzahlung 45,00 EUR 03.12.2026 REWE", 4500, "EUR", german),
            ("REWE 45,00 € 03.12. 14:32", 4500, "EUR", german), ("REWE 2,00 € 03.12.", 200, "EUR", german)
        ] as [(String, Int64, String, QuickAddContext)] {
            let draft = parse(text, region)
            #expect(draft.amount == Money(minorUnits: minorUnits, currencyCode: code) && draft.doubts.isEmpty, "\(text)")
        }
    }

    /// With a space on both sides the sign may be the next number's, even when that looks like a time or a count.
    @Test func aSignBetweenTwoNumbersIsNotTakenFromAPriceThatLooksLikeATime() {
        for (text, minorUnits, code, title) in [
            ("train 508 £ 12.50", 1250, "GBP", "Train 508"), ("tram 112 HK$ 2.40", 240, "HKD", "Tram 112"),
            ("Office 365 US$ 6.00", 600, "USD", "Office 365"), ("dinner 60 HK$ 2 pizzas", 6000, "HKD", "Dinner 2 pizzas"),
            ("dinner 60 £ 2 pizzas", 6000, "GBP", "Dinner 2 pizzas")
        ] as [(String, Int64, String, String)] {
            let draft = parse(text)
            #expect(draft.amount == Money(minorUnits: minorUnits, currencyCode: code) && draft.doubts.isEmpty, "\(text)")
            #expect(draft.title == title, "\(text)")
        }
        for text in [
            "cinema 2 £ 24 tickets", "cinema 2 € 24 tickets", "train 508 € 12.50", "train 508 $ 12.50", "train 508£12.50",
            // a day, which is no price either
            "Tesco 45 £ 03.12"
        ] {
            let draft = parse(text)
            #expect(draft.amount == nil && draft.doubts == [.unclearAmount], "\(text)")
        }
    }

    @Test func aCountAfterThePriceIsNoPrice() {
        for (text, minorUnits, code) in [
            ("beer 12 EUR 3 beers", 1200, "EUR"), ("beer 12 € 3 beers", 1200, "EUR"), ("concert 94 kr 2 tickets", 9400, "SEK"),
            ("coffee 4.50 EUR 2 cups", 450, "EUR"), ("dinner 45 EUR 1 bottle of wine", 4500, "EUR"),
            ("hotel 300 EUR 2 rooms 3 nights", 30_000, "EUR"), ("snacks 45 USD 7-Eleven", 4500, "USD"),
            ("dinner 20 $ 2 pizzas", 2000, "USD"), ("dinner 60 HK$ 2 pizzas", 6000, "HKD"), ("bio 94 kr 2 biljetter", 9400, "SEK"), ("Bier 12 EUR 3 Stück", 1200, "EUR")
        ] as [(String, Int64, String)] {
            let draft = parse(text)
            #expect(draft.amount == Money(minorUnits: minorUnits, currencyCode: code) && draft.doubts.isEmpty, "\(text)")
        }
        // a tip is a price
        #expect(parse("dinner 60 EUR 15 tip").doubts == [.unclearAmount])
    }

    @Test func aCountTimesAPriceIsReadWhenItsTotalIsWritten() {
        for (text, minorUnits) in [
            ("tickets 2 x Rs 500 = Rs 1000", 100_000), ("Paid Rs 1,000 for 2 x Rs 500 tickets", 100_000), ("tickets 2 x Rs 500 = 1000", 100_000),
            ("tickets 500 INR x 2, total 1000 INR", 100_000), ("3 x Rs 500, total Rs 1650", 165_000)
        ] as [(String, Int64)] {
            let draft = parse(text)
            #expect(draft.amount == Money(minorUnits: minorUnits, currencyCode: "INR") && draft.doubts.isEmpty, "\(text)")
        }
        // another price or a count is no total
        for text in [
            "2 x Rs 500 and Rs 200 taxi", "Paid $20 for 2 x Rs 500 tickets", "2 x Rs 500 total", "2 x Rs 500 + Rs 1000 taxi",
            "2 x Rs 500, 1 x Rs 1000", "10 nights 2 x CAD 5", "2 x KWD 2k dinner for 4", "2 x Rs 5k = Rs 10k", "2 x Rs 500, total 2 tickets"
        ] {
            #expect(parse(text).amount == nil && parse(text).doubts == [.amount], "\(text)")
        }
    }

    @Test func aDayBesideAPriceThatIsSureIsKept() {
        for (text, cents) in [("Paid $45 Dec 3 249 Main St", 4500), ("Uber trip Dec 3 123 Main St to 456 Oak Ave $18.40", 1840)] as [(String, Int64)] {
            let draft = parse(text)
            #expect(draft.amount == usd(cents) && draft.date == day(2026, 12, 3) && draft.doubts.isEmpty, "\(text)")
        }
    }

    @Test func aPronounIsNeverAPerson() {
        for text in ["dinner 60 with Sam, 20 less for him", "dinner 60 with Sam, 20 more for her", "dinner 60 with Sam, 20 less for them"] {
            let draft = parse(text)
            #expect(draft.participantNames == ["Sam Carter"] && draft.amount == usd(6000), "\(text)")
            // whose share it is isn't known, and the note says so
            #expect(draft.splitHint == nil && draft.doubts == [.debt], "\(text)")
        }
        #expect(parse("20 less for him").participantNames.isEmpty)
        #expect(parse("dinner 60 with Sam and Her").participantNames == ["Sam Carter"])
    }

    @Test func aShareInThousandsIsReadWhole() {
        for (text, minorUnits) in [("Sam owes me 2k", 200_000), ("Sam owes me 2.5k for the hotel", 250_000), ("Sam owes me 2k rent", 200_000)]
            as [(String, Int64)] {
            let draft = parse(text)
            #expect(draft.amount == usd(minorUnits) && draft.doubts.isEmpty, "\(text)")
            #expect(draft.splitHint == .exactAmounts([QuickAddShare(name: "Sam Carter", amount: usd(minorUnits))]), "\(text)")
        }
        let share = parse("hotel 5k with Sam, Sam owes 2k")
        #expect(share.amount == usd(500_000) && share.title == "Hotel")
        #expect(share.splitHint == .exactAmounts([QuickAddShare(name: "Sam Carter", amount: usd(200_000))]))
        #expect(parse("hotel 5k with Sam, Sam pays 1k less").splitHint == .adjustments([QuickAddShare(name: "Sam Carter", amount: usd(-100_000))]))
        // a race is no debt
        #expect(parse("I owe Sam 20 for the 5k race").amount == usd(2000))
    }

    @Test func aCountAfterADateIsNotItsDay() {
        for (text, minorUnits, code) in [("hotel 3 Dec 2 nights 1 200 €", 120_000, "EUR"), ("hotel 3 Dec 2 nights 300", 30_000, "USD")]
            as [(String, Int64, String)] {
            let draft = parse(text)
            #expect(draft.amount == Money(minorUnits: minorUnits, currencyCode: code), "\(text)")
            #expect(draft.date == day(2026, 12, 3) && draft.title == "Hotel 2 nights", "\(text)")
        }
        // a price or a count, and then the day
        #expect(parse("flight 450 Dec 3").date == day(2026, 12, 3))
        #expect(parse("dinner 20 Dec 3 with Sam").date == day(2026, 12, 3))
    }

    @Test func aPriceBeforeAMonthIsNotItsDay() {
        for (text, cents, date) in [
            ("dinner $30 March 16, 2025", 3000, day(2025, 3, 16)), ("dinner 30 March 16, 2025", 3000, day(2025, 3, 16)),
            ("dinner $30.15 March 16, 2025", 3015, day(2025, 3, 16)), ("dinner 94.19 March 12, 2025", 9419, day(2025, 3, 12)),
            ("dinner $30 March 16, Sam paid", 3000, day(2026, 3, 16)), ("dinner $30 March", 3000, nil)
        ] as [(String, Int64, Date?)] {
            let draft = parse(text)
            #expect(draft.amount == usd(cents) && draft.date == date, "\(text)")
            #expect(draft.doubts.isEmpty, "\(text)")
        }
        #expect(parse("dinner HK$30 March 16, Sam paid").amount == Money(minorUnits: 3000, currencyCode: "HKD"))
        #expect(parse("dinner 45 HK$ 30 March").date == day(2026, 3, 30))
        // the currency is the price's before it, so this is the day
        for text in ["dinner 45€ 30 March", "dinner 45 EUR 30 March", "dinner 45 in euros 30 March", "dinner 45 in EUR 30 March"] {
            let draft = parse(text)
            #expect(draft.amount == Money(minorUnits: 4500, currencyCode: "EUR") && draft.date == day(2026, 3, 30), "\(text)")
        }
        // a day, and then the price
        let hotel = parse("hotel 3 Dec 20, Sam paid")
        #expect(hotel.amount == usd(2000) && hotel.date == day(2026, 12, 3))
    }

    @Test func aDayAfterDollarsIsNotCents() {
        for (text, date) in [
            ("dinner 25 dollars 17 March", day(2026, 3, 17)), ("dinner 25 dollars 17th March", day(2026, 3, 17)),
            ("dinner 25 dollars 17 March 2025", day(2025, 3, 17)), ("dinner 25 dollars 17 March 3 people", day(2026, 3, 17))
        ] {
            let draft = parse(text)
            #expect(draft.amount == usd(2500) && draft.date == date, "\(text)")
        }
        #expect(parse("dinner 25 dollars 17/3").amount == usd(2500))
        // the month has a day of its own, or is a person
        let cents = parse("dinner 25 dollars 17 March 16")
        #expect(cents.amount == usd(2517) && cents.date == day(2026, 3, 16))
        let pounds = context(currency: "GBP", locale: "en_GB")
        #expect(parse("coffee 2 pounds 20 April paid", pounds).amount == Money(minorUnits: 220, currencyCode: "GBP"))
    }

    @Test func aCodeAndASignBetweenTwoNumbersLeaveTheAmountBlank() {
        // 5 Canadian dollars and 45 of the group's, or five of something for 45 Canadian dollars
        let taxi = parse("taxi 5 CAD $45")
        #expect(taxi.amount == nil && taxi.currencyHint == nil && taxi.doubts == [.unclearAmount])
        #expect(taxi.title == "Taxi 5 CAD $45")
        for text in ["hotel 2024 CAD $45", "hotel 552.27 CAD $45"] {
            #expect(parse(text).amount == nil && parse(text).doubts == [.unclearAmount], "\(text)")
        }
        // only one of the numbers can be the price
        for (text, minorUnits) in [("table 4 CAD $45", 4500), ("NYE 2026 CAD $500", 50_000), ("hotel CAD $45", 4500)] as [(String, Int64)] {
            #expect(parse(text).amount == Money(minorUnits: minorUnits, currencyCode: "CAD"), "\(text)")
        }
    }

    @Test func aCountBesideAFlightNumberIsNotThePrice() {
        // 511 may be the flight, the fare or the price of one ticket
        for text in ["flight 511 4 tickets", "flight 511 1 ticket", "bus 42 5 tickets with Sam", "rent Dec 1 2000 2 rooms"] {
            let draft = parse(text)
            #expect(draft.amount == nil && draft.doubts == [.unclearAmount], "\(text)")
        }
        #expect(parse("flight 511 4 tickets").title == "Flight 511 4 tickets")
        #expect(parse("flight 511 4 tickets 300").amount == usd(30_000))
        #expect(parse("flight 511 4 tickets $20").amount == usd(2000))
        #expect(parse("flight 511 4 tickets 25 each").amount == usd(10_000))
        #expect(parse("order 1182 45 pizza").amount == usd(4500))
    }

    @Test func aPriceWithDecimalsItsCurrencyDoesNotHaveIsSaid() {
        let japan = context(currency: "JPY", locale: "ja_JP")
        for (text, region) in [("hotel 1 200.00 yen", context()), ("hotel 1200.00 yen, taxi 500 yen", context()), ("ramen 1200.50", japan)] {
            let draft = parse(text, region)
            #expect(draft.amount == nil && draft.doubts == [.unclearAmount], "\(text)")
        }
        // a rating beside the price is left out of it
        #expect(parse("ramen 4.5 stars 1200", japan).amount == Money(minorUnits: 1200, currencyCode: "JPY"))
    }

    @Test func aDebtWithSpacedThousandsIsReadWhole() {
        for (text, minorUnits) in [
            ("Sam owes me 2 500 for the hotel", 250_000), ("Sam owes me 1 234.50 for the hotel", 123_450),
            ("Sam owes me $2 500 for the hotel", 250_000)
        ] as [(String, Int64)] {
            let draft = parse(text)
            #expect(draft.amount == usd(minorUnits), "\(text)")
            #expect(draft.splitHint == .exactAmounts([QuickAddShare(name: "Sam Carter", amount: usd(minorUnits))]), "\(text)")
        }
    }

    @Test func theModelNeverFillsASpacedNumberThatCouldBeTwo() async {
        struct Reader: QuickAddReader {
            var amount: String
            var isAvailable: Bool { true }
            func read(_ text: String, context: QuickAddContext) async throws -> QuickAddReading {
                QuickAddReading(title: "Tickets", amount: amount)
            }
        }
        for amount in ["2", "500", "2500"] {
            let draft = await SmartQuickAddParser(reader: Reader(amount: amount)).parse("tickets 2 500 with Sam", context: context())
            #expect(draft.amount == nil && draft.doubts == [.unclearAmount])
        }
        // a price written in words is never joined to the count before it
        #expect(parse("3 five hundred euro tickets").amount == Money(minorUnits: 50_000, currencyCode: "EUR"))
        let words = await SmartQuickAddParser(reader: nil).parse("3 five hundred euro tickets", context: context())
        #expect(words.amount == Money(minorUnits: 50_000, currencyCode: "EUR"))
    }

    @Test func spokenPricesAndPenceAreRead() {
        #expect(NumberWords.replacingSpelledNumbers(in: "twelve fifty for coffee") == "12.50 for coffee")
        #expect(NumberWords.replacingSpelledNumbers(in: "one fifty") == "1.50")
        #expect(NumberWords.replacingSpelledNumbers(in: "uber twenty three fifty") == "uber 23.50")
        #expect(NumberWords.replacingSpelledNumbers(in: "eighty four twenty paid") == "84.20 paid")
        #expect(NumberWords.replacingSpelledNumbers(in: "lunch forty five with sam") == "lunch 45 with sam")
        let pounds = context(["Ollie"], currency: "GBP", locale: "en_GB")
        #expect(parse("coffee 3 pounds 50 with Ollie", pounds).amount == Money(minorUnits: 350, currencyCode: "GBP"))
        #expect(parse("milk 80p with Ollie", pounds).amount == Money(minorUnits: 80, currencyCode: "GBP"))
    }

    @Test func lakhCroreAndManAreWrittenOut() {
        let india = context(["Aditya"], currency: "INR", locale: "en_IN")
        #expect(parse("hotel 1.5 lakh with Aditya", india).amount?.minorUnits == 15_000_000)
        #expect(parse("car 2 crore with Aditya", india).amount?.minorUnits == 2_000_000_000)
        let japan = context(["Yuki"], currency: "JPY", locale: "ja_JP")
        #expect(parse("hotel 3万円 with Yuki", japan).amount == Money(minorUnits: 30_000, currencyCode: "JPY"))
        #expect(parse("hotel 2.5万 with Yuki", japan).amount?.minorUnits == 25_000)
        // a count that cannot be written out exactly leaves the amount blank, never 1.23
        #expect(parse("hotel 1.234 lakh with Aditya", india).amount == nil)
    }

    @Test func tipsAndPricesPerItemAreWorkedOut() {
        #expect(parse("drinks 40 plus 20% tip with Sam").amount == usd(4800))
        #expect(parse("dinner 60 + 15 tip with Priya").amount == usd(7500))
        #expect(parse("tip 10 on 50 dinner with Sam").amount == usd(6000))
        let coffees = parse("6 coffees at 3.50 each")
        #expect(coffees.amount == usd(2100))
        #expect(coffees.title == "Coffees")
        #expect(parse("coffees 3.50 x 6").amount == usd(2100))
        #expect(parse("hotel 2 nights 150 a night with Sam").amount == usd(30_000))
        #expect(parse("4 tickets 25 each with Sam, Priya and Alex").amount == usd(10_000))
    }

    /// The count was read as the price: 6.00 for the coffees.
    @Test func aCountIsNeverThePriceBesideAPriceEach() {
        for (text, day) in [
            ("6 coffees today at 3.50 each", day(2026, 12, 4)), ("6 coffees yesterday at 3.50 each", day(2026, 12, 3)),
            ("6 coffees on 12/03/2026 at 3.50 each", day(2026, 12, 3)), ("6 coffees on Dec 3 at 3.50 each", day(2026, 12, 3))
        ] as [(String, Date)] {
            let draft = parse(text)
            #expect(draft.amount == usd(2100), "\(text)")
            #expect(draft.title == "Coffees", "\(text)")
            #expect(draft.date == day, "\(text)")
        }
        // blank, with the notice, when it can't be worked out
        for text in [
            "6 iced coffees at 3.50 each", "6 coffees with Sam at 3.50 each", "coffees 3.50 each, 6 cups", "coffees 3.50 each x 6",
            "3 coffee today at 1.50 each", "120 stickers at 0.50 each", "stickers 0.50 x 120"
        ] {
            let draft = parse(text)
            #expect(draft.amount == nil, "\(text)")
            #expect(draft.doubts == [.amount], "\(text)")
        }
        let yen = context(currency: "JPY", locale: "ja_JP")
        for text in [
            "coffees 3.50 x 6", "6 x 3.50 coffees", "6 coffees at 3.50 each", "6 coffees today at 3.50 each", "2 beers 3 x 12.50"
        ] {
            let draft = parse(text, yen)
            #expect(draft.amount == nil, "\(text)")
            #expect(draft.leavesAmountBlank, "\(text)")
        }
        // the count was all that was read of these too: $3.00 for the flights
        #expect(parse("flights 1,200 x 3").amount == usd(360_000))
        #expect(parse("Flüge 1.200 x 3", context(currency: "EUR", locale: "de_DE")).amount?.minorUnits == 360_000)
        #expect(parse("coffees 1.500 x 3", context(currency: "KWD", locale: "ar_KW")).amount?.minorUnits == 4500)
        // a table and a price are not how many there are, and a total beside its price each still counts
        for text in ["table 4 drinks yesterday 20 each with Sam", "table 4 lunch 20 each with Sam"] {
            #expect(parse(text).amount == usd(4000), "\(text)")
        }
        for text in ["dinner 60, 20 each with Sam and Priya", "60 dinner today 20 each with Sam and Priya", "taxi 18 each, total 60"] {
            #expect(parse(text).amount == usd(6000), "\(text)")
        }
    }

    @Test func aPercentageOrAPriceANightThatCannotBeWorkedOutLeavesTheAmountBlank() {
        let percent = parse("dinner 60 with 18% off")
        #expect(percent.amount == nil)
        #expect(percent.doubts.contains(.amount))
        let night = parse("cabin 200 a night with Priya")
        #expect(night.amount == nil)
        #expect(night.doubts.contains(.amount))
    }

    @Test func aPriceEachWithNobodyNamedStaysInTheTitle() {
        let draft = parse("dinner 20 each")
        #expect(draft.amount == nil)
        #expect(draft.doubts == [.amount])
        #expect(draft.title == "Dinner 20 each")
    }

    @Test func onlyAPriceForEachPersonCountsPeople() {
        for text in ["dinner 20 each, Sam paid", "dinner 20 per person with Sam", "2 people 20 each, Sam paid", "Sam and Priya owe 20 each for the tickets"] {
            #expect(parse(text).amountCountsPeople, "\(text)")
        }
        for text in [
            "dinner 60, Sam paid", "4 tickets 25 each, Sam paid", "Sam paid, coffees 3.50 x 6", "hotel 2 nights 150 a night with Sam",
            "3 people 20 each, Sam paid", "dinner 20 each"
        ] {
            #expect(!parse(text).amountCountsPeople, "\(text)")
        }
    }

    @Test func onlyFiftyFiftySplitsInHalf() {
        #expect(parse("dinner 60, Sam paid, 50/50").splitsInHalf)
        #expect(parse("dinner 60 with Sam, 50-50").splitsInHalf)
        #expect(!parse("dinner 60, Sam paid, split equally").splitsInHalf)
        #expect(!parse("dinner 50, Sam paid").splitsInHalf)
    }

    @Test func poundsOfSomethingAreAWeight() {
        let beef = parse("bought 2 pounds of beef for 15 with Sam")
        #expect(beef.amount == usd(1500))
        #expect(beef.currencyHint == nil)
    }

    @Test func aStrayNumberInATitleIsNotTheAmount() {
        for note in ["Pizza for 6 with Sam", "Dinner at 7 with Sam", "7-Eleven with Sam", "Room 12 with Priya"] {
            #expect(parse(note).amount == nil, "\(note)")
        }
        #expect(parse("7-Eleven with Sam").title == "7-Eleven")
        #expect(parse("Pizza for 6 with Sam").title == "Pizza for 6")
        // a fare after "flight" is still the price when the note has no other number
        #expect(parse("flight 450 with Sam").amount == usd(45_000))
        #expect(parse("bought beef for 15 with Sam").amount == usd(1500))
    }

    @Test func theModelNeverPicksANumberTheRulesReadAsSomethingElse() async {
        func smart(_ amount: String) -> SmartQuickAddParser {
            var reading = QuickAddReading()
            reading.amount = amount
            return SmartQuickAddParser(reader: FixedReader(reading: reading), categories: StubSuggester(result: nil))
        }
        #expect(await smart("12").parse("table 12 dinner 140", context: context()).amount == usd(14_000))
        #expect(await smart("10").parse("tip 10 on 50 dinner", context: context()).amount == usd(6000))
        #expect(await smart("7").parse("Dinner at 7 with Sam", context: context()).amount == nil)
        #expect(await smart("20").parse("dinner 20 each", context: context()).amount == nil)
        let back = await smart("20").parse("Sam paid back 20", context: context())
        #expect(back.amount == nil && back.doubts == [.repayment])
    }

    // MARK: Dates

    @Test func theDayANoteNamesIsKeptAndNeverInTheFuture() {
        let flight = parse("flight 450 on Dec 3 with Sam")
        #expect(flight.date == day(2026, 12, 3))
        #expect(flight.amount == usd(45_000))
        #expect(flight.title == "Flight")
        #expect(parse("party 80 on Dec 25 with Sam").date == day(2025, 12, 25))
        let yesterday = parse("dinner yesterday 60 with sam")
        #expect(yesterday.date == day(2026, 12, 3))
        #expect(yesterday.title == "Dinner")
        #expect(parse("brunch last Friday 45 with Sam").date == day(2026, 11, 27))
        #expect(parse("brunch on Friday 45 with Sam").date == day(2026, 12, 4))
        #expect(parse("brunch 45 with Sam").date == nil)
    }

    /// "Each" may be each coffee or each person, and a number before "dinner" may be how many or the total.
    @Test func aPriceEachThatCouldBeForEitherIsLeftBlank() async {
        for text in [
            "6 iced coffees at $3.50 each with Sam", "6 coffees with Sam at 7 each", "6 coffees yesterday with Sam at 7 each",
            "60 dinner 20 each", "60 dinner 20 each with Sam", "60 dinner 25 each with Sam", "12 lunch 6 each with Sam",
            "6 coffee today 3 each with Sam", "15 coffee at $3.50 each with Sam", "6 coffee with Sam at $7 each",
            "15 coffee today at $3.50 each with Sam", "tacos 9 ea", "tacos 9 a piece", "FIFA 60 EA with Sam", "60 DINNER 20 EA WITH SAM"
        ] {
            let draft = parse(text)
            #expect(draft.amount == nil, "\(text)")
            #expect(draft.doubts == [.amount], "\(text)")
            #expect(!draft.amountCountsPeople, "\(text)")
        }
        // nor when the model picks the price
        let smart = SmartQuickAddParser(
            reader: FixedReader(reading: QuickAddReading(title: "coffees", amount: "7")), categories: StubSuggester(result: nil)
        )
        #expect(await smart.parse("6 coffees with Sam at 7 each", context: context()).amount == nil)

        // the note says enough for these
        for (text, cents, title) in [
            ("60 dinner 20 each with Sam and Priya", 6000, "Dinner 20"), ("60 dinner $20 each with Sam and Priya", 6000, "60 dinner"),
            ("tacos 9 ea with Sam", 1800, "Tacos"), ("tacos 9 a piece with Sam", 1800, "Tacos")
        ] as [(String, Int64, String)] {
            let draft = parse(text)
            #expect(draft.amount == usd(cents), "\(text)")
            #expect(draft.title == title, "\(text)")
        }
    }

    /// What was already right beside those.
    @Test func aPriceEachThatIsClearIsStillWorkedOut() {
        for (text, cents) in [
            ("2 pizzas with Sam 20 each", 4000), ("6 coffee at 3.50 each", 2100), ("6 coffee 3 each", 1800), ("6 people 3 each", 1800),
            ("boxes 15 at 12.50 each", 18_750), ("boxes 15 for 5 each with Sam", 7500), ("15 boxes 5 each with Sam and Priya", 7500),
            ("dinner 60, 20 each", 6000), ("dinner 20 each with Sam", 4000),
            ("2 nights hotel with Sam 50 each", 10_000), ("3 course dinner 20 each with Sam", 4000),
            ("cake 20 a piece of heaven with Sam", 2000)
        ] as [(String, Int64)] {
            #expect(parse(text).amount == usd(cents), "\(text)")
        }
    }

    @Test func aCurrencyWordIsNeverWhatIsCounted() {
        for (text, code) in [
            ("dinner 60 dollars yesterday 20 each with Sam and Priya", "USD"), ("dinner 60 bucks yesterday 20 each with Sam and Priya", "USD"),
            ("dinner 60 euros 12/03/2026 20 each with Sam and Priya", "EUR"), ("dinner 60 pounds yesterday 20 each with Sam and Priya", "GBP"),
            ("dinner 60 rupees today 20 each with Sam and Priya", "INR"), ("dinner 60 dollars 20 each with Sam and Priya", "USD")
        ] {
            #expect(parse(text).amount == Money(minorUnits: 6000, currencyCode: code), "\(text)")
        }
        #expect(parse("dinner 9 euros 3 each with Sam and Priya").amount == Money(minorUnits: 900, currencyCode: "EUR"))
    }

    @Test func aCountAfterOnIsNotADay() {
        for (text, cents) in [
            ("spent on 4 tickets 25 each with Sam", 10_000), ("bet on 3 horses 10 each with Sam", 3000),
            ("spent on 4 tickets yesterday 25 each with Sam", 10_000),
            // an hour and a table are still no count
            ("at 7 dinner 20 each with Sam", 4000), ("dinner at 7 with Sam 20 each", 4000), ("table 4 drinks 20 each with Sam", 4000)
        ] as [(String, Int64)] {
            #expect(parse(text).amount == usd(cents), "\(text)")
        }
        for text in ["spent on 6 iced coffees 5 each with Sam", "spent on 4 coffee 5 each with Sam", "at 7 drinks 20 each with Sam"] {
            #expect(parse(text).amount == nil, "\(text)")
            #expect(parse(text).doubts == [.amount], "\(text)")
        }
    }

    @Test func aPriceEachBesideOneThingIsForEachPerson() {
        for (text, cents) in [
            ("1 pizza yesterday 12 each with Sam", 2400), ("1 ticket 1,200 each with Sam", 240_000), ("1 pizza 12 each with Sam", 2400),
            ("1 pizza yesterday 12 each", 1200)
        ] as [(String, Int64)] {
            #expect(parse(text).amount == usd(cents), "\(text)")
        }
    }

    @Test func aTotalIsStillReadBesideARoundedShare() {
        for (text, cents) in [
            ("pizza 25, 8.33 each with Sam and Priya", 2500), ("pizza 22, 7.33 each with Sam and Priya", 2200),
            ("pizza 70, 23.33 each with Sam and Priya", 7000), ("pizza 50, 16.67 each with Sam and Priya", 5000),
            ("pizza 50, 16.66 each with Sam and Priya", 5000), ("pizza 25, 8.33 each", 2500), ("pizza 25 total, 8.33 each", 2500),
            ("pizza 25 total, 9 each with Sam", 2500)
        ] as [(String, Int64)] {
            #expect(parse(text).amount == usd(cents), "\(text)")
        }
        // not a share rounded to a whole unit, nor what may be how many
        for text in [
            "pizza 25, 8 each with Sam and Priya", "gum 8, 0.99 each", "stickers 20, 0.99 each", "stickers 50, 1.20 each",
            "coffees 15 total, 3.50 each", "coffee 6 total, 3.50 each", "6 total coffees at 3 each",
            "coffees 3.50 each, 15 total", "pizza 1.20 each, 3 total with Sam"
        ] {
            #expect(parse(text).amount == nil, "\(text)")
            #expect(parse(text).doubts == [.amount], "\(text)")
        }
    }

    @Test func todayLeavesTheTitleAsYesterdayDoes() {
        for (text, title) in [
            ("Dinner today 60", "Dinner"), ("dinner 60 today with Sam", "Dinner"), ("Today lunch 20", "Lunch"),
            ("today's lunch 20", "Lunch"), ("Dinner with Sam Today 60", "Dinner"), ("dinner today for two 60", "Dinner for two")
        ] {
            let draft = parse(text)
            #expect(draft.title == title, "\(text)")
            #expect(draft.date == day(2026, 12, 4), "\(text)")
        }
        // the word never changes the amount
        #expect(parse("tickets 2 today 20 each with Sam").amount == usd(4000))
        // another day wins, so paying today for yesterday's dinner is yesterday's
        #expect(parse("paid today for dinner yesterday 60").date == day(2026, 12, 3))
    }

    @Test func todayInANameStays() {
        for (text, title) in [
            ("Today Cafe 12", "Today Cafe"), ("Cafe Today 12", "Cafe Today"), ("USA Today subscription 10", "USA Today subscription"),
            ("lunch at Today 30", "Lunch at Today"), ("Today's Special 20", "Today's Special"),
            ("the today show tickets 80", "Today show tickets")
        ] {
            let draft = parse(text)
            #expect(draft.title == title, "\(text)")
            #expect(draft.date == nil, "\(text)")
            #expect(draft.amount != nil, "\(text)")
        }
    }

    @Test func theModelsTitleKeepsTheDayAsTheRulesReadIt() async {
        for (text, picked, title) in [
            ("Today Cafe 12 with Sam", "Cafe", "Today Cafe"), ("Dinner today 60 with Sam", "Dinner today", "Dinner"),
            ("Dinner 60 12/03/2026 with Sam", "Dinner 12/03/2026", "Dinner"), ("Lunch special today 60 with Sam", "Lunch", "Lunch")
        ] {
            let smart = SmartQuickAddParser(
                reader: FixedReader(reading: QuickAddReading(title: picked)), categories: StubSuggester(result: nil)
            )
            #expect(await smart.parse(text, context: context()).title == title, "\(text)")
        }
    }

    @Test func aDateInNumbersIsReadInThePhonesOrder() {
        for (text, locale, date) in [
            ("dinner 60 on 12/03/2026 with Sam", "en_US", day(2026, 12, 3)),
            ("dinner 60 on 12/03/2026 with Sam", "en_GB", day(2026, 3, 12)),
            ("dinner 60 on 03/12/2026 with Sam", "en_GB", day(2026, 12, 3)),
            ("dinner 60 12-3-2026 with Sam", "en_US", day(2026, 12, 3)),
            ("dinner 60 3.12.2026 with Sam", "de_DE", day(2026, 12, 3)),
            // the same on every phone
            ("dinner 60 2026-11-20 with Sam", "en_GB", day(2026, 11, 20)),
            ("dinner 60 25/12/2025 with Sam", "en_US", day(2025, 12, 25)),
            // earlier today still counts
            ("dinner 60 12/04/2026 with Sam", "en_US", day(2026, 12, 4))
        ] as [(String, String, Date)] {
            let draft = parse(text, context(locale: locale))
            #expect(draft.date == date, "\(text) \(locale)")
            #expect(draft.amount == usd(6000), "\(text) \(locale)")
            #expect(draft.title == "Dinner", "\(text) \(locale)")
        }
    }

    @Test func theWordBeforeADateGoesWithIt() {
        let after = parse("dinner 60 on 12/03/2026 at 7pm")
        #expect(after.title == "Dinner at 7pm")
        #expect(after.amount == usd(6000))
        #expect(parse("cena 60 el 3/12/2026", context(currency: "EUR", locale: "es_ES")).title == "Cena")
        #expect(parse("dîner 60 le 3/12/2026 avec Sam", context(currency: "EUR", locale: "fr_FR")).date == day(2026, 12, 3))

        // "am" is "on" in German, and a clock after an hour in English
        let german = context(["Anna"], currency: "EUR", locale: "de_DE")
        for (text, cents) in [("Abendessen 60 am 3.12.2026 mit Anna", 6000), ("Kaffee 7 am 3.12.2026 mit Anna", 700), ("Essen 60,50 am 3.12.2026 mit Anna", 6050)] {
            let draft = parse(text, german)
            #expect(draft.amount == Money(minorUnits: Int64(cents), currencyCode: "EUR"), "\(text)")
            #expect(draft.date == day(2026, 12, 3), "\(text)")
            #expect(!draft.title.contains("am"), "\(text)")
        }
        // still to come, so it stays in the title with its word
        let planned = parse("Hotel 60 am 30.12.2026 mit Anna", german)
        #expect(planned.amount == Money(minorUnits: 6000, currencyCode: "EUR"))
        #expect(planned.title == "Hotel am 30.12.2026")
        let breakfast = parse("breakfast 7 am 12/03/2026 with Sam")
        #expect(breakfast.amount == nil)
        #expect(breakfast.title == "Breakfast 7 am")
    }

    /// It stays in the title, where the person can see it.
    @Test func aDateThatCannotBeToldIsNoDate() {
        for text in [
            // a day still to come, none at all, and too long ago
            "Hotel 12/05/2026", "Hotel 02/30/2026", "Hotel 13/13/2026", "Hotel 12/03/1999",
            // two days, and one that is 3 December to the payment reader
            "Hotel 11/01/2026 to 11/05/2026", "Hotel 03.12.2026",
            // no year, or half of one
            "Hotel 12/03", "Hotel 12/03/26"
        ] {
            let draft = parse(text + ", 300 with Sam")
            #expect(draft.date == nil, "\(text)")
            #expect(draft.title == text, "\(text)")
            #expect(draft.amount == usd(30_000), "\(text)")
        }
        // a day in words is the one that counts
        #expect(parse("dinner yesterday 60, booked 11/20/2026").date == day(2026, 12, 3))
    }

    @Test func noPartOfADateIsEverThePrice() async {
        for text in ["hotel 12-03-2026 with Sam", "hotel 12/03/2026 with Sam", "hotel 03.12.2026 with Sam", "hotel 12-05-2026 with Sam"] {
            #expect(parse(text).amount == nil, "\(text)")
            #expect(parse(text).doubts.isEmpty, "\(text)")
            // nor when the model picks it
            for picked in ["12", "3", "2026"] {
                let reading = QuickAddReading(title: "hotel", amount: picked)
                let smart = SmartQuickAddParser(reader: FixedReader(reading: reading), categories: StubSuggester(result: nil))
                #expect(await smart.parse(text, context: context()).amount == nil, "\(text) \(picked)")
            }
        }
        // not 25.12
        #expect(parse("lunch 25 dollars 12-03-2026").amount == usd(2500))
        #expect(QuickAddText.normalized("lunch 25 dollars 12-03-2026", locale: Locale(identifier: "en_US")) == "lunch 25 dollars 12-03-2026")
        #expect(parse("tickets 2 12/03/2026 500").amount == usd(50_000))
    }

    // MARK: Written years

    @Test func aWrittenYearIsPartOfTheDate() {
        for text in ["Dinner 60 on Dec 3 2024 with Sam", "Dinner 60 on Dec 3, 2024 with Sam", "Dinner 60 on 3 December 2024 with Sam"] {
            let draft = parse(text)
            #expect(draft.amount == usd(6000), "\(text)")
            #expect(draft.title == "Dinner", "\(text)")
            #expect(draft.date == day(2024, 12, 3), "\(text)")
            #expect(draft.participantNames == ["Sam Carter"], "\(text)")
        }
        let month = parse("rent 900 for December 2024")
        #expect(month.amount == usd(90_000))
        #expect(month.title == "Rent for December 2024")
        #expect(parse("dinner on Dec 3 2024").amount == nil)
    }

    @Test func aPriceAfterADayIsStillAPrice() {
        let hotel = parse("hotel Dec 3 2025 USD 45")
        #expect(hotel.amount == usd(4500) && hotel.date == day(2025, 12, 3) && hotel.title == "Hotel")
        for (text, code, date) in [
            ("hotel on March 15, 2025 CAD $45", "CAD", day(2025, 3, 15)), ("hotel Dec 3 2025 EUR €45", "EUR", day(2025, 12, 3)),
            ("NYE 2026 CAD $45", "CAD", nil)
        ] as [(String, String, Date?)] {
            let draft = parse(text)
            #expect(draft.amount == Money(minorUnits: 4500, currencyCode: code) && draft.date == date, "\(text)")
        }
        #expect(parse("rent 900 for Dec. 2024").amount == usd(90_000))
        #expect(parse("rent Dec 1 2000").amount == usd(200_000))
        #expect(parse("rent Dec 1 $2024").amount == usd(202_400))
        #expect(parse("rent Dec 1 2024 dollars").amount == usd(202_400))
        // too far off to be the year, but beside another price it isn't one either
        #expect(parse("dinner 60 on Dec 3 2030").amount == usd(6000))
        // a day still to come is no date for an expense
        let later = parse("dinner 60 on Dec 3 2027")
        #expect(later.amount == usd(6000) && later.date == nil && later.title == "Dinner")
    }

    @Test func theModelNeverChangesTheCurrencyBesideThePrice() async {
        struct Reader: QuickAddReader {
            var isAvailable = true
            func read(_ text: String, context: QuickAddContext) async throws -> QuickAddReading {
                QuickAddReading(
                    title: "hotel", amount: "45", currency: "USD", split: .adjustments,
                    adjustments: [.init(name: "Sam", amount: "20", isLess: true)]
                )
            }
        }
        let draft = await SmartQuickAddParser(reader: Reader())
            .parse("hotel on March 15, 2025 CAD $45 with Sam, Sam gets 20 less", context: context())
        #expect(draft.amount == Money(minorUnits: 4500, currencyCode: "CAD") && draft.currencyHint == "CAD")
        // US dollars off a price in Canadian ones
        #expect(draft.splitHint == nil)
    }

    @Test func theModelNeverTakesTheYearForThePrice() async {
        struct Reader: QuickAddReader {
            var isAvailable = true
            func read(_ text: String, context: QuickAddContext) async throws -> QuickAddReading {
                QuickAddReading(title: "dinner", amount: "2024")
            }
        }
        let draft = await SmartQuickAddParser(reader: Reader()).parse("dinner 60 on Dec 3 2024", context: context())
        #expect(draft.amount == usd(6000))
    }

    // MARK: Long names

    @Test func aNameOfThreeWordsIsOnePerson() {
        let group = context(["Ana Maria Silva", "Sam Carter"])
        for text in ["Ana Maria Silva paid 60 for dinner", "dinner 60 paid by Ana Maria Silva"] {
            let draft = parse(text, group)
            #expect(draft.payer == .person("Ana Maria Silva"), "\(text)")
            #expect(draft.participantNames == ["Ana Maria Silva"], "\(text)")
            #expect(draft.title == "Dinner", "\(text)")
            #expect(draft.amount == usd(6000), "\(text)")
        }
        let shared = parse("dinner 60 with Ana Maria Silva and Sam", group)
        #expect(shared.participantNames == ["Ana Maria Silva", "Sam Carter"])
        #expect(shared.title == "Dinner")
    }
}

private struct FixedReader: QuickAddReader {
    var reading: QuickAddReading
    var isAvailable: Bool { true }

    func read(_ text: String, context: QuickAddContext) async throws -> QuickAddReading { reading }
}
