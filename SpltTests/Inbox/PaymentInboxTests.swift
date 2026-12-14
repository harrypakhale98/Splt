import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Payment inbox")
struct PaymentInboxStateTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func usd(_ dollars: Int64) -> Money { Money(minorUnits: dollars * 100, currencyCode: "USD") }

    @Test func sameTapTwiceIsKeptOnce() {
        var state = PaymentInboxState()
        let first = state.capture(merchant: "NOBU #12", amount: usd(142), date: now, source: .wallet, now: now)
        let again = state.capture(merchant: "Nobu", amount: usd(142), date: now.addingTimeInterval(5), source: .wallet, now: now)
        #expect(first.isNew)
        #expect(!again.isNew)
        #expect(again.payment.id == first.payment.id)
        #expect(state.pending.count == 1)
        #expect(state.lastWalletCaptureAt == now)
    }

    @Test func aFoundCategoryIsStoredOnceAndKept() {
        var state = PaymentInboxState()
        let caught = state.capture(merchant: "Luigi's", amount: usd(60), date: now, source: .wallet, category: .dining, now: now).payment
        #expect(caught.category == .dining)
        state.setCategory(.shopping, for: caught.id)
        #expect(state.payment(id: caught.id)?.category == .dining)

        let unnamed = state.capture(merchant: "Kiosk 7", amount: usd(3), date: now, source: .wallet, now: now).payment
        state.setCategory(.drinks, for: unnamed.id)
        #expect(state.payment(id: unnamed.id)?.category == .drinks)
    }

    @Test func samePaymentLaterIsANewOne() {
        var state = PaymentInboxState()
        state.capture(merchant: "Nobu", amount: usd(142), date: now, source: .wallet, now: now)
        let later = state.capture(merchant: "Nobu", amount: usd(142), date: now.addingTimeInterval(600), source: .wallet, now: now)
        #expect(later.isNew)
        #expect(state.pending.count == 2)
    }

    @Test func emptyMerchantGetsAName() {
        var state = PaymentInboxState()
        let caught = state.capture(merchant: "  ", amount: usd(5), date: now, source: .text, now: now)
        #expect(!caught.payment.merchant.isEmpty)
        #expect(state.lastWalletCaptureAt == nil)
    }

    @Test func merchantKeyDropsStoreNumbers() {
        #expect(MerchantKey.make("STARBUCKS #1234") == "starbucks")
        #expect(MerchantKey.make("Blue Bottle Coffee") == "blue bottle coffee")
    }

    @Test func twoDismissalsMuteAndASplitRemembers() {
        var state = PaymentInboxState()
        let one = state.capture(merchant: "Blue Bottle", amount: usd(6), date: now, source: .wallet, now: now).payment
        let two = state.capture(merchant: "Blue Bottle", amount: usd(7), date: now.addingTimeInterval(86_400), source: .wallet, now: now).payment
        let mutedAfterOne = state.resolve(id: one.id, as: .dismissed, now: now)
        let mutedAfterTwo = state.resolve(id: two.id, as: .dismissed, now: now)
        #expect(!mutedAfterOne)
        #expect(mutedAfterTwo)
        #expect(state.memory(for: one)?.isMuted == true)

        let group = UUID()
        let dinner = state.capture(merchant: "Nobu", amount: usd(90), date: now, source: .wallet, now: now).payment
        state.resolve(id: dinner.id, as: .split, groupID: group, category: .dining, now: now)
        #expect(state.memory(for: dinner)?.groupID == group)
        #expect(state.memory(for: dinner)?.category == .dining)
        #expect(state.pending.isEmpty)
    }

    @Test func wrappingUpATripDoesNotMute() {
        var state = PaymentInboxState()
        for day in 0..<3 {
            let payment = state.capture(
                merchant: "Pastelaria", amount: usd(4), date: now.addingTimeInterval(Double(day) * 86_400), source: .wallet, now: now
            ).payment
            state.resolve(id: payment.id, as: .dismissed, learns: false, now: now)
        }
        #expect(state.merchants["pastelaria"]?.isMuted != true)
    }

    @Test func oldDecisionsAreForgotten() {
        var state = PaymentInboxState()
        let payment = state.capture(merchant: "Uber", amount: usd(20), date: now, source: .wallet, now: now).payment
        state.resolve(id: payment.id, as: .split, now: now)
        state.prune(now: now.addingTimeInterval(31 * 86_400))
        #expect(state.payments.isEmpty)
    }

    @Test func monthlyChargeIsRecurring() {
        var state = PaymentInboxState()
        let first = state.capture(merchant: "Netflix", amount: usd(15), date: now, source: .wallet, now: now).payment
        #expect(!state.isRecurring(first))
        let second = state.capture(merchant: "Netflix", amount: usd(15), date: now.addingTimeInterval(30 * 86_400), source: .wallet, now: now).payment
        #expect(state.isRecurring(second))
    }

    @Test func oneUnreadablePaymentLeavesTheRest() throws {
        let id = UUID()
        let json = """
        {"payments": [
          {"id": "\(id.uuidString)", "merchant": "Taqueria", "amount": {"minorUnits": 1200, "currencyCode": "USD"}, "date": 0},
          {"id": "not a uuid", "merchant": "Broken"}
        ],
        "merchants": {"taqueria": {"splitCount": 2}, "broken": {"isMuted": "yes"}}}
        """
        let state = try JSONDecoder().decode(PaymentInboxState.self, from: Data(json.utf8))
        #expect(state.payments.map(\.id) == [id])
        // fields added later default when an older file lacks them
        #expect(state.payments.first?.status == .pending)
        #expect(state.payments.first?.source == .wallet)
        #expect(state.merchants["taqueria"]?.splitCount == 2)
        #expect(state.merchants["broken"]?.isMuted == false)
    }

    @Test func anUnreadableFileIsPutAsideNotOverwritten() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = PaymentInboxFile(url: folder.appending(path: "PaymentInbox.json"))
        try Data("not json".utf8).write(to: file.url)
        file.update { $0.capture(merchant: "Cafe", amount: usd(4), date: now, source: .text, now: now) }
        let aside = try Data(contentsOf: folder.appending(path: "PaymentInbox.unreadable.json"))
        #expect(String(decoding: aside, as: UTF8.self) == "not json")
        #expect(file.read().payments.count == 1)
    }

    @Test func aFileThatCannotBeOpenedIsLeftAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)")
        let file = PaymentInboxFile(url: folder.appending(path: "PaymentInbox.json"))
        // something is there, but it can't be read as a file
        try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: true)
        let result = file.update { $0.capture(merchant: "Cafe", amount: usd(4), date: now, source: .text, now: now) }
        #expect(result == nil)
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false), isDirectory: &isFolder))
        #expect(isFolder.boolValue)
    }

    @Test func noFileYetStartsEmpty() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)")
        let file = PaymentInboxFile(url: folder.appending(path: "PaymentInbox.json"))
        #expect(file.read().payments.isEmpty)
        file.update { $0.capture(merchant: "Cafe", amount: usd(4), date: now, source: .text, now: now) }
        #expect(file.read().payments.count == 1)
    }
}

@Suite("Payment scoring")
struct PaymentScorerTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func at(hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: hour))!
    }

    private func payment(_ merchant: String, cents: Int64, hour: Int, currency: String = "USD") -> PendingPayment {
        PendingPayment(id: UUID(), merchant: merchant, amount: Money(minorUnits: cents, currencyCode: currency), date: at(hour: hour), source: .wallet)
    }

    @Test func bigPaymentGetsANudge() {
        let scorer = PaymentScorer(calendar: calendar)
        #expect(scorer.priority(of: payment("Apple Store", cents: 12_900, hour: 11), in: PaymentInboxState()) == .high)
    }

    @Test func morningCoffeeWaitsQuietly() {
        let scorer = PaymentScorer(calendar: calendar)
        #expect(scorer.priority(of: payment("Blue Bottle Coffee", cents: 650, hour: 8), in: PaymentInboxState()) == .normal)
    }

    @Test func dinnerIsLikelyShared() {
        let scorer = PaymentScorer(calendar: calendar)
        #expect(scorer.priority(of: payment("Pizza Restaurant", cents: 2_500, hour: 20), in: PaymentInboxState()) == .high)
        #expect(scorer.priority(of: payment("Pizza Restaurant", cents: 2_500, hour: 12), in: PaymentInboxState()) == .normal)
    }

    @Test func aDetectedCategoryCountsForScoring() {
        let scorer = PaymentScorer(calendar: calendar)
        // the word table knows nothing of "Luigi's", but the category found when it was caught says dinner
        var dinner = payment("Luigi's", cents: 2_500, hour: 20)
        #expect(scorer.priority(of: dinner, in: PaymentInboxState()) == .normal)
        dinner.category = .dining
        #expect(PaymentScorer.kind(of: dinner) == .dining)
        #expect(scorer.priority(of: dinner, in: PaymentInboxState()) == .high)
    }

    @Test func mutedMerchantStaysQuiet() {
        var state = PaymentInboxState()
        state.setMuted(true, merchantKey: "apple store")
        let scorer = PaymentScorer(calendar: calendar)
        #expect(scorer.priority(of: payment("Apple Store", cents: 50_000, hour: 11), in: state) == .quiet)
    }

    @Test func anythingOnATripIsShared() {
        let range = at(hour: 0)..<at(hour: 23)
        let scorer = PaymentScorer(calendar: calendar, tripRange: range)
        #expect(scorer.priority(of: payment("Kiosk", cents: 300, hour: 9, currency: "EUR"), in: PaymentInboxState()) == .high)
    }

    @Test func unknownCurrencyUsesWhatYouUsuallySpend() {
        var state = PaymentInboxState()
        let base = at(hour: 9)
        for (index, units) in [Int64(100), 120, 90, 110, 100].enumerated() {
            state.capture(merchant: "Shop \(index)", amount: Money(minorUnits: units * 100, currencyCode: "THB"),
                          date: base.addingTimeInterval(Double(index) * 3_600), source: .wallet, now: base)
        }
        #expect(PaymentScorer.bigAmount(for: "THB", in: state) == 25_000)
    }
}

@Suite("Bank text parsing")
struct PaymentTextParserTests {
    @Test func readsAnIndianUPIDebit() throws {
        let text = "Rs.1,250.00 debited from A/c XX1234 on 12-11-26 to VPA swiggy.food@icici (UPI Ref 6312). Not you? Call 1800"
        let parsed = try #require(PaymentTextParser.parse(text, localCurrency: "INR"))
        #expect(parsed.amount == Money(minorUnits: 125_000, currencyCode: "INR"))
        #expect(parsed.merchant == "swiggy food")
    }

    @Test func readsACardAlert() throws {
        let parsed = try #require(PaymentTextParser.parse("You spent $42.50 at NOBU MALIBU on your card ending 1234.", localCurrency: "USD"))
        #expect(parsed.amount == Money(minorUnits: 4_250, currencyCode: "USD"))
        #expect(parsed.merchant == "Nobu Malibu")
    }

    @Test(arguments: [
        ("Paid 45.00 USD 14:32 at Blue Bottle", "USD", 4_500),
        ("Bezahlt 12,50 € 14:32 Uhr bei Rewe", "EUR", 1_250),
        ("Purchase of 23.50 EUR 12/03 at Fnac", "EUR", 2_350),
        ("You paid 1,250.00 AED 05-Dec-2025 at Carrefour", "AED", 125_000),
        ("Card 1234 USD 45.00 charged at Target", "USD", 4_500),
        ("You sent a payment of $32.00 USD to Sam Reed.", "USD", 3_200),
    ])
    func aNumberAfterTheCurrencyIsNotTakenForTheAmount(text: String, code: String, minor: Int64) throws {
        let parsed = try #require(PaymentTextParser.parse(text, localCurrency: code))
        #expect(parsed.amount == Money(minorUnits: minor, currencyCode: code))
    }

    @Test(arguments: [
        // a dollar phone elsewhere: the written code says which dollars
        ("You sent a payment of $32.00 USD to Sam Reed.", "CAD", "USD", 3_200),
        ("Paid $1,250 USD at Apple", "AUD", "USD", 125_000),
        // no decimals on either side: the currency written first
        ("Card ending 4521 INR 500 spent at Chai Point", "INR", "INR", 50_000),
        ("Card 1234 JPY 5,000 used at Lawson", "JPY", "JPY", 5_000),
    ])
    func aCurrencyBetweenTwoNumbersStillReadsAnAmount(text: String, local: String, code: String, minor: Int64) throws {
        let parsed = try #require(PaymentTextParser.parse(text, localCurrency: local))
        #expect(parsed.amount == Money(minorUnits: minor, currencyCode: code))
    }

    @Test(arguments: [
        // "kr" and "kr." read the same symbol two ways; a time after the amount is not a second one
        ("Paid 250,00 kr. 14:32 at ICA", "SEK", "SEK", 25_000),
        ("Spent EUR 45.00 USD 14:32", "USD", "EUR", 4_500),
        ("Spent USD 12.00 EUR 5.00 at Fnac", "USD", "USD", 1_200),
        ("Paid 05-Dec-2025 SEK 120,00 at ICA", "SEK", "SEK", 12_000),
        // a reference stuck to the amount is not a date, so the card number never wins
        ("Debited: Card 4521 INR 500.00-UPI/12345 SWIGGY", "INR", "INR", 50_000),
        // the card number before a foreign amount and its local one
        ("Purchase on Card 4521 USD 45.00 AED 165.30 at AMAZON.COM", "AED", "USD", 4_500),
        // a date written year first
        ("Paid 12 USD 2025-12-03 at CVS", "USD", "USD", 1_200),
        ("Paid 120 SEK 2025-12-03 ICA Maxi", "SEK", "SEK", 12_000),
    ])
    func anAmountNextToATimeOrAnotherCurrencyIsReadRight(text: String, local: String, code: String, minor: Int64) throws {
        let parsed = try #require(PaymentTextParser.parse(text, localCurrency: local))
        #expect(parsed.amount == Money(minorUnits: minor, currencyCode: code))
    }

    @Test func aTimeWithDotsIsNeverTheAmount() {
        for (text, local) in [("Paid 249,00 SEK 14.32 ICA Maxi", "SEK"), ("Paid 45.50 CHF 12.03. Migros", "CHF")] {
            let amount = PaymentTextParser.parse(text, localCurrency: local)?.amount
            #expect(amount == nil || amount?.minorUnits == 24_900 || amount?.minorUnits == 4_550, "\(text)")
        }
    }

    @Test func aLongLineOfAmountsIsReadQuickly() {
        let start = Date()
        for unit in ["1.00 USD ", "USD 1.00 EUR ", "1 USD 2 "] {
            _ = PaymentTextParser.located(in: String(repeating: unit, count: 3_000), localCurrency: "USD")
        }
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func overlappingReadingsAreNeverBothKept() {
        for (text, local) in [("Köp 250,00 kr. 14:32 ICA", "SEK"), ("250,00 kr. 1 stk", "NOK"), ("Købt 199,00 kr. 2 stk", "DKK")] {
            let found = PaymentTextParser.located(in: text, localCurrency: local)
            for (index, one) in found.enumerated() {
                #expect(!found[(index + 1)...].contains { $0.range.overlaps(one.range) }, "\(text)")
            }
        }
    }

    @Test(arguments: [
        // either number could be the amount, so neither is taken
        ("Spent 99.00 GBP 2 items at Boots", "GBP", [String]()),
        ("On 05.12 INR 500 debited at Chai Point", "INR", []),
        // a time or date written with dots looks like money too
        ("Spent 500.00 INR 05.12 at Swiggy", "INR", []),
        ("Paid 45 EUR 03.12 REWE", "EUR", ["4500 EUR"]),
        // the dollars or the rupees: never the rate between them
        ("Txn of USD 50.00 at 83.25 INR 4162 debited", "INR", ["5000 USD"]),
        // two amounts in a row: either one, but never the second number in the first currency
        ("Purchase of 45.00 USD 41.20 EUR at Fnac", "EUR", ["4500 USD", "4120 EUR"]),
    ])
    func aTextThatCouldMeanEitherNeverGivesAWrongAmountOrFallsOver(text: String, local: String, allowed: [String]) {
        guard let amount = PaymentTextParser.parse(text, localCurrency: local)?.amount else { return }
        #expect(allowed.contains("\(amount.minorUnits) \(amount.currencyCode)"), "\(text) read as \(amount)")
    }

    @Test func readsEuroWithACommaDecimal() throws {
        let parsed = try #require(PaymentTextParser.parse("Card payment of 12,50 € at Café Lisboa was charged.", localCurrency: "EUR"))
        #expect(parsed.amount == Money(minorUnits: 1_250, currencyCode: "EUR"))
    }

    @Test func skipsCodesOffersAndMoneyComingIn() {
        #expect(PaymentTextParser.parse("123456 is your OTP for a payment of Rs 500 at Amazon. Do not share.", localCurrency: "INR") == nil)
        #expect(PaymentTextParser.parse("Rs 5,000 credited to your account from Priya.", localCurrency: "INR") == nil)
        #expect(PaymentTextParser.parse("Get 20% cashback offer! Spend Rs 999 at Myntra today.", localCurrency: "INR") == nil)
        #expect(PaymentTextParser.parse("Refund of $20.00 to your card from Uber.", localCurrency: "USD") == nil)
    }

    @Test func readsIndianGrouping() {
        #expect(PaymentTextParser.decimal("1,00,000") == 100_000)
        #expect(PaymentTextParser.decimal("1.234,50") == Decimal(string: "1234.5"))
        #expect(PaymentTextParser.decimal("1.2.3") == nil)
    }

    @Test func readsOneDecimalAndDotThousands() throws {
        #expect(PaymentTextParser.decimal("12,5") == Decimal(string: "12.5"))
        #expect(PaymentTextParser.decimal("1.234") == 1_234)
        #expect(PaymentTextParser.decimal("1.234.567") == 1_234_567)
        #expect(PaymentTextParser.decimal("1,234") == 1_234)
        #expect(PaymentTextParser.decimal("1.50") == Decimal(string: "1.5"))
        let parsed = try #require(PaymentTextParser.parse("Card payment of 1.234 € at Hotel Lisboa was charged.", localCurrency: "EUR"))
        #expect(parsed.amount == Money(minorUnits: 123_400, currencyCode: "EUR"))
    }

    @Test func screenshotPrefersTheTotalLine() {
        let reading = ScreenshotPaymentReader.reading(
            from: ["9:41", "Latest Transactions", "Trattoria Roma", "Pasta €18.00", "Wine €24.00", "Total €42.00"],
            localCurrency: "EUR"
        )
        #expect(reading.merchant == "Trattoria Roma")
        #expect(reading.amount == Money(minorUnits: 4_200, currencyCode: "EUR"))
    }
}

@MainActor
@Suite("Payment splitting and trips")
struct PaymentSplitterTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    @Test func splitsLikeTheGroupUsuallyDoes() throws {
        let services = try DataServices.inMemory()
        let me = try services.people.ensureMe(name: "Me")
        let leo = Person(name: "Leo")
        try services.people.add(leo)
        let group = SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [me.id, leo.id])
        try services.groups.create(group)
        let payment = PendingPayment(
            id: UUID(), merchant: "Trader Joe's", amount: Money(minorUnits: 6_000, currencyCode: "USD"), date: Date(), source: .wallet
        )
        let expense = try PaymentSplitter(services: services).split(payment, into: group, category: nil)
        #expect(expense.payers == [me.id: payment.amount])
        #expect(expense.split == .equal(participants: [me.id, leo.id]))
        #expect(try services.expenses.expenses(in: group.id).count == 1)
    }

    @Test func tripCoversWholeDays() throws {
        // saved as the app saves trip days, from dates picked at any time of day
        let start = TripDay.stored(calendar.date(from: DateComponents(year: 2027, month: 5, day: 1, hour: 15))!, calendar: calendar)
        let end = TripDay.stored(calendar.date(from: DateComponents(year: 2027, month: 5, day: 4, hour: 9))!, calendar: calendar)
        let trip = SplitGroup(name: "Lisbon", currencyCode: "EUR", kind: .trip, tripStart: start, tripEnd: end)
        let range = try #require(SplitTargetPicker.tripRange(of: trip, calendar: calendar))
        #expect(range.lowerBound == calendar.date(from: DateComponents(year: 2027, month: 5, day: 1)))
        #expect(range.upperBound == calendar.date(from: DateComponents(year: 2027, month: 5, day: 5)))
        let lateOnLastDay = calendar.date(from: DateComponents(year: 2027, month: 5, day: 4, hour: 23))!
        #expect(SplitTargetPicker.activeTrip(among: [trip], on: lateOnLastDay, calendar: calendar)?.id == trip.id)
        #expect(SplitTargetPicker.activeTrip(among: [trip], on: range.upperBound, calendar: calendar) == nil)
    }

    /// An inbox in its own file with two payments waiting from a trip, and the wrap-up offered for them.
    private func tripToWrapUp() throws -> (services: DataServices, inbox: PaymentInbox, wrapUp: InboxReview.WrapUp) {
        let services = try DataServices.inMemory()
        let me = try services.people.ensureMe(name: "Me")
        let leo = Person(name: "Leo")
        try services.people.add(leo)
        let trip = SplitGroup(name: "Lisbon", currencyCode: "EUR", kind: .trip, memberIDs: [me.id, leo.id])
        try services.groups.create(trip)
        let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "PaymentInbox-\(UUID().uuidString).json"))
        let now = Date()
        let taxi = try #require(file.update {
            $0.capture(merchant: "Taxi", amount: Money(minorUnits: 2_400, currencyCode: "EUR"), date: now, source: .wallet, now: now).payment
        })
        let dinner = try #require(file.update {
            $0.capture(
                merchant: "Time Out Market", amount: Money(minorUnits: 8_600, currencyCode: "EUR"),
                date: now.addingTimeInterval(3_600), source: .wallet, now: now
            ).payment
        })
        let inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        let wrapUp = InboxReview.WrapUp(trip: trip, payments: [taxi, dinner], offeredUntil: now.addingTimeInterval(14 * 86_400))
        return (services, inbox, wrapUp)
    }

    @Test func aPaymentIsNeverSplitTwice() throws {
        let (services, inbox, wrapUp) = try tripToWrapUp()
        let taxi = wrapUp.payments[0]
        #expect(try inbox.split(taxi, into: wrapUp.trip, services: services) != nil)
        // the wrap-up still holds the payment as it was when the sheet opened
        #expect(try inbox.split(taxi, into: wrapUp.trip, services: services) == nil)
        #expect(try services.expenses.expenses(in: wrapUp.trip.id, includeDeleted: false).count == 1)
    }

    @Test func tryingAWrapUpAgainAddsEachPaymentOnce() throws {
        let (services, inbox, wrapUp) = try tripToWrapUp()
        let controller = InboxController(services: services, inbox: inbox)
        let kept = Set(wrapUp.payments.map(\.id))
        // the first try split the taxi before it stopped
        try inbox.split(wrapUp.payments[0], into: wrapUp.trip, services: services)

        #expect(controller.wrapUp(wrapUp, keeping: kept))
        let expenses = try services.expenses.expenses(in: wrapUp.trip.id, includeDeleted: false)
        #expect(expenses.map(\.title).sorted() == ["Taxi", "Time Out Market"])
        #expect(wrapUp.payments.allSatisfy { inbox.payment(id: $0.id)?.status == .split })
        #expect(controller.errorMessage == nil)
    }

    @Test func aPaymentKeptAsMineIsLeftOutOfTheWrapUp() throws {
        let (services, inbox, wrapUp) = try tripToWrapUp()
        let controller = InboxController(services: services, inbox: inbox)
        let dinner = wrapUp.payments[1]
        // marked Mine from its notification while the wrap-up was open
        inbox.dismiss(dinner.id)

        #expect(controller.wrapUp(wrapUp, keeping: Set(wrapUp.payments.map(\.id))))
        let expenses = try services.expenses.expenses(in: wrapUp.trip.id, includeDeleted: false)
        #expect(expenses.map(\.title) == ["Taxi"])
        #expect(inbox.payment(id: dinner.id)?.status == .dismissed)
    }

    @Test func paymentLinkRoundTrips() {
        let id = UUID()
        #expect(DeepLink(url: DeepLink.payment(id).url) == .payment(id))
    }
}
