import Foundation

/// When a payment in To Split was made, in the same words in the app's list, a trip's wrap-up and the widget:
/// "2 hours ago" or "yesterday" while that is still easy to place, then the day as every list writes it, "Nov 14".
enum PaymentWhen {
    /// As it reads at `now`, which for the widget is the moment its row shows, not when it was drawn.
    static func text(for payment: PendingPayment, now: Date = Date()) -> String {
        text(for: payment.date, timeKnown: payment.isTimeKnown, now: now)
    }

    /// With the time after it, "yesterday · 8:10 PM", to tell a trip's payments apart, or only the day when the
    /// time isn't known.
    static func textWithTime(
        for payment: PendingPayment, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        let when = text(for: payment.date, timeKnown: payment.isTimeKnown, now: now, calendar: calendar, locale: locale)
        guard payment.isTimeKnown else { return when }
        let time = payment.date.formatted(
            Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        )
        return String(localized: "\(when) · \(time)")
    }

    /// `timeKnown` is false when only the day is known. Then it says "today" or "yesterday", never how many hours ago.
    static func text(
        for date: Date, timeKnown: Bool = true, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        guard let dayAgo = calendar.date(byAdding: .day, value: -1, to: now),
              date >= calendar.startOfDay(for: dayAgo) else {
            return ListDates.day(date, now: now, calendar: calendar, locale: locale)
        }
        guard timeKnown else {
            // from the start of one day to the start of the other, so it is a whole number of days
            return calendar.startOfDay(for: now).formatted(
                Date.AnchoredRelativeFormatStyle(
                    anchor: calendar.startOfDay(for: date), allowedFields: [.day], presentation: .named, locale: locale, calendar: calendar
                )
            )
        }
        // counted in hours, one paid early yesterday would round up to "2 days ago"
        let anchor = max(date, dayAgo)
        return now.formatted(
            Date.AnchoredRelativeFormatStyle(anchor: anchor, presentation: .named, locale: locale, calendar: calendar)
        )
    }
}
