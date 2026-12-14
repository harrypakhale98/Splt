import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Catching the right payment")
struct PaymentCaptureAccuracyTests {
    private func money(_ units: Int64, _ code: String) -> Money { Money(minorUnits: units, currencyCode: code) }

    private func amount(_ text: String, _ local: String = "USD") -> Money? {
        PaymentTextParser.parse(text, localCurrency: local)?.amount
    }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// 4 December 2026, 10:00 UTC.
    private var now: Date { utc.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 10))! }

    // MARK: Balances and which amount

    @Test func screenshotSkipsTheBalance() {
        let bank = ScreenshotPaymentReader.reading(
            from: ["9:41", "‹ Accounts   Chase", "Available balance", "$3,210.55", "Transaction Details", "WHOLE FOODS MARKET", "$67.89"],
            localCurrency: "USD"
        )
        #expect(bank.amount == money(6_789, "USD"))
        #expect(bank.merchant == "WHOLE FOODS MARKET")

        let card = ScreenshotPaymentReader.reading(
            from: ["9:41", "‹ Wallet", "Card Balance   Payment Due", "$1,482.35   Dec 31", "$8,517.65 Available",
                   "Latest Transactions", "Blue Bottle Coffee   $6.50", "Trader Joe's   $84.17"],
            localCurrency: "USD"
        )
        #expect(card.amount == money(650, "USD"))
        #expect(card.merchant == "Blue Bottle Coffee")
    }

    @Test func textSkipsBalancesAndPrefersTheCharge() {
        #expect(amount("Chase: Your available balance is $1,234.56. A $45.00 purchase at CVS was made.") == money(4_500, "USD"))
        #expect(amount("Avl Bal: INR 5,000.00. INR 250.00 debited from A/c XX12 at BLINKIT on 03-12-26.", "INR") == money(25_000, "INR"))
        #expect(amount("Discover: Your pending transaction of $85.00 at CHEVRON 0091 has posted as $52.37.") == money(5_237, "USD"))
        #expect(amount("Hotel Marriott: A $200.00 hold was placed and you were charged $189.00 at checkout.") == money(18_900, "USD"))
        let email = "Order from Chipotle\nBurrito Bowl $12.85\nChips & Queso $5.40\nSubtotal $18.25\nTotal $25.40\nCharged to Visa ending in 1234"
        #expect(amount(email) == money(2_540, "USD"))
    }

    // MARK: Numbers and currencies

    @Test func readsSpaceAndApostropheGrouping() {
        #expect(amount("You spent 2 450,00 € at Galeries Lafayette", "EUR") == money(245_000, "EUR"))
        #expect(amount("You spent 1\u{202F}234,56\u{00A0}€ at Fnac Paris", "EUR") == money(123_456, "EUR"))
        #expect(amount("Payment of CHF 1'234.50 at Jelmoli was charged.", "CHF") == money(123_450, "CHF"))
        #expect(amount("Paid KWD 12.500 at Alshaya", "KWD") == money(12_500, "KWD"))
    }

    @Test func readsForeignDollarsAndYuan() {
        #expect(amount("Paid A$45.00 at Bondi Icebergs") == money(4_500, "AUD"))
        #expect(amount("Paid S$12.80 at Toast Box", "INR") == money(1_280, "SGD"))
        #expect(amount("Paid R$ 45,90 at Padaria Bella Paulista") == money(4_590, "BRL"))
        #expect(amount("You paid Mex$250.00 at OXXO") == money(25_000, "MXN"))
        #expect(amount("Paid ¥45.50 at Luckin Coffee", "CNY") == money(4_550, "CNY"))
        #expect(amount("Paid ¥4,500 at Ichiran Shibuya", "USD") == money(4_500, "JPY"))
        // on a yuan phone a whole ¥ amount may be yen, so it is left out rather than read as yuan
        #expect(amount("Paid ¥4,500 at Ichiran Shibuya", "CNY") == nil)
        #expect(amount("Paid ¥4,500.00 at Ichiran Shibuya", "CNY") == money(450_000, "CNY"))
        #expect(amount("Paid ₩15,000 at Olive Young") == money(15_000, "KRW"))
        #expect(amount("Paid 450 kr at ICA Maxi", "SEK") == money(45_000, "SEK"))
        #expect(amount("Paid 450 kr at ICA Maxi", "USD") == nil)
    }

    @Test func rsInsideAWordIsNotRupees() {
        #expect(amount("BURGERS 2GO: $14.50 charged to your card ending 1234.") == money(1_450, "USD"))
        #expect(amount("You spent $12.00 at Tours 4 Less Kiosk.") == money(1_200, "USD"))
    }

    // MARK: Money coming in

    @Test func moneyComingInIsSkipped() {
        #expect(amount("Venmo: Alex Kim paid you $25.00 for pizza") == nil)
        #expect(amount("Zelle: Maria Lopez sent you $150.00.") == nil)
        #expect(amount("Amex: Your payment of $500.00 was received. Thank you.") == nil)
        #expect(amount("Bank of America: A credit of $35.00 from UBER *TRIP was posted to your account.") == nil)
        #expect(amount("Capital One: A reversal of $12.50 for your purchase at STARBUCKS was posted.") == nil)
        #expect(amount("Chase: Your return credit of $64.99 for your purchase at NORDSTROM has posted.") == nil)
        #expect(amount("Zelle: You sent $150.00 to Maria Lopez.") == money(15_000, "USD"))
    }

    @Test func screenshotSkipsMoneyComingIn() {
        #expect(ScreenshotPaymentReader.reading(from: ["Alex Kim paid you", "+$25.00", "for pizza"], localCurrency: "USD").amount == nil)
        #expect(ScreenshotPaymentReader.reading(from: ["Done", "Uber", "Refund", "+$20.00", "Total   +$20.00"], localCurrency: "USD").amount == nil)
        let lock = ScreenshotPaymentReader.reading(
            from: ["Thursday 4 December", "9:41", "Monzo   now", "Ben sent you £20", "Monzo   now", "You spent £12.40 at Pret A Manger"],
            localCurrency: "GBP"
        )
        #expect(lock.amount == money(1_240, "GBP"))
        #expect(lock.merchant == "Pret A Manger")
    }

    // MARK: Whole words

    @Test func blockersAndDebitsMatchWholeWords() {
        #expect(amount("You spent $38.00 at Hotpot Garden with your card ending 2201.") == money(3_800, "USD"))
        #expect(amount("Paid $24.00 at Darwin Brewing Co with Apple Card.") == money(2_400, "USD"))
        #expect(amount("Card purchase of $15.00 at Coffee Offerings on 12/03.") == money(1_500, "USD"))
        #expect(amount("Capital One: A charge of $112.40 was made at SHELL OIL 57444.") == money(11_240, "USD"))
        #expect(amount("Your debit card ending in 9910 was used for $23.17 at TRADER JOE'S #552.") == money(2_317, "USD"))
        #expect(amount("Chase: A $1,234.56 transaction with DELTA AIR LINES was made on your card.") == money(123_456, "USD"))
        #expect(amount("Your OTP for transaction of Rs.4,999 at FLIPKART is 482913.", "INR") == nil)
    }

    // MARK: Paper receipts

    @Test func receiptTotalNeedsNoCurrencySign() {
        let receipt = ScreenshotPaymentReader.reading(
            from: ["CORNER GROCERY", "MILK   3.49", "BREAD   8.91", "SUBTOTAL   12.40", "TAX   0.99", "TOTAL   13.39", "CASH   20.00", "CHANGE   6.61"],
            localCurrency: "USD"
        )
        #expect(receipt.amount == money(1_339, "USD"))
        #expect(receipt.merchant == "CORNER GROCERY")
        #expect(ScreenshotPaymentReader.reading(from: ["Total items   3"], localCurrency: "USD").amount == nil)
    }

    // MARK: Screen furniture

    @Test func merchantSkipsScreenFurniture() {
        let sms = ScreenshotPaymentReader.reading(
            from: ["9:41", "<", "HDFCBK", "Text Message • SMS", "Today 10:32",
                   "Rs.1,250.00 debited from A/c XX4821 on 03-12-26 to VPA swiggy@icici. Avl Bal Rs.23,456.78"],
            localCurrency: "INR"
        )
        #expect(sms.amount == money(125_000, "INR"))
        #expect(sms.merchant == "swiggy")
        let email = ScreenshotPaymentReader.reading(
            from: ["< Inbox", "Uber Receipts   Yesterday at 8:14 PM", "To: me", "Your order with Uber Eats", "Nopalito", "Total   $39.90"],
            localCurrency: "USD"
        )
        #expect(email.merchant == "Nopalito")
        let notification = ScreenshotPaymentReader.reading(
            from: ["Thursday 4 December", "9:41", "Trader Joe's   now", "$84.17 with Apple Card."], localCurrency: "USD"
        )
        #expect(notification.merchant == "Trader Joe's")
    }

    // MARK: Dates

    @Test func readsTheDayAndTimeOfAPayment() throws {
        let found = try #require(PaymentDateReader.find(in: "$67.89 at WHOLE FOODS on 12/03/2026 7:42 PM.", now: now, calendar: utc, monthFirst: true))
        #expect(found.hasTime)
        #expect(found.date == utc.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 19, minute: 42)))

        let dayOnly = try #require(PaymentDateReader.find(in: "Rs.120 sent on 03-12-26 to Chai Point", now: now, calendar: utc, monthFirst: false))
        #expect(!dayOnly.hasTime)
        #expect(utc.component(.day, from: dayOnly.date) == 3)

        let yesterday = try #require(PaymentDateReader.find(in: "Yesterday, 6:12 PM", now: now, calendar: utc, monthFirst: true))
        #expect(yesterday.date == utc.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 18, minute: 12)))
        #expect(PaymentDateReader.find(in: "Txn on 2026-12-03:10:21:44 at MAKEMYTRIP", now: now, calendar: utc, monthFirst: false)?.date
            == utc.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 10, minute: 21)))
    }

    @Test func neverAFutureOrStaleDate() {
        // later today, a day still to come this year, and a due date: all fall back to now
        #expect(PaymentDateReader.find(in: "Today, 11:30 PM", now: now, calendar: utc, monthFirst: true) == nil)
        #expect(PaymentDateReader.find(in: "Payment due Dec 31", now: now, calendar: utc, monthFirst: true) == nil)
        #expect(PaymentDateReader.find(in: "on 12/04", now: now, calendar: utc, monthFirst: true) == nil)
        #expect(PaymentDateReader.find(in: "on 03/02/2026", now: now, calendar: utc, monthFirst: false) == nil)
        // a late December text read in January is last year's
        let january = utc.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 9))!
        let found = PaymentDateReader.find(in: "on Dec 28", now: january, calendar: utc, monthFirst: true)
        #expect(found.map { utc.component(.year, from: $0.date) } == 2026)
    }
}
