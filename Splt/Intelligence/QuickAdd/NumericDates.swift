import Foundation

/// The dates a note writes in numbers with a four digit year: "12/03/2026", "3.12.2026", "2026-12-03". One without
/// its year is left alone, since "12/03" is as often a table, a count or a score.
///
/// They are set apart before any other number is read, so no part of one is ever taken for a price: "25 dollars
/// 12-03-2026" is not 25.12 dollars.
struct NumericDates {
    struct Written {
        /// As the note writes it, with the "on" before it.
        var text: String
        var year: Int
        /// The other two numbers, in the order they are written.
        var first: Int
        var second: Int
        /// "2026-12-03" is the month and then the day on every phone.
        var isYearFirst: Bool
        var separator: String

        var numbers: [Int] { [first, second, year] }
    }

    private(set) var dates: [Written] = []

    private static let pattern = TextPattern(
        #"(?:(?<![\p{L}\d])(?<on>on|am|le|el)\s+)?(?<![\p{L}\p{Sc}\d.,:/#-])(?:(?<y1>(?:19|20)\d{2})(?<s1>[/.-])(?<a1>\d{1,2})\k<s1>(?<b1>\d{1,2})"#
            + #"|(?<a2>\d{1,2})(?<s2>[/.-])(?<b2>\d{1,2})\k<s2>(?<y2>(?:19|20)\d{2}))(?![\p{L}\d/]|[.,:-]\d)"#
    )

    static func isWritten(in text: String) -> Bool { pattern.firstMatch(in: text) != nil }

    /// "7" or "7.30", before an "am" that makes it a time.
    private static let hourAtEnd = TextPattern(#"(?<![\d.,])(?:0?[1-9]|1[0-2])(?:[.:][0-5]\d)?\s*$"#)

    /// One character stands in for each date and the "on" before it. It is in no language and no keyboard, so nothing
    /// reads it as a word or a number.
    private static let marks: ClosedRange<UInt32> = 0xE000...0xE0FF
    /// Any of them, inside the brackets of a pattern.
    static let anyMark = #"\x{E000}-\x{E0FF}"#
    private static func mark(_ index: Int) -> String {
        Unicode.Scalar(marks.lowerBound + UInt32(index)).map(String.init) ?? ""
    }

    /// Takes the dates out of `text`, leaving a mark for each. In German "60 am 3.12.2026" is 60 on that day; elsewhere
    /// "7 am 12/03/2026" is a time.
    mutating func setApart(in text: inout String, locale: Locale) {
        dates = []
        guard !text.unicodeScalars.contains(where: { Self.marks.contains($0.value) }) else { return }
        for match in Self.pattern.matches(in: text).prefix(Self.marks.count).reversed() {
            let isYearFirst = match.group(named: "y1", in: text) != nil
            let groups = isYearFirst ? ["y1", "a1", "b1", "s1"] : ["y2", "a2", "b2", "s2"]
            let parts = groups.compactMap { match.group(named: $0, in: text) }
            let numbers = parts.compactMap { Int($0) }
            guard var range = Range(match.range, in: text), parts.count == 4, numbers.count == 3 else { continue }
            if match.group(named: "on", in: text)?.lowercased() == "am", locale.language.languageCode != .german,
               Self.hourAtEnd.isMatch(in: String(text[..<range.lowerBound])),
               let date = Range(match.range(withName: isYearFirst ? "y1" : "a2"), in: text) {
                range = date.lowerBound..<range.upperBound
            }
            dates.append(Written(
                text: String(text[range]), year: numbers[0], first: numbers[1], second: numbers[2],
                isYearFirst: isYearFirst, separator: parts[3]
            ))
            text.replaceSubrange(range, with: Self.mark(dates.count - 1))
        }
    }

    /// Writes the dates still marked in `text` as they were.
    func putBack(in text: String) -> String {
        dates.indices.reduce(text) { $0.replacingOccurrences(of: Self.mark($1), with: dates[$1].text) }
    }

    /// Takes the marks out, leaving `gap`.
    func removeMarks(from text: inout String, leaving gap: String) {
        for index in dates.indices { text = text.replacingOccurrences(of: Self.mark(index), with: gap) }
    }

    /// The one day the dates name, at its start, or nil when they name several or it can't be told which.
    func day(dayFirst: Bool, calendar: Calendar) -> Date? {
        let days = Set(dates.map { Self.day($0, dayFirst: dayFirst, calendar: calendar) })
        return days.count == 1 ? days.first ?? nil : nil
    }

    private static func day(_ date: Written, dayFirst: Bool, calendar: Calendar) -> Date? {
        let isDayFirst: Bool
        if date.isYearFirst {
            isDayFirst = false
        } else if date.first > 12 || date.second > 12 {
            // no month goes past 12, so "25/12/2025" is Christmas on every phone
            isDayFirst = date.first > 12
        } else if date.separator == ".", !dayFirst, date.first != date.second {
            // points are mostly written where the day comes first, and the payment reader takes them that way on
            // every phone. On one that writes the month first, it could be either.
            return nil
        } else {
            isDayFirst = dayFirst
        }
        let (day, month) = isDayFirst ? (date.first, date.second) : (date.second, date.first)
        // the numbers are Gregorian, whatever calendar the phone uses
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        // Feb 30 rolls over to March: not a real day
        guard (1...12).contains(month), (1...31).contains(day),
              let found = gregorian.date(from: DateComponents(year: date.year, month: month, day: day)),
              gregorian.component(.day, from: found) == day else { return nil }
        return found
    }
}
