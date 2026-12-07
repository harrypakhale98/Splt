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

    private static func base(calendar: Calendar, locale: Locale) -> Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }
}
