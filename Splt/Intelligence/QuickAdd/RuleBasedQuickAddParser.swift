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
        let original = QuickAddText.normalized(rawText, locale: context.locale)
        guard !original.isEmpty else { return (QuickAddDraft(), []) }
        // money going back between people is a settle up, not a new expense
        if QuickAddText.repaymentPattern.isMatch(in: original) {
            var draft = QuickAddDraft()
            draft.doubts = [.repayment]
            return (draft, [])
        }

        var pass = Pass(
            text: original, resolver: NameResolver(candidates: context.candidateNames, text: original), year: context.year
        )
        pass.takeAdjustments()
        pass.takeDebts()
        pass.takeExactShares()
        pass.takePayer()
        let explicitEqual = pass.takeEqualSplit()
        pass.takeParticipants()
        pass.placePronounPayer()
        let date = pass.takeDate(now: context.now, calendar: context.calendar)

        let currencyMentions = QuickAddText.currencyCodes(in: original, defaultCode: context.defaultCurrencyCode)
        let defaultCode = currencyMentions.first ?? context.defaultCurrencyCode
        let amount = pass.takeArithmetic(defaultCode: defaultCode) ?? pass.takeAmount(defaultCode: defaultCode)

        var draft = QuickAddDraft()
        draft.currencyHint = amount?.explicitCode ?? currencyMentions.first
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
        if pass.amountUnsure { draft.doubts.append(.amount) }
        if pass.payer == nil, pass.pronounPaid || QuickAddText.mentionsPaying(pass.text) { draft.doubts.append(.payer) }
        // "owes" is written, but no share was read from it: no split is better than a wrong one
        if draft.splitHint == nil || draft.splitHint == .equal, QuickAddText.mentionsOwing(original) {
            draft.splitHint = nil
            draft.doubts.append(.debt)
        }
        draft.splitsInHalf = draft.splitHint == .equal && pass.splitsInHalf
        return (draft, pass.unlikelyAmounts)
    }

    private func splitHint(pass: Pass, explicitEqual: Bool, code: String, total: Money?) -> QuickAddSplitHint? {
        func shares(_ entries: [Pass.Entry]) -> [QuickAddShare] {
            entries.compactMap { entry in
                guard let minor = MinorUnitParser.minorUnits(from: entry.amountText, currencyCode: code) else { return nil }
                return QuickAddShare(name: entry.name, amount: Money(minorUnits: entry.sign * minor, currencyCode: code))
            }
        }
        if let debt = pass.debt {
            return debtSplit(debt, pass: pass, code: code, total: total)
        }
        let exact = shares(pass.exactShares)
        if !exact.isEmpty { return .exactAmounts(exact) }
        let adjustments = shares(pass.adjustments)
        if !adjustments.isEmpty { return .adjustments(adjustments) }
        return explicitEqual ? .equal : nil
    }

    /// "Sam owes me 20": Sam's share is 20 and the writer has the rest. "I owe Sam 15": Sam paid, and the
    /// writer's share is 15, so Sam's is the rest. Only when the two of them are the whole expense.
    private func debtSplit(_ debt: Pass.Debt, pass: Pass, code: String, total: Money?) -> QuickAddSplitHint? {
        guard let owed = MinorUnitParser.minorUnits(from: debt.amountText, currencyCode: code), let total,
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
        let narrow = narrowingDigits(text)
        let joined = ThousandsSpacing.joined(narrow, locale: locale)
        return CentPhrases.normalized(LargeUnits.normalized(NumberWords.replacingSpelledNumbers(in: joined.tidied)))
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
    static func currencyCodes(in text: String, defaultCode: String) -> [String] {
        let masked = weightPounds.matches(in: text).reversed().reduce(text) { result, match in
            guard let range = Range(match.range, in: result) else { return result }
            return result.replacingCharacters(in: range, with: "lb of")
        }
        return CurrencyDetector.codes(in: masked, defaultCode: defaultCode)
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

    var text: String
    let resolver: NameResolver
    var participants: [String] = []
    var payer: QuickAddPayer?
    var adjustments: [Entry] = []
    var exactShares: [Entry] = []
    var debt: Debt?
    /// "he paid" or "she paid", placed once the people are read.
    var pronounPaid = false
    /// A price per item or a percentage that could not be worked out into a total.
    var amountUnsure = false
    /// The price was for each person, and was multiplied by the writer and everyone named.
    var amountCountsPeople = false
    /// "50/50" was written.
    var splitsInHalf = false
    /// Numbers that read as a table, a time, a day, a count or a year rather than the price.
    var unlikelyAmounts: Set<Int64> = []
    let year: Int

    /// One person owing the writer, or the writer owing one person.
    struct Debt {
        var name: String
        var amountText: String
        var writerOwes: Bool
    }

    init(text: String, resolver: NameResolver, year: Int) {
        self.text = text
        self.resolver = resolver
        self.year = year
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
            let amountText = String(text[amountRange]).trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥₹ "))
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
            let amountText = String(text[amountRange]).trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥₹ "))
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
        let amountText = (match.group(named: "amt", in: text) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥₹ "))
        blank(match.range)
        guard !NameResolver.refersToWriter(typedName), let name = resolver.plausibleName(typedName) ?? lenientName(typedName) else {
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
        for pattern in [Self.paidByPattern, Self.namedPayerPattern, Self.foreignPayerPattern] {
            for match in pattern.matches(in: text) {
                let typed = match.group(named: "name", in: text) ?? ""
                guard !NameResolver.refersToWriter(typed), let last = resolver.plausibleName(typed),
                      let nameRange = Range(match.range(withName: "name"), in: text),
                      let wholeRange = Range(match.range, in: text) else { continue }
                var name = last
                var start = nameRange.lowerBound
                if let first = match.group(named: "first", in: text),
                   let full = resolver.fullName(first, typed),
                   let firstRange = Range(match.range(withName: "first"), in: text) {
                    name = full
                    start = firstRange.lowerBound
                }
                text.replaceSubrange(start..<wholeRange.upperBound, with: Self.gap)
                payer = .person(name)
                addParticipant(name)
                takePeoplePaidFor(after: text.index(start, offsetBy: Self.gap.count, limitedBy: text.endIndex) ?? text.endIndex)
                return
            }
        }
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

    private static let amountPattern: TextPattern = {
        let words = CurrencyDetector.wordAlternation
        // "1 234,50" is one price with a space between the thousands. The run has to end in decimals:
        // "2 500" is left as two numbers, because in a note that is more often a count and a price.
        let spaced = #"(?<!\b(?:"# + notMoneyBefore.sorted().joined(separator: "|") + #") )\d{1,3}(?: \d{3})+[.,]\d{1,2}"#
        return TextPattern(
            #"(?<![\p{L}\d.,:/#])(?:(?<pre>"# + words + #")\.?\s?)?(?:(?<sym>R\$|[$€£¥₹₩₺₱฿₫])\s?)?"#
                + "(?<num>" + spaced
                + #"|\d{1,3}(?:,\d{2})+,\d{3}(?:\.\d{1,2})?|\d{1,3}(?:[,'.]\d{3})+(?:[.,]\d{1,2})?|\d+(?:[.,]\d{1,2})?)(?<k>k(?![\p{L}]))?(?![\d:/%]|[.,]\d)"#
                + #"(?:\s?(?<word>"# + words + #")(?![\p{L}]))?"#
        )
    }()

    private static let notMoneyAfter: Set<String> = [
        "people", "person", "persons", "ppl", "friends", "guests", "pax", "items", "item", "days", "day",
        "nights", "night", "hours", "hrs", "hr", "mins", "min", "minutes", "kids", "adults", "x", "am",
        "pm", "st", "nd", "rd", "th", "km", "kg", "kgs", "g", "gm", "gms", "gram", "grams", "mg", "ml", "l", "litre",
        "litres", "liter", "liters", "cm", "mm", "m", "lb", "lbs", "oz", "gb", "mb", "tb", "pcs", "miles", "percent", "of",
        "lakh", "lakhs", "lac", "lacs", "crore", "crores", "cr", "万", "億", "千"
    ]
    private static let notMoneyBefore: Set<String> = [
        "table", "room", "seat", "no", "number", "gate", "route", "booth", "stall", "bay", "lane", "unit", "apt",
        "suite", "platform", "level", "row", "locker"
    ]
    /// Words that come before a number or a price alike: "flight 450" is more often the fare than the flight.
    /// Their number is the price only when the note has no other.
    private static let maybeMoneyBefore: Set<String> = ["order", "flight", "bus"]

    /// Words right after a price that make it the price for one person.
    private static let perPersonPattern = TextPattern(#"^\s*(?:each|apiece|per\s+(?:person|head)|a\s+head)(?![\p{L}])"#)

    private static let monthNames = "january|february|march|april|may|june|july|august|september|october|november|december"
        + "|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec"
    /// "on March 15", "March 15th" or "15 March".
    private static let datePattern = TextPattern(
        #"(?<![\p{L}\d])(?:on\s+)?(?:(?<m1>"# + monthNames + #")\.?\s+(?<day>\d{1,2})(?:st|nd|rd|th)?"#
            + #"|(?<first>\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?(?<m2>"# + monthNames + #")(?!\s+\d{1,2}(?![\d.,])))(?![\p{L}\d]|[.,:/]\d)"#
    )
    /// "yesterday", "the day before yesterday", "last Friday", "on Friday".
    private static let relativeDayPattern = TextPattern(
        #"(?<![\p{L}])(?:(?<before>(?:the\s+)?day\s+before\s+yesterday)|(?<yesterday>yesterday|gestern|ayer)"#
            + #"|(?<which>last|on|this\s+past)\s+(?<weekday>monday|tuesday|wednesday|thursday|friday|saturday|sunday))(?![\p{L}])"#
    )

    /// Where the note names a day of a month.
    private func datePhrases() -> [NSTextCheckingResult] {
        Self.datePattern.matches(in: text).filter { match in
            let day = match.group(named: "day", in: text) ?? match.group(named: "first", in: text)
            return day.flatMap { Int($0) }.map { (1...31).contains($0) } ?? false
        }
    }

    /// Reads the day the note names and takes it out of the title. A day later than now is last year's:
    /// "Dec 3" written on Dec 1 means a year ago, never a day still to come.
    mutating func takeDate(now: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: now)
        // Month names are Gregorian months, so read them in that calendar whatever the phone uses.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        var found: Date?
        for match in datePhrases().reversed() {
            if found == nil,
               let monthName = (match.group(named: "m1", in: text) ?? match.group(named: "m2", in: text))?.lowercased(),
               let day = (match.group(named: "day", in: text) ?? match.group(named: "first", in: text)).flatMap({ Int($0) }),
               let month = Self.monthNumber(monthName) {
                var components = DateComponents(year: gregorian.component(.year, from: today), month: month, day: day)
                if let date = gregorian.date(from: components), date > today { components.year? -= 1 }
                // a day the month does not have, such as Feb 30, is no date
                if let date = gregorian.date(from: components), gregorian.component(.day, from: date) == day { found = date }
            }
            blank(match.range)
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
            blank(match.range)
        }
        return found
    }

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    private static func monthNumber(_ name: String) -> Int? {
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        return months.firstIndex(of: String(name.prefix(3))).map { $0 + 1 }
    }

    // MARK: Totals worked out from the note

    private static let price = #"(?:[$€£¥₹]\s?)?\d+(?:[.,]\d{1,2})?"#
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
    /// "6 coffees at 3.50 each", "4 tickets 25 each".
    private static let countEachPattern = TextPattern(
        #"(?<![\d.,])(?<n>\d{1,2})\s+(?<item>\p{L}[\p{L}'’-]*)\s+(?:(?:at|@|for)\s+)?(?<a>PRICE)\s*(?:each|apiece|a\s+piece|ea)(?![\p{L}])"#
            .replacingOccurrences(of: "PRICE", with: price)
    )
    /// Counted in `countEachPattern`, these are the people sharing the cost, not things that were bought.
    private static let peopleWords: Set<String> = ["people", "persons", "ppl", "pax"]
    /// "3.50 x 6", "6 x 3.50".
    private static let timesPatterns: [TextPattern] = [
        TextPattern(#"(?<![\d.,])(?<a>PRICE)\s*[x×*]\s*(?<n>\d{1,2})(?![\d.,]|\s*%)"#.replacingOccurrences(of: "PRICE", with: price)),
        TextPattern(#"(?<![\d.,])(?<n>\d{1,2})\s*[x×*]\s*(?<a>PRICE)(?![\d.,])"#.replacingOccurrences(of: "PRICE", with: price))
    ]
    /// "150 a night", "40 per day".
    private static let perUnitPattern = TextPattern(
        #"(?<![\d.,])(?<a>PRICE)\s*(?:a|an|per|/|each)\s*(?<unit>night|day|week|month|hour)(?![\p{L}])"#
            .replacingOccurrences(of: "PRICE", with: price)
    )
    private static let percentSign = TextPattern(#"\d\s*%"#)

    /// Works out a total the note spells as a sum or a product. When a percentage or a price per night
    /// is written but cannot be worked out, the amount is left blank rather than guessed.
    mutating func takeArithmetic(defaultCode: String) -> FoundAmount? {
        func money(_ written: String?) -> (minor: Int64, code: String?)? {
            guard let written else { return nil }
            let symbol = written.first.flatMap { "$€£¥₹".contains($0) ? String($0) : nil }
            let explicit = symbol.flatMap { CurrencyDetector.code(forToken: $0, defaultCode: defaultCode) }
            let digits = written.filter { $0.isNumber || $0 == "." || $0 == "," }
            return MinorUnitParser.minorUnits(from: digits, currencyCode: explicit ?? defaultCode).map { ($0, explicit) }
        }
        func found(_ minor: Int64, _ code: String?, replacing range: NSRange, with replacement: String = "") -> FoundAmount? {
            guard minor > 0, minor <= MoneyParser.maximumMinorUnits, let swiftRange = Range(range, in: text) else { return nil }
            text.replaceSubrange(swiftRange, with: replacement.isEmpty ? Self.gap : " \(replacement) ")
            return FoundAmount(minorUnits: minor, explicitCode: code)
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
        if let match = Self.countEachPattern.firstMatch(in: text), let count = match.group(named: "n", in: text).flatMap({ Int64($0) }),
           let each = money(match.group(named: "a", in: text)) {
            let (total, overflow) = each.minor.multipliedReportingOverflow(by: count)
            if !overflow {
                let item = match.group(named: "item", in: text) ?? ""
                // "2 people 20 each, Sam paid" is the writer and Sam; "3 people" has someone the note doesn't name
                amountCountsPeople = Self.peopleWords.contains(item.lowercased()) && count == Int64(participants.count + 1)
                return found(total, each.code, replacing: match.range, with: item)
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

    mutating func takeAmount(defaultCode: String) -> FoundAmount? {
        guard !amountUnsure else { return nil }
        struct Candidate {
            var range: NSRange
            var found: FoundAmount
            var hasCurrency: Bool
        }
        var candidates: [Candidate] = []
        var fallbacks: [Candidate] = []
        for match in Self.amountPattern.matches(in: text) {
            guard let whole = Range(match.range, in: text) else { continue }
            let following = text[whole.upperBound...].drop { $0 == " " }
            let nextWord = String(following.prefix { $0.isLetter }).lowercased()
            let currencyWord = match.group(named: "word", in: text)?.lowercased()
            if Self.notMoneyAfter.contains(nextWord), currencyWord == nil { continue }
            // "2 pounds of beef" is a weight
            if let currencyWord, currencyWord.hasPrefix("pound"), nextWord == "of" { continue }
            let preceding = text[..<whole.lowerBound].reversed().drop { $0 == " " }
            let previousWord = String(preceding.prefix { $0.isLetter }.reversed()).lowercased()
            let hasMarker = match.group(named: "sym", in: text) != nil || match.group(named: "pre", in: text) != nil
                || currencyWord != nil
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
            let isYear = bare.map { ((year - 1)...(year + 1)).contains($0) } == true
            // "5k race" is a distance. An amount in thousands ends the phrase or meets a small word, as in "2k for rent".
            let isDistance = isThousands && !hasMarker && !nextWord.isEmpty && !Self.fillerWords.contains(nextWord)
            let isUnlikely = (Self.notMoneyBefore.contains(previousWord) && !hasMarker) || isGlued
                || isClockOrDay || isCount || isYear || isDistance

            let marker = match.group(named: "sym", in: text)
                ?? match.group(named: "pre", in: text)
                ?? match.group(named: "word", in: text)
            let explicit = marker.flatMap { CurrencyDetector.code(forToken: $0, defaultCode: defaultCode) }
                ?? (isYen ? (after.first == "円" ? "JPY" : "CNY") : nil)
            let code = explicit ?? defaultCode
            guard let numberText = match.group(named: "num", in: text)?.filter({ $0 != " " }),
                  var minor = MinorUnitParser.minorUnits(from: numberText, currencyCode: code), minor > 0 else { continue }
            if isThousands {
                let (scaled, overflow) = minor.multipliedReportingOverflow(by: 1000)
                guard !overflow else { continue }
                minor = scaled
            }
            let candidate = Candidate(
                range: match.range,
                found: FoundAmount(minorUnits: minor, explicitCode: explicit),
                hasCurrency: explicit != nil
            )
            if isUnlikely {
                unlikelyAmounts.insert(minor)
            } else if Self.maybeMoneyBefore.contains(previousWord), !hasMarker {
                fallbacks.append(candidate)
            } else {
                candidates.append(candidate)
            }
        }
        if candidates.isEmpty { candidates = fallbacks } else { fallbacks.forEach { unlikelyAmounts.insert($0.found.minorUnits) } }
        // A number written with its currency wins. Then the largest of the rest, because a count or a
        // detail is usually smaller than the bill. A number that reads as a day, an hour, a count, a year
        // or a distance is never the price: the amount stays blank rather than wrong.
        let marked = candidates.filter(\.hasCurrency)
        let pool = !marked.isEmpty ? marked : candidates
        guard let chosen = pool.max(by: { $0.found.minorUnits < $1.found.minorUnits }) else { return nil }
        var found = chosen.found
        var priceRange = chosen.range
        let rest = Range(chosen.range, in: text).map { String(text[$0.upperBound...]) } ?? ""
        if let phrase = Self.perPersonPattern.firstMatch(in: rest) {
            // The writer and everyone named pay this much. With nobody named the head count is not
            // known, so the amount stays blank and the price stays in the title for the person to see.
            guard !participants.isEmpty else {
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
            .map(Self.trimmedEdges)
            .filter { !$0.isEmpty }
        var words = pieces.joined(separator: " ").split(separator: " ").map(String.init)
        func isFiller(_ word: String) -> Bool {
            let folded = word.folded.trimmingCharacters(in: .punctuationCharacters)
            // "20 each" left unworked stays whole, so the person sees why the amount is blank
            return Self.fillerWords.contains(folded) && !(amountUnsure && folded == "each")
        }
        while let first = words.first, isFiller(first) { words.removeFirst() }
        while let last = words.last, isFiller(last) { words.removeLast() }
        return words.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)).sentenceCased
    }

    /// Drops spaces, punctuation and symbols from both ends, keeping whole emoji.
    private static func trimmedEdges(_ piece: String) -> String {
        func isEdge(_ character: Character) -> Bool {
            let isEmoji = !character.isASCII && character.unicodeScalars.first?.properties.isEmoji == true
            return character.isWhitespace || character.isPunctuation || (character.isSymbol && !isEmoji)
        }
        var trimmed = Substring(piece)
        while let first = trimmed.first, isEdge(first) { trimmed.removeFirst() }
        while let last = trimmed.last, isEdge(last) { trimmed.removeLast() }
        return String(trimmed)
    }

    // MARK: Helpers

    private mutating func blank(_ range: NSRange) {
        guard let swiftRange = Range(range, in: text) else { return }
        text.replaceSubrange(swiftRange, with: Self.gap)
    }
}

/// Rewrites "12 dollars and 50 cents" to "12.50 dollars" and "50 cents" to "0.50", so the amount pass reads one price.
private enum CentPhrases {
    private static let withWhole = TextPattern(
        #"(?<![\p{L}\d.,])(\d+)\s*(dollars?|bucks?|euros?|pounds?|quid|rupees?)\s+(?:and\s+)?(\d{1,2})\s*(?:cents?|pence|paise)(?![\p{L}])"#
    )
    private static let alone = TextPattern(#"(?<![\p{L}\d.,$€£¥₹])(\d+)\s*(cents?|pence|paise)(?![\p{L}])"#)
    /// "3 pounds 50", "2 dollars 40": the pence or cents follow without their word.
    private static let wholeThenCents = TextPattern(
        #"(?<![\p{L}\d.,])(\d+)\s*(dollars?|bucks?|euros?|pounds?|quid)\s+(?:and\s+)?(\d{2})(?![\d.,%]|\s*(?:cents?|pence|paise|people|persons?|pax|items?|days?|nights?|hours?|each|x)(?![\p{L}]))"#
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

/// Joins thousands written with spaces into one number. A no-break space always groups thousands. A plain
/// space does when a currency sits beside the number, "2 500 €", or when the person's locale groups with
/// spaces. Otherwise "tickets 2 500" stays a count and a price.
private enum ThousandsSpacing {
    private static let noBreak = TextPattern(#"(?<![\d.,])\d{1,3}(?:[\x{00A0}\x{202F}]\d{3})+(?!\d)"#)
    private static let spaced = #"(?<![\d.,])\d{1,3}(?: \d{3})+(?![\d]|[.,]\d{3})"#
    private static let symbols = #"[$€£¥₹₩₺₱฿₫]"#
    private static let beside = TextPattern(
        #"(?<="# + symbols + #"|"# + symbols + #" )"# + spaced + #"|"# + spaced
            + #"(?=(?:[.,]\d{1,2})?\s?(?:"# + symbols + #"|(?:"# + CurrencyDetector.wordAlternation + #")(?![\p{L}])))"#
    )
    private static let anySpaced = TextPattern(spaced)

    static func joined(_ text: String, locale: Locale) -> String {
        var result = squeezed(text, by: noBreak)
        let groupsWithSpaces = locale.groupingSeparator.map { separator in
            separator.unicodeScalars.allSatisfy { CharacterSet.whitespaces.contains($0) }
        } ?? false
        result = squeezed(result, by: groupsWithSpaces ? anySpaced : beside)
        return result
    }

    private static func squeezed(_ text: String, by pattern: TextPattern) -> String {
        var result = text
        for match in pattern.matches(in: result).reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: result[range].filter(\.isNumber))
        }
        return result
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
            .replacingOccurrences(of: "AMT", with: #"[$€£¥₹]?\s?\d+(?:[.,]\d+)*"#)
    }

    func appending(_ other: String) -> String { self + other }
}
