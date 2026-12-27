import Foundation

/// What a written currency sign means. One table for the payment reader, quick add, receipts and search, so
/// "HK$200" is the same money everywhere. A sign several countries write, such as "$" or "Rs", means the
/// person's own currency when theirs is written that way.
enum CurrencySign {
    /// Countries that write "$" for their dollar.
    static let dollars: Set<String> = ["USD", "CAD", "AUD", "NZD", "SGD", "HKD", "MXN"]
    /// Countries that write "$" for their own peso or dollar, often with "." between thousands.
    static let pesos: Set<String> = [
        "CLP", "COP", "ARS", "UYU", "DOP", "CUP", "TWD", "JMD", "TTD", "BBD", "BSD", "BZD", "BMD", "KYD", "XCD", "FJD",
        "NAD", "LRD", "SRD", "GYD", "SBD", "BND", "MOP"
    ]
    /// Countries that write "Rs" for their own rupee.
    static let rupees: Set<String> = ["PKR", "LKR", "NPR", "MUR", "SCR"]
    /// Countries that write "kr" for their own krona or krone.
    static let kronor: Set<String> = ["SEK", "NOK", "DKK", "ISK"]

    /// Signs that name one currency, in lower case.
    private static let named: [String: String] = [
        "₹": "INR", "£": "GBP", "￡": "GBP", "€": "EUR", "₩": "KRW", "￦": "KRW", "rmb": "CNY", "円": "JPY",
        "₺": "TRY", "₱": "PHP", "฿": "THB", "₫": "VND", "₪": "ILS", "₽": "RUB", "₴": "UAH", "₦": "NGN", "₵": "GHS",
        "₡": "CRC", "₲": "PYG", "₸": "KZT", "₮": "MNT", "₭": "LAK", "₾": "GEL", "₼": "AZN", "৳": "BDT", "៛": "KHR",
        "֏": "AMD", "؋": "AFN",
        "us$": "USD", "u$s": "USD", "u$d": "USD", "a$": "AUD", "au$": "AUD", "s$": "SGD", "hk$": "HKD", "ca$": "CAD",
        "nz$": "NZD", "nt$": "TWD", "r$": "BRL", "mex$": "MXN", "mx$": "MXN", "ar$": "ARS", "col$": "COP", "rd$": "DOP",
        "$u": "UYU", "j$": "JMD", "tt$": "TTD", "bds$": "BBD", "bz$": "BZD", "ec$": "XCD", "fj$": "FJD", "n$": "NAD"
    ]

    /// Every "$" with a country's letters beside it, such as "hk$", in lower case and longest first.
    static let letteredDollars: [String] = (named.keys + ["c$"]).filter { $0.contains("$") }
        .sorted { ($1.count, $0) < ($0.count, $1) }

    /// The currency a sign means to someone whose own currency is `own`, or nil when that can't be told.
    static func code(for sign: String, own: String) -> String? {
        switch sign.lowercased() {
        case "$", "＄": dollars.contains(own) || pesos.contains(own) ? own : "USD"
        case "¥", "￥": own == "CNY" ? "CNY" : "JPY"
        case "rs", "rs.", "₨": rupees.contains(own) ? own : "INR"
        // the córdoba is written "C$" too
        case "c$": own == "NIO" ? "NIO" : "CAD"
        // "kr" is the krona or the krone: only the person's own
        case "kr", "kr.": kronor.contains(own) ? own : nil
        case let other: named[other]
        }
    }

    /// Whether a sign could stand for this currency, as "$" can for Canadian dollars and never for euros.
    static func couldMean(_ sign: String, _ code: String) -> Bool {
        switch sign.lowercased() {
        case "$", "＄": dollars.contains(code) || pesos.contains(code)
        case "¥", "￥": code == "JPY" || code == "CNY"
        case "rs", "rs.", "₨": code == "INR" || rupees.contains(code)
        case "c$": code == "CAD" || code == "NIO"
        case "kr", "kr.": kronor.contains(code)
        case let other: named[other] == code
        }
    }

    /// True for a sign that means different currencies to different people, so a code written beside it decides.
    static func isShared(_ sign: String) -> Bool {
        ["$", "＄", "¥", "￥", "rs", "rs.", "₨", "c$", "kr", "kr."].contains(sign.lowercased())
    }

    /// True for a character that is a currency sign of any country, known here or not.
    static func isSign(_ character: Character) -> Bool {
        character.unicodeScalars.first?.properties.generalCategory == .currencySymbol
    }
}
