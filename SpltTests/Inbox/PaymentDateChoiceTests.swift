import Foundation
import Testing
@testable import Splt

@Suite("Date a shared payment is saved with")
struct PaymentDateChoiceTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func keepsTheTimeThatWasReadWhenTheDayIsLeftAlone() {
        let read = PaymentDate(date: date(3, 18, 42), hasTime: true)
        let result = PaymentDate.resolved(read: read, pickedDay: read.date, now: date(5, 9), calendar: calendar)
        #expect(result == read)
    }

    @Test func anotherDayIsMiddayOnIt() {
        let read = PaymentDate(date: date(3, 18, 42), hasTime: true)
        let result = PaymentDate.resolved(read: read, pickedDay: date(1, 8), now: date(5, 9), calendar: calendar)
        #expect(result == PaymentDate(date: date(1, 12), hasTime: false))
    }

    @Test func usesNowWhenNothingWasReadAndTheDayIsToday() {
        let now = date(5, 9, 30)
        let result = PaymentDate.resolved(read: nil, pickedDay: date(5, 9, 29), now: now, calendar: calendar)
        #expect(result == PaymentDate(date: now, hasTime: true))
    }

    @Test func neverGivesAFutureDate() {
        let now = date(5, 9)
        let result = PaymentDate.resolved(read: nil, pickedDay: date(9, 12), now: now, calendar: calendar)
        #expect(result.date <= now)
    }

    @Test func todayLaterThanNowStaysOnToday() {
        let now = date(5, 9)
        let result = PaymentDate.resolved(read: nil, pickedDay: date(5, 20), now: now, calendar: calendar)
        #expect(result.date == now)
    }
}
