import Foundation

/// Finds a currency the writer actually mentioned: a sign, an ISO code or a common word. What a sign means is
/// in `CurrencySign`, which the payment reader and search share.
enum CurrencyDetector {
    /// Words for a currency, with the sign or the code each one stands for.
    private static let words: [String: String] = [
        "dollar": "$", "dollars": "$", "buck": "$", "bucks": "$",
        "euro": "EUR", "euros": "EUR",
        "pound": "GBP", "pounds": "GBP", "quid": "GBP", "sterling": "GBP",
        "rupee": "rs", "rupees": "rs", "rs": "rs",
        "yen": "JPY", "rmb": "CNY", "z\u{0142}": "PLN", "kr": "kr"
    ]

    /// Codes safe to match as plain words. Codes that are also English words (ALL, TRY) are left out.
    private static let writtenCodes: Set<String> = [
        "USD", "EUR", "GBP", "INR", "JPY", "CAD", "AUD", "NZD", "CHF", "CNY", "SEK", "NOK", "DKK",
        "MXN", "BRL", "ZAR", "SGD", "HKD", "AED", "THB", "KRW", "PLN", "CZK", "HUF", "ILS", "PHP", "IDR"
    ]

    /// Every other code Foundation knows. Many are also words (ALL, TRY, TOP, PEN), so these count
    /// only in capitals and only right beside the amount.
    private static let otherCodes: Set<String> = Set(Locale.commonISOCurrencyCodes).subtracting(writtenCodes)
    private static let otherCodeAlternation = otherCodes.sorted().joined(separator: "|")

    /// One written sign: "HK$", "US $" in capitals, "₪" or "$". Letters belong to a "$" only when they stand
    /// alone, so "Dinner$45" is a plain "$" and "A$AP" no Australian one. One or two capitals that name no country,
    /// as in "XY$", still make a sign, one that is not known.
    static let signPattern: String = {
        let lettered = CurrencySign.letteredDollars.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        return #"(?:(?<![\p{L}'’])(?:"# + lettered + #"|(?-i:(?:US|NT)\x20\$|[A-Z]{1,2}\$))(?![\p{L}])|\p{Sc})"#
    }()
    private static let signs = TextPattern(signPattern)
    /// The yen sign is also the yuan sign. Yen has no decimals, so a price such as ¥68.50 is yuan.
    private static let yuanPricePattern = TextPattern(#"[\x{00A5}\x{FFE5}]\s?\d[\d,]*\.\d{1,2}(?!\d)"#)

    /// Regex alternation of the words and codes that can follow or precede an amount.
    static let wordAlternation: String = {
        let all = Array(words.keys) + writtenCodes.map { $0.lowercased() }
        return all.sorted { ($1.count, $0) < ($0.count, $1) }.joined(separator: "|")
            + "|(?-i:" + otherCodeAlternation + ")"
    }()
    private static let writtenWords = TextPattern("(?<![\\p{L}])(\(wordAlternation))(?![\\p{L}])")

    /// The ISO code for a sign, word or code token, or nil when the token means no currency that is known.
    /// A sign several countries write, such as "$" or "Rs", is `defaultCode` when that is written so.
    static func code(forToken token: String, defaultCode: String) -> String? {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let own = defaultCode.uppercased()
        let sign = signMeant(by: trimmed)
        if let code = CurrencySign.code(for: sign, own: own) { return code }
        // Swedish kronor when the default is no krona or krone
        if sign == "kr" { return "SEK" }
        if writtenCodes.contains(sign.uppercased()) { return sign.uppercased() }
        return otherCodes.contains(trimmed) ? trimmed : nil
    }

    /// True for a word such as "euros", "bucks" or "kr".
    static func isWord(_ text: String) -> Bool {
        words[text.lowercased()] != nil
    }

    /// The sign a word stands for, "$" for "bucks", or the token itself. "US $" is "US$".
    private static func signMeant(by token: String) -> String {
        words[token.lowercased()] ?? (token.contains("$") ? token.filter { $0 != " " } : token)
    }

    /// The currency of one amount, from the tokens written with it, the most telling first. A code beats a sign that
    /// several countries write: "$45 CAD" is Canadian whatever `defaultCode` is. `own` is the person's own currency,
    /// for a sign that can't mean `defaultCode`.
    static func code(forTokens tokens: [String?], defaultCode: String, own: String) -> String? {
        let written = tokens.compactMap { $0 }
        guard let first = written.first else { return nil }
        let sign = signMeant(by: first.trimmingCharacters(in: .whitespaces))
        if CurrencySign.isShared(sign) {
            if let code = written.dropFirst().compactMap(isoCode).first(where: { CurrencySign.couldMean(sign, $0) }) { return code }
            if !CurrencySign.couldMean(sign, defaultCode.uppercased()) { return code(forToken: first, defaultCode: own) }
        }
        return code(forToken: first, defaultCode: defaultCode)
    }

    /// The token as an ISO code, when it is one and not a word or a sign.
    private static func isoCode(_ token: String) -> String? {
        let upper = token.uppercased()
        return writtenCodes.contains(upper) ? upper : otherCodes.contains(token) ? token : nil
    }

    // MARK: Every currency in a text

    /// The currencies a text names.
    struct Mentions: Equatable {
        /// Signs first and then words and codes, without repeats.
        var codes: [String] = []
        /// A sign beside a number that is not known, or a sign and a code that disagree, as in "₿45" or
        /// "€45 USD": what the amount is in can't be told.
        var isUnclear = false
    }

    /// Where a sign, a word or a code is written.
    private struct Mark {
        var token: String
        var range: Range<String.Index>
    }

    /// Every currency mentioned in `text`, signs first and then words and codes, without repeats.
    static func codes(in text: String, defaultCode: String) -> [String] {
        mentions(in: text, defaultCode: defaultCode).codes
    }

    /// Every currency a typed note names.
    static func mentions(in text: String, defaultCode: String) -> Mentions {
        let words = marks(of: writtenWords, in: text)
        let written = words.filter { mark in
            writtenCodes.contains(mark.token) || touchesAmount(mark.range, in: text) || followsIn(mark.range, in: text)
        }
        return mentions(signs: marks(of: signs, in: text), written: written, codes: words, in: text, defaultCode: defaultCode)
    }

    private static func marks(of pattern: TextPattern, in text: String) -> [Mark] {
        pattern.matches(in: text).compactMap { match in
            Range(match.range, in: text).map { Mark(token: String(text[$0]), range: $0) }
        }
    }

    /// `written` are the words and codes that count on their own, and `codes` those that may name a sign beside them.
    private static func mentions(
        signs: [Mark], written: [Mark], codes: [Mark], in text: String, defaultCode: String
    ) -> Mentions {
        var found = Mentions()
        func add(_ code: String?) {
            if let code, !found.codes.contains(code) { found.codes.append(code) }
        }
        let isoCodes = codes.filter { isoCode($0.token) != nil }
        /// The code written beside a sign or word, when it is one that sign could mean.
        func named(_ mark: Mark, _ sign: String) -> String? {
            isoCodes.filter { isBeside(mark.range, $0.range, in: text) }.compactMap { isoCode($0.token) }
                .first { CurrencySign.couldMean(sign, $0) }
        }
        for mark in signs {
            let touches = touchesAmount(mark.range, in: text)
            // letters before a "$" that is no amount's belong to a name, as in "Ke$ha"
            let sign = !touches && mark.token.contains("$") ? "$" : signMeant(by: mark.token)
            if CurrencySign.isShared(sign), let code = named(mark, sign) {
                add(code)
                continue
            }
            let code = code(forToken: sign, defaultCode: defaultCode)
            guard let code else {
                found.isUnclear = found.isUnclear || touches
                continue
            }
            // Many other codes are words too, so only the usual ones can disagree with a sign.
            if isoCodes.contains(where: { other in
                writtenCodes.contains(other.token.uppercased()) && isBeside(mark.range, other.range, in: text)
                    && other.token.uppercased() != code && !CurrencySign.couldMean(sign, other.token.uppercased())
            }) { found.isUnclear = true }
            add(["\u{00A5}", "\u{FFE5}"].contains(sign) && code == "JPY" && yuanPricePattern.isMatch(in: text) ? "CNY" : code)
        }
        for mark in written {
            let sign = signMeant(by: mark.token)
            add(CurrencySign.isShared(sign) ? named(mark, sign) ?? code(forToken: sign, defaultCode: defaultCode)
                : code(forToken: mark.token, defaultCode: defaultCode))
        }
        return found
    }

    private static let gap = TextPattern(#"^[ (]*$"#)
    private static let amountBetween = TextPattern(#"^ ?\d+(?:[.,'\x{2019}]\d+|[ \x{00A0}\x{202F}]\d{3})*k?[ (]{0,2}$"#)

    /// True when a sign and a code are written with the same amount: "USD $45", "$45 CAD", "$45 (CAD)", "45 $ CAD".
    /// A code that could as well belong to the number on its other side, as in "$45 CAD 60", is beside neither.
    private static func isBeside(_ sign: Range<String.Index>, _ code: Range<String.Index>, in text: String) -> Bool {
        func endsInNumber(_ index: String.Index) -> Bool { text[..<index].last { $0 != " " }?.isNumber == true }
        func startsWithNumber(_ index: String.Index) -> Bool { Self.startsWithNumber(text[index...]) }
        let codeIsFirst = code.upperBound <= sign.lowerBound
        guard codeIsFirst || sign.upperBound <= code.lowerBound else { return false }
        let (start, end) = codeIsFirst ? (code.upperBound, sign.lowerBound) : (sign.upperBound, code.lowerBound)
        // an amount is short, so whatever is further apart is not one
        let between = text[start...].prefix { $0 != "\n" }.prefix(24)
        guard between.endIndex >= end else { return false }
        let written = String(text[start..<end])
        if codeIsFirst {
            guard !endsInNumber(code.lowerBound) else { return false }
            return gap.isMatch(in: written) ? startsWithNumber(sign.upperBound)
                : amountBetween.isMatch(in: written) && !startsWithNumber(sign.upperBound)
        }
        guard !startsWithNumber(code.upperBound) else { return false }
        return gap.isMatch(in: written) ? endsInNumber(sign.lowerBound) : amountBetween.isMatch(in: written)
    }

    // MARK: Receipts

    /// Currency words that are also product names on a receipt (a quarter pound burger, a dollar store) never count.
    private static let printedWords: Set<String> = ["euro", "euros", "rupee", "rupees", "rs", "yen", "rmb"]
    /// Words printed after the amount, as in "249,00 kr".
    private static let printedAfterAmount: Set<String> = ["kr", "z\u{0142}"]
    private static let summaryWords: Set<String> = ["total", "subtotal", "due", "amount", "balance", "payable", "currency"]
    /// Words before a code that say what the whole receipt is in, as in "TOTAL USD 45.00".
    private static let totalWords: Set<String> = ["total", "subtotal", "due", "payable", "currency"]

    /// What a printed receipt says its currency is: signs, codes in capitals, and a few words right beside a number.
    /// A receipt has one currency, so a code printed with one "$", or on the total, is what every "$" on it means.
    static func printed(in text: String, defaultCode: String) -> Mentions {
        let written = marks(of: writtenWords, in: text).filter { mark in
            let token = mark.token
            if otherCodes.contains(token) {
                // Receipts print product names in capitals, and "1 MOP 12.99" is a mop. A code outside the
                // usual list counts after a printed price or after a word such as TOTAL.
                return followsPrice(mark.range, in: text) || summaryWords.contains(wordBefore(mark.range, in: text))
            }
            if printedAfterAmount.contains(token.lowercased()) { return followsPrice(mark.range, in: text) }
            return writtenCodes.contains(token)
                || ((writtenCodes.contains(token.uppercased()) || printedWords.contains(token.lowercased()))
                    && touchesAmount(mark.range, in: text))
        }
        let signs = printedSigns(in: text)
        // a rarer code beside a price may be a product, as in "$2.50 CUP", unless it is on the total
        let codes = written.filter { writtenCodes.contains($0.token.uppercased()) || isOnTotal($0.range, in: text) }
        let naming = codes.first { mark in
            guard let code = isoCode(mark.token), CurrencySign.couldMean("$", code) else { return false }
            return totalWords.contains(wordBefore(mark.range, in: text))
                || signs.contains { ["$", "\u{FF04}"].contains($0.token) && isBeside($0.range, mark.range, in: text) }
        }.flatMap { isoCode($0.token) }
        return mentions(signs: signs, written: written, codes: codes, in: text, defaultCode: naming ?? defaultCode)
    }

    private static let oftenPrinted = "$＄€£￡¥￥₹₩￦₺₱฿₫"
    /// "2 ₴ 0.99" is how the text recogniser reads "2 @ 0.99".
    private static let countBefore = TextPattern(#"(?:^|\s)\d{1,3} ?$"#)

    /// The signs on a receipt. The recogniser reads "@" and smudges as rarer signs, so one of those, or one that is
    /// not known, counts only on the total or on two rows, and never between a count and a price.
    private static func printedSigns(in text: String) -> [Mark] {
        // "10¢" is a part of the receipt's own currency
        let all = marks(of: signs, in: text).filter { !["\u{00A2}", "\u{FFE0}"].contains($0.token) }
        func isUsual(_ token: String) -> Bool {
            oftenPrinted.contains(token) || CurrencySign.letteredDollars.contains(signMeant(by: token).lowercased())
        }
        let rare = all.filter { mark in
            !isUsual(mark.token) && touchesAmount(mark.range, in: text)
                && !(countBefore.isMatch(in: line(before: mark.range, in: text)) && startsWithNumber(text[mark.range.upperBound...]))
        }
        let trusted = Set(rare.filter { mark in
            isOnTotal(mark.range, in: text) || rare.filter { $0.token == mark.token }.count > 1
        }.map(\.token))
        return all.filter { mark in
            isUsual(mark.token) || trusted.contains(mark.token) && rare.contains { $0.range == mark.range }
        }
    }

    /// What is written before the range on its line.
    private static func line(before range: Range<String.Index>, in text: String) -> String {
        String(text[..<range.lowerBound].reversed().prefix { !$0.isNewline }.reversed())
    }

    private static func isOnTotal(_ range: Range<String.Index>, in text: String) -> Bool {
        !totalWords.isDisjoint(with: line(before: range, in: text).foldedWords)
    }

    private static func startsWithNumber(_ text: Substring) -> Bool {
        text.first { $0 != " " && $0 != "." }?.isNumber == true
    }

    /// True when a number with a decimal or thousands mark sits right before the word on the same line.
    private static func followsPrice(_ range: Range<String.Index>, in text: String) -> Bool {
        let before = String(text[..<range.lowerBound].suffix(8))
        return TextPattern(#"\d[.,]\d{2,3} ?\z"#).isMatch(in: before)
    }

    /// The word right before the range on the same line, lowercased.
    private static func wordBefore(_ range: Range<String.Index>, in text: String) -> String {
        let before = text[..<range.lowerBound].reversed().drop { $0 == " " || $0 == ":" }
        return String(before.prefix { $0.isLetter }.reversed()).lowercased()
    }

    /// True when a number sits right before or after the word on the same line.
    private static func touchesAmount(_ range: Range<String.Index>, in text: String) -> Bool {
        var before = text[..<range.lowerBound].reversed().drop { $0 == " " }
        if before.first == "k" || before.first == "K" { before = before.dropFirst() }
        if before.first?.isNumber == true { return true }
        let after = text[range.upperBound...].drop { $0 == " " || $0 == "." }
        return after.first?.isNumber == true
    }

    /// True for "in euros".
    private static func followsIn(_ range: Range<String.Index>, in text: String) -> Bool {
        let before = text[..<range.lowerBound].reversed().drop { $0 == " " }
        let word = String(before.prefix { $0.isLetter }.reversed())
        return word.lowercased() == "in"
    }
}
