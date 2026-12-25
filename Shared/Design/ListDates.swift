import Foundation

/// How a list says when something happened, the same on every screen and on the balance link page.
///
/// A list under day headings leaves the date off its rows. Any other list puts the day on each row.
enum ListDates {
    /// A row's date: "Nov 14", or "Nov 14, 2025" when it isn't this year.
    static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        var style = base(calendar: calendar, locale: locale).month(.abbreviated).day()
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { style = style.year() }
        return date.formatted(style)
    }

    /// The day at the end of a line of words, kept whole when large text wraps the line, so "May" is never left
    /// above "13".
    static func unbrokenDay(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        day(date, now: now, calendar: calendar, locale: locale).replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    /// One moment in a sentence: "Nov 14 at 8:10 PM", with the year when it isn't this year.
    static func dayAndTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let time = date.formatted(base(calendar: calendar, locale: locale).hour().minute())
        return String(
            localized: "\(day(date, now: now, calendar: calendar, locale: locale)) at \(time)",
            comment: "A date and a time, such as Nov 14 at 8:10 PM."
        )
    }

    /// A day heading: "Today", "Yesterday", "Sat, Nov 14", or "Sat, Nov 14, 2025" when it isn't this year.
    static func dayTitle(_ day: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return String(localized: "Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) {
            return String(localized: "Yesterday")
        }
        var style = base(calendar: calendar, locale: locale).weekday(.abbreviated).month(.abbreviated).day()
        if !calendar.isDate(day, equalTo: now, toGranularity: .year) { style = style.year() }
        return day.formatted(style)
    }

    /// A month heading: "November 2026".
    static func monthTitle(_ month: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        month.formatted(base(calendar: calendar, locale: locale).month(.wide).year())
    }

    /// Whole days from one to another: "Nov 14 – 18", with the year when either end isn't in this one.
    static func range(
        _ start: Date, _ end: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        var style = Date.IntervalFormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .month(.abbreviated).day()
        if [start, end].contains(where: { !calendar.isDate($0, equalTo: now, toGranularity: .year) }) { style = style.year() }
        // a range needs an end after its start, so one day gets a second
        return (start..<max(end, start.addingTimeInterval(1))).formatted(style)
    }

    private static func base(calendar: Calendar, locale: Locale) -> Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }
}
