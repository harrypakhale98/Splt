import Foundation
import Testing
@testable import Splt

@Suite("Payment text dates on other calendars")
struct PaymentDateCalendarTests {
    private let zone = TimeZone(identifier: "UTC")!

    private func calendar(_ identifier: Calendar.Identifier) -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = zone
        return calendar
    }

    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar(.gregorian).date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func readsADayWithoutAYearOnThePersianCalendar() {
        let found = PaymentDateReader.find(in: "Paid on 15 Aug", now: date(9, 1, 9), calendar: calendar(.persian))
        #expect(found == PaymentDate(date: date(8, 15, 12), hasTime: false))
    }

    @Test func readsAGregorianYearOnTheBuddhistCalendar() {
        let found = PaymentDateReader.find(in: "2026-08-30 14:30", now: date(9, 1, 9), calendar: calendar(.buddhist))
        #expect(found == PaymentDate(date: date(8, 30, 14, 30), hasTime: true))
    }

    @Test func readsANumericDayOnTheBuddhistCalendar() {
        let found = PaymentDateReader.find(
            in: "on 30/08/2026 14:30", now: date(9, 1, 9), calendar: calendar(.buddhist), monthFirst: false
        )
        #expect(found == PaymentDate(date: date(8, 30, 14, 30), hasTime: true))
    }
}

@Suite("Payment text dates in words")
struct PaymentDateWordTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 4, day: 2, hour: 9))! }

    private func day(_ month: Int, _ day: Int) -> PaymentDate {
        PaymentDate(date: calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!, hasTime: false)
    }

    @Test(arguments: ["Whole Foods, 12 Market St", "Whole Foods Market 5", "Marina Bay 3", "Mayfair 1", "Order #3-15", "Food Mart 3", "Mini Mart, 12 Mart St", "Mayor 4", "Decathlon 7", "Junction 9"])
    func wordsThatStartLikeAMonthAreNotDates(text: String) {
        #expect(PaymentDateReader.find(in: text, now: now, calendar: calendar, monthFirst: true) == nil)
    }

    @Test(arguments: [
        ("Paid 12 Mar", 12), ("Paid 12 March", 12), ("Paid Mar. 12", 12), ("Paid 12 mars", 12), ("Paid 12 marzo", 12)
    ])
    func monthNamesAndShortFormsAreRead(text: String, dayOfMonth: Int) {
        #expect(PaymentDateReader.find(in: text, now: now, calendar: calendar, monthFirst: true) == day(3, dayOfMonth))
    }

    /// Names in other languages that the month pattern read before it took only whole words.
    @Test(arguments: [
        ("januari", 1), ("janeiro", 1), ("janv.", 1), ("februari", 2), ("febrero", 2), ("febr.", 2),
        ("febrer", 2), ("februarie", 2), ("marts", 3), ("marca", 3), ("martxoaren", 3), ("maret", 3), ("martie", 3), ("aprilie", 4), ("mayo", 5),
        ("junho", 6), ("juny", 6), ("junie", 6), ("julho", 7), ("julai", 7), ("augusti", 8), ("augusztus", 8), ("septiembre", 9),
        ("septembrie", 9), ("octubre", 10), ("octombrie", 10), ("novembro", 11), ("noviembre", 11),
        ("december", 12), ("decembrie", 12)
    ])
    func monthNamesInOtherLanguagesAreRead(word: String, month: Int) {
        let now = calendar.date(from: DateComponents(year: 2026, month: month, day: 20, hour: 9))!
        let found = PaymentDateReader.find(in: "Paid 12 \(word)", now: now, calendar: calendar, monthFirst: false)
        #expect(found == day(month, 12))
    }

    @Test(arguments: ["Paid 12 Mar 10.50 USD", "Paid 12 Mar 10 am", "Paid 12 Mar 10am"])
    func aNumberAfterTheMonthIsNotTheYear(text: String) {
        let found = PaymentDateReader.find(in: text, now: now, calendar: calendar, monthFirst: true)
        #expect(found.map { calendar.component(.year, from: $0.date) } == 2026)
    }

    @Test func septIsSeptember() {
        let lastYear = PaymentDate(
            date: calendar.date(from: DateComponents(year: 2025, month: 9, day: 30, hour: 12))!, hasTime: false
        )
        // more than 60 days back is too old to trust, so September only reads within that window
        let october = calendar.date(from: DateComponents(year: 2025, month: 10, day: 2, hour: 9))!
        #expect(PaymentDateReader.find(in: "30 Sept", now: october, calendar: calendar, monthFirst: true) == lastYear)
    }
}
