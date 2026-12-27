import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Expense filter and sections")
struct ExpenseFilterTests {
    private let calendar = GroupsTestCalendar.utc
    private let now = utcDate(2026, 5, 15)

    private func expense(_ title: String, on date: Date) -> Expense {
        Expense(
            title: title, total: usdAmount(1000), date: date, paidBy: PersonID(),
            split: .equal(participants: [PersonID()])
        )
    }

    @Test func anEmptyFilterIsNotActive() {
        let filter = ExpenseFilter()
        #expect(!filter.isActive)
        #expect(!filter.isFiltering)
        #expect(filter.dateRange(now: now, calendar: calendar) == nil)
    }

    @Test func aQueryIsActiveButNotFiltering() {
        var filter = ExpenseFilter()
        filter.query = "dinner"
        #expect(filter.isActive)
        #expect(!filter.isFiltering)
    }

    @Test func periodsCoverTheRightDays() throws {
        var filter = ExpenseFilter()
        filter.period = .thisMonth
        let month = try #require(filter.dateRange(now: now, calendar: calendar))
        #expect(month.lowerBound == utcDate(2026, 5, 1, hour: 0))
        #expect(month.upperBound == utcDate(2026, 6, 1, hour: 0))

        filter.period = .lastMonth
        let previous = try #require(filter.dateRange(now: now, calendar: calendar))
        #expect(previous.lowerBound == utcDate(2026, 4, 1, hour: 0))
        #expect(previous.upperBound == utcDate(2026, 5, 1, hour: 0))

        filter.period = .last30Days
        let recent = try #require(filter.dateRange(now: now, calendar: calendar))
        #expect(recent.lowerBound == utcDate(2026, 4, 16, hour: 0))
        #expect(recent.upperBound == utcDate(2026, 5, 16, hour: 0))
    }

    @Test func customRangesIncludeTheLastDayAndAcceptReversedDates() throws {
        var filter = ExpenseFilter()
        filter.period = .custom
        filter.customStart = utcDate(2026, 5, 5)
        filter.customEnd = utcDate(2026, 5, 3)
        let range = try #require(filter.dateRange(now: now, calendar: calendar))
        #expect(range.contains(utcDate(2026, 5, 5, hour: 23)))
        #expect(range.contains(utcDate(2026, 5, 3, hour: 0)))
        #expect(!range.contains(utcDate(2026, 5, 6, hour: 0)))
    }

    @Test func everyWordOfTheQueryMustMatch() {
        var filter = ExpenseFilter()
        let item = expense("Seafood dinner", on: now)
        filter.query = "sea din"
        #expect(filter.apply(to: [item], names: [:], now: now, calendar: calendar) == [item])
        filter.query = "sea lunch"
        #expect(filter.apply(to: [item], names: [:], now: now, calendar: calendar).isEmpty)
    }

    /// "Stay" is the category's name in the app and "lodging" the one it is saved under. The Search tab finds both.
    @Test func aCategoryIsFoundByEitherOfItsNames() {
        let hotel = Expense(
            title: "Casa Azul", total: usdAmount(9000), date: now, category: .lodging, paidBy: PersonID(),
            split: .equal(participants: [PersonID()])
        )
        for word in ["stay", "lodging"] {
            var filter = ExpenseFilter()
            filter.query = word
            #expect(filter.apply(to: [hotel], names: [:], now: now, calendar: calendar) == [hotel], "\(word)")
        }
    }

    @Test func amountsAreFoundInBothDecimalStyles() {
        let item = Expense(
            title: "Dinner", total: usdAmount(4250), date: now, paidBy: PersonID(), split: .equal(participants: [PersonID()])
        )
        let german = ExpenseFilter.searchText(of: item, names: [:], locale: Locale(identifier: "de_DE"))
        #expect(german.contains("42,50"))
        #expect(german.contains("42.50"))
        let english = ExpenseFilter.searchText(of: item, names: [:], locale: Locale(identifier: "en_US"))
        #expect(english.contains("42.50"))
        #expect(!english.contains("42,50"))
        // no decimals, so there is only one way to write it
        #expect(AmountSearchText.texts(for: Money(minorUnits: 5000, currencyCode: "JPY"), locale: Locale(identifier: "de_DE")) == ["5000"])
    }

    @Test func sectionsSortNewestFirst() {
        let items = [
            expense("a", on: utcDate(2026, 3, 1)),
            expense("b", on: utcDate(2026, 5, 20)),
            expense("c", on: utcDate(2026, 5, 3)),
            expense("d", on: utcDate(2026, 4, 9))
        ]
        let sections = ExpenseSectioning.sections(items, grouping: .month, calendar: calendar)
        #expect(sections.map { $0.expenses.map(\.title) } == [["b", "c"], ["d"], ["a"]])
        #expect(sections.map(\.start) == sections.map(\.start).sorted(by: >))
    }

    @Test func shortStretchesGroupByDayAndLongerOnesByMonth() {
        let first = expense("first", on: utcDate(2026, 5, 1, hour: 23))
        let monthLater = expense("later", on: utcDate(2026, 6, 1, hour: 1))
        let dayAfter = expense("after", on: utcDate(2026, 6, 2))
        #expect(ExpenseSectioning.grouping(for: [first, monthLater], isTrip: false, calendar: calendar) == .day)
        #expect(ExpenseSectioning.grouping(for: [first, monthLater, dayAfter], isTrip: false, calendar: calendar) == .month)
        #expect(ExpenseSectioning.grouping(for: [first, dayAfter], isTrip: true, calendar: calendar) == .day)
        #expect(ExpenseSectioning.grouping(for: [], isTrip: false, calendar: calendar) == .month)
    }

    @Test func listDatesNameTheYearOnlyWhenItIsNotThisOne() {
        let english = GroupsTestCalendar.english
        let now = utcDate(2026, 5, 15)
        #expect(ListDates.day(utcDate(2026, 5, 2), now: now, calendar: calendar, locale: english) == "May 2")
        #expect(ListDates.day(utcDate(2025, 5, 3), now: now, calendar: calendar, locale: english) == "May 3, 2025")
        // at the end of a line of words the day stays in one piece
        #expect(ListDates.unbrokenDay(utcDate(2025, 5, 3), now: now, calendar: calendar, locale: english) == "May\u{00A0}3,\u{00A0}2025")
        #expect(ListDates.dayTitle(utcDate(2026, 5, 15, hour: 1), now: now, calendar: calendar, locale: english) == "Today")
        #expect(ListDates.dayTitle(utcDate(2026, 5, 14), now: now, calendar: calendar, locale: english) == "Yesterday")
        #expect(ListDates.dayTitle(utcDate(2026, 5, 2), now: now, calendar: calendar, locale: english) == "Sat, May 2")
        #expect(ListDates.dayTitle(utcDate(2025, 5, 3), now: now, calendar: calendar, locale: english) == "Sat, May 3, 2025")
        #expect(ListDates.monthTitle(utcDate(2026, 5, 1), calendar: calendar, locale: english) == "May 2026")
    }

    @Test func aRangeOfDaysNamesTheYearOnlyWhenItIsNotThisOne() {
        let english = GroupsTestCalendar.english
        let now = utcDate(2026, 5, 15)
        func range(_ start: Date, _ end: Date) -> String {
            ListDates.range(start, end, now: now, calendar: calendar, locale: english)
        }
        let thisYear = range(utcDate(2026, 5, 2), utcDate(2026, 5, 6))
        #expect(thisYear.contains("May 2") && thisYear.contains("6"))
        #expect(!thisYear.contains("2026"))
        #expect(range(utcDate(2025, 5, 2), utcDate(2025, 5, 6)).contains("2025"))
        let newYear = range(utcDate(2025, 12, 30), utcDate(2026, 1, 2))
        #expect(newYear.contains("2025") && newYear.contains("2026"))
        // one day, or an end before the start, is still a day
        #expect(range(utcDate(2026, 5, 2), utcDate(2026, 5, 2)) == "May 2")
        #expect(range(utcDate(2026, 5, 2), utcDate(2026, 5, 1)) == "May 2")
    }

    @Test func dayNumbersStartAtOne() {
        let start = utcDate(2026, 5, 8)
        #expect(ExpenseSectioning.dayNumber(of: utcDate(2026, 5, 8), tripStart: start, calendar: calendar) == 1)
        #expect(ExpenseSectioning.dayNumber(of: utcDate(2026, 5, 11), tripStart: start, calendar: calendar) == 4)
        #expect(ExpenseSectioning.dayNumber(of: utcDate(2026, 5, 7), tripStart: start, calendar: calendar) == 0)
        #expect(ExpenseSectioning.dayNumber(of: start, tripStart: nil, calendar: calendar) == nil)
    }

    @Test func onlyDaysOfTheTripAreNumbered() {
        func title(_ day: Date, end: Date?) -> String {
            ExpenseSectioning.title(
                for: ExpenseSection(start: calendar.startOfDay(for: day), expenses: []), grouping: .day,
                tripStart: utcDate(2026, 5, 8), tripEnd: end, now: utcDate(2026, 12, 23), calendar: calendar,
                locale: GroupsTestCalendar.english
            )
        }
        let end = utcDate(2026, 5, 14)
        #expect(title(utcDate(2026, 5, 7), end: end) == "Thu, May 7")
        #expect(title(utcDate(2026, 5, 8), end: end) == "Day 1, Fri, May 8")
        #expect(title(utcDate(2026, 5, 14), end: end) == "Day 7, Thu, May 14")
        #expect(title(utcDate(2026, 5, 15), end: end) == "Fri, May 15")
        #expect(title(utcDate(2026, 12, 23), end: end) == "Today")
        #expect(title(utcDate(2026, 5, 15), end: nil) == "Day 8, Fri, May 15")
    }

    /// The rows under a heading keep their minus sign, so a day with more money back than spent has to as well.
    @Test @MainActor func aDayWithMoreRefundedThanSpentKeepsItsMinusSign() throws {
        let me = PersonID()
        let english = GroupsTestCalendar.english
        func expense(_ cents: Int64) -> Expense {
            Expense(
                groupID: GroupID(), title: "Tickets", total: usdAmount(cents), date: utcDate(2026, 5, 8),
                paidBy: me, split: .equal(participants: [me])
            )
        }
        let refunded = ExpenseSection(start: utcDate(2026, 5, 8), expenses: [expense(1_000), expense(-2_400)])
        #expect(refunded.totalText(locale: english) == "\u{2212}$14.00")
        let spent = ExpenseSection(start: utcDate(2026, 5, 8), expenses: [expense(1_000), expense(-400)])
        #expect(spent.totalText(locale: english) == "$6.00")
    }

    @Test func aMomentSaysItsDayAndTime() {
        let english = GroupsTestCalendar.english
        let now = utcDate(2026, 5, 15, hour: 12)
        let sent = ListDates.dayAndTime(utcDate(2026, 5, 2, hour: 20), now: now, calendar: calendar, locale: english)
        #expect(sent.replacingOccurrences(of: "\u{202F}", with: " ") == "May 2 at 8:00 PM")
        let old = ListDates.dayAndTime(utcDate(2025, 5, 3, hour: 20), now: now, calendar: calendar, locale: english)
        #expect(old.hasPrefix("May 3, 2025 at "))
    }
}
