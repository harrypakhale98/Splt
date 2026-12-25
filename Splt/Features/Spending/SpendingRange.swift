import Foundation

/// The period a spending screen covers. It always runs to the end of the current month, in whole months.
enum SpendingRange: String, CaseIterable, Identifiable, Sendable {
    case last12Months
    case thisYear
    case allTime
    /// The Activity header's month. The menu doesn't offer it.
    case thisMonth

    /// What the range menu offers.
    static let menu: [SpendingRange] = [.last12Months, .thisYear, .allTime]

    var id: String { rawValue }

    /// The menu's label.
    var title: String {
        switch self {
        case .last12Months: String(localized: "Last 12 Months")
        case .thisYear: String(localized: "This Year")
        case .allTime: String(localized: "All Time")
        case .thisMonth: String(localized: "This Month")
        }
    }

    /// The range in the middle of a sentence: "Your share · last 12 months".
    var phrase: String {
        switch self {
        case .last12Months: String(localized: "last 12 months")
        case .thisYear: String(localized: "this year")
        case .allTime: String(localized: "all time")
        case .thisMonth: String(localized: "this month")
        }
    }

    /// The most months all time lists one by one: fifty years. An expense's date is not checked when it
    /// arrives from another phone, and one dated in the year 1 would ask for some 24,000 months, each
    /// with a bar to draw. `SpendingSummary` counts anything older in the first month, so no amount is lost.
    static let mostMonths = 600

    /// The first instant of every month the range covers, oldest first. All time starts at the month of
    /// `earliest`, the oldest expense, no more than `mostMonths` back, and is just this month when
    /// there is none.
    func months(now: Date, earliest: Date?, calendar: Calendar) -> [Date] {
        guard let current = calendar.dateInterval(of: .month, for: now)?.start else { return [] }
        let first: Date
        switch self {
        case .thisMonth:
            first = current
        case .last12Months:
            first = calendar.date(byAdding: .month, value: -11, to: current).flatMap { Self.start(of: $0, calendar: calendar) } ?? current
        case .thisYear:
            first = calendar.dateInterval(of: .year, for: now)?.start ?? current
        case .allTime:
            let oldest = calendar.date(byAdding: .month, value: 1 - Self.mostMonths, to: current)
                .flatMap { Self.start(of: $0, calendar: calendar) } ?? current
            // a date before the oldest month is never handed to the calendar, however far back it is
            let start = earliest.map { $0 < oldest ? oldest : (Self.start(of: $0, calendar: calendar) ?? current) } ?? current
            first = min(start, current)
        }
        var months: [Date] = []
        var month = first
        while month <= current {
            months.append(month)
            // each month from its own start: where a month began after a missing midnight, stepping on
            // from it would keep that hour and miss every later month's start
            guard let stepped = calendar.date(byAdding: .month, value: 1, to: month),
                  let next = Self.start(of: stepped, calendar: calendar), next > month else { break }
            month = next
        }
        return months
    }

    private static func start(of date: Date, calendar: Calendar) -> Date? {
        calendar.dateInterval(of: .month, for: date)?.start
    }

    /// The dates the range covers, from its first month to the end of this one. Nil for all time.
    func dateRange(now: Date, calendar: Calendar) -> Range<Date>? {
        guard self != .allTime,
              let first = months(now: now, earliest: nil, calendar: calendar).first,
              let end = calendar.dateInterval(of: .month, for: now)?.end else { return nil }
        return first..<end
    }
}
