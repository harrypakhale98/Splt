import Foundation
import NaturalLanguage
import SpltCore

/// Reads a typed question such as "dinners Sam paid in March" into a filter, with no network and no model.
struct NaturalSearchParser {
    var people: [Person]
    var now: Date = Date()
    var calendar: Calendar = .current
    /// How the person writes numbers, so "unter 12,50" reads as twelve and a half in German.
    var locale: Locale = .current
    /// The person's own currency, which "$" and "Rs" mean when it is written that way. The region's when nil.
    var ownCurrency: String?

    private struct Token {
        var text: String
        var folded: String
        var used = false
    }

    func parse(_ query: String) -> SearchFilter {
        var tokens = Self.tokens(in: joiningThousands(in: query))
        var filter = SearchFilter()
        // amounts first, so the 2000 in "rent over 2000" is taken before it can be read as a year
        readAmounts(&tokens, into: &filter)
        readPeriod(&tokens, into: &filter)
        readPeople(&tokens, into: &filter)
        readCategory(&tokens, into: &filter)
        filter.terms = tokens.filter { !$0.used && !SearchVocabulary.stopWords.contains($0.folded) }.map(\.text)
        return filter
    }

    // MARK: Tokens

    private static let decimalPoint = TextPattern(#"^[("]*([.,])\d{1,2}(?!\d)"#)

    private static func tokens(in query: String) -> [Token] {
        query.split(whereSeparator: \.isWhitespace).compactMap { piece in
            var text = String(piece).trimmingCharacters(in: CharacterSet(charactersIn: ",.;:!?\"()"))
            // "under .50" is half of one, not 50
            if let point = decimalPoint.firstMatch(in: String(piece))?.group(1, in: String(piece)) { text = point + text }
            if text.hasSuffix("'s") || text.hasSuffix("\u{2019}s") { text = String(text.dropLast(2)) }
            guard !text.isEmpty else { return nil }
            // "über 50" is German for over 50, not Uber
            let lowered = text.lowercased()
            let folded = lowered == "über" ? lowered : text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return Token(text: text, folded: folded)
        }
    }

    /// "1 000" is one number where the locale groups thousands with spaces, and always with a no-break space.
    private func joiningThousands(in query: String) -> String {
        let groupsWithSpaces = locale.groupingSeparator.map { separator in
            separator.unicodeScalars.allSatisfy { CharacterSet.whitespaces.contains($0) }
        } ?? false
        let pattern = groupsWithSpaces
            ? #"(?<![\d.,])\d{1,3}(?:[ \x{00A0}\x{202F}]\d{3})+(?!\d)"#
            : #"(?<![\d.,])\d{1,3}(?:[\x{00A0}\x{202F}]\d{3})+(?!\d)"#
        var result = query
        for match in TextPattern(pattern).matches(in: result).reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: result[range].filter(\.isNumber))
        }
        return result
    }

    private func words(_ tokens: [Token]) -> [String] {
        tokens.map { $0.used ? "" : $0.folded }
    }

    private func use(_ tokens: inout [Token], _ range: Range<Int>) {
        for index in range { tokens[index].used = true }
    }

    /// The first place a run of words appears in the unused tokens.
    private func find(_ phrase: [String], in tokens: [Token]) -> Range<Int>? {
        let all = words(tokens)
        guard !phrase.isEmpty, all.count >= phrase.count else { return nil }
        for start in 0...(all.count - phrase.count) where Array(all[start..<start + phrase.count]) == phrase {
            return start..<start + phrase.count
        }
        return nil
    }

    // MARK: Dates

    private func readPeriod(_ tokens: inout [Token], into filter: inout SearchFilter) {
        let startOfToday = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now

        let named: [([String], () -> Range<Date>?)] = [
            (["yesterday"], { calendar.date(byAdding: .day, value: -1, to: startOfToday).map { $0..<startOfToday } }),
            (["today"], { startOfToday..<tomorrow }),
            (["this", "week"], { interval(.weekOfYear, offset: 0) }),
            (["last", "week"], { interval(.weekOfYear, offset: -1) }),
            (["this", "month"], { interval(.month, offset: 0) }),
            (["last", "month"], { interval(.month, offset: -1) }),
            (["this", "year"], { interval(.year, offset: 0) }),
            (["last", "year"], { interval(.year, offset: -1) })
        ]
        for (phrase, range) in named {
            if let found = find(phrase, in: tokens), let value = range() {
                let isSince = found.lowerBound > 0 && words(tokens)[found.lowerBound - 1] == "since"
                use(&tokens, isSince ? found.lowerBound - 1..<found.upperBound : found)
                filter.period = isSince ? Self.since(value) : value
                return
            }
        }
        if readRecent(&tokens, into: &filter, startOfToday: startOfToday, tomorrow: tomorrow) { return }
        readMonthAndYear(&tokens, into: &filter)
    }

    /// "since March" is from the start of March on, not March alone.
    private static func since(_ period: Range<Date>) -> Range<Date> {
        period.lowerBound..<Date.distantFuture
    }

    private func interval(_ component: Calendar.Component, offset: Int) -> Range<Date>? {
        guard let shifted = calendar.date(byAdding: component, value: offset, to: now),
              let value = calendar.dateInterval(of: component, for: shifted) else { return nil }
        return value.start..<value.end
    }

    /// "last 10 days", "past 2 weeks", "past 3 months". Today is one of the days, and a week is seven of them,
    /// as in a group's Last 30 Days filter. Months start on today's date that many months back.
    private func readRecent(_ tokens: inout [Token], into filter: inout SearchFilter, startOfToday: Date, tomorrow: Date) -> Bool {
        let all = words(tokens)
        guard all.count >= 3 else { return false }
        for index in 0...(all.count - 3) where ["last", "past", "previous"].contains(all[index]) {
            guard let count = Int(all[index + 1]), count > 0, count <= 3650 else { continue }
            let back: (unit: Calendar.Component, value: Int)
            switch all[index + 2] {
            case "day", "days": back = (.day, 1 - count)
            case "week", "weeks": back = (.day, 1 - count * 7)
            case "month", "months": back = (.month, -count)
            default: continue
            }
            guard let start = calendar.date(byAdding: back.unit, value: back.value, to: startOfToday) else { continue }
            use(&tokens, index..<index + 3)
            filter.period = start..<tomorrow
            return true
        }
        return false
    }

    private func readMonthAndYear(_ tokens: inout [Token], into filter: inout SearchFilter) {
        let all = words(tokens)
        // typed years and month names are Gregorian, whatever calendar the phone uses
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let currentYear = gregorian.component(.year, from: now)
        let currentMonth = gregorian.component(.month, from: now)

        for (index, word) in all.enumerated() {
            guard let month = SearchVocabulary.months[word] else { continue }
            let hasIn = index > 0 && ["in", "during", "of", "since"].contains(all[index - 1])
            // "may" is also a verb, so it needs the word "in" before it or a year after it
            let nextYear = index + 1 < all.count ? Self.year(all[index + 1]) : nil
            if word == "may" && !hasIn && nextYear == nil { continue }
            let isFriend = people.contains { !$0.isMe && Self.foldedWords($0.name).first == word }
            if isFriend && !hasIn && nextYear == nil { continue }
            var range = index..<index + 1
            if hasIn { range = index - 1..<range.upperBound }
            var year = nextYear
            if nextYear != nil { range = range.lowerBound..<range.upperBound + 1 }
            if year == nil { year = month <= currentMonth ? currentYear : currentYear - 1 }
            guard let start = gregorian.date(from: DateComponents(year: year, month: month, day: 1)),
                  let end = gregorian.date(byAdding: .month, value: 1, to: start) else { continue }
            use(&tokens, range)
            filter.period = index > 0 && all[index - 1] == "since" ? Self.since(start..<end) : start..<end
            return
        }
        for (index, word) in all.enumerated() {
            guard let year = Self.year(word),
                  let start = gregorian.date(from: DateComponents(year: year, month: 1, day: 1)),
                  let end = gregorian.date(byAdding: .year, value: 1, to: start) else { continue }
            let hasIn = index > 0 && ["in", "during", "of", "since"].contains(all[index - 1])
            // a bare number far from now is a price or a code: "rent 2000"
            guard hasIn || (currentYear - 15...currentYear + 1).contains(year) else { continue }
            use(&tokens, hasIn ? index - 1..<index + 1 : index..<index + 1)
            filter.period = index > 0 && all[index - 1] == "since" ? Self.since(start..<end) : start..<end
            return
        }
    }

    private static func year(_ word: String) -> Int? {
        guard word.count == 4, let value = Int(word), (1990...2100).contains(value) else { return nil }
        return value
    }

    // MARK: Amounts

    private func readAmounts(_ tokens: inout [Token], into filter: inout SearchFilter) {
        let minimum: [[String]] = [
            ["more", "than"], ["at", "least"], ["over"], ["above"], ["exceeding"],
            ["über"], ["mehr", "als"], ["plus", "de"], ["au", "moins"], ["mas", "de"]
        ]
        let maximum: [[String]] = [
            ["less", "than"], ["at", "most"], ["under"], ["below"],
            ["unter"], ["weniger", "als"], ["moins", "de"], ["menos", "de"]
        ]
        // "between 10 and 20", "between $10 and $20", "between 10 and 20 EUR"
        let all = words(tokens)
        if let start = all.firstIndex(of: "between"), let low = writtenAmount(at: start + 1, in: tokens), let from = low.value {
            let and = start + 1 + low.length
            if and < all.count, ["and", "und", "et", "y"].contains(all[and]), let high = writtenAmount(at: and + 1, in: tokens),
               let to = high.value, from < to, low.currency == nil || high.currency == nil || low.currency == high.currency {
                use(&tokens, start..<and + 1 + high.length)
                filter.minAmount = from
                filter.maxAmount = to
                filter.amountCurrency = low.currency ?? high.currency
            }
        }
        for (phrases, isMinimum) in [(minimum, true), (maximum, false)] {
            for phrase in phrases {
                guard let found = find(phrase, in: tokens), let written = writtenAmount(at: found.upperBound, in: tokens),
                      let value = written.value else { continue }
                if let code = written.currency { filter.amountCurrency = code }
                use(&tokens, found.lowerBound..<found.upperBound + written.length)
                if isMinimum { filter.minAmount = value } else { filter.maxAmount = value }
            }
        }
    }

    /// An amount written in the question.
    struct WrittenAmount: Equatable {
        /// Nil when what it is worth can't be told: a sign that is not known stands beside the number, or two that disagree.
        var value: Decimal?
        /// The number then.
        var unclearValue: Decimal?
        /// The currency written with it, or nil for a bare number.
        var currency: String?
        /// How many words it takes, two for "Rs 500".
        var length = 1
    }

    /// Every amount written in the question, in order.
    func writtenAmounts(in query: String) -> [WrittenAmount] {
        let tokens = Self.tokens(in: joiningThousands(in: query))
        var found: [WrittenAmount] = []
        var index = 0
        while index < tokens.count {
            let written = writtenAmount(at: index, in: tokens)
            if let written { found.append(written) }
            index += written?.length ?? 1
        }
        return found
    }

    /// The currency that "$", "Rs" and a bare number are in for this person.
    private var own: String {
        ownCurrency ?? locale.currency?.identifier ?? "USD"
    }

    private static let gluedAmount = TextPattern(
        #"^\+?(?<before>"# + CurrencyDetector.signPattern + #"|\p{L}{1,3}\.?)?(?<number>[.,]?\d(?:.*\d)?)(?<after>"#
            + CurrencyDetector.signPattern + #"|\p{L}+)?(?:\+|[.,][-–]?)?$"#
    )

    private static let thousandsGroup = TextPattern(#"^\d{3}(?:[.,]\d{1,2})?$"#)

    /// The amount at `index` with the sign, the word or the code beside it: "HK$50", "50eur", "Rs 500", "50 EUR".
    private func writtenAmount(at index: Int, in tokens: [Token]) -> WrittenAmount? {
        guard index < tokens.count, !tokens[index].used else { return nil }
        let marker = currencyMarker(tokens[index].text)
        let place = marker == nil ? index : index + 1
        guard place < tokens.count, !tokens[place].used, let match = Self.gluedAmount.firstMatch(in: tokens[place].text),
              var number = match.group(named: "number", in: tokens[place].text) else { return nil }
        let text = tokens[place].text
        let glued = [match.group(named: "before", in: text), match.group(named: "after", in: text)].compactMap { $0 }
        let signs = glued.compactMap { currencyMarker($0, isGlued: true) }
        // letters that name no currency belong to the number: "50k", "B12"
        if signs.count != glued.count { number = text }
        var end = place + 1
        // "over Rs 2 500": with its currency in front, the spaces are between the thousands
        let hasSignInFront = marker != nil || !signs.isEmpty && match.group(named: "before", in: text) != nil
        while hasSignInFront, match.group(named: "after", in: text) == nil, number.count <= 3 || end > place + 1,
              number.allSatisfy(\.isNumber), end < tokens.count, !tokens[end].used,
              Self.thousandsGroup.isMatch(in: tokens[end].text) {
            number += tokens[end].text
            end += 1
        }
        guard let value = amount(number) else { return nil }
        var markers = signs + [marker].compactMap { $0 }
        // "over $50 CAD", "over 50 EUR"
        if end < tokens.count, !tokens[end].used, let next = currencyMarker(tokens[end].text) {
            markers.append(next)
            end += 1
        }
        var written = WrittenAmount(value: value, length: end - index)
        guard !markers.isEmpty else { return written }
        written.currency = CurrencyDetector.code(forTokens: markers, defaultCode: own, own: own)
        let codes = markers.map { CurrencyDetector.code(forToken: $0, defaultCode: written.currency ?? own) }
        // an unknown sign, or two that disagree, as in "over €50 USD"
        if written.currency == nil || codes.contains(where: { $0 != written.currency }) {
            (written.value, written.unclearValue) = (nil, value)
        }
        return written
    }

    /// The text when it is a currency's sign, word or code, known or not. Lower case codes only for the common ones,
    /// since codes such as ALL and TOP are also English words, unless they are glued to the number, as in "50sek".
    private func currencyMarker(_ text: String, isGlued: Bool = false) -> String? {
        guard !text.contains(where: \.isNumber) else { return nil }
        if isGlued, text.hasPrefix("円") { return "円" }
        if text.contains(where: CurrencySign.isSign) || CurrencyDetector.isWord(text) || text.lowercased() == "rs." { return text }
        let code = text.uppercased()
        guard code.count == 3, Locale.commonISOCurrencyCodes.contains(code) else { return nil }
        return text == code || isGlued || Self.commonCodes.contains(code) || code == own ? code : nil
    }

    /// A number as the locale writes it, so "1.000" is a thousand in German and "12,50" twelve and a half.
    /// Read with three decimals, so no fraction anyone types is refused.
    private func amount(_ text: String) -> Decimal? {
        guard text.contains(where: { $0.isASCII && $0.isNumber }) else { return nil }
        return (try? MoneyParser.parse(text, currencyCode: "KWD", locale: locale, allowNegative: false))?.decimalValue
    }

    private static let commonCodes: Set<String> = ["EUR", "USD", "GBP", "JPY", "INR", "CAD", "AUD", "CHF", "CNY", "MXN"]

    // MARK: People

    private func readPeople(_ tokens: inout [Token], into filter: inout SearchFilter) {
        var index = 0
        while index < tokens.count {
            defer { index += 1 }
            guard !tokens[index].used else { continue }
            let word = tokens[index].folded
            if ["i", "me"].contains(word), index + 1 < tokens.count,
               SearchVocabulary.payerVerbs.contains(tokens[index + 1].folded),
               let me = people.first(where: \.isMe) {
                filter.payer = me.id
                use(&tokens, index..<index + 2)
                continue
            }
            if word == "me", index > 0, tokens[index - 1].folded == "by", !tokens[index - 1].used,
               let me = people.first(where: \.isMe) {
                filter.payer = me.id
                let paid = index > 1 && tokens[index - 2].folded == "paid" && !tokens[index - 2].used
                use(&tokens, (paid ? index - 2 : index - 1)..<index + 1)
                continue
            }
            guard let (person, length) = match(at: index, in: tokens) else { continue }
            let range = index..<index + length
            let before = index > 0 && !tokens[index - 1].used ? tokens[index - 1].folded : nil
            let beforeThat = index > 1 && !tokens[index - 2].used ? tokens[index - 2].folded : nil
            let after = range.upperBound < tokens.count && !tokens[range.upperBound].used ? tokens[range.upperBound].folded : nil

            if let after, SearchVocabulary.payerVerbs.contains(after) {
                filter.payer = person.id
                use(&tokens, index..<range.upperBound + 1)
            } else if before == "by" {
                filter.payer = person.id
                let start = beforeThat == "paid" ? index - 2 : index - 1
                use(&tokens, start..<range.upperBound)
            } else {
                filter.participant = person.id
                use(&tokens, range)
                if let before, ["with", "between"].contains(before) { tokens[index - 1].used = true }
            }
        }
    }

    /// The person whose name starts at `index`, and how many words the name takes.
    private func match(at index: Int, in tokens: [Token]) -> (Person, Int)? {
        if index + 1 < tokens.count, !tokens[index + 1].used {
            let pair = [tokens[index].folded, tokens[index + 1].folded]
            if let person = person(where: { $0 == pair }) { return (person, 2) }
        }
        let word = tokens[index].folded
        guard word.count >= 2, !SearchVocabulary.stopWords.contains(word),
              SearchVocabulary.categoryWords[word] == nil else { return nil }
        return person { $0.first == word }.map { ($0, 1) }
    }

    /// The one person whose name's words fit, also when "Jürgen" is typed "juergen".
    private func person(where fits: ([String]) -> Bool) -> Person? {
        let others = people.filter { !$0.isMe }
        var matches = others.filter { fits(Self.foldedWords($0.name)) }
        if matches.isEmpty { matches = others.filter { fits(NameResolver.umlautsSpelledOut($0.name)) } }
        return matches.count == 1 ? matches.first : nil
    }

    private static func foldedWords(_ name: String) -> [String] {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).map(String.init)
    }

    // MARK: Category

    private func readCategory(_ tokens: inout [Token], into filter: inout SearchFilter) {
        for index in tokens.indices where !tokens[index].used {
            let word = tokens[index].folded
            // "show me dinners" asks to see dinners, not for a show
            if SearchVocabulary.stopWords.contains(word) { continue }
            let lemma = Self.lemma(of: word)
            guard let category = SearchVocabulary.categoryWords[lemma] ?? SearchVocabulary.categoryWords[word] else { continue }
            filter.category = category
            filter.categoryWord = lemma
            tokens[index].used = true
            return
        }
    }

    private static func lemma(of word: String) -> String {
        if SearchVocabulary.categoryWords[word] != nil { return word }
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = word
        tagger.setLanguage(.english, range: word.startIndex..<word.endIndex)
        let tag = tagger.tag(at: word.startIndex, unit: .word, scheme: .lemma).0
        if let value = tag?.rawValue.lowercased(), SearchVocabulary.categoryWords[value] != nil { return value }
        if word.hasSuffix("es"), SearchVocabulary.categoryWords[String(word.dropLast(2))] != nil { return String(word.dropLast(2)) }
        if word.hasSuffix("s"), SearchVocabulary.categoryWords[String(word.dropLast())] != nil { return String(word.dropLast()) }
        return word
    }
}
