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
        // with no currency and no locale that groups with spaces, a count and a price stay apart
        #expect(parse("tickets 2 500 with Sam").amount?.minorUnits == 50_000)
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
}

private struct FixedReader: QuickAddReader {
    var reading: QuickAddReading
    var isAvailable: Bool { true }

    func read(_ text: String, context: QuickAddContext) async throws -> QuickAddReading { reading }
}
