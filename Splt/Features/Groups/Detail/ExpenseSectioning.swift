import Foundation
import SpltCore

enum ExpenseGrouping: Hashable, Sendable {
    case month
    case day
}

struct ExpenseSection: Identifiable, Equatable, Sendable {
    /// The first instant of the month or day.
    var start: Date
    /// Newest first.
    var expenses: [Expense]

    var id: Date { start }

    /// What the section adds up to, or nil when it mixes currencies.
    var total: Money? {
        guard let code = expenses.first?.total.currencyCode,
              expenses.allSatisfy({ $0.total.currencyCode == code }) else { return nil }
        let units = expenses.reduce(Int64(0)) { sum, expense in
            let (value, overflow) = sum.addingReportingOverflow(expense.total.minorUnits)
            return overflow ? sum : value
        }
        return Money(minorUnits: units, currencyCode: code)
    }

    /// The total as its heading prints it. Refunds can outweigh the spending, and then it keeps its minus
    /// sign, as the rows under it do.
    @MainActor
    func totalText(locale: Locale) -> String? {
        total.map { SignedAmount.text($0, locale: locale) }
    }
}

enum ExpenseSectioning {
    /// The longest stretch, in days from the first expense to the last, that is still listed day by day.
    static let daySpanLimit = 31

    /// Day headings for a trip, or for expenses that all fall within about a month, such as a weekend
    /// away kept as an ordinary group. Month headings for anything longer, where most days would hold
    /// one expense each. Decided from every expense, so a search or filter doesn't change the headings.
    static func grouping(for expenses: [Expense], isTrip: Bool, calendar: Calendar) -> ExpenseGrouping {
        if isTrip { return .day }
        guard let first = expenses.min(by: { $0.date < $1.date }),
              let last = expenses.max(by: { $0.date < $1.date }) else { return .month }
        let span = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: first.date), to: calendar.startOfDay(for: last.date)
        ).day ?? .max
        return span <= daySpanLimit ? .day : .month
    }

    /// Groups expenses by month or day, newest section first and newest expense first inside each. Expenses with the
    /// same date keep the order they come in, which from the store is the one added last first.
    static func sections(_ expenses: [Expense], grouping: ExpenseGrouping, calendar: Calendar) -> [ExpenseSection] {
        let component: Calendar.Component = grouping == .month ? .month : .day
        var buckets: [Date: [Expense]] = [:]
        for expense in expenses {
            let start = calendar.dateInterval(of: component, for: expense.date)?.start ?? expense.date
            buckets[start, default: []].append(expense)
        }
        return buckets.keys.sorted(by: >).map { start in
            let expenses = (buckets[start] ?? []).enumerated().sorted {
                $0.element.date != $1.element.date ? $0.element.date > $1.element.date : $0.offset < $1.offset
            }
            return ExpenseSection(start: start, expenses: expenses.map(\.element))
        }
    }

    /// "May 2026", "Today", "Sat, May 10", or for trips "Day 3, Sat, May 10".
    static func title(
        for section: ExpenseSection, grouping: ExpenseGrouping, tripStart: Date?, tripEnd: Date?, now: Date,
        calendar: Calendar, locale: Locale
    ) -> String {
        switch grouping {
        case .month:
            return ListDates.monthTitle(section.start, calendar: calendar, locale: locale)
        case .day:
            let day = ListDates.dayTitle(section.start, now: now, calendar: calendar, locale: locale)
            // an expense from before or after the trip has no day of it, only its date
            let isOver = tripEnd.map { section.start > TripDay.startOfDay($0, calendar: calendar) } ?? false
            guard !isOver, let number = dayNumber(of: section.start, tripStart: tripStart, calendar: calendar), number >= 1 else {
                return day
            }
            return String(localized: "Day \(number), \(day)")
        }
    }

    /// 1 for the first day of the trip. Nil when the trip has no start date.
    static func dayNumber(of date: Date, tripStart: Date?, calendar: Calendar) -> Int? {
        guard let tripStart else { return nil }
        let days = calendar.dateComponents(
            [.day], from: TripDay.startOfDay(tripStart, calendar: calendar), to: calendar.startOfDay(for: date)
        ).day
        return days.map { $0 + 1 }
    }
}
