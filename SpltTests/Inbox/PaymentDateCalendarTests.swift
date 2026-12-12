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
