import Foundation
import SpltCore
import Testing
@testable import Splt

/// A bank text or screenshot often gives only the day. The payment is then saved at midday, and says so.
@Suite("Payments with only a day")
struct PaymentTimeUnknownTests {
    private let calendar = Calendar.current
    private let english = Locale(identifier: "en_US")

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private func usd(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "USD") }

    /// Taqueria on November 15, shared the next morning from a screenshot that gives only the day.
    private func dayOnly(source: PendingPayment.Source = .screenshot) -> PaymentInboxState {
        var state = PaymentInboxState()
        state.capture(merchant: "Taqueria", amount: usd(6_480), date: at(15, 12), source: source, timeKnown: false, now: at(16, 9))
        return state
    }

    // MARK: What it says

    @Test func itSaysTheDayAndNeverATime() throws {
        let payment = try #require(dayOnly().pending.first)
        #expect(!payment.isTimeKnown)
        func when(_ now: Date) -> String {
            PaymentWhen.text(for: payment.date, timeKnown: payment.isTimeKnown, now: now, calendar: calendar, locale: english)
        }
        // 21 hours after midday, and 5 hours after it, as the day would be written in a time zone further west
        #expect(when(at(16, 9)) == "yesterday")
        #expect(when(at(16, 23, 59)) == "yesterday")
        #expect(when(at(15, 17)) == "today")
        #expect(when(at(17, 0, 1)) == "Nov 15")
        #expect(PaymentWhen.textWithTime(for: payment, now: at(16, 9), calendar: calendar, locale: english) == "yesterday")
        #expect(PaymentWhen.textWithTime(for: payment, now: at(20, 9), calendar: calendar, locale: english) == "Nov 15")
    }

    @Test func oneWithATimeStillSaysIt() {
        var state = PaymentInboxState()
        let payment = state.capture(merchant: "Nobu", amount: usd(9_000), date: at(15, 20, 10), source: .wallet, now: at(15, 20, 10)).payment
        #expect(payment.isTimeKnown)
        // the space before PM is a narrow one
        let said = PaymentWhen.textWithTime(for: payment, now: at(20, 9), calendar: calendar, locale: english)
        #expect(said.replacingOccurrences(of: "\u{202F}", with: " ") == "Nov 15 · 8:10 PM")
        #expect(PaymentWhen.text(for: payment.date, timeKnown: true, now: at(15, 22, 10), calendar: calendar, locale: english) == "2 hours ago")
    }

    @Test func theDayHoldsWhenTheClocksChange() {
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = TimeZone(identifier: "America/New_York")!
        // the clocks went back on November 1, 2026, and forward on March 8
        for (month, day) in [(11, 1), (3, 8)] {
            let midday = newYork.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
            let next = newYork.date(from: DateComponents(year: 2026, month: month, day: day + 1, hour: 0, minute: 5))!
            #expect(PaymentWhen.text(for: midday, timeKnown: false, now: midday, calendar: newYork, locale: english) == "today")
            #expect(PaymentWhen.text(for: midday, timeKnown: false, now: next, calendar: newYork, locale: english) == "yesterday")
        }
    }

    // MARK: What it is taken for

    /// Its midday is six in the evening further east, which says nothing about dinner.
    @Test func itIsNeverTakenForDinner() {
        var east = calendar
        east.timeZone = TimeZone(secondsFromGMT: calendar.timeZone.secondsFromGMT(for: at(15, 12)) + 6 * 3_600)!
        func priority(timeKnown: Bool, cents: Int64 = 2_500) -> PaymentPriority {
            var state = PaymentInboxState()
            let payment = state.capture(
                merchant: "Pizza Restaurant", amount: usd(cents), date: at(15, 12), source: .screenshot, timeKnown: timeKnown, now: at(16, 9)
            ).payment
            return PaymentScorer(calendar: east).priority(of: payment, in: PaymentInboxState())
        }
        #expect(priority(timeKnown: true) == .high)
        #expect(priority(timeKnown: false) == .normal)
        // a big one is still asked about, whenever it was
        #expect(priority(timeKnown: false, cents: 9_000) == .high)
    }

    @MainActor
    @Test func itIsNeverPutWithAnExpenseNearMidday() throws {
        let services = try DataServices.inMemory()
        let me = try services.people.ensureMe(name: "Me")
        let sam = Person(name: "Sam")
        try services.people.add(sam)
        let flat = SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [me.id, sam.id])
        let club = SplitGroup(name: "Club", currencyCode: "USD", memberIDs: [me.id, sam.id])
        for group in [flat, club] { try services.groups.create(group) }
        // Flat is used most, and Club had lunch at one that day
        for (group, date) in [(flat, at(13, 9)), (flat, at(14, 9)), (club, at(15, 13))] {
            try services.expenses.add(Expense(
                groupID: group.id, title: "Lunch", total: usd(900), date: date, paidBy: me.id, split: .equal(participants: [me.id, sam.id])
            ))
        }
        let picker = SplitTargetPicker(
            services: services, now: at(16, 9), earliest: at(10, 0), calendar: calendar, defaults: isolatedDefaults(), shared: isolatedDefaults()
        )
        func target(timeKnown: Bool) -> String? {
            var state = PaymentInboxState()
            let payment = state.capture(
                merchant: "Taqueria", amount: usd(6_480), date: at(15, 12), source: .screenshot, timeKnown: timeKnown, now: at(16, 9)
            ).payment
            return picker.target(for: payment, memory: nil)?.name
        }
        #expect(target(timeKnown: true) == "Club")
        #expect(target(timeKnown: false) == "Flat")
    }

    // MARK: The file

    @Test func itIsKeptInTheFileAndReadBothWays() throws {
        let state = dayOnly()
        let data = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(PaymentInboxState.self, from: data) == state)

        // what an older build decodes: it knows nothing of `hasTime`, and skips it
        struct Older: Decodable {
            struct Payment: Decodable {
                var merchant: String
                var date: Date
                var source: String
            }
            var payments: [Payment]
        }
        let older = try JSONDecoder().decode(Older.self, from: data)
        #expect(older.payments.map(\.date) == [at(15, 12)])

        // a file from an older build, and one where the field makes no sense, both still read
        for field in ["", #", "hasTime": "no""#] {
            let json = """
            {"payments": [{"id": "\(UUID().uuidString)", "merchant": "Taqueria", "amount": {"minorUnits": 6480, "currencyCode": "USD"},
              "date": 0, "source": "screenshot"\(field)}], "merchants": {}}
            """
            let read = try JSONDecoder().decode(PaymentInboxState.self, from: Data(json.utf8))
            #expect(read.payments.map(\.isTimeKnown) == [true])
        }
    }

    // MARK: The same payment caught again

    @Test(arguments: [PendingPayment.Source.wallet, .text, .screenshot])
    func aLaterCaptureWithTheTimeGivesIt(source: PendingPayment.Source) throws {
        var state = dayOnly()
        let first = try #require(state.pending.first)
        let again = state.capture(merchant: "TAQUERIA", amount: usd(6_480), date: at(15, 19, 42), source: source, now: at(16, 10))
        #expect(!again.isNew)
        #expect(state.payments.map(\.id) == [first.id])
        #expect(state.payments.map(\.date) == [at(15, 19, 42)])
        #expect(state.payments.map(\.isTimeKnown) == [true])
    }

    @Test func aLaterCaptureWithOnlyTheDayKeepsTheTime() {
        var state = PaymentInboxState()
        state.capture(merchant: "Taqueria", amount: usd(6_480), date: at(15, 19, 42), source: .wallet, now: at(15, 19, 42))
        #expect(!state.capture(merchant: "Taqueria", amount: usd(6_480), date: at(15, 12), source: .text, timeKnown: false, now: at(16, 9)).isNew)
        #expect(state.payments.map(\.date) == [at(15, 19, 42)])
        #expect(state.payments.map(\.isTimeKnown) == [true])
    }

    @Test func anotherShopAtMiddayOrAnotherDayIsAnotherPayment() {
        var state = dayOnly()
        // within ten minutes of the midday it was given, which says nothing about when it was paid
        #expect(state.capture(merchant: "Safeway", amount: usd(6_480), date: at(15, 12, 5), source: .wallet, now: at(16, 9)).isNew)
        #expect(state.capture(merchant: "Taqueria", amount: usd(6_480), date: at(16, 8), source: .wallet, now: at(16, 9)).isNew)
        #expect(state.capture(merchant: "Taqueria", amount: usd(6_500), date: at(15, 19), source: .wallet, now: at(16, 9)).isNew)
        #expect(state.payments.count == 4)
        #expect(state.payments.first?.isTimeKnown == false)
    }

    /// "7-11" has no word to compare, and the very same screenshot shared twice is still one payment.
    @Test func theSameScreenshotTwiceIsOnePaymentWhateverTheShopIsCalled() {
        var state = PaymentInboxState()
        for minute in 0...1 {
            state.capture(merchant: "7-11", amount: usd(500), date: at(15, 12), source: .screenshot, timeKnown: false, now: at(16, 9, minute))
        }
        #expect(state.payments.count == 1)
        #expect(state.payments.first?.isTimeKnown == false)
    }

    @Test func oneMarkedMineComesBackWithTheTime() throws {
        var state = dayOnly()
        let first = try #require(state.pending.first)
        state.resolve(id: first.id, as: .dismissed, now: at(16, 9))
        let again = state.capture(merchant: "Taqueria", amount: usd(6_480), date: at(15, 19, 42), source: .screenshot, now: at(16, 10))
        #expect(again.isNew)
        #expect(state.pending.map(\.id) == [first.id])
        #expect(state.pending.map(\.date) == [at(15, 19, 42)])
        #expect(state.pending.map(\.isTimeKnown) == [true])
    }
}
