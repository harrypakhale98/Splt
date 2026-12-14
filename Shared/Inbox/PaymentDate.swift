import Foundation

/// When a bank text or screenshot says a payment happened.
struct PaymentDate: Equatable, Sendable {
    var date: Date
    /// False when only the day is written. Then `date` is midday on that day.
    var hasTime: Bool
}

extension PaymentDate {
    /// The date a payment is saved with, once the person has seen it and maybe changed the day. The day
    /// they left alone keeps the time that was read; another day is midday on it; never later than now.
    static func resolved(read: PaymentDate?, pickedDay: Date, now: Date, calendar: Calendar = .current) -> PaymentDate {
        if let read, calendar.isDate(read.date, inSameDayAs: pickedDay) { return read }
        if pickedDay >= now || calendar.isDate(pickedDay, inSameDayAs: now) {
            return PaymentDate(date: now, hasTime: true)
        }
        var parts = calendar.dateComponents([.year, .month, .day], from: pickedDay)
        parts.hour = 12
        let noon = calendar.date(from: parts) ?? pickedDay
        return PaymentDate(date: min(noon, now), hasTime: false)
    }
}

/// Finds the day, and the time when there is one, that a payment text or screenshot gives. It would rather
/// say nothing than guess: it never gives a future date or one more than 60 days old, and it gives nothing
/// for a payment written as today with no time, since now is then as close as it gets.
enum PaymentDateReader {
    static let oldest: TimeInterval = 60 * 86_400

    /// Whether this iPhone writes 12/03 as month first.
    static var monthFirst: Bool {
        let format = DateFormatter.dateFormat(fromTemplate: "Md", options: 0, locale: .current) ?? "M/d"
        guard let month = format.firstIndex(of: "M"), let day = format.firstIndex(of: "d") else { return true }
        return month < day
    }

    static func find(
        in text: String, now: Date, calendar: Calendar = .current, monthFirst: Bool = PaymentDateReader.monthFirst
    ) -> PaymentDate? {
        let lower = text.lowercased()
        guard let (day, end) = day(in: lower, now: now, calendar: calendar, monthFirst: monthFirst) else { return nil }
        let rest = String(lower[end...])
        let time = time(in: rest)
        let gregorian = gregorian(like: calendar)
        var parts = gregorian.dateComponents([.year, .month, .day], from: day)
        if let time {
            parts.hour = time.hour
            parts.minute = time.minute
        } else {
            if calendar.isDate(day, inSameDayAs: now) { return nil }
            parts.hour = 12
        }
        guard let date = gregorian.date(from: parts), date <= now.addingTimeInterval(120),
              now.timeIntervalSince(date) <= oldest else { return nil }
        return PaymentDate(date: min(date, now), hasTime: time != nil)
    }

    /// Whether a line names a day, as screen furniture like "Thursday 4 December" or "Today, 9:38 AM" does.
    static func mentionsDay(_ line: String) -> Bool {
        let lower = line.lowercased()
        if lower.range(of: "\\b(today|yesterday|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\\b", options: .regularExpression) != nil {
            return true
        }
        return day(in: lower, now: Date(), calendar: .current, monthFirst: true) != nil
    }

    // MARK: Day

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    /// What follows each month's first three letters in its names and short forms, in every language the
    /// system knows, written in plain letters. Only these whole words count, so "12 Market St" is not 12 March.
    /// Turkish "mart" is left out, as it would read "Food Mart 3" as 3 March.
    private static let monthEndings = [
        "aayo|abari|airu|ar|eiro|eiru|er|eru|eware|naayo|nar|newa|newaris|oary|uaar|uaari|uaarip|uali|uar|uara|uari|uarie|uario|uaro|uary|uwale|uwari|v|vier|waliyo|yuwari",
        "braio|ereware|luali|r|raayo|raro|reiro|rer|rero|reru|rewaris|roary|ruaar|ruaari|ruaarip|ruar|ruara|ruari|ruarie|ruario|ruaro|ruary|ruwari|uluwale|urari|uruye|waliyo",
        "ca|ch|co|ec|et|is|isi|s|si|sip|so|su|te|tie|tio|to|ts|tsa|txoa|txoaren|tzu|z|zec|zo|zu",
        "el|eli|ell|iili|iilip|il|ile|ili|ilie|ill|ilo|ily|ilyi|yl|yla",
        "o|u|yu",
        "e|h|ho|hu|i|ie|ij|ija|io|y|yi|yu",
        "aayi|ae|ai|ayi|het|ho|hu|i|ie|ij|ija|io|iol|y|yai|yu",
        "uscht|ust|usta|usti|usto|usts|ustus|usztus",
        "itema|t|tam|tambra|temba|tembar|tembari|tembarip|tember|tembra|tembre|tembrie|tembris|tembro|themba|tiembre|timber|tiyembre|utemba",
        "ober|obre|ombrie|ubre",
        "am|ambra|emba|embar|embari|embarip|ember|embr|embra|embre|embris|embro|embru|enbre|iembre|imber",
        "embar|embari|embarip|ember|embra|embre|embrie|embris|embro"
    ]
    private static let month = "("
        + zip(months, monthEndings).map { "\($0)(?:\($1))?" }.joined(separator: "|")
        + ")(?![a-z])\\.?"
    private static let iso = try? NSRegularExpression(pattern: "\\b(20[0-9]{2})-([0-9]{1,2})-([0-9]{1,2})(?![0-9])")
    private static let numeric = try? NSRegularExpression(
        pattern: "(?<![0-9/.,#-])([0-9]{1,2})([/-])([0-9]{1,2})(?:\\2([0-9]{4}|[0-9]{2}))?(?![0-9/]|[.,][0-9])|(?<![0-9.,])([0-9]{1,2})\\.([0-9]{1,2})\\.([0-9]{4})(?![0-9])"
    )
    private static let dayMonth = try? NSRegularExpression(
        pattern: "\\b([0-9]{1,2})(?:st|nd|rd|th)?[ -]?\(month)(?:[ ,-]+'?([0-9]{4}|[0-9]{2})(?![0-9:]|[.,][0-9]|\\s?[ap]\\.?m\\b))?"
    )
    private static let monthDay = try? NSRegularExpression(
        pattern: "\\b\(month) ([0-9]{1,2})(?:st|nd|rd|th)?\\b(?:, ?([0-9]{4})(?![0-9]))?"
    )
    private static let relative = try? NSRegularExpression(pattern: "\\b(today|yesterday)\\b")

    /// The first day written in the text, and where it ends.
    private static func day(in lower: String, now: Date, calendar: Calendar, monthFirst: Bool) -> (Date, String.Index)? {
        let range = NSRange(lower.startIndex..., in: lower)
        func group(_ match: NSTextCheckingResult, _ index: Int) -> String? {
            guard let found = Range(match.range(at: index), in: lower) else { return nil }
            return String(lower[found])
        }
        var found: [(Int, Date, String.Index)] = []
        func add(_ match: NSTextCheckingResult, year: String?, month: Int?, day: String?) {
            guard let month, let day = day.flatMap({ Int($0) }), let end = Range(match.range, in: lower)?.upperBound,
                  let date = makeDay(year: year, month: month, day: day, now: now, calendar: calendar) else { return }
            found.append((match.range.location, date, end))
        }
        if let match = iso?.firstMatch(in: lower, range: range) {
            add(match, year: group(match, 1), month: group(match, 2).flatMap { Int($0) }, day: group(match, 3))
        }
        for match in numeric?.matches(in: lower, range: range) ?? [] {
            if let dotted = group(match, 5) {
                add(match, year: group(match, 7), month: group(match, 6).flatMap { Int($0) }, day: dotted)
                continue
            }
            guard let first = group(match, 1).flatMap({ Int($0) }), let second = group(match, 3).flatMap({ Int($0) }) else { continue }
            var (month, day) = monthFirst ? (first, second) : (second, first)
            if month > 12, day <= 12 { swap(&month, &day) }
            add(match, year: group(match, 4), month: month, day: String(day))
        }
        for match in dayMonth?.matches(in: lower, range: range) ?? [] {
            add(match, year: group(match, 3), month: group(match, 2).flatMap { months.firstIndex(of: String($0.prefix(3))) }.map { $0 + 1 }, day: group(match, 1))
        }
        for match in monthDay?.matches(in: lower, range: range) ?? [] {
            add(match, year: group(match, 3), month: group(match, 1).flatMap { months.firstIndex(of: String($0.prefix(3))) }.map { $0 + 1 }, day: group(match, 2))
        }
        for match in relative?.matches(in: lower, range: range) ?? [] {
            let today = calendar.startOfDay(for: now)
            let day = group(match, 1) == "today" ? today : calendar.date(byAdding: .day, value: -1, to: today)
            if let day, let end = Range(match.range, in: lower)?.upperBound { found.append((match.range.location, day, end)) }
        }
        return found.min { $0.0 < $1.0 }.map { ($0.1, $0.2) }
    }

    /// A real day on the calendar. A day without a year is the latest one not in the future.
    private static func makeDay(year: String?, month: Int, day: Int, now: Date, calendar: Calendar) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        // The numbers in the text are Gregorian, whatever calendar this iPhone uses
        let gregorian = gregorian(like: calendar)
        let thisYear = gregorian.component(.year, from: now)
        var fullYear = year.flatMap { Int($0) }.map { $0 < 100 ? 2000 + $0 : $0 } ?? thisYear
        func make(_ year: Int) -> Date? {
            let date = gregorian.date(from: DateComponents(year: year, month: month, day: day))
            // 31/02 rolls over to March: not a real day
            guard let date, gregorian.component(.day, from: date) == day else { return nil }
            return date
        }
        guard var date = make(fullYear) else { return nil }
        if year == nil, date > now {
            fullYear -= 1
            guard let lastYear = make(fullYear) else { return nil }
            date = lastYear
        }
        return date
    }

    /// The Gregorian calendar in the given calendar's time zone, for the numbers a text writes.
    private static func gregorian(like calendar: Calendar) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }

    // MARK: Time

    private static let clock = try? NSRegularExpression(
        pattern: "(?<![0-9])([0-9]{1,2}):([0-9]{2})(?::[0-9]{2})?\\s?(am|pm|a\\.m\\.|p\\.m\\.)?(?![0-9])"
    )

    private static func time(in text: String) -> (hour: Int, minute: Int)? {
        guard let match = clock?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let hourRange = Range(match.range(at: 1), in: text), let minuteRange = Range(match.range(at: 2), in: text),
              var hour = Int(text[hourRange]), let minute = Int(text[minuteRange]), minute < 60 else { return nil }
        if let marker = Range(match.range(at: 3), in: text).map({ text[$0] }) {
            guard (1...12).contains(hour) else { return nil }
            let afternoon = marker.hasPrefix("p")
            hour = hour % 12 + (afternoon ? 12 : 0)
        }
        return hour < 24 ? (hour, minute) : nil
    }
}
