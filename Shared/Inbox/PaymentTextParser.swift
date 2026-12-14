import Foundation
import SpltCore
import Synchronization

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
        debits.contains { lower.firstMatch("\\b\($0)\\b") != nil }
    }

    // MARK: Which amount

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.firstMatch(pattern, caseInsensitive: true) != nil
    }

    /// Patterns compiled once: the word lists are long, and compiling them on every line made reading slow.
    private static let compiled = Mutex<[String: NSRegularExpression]>([:])

    static func regex(_ pattern: String, caseInsensitive: Bool) -> NSRegularExpression? {
        let key = (caseInsensitive ? "i:" : "s:") + pattern
        if let cached = compiled.withLock({ $0[key] }) { return cached }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else { return nil }
        compiled.withLock { $0[key] = regex }
        return regex
    }

    /// Balances, limits and the like, in the languages bank apps are most often set to: an amount
    /// after these words is never the charge.
    private static let balanceWords = "\\b(?:balance|bal|avl|avbl|available|limit|lmt|outstanding|kontostand|saldo|guthaben|verfügbar|solde|disponible|disponibile|beschikbaar|limite|"
        // rewards are money in, as "Daily Cash $0.90"
        + "daily cash|cash ?back|rewards?|earned|points|credit line|minimum payment|payment due|min(?:imum)? due|"
        // a hold is not the charge, and a fee is not the purchase
        + "pre-?auth(?:ori[sz]ation)?|hold|fees?|surcharge|"
        // what was spent so far, as a budget alert's "You've spent £230.10 this month"
        + "you(?:'|’)?ve (?:now )?spent|you have (?:now )?spent|total spent|spent (?:so far|this (?:month|week|year)|today)|total payments?|so far|"
        + "total (?:today|this (?:month|week|year))|today(?:'|’)?s total|total spending|spending (?:today|this (?:month|week|year))|"
        // an alert's own limit, a mandate's ceiling, an instalment or a round-up is not what was charged
        + "(?:alert|max(?:imum)?|mandate|emi|instal(?:l)?ment|round-?up|threshold|limit) amount|round-?up|"
        // a card statement's balance, written under a spend alert
        + "total (?:amount|amt\\.?) due|statement balance|"
        + "over|above|greater than|more than|exceeding|exceeds|"
        // a saving, as "You saved $5.00 on your $45.00 purchase"
        + "you saved|(?<!after )saved|(?<!after )savings?)\\b"
    private static let totalWords = "\\b(?:total|grand total|amount|betrag|amount due|amount charged|amount paid|gesamt|gesamtbetrag|montant|totale|importe|"
        + "net amount|net amt|net payable|amt\\.? due|grand tot|tot\\.? amt|rechnungsbetrag|rechnungssumme|bruttobetrag|"
        // "Price" alone as a label, not "Regular price" or "Price increases to"
        + "(?<![a-z]\\s)(?<![a-z])price(?=\\W*$)|gesamtsumme|gesamtpreis|endbetrag|zahlbetrag|totaalbedrag|importo|summa|totalbelopp|"
        + "totalbeløb|totalbeløp|łącznie|zu zahlen|net à payer|net a payer|à payer|te betalen|a pagar|summe|totaal|jumlah|total bayar|tổng cộng|итого|всього|celkem|összesen|ukupno|suma|kokku|i alt|å betale|att betala|razem|do zapłaty|valor a pagar|total ttc|totalt|yhteensä|toplam)\\b"
        // receipts in Japanese, Chinese and Korean
        + "|合計|合计|お支払い?金額|支払金額|お会計|ご請求額|ご利用金額|实付|實付|应付|應付|总计|總計|总额|總額|支付金额|결제\\s?금액|합계|총액|총\\s?금액"
    private static let notTotalWords = "\\b(?:sub[ -]?total|subtotal|zwischensumme|(?<!after )savings?|saved|before tax|items?(?= total|:)|(?<=total )items?\\b(?!\\))|"
        + "(?<!after )discounts?|tendered|payments|remaining|due at|due on arrival|paid today|"
        // a part of the bill, as "Fare amount", or the home-currency conversion of a foreign charge
        + "(?:fare|base|item|service|delivery|gratuity|converted|conversion) amount|"
        + "per|rewards?|earned|points|cashback|change|previous|prior|netto|excl\\.?|excluding|"
        + "time|duration|distance|mi|miles|km|kg|gal|gallons?|litres?|liters?|weight|"
        // "Total tax" is not the total, though "Total incl. tax" is
        + "(?<!with )(?<!w/ )(?<!\\+ )(?<!and )(?<!incl\\. )(?<!incl )(?<!inc )(?<!inc\\. )(?<!% )(?<!including )(?<!inkl\\. )(?<!inkl )(?<!plus )"
        + "(?:tips?|tax(?:es)?|vat|gst|hst|mwst|fees?|tva|iva|ht|hors taxes?|moms|varav|credits?|guide|suggested))\\b"
        + "|小計|小计|消費税|内税|优惠|折扣|소계|부가세"
    private static let chargeWords = "\\b(?:charged|debited with|debited for|charge of|purchase of|amount of|spent|paid)\\b"
    private static let moneyInWords = "\\b(?:paid you|sent you|received|refund(?:ed|s)?|reversal|reversed|return credit|chargeback|"
        + "gutschrift|rückerstattung|erstattung|remboursement|reembolso|estorno|rimborso|terugbetaling|återbetalning)\\b"

    /// The amount that was charged, read line by line. Amounts after balance or limit words, and amounts
    /// shown with a plus, are left out. Then the amount after "posted as" wins, then the last total line,
    /// then one tied to a charge word, and otherwise the first. A total line may give its amount
    /// without a currency sign, as paper receipts do, in this iPhone's currency.
    static func chargeAmount(in lines: [String], localCurrency: String = PaymentAmount.localCurrencyCode) -> Money? {
        var best: (score: Int, money: Money)?
        var previousIsBalanceLabel = false, previousIsMoneyIn = false
        var totalLabelAbove: String?
        // an amount with no currency is read only where nothing names one, as on a paper receipt
        let namesNoCurrency = !lines.contains(where: namesACurrency)
        // money in written under its amount, as a screenshot's "Refund" row
        if lines.contains(where: { matches("^\\W*(?:\(moneyInWords)|\\bcredit\\b)\\W*$", $0.lowercased()) }) { return nil }
        // a share of a bill, or the first of several payments: which amount left the card is not clear
        if lines.contains(where: { matches("\\b(?:your (?:share|portion|part|half)|my (?:share|portion|part|half)|half of|pay in [0-9]|instal(?:l)?ments?|due today)\\b", $0.lowercased()) }) {
            return nil
        }
        // totals by their label, so two orders on one screen are not read as one
        var totals: [String: Money] = [:]
        // the amount in another currency, as a trip's "€45.00" beside what the card was charged at home
        var foreign: (score: Int, money: Money)?
        for line in lines {
            let lower = line.lowercased()
            var found = located(in: line, localCurrency: localCurrency)
            let isTotalLine = matches(totalWords, lower) && !matches(notTotalWords, lower)
            // a bare "Amount" is too loose a word to read a number without a currency from
            let onlyAmount = !matches(totalWords.replacingOccurrences(of: "amount|betrag|", with: ""), lower)
            if found.isEmpty, isTotalLine, namesNoCurrency, !onlyAmount { found = bare(in: line, localCurrency: localCurrency) }
            // a total that can't be read for sure: any other line would be a part of it, so nothing is read
            // a total that names its money but was left unread, as a whole "¥553" on a yuan phone, counts too
            let unreadableNumber = "[0-9][.,][0-9OoIl]{2,3}(?![0-9])|[0-9][OoIlDSB]|[OoIlDSB][.,]?[0-9]|[¥￥$€£₹₩]\\s?[0-9]"
            if found.isEmpty, isTotalLine, matches(unreadableNumber, line) { return nil }
            // the same under a "Total" label on its own line
            if found.isEmpty, totalLabelAbove != nil, matches(unreadableNumber, line) { return nil }
            defer {
                // a balance, a discount or a part of the bill written above its amount, as a delivery app's
                // "Promotion" or "Subtotal" row
                previousIsBalanceLabel = found.isEmpty && (matches(balanceWords, lower)
                    || matches("\\b(?:promo(?:tions?|s)?|discounts?|offers?|coupons?|vouchers?|savings?|you saved)\\b", lower)
                    || matches(notTotalWords, lower))
                previousIsMoneyIn = found.isEmpty && matches(moneyInWords, lower)
                // "Total" on its own line, with its amount on the next, as a stacked app screen or pasted email
                // a count in brackets, as "Total (2 passengers)", is still only a label
                let label = lower.replacingOccurrences(of: "\\([^)]*\\)", with: "", options: .regularExpression)
                let isChargeLabel = matches(chargeWords, lower) && !matches(notTotalWords, lower)
                totalLabelAbove = found.isEmpty && (isTotalLine || isChargeLabel) && !label.contains(where: \.isNumber)
                    && !matches(balanceWords, lower) ? lower.filter(\.isLetter) : nil
            }
            if matches(moneyInWords, lower) || previousIsMoneyIn { continue }
            // a tip guide, as "18% = $8.82 (Total $57.82)"
            if matches("[0-9]\\s*%\\s*(?:=|:|\\(|tip|gratuity)|(?:tip|gratuity)\\s*\\(?[0-9]+\\s*%", lower),
               !matches("^\\W*(?:grand )?total\\b(?![^0-9]*%\\s*=)", lower) { continue }
            var start = line.startIndex
            for (index, amount) in found.enumerated() {
                defer { start = amount.range.upperBound }
                guard !amount.isPlus else { continue }
                var before = String(line[start..<amount.range.lowerBound]).lowercased()
                // the words since the last sentence, though "incl. VAT" or "Avl. Bal." is one label
                if let stop = before.firstMatch("(?<!\\b(?:incl|inc|inkl|excl|avl|avbl|bal|approx|no|nr|ref|txn|amt|tot))\\. (?!.*(?<!\\b(?:incl|inc|inkl|excl|avl|avbl|bal|approx|no|nr|ref|txn|amt|tot))\\. )"), start != line.startIndex || before[stop.upperBound...].contains(where: \.isLetter) {
                    // "Gesamt inkl. MwSt.   4,00 €" has no words after its last ". ", so the label is before it
                    before = String(before[stop.upperBound...])
                }
                before = String(before.suffix(32))
                let next = index + 1 < found.count ? found[index + 1].range.lowerBound : line.endIndex
                let after = String(line[amount.range.upperBound..<next].prefix(24)).lowercased()
                if matches(balanceWords, before) || matches("^\\W*(?:available|avl|hold|left|remaining|off)\\b", after) { continue }
                if index == 0, previousIsBalanceLabel, before.allSatisfy({ !$0.isLetter }) { continue }
                let labelAbove = index == 0 && before.allSatisfy { !$0.isLetter } ? totalLabelAbove : nil
                let score = if before.contains("posted as") {
                    5
                } else if labelAbove != nil || (matches(totalWords, before) && !matches(notTotalWords, before)) {
                    4
                } else if matches(chargeWords, before) {
                    3
                } else if matches("^\\W*(?:was |were |is )?(?:charged|debited|spent)\\b", after) {
                    2
                } else {
                    0
                }
                // the last total wins, since a receipt can show its total again after a gift card; otherwise the first
                if score == 4 {
                    let label = labelAbove ?? before.filter(\.isLetter)
                    if let earlier = totals[label], earlier != amount.money { return nil }
                    totals[label] = amount.money
                }
                if best == nil || score > best!.score || (score == best!.score && score == 4) {
                    best = (score, amount.money)
                }
                if amount.money.currencyCode != localCurrency,
                   foreign == nil || score > foreign!.score || (score == foreign!.score && score == 4) {
                    foreign = (score, amount.money)
                }
            }
        }
        // two different totals where part was paid before, as "Total $456.00 / Paid $100.00 / Amount due $356.00",
        // or amounts split over a gift card with no total: which is the cost is not clear
        let splitTender = lines.contains {
            matches("\\b(?:gift ?cards?|vouchers?|store credit|split tender)\\b", $0.lowercased())
                && !located(in: $0, localCurrency: localCurrency).isEmpty
        }
        // a gift card's total and the card's charge are both fair to split, so only "paid" or a deposit counts here
        let partlyPaid = lines.contains { matches("\\b(?:deposit|paid)\\b", $0.lowercased()) }
        let differentTotals = totals.values.contains { $0 != totals.values.first }
        if partlyPaid && differentTotals || splitTender && best?.score == 0 { return nil }
        // a foreign charge is split in the money it was spent in, not what the card turned it into, when the text
        // shows one amount converted into the other
        let all = lines.joined(separator: " ").lowercased()
        let converted = matches("\\b(?:convert(?:ed|ion)|exchange|fx|rate|including fees?|incl\\.? fees?|charged to your card|card was charged|"
            + "amount charged|original amount|amount in [a-z]{3}|receives?|approx(?:imately|\\.)?|equivalent)\\b|≈|\\([^)]*[0-9][^)]*\\)", all)
        if best?.money.currencyCode == localCurrency, let foreign, converted { return foreign.money }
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
        "c$": "CAD", "ca$": "CAD", "nz$": "NZD", "nt$": "TWD", "r$": "BRL", "mex$": "MXN", "mx$": "MXN", "£": "GBP", "€": "EUR",
        "₩": "KRW", "rmb": "CNY", "円": "JPY"
    ]
    private static let codes = "inr|usd|gbp|eur|aed|sgd|cad|aud|jpy|chf|nzd|hkd|cny|krw|brl|mxn|sek|nok|dkk|kwd|sar|qar|thb|myr|zar|pln|czk|huf|twd"
    private static let currencyBefore = "mex\\$|mx\\$|nt\\$|us\\$|au\\$|a\\$|s\\$|hk\\$|ca\\$|c\\$|nz\\$|r\\$|rs\\.?|rmb|kr\\.?|\(codes)|₹|\\$|£|€|¥|￥|₩"
    /// Digits grouped by space, no-break space, narrow no-break space or apostrophe, as MinorUnitParser takes them,
    /// or by commas and dots. A number never starts inside another one or a date, so "30,50 249,99 BRL" reads
    /// "249,99 BRL" and "12/03 450 INR" reads "450 INR".
    private static let numberPattern = "(?<![0-9])(?<![0-9][.,'’/:-])(?-i:(?<![^A-Za-z][OoIlDSB])(?<![OoIl][.,]))(?:[0-9]{1,3}(?:[ \\u00A0\\u202F'’][0-9]{3})+(?:[.,][0-9]{1,3})?(?![0-9])|[0-9][0-9.,]*[0-9]|[0-9])(?:[.,][-–](?![0-9]))?"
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
        var yenLeftOut = false
        for (regex, symbolFirst) in [(before, true), (after, false)] {
            for match in regex?.matches(in: text, range: range) ?? [] {
                guard let first = Range(match.range(at: 1), in: text), let second = Range(match.range(at: 2), in: text),
                      var whole = Range(match.range, in: text) else { continue }
                var symbolRange = symbolFirst ? first : second
                let numberRange = symbolFirst ? second : first
                // the fullwidth "￥" of Japanese receipts is the yen sign
                let symbol = String(text[symbolRange]).lowercased().replacingOccurrences(of: "￥", with: "¥")
                let number = String(text[numberRange])
                // an amount that can't be read for sure still holds its currency and number, so the run it is in
                // is left out rather than read without it
                func unclear(_ blocksItsRun: Bool = true) {
                    found.append(Reading(
                        located: Located(money: Money(minorUnits: 0, currencyCode: localCurrency), range: whole, isPlus: false),
                        symbol: symbolRange, number: numberRange, symbolFirst: symbolFirst, guessed: false,
                        unclear: blocksItsRun, undecodable: !blocksItsRun
                    ))
                }
                // a number that goes on past a stray space or an Arabic mark, as OCR gives "$1, 234.56" or "45٫50"
                if text[numberRange.upperBound...].firstMatch("^(?:[.,]\\s[0-9]{3}(?![0-9])|\\s[0-9]{1,3}[.,][0-9]{2}(?![0-9])|[٫٬][0-9]|[.,]?[0-9]?[OoIlDSB](?![a-z])|[\\s'’][0-9]{0,3}[OoIlDSB][.,]?[0-9])") != nil && (symbolFirst || text[numberRange.upperBound...].first.map { ".,٫٬".contains($0) } == true)
                    // or that starts inside OCR-damaged digits, as "3D3 629,48" or "32'l57.74"
                    || text[..<numberRange.lowerBound].suffix(8).firstMatch("(?:[0-9][OoIlDSB]|[OoIlDSB][0-9])[0-9]*[\\s'’.,]?$|[0-9'’.,][OoIl]$|(?<![A-Za-z])[OoIl][\\s'’]?$") != nil {
                    unclear()
                    continue
                }
                let hasCents = number.firstMatch("[.,][0-9]{2}$") != nil
                // Yuan are written with their cents, as banks and Wallet write them, and yen never have any.
                // On a yuan phone a whole ¥ amount could be either, so it is left out rather than guessed.
                if symbol == "¥", localCurrency == "CNY", !hasCents {
                    yenLeftOut = true
                    unclear()
                    continue
                }
                // a code written before "$", as "US $45.00" or "AUD $45.00", says which dollar it is
                var written: String?
                if symbol == "$", symbolFirst {
                    let before = text[..<symbolRange.lowerBound].suffix(24)
                    // "45,99 $ 2 articles", as French Canada writes it: the "$" is the last amount's
                    if before.firstMatch("[0-9][.,][0-9]{2}\\s?$") != nil {
                        unclear()
                        continue
                    }
                    if let found = before.firstMatch("(?<![a-z])(?:(?:us|nt)\\s?|\\(?[a-z]{3}\\)?\\s{0,3})$", caseInsensitive: true) {
                        let letters = before[found].filter(\.isLetter)
                        let code = letters.uppercased()
                        let named = code == "US" ? "USD" : code == "NT" ? "TWD" : code
                        // a code from the list in any case, or any other written in capitals, as "UYU $1.250,00"
                        let isCode = ["USD", "TWD"].contains(named)
                            || named.firstMatch("^(?:\(codes))$", caseInsensitive: true) != nil
                            || letters == code && isoCodes.contains(code)
                        if isCode {
                            // the code is part of the amount, so "Balance\nHKD $12.00" is still a balance and
                            // "3366 AUD $45.00" can't be read as the number before it
                            symbolRange = found.lowerBound..<symbolRange.upperBound
                            whole = found.lowerBound..<whole.upperBound
                        }
                        // "15.50 HKD $45": the code may be the last amount's, so this "$" could be either
                        let endsAnAmount = before[..<found.lowerBound].firstMatch("[0-9]\\s?$") != nil
                        if isCode, endsAnAmount || !dollarCountries.union(pesoCountries).contains(named) {
                            unclear()
                            continue
                        }
                        if isCode { written = named }
                    }
                    // a code after the amount that the code readings don't take, as "$45.00 (CAD)" or "$45.00 ARS"
                    let after = text[numberRange.upperBound...].prefix(8)
                    if written == nil, let found = after.firstMatch("^\\s{0,3}(?:\\([A-Z]{3}\\)|[A-Z]{3})(?![A-Za-z])") {
                        let code = String(after[found].filter(\.isLetter))
                        let bracketed = after[found].contains("(")
                        let listed = code.firstMatch("^(?:\(codes))$", caseInsensitive: true) != nil
                        if isoCodes.contains(code), bracketed || !listed {
                            guard dollarCountries.union(pesoCountries).contains(code) else {
                                unclear()
                                continue
                            }
                            written = code
                        }
                    }
                }
                // yen never have cents, so "¥15.50" is yuan
                let symbolCode = symbol == "¥" && hasCents ? "CNY" : written ?? currency(for: symbol, localCurrency: localCurrency)
                // "$3.499" is a price with three decimals; "$12.500,00" is a peso, not a dollar
                if let code = symbolCode, dotIsDecimal.contains(code), Currency.minorUnitExponent(for: code) != 3,
                   number.firstMatch("^[0-9]{1,3}(?:\\.[0-9]{3})+$") != nil
                    || symbol == "$" && written == nil && number.firstMatch("\\.[0-9]{3},[0-9]{1,2}$") != nil {
                    unclear()
                    continue
                }
                guard let code = symbolCode,
                      let value = decimal(number, fractionDigits: Currency.minorUnitExponent(for: code)),
                      let money = PaymentAmount.money(value, currencyCode: code)
                else {
                    // "JPY 20.15" is no amount, but the code and number may still be another one's; a number no
                    // currency could have, as "7828,1010", may be two run together
                    unclear(symbolCode == nil || decimal(number, fractionDigits: 3) == nil)
                    continue
                }
                // the sign comes before any currency sign, as in "+$78.22 CAD"
                var signEnd = whole.lowerBound
                while signEnd > text.startIndex, "$€£¥￥₹₩".contains(text[text.index(before: signEnd)]) {
                    signEnd = text.index(before: signEnd)
                }
                let sign = text[..<signEnd].last { $0 != " " }
                found.append(Reading(
                    located: Located(money: money, range: whole, isPlus: sign == "+"),
                    symbol: symbolRange, number: numberRange, symbolFirst: symbolFirst,
                    guessed: written == nil && ["$", "¥", "kr", "kr."].contains(symbol)
                ))
            }
        }
        // with one "¥" amount that could be yen, as "¥8,370 (¥80.88)", no "¥" amount in the text is sure to be yuan
        if yenLeftOut {
            for index in found.indices where ["¥", "￥"].contains(String(text[found[index].symbol])) { found[index].unclear = true }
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
        /// Can't be read for sure, so nothing in its run is read.
        var unclear = false
        /// Not an amount, as "JPY 20.15", though its number and currency still compete with the others.
        var undecodable = false
    }

    /// A currency between two numbers reads both ways, and a number between two currencies does too, so a run
    /// such as "100 USD 520,40 BRL" can be paired up more than one way. Only the pairings that read the most
    /// amounts count: "100 USD" and "520,40 BRL", not "USD 520,40". Between those, one wins only if it is at
    /// least as good on every sign of a real amount: fewer numbers that look like a time, a date or a card
    /// number, more written with cents, and a written code over a "$" that has to be guessed. Where the signs
    /// disagree, only what every such pairing reads is kept. The same is worked out again with the numbers that
    /// look like a time, date or card number left out, and only what both agree on is read: a missed payment
    /// is better than a wrong one.
    private static func resolved(_ found: [Reading], in text: String) -> [Reading] {
        let readings = found.sorted { $0.located.range.lowerBound < $1.located.range.lowerBound }

        // a date and an amount a space joined into one number, as "12/03 450": never read, though the amount
        // in it still competes with its neighbours
        let joined = Set(readings.indices.filter { index in
            let number = text[readings[index].number]
            return number.contains(where: \.isWhitespace) && endsADate(before: readings[index].number, in: text)
        })
        // never an amount: part of a date or a time, or a card, account or reference number, or a rate
        let dead = Set(readings.indices.filter { index in
            readings[index].undecodable || !joined.contains(index) && (isPartOfADate(readings[index].number, in: text)
                || isNotMoney(readings[index].number, in: text))
        })
        // a run with one of these is left out whole, since nothing in it can be read for sure
        var unreadable = Set(readings.indices.filter { readings[$0].unclear || isUnclearlyGrouped(readings[$0].number, in: text) })
        var guessed: [Int: Int] = [:]
        for i in readings.indices {
            for j in readings.indices.dropFirst(i + 1) {
                guard readings[j].located.range.lowerBound < readings[i].located.range.upperBound else { break }
                guard readings[i].symbolFirst != readings[j].symbolFirst else {
                    unreadable.formUnion([i, j])
                    continue
                }
                let (b, a) = readings[i].symbolFirst ? (i, j) : (j, i)
                // "CNY 20 249,15 INR": a space between groups of digits reads just like a space between two amounts
                if readings[b].number.overlaps(readings[a].number),
                   [b, a].contains(where: { text[readings[$0].number].contains(where: \.isWhitespace) }) {
                    unreadable.formUnion([a, b])
                }
                // "$32.00 USD": the same number with a "$" and a code, which it is if it could be
                if readings[b].number == readings[a].number, readings[b].located.money != readings[a].located.money,
                   readings[b].guessed != readings[a].guessed {
                    let (guess, code) = readings[b].guessed ? (b, a) : (a, b)
                    if couldBe(readings[guess], readings[code].located.money.currencyCode, in: text) {
                        guessed[guess] = code
                    } else {
                        unreadable.formUnion([a, b])
                    }
                }
            }
        }
        // a time or a day and month written with a dot, as "14.32" or "03.12", can still be a price
        let suspect = dead.union(readings.indices.filter { index in
            looksLikeADayAndMonth(readings[index].number, in: text) || looksLikeATime(readings[index].number, in: text)
        })
        let signs = readings.indices.map { index in
            Signs(suspect: suspect.contains(index) ? 1 : 0, cents: !dead.contains(index) && hasCents(readings[index], in: text) ? 1 : 0)
        }
        let blocking = picks(in: readings.indices, of: readings, signs: signs, unreadable: unreadable, guessed: guessed)
        let without = picks(
            in: readings.indices.filter { !dead.contains($0) }, of: readings, signs: signs, unreadable: unreadable, guessed: guessed
        )
        let chosen = blocking.intersection(without).subtracting(dead).subtracting(joined).sorted().map { readings[$0] }

        // the callers cut the line between amounts, so two that overlap would be read as neither
        return chosen.indices.filter { index in
            !(index > 0 && chosen[index - 1].located.range.upperBound > chosen[index].located.range.lowerBound)
                && !(index + 1 < chosen.count && chosen[index].located.range.upperBound > chosen[index + 1].located.range.lowerBound)
        }.map { chosen[$0] }
    }

    /// The signs that a reading is a real amount, added up over a pairing.
    private struct Signs {
        var suspect = 0, cents = 0

        static func + (a: Signs, b: Signs) -> Signs {
            Signs(suspect: a.suspect + b.suspect, cents: a.cents + b.cents)
        }

        static func - (a: Signs, b: Signs) -> Signs {
            Signs(suspect: a.suspect - b.suspect, cents: a.cents - b.cents)
        }

        /// At least as good on every sign, and better on one.
        func beats(_ other: Signs) -> Bool {
            suspect <= other.suspect && cents >= other.cents && (suspect < other.suspect || cents > other.cents)
        }
    }

    /// The readings every best pairing takes, for each run of readings that overlap their neighbours.
    private static func picks(
        in indices: some Collection<Int>, of readings: [Reading], signs: [Signs], unreadable: Set<Int>, guessed: [Int: Int]
    ) -> Set<Int> {
        var taken = Set<Int>(), run: [Int] = []
        var reach: String.Index?
        func settle() {
            defer { run = [] }
            guard !run.isEmpty, !run.contains(where: unreadable.contains) else { return }
            // "$32.00 USD" alone is the code; "$249,00 MXN 30" could as well be "$249,00" and "MXN 30"
            if let guess = run.first(where: { guessed[$0] != nil }) {
                if run.count == 2, let code = guessed[guess], run.contains(code) { taken.insert(code) }
                return
            }
            // a run is a line: each reading overlaps only the next, and the two kinds take turns
            for position in run.indices.dropLast() {
                let skipsOne = position + 2 < run.count
                    && readings[run[position]].located.range.overlaps(readings[run[position + 2]].located.range)
                if readings[run[position]].symbolFirst == readings[run[position + 1]].symbolFirst || skipsOne { return }
            }
            // with an odd number, the most amounts come only from every other reading, starting with the first
            guard run.count.isMultiple(of: 2) else {
                taken.formUnion(stride(from: 0, to: run.count, by: 2).map { run[$0] })
                return
            }
            // with an even number, the k-th best pairing takes the even places before 2k and the odd ones after it
            let half = run.count / 2
            var evens = [Signs()], odds = [Signs()]
            for pair in 0..<half {
                evens.append(evens[pair] + signs[run[2 * pair]])
                odds.append(odds[pair] + signs[run[2 * pair + 1]])
            }
            let pairings = (0...half).map { k in evens[k] + (odds[half] - odds[k]) }
            // the pairings nothing beats: the first and last of them bound what all of them take
            let best = pairings.indices.filter { k in !pairings.contains { $0.beats(pairings[k]) } }
            guard let first = best.first, let last = best.last else { return }
            // pairings that read the same amounts, as "€ 12,50 EUR", agree
            let same = (first..<last).allSatisfy { readings[run[2 * $0]].located.money == readings[run[2 * $0 + 1]].located.money }
            let (low, high) = same ? (first, first) : (first, last)
            taken.formUnion((0..<low).map { run[2 * $0] })
            taken.formUnion((high..<half).map { run[2 * $0 + 1] })
        }
        for index in indices {
            if let end = reach, readings[index].located.range.lowerBound >= end { settle() }
            run.append(index)
            reach = max(reach ?? readings[index].located.range.upperBound, readings[index].located.range.upperBound)
        }
        settle()
        return taken
    }

    /// A card, account or reference number, an exchange rate, as in "at 83.25", or a percentage.
    private static func isNotMoney(_ number: Range<String.Index>, in text: String) -> Bool {
        let after = text[number.upperBound...].prefix(10).lowercased()
        // a percentage, or a number with a size word, as "$2k", "1.5 lakh" or "1,2 Mio"
        if after.firstMatch("^\\s?(?:%|k|m|mn|bn|b|l|lakhs?|lacs?|crores?|cr|mio|mrd|millions?|billions?|thousand|tsd)(?![a-z])") != nil { return true }
        // a price per unit, as "1,859 EUR/l"
        if after.firstMatch("^\\s?(?:[a-z]{3}|[$€£¥])?/(?:l|ltr|litres?|liters?|kg|g|lb|gal|kwh|h|hr|hour|m|km|mi|unit|pc|st|stk|night|month|mo)(?![a-z])") != nil { return true }
        // letters right after the digits make a name or a size, as "$2chainz" or "12h30"
        if after.firstMatch("^[a-z]") != nil,
           after.firstMatch("^(?:\(codes)|kr|rs|only)") == nil { return true }
        // a whole number joined to a word is a name, as "7-Eleven"
        if after.firstMatch("^-[a-z]") != nil, text[number].allSatisfy(\.isNumber) { return true }
        let before = text[..<number.lowerBound].suffix(16).lowercased()
        let mark = "(?:[a-z]{3}|[a-z]{0,3}\\$|[€£¥₹₩])?\\s*"
        if before.firstMatch("(?:\\bat\\s*|(?:@|\\brate:?)\\s*\(mark))$") != nil { return true }
        // an exchange rate, as "USD 1 = INR 83.25" or "€1 = $1.08": neither side is a payment
        if after.firstMatch("^\\s*\(mark)=") != nil
            || before.firstMatch("[0-9]\\s*%?\\s*\(mark)=\\s*\(mark)$") != nil { return true }
        let digits = text[number]
        guard digits.allSatisfy({ ("0"..."9").contains($0) }), digits.count >= 4 else { return false }
        let label = "(?:card|karte|kort|cart[aã]o|tarjeta|visa|mastercard|amex|ending(?: in)?|a/c|acct|account|ref|auth|no)"
        return digits.count >= 9
            || before.firstMatch("(?:\\b\(label)\\b[\\s:#.-]*(?:[x*]+)?|[x*]+)$") != nil
    }

    /// Whether a "$", "¥" or "kr" could be this currency.
    private static func couldBe(_ guess: Reading, _ code: String, in text: String) -> Bool {
        switch text[guess.symbol].lowercased() {
        case "$": dollarCountries.union(pesoCountries).contains(code)
        case "¥", "￥": code == "JPY" || code == "CNY"
        default: kronaCountries.contains(code)
        }
    }

    /// "14:32", "12/03", "05-12-2025", "05-Dec-2025" or "Dec-2025": a day, month, hour or minute of one, or its
    /// year. An amount such as "500.00-UPI" is none of these.
    private static func isPartOfADate(_ number: Range<String.Index>, in text: String) -> Bool {
        let months = "(?i:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)"
        // only the few characters around the number, so a long line stays quick
        let after = text[number.upperBound...].prefix(4)
        if endsADate(before: number, in: text) { return true }
        let digits = text[number]
        // the year of "Dec 3, 2025" or "3 Dec 2025"
        let day = text[..<number.lowerBound].suffix(14).lowercased()
        if digits.count == 4, digits.hasPrefix("19") || digits.hasPrefix("20"), day.firstMatch("(?:\\b\(months.lowercased())[a-z]*\\.? [0-9]{1,2},?|\\b[0-9]{1,2} \(months.lowercased())[a-z]*\\.?,?) $") != nil { return true }
        guard !digits.isEmpty, digits.allSatisfy({ ("0"..."9").contains($0) }), digits.count <= 4 else { return false }
        return (digits.count <= 2 && after.firstMatch("^(?:[:/-][0-9]|-\(months))") != nil)
            // "2025-12-03" or "2025/12/03"
            || (digits.count == 4 && after.firstMatch("^[-/.][0-9]{1,2}[-/.]") != nil)
    }

    /// Digits grouped by spaces that could as well be two numbers: with no cents, as "€45 100 Main St" or
    /// "¥15 100,000", or
    /// after a month or a count, as "Dec 3 249.00" or "Qty 2 450".
    private static func isUnclearlyGrouped(_ number: Range<String.Index>, in text: String) -> Bool {
        let digits = text[number]
        guard digits.contains(where: \.isWhitespace) else { return false }
        if digits.firstMatch("[.,][0-9]{1,2}$") == nil { return true }
        // only after a payment word, a currency or punctuation: "Table 4 249.00" or "14h30 120,00" could be two numbers
        let before = text[..<number.lowerBound].suffix(16).lowercased().trimmingCharacters(in: .whitespaces)
        guard let last = before.last, last.isLetter || last.isNumber else { return false }
        let word = String(before.reversed().prefix { $0.isLetter }.reversed())
        let payment: Set<String> = [
            "paid", "pay", "spent", "köp", "kortköp", "kjøp", "køb", "compra", "bezahlt", "betalt", "total", "totalt",
            "summa", "sum", "amount", "belopp", "beløb", "beløp", "charged", "debited", "purchase", "purchased", "payé",
            "montant", "of", "for", "is", "was", "by", "kr", "rs", "rmb",
            // words that come before an amount in a sentence and never name a numbered thing
            "hast", "haben", "hat", "wurde", "wurden", "von", "über", "mit", "betrag", "summe", "avez", "pour", "de",
            "por", "pagaste", "pagou", "importe", "valor", "för", "på", "van", "voor", "betaald", "bedrag", "di",
            "per", "importo", "pagato", "beträgt", "um", "à", "ttc", "betala", "betale", "zapłaty", "due", "totale",
            "gesamtbetrag", "gesamt", "gesamtsumme", "summe", "totaal", "alt", "razem", "pagar", "yhteensä", "toplam"
        ]
        return !(payment.contains(word) || word.firstMatch("^(?:\(codes))$") != nil)
    }

    /// Right after the start of a date or a time, as the "03" in "12/03" or the "32" in "14:32".
    private static func endsADate(before number: Range<String.Index>, in text: String) -> Bool {
        let before = text[..<number.lowerBound].suffix(4)
        return before.firstMatch("(?:[0-9][:/.-]|(?i:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)-)$") != nil
    }

    /// "03.12" or "3.12.": a day and a month written with a dot, which reads like money.
    private static func looksLikeADayAndMonth(_ number: Range<String.Index>, in text: String) -> Bool {
        let parts = text[number].split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 2, let day = Int(parts[0]), let month = Int(parts[1]) else { return false }
        return (1...31).contains(day) && (1...12).contains(month)
    }

    /// "14.32": an hour and its minutes written with a dot, which reads like money.
    private static func looksLikeATime(_ number: Range<String.Index>, in text: String) -> Bool {
        let parts = text[number].split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]) else { return false }
        return (0...23).contains(hour) && (0...59).contains(minute)
    }

    /// Written with the currency's decimals, as amounts usually are, where the currency has any.
    private static func hasCents(_ reading: Reading, in text: String) -> Bool {
        let digits = Currency.minorUnitExponent(for: reading.located.money.currencyCode)
        return digits > 0 && text[reading.number].firstMatch("[.,](?:[0-9]{\(digits)}|[-–])$") != nil
    }

    private static let dollarCountries: Set<String> = ["USD", "CAD", "AUD", "NZD", "SGD", "HKD", "MXN"]
    /// Countries that write "$" for their own peso or dollar, often with "." between thousands.
    private static let pesoCountries: Set<String> = [
        "CLP", "COP", "ARS", "UYU", "DOP", "CUP", "TWD", "JMD", "TTD", "BBD", "BSD", "BZD", "BMD", "KYD", "XCD", "FJD",
        "NAD", "LRD", "SRD", "GYD", "SBD", "BND", "MOP"
    ]
    private static let isoCodes = Set(Locale.commonISOCurrencyCodes)
    /// Countries that write "Rs" for their own rupee.
    private static let rupeeCountries: Set<String> = ["PKR", "LKR", "NPR", "MUR", "SCR"]
    /// Currencies written with "," between thousands, where "$3.499" is a price with three decimals.
    private static let dotIsDecimal: Set<String> = [
        "USD", "GBP", "CAD", "AUD", "NZD", "SGD", "HKD", "MXN", "INR", "JPY", "CNY", "KRW", "TWD", "THB", "MYR", "PHP"
    ]
    private static let kronaCountries: Set<String> = ["SEK", "NOK", "DKK", "ISK"]

    private static func currency(for symbol: String, localCurrency: String) -> String? {
        switch symbol {
        case "$": dollarCountries.union(pesoCountries).contains(localCurrency) ? localCurrency : "USD"
        case "¥": localCurrency == "CNY" ? "CNY" : "JPY"
        case "rs", "rs.": rupeeCountries.contains(localCurrency) ? localCurrency : "INR"
        // the córdoba is written "C$" too
        case "c$": localCurrency == "NIO" ? "NIO" : "CAD"
        // "kr" is the krona or the krone: only this iPhone's own
        case "kr", "kr.": kronaCountries.contains(localCurrency) ? localCurrency : nil
        default: symbols[symbol] ?? (symbol.count == 3 && symbol.allSatisfy(\.isLetter) ? symbol.uppercased() : nil)
        }
    }

    /// A line that names a currency, whose amounts `located` has already read or left out on purpose.
    private static func namesACurrency(_ line: String) -> Bool {
        let words = "kr|rs|rmb|rp|rm|tl|zł|kč|ft|lei|руб|грн|fr|chf|dh|dhs|sr|kd|bd|bs|q|đ|s/|ksh|tk|din|php|r(?=\\s?[0-9])|"
            + "euros?|pesos?|dollars?|bucks|rupees?|yen|yuan|baht|ringgit|rupiah|lira|liras|dirhams?|riyals?|rials?|dinars?|"
            + "shillings?|francs?|kronor|kroner|krona|krone|zloty|złoty|forint|koruna|leva|reais|rand|naira|cedis?|taka|dong|soles|quetzal(?:es)?|"
            + "col[oó]n(?:es)?|bolivianos?|guaran[ií]es|pounds?|quid|sterling"
        let capitals = regex("(?<![A-Za-z])[A-Z]{3}(?![A-Za-z])", caseInsensitive: false)?
            .matches(in: line, range: NSRange(line.startIndex..., in: line)) ?? []
        return capitals.contains { Range($0.range, in: line).map { isoCodes.contains(String(line[$0])) } == true }
            || line.firstMatch("(?<![A-Z])(?:\(codes.uppercased()))(?![A-Z])|Rs|(?i:(?<![a-z])(?:\(codes)|\(words))(?![a-z]))|\\p{Sc}|円|元|원") != nil
    }

    /// A number on a total line that is a count, a date, a code or digits that could be two numbers.
    private static func readsAsSomethingElse(_ number: Range<String.Index>, in line: String) -> Bool {
        let before = line[..<number.lowerBound].suffix(10).lowercased()
        // an amount never starts "03": that is a day or a month; and "Total 2 450.00" could be a count
        let leadingZero = line[number].firstMatch("^0[0-9]") != nil
        let spaced = line[number].contains { " \u{00A0}\u{202F}".contains($0) }
        return leadingZero || spaced || isPartOfADate(number, in: line) || isNotMoney(number, in: line) || isUnclearlyGrouped(number, in: line)
            || before.firstMatch("(?:qty|items?|x|pcs|guests?|pers\\.?|#|no\\.?)\\s*:?\\s*$|[0-9]\\s+$") != nil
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
            let hasDecimals = number.firstMatch("[.,][0-9]{\(max(digits, 1))}$") != nil
            guard hasDecimals == (digits > 0), !readsAsSomethingElse(range, in: line),
                  let value = decimal(number, fractionDigits: digits),
                  let money = PaymentAmount.money(value, currencyCode: localCurrency) else { return nil }
            return Located(money: money, range: range, isPlus: line[..<range.lowerBound].last == "+")
        }
    }

    /// "1,234.50", "1.234,50", "12,50", "12,5", "1.234", "1,00,000", "1 234,50" and "1'234.50" all read as people mean them.
    /// In a currency with three decimals, such as the Kuwaiti dinar, "12.500" is twelve and a half, as MinorUnitParser reads it.
    static func decimal(_ raw: String, fractionDigits: Int = 2) -> Decimal? {
        var number = raw.filter { !" \u{00A0}\u{202F}'’".contains($0) }
        // "45,-" or "1'250.–": a whole amount
        if let dash = number.last, dash == "-" || dash == "–" {
            number.removeLast()
            if let mark = number.last, mark == "," || mark == "." { number.removeLast() }
        }
        guard number.contains(where: \.isNumber) else { return nil }
        let lastComma = number.lastIndex(of: ","), lastDot = number.lastIndex(of: ".")
        if let last = [lastComma, lastDot].compactMap({ $0 }).max() {
            let mark = number[last], other: Character = mark == "," ? "." : ","
            // The last mark is the decimal one, unless it is the only kind and three digits follow it,
            // as in "1.234" or "1,234": then it groups thousands.
            let digitsAfter = number.distance(from: last, to: number.endIndex) - 1
            let threeDecimals = fractionDigits == 3 && mark == "." && lastComma == nil
            // "0.125" or "0,500" never groups thousands
            let leadingZero = number.hasPrefix("0") && number.dropFirst().first == mark
            // "KWD 9,750" could be 9.750 or 9,750 dinars
            if fractionDigits == 3, mark == ",", lastDot == nil, digitsAfter == 3, !leadingZero { return nil }
            if (lastComma != nil && lastDot != nil) || digitsAfter != 3 || threeDecimals || leadingZero {
                // more decimals than the currency has, as "$0.125", is a price per unit or a rate, not a payment
                guard number.filter({ $0 == mark }).count == 1, digitsAfter <= fractionDigits
                else { return nil }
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
                      lower.firstMatch("^(?:xx|(?:your|visa|mastercard|amex|card|checkout)\\b)|\\bending\\b") == nil,
                      name.contains(where: \.isLetter) else { continue }
                return name == name.uppercased() ? name.capitalized : name
            }
        }
        return nil
    }
}

extension String {
    /// The first match of a regular expression, as `range(of:options: .regularExpression)` finds it,
    /// with the pattern compiled once.
    func firstMatch(_ pattern: String, caseInsensitive: Bool = false) -> Range<Index>? {
        guard let regex = PaymentTextParser.regex(pattern, caseInsensitive: caseInsensitive),
              let match = regex.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return Range(match.range, in: self)
    }
}

extension Substring {
    /// A part of a string is searched as Foundation searches it, which can differ from a copy at its edges.
    func firstMatch(_ pattern: String, caseInsensitive: Bool = false) -> Range<Index>? {
        range(of: pattern, options: caseInsensitive ? [.regularExpression, .caseInsensitive] : .regularExpression)
    }
}
