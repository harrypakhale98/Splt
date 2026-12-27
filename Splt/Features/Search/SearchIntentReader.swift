import Foundation
import FoundationModels
import SpltCore

/// What the on-device model understood from a question. Untrusted: it is checked before use.
struct SearchIntentReading: Equatable, Sendable {
    var words: [String] = []
    var paidBy = ""
    var withPerson = ""
    var category = ""
    var month = 0
    var year = 0
    var minimumAmount = 0
    var maximumAmount = 0
}

protocol SearchIntentReader: Sendable {
    var isAvailable: Bool { get }
    func read(_ query: String, names: [String]) async throws -> SearchIntentReading
}

struct FoundationModelsSearchReader: SearchIntentReader {
    var isAvailable: Bool { OnDeviceModel.isAvailable }

    func read(_ query: String, names: [String]) async throws -> SearchIntentReading {
        let known = names.isEmpty ? "No people are known." : "Known people: \(names.joined(separator: ", "))."
        let categories = ExpenseCategory.allCases.map(\.rawValue).joined(separator: ", ")
        let answer = try await OnDeviceModel.respond(
            instructions: """
                You turn a short question about shared expenses into search parts. The question may be \
                in any language. Copy only what is written and never guess. \(known) \
                Categories: \(categories). Use the spelling of a known person when a name matches.
                """,
            prompt: "Question: \(query)",
            generating: SearchIntentAnswer.self,
            timeout: .seconds(4)
        )
        return answer.reading
    }
}

@Generable(description: "The parts of a question about shared expenses.")
struct SearchIntentAnswer: Sendable {
    @Guide(description: "Words to look for in an expense title, copied as written. Empty if none.")
    var words: [String]

    @Guide(description: "The person who paid, as written. Empty if not stated.")
    var paidBy: String

    @Guide(description: "Another person who took part, as written. Empty if not stated.")
    var withPerson: String

    @Guide(description: "One category from the list that the question is about, or empty.")
    var category: String

    @Guide(description: "The month as a number from 1 to 12, or 0 if no month is written.")
    var month: Int

    @Guide(description: "A four digit year, or 0 if no year is written.")
    var year: Int

    @Guide(description: "Only spending above this amount, or 0.")
    var minimumAmount: Int

    @Guide(description: "Only spending below this amount, or 0.")
    var maximumAmount: Int

    var reading: SearchIntentReading {
        SearchIntentReading(
            words: words, paidBy: paidBy, withPerson: withPerson, category: category, month: month, year: year,
            minimumAmount: minimumAmount, maximumAmount: maximumAmount
        )
    }
}

/// Turns the model's answer into a filter, dropping anything that does not check out.
struct SearchIntentValidator {
    var people: [Person]
    var now: Date = Date()
    var calendar: Calendar = .current
    /// How the person writes numbers, and their own currency, as `NaturalSearchParser` takes them.
    var locale: Locale = .current
    var ownCurrency: String?

    func filter(from reading: SearchIntentReading, query: String) -> SearchFilter {
        var filter = SearchFilter()
        let written = Set(query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        filter.terms = reading.words.map(\.tidied).filter { word in
            !word.isEmpty && word.foldedWords.allSatisfy(written.contains)
        }
        filter.payer = resolve(reading.paidBy, written: written)
        filter.participant = resolve(reading.withPerson, written: written)
        filter.category = ExpenseCategory(rawValue: reading.category.lowercased()).flatMap { $0 == .general || $0 == .other ? nil : $0 }
        // A month counts only when its name is written, and a year only when its digits are: "between 10 and 20"
        // is no October, and "last christmas" names no year the model can be trusted with.
        let numbers = Self.writtenNumbers(in: query)
        let month = Self.monthIsWritten(reading.month, in: written, query: query) ? reading.month : 0
        let year = numbers.contains(reading.year) ? reading.year : 0
        filter.period = period(month: month, year: year)
        // An amount has to be written in the question, so "plus de 50" never becomes over 51. The model gives whole
        // numbers only, so the cents and the currency come from what is written.
        let low = reading.minimumAmount == year ? nil : amount(for: reading.minimumAmount, in: query)
        let high = reading.maximumAmount == year ? nil : amount(for: reading.maximumAmount, in: query)
        if let from = low?.value, let to = high?.value, from >= to { return filter }
        if let one = low?.currency, let other = high?.currency, one != other { return filter }
        filter.minAmount = low?.value
        filter.maxAmount = high?.value
        filter.amountCurrency = low?.currency ?? high?.currency
        return filter
    }

    /// The amount in the question that the model's whole number stands for, or nil when none is. A number beside a
    /// sign that is not known has no value.
    private func amount(for number: Int, in query: String) -> NaturalSearchParser.WrittenAmount? {
        guard number > 0 else { return nil }
        let parser = NaturalSearchParser(people: [], now: now, calendar: calendar, locale: locale, ownCurrency: ownCurrency)
        func value(_ rounding: NSDecimalNumber.RoundingMode, of amount: NaturalSearchParser.WrittenAmount) -> Decimal? {
            guard var exact = amount.value ?? amount.unclearValue else { return nil }
            var rounded = Decimal()
            NSDecimalRound(&rounded, &exact, 0, rounding)
            return rounded
        }
        let amounts = parser.writtenAmounts(in: query)
        let wanted = Decimal(number)
        if let match = amounts.first(where: { ($0.value ?? $0.unclearValue) == wanted })
            ?? amounts.first(where: { value(.down, of: $0) == wanted })
            ?? amounts.first(where: { value(.up, of: $0) == wanted }) { return match.value == nil ? nil : match }
        // "5000以上" and "1 000" are not one written word each, but their digits are there
        return Self.looseNumbers(in: query, parser: parser).contains(number) ? .init(value: wanted) : nil
    }

    /// The numbers in the question that are not words of their own, such as those inside Japanese text or with
    /// their thousands apart.
    private static func looseNumbers(in query: String, parser: NaturalSearchParser) -> Set<Int> {
        Set(numberPattern.matches(in: query).compactMap { match -> Int? in
            guard let range = Range(match.range, in: query) else { return nil }
            let start = query[..<range.lowerBound].lastIndex(where: \.isWhitespace).map(query.index(after:)) ?? query.startIndex
            let end = query[range.upperBound...].firstIndex(where: \.isWhitespace) ?? query.endIndex
            let isApart = query[range].contains(where: \.isWhitespace)
            guard isApart || parser.writtenAmounts(in: String(query[start..<end])).isEmpty else { return nil }
            return Int(query[range].filter(\.isNumber))
        })
    }

    private static let numberPattern = TextPattern(#"(?<![\d])\d{1,3}(?:[,.'\x{00A0}\x{202F} ]\d{3})+(?!\d)|\d+"#)

    /// Whole numbers written in the question. Thousands may be grouped with a comma, a dot or a space.
    private static func writtenNumbers(in query: String) -> Set<Int> {
        Set(numberPattern.matches(in: query).compactMap { match in
            match.group(0, in: query).flatMap { Int($0.filter(\.isNumber)) }
        })
    }

    private static let monthLocales = ["en", "de", "fr", "es", "it", "pt", "nl"].map { Locale(identifier: $0) }

    /// True when the question writes the month's name, in English or a few common languages, or as "3月".
    private static func monthIsWritten(_ month: Int, in written: Set<String>, query: String) -> Bool {
        guard (1...12).contains(month) else { return false }
        if query.contains("\(month)月") { return true }
        var calendar = Calendar(identifier: .gregorian)
        return monthLocales.contains { locale in
            calendar.locale = locale
            let names = [calendar.monthSymbols[month - 1], calendar.shortMonthSymbols[month - 1]]
            return names.contains { name in
                let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return written.contains(folded)
            }
        } || (month == 9 && written.contains("sept"))
    }

    private func resolve(_ name: String, written: Set<String>) -> PersonID? {
        let words = name.foldedWords
        guard !words.isEmpty, words.allSatisfy(written.contains) else { return nil }
        func fits(_ parts: [String]) -> Bool {
            parts == words || (words.count == 1 && parts.first == words.first)
        }
        let others = people.filter { !$0.isMe }
        var matches = others.filter { fits($0.name.foldedWords) }
        // "juergen" is how Jürgen is typed without an umlaut
        if matches.isEmpty { matches = others.filter { fits(NameResolver.umlautsSpelledOut($0.name)) } }
        return matches.count == 1 ? matches.first?.id : nil
    }

    private func period(month: Int, year: Int) -> Range<Date>? {
        guard (1...12).contains(month) || (1990...2100).contains(year) else { return nil }
        // the model's month and year are Gregorian, whatever calendar the phone uses
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let currentYear = gregorian.component(.year, from: now)
        let currentMonth = gregorian.component(.month, from: now)
        let chosenYear = (1990...2100).contains(year) ? year : (month <= currentMonth ? currentYear : currentYear - 1)
        guard (1...12).contains(month) else {
            guard let start = gregorian.date(from: DateComponents(year: chosenYear, month: 1, day: 1)),
                  let end = gregorian.date(byAdding: .year, value: 1, to: start) else { return nil }
            return start..<end
        }
        guard let start = gregorian.date(from: DateComponents(year: chosenYear, month: month, day: 1)),
              let end = gregorian.date(byAdding: .month, value: 1, to: start) else { return nil }
        return start..<end
    }
}
