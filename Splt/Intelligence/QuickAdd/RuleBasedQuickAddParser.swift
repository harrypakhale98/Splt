import Foundation
import SpltCore

/// Reads a note with plain rules: regular expressions for amounts and phrases, and the
/// NaturalLanguage tagger for names. Works everywhere, needs no model, and gives the same
/// answer every time.
///
/// It works in passes. Each pass finds one kind of phrase, records it and blanks it out of the
/// working text, so what is left at the end is the title.
struct RuleBasedQuickAddParser: QuickAddParsing {
    var categories = KeywordCategorySuggester()

    func parse(_ text: String, context: QuickAddContext) async -> QuickAddDraft {
        parseNow(text, context: context)
    }

    func parseNow(_ rawText: String, context: QuickAddContext) -> QuickAddDraft {
        reading(rawText, context: context).draft
    }

    /// The draft, and the numbers the note writes that read as something other than the price, such as
    /// the 12 in "table 12". A model reading may not pick one of those.
    func reading(_ rawText: String, context: QuickAddContext) -> (draft: QuickAddDraft, unlikelyAmounts: Set<Int64>) {
        let (original, spaces) = QuickAddText.normalizing(rawText, locale: context.locale)
        guard !original.isEmpty else { return (QuickAddDraft(), []) }
        // money going back between people is a settle up, not a new expense
        if QuickAddText.repaymentPattern.isMatch(in: original) {
            var draft = QuickAddDraft()
            draft.doubts = [.repayment]
            return (draft, [])
        }

        let mentions = QuickAddText.currencies(in: original, defaultCode: context.defaultCurrencyCode)
        let defaultCode = mentions.codes.first ?? context.defaultCurrencyCode
        var pass = Pass(
            text: original, resolver: NameResolver(candidates: context.candidateNames, text: original), context: context
        )
        pass.amountUnclear = mentions.isUnclear || spaces.isUnclear
        pass.spaces = spaces
        pass.setApartNumericDates()
        pass.takeAdjustments()
        pass.takeDebts()
        pass.takeExactShares()
        pass.takePayer()
        let explicitEqual = pass.takeEqualSplit()
        pass.takeParticipants()
        pass.placePronounPayer()
        let named = pass.takeDate(now: context.now, calendar: context.calendar)
            ?? pass.takeNumericDate(now: context.now, calendar: context.calendar)

        let found = pass.takeArithmetic(defaultCode: defaultCode) ?? pass.takeAmount(defaultCode: defaultCode)
        // after the amount, which "tickets 2 today 20 each" gives across the word
        let isToday = pass.takeToday()
        let date = named ?? (isToday ? context.calendar.startOfDay(for: context.now) : nil)
        let amount = pass.amountUnclear ? nil : found

        var draft = QuickAddDraft()
        // "5 CAD $45": which of the two it is in can't be told
        let isCurrencyUnclear = mentions.isUnclear || pass.hasTwoCurrencies && mentions.codes.count > 1
        draft.currencyHint = isCurrencyUnclear ? nil : amount?.explicitCode ?? mentions.codes.first
        let code = draft.currencyHint ?? context.defaultCurrencyCode.uppercased()
        if let amount {
            draft.amount = Money(minorUnits: amount.minorUnits, currencyCode: amount.explicitCode ?? code)
            draft.amountCountsPeople = pass.amountCountsPeople
        }
        draft.title = pass.title()
        draft.participantNames = pass.participants
        draft.payer = pass.payer
        draft.splitHint = splitHint(pass: pass, explicitEqual: explicitEqual, code: code, total: draft.amount)
        draft.category = categories.suggestNow(title: draft.title, merchant: nil)?.category
        draft.date = date
        if pass.amountUnclear {
            draft.doubts.append(.unclearAmount)
        } else if pass.amountUnsure {
            draft.doubts.append(.amount)
        }
        if pass.payer == nil, pass.pronounPaid || QuickAddText.mentionsPaying(pass.text) { draft.doubts.append(.payer) }
        // "owes" is written, but no share was read from it, or a share is nobody's: no split is better than a wrong one
        let isUnread = (draft.splitHint == nil || draft.splitHint == .equal) && QuickAddText.mentionsOwing(original)
        if isUnread || pass.hasUnplacedShare(code: code) {
            draft.splitHint = nil
            draft.doubts.append(.debt)
        }
        draft.splitsInHalf = draft.splitHint == .equal && pass.splitsInHalf
        return (draft, pass.unlikelyAmounts.union(pass.dateNumbers.compactMap { pass.minorUnits(String($0), code: code) }))
    }

    private func splitHint(pass: Pass, explicitEqual: Bool, code: String, total: Money?) -> QuickAddSplitHint? {
        func shares(_ entries: [Pass.Entry]) -> [QuickAddShare] {
            entries.compactMap { entry in
                guard let minor = pass.minorUnits(entry.amountText, code: code) else { return nil }
                return QuickAddShare(name: entry.name, amount: Money(minorUnits: entry.sign * minor, currencyCode: code))
            }
        }
        if let debt = pass.debt {
            return debtSplit(debt, pass: pass, code: code, total: total)
        }
        // with the currency not known, no share has one either
        if pass.amountUnclear { return explicitEqual ? .equal : nil }
        let exact = shares(pass.exactShares)
        if !exact.isEmpty { return .exactAmounts(exact) }
        let adjustments = shares(pass.adjustments)
        if !adjustments.isEmpty { return .adjustments(adjustments) }
        return explicitEqual ? .equal : nil
    }

    /// "Sam owes me 20": Sam's share is 20 and the writer has the rest. "I owe Sam 15": Sam paid, and the
    /// writer's share is 15, so Sam's is the rest. Only when the two of them are the whole expense.
    private func debtSplit(_ debt: Pass.Debt, pass: Pass, code: String, total: Money?) -> QuickAddSplitHint? {
        guard let owed = pass.minorUnits(debt.amountText, code: code), let total,
              total.minorUnits >= owed,
              pass.participants.allSatisfy({ $0.folded == debt.name.folded }) else { return nil }
        let share = debt.writerOwes ? total.minorUnits - owed : owed
        return .exactAmounts([QuickAddShare(name: debt.name, amount: Money(minorUnits: share, currencyCode: code))])
    }
}

/// Shared steps for reading a note, used by the rules and by the check on the model's reading.
enum QuickAddText {
    /// Tidies a note and writes its numbers plainly: spelled out numbers as digits, thousands without
    /// spaces, "1.5 lakh" in full and "3 pounds 50" as 3.50 pounds.
    static func normalized(_ text: String, locale: Locale) -> String {
        normalizing(text, locale: locale).text
    }

    /// "Today", which is a day or part of a name. See `takeToday()`.
    static let todayPattern = TextPattern(#"(?<![\p{L}\d-])(?:today|heute|hoy)(?:['’]s)?(?![\p{L}\d-])"#)

    /// The tidied note, and what the spaces in its numbers were.
    /// Normalize a note once: "3 five hundred" is a count and a price, and after the first time it reads "3 500".
    static func normalizing(_ text: String, locale: Locale) -> (text: String, spaces: ThousandsSpacing.Found) {
        var plain = narrowingDigits(text)
        var dates = NumericDates()
        dates.setApart(in: &plain, locale: locale)
        let (joined, spaces) = ThousandsSpacing.joined(plain, locale: locale)
        let written = NumberWords.replacingSpelledNumbers(in: joined.tidied)
        return (dates.putBack(in: CentPhrases.normalized(LargeUnits.normalized(written))), spaces)
    }

    /// ２０００ from a Japanese or Chinese keyboard is 2000. Only full-width digits and the point and comma
    /// between them change; kana, names and other text stay as typed.
    static func narrowingDigits(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { (0xFF10...0xFF19).contains($0.value) }) else { return text }
        let scalars = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            let digitBefore = index > 0 && (0xFF10...0xFF19).contains(scalars[index - 1].value)
            let digitAfter = index + 1 < scalars.count && (0xFF10...0xFF19).contains(scalars[index + 1].value)
            switch scalar.value {
            case 0xFF10...0xFF19: out.append(Unicode.Scalar(scalar.value - 0xFF10 + 0x30)!)
            case 0xFF0E where digitBefore && digitAfter: out.append(".")
            case 0xFF0C where digitBefore && digitAfter: out.append(",")
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    /// The currencies the note names. "2 pounds of beef" is a weight, not British money.
    static func currencies(in text: String, defaultCode: String) -> CurrencyDetector.Mentions {
        let masked = weightPounds.matches(in: text).reversed().reduce(text) { result, match in
            guard let range = Range(match.range, in: result) else { return result }
            return result.replacingCharacters(in: range, with: "lb of")
        }
        return CurrencyDetector.mentions(in: masked, defaultCode: defaultCode)
    }

    static let weightPounds = TextPattern(#"\b(?:pounds?|lbs?)(?=\s+of\b)"#)

    /// "Sam paid back 20", "Sam paid me 20", "settled up with Alex".
    static let repaymentPattern = TextPattern(
        #"\b(?:paid|sent|gave|transferred|returned)\s+(?:me\s+|us\s+|him\s+|her\s+|them\s+|\p{L}+\s+)?back\b|\bpaid\s+me\b(?!\s+for\b)|\b(?:settled|squared)\s+up\b|\brepaid\b|\bpaid\s+(?:me\s+)?off\s+(?:the\s+|my\s+)?debt\b"#
    )

    private static let payWords: Set<String> = [
        "paid", "covered", "treated", "fronted", "paye", "payee", "regle", "bezahlt", "gezahlt", "pago", "pagado", "pague"
    ]
    private static let oweWords: Set<String> = [
        "owe", "owes", "owed", "owing", "schuldet", "schulde", "schulden", "doit", "dois", "doivent", "debe", "debo", "deben"
    ]

    /// True when a word for paying is written: a sign the note says who paid.
    static func mentionsPaying(_ text: String) -> Bool {
        !Set(text.foldedWords).isDisjoint(with: payWords)
    }

    /// True when a word for owing is written.
    static func mentionsOwing(_ text: String) -> Bool {
        !Set(text.foldedWords).isDisjoint(with: oweWords)
    }
}

// MARK: - Passes

private struct Pass {
    struct Entry {
        var name: String
        var amountText: String
        var sign: Int64
    }

    struct FoundAmount {
        var minorUnits: Int64
        var explicitCode: String?
    }

    /// Stands in for removed phrases so words on either side never glue together.
    static let gap = " \u{00A6} "
    /// The gap a day leaves. A price may still go with the words before it: "6 coffees yesterday at 3.50 each".
    private static let dayGap = " \u{00A6}\u{00A6} "

    var text: String
    let resolver: NameResolver
    var participants: [String] = []
    var payer: QuickAddPayer?
    var adjustments: [Entry] = []
    var exactShares: [Entry] = []
    var debt: Debt?
    /// A share was written for "him" or "them".
    var namesNobody = false
    /// "he paid" or "she paid", placed once the people are read.
    var pronounPaid = false
    /// A price per item or a percentage that could not be worked out into a total.
    var amountUnsure = false
    /// The price was for each person, and was multiplied by the writer and everyone named.
    var amountCountsPeople = false
    /// "50/50" was written.
    var splitsInHalf = false
    /// The amount is written so that its currency or its decimals can't be told, so it stays blank.
    var amountUnclear = false
    /// A code and a sign are written between two numbers.
    var hasTwoCurrencies = false
    /// What the spaces in the note's numbers were.
    var spaces = ThousandsSpacing.Found()
    /// Numbers that read as a table, a time, a day, a count or a year rather than the price.
    var unlikelyAmounts: Set<Int64> = []
    /// The day and the year of a date, which are never the price either.
    var dateNumbers: [Int] = []
    /// The dates written in numbers, "12/03/2026", each with a mark in its place in `text`.
    var numericDates = NumericDates()
    /// A number after a day of a month that is more likely a price than a year, unless there is another price:
    /// 2000 in "rent Dec 1 2000", but not 2030 in "dinner 60 on Dec 3 2030".
    var maybeYears: Set<Int> = []
    let year: Int
    /// How the person writes numbers, and the currency of the group.
    let locale: Locale
    let ownCode: String

    /// One person owing the writer, or the writer owing one person.
    struct Debt {
        var name: String
        var amountText: String
        var writerOwes: Bool
    }

    init(text: String, resolver: NameResolver, context: QuickAddContext) {
        self.text = text
        self.resolver = resolver
        year = context.year
        locale = context.locale
        ownCode = context.defaultCurrencyCode
    }

    /// An amount in the note, read with the marks the person's region uses. "2k" is two thousand.
    func minorUnits(_ written: String, code: String) -> Int64? {
        guard written.last?.lowercased() == "k" else {
            return MinorUnitParser.minorUnits(from: written, currencyCode: code, locale: locale)
        }
        guard let minor = MinorUnitParser.minorUnits(from: String(written.dropLast()), currencyCode: code, locale: locale) else { return nil }
        let (scaled, overflow) = minor.multipliedReportingOverflow(by: 1000)
        return overflow || scaled > MoneyParser.maximumMinorUnits ? nil : scaled
    }

    /// True when the note gives someone a share, but not clearly who, as in "20 less for him", or how much.
    func hasUnplacedShare(code: String) -> Bool {
        namesNobody || !amountUnclear && (adjustments + exactShares).contains { minorUnits($0.amountText, code: code) == nil }
    }

    private static let adjustmentPatterns: [TextPattern] = [
        TextPattern(#"(?<name>NAME)\s+(?:owes?|pays?|will\s+pay|should\s+pay)\s+(?<amt>AMT)\s*(?:dollars?|bucks|euros?|pounds?)?\s+(?<dir>less|more|extra|fewer|lower|higher)\b"#
            .replacingPlaceholders()),
        TextPattern(#"(?<amt>AMT)\s*(?:dollars?|bucks|euros?|pounds?)?\s+(?<dir>less|more|extra)\s+(?:for|from|on)\s+(?<name>NAME)"#
            .replacingPlaceholders()),
        TextPattern(#"(?<name>NAME)(?:'s|’s)?\s+(?:share|part|portion)\s+(?:is\s+)?(?<amt>AMT)\s*(?:dollars?|bucks|euros?|pounds?)?\s+(?<dir>less|more)\b"#
            .replacingPlaceholders())
    ]

    private static let exactPatterns: [TextPattern] = [
        TextPattern(#"(?<name>NAME)\s+(?:owes?|will\s+owe)\s+(?<amt>AMT)"#.replacingPlaceholders()),
        TextPattern(#"(?<name>NAME)(?:'s|’s)\s+share\s+(?:is\s+)?(?<amt>AMT)"#.replacingPlaceholders())
    ]

    private static let meVerbs = #"(?:paid|pay|covered|cover|treated|got\s+(?:it|this|that|the\s+(?:bill|check|tab))|am\s+paying|will\s+pay|picked\s+up\s+the\s+(?:bill|check|tab))"#
    private static let mePatterns: [TextPattern] = [
        TextPattern(#"\b(?:i|i'll|i’ll)\s+(?:both\s+)?"#.appending(meVerbs).appending(#"\b"#)),
        TextPattern(#"\bpaid\s+by\s+me\b|\bmy\s+treat\b|\bon\s+me\b"#),
        TextPattern(#"^\s*(?:i\s+)?(?:paid|spent)\b(?!\s+by\b)"#)
    ]
    private static let paidByPattern = TextPattern(#"\bpaid\s+by\s+(?<name>NAME)"#.replacingPlaceholders())
    private static let namedPayerPattern = TextPattern(
        #"(?:(?<first>NAME)\s+)?(?<name>NAME)\s+(?:paid|covered|treated|fronted|is\s+paying|got\s+(?:it|this|that|the\s+(?:bill|check|tab))|picked\s+up\s+the\s+(?:bill|check|tab))\b"#
            .replacingPlaceholders()
    )
    private static let equalPattern = TextPattern(
        #"\b(?:(?:split\s+(?:it\s+|this\s+|the\s+bill\s+)?)?(?:equally|evenly)|(?:equal|even)\s+split|50\s*[/-]\s*50|split\s+(?:it\s+)?(?:equal|even))\b"#
    )
    /// The same in French, German and Spanish: "Hugo a payé", "j'ai payé", "ich habe bezahlt".
    private static let foreignMePattern = TextPattern(
        #"\bj['’]ai\s+(?:tout\s+)?(?:payé|paye|réglé|regle)\b|\bich\s+hab(?:e)?\s+(?:schon\s+|alles\s+)?(?:bezahlt|gezahlt)\b|\b(?:yo\s+)?pagu[ée]\b|\bhe\s+pagado\b"#
    )
    private static let foreignPayerPattern = TextPattern(
        #"(?<name>NAME)\s+(?:a\s+(?:tout\s+)?(?:payé|paye|réglé|regle)|(?:ha\s+pagado|pagó))(?![\p{L}])"#.replacingPlaceholders()
    )
    /// "Lukas hat 80 für das Essen bezahlt": the name and the verb sit apart, with the price between.
    private static let germanPayerPattern = TextPattern(
        #"(?<name>NAME)\s+hat\b[^,.;]{0,40}?\s(?<verb>bezahlt|gezahlt|übernommen)(?![\p{L}])"#.replacingPlaceholders()
    )
    private static let pronounPayerPattern = TextPattern(
        #"\b(?:he|she|they)(?:\s+already|\s+has|\s+have)?\s+(?:paid|covered|treated|got\s+(?:it|this|that|the\s+(?:bill|check|tab)))\b|\b(?:er|sie)\s+hat\s+(?:bezahlt|gezahlt)\b|\b(?:il|elle)\s+a\s+payé\b"#
    )
    /// "Sam owes me 20", "I owe Sam 15", "I paid 60 for Sam's dinner", "Sam paid 45 for my lunch".
    private static let owesMePattern = TextPattern(#"(?<name>NAME)\s+(?:owes|owe|owed)\s+me\s+(?<amt>AMT)"#.replacingPlaceholders())
    private static let iOwePattern = TextPattern(#"\bi\s+owe\s+(?<name>NAME)\s+(?<amt>AMT)"#.replacingPlaceholders())
    private static let paidForTheirsPattern = TextPattern(
        #"(?:^|\bi\s+)(?:paid|covered)\s+(?<amt>AMT)\s+for\s+(?<name>NAME)(?:'s|’s)\s"#.replacingPlaceholders()
    )
    private static let theyPaidForMinePattern = TextPattern(
        #"(?<name>NAME)\s+(?:paid|covered)\s+(?<amt>AMT)\s+for\s+my\s"#.replacingPlaceholders()
    )
    /// "Sam and Priya owe 20 each": each of them owes that much.
    private static let oweEachPattern = TextPattern(
        #"(?<names>NAME(?:\s*(?:,|and|&)\s*NAME)+)\s+owe\s+(?:me\s+)?(?<amt>AMT)\s+each\b"#.replacingPlaceholders()
    )
    private static let markerPattern = TextPattern(#"(?<![\p{L}])(?:with|w/|w|between|among|mit|avec|con)\s+"#)
    private static let joiners: Set<String> = ["and", ",", "&", "+", "plus", "n", "und", "et", "y"]
    private static let tokenPattern = TextPattern(#"\p{L}[\p{L}\p{M}'’-]*|[,&+]|\S"#)

    // MARK: Splitting the cost

    mutating func takeAdjustments() {
        for pattern in Self.adjustmentPatterns {
            while let match = pattern.firstMatch(in: text) {
                let direction = (match.group(named: "dir", in: text) ?? "").lowercased()
                let sign: Int64 = ["less", "fewer", "lower"].contains(direction) ? -1 : 1
                record(match, into: \.adjustments, sign: sign)
            }
        }
    }

    /// Reads who owes whom. The price stays in the text, so the amount pass still finds the total.
    mutating func takeDebts() {
        if let match = Self.oweEachPattern.firstMatch(in: text), let amountRange = Range(match.range(withName: "amt"), in: text),
           let whole = Range(match.range, in: text) {
            let amountText = String(text[amountRange]).droppingSign
            let names = (match.group(named: "names", in: text) ?? "")
                .components(separatedBy: CharacterSet(charactersIn: ",&")).flatMap { $0.components(separatedBy: " and ") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .compactMap { resolver.plausibleName($0) }
            guard !names.isEmpty else { return }
            text.replaceSubrange(whole.lowerBound..<amountRange.lowerBound, with: Self.gap)
            for name in names {
                exactShares.append(Entry(name: name, amountText: amountText, sign: 1))
                addParticipant(name)
            }
            payer = .me
            return
        }
        let forms: [(TextPattern, writerOwes: Bool, keepsPrice: Bool)] = [
            (Self.owesMePattern, false, false), (Self.iOwePattern, true, false),
            (Self.paidForTheirsPattern, false, true), (Self.theyPaidForMinePattern, true, true)
        ]
        for (pattern, writerOwes, keepsPrice) in forms {
            guard let match = pattern.firstMatch(in: text),
                  let typed = match.group(named: "name", in: text), !NameResolver.refersToWriter(typed),
                  let name = resolver.plausibleName(typed) ?? lenientName(typed),
                  let amountRange = Range(match.range(withName: "amt"), in: text),
                  let whole = Range(match.range, in: text) else { continue }
            let amountText = String(text[amountRange]).droppingSign
            // the words go, the price stays for the amount pass
            text.replaceSubrange(amountRange.upperBound..<whole.upperBound, with: keepsPrice ? Self.gap : " ")
            text.replaceSubrange(whole.lowerBound..<amountRange.lowerBound, with: Self.gap)
            debt = Debt(name: name, amountText: amountText, writerOwes: writerOwes)
            // the one who is owed paid
            payer = writerOwes ? .person(name) : .me
            addParticipant(name)
            return
        }
    }

    mutating func takeExactShares() {
        for pattern in Self.exactPatterns {
            while let match = pattern.firstMatch(in: text) {
                record(match, into: \.exactShares, sign: 1)
            }
        }
    }

    private mutating func record(_ match: NSTextCheckingResult, into keyPath: WritableKeyPath<Pass, [Entry]>, sign: Int64) {
        let typedName = match.group(named: "name", in: text) ?? ""
        let amountText = (match.group(named: "amt", in: text) ?? "").droppingSign
        blank(match.range)
        guard !NameResolver.refersToWriter(typedName), let name = resolver.plausibleName(typedName) ?? lenientName(typedName) else {
            if NameResolver.isPronoun(typedName) { namesNobody = true }
            return
        }
        self[keyPath: keyPath].append(Entry(name: name, amountText: amountText, sign: sign))
        addParticipant(name)
    }

    /// Names right before "owes" are clearly people even when lowercase, unless they are plain words.
    private func lenientName(_ word: String) -> String? {
        guard !NameResolver.isStopWord(word), !KeywordCategoryTable.standard.recognises(word: word) else { return nil }
        return resolver.matchingCandidate(for: word) ?? (word.count >= 2 ? word.sentenceCased : nil)
    }

    mutating func takeEqualSplit() -> Bool {
        var found = false
        while let match = Self.equalPattern.firstMatch(in: text) {
            if match.group(0, in: text)?.hasPrefix("50") == true { splitsInHalf = true }
            blank(match.range)
            found = true
        }
        return found
    }

    // MARK: Who paid

    mutating func takePayer() {
        guard payer == nil else { return }
        for pattern in Self.mePatterns + [Self.foreignMePattern] {
            if let match = pattern.firstMatch(in: text) {
                blank(match.range)
                payer = .me
                return
            }
        }
        if let match = Self.pronounPayerPattern.firstMatch(in: text) {
            blank(match.range)
            pronounPaid = true
            return
        }
        if let match = Self.germanPayerPattern.firstMatch(in: text), let typed = match.group(named: "name", in: text),
           !NameResolver.refersToWriter(typed), let name = resolver.plausibleName(typed) {
            blank(match.range(withName: "verb"))
            if let nameRange = Range(match.range(withName: "name"), in: text),
               let hat = text[nameRange.upperBound...].range(of: "hat") {
                text.replaceSubrange(nameRange.lowerBound..<hat.upperBound, with: Self.gap)
            }
            payer = .person(name)
            addParticipant(name)
            return
        }
        let patterns = [(Self.paidByPattern, nameIsLast: true), (Self.namedPayerPattern, false), (Self.foreignPayerPattern, false)]
        for (pattern, nameIsLast) in patterns {
            for match in pattern.matches(in: text) {
                let typed = match.group(named: "name", in: text) ?? ""
                guard !NameResolver.refersToWriter(typed), let last = resolver.plausibleName(typed),
                      let nameRange = Range(match.range(withName: "name"), in: text),
                      let wholeRange = Range(match.range, in: text) else { continue }
                var name = last
                var start = nameRange.lowerBound
                var end = wholeRange.upperBound
                if let whole = memberName(endingAt: nameRange.upperBound) {
                    (name, start) = whole
                } else if nameIsLast, let whole = memberName(startingAt: nameRange.lowerBound) {
                    (name, end) = whole
                } else if let first = match.group(named: "first", in: text),
                   let full = resolver.fullName(first, typed),
                   let firstRange = Range(match.range(withName: "first"), in: text) {
                    name = full
                    start = firstRange.lowerBound
                }
                text.replaceSubrange(start..<end, with: Self.gap)
                payer = .person(name)
                addParticipant(name)
                takePeoplePaidFor(after: text.index(start, offsetBy: Self.gap.count, limitedBy: text.endIndex) ?? text.endIndex)
                return
            }
        }
    }

    /// A member's name of three words or more that ends here, as "Ana Maria Silva" does before "paid".
    private func memberName(endingAt end: String.Index) -> (String, String.Index)? {
        let words = text[..<end].split(separator: " ").suffix(6)
        return words.indices.first { words.distance(from: $0, to: words.endIndex) > 2 && isMember(text[words[$0].startIndex..<end]) }
            .flatMap { index in
                let start = words[index].startIndex
                return resolver.matchingCandidate(for: String(text[start..<end])).map { ($0, start) }
            }
    }

    /// The same for a name that starts here, as after "with" or "paid by".
    private func memberName(startingAt start: String.Index) -> (String, String.Index)? {
        let ends = Self.tokenPattern.matches(in: text).compactMap { Range($0.range, in: text) }
            .filter { $0.lowerBound >= start }.prefix(6).map(\.upperBound)
        guard let end = ends.dropFirst(2).last(where: { isMember(text[start..<$0]) }) else { return nil }
        return resolver.matchingCandidate(for: String(text[start..<end])).map { ($0, end) }
    }

    /// True when these words are one member's whole name.
    private func isMember(_ words: Substring) -> Bool {
        let written = String(words).foldedWords
        guard written.count > 2, let name = resolver.matchingCandidate(for: String(words)) else { return false }
        return name.foldedWords.count == written.count
    }

    /// "Priya paid for Sam and me": the people after "for" share it, when they are all in the group.
    private mutating func takePeoplePaidFor(after index: String.Index) {
        guard let match = Self.forPattern.firstMatch(in: String(text[index...])) else { return }
        let listStart = text.index(index, offsetBy: match.range.length)
        let (names, end) = readNames(from: listStart)
        guard end > listStart, names.allSatisfy({ resolver.matchingCandidate(for: $0) != nil || resolver.fitsSeveral($0) }) else {
            return
        }
        names.forEach { addParticipant($0) }
        text.replaceSubrange(index..<end, with: Self.gap)
    }

    private static let forPattern = TextPattern(#"^\s*for\s+"#)

    /// Puts "he paid" on the one other person named. With more than one, it stays unplaced.
    mutating func placePronounPayer() {
        guard pronounPaid, payer == nil, participants.count == 1, let only = participants.first,
              resolver.matchingCandidate(for: only) != nil else { return }
        payer = .person(only)
    }

    // MARK: Who shared it

    mutating func takeParticipants() {
        var progressed = true
        while progressed {
            progressed = false
            for marker in Self.markerPattern.matches(in: text) {
                guard let markerRange = Range(marker.range, in: text) else { continue }
                let (names, end) = readNames(from: markerRange.upperBound)
                guard end > markerRange.upperBound else { continue }
                names.forEach { addParticipant($0) }
                text.replaceSubrange(markerRange.lowerBound..<end, with: Self.gap)
                progressed = true
                break
            }
        }
    }

    /// Reads "Sam, Priya and me" and stops at the first word that is not a name or a joiner.
    /// Returns the names found and where the list ends.
    private func readNames(from start: String.Index) -> (names: [String], end: String.Index) {
        let tokens = Self.tokenPattern.matches(in: text).compactMap { match -> (word: String, range: Range<String.Index>)? in
            guard let range = Range(match.range, in: text), range.lowerBound >= start else { return nil }
            return (String(text[range]), range)
        }

        var names: [String] = []
        var end = start
        var expectingName = true
        var index = 0
        while index < tokens.count {
            let (word, range) = tokens[index]
            if expectingName {
                if ["me", "myself"].contains(word.folded) {
                    end = range.upperBound
                } else if let (full, nameEnd) = memberName(startingAt: range.lowerBound) {
                    names.append(full)
                    end = nameEnd
                    while index + 1 < tokens.count, tokens[index + 1].range.lowerBound < nameEnd { index += 1 }
                } else if index + 1 < tokens.count, tokens[index + 1].word.first?.isLetter == true,
                          let full = resolver.matchingCandidate(for: word + " " + tokens[index + 1].word) {
                    names.append(full)
                    end = tokens[index + 1].range.upperBound
                    index += 1
                } else if let name = resolver.plausibleName(word) {
                    var full = name
                    end = range.upperBound
                    if index + 1 < tokens.count, let surname = resolver.fullName(word, tokens[index + 1].word),
                       resolver.matchingCandidate(for: word) == nil,
                       index + 2 >= tokens.count || !resolver.looksLikeName(tokens[index + 2].word) {
                        full = surname
                        end = tokens[index + 1].range.upperBound
                        index += 1
                    }
                    names.append(full)
                } else {
                    break
                }
                expectingName = false
            } else {
                if !Self.joiners.contains(word.lowercased()) {
                    // dictation drops the "and": "with Sam Priya" names two members
                    guard word.first?.isLetter == true, !NameResolver.isStopWord(word),
                          resolver.matchingCandidate(for: word) != nil || resolver.fitsSeveral(word) else { break }
                    expectingName = true
                    continue
                }
                expectingName = true
            }
            index += 1
        }
        return (names, end)
    }

    private mutating func addParticipant(_ name: String) {
        if !participants.contains(where: { $0.folded == name.folded }) {
            participants.append(name)
        }
    }

    // MARK: Amount

    private static let amountPattern = amountPattern(decimals: "{1,2}")
    /// For a currency with three decimals, such as the Kuwaiti dinar: "1234.500" is a price too.
    private static let threeDecimalAmountPattern = amountPattern(decimals: "{1,3}")

    private static func amountPattern(decimals: String) -> TextPattern {
        let words = CurrencyDetector.wordAlternation
        return TextPattern(
            #"(?<![\p{L}\d.,:/#])(?:(?<pre>"# + words + #")\.?\s?)?(?:(?<sym>"# + CurrencyDetector.signPattern + #")\s?)?"#
                + #"(?<num>\d{1,3}(?:,\d{2})+,\d{3}(?:\.\d"# + decimals + #")?|\d{1,3}(?:[,'.]\d{3})+(?:[.,]\d"# + decimals
                + #")?|\d+(?:[.,]\d"# + decimals + #")?)(?<k>k(?![\p{L}]))?(?![\d:/%]|[.,]\d)"#
                + #"(?:\s?(?<word>"# + words + #")(?![\p{L}]))?"#
        )
    }

    static let notMoneyAfter: Set<String> = [
        "people", "person", "persons", "ppl", "friends", "guests", "pax", "items", "item", "days", "day",
        "nights", "night", "hours", "hrs", "hr", "mins", "min", "minutes", "kids", "adults", "x", "am",
        "pm", "st", "nd", "rd", "th", "km", "kg", "kgs", "g", "gm", "gms", "gram", "grams", "mg", "ml", "l", "litre",
        "litres", "liter", "liters", "cm", "mm", "m", "lb", "lbs", "oz", "gb", "mb", "tb", "pcs", "miles", "percent", "of",
        "lakh", "lakhs", "lac", "lacs", "crore", "crores", "cr", "万", "億", "千"
    ]
    static let notMoneyBefore: Set<String> = [
        "table", "room", "seat", "no", "number", "gate", "route", "booth", "stall", "bay", "lane", "unit", "apt",
        "suite", "platform", "level", "row", "locker"
    ]
    /// Words that come before a number or a price alike: "flight 450" is more often the fare than the flight.
    /// Their number is the price only when the note has no other.
    private static let maybeMoneyBefore: Set<String> = ["order", "flight", "bus"]

    /// Words right after a price that make it the price for one person.
    private static let perPersonPattern = TextPattern(
        #"^\s*(?:(?<each>each|apiece|ea|a\s+piece(?!\s+of(?!\p{L})))|per\s+(?:person|head)|a\s+head)(?![\p{L}])"#
    )
    /// "6 iced coffees at ", "6 coffees with Sam at ", up to a price each: how many of what, with nothing else between.
    private static let countBeforePrice = TextPattern(
        #"(?<![\p{L}\d.,:/#-])(?<n>\d{1,3})\s+(?<words>\p{L}[\p{L}\s¦@'’MARKS-]*)$"#.replacingOccurrences(of: "MARKS", with: NumericDates.anyMark)
    )

    static let monthNames = "january|february|march|april|may|june|july|august|september|october|november|december"
        + "|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec"
    private static let months = Set(monthNames.split(separator: "|").map(String.init))
    /// "on March 15", "March 15th", "15 March", and the year after any of them: "March 15, 2025". A number with a
    /// currency after it is a price, not a year, unless another number follows: "Dec 3 2025 USD 45". The day is the
    /// one before the month when a price with thousands or a count comes after it: "3 Dec 1 200", "3 Dec 2 nights".
    private static let datePattern = TextPattern(
        #"(?<![\p{L}\d])(?:on\s+)?(?:(?<m1>"# + monthNames + #")\.?\s+(?<day>\d{1,2})(?:st|nd|rd|th)?"#
            + "|" + dayFirst(monthGroup: "m2") + noDayNext + #")(?![\p{L}\d]|[.,:/]\d)"#
            + #"(?:\.?,?\s+(?<year>"# + writtenYear + "))?"
    )
    /// A year, and not a price written with its currency.
    private static let writtenYear = #"(?:19|20)\d{2}(?![\p{L}\d%]|[.,:/]\d|\s?(?:"# + CurrencyDetector.signPattern + "|(?:"
        + CurrencyDetector.wordAlternation + #")(?![\p{L}]))(?!"# + startOfPrice + "))"
    /// After the name of a month: no day of its own follows, as "March 16, 2025" has in "30 March 16, 2025".
    static let noDayNext = #"(?!\s+\d{1,2}(?![\d.]|,(?!\s?"# + writtenYear + #"))(?!\s(?:\d{3}|0\d)(?!\d))(?!\s?(?:"#
        + ThousandsSpacing.countedAfter.subtracting(["st", "nd", "rd", "th"]).sorted().joined(separator: "|") + #")(?!\p{L})))"#
    /// The currency of the number after it, and not of the one before: the "$" of "$30 March 16", not the "€" of
    /// "45€ 30 March" or "45 HK$ 30 March", nor the code of "45 in EUR 30 March".
    private static let currencyOfNext = #"(?<!\dk?\s?(?:\p{L}{1,3}|(?-i:US|NT)\s)?)(?<!\bin\s)(?:"# + CurrencyDetector.signPattern
        + #"|(?<!\p{L})(?!(?:dollars?|bucks?|euros|pounds?|quid|sterling)(?!\p{L}))(?:"# + CurrencyDetector.wordAlternation + #")\.?)\s?"#
    /// "3 Dec", "3rd of December". Not the 4 of "table 4 Dec 3", and not a price or its cents: "$30.15 March 16".
    static func dayFirst(monthGroup: String) -> String {
        #"(?<!(?<!\p{L})(?:"# + notMoneyBefore.sorted().joined(separator: "|") + #")\s)(?<!\d[.,])(?<!"# + currencyOfNext + #")(?<first>0?[1-9]|[12]\d|3[01])"#
            + #"(?:st|nd|rd|th)?\s+(?:of\s+)?(?<"# + monthGroup + ">" + monthNames + ")"
    }
    /// A number, with or without its sign, right after a currency: the " $45" of "2025 CAD $45".
    private static let startOfPrice = #"\.?\s?(?:"# + CurrencyDetector.signPattern + #"\s?)?\d"#
    /// The sign after a price: "45€".
    private static let signNext = TextPattern(#"^\s?(?<sign>"# + CurrencyDetector.signPattern + #")(?!\s?\d)"#)
    private static let numberThenPrice = TextPattern(
        #"(?<![\p{L}\d.,:/#$])(?<num>\d+)\s?(?:"# + CurrencyDetector.wordAlternation + #")(?![\p{L}])(?="# + startOfPrice + ")"
    )
    /// "yesterday", "the day before yesterday", "last Friday", "on Friday". `takeToday()` takes "today".
    private static let relativeDayPattern = TextPattern(
        #"(?<![\p{L}])(?:(?<before>(?:the\s+)?day\s+before\s+yesterday)|(?<yesterday>yesterday|gestern|ayer)"#
            + #"|(?<which>last|on|this\s+past)\s+(?<weekday>monday|tuesday|wednesday|thursday|friday|saturday|sunday))(?![\p{L}])"#
    )

    /// True for a year an expense could be from. "2000" is more often a price, as in "rent Dec 1 2000".
    private func couldBeYear(_ number: Int) -> Bool {
        ((year - 15)...(year + 1)).contains(number)
    }

    private static let groupNext = TextPattern(#"^ \d{2,3}(?!\d)"#)

    /// Where the note names a day of a month.
    private func datePhrases() -> [NSTextCheckingResult] {
        Self.datePattern.matches(in: text).filter { match in
            // the 1 of "rent Dec 1 200" may be a part of the price, unless another price is sure
            if spaces.isUnclear, spaces.hasUnclearDay, match.group(named: "m1", in: text) != nil, let range = Range(match.range, in: text),
               Self.groupNext.isMatch(in: String(text[range.upperBound...])) { return false }
            let day = match.group(named: "day", in: text) ?? match.group(named: "first", in: text)
            return day.flatMap { Int($0) }.map { (1...31).contains($0) } ?? false
        }
    }

    /// Reads the day the note names and takes it out of the title. A day later than now is last year's:
    /// "Dec 3" written on Dec 1 means a year ago, never a day still to come. With its year written, a day still to
    /// come is no date at all.
    mutating func takeDate(now: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: now)
        // Month names are Gregorian months, so read them in that calendar whatever the phone uses.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        var found: Date?
        for match in datePhrases().reversed() {
            var range = match.range
            var writtenYear = match.group(named: "year", in: text).flatMap { Int($0) }
            if let year = writtenYear, !couldBeYear(year) || spaces.joined.contains(year) {
                // the number stays for the amount pass
                if !spaces.joined.contains(year) { maybeYears.insert(year) }
                range.length = match.range(withName: "year").location - range.location
                writtenYear = nil
            }
            dateNumbers += [match.group(named: "day", in: text), match.group(named: "first", in: text)]
                .compactMap { $0.flatMap { Int($0) } } + [writtenYear].compactMap { $0 }
            if found == nil,
               let monthName = (match.group(named: "m1", in: text) ?? match.group(named: "m2", in: text))?.lowercased(),
               let day = (match.group(named: "day", in: text) ?? match.group(named: "first", in: text)).flatMap({ Int($0) }),
               let month = Self.monthNumber(monthName) {
                var components = DateComponents(year: writtenYear ?? gregorian.component(.year, from: today), month: month, day: day)
                if writtenYear == nil, let date = gregorian.date(from: components), date > today { components.year? -= 1 }
                // a day the month does not have, such as Feb 30, is no date
                if let date = gregorian.date(from: components), gregorian.component(.day, from: date) == day, date <= today {
                    found = date
                }
            }
            blank(range, leaving: Self.dayGap)
        }
        if let match = Self.relativeDayPattern.firstMatch(in: text) {
            var date: Date?
            if match.group(named: "before", in: text) != nil {
                date = calendar.date(byAdding: .day, value: -2, to: today)
            } else if match.group(named: "yesterday", in: text) != nil {
                date = calendar.date(byAdding: .day, value: -1, to: today)
            } else if let name = match.group(named: "weekday", in: text)?.lowercased(),
                      let weekday = Self.weekdays.firstIndex(of: name) {
                // "on Friday" may be today; "last Friday" is before it
                let includesToday = match.group(named: "which", in: text)?.lowercased() == "on"
                let back = (calendar.component(.weekday, from: today) - (weekday + 1) + 7) % 7
                date = calendar.date(byAdding: .day, value: -(back == 0 && !includesToday ? 7 : back), to: today)
            }
            if found == nil { found = date }
            blank(match.range, leaving: Self.dayGap)
        }
        return found
    }

    /// Sets every "12/03/2026" apart, before any other number is read.
    mutating func setApartNumericDates() {
        numericDates.setApart(in: &text, locale: locale)
        dateNumbers += numericDates.dates.flatMap(\.numbers)
    }

    /// The day the note writes in numbers, taken out of the title. One it can't be, such as a day still to come, a day
    /// that could be either of two or two different days, stays in the title for the person to see.
    mutating func takeNumericDate(now: Date, calendar: Calendar) -> Date? {
        guard let day = numericDates.day(dayFirst: locale.writesDayFirst, calendar: calendar),
              day <= calendar.startOfDay(for: now), numericDates.dates.allSatisfy({ couldBeYear($0.year) }) else { return nil }
        numericDates.removeMarks(from: &text, leaving: Self.dayGap)
        return day
    }

    /// Takes "today" out of the title and says whether it was there. In a name it stays: "Today Cafe", "USA Today",
    /// "lunch at Today". With a capital it is the day only where a phrase begins, before a word without one. In the
    /// middle of one, it is the day only when the phrase ends there or a small word follows: "dinner today for two".
    mutating func takeToday() -> Bool {
        for match in QuickAddText.todayPattern.matches(in: text) {
            guard let range = Range(match.range, in: text) else { continue }
            let previous = String(text[..<range.lowerBound].reversed().drop { $0 == " " }.prefix { $0.isLetter }.reversed()).lowercased()
            let next = text[range.upperBound...].drop { $0 == " " }.prefix { $0.isLetter }
            let hasCapital = text[range].first?.isUppercase == true
            let isDay = previous.isEmpty
                ? !(hasCapital && next.first?.isUppercase == true)
                : !hasCapital && !["at", "from"].contains(previous) && (next.isEmpty || Self.fillerWords.contains(next.lowercased()))
            guard isDay else { continue }
            blank(match.range)
            return true
        }
        return false
    }

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    private static func monthNumber(_ name: String) -> Int? {
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        return months.firstIndex(of: String(name.prefix(3))).map { $0 + 1 }
    }

    // MARK: Totals worked out from the note

    private static let price = "(?:" + CurrencyDetector.signPattern + #"\s?)?\d+(?:[.,]\d{1,2})?"#
    /// The same with thousands or three decimals: "1,200", "1.500" dinars.
    private static let longPrice = "(?:" + CurrencyDetector.signPattern + #"\s?)?\d+(?:[.,'’]\d{3})*(?:[.,]\d{1,2})?"#
    /// "40 plus 20% tip", "60 + 10% service".
    private static let percentPattern = TextPattern(
        (#"(?<![\d.,])(?<a>PRICE)\s*(?:(?:\+|plus)\s*(?<pct>\d{1,2}(?:[.,]\d)?)\s*%\s*(?:tip|service|gratuity|tax|vat)?"#
            + #"|(?:and|with)\s+(?:a\s+)?(?<pct2>\d{1,2}(?:[.,]\d)?)\s*%\s*(?:tip|service|gratuity|tax|vat))(?![\p{L}])"#)
            .replacingOccurrences(of: "PRICE", with: price)
    )
    /// "60 + 15 tip", "tip 10 on 50", "10 tip on 50".
    private static let addedPatterns: [TextPattern] = [
        TextPattern(#"(?<![\d.,])(?<a>PRICE)\s*(?:\+|plus|and)\s*(?<b>PRICE)\s+(?:for\s+(?:the\s+)?)?(?:tip|service|gratuity|tax|delivery)(?![\p{L}])"#
            .replacingOccurrences(of: "PRICE", with: price)),
        TextPattern(#"(?<![\p{L}])(?:tip|service)\s+(?:of\s+)?(?<b>PRICE)\s+on\s+(?:a\s+|the\s+)?(?<a>PRICE)(?![\d.,])"#
            .replacingOccurrences(of: "PRICE", with: price)),
        TextPattern(#"(?<![\d.,])(?<b>PRICE)\s+(?:tip|service)\s+on\s+(?:a\s+|the\s+)?(?<a>PRICE)(?![\d.,])"#
            .replacingOccurrences(of: "PRICE", with: price))
    ]
    /// "6 coffees at 3.50 each", "4 tickets 25 each", and with a day between them, "6 coffees today at 3.50 each". Never
    /// the 60 of "dinner 60 dollars 20 each", which is a price.
    private static let countEachPattern = TextPattern(
        #"(?<![\d.,])(?<n>\d{1,2})\s+(?!(?:WORDS)(?![\p{L}'’-]))(?<item>\p{L}[\p{L}'’-]*)"#
            .replacingOccurrences(of: "WORDS", with: CurrencyDetector.wordAlternation)
            + #"(?<between>(?:¦¦|[\sMARKS]|(?<!\p{L})(?:today|heute|hoy)(?!\p{L}))+)"#
            .replacingOccurrences(of: "MARKS", with: NumericDates.anyMark)
            + #"(?:(?:at|@|for)\s+)?(?<a>PRICE)\s*(?:each|apiece|a\s+piece|ea)(?![\p{L}])"#
            .replacingOccurrences(of: "PRICE", with: longPrice)
    )
    /// After a price that is for one of them, or for one person.
    private static let eachAfter = TextPattern(
        #"^\s*(?:"# + CurrencyDetector.signPattern + #")?\s*(?:each|apiece|a\s+piece|ea|per\s+(?:person|head|piece)|a\s+head)(?![\p{L}])"#
    )
    /// Counted in `countEachPattern`, these are the people sharing the cost, not things that were bought.
    private static let peopleWords: Set<String> = ["people", "persons", "ppl", "pax"]
    /// "3.50 x 6", "6 x 3.50".
    private static let timesPatterns: [TextPattern] = [
        TextPattern(#"(?<![\d.,])(?<a>PRICE)\s*[x×*]\s*(?<n>\d{1,2})(?![\d.,]|\s*%)"#.replacingOccurrences(of: "PRICE", with: longPrice)),
        TextPattern(#"(?<![\d.,])(?<n>\d{1,2})\s*[x×*]\s*(?<a>PRICE)(?![\d.,])"#.replacingOccurrences(of: "PRICE", with: longPrice))
    ]
    /// A product that is still in the note when the amount is read, because it can't be worked out: "3.50 x 6" in yen.
    private static let timesLeft = TextPattern(#"\d\s*[x×*]\s*(?:"# + CurrencyDetector.signPattern + #"\s?)?\d"#)
    /// "2 x Rs 500", "500 INR x 2": a count and a price, not worked out here.
    private static let timesCurrencyPattern = TextPattern(
        #"(?<n1>\d+(?:[.,]\d+)?)\s*[x×*]\s*(?<c1>"# + CurrencyDetector.wordAlternation + #")\.?\s?(?:"# + CurrencyDetector.signPattern
            + #"\s?)?(?<a1>\d+(?:[.,'’]\d+)*)|(?<a2>\d+(?:[.,'’]\d+)*)\s?(?<c2>"# + CurrencyDetector.signPattern + "|"
            + CurrencyDetector.wordAlternation + #")\s*[x×*]\s*(?<n2>\d+)"#
    )
    private static let anyTimesPattern = TextPattern(#"(?<!\p{L})[x×*](?!\p{L})"#)
    private static let totalBefore = TextPattern(#"(?<!\p{L})total(?:\s+(?:is|was|of))?:?\s*$"#)
    private static let totalAfter = TextPattern(#"^\s*total(?!\s*\p{L})"#)
    private static let equalsBefore = TextPattern(#"=\s*$"#)
    private static let addedBetween = TextPattern(#"[+&]|(?<!\p{L})(?:and|plus)(?!\p{L})"#)
    /// The "k" of "5k" and the "000" of "5 000", after a number.
    private static let numberGoesOn = TextPattern(#"^(?:k(?!\p{L})|[ .,'’]?\d)"#)
    /// "150 a night", "40 per day".
    private static let perUnitPattern = TextPattern(
        #"(?<![\d.,])(?<a>PRICE)\s*(?:a|an|per|/|each)\s*(?<unit>night|day|week|month|hour)(?![\p{L}])"#
            .replacingOccurrences(of: "PRICE", with: price)
    )
    private static let percentSign = TextPattern(#"\d\s*%"#)

    /// Works out a total the note spells as a sum or a product. When a percentage or a price per night
    /// is written but cannot be worked out, the amount is left blank rather than guessed.
    mutating func takeArithmetic(defaultCode: String) -> FoundAmount? {
        guard !amountUnclear else { return nil }
        func money(_ written: String?) -> (minor: Int64, code: String?)? {
            guard let written else { return nil }
            let sign = written.prefix { !$0.isNumber }.trimmingCharacters(in: .whitespaces)
            let explicit = CurrencyDetector.code(forTokens: [sign.isEmpty ? nil : sign], defaultCode: defaultCode, own: ownCode)
            return minorUnits(written.droppingSign, code: explicit ?? defaultCode).map { ($0, explicit) }
        }
        func found(_ minor: Int64, _ code: String?, replacing range: NSRange, with replacement: String = "") -> FoundAmount? {
            guard minor > 0, minor <= MoneyParser.maximumMinorUnits, let swiftRange = Range(range, in: text) else { return nil }
            text.replaceSubrange(swiftRange, with: replacement.isEmpty ? Self.gap : " \(replacement) ")
            return FoundAmount(minorUnits: minor, explicitCode: code)
        }

        if let match = Self.timesCurrencyPattern.firstMatch(in: text) {
            if let (total, range) = writtenTotal(of: match, defaultCode: defaultCode) {
                return found(total.minorUnits, total.explicitCode, replacing: range)
            }
            amountUnsure = true
            return nil
        }
        if let match = Self.percentPattern.firstMatch(in: text), let base = money(match.group(named: "a", in: text)),
           let percent = MinorUnitParser.minorUnits(
               from: match.group(named: "pct", in: text) ?? match.group(named: "pct2", in: text) ?? "", fractionDigits: 1
           ) {
            // percent in tenths, so 12.5% is 125; the total is rounded half up to the minor unit
            let (scaled, overflow) = base.minor.multipliedReportingOverflow(by: 1000 + percent)
            guard !overflow else { amountUnsure = true; return nil }
            return found((scaled + 500) / 1000, base.code, replacing: match.range)
        }
        for pattern in Self.addedPatterns {
            guard let match = pattern.firstMatch(in: text), let first = money(match.group(named: "a", in: text)),
                  let second = money(match.group(named: "b", in: text)) else { continue }
            return found(first.minor + second.minor, first.code ?? second.code, replacing: match.range)
        }
        if let match = Self.countEachPattern.matches(in: text).first(where: countsItsItem),
           let count = match.group(named: "n", in: text).flatMap({ Int64($0) }), let each = money(match.group(named: "a", in: text)),
           !mayBeSharedTotal(match, each: each.minor, code: each.code ?? defaultCode) {
            let (total, overflow) = each.minor.multipliedReportingOverflow(by: count)
            if !overflow {
                let item = match.group(named: "item", in: text) ?? ""
                // "2 people 20 each, Sam paid" is the writer and Sam; "3 people" has someone the note doesn't name
                amountCountsPeople = Self.peopleWords.contains(item.lowercased()) && count == Int64(participants.count + 1)
                return found(total, each.code, replacing: match.range, with: item + (match.group(named: "between", in: text) ?? ""))
            }
        }
        for pattern in Self.timesPatterns {
            guard let match = pattern.firstMatch(in: text), let count = match.group(named: "n", in: text).flatMap({ Int64($0) }),
                  let each = money(match.group(named: "a", in: text)) else { continue }
            let (total, overflow) = each.minor.multipliedReportingOverflow(by: count)
            if !overflow { return found(total, each.code, replacing: match.range) }
        }
        if let match = Self.perUnitPattern.firstMatch(in: text), let each = money(match.group(named: "a", in: text)),
           let unit = match.group(named: "unit", in: text)?.lowercased() {
            // "2 nights" somewhere else in the note says how many
            let countPattern = TextPattern(#"(?<![\d.,])(?<n>\d{1,3})\s+"# + unit + #"s?(?![\p{L}])"#)
            guard let countMatch = countPattern.firstMatch(in: text), let count = countMatch.group(named: "n", in: text).flatMap({ Int64($0) }) else {
                amountUnsure = true
                return nil
            }
            let (total, overflow) = each.minor.multipliedReportingOverflow(by: count)
            guard !overflow else { amountUnsure = true; return nil }
            let later = max(match.range.location, countMatch.range.location) == match.range.location ? match.range : countMatch.range
            let earlier = later == match.range ? countMatch.range : match.range
            let result = found(total, each.code, replacing: later)
            blank(earlier)
            return result
        }
        // a percentage that is not a tip on a price cannot be placed: "dinner 60 with 18%"
        if Self.percentSign.isMatch(in: text) {
            amountUnsure = true
        }
        return nil
    }

    /// True for a match of `countEachPattern` that says how many of what, and not for the 4 of "table 4 lunch 20 each".
    /// Across a day, or after "on", it has to read as a count: "6 coffees today 3.50 each" and "spent on 4 tickets 25 each",
    /// but not "60 dinner today 20 each". One of something says nothing about how many pay for it: "1 pizza 12 each with Sam".
    private func countsItsItem(_ match: NSTextCheckingResult) -> Bool {
        guard let range = Range(match.range(withName: "n"), in: text), let number = Int(text[range]),
              !isTableOrYear(range), !isHour(range), number > 1 || participants.isEmpty,
              let item = match.group(named: "item", in: text)?.lowercased() else { return false }
        let hasDay = match.group(named: "between", in: text)?.contains { !$0.isWhitespace } == true
        return !hasDay && !isLabel(range) || Self.isCount(number, before: item) && !Self.notMoneyAfter.contains(item)
    }

    /// The 1000 of "2 x Rs 500 = Rs 1000": a price elsewhere in the note that is the count times the price, or that the
    /// note calls the total. Not the second price of "2 x Rs 500 and Rs 1000 taxi", nor the 10 of "10 nights 2 x CAD 5".
    private func writtenTotal(of match: NSTextCheckingResult, defaultCode: String) -> (total: FoundAmount, range: NSRange)? {
        func group(_ name: String) -> String? {
            match.group(named: name + "1", in: text) ?? match.group(named: name + "2", in: text)
        }
        let code = CurrencyDetector.code(forTokens: [group("c")], defaultCode: defaultCode, own: ownCode) ?? defaultCode
        // "2 x Rs 5k" and "2 x Rs 5 000" say more than the number read here
        guard let times = Range(match.range, in: text), !Self.numberGoesOn.isMatch(in: String(text[times.upperBound...])),
            let count = group("n").flatMap({ Int64($0) }), let price = group("a").flatMap({ minorUnits($0, code: code) }) else { return nil }
        let (product, overflow) = price.multipliedReportingOverflow(by: count)
        let isOnlyOne = Self.anyTimesPattern.matches(in: text).count == 1
        for other in Self.amountPattern.matches(in: text) where NSIntersectionRange(other.range, match.range).length == 0 {
            guard let whole = Range(other.range, in: text), let number = Range(other.range(withName: "num"), in: text),
                !Self.numberGoesOn.isMatch(in: String(text[number.upperBound...])), let minor = minorUnits(String(text[number]), code: code)
            else { continue }
            let written = CurrencyDetector.code(
                forTokens: ["sym", "pre", "word"].map { other.group(named: $0, in: text) }, defaultCode: defaultCode, own: ownCode
            )
            guard (written ?? code) == code, minor > price, written != nil || mayBePrice(number) && !isLabel(number) else { continue }
            let before = String(text[..<whole.lowerBound])
            let between = whole.lowerBound < times.lowerBound ? text[whole.upperBound..<times.lowerBound] : text[times.upperBound..<whole.lowerBound]
            let isProduct = !overflow && minor == product && isOnlyOne && !Self.addedBetween.isMatch(in: String(between))
                && (written != nil || Self.equalsBefore.isMatch(in: before) || Int(text[number]).map { $0 >= 100 } == true)
            if isProduct || Self.totalBefore.isMatch(in: before) {
                return (FoundAmount(minorUnits: minor, explicitCode: code), other.range)
            }
        }
        return nil
    }

    /// "table 4 Rs 500", "NYE 2026 CAD $500": the currency is the next number's, so a gap goes before it.
    private mutating func setApartNumbersWithoutCurrency() {
        for match in Self.numberThenPrice.matches(in: text).reversed() {
            guard let range = Range(match.range(withName: "num"), in: text), isLabel(range) else { continue }
            text.insert(contentsOf: Self.gap, at: range.upperBound)
        }
    }

    /// True for the number of a table, a year, an hour or a day, which has no currency.
    private func isLabel(_ range: Range<String.Index>) -> Bool {
        isTableOrYear(range) || isHour(range) || word(before: range) == "on" && Int(text[range]).map((1...31).contains) == true
    }

    private func isTableOrYear(_ range: Range<String.Index>) -> Bool {
        guard let number = Int(text[range]) else { return false }
        return Self.notMoneyBefore.contains(word(before: range))
            || ((year - 1)...(year + 1)).contains(number) && !spaces.joined.contains(number)
    }

    /// The 7 of "at 7 dinner 20 each".
    private func isHour(_ range: Range<String.Index>) -> Bool {
        word(before: range) == "at" && Int(text[range]).map((1...12).contains) == true
    }

    private func word(before range: Range<String.Index>) -> String {
        String(text[..<range.lowerBound].reversed().drop { $0 == " " }.prefix { $0.isLetter }.reversed()).lowercased()
    }

    /// Two numbers with one currency between them, as in "taxi 5 USD 45". Not "20 euros 45", because "euros" only
    /// ever comes after its number.
    private static let currencyBetween = TextPattern(
        #"(?<![\p{L}\d.,:/#-])(?<first>\d+(?:[.,'’]\d+)*k?)\s?(?<currency>"# + CurrencyDetector.signPattern
            + #"|(?!(?:dollars?|bucks?|euros|pounds?|quid|sterling)(?!\p{L}))(?:"# + CurrencyDetector.wordAlternation
            + #")\.?)\s?(?<second>\d+(?:[.,'’]\d+)*k?)"#
    )
    /// The same with a code and a sign between them: "5 CAD $45" may be two prices, or a count and one.
    private static let codeAndSignBetween = TextPattern(
        #"(?<![\p{L}\d.,:/#-])(?<first>\d+(?:[.,'’]\d+)*k?)\s?(?!(?:dollars?|bucks?|euros|pounds?|quid|sterling)(?!\p{L}))(?:"#
            + CurrencyDetector.wordAlternation + #")\.?\s?"# + CurrencyDetector.signPattern + #"\s?\d"#
    )
    /// Signs that are only ever written before their number.
    private static let signBefore = TextPattern(#"^(?:[£￡₹]|\p{L}+\x20?\$)$"#)
    /// "552.27" and "1,200" are prices and no count. "12.30" may be a time.
    private static let surePrice = TextPattern(
        #"^(?!(?:[01]?\d|2[0-3])[.,][0-5]\d$)\d+(?:[.,'’]\d{3})*[.,]\d{2}$|^\d{1,3}(?:[.,'’]\d{3})+$"#
    )
    private static let currencyAtEnd = TextPattern(
        "(?:" + CurrencyDetector.signPattern + #"|(?<!\p{L})(?:"# + CurrencyDetector.wordAlternation + #")\.?)\s?$"#
    )
    private static let currencyAtStart = TextPattern(
        #"^\s?(?:"# + CurrencyDetector.signPattern + "|(?:" + CurrencyDetector.wordAlternation + #")(?!\p{L}))"#
    )

    /// "05.12", and "12.03." or "14.32" where the number before is surely a price: a day or a time with a dot.
    private static let dottedDay = TextPattern(#"^0\d\.\d{2}(?!\d)"#)
    private static let dottedDayOrTime = TextPattern(
        #"^(?:(?:0?[1-9]|[12]\d|3[01])\.(?:0?[1-9]|1[0-2])\.(?!\d{3})|(?:[01]?\d|2[0-3])\.[0-5]\d(?!\d|[.,]\d))"#
    )
    private static let hasCents = TextPattern(#"[.,]\d{2}$"#)
    /// A price with its currency after it, right before a number: "12 EUR 3 beers".
    private static let priceAtEnd = TextPattern(
        #"\d\s?(?:"# + CurrencyDetector.signPattern + "|(?:" + CurrencyDetector.wordAlternation + #")(?!\p{L})\.?)[\s¦]*$"#
    )
    /// What is counted, where the word doesn't end in "s".
    private static let countedWords: Set<String> = [
        "tix", "children", "stück", "stk", "artikel", "karten", "flaschen", "nächte", "tage", "personen",
        "biljetter", "nätter", "dagar", "personer"
    ]
    private static let chargeWords: Set<String> = ["plus", "tips", "fees", "taxes", "extras"]

    /// True for the 3 of "3 beers" and the 1 of "1 bottle", which count something.
    private static func isCount(_ number: Int, before word: String) -> Bool {
        guard !word.isEmpty, !fillerWords.contains(word), !chargeWords.contains(word), !CurrencyDetector.isWord(word) else {
            return false
        }
        return number == 1 || number < 100 && (word.hasSuffix("s") || countedWords.contains(word))
    }

    private func isCount(_ number: Range<String.Index>) -> Bool {
        let word = text[number.upperBound...].drop { $0 == " " }.prefix { $0.isLetter }.lowercased()
        return Int(text[number]).map { Self.isCount($0, before: word) } == true
    }

    /// True for a day or a time with a dot after a price: "249,00 SEK 14.32", "45 EUR 03.12". Not the 12.50 of
    /// "tickets 3 EUR 12.50", where 3 may be how many.
    private func isDayOrTime(_ second: Range<String.Index>, after first: Range<String.Index>) -> Bool {
        let written = String(text[second.lowerBound...].prefix(12))
        if Self.dottedDay.isMatch(in: written) { return true }
        let price = String(text[first]), whole = Int(price)
        let word = String(text[..<first.lowerBound].reversed().drop { $0 == " " }.prefix { $0.isLetter }.reversed()).lowercased()
        let isPrice = whole.map { $0 >= 100 && !couldBeYear($0) && !Self.maybeMoneyBefore.contains(word) }
            ?? Self.surePrice.isMatch(in: price)
        // "12.50" may be a time as well, but then the "12.03." after it is still a day
        let isDay = written.dropFirst(text[second].count).first == "."
        return (isPrice || isDay && Self.hasCents.isMatch(in: price)) && Self.dottedDayOrTime.isMatch(in: written)
    }

    /// True when a sign right after a number doesn't say which is the price: "deposit 3€ 84.20".
    private func isLargerPrice(_ second: Range<String.Index>, than first: Range<String.Index>) -> Bool {
        guard let one = minorUnits(String(text[first]), code: ownCode), let other = minorUnits(String(text[second]), code: ownCode) else {
            return false
        }
        return other > one && Int(text[second]).map(couldBeYear) != true
    }

    /// A currency between two numbers belongs to the one it touches: "5USD 45", "5 USD45". Touching both or neither, it
    /// could be either's, so the amount is unclear, unless one of them can't have it: "table 4 € 20", "12 EUR 3 beers".
    private mutating func placeCurrenciesBetweenNumbers() {
        for match in Self.currencyBetween.matches(in: text).reversed() {
            guard let first = Range(match.range(withName: "first"), in: text), let second = Range(match.range(withName: "second"), in: text),
                  let currency = Range(match.range(withName: "currency"), in: text),
                  // "$45 CAD 60": the first number has a currency of its own
                  !Self.currencyAtEnd.isMatch(in: String(text[..<first.lowerBound].suffix(12))) else { continue }
            let touchesFirst = currency.lowerBound == first.upperBound, touchesSecond = currency.upperBound == second.lowerBound
            let isFirstSure = Self.surePrice.isMatch(in: String(text[first])) || Int(text[first]).map(spaces.joined.contains) == true
            let isSign = text[currency].unicodeScalars.contains { $0.properties.generalCategory == .currencySymbol }
            // a sign that doesn't touch only the first number may be the second's: "train 508 £ 12.50". Then only a price
            // with cents has a time after it, and only a larger number has a count after it: "dinner 60 £ 2 pizzas"
            let isAfterFirst = !isSign || touchesFirst && !touchesSecond
            let isTime = (isAfterFirst || Self.hasCents.isMatch(in: String(text[first]))) && isDayOrTime(second, after: first)
            let mayBeSecond = !isAfterFirst && isCount(second) && !isLargerPrice(first, than: second)
            let isSecondPrice = (mayBePrice(second) || mayBeSecond) && !isTime
            if touchesSecond && !touchesFirst || isLabel(first)
                || !touchesFirst && !touchesSecond && Self.signBefore.isMatch(in: String(text[currency]))
                && mayBePrice(second, evenAYear: true) && !isTime && !Self.dottedDay.isMatch(in: String(text[second.lowerBound...].prefix(12))) {
                text.insert(contentsOf: Self.gap, at: first.upperBound)
            } else if !isSecondPrice || isFirstSure && Int(text[second]) != nil
                || touchesFirst && !touchesSecond && !(isSign && isLargerPrice(second, than: first)) {
                text.insert(contentsOf: Self.gap, at: currency.upperBound)
            } else {
                amountUnclear = true
            }
        }
        for match in Self.codeAndSignBetween.matches(in: text) {
            // the first number of "$5 CAD $45" has a currency of its own
            guard let first = Range(match.range(withName: "first"), in: text),
                  !Self.currencyAtEnd.isMatch(in: String(text[..<first.lowerBound].suffix(12))) else { continue }
            amountUnclear = true
            hasTwoCurrencies = true
        }
    }

    /// False for a number that has a currency after it, or that is a count, a time, a percentage or a year.
    private func mayBePrice(_ number: Range<String.Index>, evenAYear: Bool = false) -> Bool {
        let after = text[number.upperBound...]
        let next = after.drop { $0 == " " }
        if after.first?.isLetter == true || after.first.map({ ":/".contains($0) }) == true || next.first == "%" { return false }
        // "7-Eleven", but not "500.00-UPI"
        if after.first == "-", after.dropFirst().first?.isLetter == true, Int(text[number]).map({ $0 < 100 }) == true { return false }
        let word = next.prefix { $0.isLetter }.lowercased()
        if Self.notMoneyAfter.contains(word) || Self.currencyAtStart.isMatch(in: String(after)) { return false }
        if isCount(number) { return false }
        return evenAYear || !(Int(text[number]).map { ((year - 1)...(year + 1)).contains($0) && !spaces.joined.contains($0) } ?? false)
    }

    /// True for the 60 of "60 dinner 20 each", which may be the total of three shares and not sixty dinners. A number
    /// up to 12 is only one when it makes a share for everyone named, so "6 coffee 3 each" is six coffees. "Boxes 15 at 5
    /// each" and "boxes 15 for 5 each" say how many.
    private func mayBeSharedTotal(_ match: NSTextCheckingResult, each: Int64, code: String) -> Bool {
        guard let written = match.group(named: "n", in: text), let number = Int(written), let whole = minorUnits(written, code: code),
              let item = match.group(named: "item", in: text)?.lowercased(), !Self.isCount(number, before: item),
              !Self.notMoneyAfter.contains(item), !["at", "for"].contains(item), each > 0, whole > each else { return false }
        return number > 12 || !participants.isEmpty && whole == each * Int64(participants.count + 1)
    }

    /// True when a price each may be for each of the things counted before it or for each person, and the two differ:
    /// "6 coffees with Sam at 7 each". For "2 pizzas with Sam 20 each" they are the same, and the 60 of "60 dinner
    /// $20 each with Sam and Priya" is what the three pay together.
    private func mayBeForEachThing(_ price: NSRange, each: Int64, code: String) -> Bool {
        guard let start = Range(price, in: text)?.lowerBound else { return false }
        let before = String(text[..<start])
        guard let match = Self.countBeforePrice.firstMatch(in: before), let range = Range(match.range(withName: "n"), in: text),
              let number = Int(text[range]), number > 1, number != participants.count + 1, !isTableOrYear(range),
              let words = match.group(named: "words", in: before)?.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init),
              let first = words.first, !Self.notMoneyAfter.contains(first) else { return false }
        if words.contains(where: { Self.isCount(min(number, 99), before: $0) }) { return true }
        let isShared = number > 12 && minorUnits(String(number), code: code) == each * Int64(participants.count + 1)
        // "6 coffee with Sam at $7 each", but not "3 course dinner 20 each with Sam"
        let named = words.filter { !Self.fillerWords.contains($0) && !["today", "heute", "hoy"].contains($0) }
        return !isShared && !isHour(range) && !Self.fillerWords.contains(first) && named.count == 1
    }

    /// True when a total is a whole number of shares, give or take a minor unit for each: the 25 of "pizza 25, 8.33 each".
    /// Many small shares come close to any total, and the 8 of "gum 8, 0.99 each" may be how many, so those have to be exact.
    private static func isShares(_ total: Int64, whole: Int, of share: Int64) -> Bool {
        if total % share == 0 { return true }
        let count = (total + share / 2) / share
        return count >= 2 && count <= share / 10 && count != Int64(whole) && abs(total - count * share) <= count
    }

    /// True for the 25 of "pizza 25 total, 9 each". Not where it may be how many: "coffees 25 total", "pizza 3 each, 8 total".
    private func isCalledTotal(_ place: Range<String.Index>, whole: Int, _ minor: Int64, pricesEach: [Int64?]) -> Bool {
        guard whole > 12, !pricesEach.isEmpty, Self.totalAfter.isMatch(in: String(text[place.upperBound...])),
              pricesEach.allSatisfy({ $0.map { $0 <= minor / 2 } == true }) else { return false }
        let words = text[..<place.lowerBound].lowercased().split { !$0.isLetter }
        return !words.contains { Self.isCount(min(whole, 99), before: String($0)) }
    }

    /// False for a number that may be how many there are, beside a price for each: "6 iced coffees at 3.50 each", "coffees
    /// 3.50 each, 6 cups". The 60 of "dinner 60, 20 each" and "60 dinner, 20 each with Sam and Priya" is the total.
    private func mayBeTotal(
        _ minor: Int64, whole: Int?, isCounted: Bool, isBeforeWord: Bool, range: NSRange, pricesEach: [Int64?]
    ) -> Bool {
        guard let whole, let place = Range(range, in: text) else { return true }
        let before = String(text[..<place.lowerBound])
        if Self.eachAfter.isMatch(in: String(text[place.upperBound...])) || Self.totalBefore.isMatch(in: before)
            || Self.equalsBefore.isMatch(in: before) { return true }
        let prices = pricesEach.compactMap { $0 }.filter { $0 > 0 }
        if isCalledTotal(place, whole: whole, minor, pricesEach: pricesEach) { return true }
        let isShared = !participants.isEmpty && prices.contains { minor == $0 * Int64(participants.count + 1) }
        if isCounted { return whole >= 100 && isShared }
        return whole >= 100 || (isBeforeWord ? whole > 12 && isShared : prices.contains { Self.isShares(minor, whole: whole, of: $0) })
    }

    mutating func takeAmount(defaultCode: String) -> FoundAmount? {
        guard !amountUnsure, !amountUnclear else { return nil }
        setApartNumbersWithoutCurrency()
        placeCurrenciesBetweenNumbers()
        guard !amountUnclear else { return nil }
        struct Candidate {
            var range: NSRange
            var found: FoundAmount
            /// Before it or in a word. A sign after a number is no more than its currency: "dinner 60 tip 5€".
            var hasCurrency: Bool
            var hasSignAfter: Bool
            /// True when it could be the year of the expense.
            var isPastYear: Bool
            /// True for the 4 of "4 tickets", which could be how many there are.
            var mayBeCount: Bool
            /// True for the 25 of "Dec 9 25", which could be its year.
            var mayBeShortYear: Bool
            /// The number when it is whole and has no currency.
            var whole: Int?
            /// True for the 6 of "6 iced coffees" and "6 cups at 3.50", which is how many there are beside a price each.
            var isCounted: Bool
            var isBeforeWord: Bool
            /// True beside the "x" of "3.50 x 6".
            var isInProduct: Bool
        }
        // what "3.50 each" gives, or nil for a price that can't be read
        var pricesEach: [Int64?] = []
        let hasProductLeft = Self.timesLeft.isMatch(in: text)
        var candidates: [Candidate] = []
        var fallbacks: [Candidate] = []
        // numbers without a currency that can't be read: "1.000" in dollars, and "12.50" in yen
        var hasUnclearPoint = false, hasUnread = false
        let hasThreeDecimals = MinorUnitParser.fractionDigits(for: defaultCode) == 3
        for match in (hasThreeDecimals ? Self.threeDecimalAmountPattern : Self.amountPattern).matches(in: text) {
            guard let whole = Range(match.range, in: text) else { continue }
            let following = text[whole.upperBound...].drop { $0 == " " }
            let nextWord = String(following.prefix { $0.isLetter }).lowercased()
            let currencyWord = match.group(named: "word", in: text)?.lowercased()
            if Self.notMoneyAfter.contains(nextWord), currencyWord == nil { continue }
            // "2 pounds of beef" is a weight
            if let currencyWord, currencyWord.hasPrefix("pound"), nextWord == "of" { continue }
            let preceding = text[..<whole.lowerBound].reversed().drop { $0 == " " }
            let previousWord = String(preceding.prefix { $0.isLetter }.reversed()).lowercased()
            let isAfterMonth = Self.months.contains(String(preceding.drop { $0 == "." }.prefix { $0.isLetter }.reversed()).lowercased())
            let hasSignBefore = match.group(named: "sym", in: text) != nil || match.group(named: "pre", in: text) != nil
            // "25 000 €", but not the 4 of "table 4 € 20"
            let rest = String(text[whole.upperBound...])
            let signAfter = Self.signNext.firstMatch(in: rest)
            let hasMarker = hasSignBefore || currencyWord != nil || signAfter != nil
            // letters stuck to a number make it a measure or a code, unless they name a currency: "5kg", "7-Eleven"
            let after = text[whole.upperBound...]
            // "1200円" is yen
            let isYen = !hasMarker && (after.first == "円" || after.first == "元")
            let isGlued = !hasMarker && !isYen && (after.first?.isLetter == true
                || after.first == "-" && after.dropFirst().first?.isLetter == true
                || text[..<whole.lowerBound].last == "-")
            let isThousands = match.group(named: "k", in: text) != nil
            // a whole number with nothing attached, which is how a day, an hour, a count or a year is written.
            // Only this year and the ones beside it count as a year: "rent 2000" is a price.
            let bare = hasMarker || isThousands ? nil : match.group(named: "num", in: text).flatMap { Int($0) }
            let isClockOrDay = nextWord.isEmpty && bare.map { value in
                (previousWord == "at" && (1...12).contains(value)) || (previousWord == "on" && (1...31).contains(value))
            } == true
            // "pizza for 6" is how many it fed
            let isCount = previousWord == "for" && bare.map { (1...12).contains($0) } == true
                && (nextWord.isEmpty || Self.fillerWords.contains(nextWord))
            // Right after a month, any year an expense could be from does: "rent 900 for December 2024".
            let isYear = bare.map {
                !spaces.joined.contains($0) && (((year - 1)...(year + 1)).contains($0) || (isAfterMonth && couldBeYear($0)))
            } == true
            // "5k race" is a distance. An amount in thousands ends the phrase or meets a small word, as in "2k for rent".
            let isOwed = debt?.amountText == match.group(0, in: text)
            let isDistance = isThousands && !hasMarker && !isOwed && !nextWord.isEmpty && !Self.fillerWords.contains(nextWord)
            let mayBeCount = bare.map { Self.isCount($0, before: nextWord) } == true
            // the 12 of "3€ 12 beers", and the day of "2,00 € 03.12."
            let isAfterPrice = !hasMarker && Self.priceAtEnd.isMatch(in: String(text[..<whole.lowerBound].suffix(24)))
                && (mayBeCount || Self.dottedDay.isMatch(in: String(text[whole.lowerBound...].prefix(12))))
            // the words right after it: "iced coffees at"
            let phrase = following.prefix { $0.isLetter || $0 == " " }.lowercased().split(separator: " ").map(String.init)
            let isCounted = bare.map { number in
                number < 100 && phrase.last == "at" || number < 1000 && phrase.contains { Self.isCount(min(number, 99), before: $0) }
            } == true
            let timesSigns: [Character?] = ["×", "*"]
            let isInProduct = hasProductLeft
                && (previousWord == "x" || timesSigns.contains(preceding.first) || timesSigns.contains(following.first))
            let isUnlikely = (Self.notMoneyBefore.contains(previousWord) && !hasMarker) || isGlued
                || isClockOrDay || isCount || isYear || isDistance || isAfterPrice

            // a code with a number after it may be that number's: "$45 CAD 60"
            let wordIsNext = hasSignBefore && following.first?.isNumber == true
            let explicit = CurrencyDetector.code(
                forTokens: [
                    match.group(named: "sym", in: text), match.group(named: "pre", in: text),
                    wordIsNext ? nil : match.group(named: "word", in: text), signAfter?.group(named: "sign", in: rest)
                ],
                defaultCode: defaultCode, own: ownCode
            ) ?? (isYen ? (after.first == "円" ? "JPY" : "CNY") : nil)
            let code = explicit ?? defaultCode
            guard let numberText = match.group(named: "num", in: text) else { continue }
            if Self.eachAfter.isMatch(in: rest) { pricesEach.append(minorUnits(numberText, code: code)) }
            guard var minor = minorUnits(numberText, code: code) else {
                guard !isUnlikely else { continue }
                // "12.500" dinars where "." groups thousands is twelve and a half or twelve thousand, and so is "$12.500"
                if hasMarker || isYen || MinorUnitParser.fractionDigits(for: code) == 3 {
                    amountUnclear = true
                } else if MinorUnitParser.hasUnclearPoint(numberText, currencyCode: code) {
                    hasUnclearPoint = true
                } else {
                    hasUnread = true
                }
                continue
            }
            guard minor > 0 else { continue }
            if isThousands {
                let (scaled, overflow) = minor.multipliedReportingOverflow(by: 1000)
                guard !overflow else { continue }
                minor = scaled
            }
            var range = match.range
            if let signAfter { range.length += signAfter.range.length }
            let candidate = Candidate(
                range: range,
                found: FoundAmount(minorUnits: minor, explicitCode: explicit),
                hasCurrency: explicit != nil && (hasSignBefore || currencyWord != nil || isYen),
                hasSignAfter: signAfter != nil,
                isPastYear: bare.map(couldBeYear) == true,
                mayBeCount: mayBeCount,
                mayBeShortYear: preceding.first == "\u{00A6}" && bare.map { $0 < 100 && couldBeYear(year - year % 100 + $0) } == true,
                whole: bare, isCounted: isCounted, isBeforeWord: !nextWord.isEmpty && !Self.fillerWords.contains(nextWord),
                isInProduct: isInProduct
            )
            if isUnlikely {
                unlikelyAmounts.insert(minor)
            } else if (Self.maybeMoneyBefore.contains(previousWord) && !hasMarker) || bare.map(maybeYears.contains) == true {
                fallbacks.append(candidate)
            } else {
                candidates.append(candidate)
            }
        }
        // a price written with its currency is still the one that counts
        if hasUnclearPoint && !candidates.contains(where: \.hasCurrency)
            || candidates.isEmpty && fallbacks.isEmpty && (hasUnread || hasProductLeft) {
            amountUnclear = true
        }
        // "flight 511 4 tickets": the 4 is no price, and 511 may be the flight, the fare or the price of one ticket
        if !fallbacks.isEmpty, !candidates.isEmpty, candidates.allSatisfy(\.mayBeCount) { amountUnclear = true }
        guard !amountUnclear else { return nil }
        if candidates.isEmpty { candidates = fallbacks } else { fallbacks.forEach { unlikelyAmounts.insert($0.found.minorUnits) } }
        // A number written with its currency wins. Then the largest of the rest, because a count or a
        // detail is usually smaller than the bill. A number that reads as a day, an hour, a count, a year
        // or a distance is never the price: the amount stays blank rather than wrong.
        // a sign after a number marks it only beside another marked price: "dinner 60€ tip $5"
        let marked = candidates.contains(where: \.hasCurrency) ? candidates.filter { $0.hasCurrency || $0.hasSignAfter } : []
        // the 2024 of "hotel 2024 CAD $45"
        if !marked.isEmpty || candidates.contains(where: \.hasSignAfter) {
            candidates.filter { $0.isPastYear && !$0.hasCurrency && !$0.hasSignAfter }.forEach { unlikelyAmounts.insert($0.found.minorUnits) }
        }
        let pool = marked.isEmpty ? candidates : marked
        guard let chosen = pool.max(by: { $0.found.minorUnits < $1.found.minorUnits }) else { return nil }
        // "8 beers 2€", "12€ on Dec 9 25", "rent 2020 deposit 300$": the larger number may be how many, or a year. This
        // year and the ones beside it are already out.
        if chosen.mayBeCount || chosen.mayBeShortYear || chosen.isPastYear, !chosen.hasCurrency, !chosen.hasSignAfter,
           pool.contains(where: \.hasSignAfter) {
            amountUnclear = true
            return nil
        }
        if chosen.isInProduct || (hasProductLeft || !pricesEach.isEmpty) && !mayBeTotal(
            chosen.found.minorUnits, whole: chosen.whole, isCounted: chosen.isCounted, isBeforeWord: chosen.isBeforeWord,
            range: chosen.range, pricesEach: pricesEach
        ) {
            amountUnsure = true
            return nil
        }
        var found = chosen.found
        var priceRange = chosen.range
        let rest = Range(chosen.range, in: text).map { String(text[$0.upperBound...]) } ?? ""
        if let phrase = Self.perPersonPattern.firstMatch(in: rest) {
            // The writer and everyone named pay this much. With nobody named the head count is not
            // known, so the amount stays blank and the price stays in the title for the person to see. So it does
            // when it may be the price of each thing, or when "EA" may be the games company.
            let each = phrase.group(named: "each", in: rest)
            guard !participants.isEmpty, each != "EA",
                  each == nil || !mayBeForEachThing(chosen.range, each: found.minorUnits, code: found.explicitCode ?? defaultCode)
            else {
                amountUnsure = true
                return nil
            }
            priceRange.length += phrase.range.length
            let (total, overflow) = found.minorUnits.multipliedReportingOverflow(by: Int64(participants.count + 1))
            guard !overflow, total <= MoneyParser.maximumMinorUnits else { return nil }
            found.minorUnits = total
            amountCountsPeople = true
        }
        blank(priceRange)
        return found
    }

    // MARK: Title

    private static let fillerWords: Set<String> = [
        "for", "on", "at", "to", "of", "and", "with", "the", "a", "an", "i", "we", "my", "our", "it",
        "this", "that", "add", "log", "new", "expense", "paid", "spent", "just", "split", "shared",
        "each", "equally", "evenly", "total", "bill", "tab", "in", "by", "is", "was", "also", "me"
    ]

    func title() -> String {
        let pieces = text.components(separatedBy: "\u{00A6}")
            .map { Self.trimmedEdges($0, keepingSigns: amountUnclear) }
            .filter { !$0.isEmpty }
        var words = pieces.joined(separator: " ").split(separator: " ").map(String.init)
        func isFiller(_ word: String) -> Bool {
            let folded = word.folded.trimmingCharacters(in: .punctuationCharacters)
            // "20 each" left unworked stays whole, so the person sees why the amount is blank
            return Self.fillerWords.contains(folded) && !(amountUnsure && folded == "each")
        }
        while let first = words.first, isFiller(first) { words.removeFirst() }
        while let last = words.last, isFiller(last) { words.removeLast() }
        let title = words.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return numericDates.putBack(in: title).sentenceCased
    }

    /// Drops spaces, punctuation and symbols from both ends, keeping whole emoji. A currency sign stays with
    /// `keepingSigns`, so the person sees why the amount is blank.
    private static func trimmedEdges(_ piece: String, keepingSigns: Bool) -> String {
        func isEdge(_ character: Character) -> Bool {
            if keepingSigns, CurrencySign.isSign(character) { return false }
            let isEmoji = !character.isASCII && character.unicodeScalars.first?.properties.isEmoji == true
            return character.isWhitespace || character.isPunctuation || (character.isSymbol && !isEmoji)
        }
        var trimmed = Substring(piece)
        while let first = trimmed.first, isEdge(first) { trimmed.removeFirst() }
        while let last = trimmed.last, isEdge(last) { trimmed.removeLast() }
        return String(trimmed)
    }

    // MARK: Helpers

    private mutating func blank(_ range: NSRange, leaving gap: String = Self.gap) {
        guard let swiftRange = Range(range, in: text) else { return }
        text.replaceSubrange(swiftRange, with: gap)
    }
}

/// Rewrites "12 dollars and 50 cents" to "12.50 dollars" and "50 cents" to "0.50", so the amount pass reads one price.
private enum CentPhrases {
    private static let withWhole = TextPattern(
        #"(?<![\p{L}\d.,])(\d+)\s*(dollars?|bucks?|euros?|pounds?|quid|rupees?)\s+(?:and\s+)?(\d{1,2})\s*(?:cents?|pence|paise)(?![\p{L}])"#
    )
    private static let alone = TextPattern(#"(?<![\p{L}\d.,$€£¥₹])(\d+)\s*(cents?|pence|paise)(?![\p{L}])"#)
    /// The 17 of "25 dollars 17 March", but not of "25 dollars 17 March 16", nor the 20 of "2 pounds 20 April paid".
    private static let dayOfMonth = #"(?:0[1-9]|[12]\d|3[01])(?:(?:st|nd|rd|th)(?!\p{L})|\s+(?:of\s+)?(?:"# + Pass.monthNames
        + #")(?!\p{L}|\s+(?:paid|covered|treated|owes?)(?!\p{L}))"# + Pass.noDayNext + ")"
    /// "3 pounds 50", "2 dollars 40": the pence or cents follow without their word.
    private static let wholeThenCents = TextPattern(
        #"(?<![\p{L}\d.,])(\d+)\s*(dollars?|bucks?|euros?|pounds?|quid)\s+(?:and\s+)?(?!"# + dayOfMonth
            + #")(\d{2})(?![\d.,%]|[:/]\d|\s*(?:cents?|pence|paise|people|persons?|pax|items?|days?|nights?|hours?|each|x)(?![\p{L}]))"#
    )
    /// "80p" is 80 pence.
    private static let gluedPence = TextPattern(#"(?<![\p{L}\d.,$€£¥₹])(\d{1,2})p(?![\p{L}\d])"#)

    static func normalized(_ text: String) -> String {
        var result = text
        replace(wholeThenCents, in: &result) { match, text in
            guard let whole = match.group(1, in: text), let unit = match.group(2, in: text), let cents = match.group(3, in: text) else {
                return nil
            }
            return "\(whole).\(cents) \(unit)"
        }
        replace(gluedPence, in: &result) { match, text in
            guard let count = match.group(1, in: text).flatMap({ Int($0) }) else { return nil }
            return "0.\(twoDigits(count)) pounds"
        }
        replace(withWhole, in: &result) { match, text in
            guard let whole = match.group(1, in: text), let unit = match.group(2, in: text),
                  let cents = match.group(3, in: text).flatMap({ Int($0) }) else { return nil }
            return "\(whole).\(twoDigits(cents)) \(unit)"
        }
        replace(alone, in: &result) { match, text in
            guard let count = match.group(1, in: text).flatMap({ Int($0) }), let unit = match.group(2, in: text)?.lowercased() else {
                return nil
            }
            let word = unit == "pence" ? " pounds" : unit == "paise" ? " rupees" : ""
            return "\(count / 100).\(twoDigits(count % 100))\(word)"
        }
        return result
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : String(value)
    }

    private static func replace(
        _ pattern: TextPattern, in text: inout String, with make: (NSTextCheckingResult, String) -> String?
    ) {
        for match in pattern.matches(in: text).reversed() {
            guard let range = Range(match.range, in: text), let replacement = make(match, text) else { continue }
            text.replaceSubrange(range, with: replacement)
        }
    }
}

/// Joins thousands written with spaces into one number. A no-break space always groups thousands. A plain space
/// does beside a currency, "Rs 2 500", before decimals, after a word for paying, and when the person's locale
/// groups with spaces. "tickets 2 500" may as well be a count and a price, so it stays apart and is unclear.
enum ThousandsSpacing {
    /// What the spaces in a note's numbers were.
    struct Found {
        /// A space in the price could be between two numbers, as in "tickets 2 500".
        var isUnclear = false
        /// The first of those two could be a day: "rent Dec 1 200".
        var hasUnclearDay = false
        /// The numbers written with spaces, which are never a year.
        var joined: Set<Int> = []
    }

    private enum Reading {
        case whole, apart, unclear
        /// A day or a table, and then a number with thousands of its own: "Dec 3 12 500 €".
        case wholeAfterFirst
        /// `unclear`, and the first group could be a day.
        case unclearDay
    }

    private static let noBreak = TextPattern(#"(?<![\d.,])\d{1,3}(?:[\x{00A0}\x{202F}]\d{3})+(?!\d)"#)
    private static let anySpaced = TextPattern(#"\d \d{3}(?!\d)"#)
    private static let threes = #"[1-9]\d{0,2}(?: \d{3})+"#
    /// "1 25 000" is a lakh and a quarter.
    private static let lakhs = #"[1-9]\d?(?: \d{2})+ \d{3}"#
    private static let currency = CurrencyDetector.signPattern + #"|(?:"# + CurrencyDetector.wordAlternation + ")"
    /// A number in groups, with the currency on either side of it. Never a part of a date, a time or a code.
    private static func spaced(_ groups: String) -> TextPattern {
        TextPattern(
            #"(?:(?<![\p{L}'’])(?<front>"# + currency + #")\.? ?|(?<![\p{L}\d.,:/#])(?<!\d-))(?<number>(?:"# + groups
                + #")(?:[.,]\d{1,3})?)(?![\d:/%]|[.,]\d)(?: ?(?<back>"# + currency + #"|[円元])(?![\p{L}]))?"#
        )
    }
    private static let inThreesOrLakhs = spaced(threes + "|" + lakhs)
    /// Where thousands have spaces, "3 12 500 000 kr" is a day and a price, and no lakhs.
    private static let inThreesOrLoneLakhs = spaced(threes + "|" + lakhs + #"(?! \d{3}(?!\d))"#)
    /// A number with its currency, anywhere in the note, as the amount pass prefers one.
    private static let priced = TextPattern(
        #"(?<![\p{L}'’])(?:"# + currency + #")\.? ?\d|\d ?(?:"# + CurrencyDetector.wordAlternation + #"|[円元])(?![\p{L}])"#
    )

    private static let numbered = Pass.notMoneyBefore.sorted().joined(separator: "|")
    /// The 3 of "Dec 3" and the 4 of "table 4" are no part of the number after them.
    private static let numberedBefore = TextPattern(#"(?<!\p{L})(?:"# + numbered + #")\s+$"#)
    /// Not the friend in "with April".
    private static let monthBefore = TextPattern(
        #"(?<!\p{L})(?<!(?<!\p{L})(?:with|mit|avec) )(?<month>"# + Pass.monthNames + #")\.?\s+$"#
    )
    /// "3 Dec 1 200": the month has its day already.
    private static let dateBefore = TextPattern(#"(?<![\p{L}\d.,:/#-])"# + Pass.dayFirst(monthGroup: "month") + #"\.?\s+$"#)
    /// An hour, a day or a count of people comes after these: "dinner at 8 120.50", "hotel for 2 500 €".
    private static let countBefore = TextPattern(#"(?<!\p{L})(?:at|on|for) $"#)
    /// Only a price comes after these.
    private static let payingBefore = TextPattern(
        #"(?<!\p{L})(?:paid|pays?|spent|costs?|total|is|was|(?:owes?|owed)(?: \p{L}+)?):? $"#
    )
    /// A number right before the currency, which may be the one it belongs to: "60 EUR 2 500".
    private static let numberBefore = TextPattern(#"\d ?$"#)
    /// The numbers that never have a currency: a day, a year, a time or a table.
    private static let countedBefore = TextPattern(
        #"(?<!\p{L})(?:(?:"# + Pass.monthNames + #")\.? \d{1,2}(?:,? \d{4})?|(?:"# + numbered + #"|at|on) \d+|(?:19|20)\d{2}|\d+[:/-]\d+) $"#
    )
    /// Words for what was counted or measured, which leave the digits before them out of the price. The others in
    /// `notMoneyAfter` go on with it: "Rs 2 500 of fruit", "Rs 1 200 x 3".
    static let countedAfter = Pass.notMoneyAfter.subtracting([
        "of", "x", "lakh", "lakhs", "lac", "lacs", "crore", "crores", "cr", "万", "億", "千"
    ])
    /// Measures, which always take the number before them: "Rs 120 500 ml" is 120 for half a litre.
    private static let measures: Set<String> = [
        "km", "kg", "kgs", "g", "gm", "gms", "gram", "grams", "mg", "ml", "l", "litre", "litres", "liter", "liters",
        "cm", "mm", "m", "lb", "lbs", "oz", "gb", "mb", "tb", "miles"
    ]

    private static let lakhCurrencies: Set<String> = ["INR", "PKR", "NPR", "BDT", "LKR"]

    /// The number of a house: "USD 45 100 Main St".
    private static let streetAfter = TextPattern(
        #"^ (?-i:\p{Lu})\p{L}* (?:\p{L}+ )?(?:st|street|ave|avenue|rd|road|blvd|boulevard)(?!\p{L})"#
    )

    /// The text with every number that is surely one written without spaces.
    static func joined(_ text: String, locale: Locale) -> (text: String, found: Found) {
        var result = text
        var found = Found()
        func join(_ range: Range<String.Index>) {
            let number = result[range].filter { !$0.isWhitespace }
            if let value = Int(number) { found.joined.insert(value) }
            result.replaceSubrange(range, with: number)
        }
        for match in noBreak.matches(in: result).reversed() {
            if let range = Range(match.range, in: result) { join(range) }
        }
        guard anySpaced.isMatch(in: result) else { return (result, found) }
        let groupsWithSpaces = locale.groupingSeparator.map { separator in
            separator.unicodeScalars.allSatisfy { CharacterSet.whitespaces.contains($0) }
        } ?? false
        var mayBeUnclear = false
        for match in (groupsWithSpaces ? inThreesOrLoneLakhs : inThreesOrLakhs).matches(in: result).reversed() {
            guard let range = Range(match.range(withName: "number"), in: result) else { continue }
            let hasCurrency = match.group(named: "front", in: result) ?? match.group(named: "back", in: result) != nil
            switch reading(match, in: result, groupsWithSpaces: groupsWithSpaces) {
            case .whole: join(range)
            case .wholeAfterFirst:
                if let space = result[range].firstIndex(of: " ") { join(result.index(after: space)..<range.upperBound) }
            case .apart: break
            case let reading:
                if reading == .unclearDay { found.hasUnclearDay = true }
                if hasCurrency { found.isUnclear = true } else { mayBeUnclear = true }
            }
        }
        // a price written with its currency is the one that counts
        found.isUnclear = found.isUnclear || mayBeUnclear && !priced.isMatch(in: result)
        return (result, found)
    }

    /// True after the name of a month without its day, when the number could be that day.
    private static func mayBeDay(_ number: Int, after before: String) -> Bool {
        guard let match = monthBefore.firstMatch(in: before), let month = match.group(named: "month", in: before),
              !dateBefore.isMatch(in: before) else { return false }
        let days = ["feb": 29, "apr": 30, "jun": 30, "sep": 30, "nov": 30][month.prefix(3).lowercased()] ?? 31
        return (1...days).contains(number)
    }

    private static func reading(_ match: NSTextCheckingResult, in text: String, groupsWithSpaces: Bool) -> Reading {
        guard let whole = Range(match.range, in: text), let number = match.group(named: "number", in: text) else { return .apart }
        let before = String(text[..<whole.lowerBound].suffix(40))
        let front = match.group(named: "front", in: text), back = match.group(named: "back", in: text)
        let nextWord = text[whole.upperBound...].drop { $0 == " " }.prefix { $0.isLetter }.lowercased()
        let groups = number.split(separator: " ")
        let hasDecimals = number.contains { ".,".contains($0) }
        // no price or count is written "000" or "050", so it belongs to the number before it
        let isRound = groups.dropFirst().contains { $0.first == "0" }
        let isCounted = back == nil && !isRound && !groupsWithSpaces && countedAfter.contains(nextWord)
        let isLakhs = groups.count > 2 && groups[1].count == 2
        let isRupees = [front, back].compactMap { $0.flatMap { CurrencyDetector.code(forToken: $0, defaultCode: "INR") } }
            .contains(where: lakhCurrencies.contains)
        // where thousands have spaces, "tickets 2 25 000 kr" is two and 25,000: only rupees go in lakhs
        if isLakhs, groupsWithSpaces, !isRupees {
            return front == nil && groups.count == 3 && groups[1].first != "0" ? .wholeAfterFirst : .unclear
        }
        // "Rs 500 200 tip" is two prices
        let isTwoPrices = groups.count == 2 && groups[0].count == 3 && back == nil && !isRound && !hasDecimals && !groupsWithSpaces
        if let front {
            if isCounted, measures.contains(nextWord), groups.count == 2 { return .apart }
            if numberBefore.isMatch(in: before), !countedBefore.isMatch(in: before) { return .unclear }
            // "USD 20 249 INR" may be two amounts
            if let back, CurrencyDetector.code(forTokens: [front, back], defaultCode: "USD", own: "USD")
                != CurrencyDetector.code(forTokens: [back, front], defaultCode: "USD", own: "USD") { return .unclear }
            let isAddress = streetAfter.isMatch(in: String(text[whole.upperBound...]))
            return isCounted || isTwoPrices || isAddress ? .unclear : .whole
        }
        // no number starts with "00", so this is one: "2 00 000 INR"
        if isLakhs, isRupees, groups[1].first == "0" { return .whole }
        let mayBeDay = Int(groups[0]).map { mayBeDay($0, after: before) } == true
        if mayBeDay || numberedBefore.isMatch(in: before) {
            let unclear = mayBeDay ? Reading.unclearDay : .unclear
            if groups.count > 2 {
                // the price after the day or the table has spaces of its own, but "Dec 1 25 000 INR" may be a lakh
                return isLakhs && !isRupees && (back != nil || hasDecimals) ? .wholeAfterFirst : unclear
            }
            if !isRound {
                // "Dec 3 100 guests" is a day and a count
                if isCounted { return .apart }
                // "Dec 12 500 kr" and "room 1 200 €" are as likely 12,500 and 1,200. "table 4 249" is only where
                // thousands have spaces.
                return mayBeDay || groupsWithSpaces || back != nil ? unclear : .apart
            }
        }
        // "tickets 2 25 000" may be two for 25,000
        if isLakhs { return .unclear }
        let isShort = groups[0].count < 3
        if isCounted { return .apart }
        if groupsWithSpaces || isRound { return .whole }
        if isShort && countBefore.isMatch(in: before) || isTwoPrices { return .unclear }
        return back != nil || hasDecimals || payingBefore.isMatch(in: before) ? .whole : .unclear
    }
}

/// Writes "1.5 lakh", "2 crore" and "3万" out in full. A count in one of these words that cannot be written
/// out exactly is left alone, and the amount pass then leaves it blank.
private enum LargeUnits {
    private static let latin = TextPattern(#"(?<![\p{L}\d.,])(\d+)(?:[.,](\d{1,2}))?\s*(lakhs?|lacs?|crores?|cr)(?![\p{L}])"#)
    private static let cjk = TextPattern(#"(?<![\d.,])(\d+)(?:[.,](\d{1,2}))?\s*(万|億)"#)

    static func normalized(_ text: String) -> String {
        var result = text
        for pattern in [latin, cjk] {
            for match in pattern.matches(in: result).reversed() {
                guard let range = Range(match.range, in: result), let whole = match.group(1, in: result).flatMap({ Int64($0) }),
                      let unit = match.group(3, in: result)?.lowercased(), let value = value(whole, match.group(2, in: result), unit) else {
                    continue
                }
                result.replaceSubrange(range, with: String(value))
            }
        }
        return result
    }

    private static func value(_ whole: Int64, _ fraction: String?, _ unit: String) -> Int64? {
        let scale: Int64 = unit.hasPrefix("l") ? 100_000 : unit.hasPrefix("c") ? 10_000_000 : unit == "万" ? 10_000 : 100_000_000
        let (base, overflow) = whole.multipliedReportingOverflow(by: scale)
        guard !overflow else { return nil }
        guard let fraction, let digits = Int64(fraction) else { return base }
        let divisor: Int64 = fraction.count == 1 ? 10 : 100
        guard (digits * scale) % divisor == 0 else { return nil }
        return base + digits * scale / divisor
    }
}

private extension String {
    /// Fills the NAME and AMT placeholders used by the phrase patterns above.
    func replacingPlaceholders() -> String {
        replacingOccurrences(of: "NAME", with: #"[\p{L}][\p{L}\p{M}'’-]*"#)
            .replacingOccurrences(of: "AMT", with: CurrencyDetector.signPattern + #"?\s?\d+(?:[.,]\d+)*(?:k(?![\p{L}\d]))?(?!\d|[.,]\d| \d{3}(?!\d)|k\d)"#)
    }

    /// An amount without the sign before it: "20" for "HK$20".
    var droppingSign: String { String(drop { !$0.isNumber }) }

    func appending(_ other: String) -> String { self + other }
}
