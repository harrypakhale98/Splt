import Foundation
import SpltCore

/// What a bank text, email or screenshot said was paid.
struct ParsedPaymentText: Equatable, Sendable {
    var merchant: String?
    var amount: Money
    /// When the text says it was paid. Nil means now.
    var date: PaymentDate?

    init(merchant: String?, amount: Money, date: PaymentDate? = nil) {
        self.merchant = merchant
        self.amount = amount
        self.date = date
    }
}

/// Reads a payment out of a bank text or receipt email with fixed rules, so it works on every iPhone
/// and gives the same answer every time. It would rather miss a payment than invent one: codes,
/// offers, refunds, money coming in and bill reminders are skipped, and a payment needs a debit word and an amount.
enum PaymentTextParser {
    static func parse(
        _ text: String, localCurrency: String = PaymentAmount.localCurrencyCode, now: Date = Date()
    ) -> ParsedPaymentText? {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        let lower = flat.lowercased()
        guard !blocked(lower), isDebit(lower),
              let amount = chargeAmount(in: text.components(separatedBy: .newlines), localCurrency: localCurrency)
        else { return nil }
        return ParsedPaymentText(merchant: merchant(in: flat), amount: amount, date: PaymentDateReader.find(in: flat, now: now))
    }

    // MARK: Filters

    /// Never a purchase: one-time codes, marketing, money coming in, refunds and statements. Whole words only,
    /// so "Hotpot", "Darwin" and "Coffee Offerings" still count.
    private static let blocker = try? NSRegularExpression(pattern: "\\b(?:" + [
        "otp", "one[- ]time password", "verification code", "security code", "passcode",
        "do not share", "don[’']t share", "never share", "offers?", "pre-?approved", "apply now",
        "eligible for", "win", "reward points", "cashback of", "statement", "is due", "minimum due",
        "due on", "declined", "failed", "unsuccessful", "reversed", "reversal", "refund(?:ed|s)?",
        "paid you", "sent you", "received", "return credit", "credit of", "thank you for your payment"
    ].joined(separator: "|") + ")\\b")
    /// Words that say money left: a payment needs one. "Debited from your account and credited to Swiggy" still counts.
    private static let debits = [
        "debited", "spent", "paid", "charged", "purchase", "purchased", "transaction of", "txn of", "used at",
        "withdrawn", "sent", "payment of", "you made", "a charge of", "was used for", "transaction with", "bezahlt"
    ]

    static func blocked(_ lower: String) -> Bool {
        blocker?.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)) != nil
    }

    static func isDebit(_ lower: String) -> Bool {
        debits.contains { lower.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }
    }

    // MARK: Which amount

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Balances, limits and the like, in the languages bank apps are most often set to: an amount
    /// after these words is never the charge.
    private static let balanceWords = "\\b(?:balance|bal|avl|avbl|available|limit|lmt|outstanding|kontostand|saldo|guthaben|verfügbar|solde|disponible|disponibile|beschikbaar|limite)\\b"
    private static let totalWords = "\\b(?:total|grand total|amount due|amount charged|amount paid|gesamt|gesamtbetrag|montant|totale|importe)\\b"
    private static let notTotalWords = "\\b(?:sub ?total|subtotal|zwischensumme|savings?|saved|before tax|items?|discount|tip)\\b"
    private static let chargeWords = "\\b(?:charged|debited with|debited for|charge of|purchase of|amount of|spent|paid)\\b"
    private static let moneyInWords = "\\b(?:paid you|sent you|received|refund(?:ed|s)?|reversal|reversed|return credit)\\b"

    /// The amount that was charged, read line by line. Amounts after balance or limit words, and amounts
    /// shown with a plus, are left out. Then the amount after "posted as" wins, then the last total line,
    /// then one tied to a charge word, and otherwise the first. A total line may give its amount
    /// without a currency sign, as paper receipts do, in this iPhone's currency.
    static func chargeAmount(in lines: [String], localCurrency: String = PaymentAmount.localCurrencyCode) -> Money? {
        var best: (score: Int, money: Money)?
        var previousIsBalanceLabel = false, previousIsMoneyIn = false
        for line in lines {
            let lower = line.lowercased()
            var found = located(in: line, localCurrency: localCurrency)
            let isTotalLine = matches(totalWords, lower) && !matches(notTotalWords, lower)
            if found.isEmpty, isTotalLine { found = bare(in: line, localCurrency: localCurrency) }
            defer {
                previousIsBalanceLabel = found.isEmpty && matches(balanceWords, lower)
                previousIsMoneyIn = found.isEmpty && matches(moneyInWords, lower)
            }
            if matches(moneyInWords, lower) || previousIsMoneyIn { continue }
            var start = line.startIndex
            for (index, amount) in found.enumerated() {
                defer { start = amount.range.upperBound }
                guard !amount.isPlus else { continue }
                var before = String(line[start..<amount.range.lowerBound]).lowercased()
                if let stop = before.range(of: ". ", options: .backwards) { before = String(before[stop.upperBound...]) }
                before = String(before.suffix(32))
                let next = index + 1 < found.count ? found[index + 1].range.lowerBound : line.endIndex
                let after = String(line[amount.range.upperBound..<next].prefix(24)).lowercased()
                if matches(balanceWords, before) || matches("^\\W*(?:available|avl|hold)\\b", after) { continue }
                if index == 0, previousIsBalanceLabel, before.allSatisfy({ !$0.isLetter }) { continue }
                let score = if before.contains("posted as") {
                    5
                } else if matches(totalWords, before), !matches(notTotalWords, before) {
                    4
                } else if matches(chargeWords, before) {
                    3
                } else if matches("^\\W*(?:was |were |is )?(?:charged|debited|spent)\\b", after) {
                    2
                } else {
                    0
                }
                // the last total wins, since a receipt can show its total again after a gift card; otherwise the first
                if best == nil || score > best!.score || (score == best!.score && score == 4) {
                    best = (score, amount.money)
                }
            }
        }
        return best?.money
    }

    // MARK: Amounts

    struct Located {
        var money: Money
        var range: Range<String.Index>
        /// Shown as "+$20.00": money coming in.
        var isPlus: Bool
    }

    private static let symbols: [String: String] = [
        "rs": "INR", "rs.": "INR", "₹": "INR", "us$": "USD", "a$": "AUD", "au$": "AUD", "s$": "SGD", "hk$": "HKD",
        "c$": "CAD", "ca$": "CAD", "nz$": "NZD", "r$": "BRL", "mex$": "MXN", "mx$": "MXN", "£": "GBP", "€": "EUR",
        "₩": "KRW", "rmb": "CNY", "円": "JPY"
    ]
    private static let codes = "inr|usd|gbp|eur|aed|sgd|cad|aud|jpy|chf|nzd|hkd|cny|krw|brl|mxn|sek|nok|dkk|kwd|sar|qar|thb|myr|zar|pln|czk|huf|twd"
    private static let currencyBefore = "mex\\$|mx\\$|us\\$|au\\$|a\\$|s\\$|hk\\$|ca\\$|c\\$|nz\\$|r\\$|rs\\.?|rmb|kr\\.?|\(codes)|₹|\\$|£|€|¥|₩"
    /// Digits grouped by space, no-break space, narrow no-break space or apostrophe, as MinorUnitParser takes them,
    /// or by commas and dots.
    private static let numberPattern = "(?<![0-9])(?:[0-9]{1,3}(?:[ \\u00A0\\u202F'’][0-9]{3})+(?:[.,][0-9]{1,3})?(?![0-9])|[0-9][0-9.,]*[0-9]|[0-9])"
    private static let before = try? NSRegularExpression(
        pattern: "(?i)(?<![a-z])(\(currencyBefore))\\s?(\(numberPattern))"
    )
    private static let after = try? NSRegularExpression(
        pattern: "(?i)(\(numberPattern))\\s?(\(codes)|kr|€|£|円)(?![a-z])"
    )

    /// Every amount with a currency, in the order written.
    static func amounts(in text: String, localCurrency: String = PaymentAmount.localCurrencyCode) -> [Money] {
        located(in: text, localCurrency: localCurrency).map(\.money)
    }

    static func located(in text: String, localCurrency: String) -> [Located] {
        let range = NSRange(text.startIndex..., in: text)
        var found: [Reading] = []
        for (regex, symbolFirst) in [(before, true), (after, false)] {
            for match in regex?.matches(in: text, range: range) ?? [] {
                guard let first = Range(match.range(at: 1), in: text), let second = Range(match.range(at: 2), in: text),
                      let whole = Range(match.range, in: text) else { continue }
                let symbolRange = symbolFirst ? first : second, numberRange = symbolFirst ? second : first
                let symbol = String(text[symbolRange]).lowercased()
                let number = String(text[numberRange])
                // Yuan are written with their cents, as banks and Wallet write them, and yen never have any.
                // On a yuan phone a whole ¥ amount could be either, so it is left out rather than guessed.
                if symbol == "¥", localCurrency == "CNY",
                   number.range(of: "[.,][0-9]{2}$", options: .regularExpression) == nil { continue }
                guard let code = currency(for: symbol, localCurrency: localCurrency),
                      let value = decimal(number, fractionDigits: Currency.minorUnitExponent(for: code)),
                      let money = PaymentAmount.money(value, currencyCode: code) else { continue }
                let sign = text[..<whole.lowerBound].last
                found.append(Reading(
                    located: Located(money: money, range: whole, isPlus: sign == "+"),
                    symbol: symbolRange, number: numberRange, symbolFirst: symbolFirst,
                    guessed: ["$", "¥", "kr", "kr."].contains(symbol)
                ))
            }
        }
        return resolved(found, in: text).map(\.located).sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private struct Reading {
        var located: Located
        var symbol: Range<String.Index>
        var number: Range<String.Index>
        var symbolFirst: Bool
        /// "$", "¥" or "kr": which currency it is comes from this iPhone, not from the text.
        var guessed: Bool
    }

    /// A currency between two numbers reads both ways, and a number between two currencies does too. The
    /// currency written first wins, as in "INR 500" over "Card 4521 INR", unless the text says otherwise:
    /// - a number that is part of a time or a date, as in "45.00 USD 14:32", is never an amount;
    /// - "$32.00 USD": the same number, and the written code says which dollars;
    /// - "45.00 USD 41.20 EUR": the 41.20 has a currency of its own, so the USD is the 45.00's.
    /// Where the text could mean either, as in "99.00 GBP 2 items" or "On 05.12 INR 500", neither is taken:
    /// a missed payment is better than a wrong one.
    private static func resolved(_ found: [Reading], in text: String) -> [Reading] {
        let alive = found.indices
            .filter { !isPartOfADate(found[$0].number, in: text) }
            .sorted { found[$0].located.range.lowerBound < found[$1].located.range.lowerBound }
        var unsure = Set<Int>()
        var winners: [Int: [Int]] = [:]
        let currencyAfter = Set(alive.filter { !found[$0].symbolFirst }.map { found[$0].number.lowerBound })
        func beat(_ loser: Int, by winner: Int) { winners[loser, default: []].append(winner) }
        for (position, i) in alive.enumerated() {
            // sorted by where they start, so only the next few can overlap this one
            for j in alive[(position + 1)...] {
                guard found[j].located.range.lowerBound < found[i].located.range.upperBound else { break }
                guard found[i].located.range.overlaps(found[j].located.range),
                      found[i].symbolFirst != found[j].symbolFirst else {
                    if found[i].located.range.overlaps(found[j].located.range) { unsure.formUnion([i, j]) }
                    continue
                }
                let (b, a) = found[i].symbolFirst ? (i, j) : (j, i)
                let before = found[b], after = found[a]
                if before.number.overlaps(after.number) {
                    // "$ n USD": the number is the same, which currency is it?
                    if before.located.money == after.located.money || before.guessed == after.guessed {
                        beat(a, by: b)
                    } else if before.guessed ? couldBe(before, after.located.money.currencyCode, in: text)
                                              : couldBe(after, before.located.money.currencyCode, in: text) {
                        // the written code says which dollars, yen or kronor
                        if before.guessed { beat(b, by: a) } else { beat(a, by: b) }
                    } else {
                        unsure.formUnion([a, b])
                    }
                } else if before.symbol.overlaps(after.symbol) {
                    // "n1 USD n2": which number is it?
                    if hasCents(after, in: text) {
                        if currencyAfter.contains(before.number.lowerBound) {
                            // "45.00 USD 41.20 EUR": the 41.20 has a currency of its own
                            beat(b, by: a)
                        } else {
                            // "249,00 SEK 14.32" or "On 05.12 INR 500": a time or a date can look like money too
                            unsure.formUnion([a, b])
                        }
                    } else if looksLikeADayAndMonth(before.number, in: text) {
                        // "45 EUR 03.12 REWE"
                        unsure.formUnion([a, b])
                    } else {
                        // "Card 4521 USD 45.00": the card number is not the amount
                        beat(a, by: b)
                    }
                } else {
                    unsure.formUnion([i, j])
                }
            }
        }
        // A reading is kept when everything that beats it is gone, and goes when something kept or unsure beats
        // it. Each is settled after the ones that beat it, in one walk; a loop, which overlaps in a line can't
        // make, would leave its readings out.
        var kept = Set<Int>(), gone = Set<Int>(), visiting = Set<Int>()
        for root in alive where !unsure.contains(root) {
            var stack = [(root, false)]
            while let (index, ready) = stack.popLast() {
                if kept.contains(index) || gone.contains(index) || unsure.contains(index) { continue }
                let beatenBy = winners[index] ?? []
                if ready {
                    visiting.remove(index)
                    if beatenBy.allSatisfy(gone.contains) { kept.insert(index) } else { gone.insert(index) }
                } else if !visiting.contains(index) {
                    visiting.insert(index)
                    stack.append((index, true))
                    stack += beatenBy.filter { !visiting.contains($0) }.map { ($0, false) }
                }
            }
        }
        // the callers cut the line between amounts, so two that overlap would be read as neither
        let chosen = found.indices.filter(kept.contains).map { found[$0] }
            .sorted { $0.located.range.lowerBound < $1.located.range.lowerBound }
        return chosen.indices.filter { index in
            !(index > 0 && chosen[index - 1].located.range.upperBound > chosen[index].located.range.lowerBound)
                && !(index + 1 < chosen.count && chosen[index].located.range.upperBound > chosen[index + 1].located.range.lowerBound)
        }.map { chosen[$0] }
    }

    /// Whether a "$", "¥" or "kr" could be this currency.
    private static func couldBe(_ guess: Reading, _ code: String, in text: String) -> Bool {
        switch text[guess.symbol].lowercased() {
        case "$": dollarCountries.contains(code)
        case "¥": code == "JPY" || code == "CNY"
        default: kronaCountries.contains(code)
        }
    }

    /// "14:32", "12/03", "05-12-2025", "05-Dec-2025" or "Dec-2025": a day, month, hour or minute of one, or its
    /// year. An amount such as "500.00-UPI" is none of these.
    private static func isPartOfADate(_ number: Range<String.Index>, in text: String) -> Bool {
        let digits = text[number]
        guard !digits.isEmpty, digits.allSatisfy({ ("0"..."9").contains($0) }), digits.count <= 4 else { return false }
        let months = "(?i:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)"
        // only the few characters around the number, so a long line stays quick
        let after = text[number.upperBound...].prefix(4), before = text[..<number.lowerBound].suffix(4)
        return (digits.count <= 2 && after.range(of: "^(?:[:/-][0-9]|-\(months))", options: .regularExpression) != nil)
            // "2025-12-03" or "2025/12/03"
            || (digits.count == 4 && after.range(of: "^[-/.][0-9]{1,2}[-/.]", options: .regularExpression) != nil)
            || before.range(of: "(?:[0-9][:/-]|\(months)-)$", options: .regularExpression) != nil
    }

    /// "03.12" or "3.12.": a day and a month written with a dot, which reads like money.
    private static func looksLikeADayAndMonth(_ number: Range<String.Index>, in text: String) -> Bool {
        let parts = text[number].split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 2, let day = Int(parts[0]), let month = Int(parts[1]) else { return false }
        return (1...31).contains(day) && (1...12).contains(month)
    }

    /// Written with the currency's decimals, as amounts usually are, where the currency has any.
    private static func hasCents(_ reading: Reading, in text: String) -> Bool {
        let digits = Currency.minorUnitExponent(for: reading.located.money.currencyCode)
        return digits > 0 && text[reading.number].range(of: "[.,][0-9]{\(digits)}$", options: .regularExpression) != nil
    }

    private static let dollarCountries: Set<String> = ["USD", "CAD", "AUD", "NZD", "SGD", "HKD", "MXN"]
    private static let kronaCountries: Set<String> = ["SEK", "NOK", "DKK", "ISK"]

    private static func currency(for symbol: String, localCurrency: String) -> String? {
        switch symbol {
        case "$": dollarCountries.contains(localCurrency) ? localCurrency : "USD"
        case "¥": localCurrency == "CNY" ? "CNY" : "JPY"
        // "kr" is the krona or the krone: only this iPhone's own
        case "kr", "kr.": kronaCountries.contains(localCurrency) ? localCurrency : nil
        default: symbols[symbol] ?? (symbol.count == 3 && symbol.allSatisfy(\.isLetter) ? symbol.uppercased() : nil)
        }
    }

    private static let bareNumber = try? NSRegularExpression(
        pattern: "(?<![0-9.,])(?:[0-9]{1,3}(?:[,.\\u00A0\\u202F'’ ][0-9]{3})+|[0-9]+)(?:[.,][0-9]{2,3})?(?![0-9]|[.,][0-9])"
    )

    /// Amounts with no currency sign, on a total line, in this iPhone's currency. They need the currency's
    /// decimals, so "Total items 3" isn't read as money.
    private static func bare(in line: String, localCurrency: String) -> [Located] {
        let digits = Currency.minorUnitExponent(for: localCurrency)
        return (bareNumber?.matches(in: line, range: NSRange(line.startIndex..., in: line)) ?? []).compactMap { match in
            guard let range = Range(match.range, in: line) else { return nil }
            let number = String(line[range])
            let hasDecimals = number.range(of: "[.,][0-9]{\(max(digits, 1))}$", options: .regularExpression) != nil
            guard hasDecimals == (digits > 0), let value = decimal(number, fractionDigits: digits),
                  let money = PaymentAmount.money(value, currencyCode: localCurrency) else { return nil }
            return Located(money: money, range: range, isPlus: line[..<range.lowerBound].last == "+")
        }
    }

    /// "1,234.50", "1.234,50", "12,50", "12,5", "1.234", "1,00,000", "1 234,50" and "1'234.50" all read as people mean them.
    /// In a currency with three decimals, such as the Kuwaiti dinar, "12.500" is twelve and a half, as MinorUnitParser reads it.
    static func decimal(_ raw: String, fractionDigits: Int = 2) -> Decimal? {
        var number = raw.filter { !" \u{00A0}\u{202F}'’".contains($0) }
        let lastComma = number.lastIndex(of: ","), lastDot = number.lastIndex(of: ".")
        if let last = [lastComma, lastDot].compactMap({ $0 }).max() {
            let mark = number[last], other: Character = mark == "," ? "." : ","
            // The last mark is the decimal one, unless it is the only kind and three digits follow it,
            // as in "1.234" or "1,234": then it groups thousands.
            let digitsAfter = number.distance(from: last, to: number.endIndex) - 1
            let threeDecimals = fractionDigits == 3 && mark == "." && lastComma == nil
            if (lastComma != nil && lastDot != nil) || digitsAfter != 3 || threeDecimals {
                guard number.filter({ $0 == mark }).count == 1 else { return nil }
                number = number.replacingOccurrences(of: String(other), with: "").replacingOccurrences(of: String(mark), with: ".")
            } else {
                number = number.replacingOccurrences(of: String(mark), with: "")
            }
        }
        return Decimal(string: number, locale: Locale(identifier: "en_US_POSIX"))
    }

    // MARK: Merchant

    private static let stopWords = "on|via|using|with|ref|for|avl|bal|card|upi|txn|from|at|thru|through|is|has|was|dated"
    private static let merchantPatterns: [NSRegularExpression] = [
        "\\bto\\s+vpa\\s+([A-Za-z0-9._-]+)@",
        "\\b(?:at|to|towards|info:?|transaction with)\\s+(\\p{L}[\\p{L}0-9&'’*. -]{1,40}?)(?=\\s+(?:\(stopWords))\\b|\\s*[^\\p{L}0-9&'’*. -]|\\s*$)"
    ].compactMap { try? NSRegularExpression(pattern: "(?i)\($0)") }

    static func merchant(in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        for regex in merchantPatterns {
            for match in regex.matches(in: text, range: range) {
                guard let found = Range(match.range(at: 1), in: text) else { continue }
                let name = String(text[found])
                    .replacingOccurrences(of: "[._*-]+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                let lower = name.lowercased()
                guard name.count >= 2, !lower.hasPrefix("a/c"), !lower.hasPrefix("ac "),
                      lower.range(of: "^(?:xx|(?:your|visa|mastercard|amex|card|checkout)\\b)|\\bending\\b", options: .regularExpression) == nil,
                      name.contains(where: \.isLetter) else { continue }
                return name == name.uppercased() ? name.capitalized : name
            }
        }
        return nil
    }
}
