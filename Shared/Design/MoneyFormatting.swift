import Foundation
import SpltCore

/// How Splt writes an amount, in the app and its widgets.
enum MoneyFormatting {
    /// The one minus sign the app shows, a real minus as wide as the plus rather than a hyphen.
    static let minus = "\u{2212}"

    /// Display only. Stored amounts stay in integer minor units.
    static func string(_ money: Money, locale: Locale = .current, showsSign: Bool = false) -> String {
        let text = magnitudeString(money, locale: locale)
        guard showsSign, money.minorUnits != 0 else { return text }
        return (money.minorUnits > 0 ? "+" : minus) + text
    }

    /// The amount without any sign.
    static func magnitudeString(_ money: Money, locale: Locale = .current) -> String {
        money.formattedMagnitude(locale: locale)
    }

    /// A total in each currency, joined: "€312.00 + £40.00".
    static func total(_ amounts: [Money], locale: Locale = .current) -> String {
        var sums: [String: Int64] = [:]
        for amount in amounts { sums[amount.currencyCode, default: 0] &+= amount.minorUnits }
        return sums.sorted { $0.key < $1.key }
            .map { magnitudeString(Money(minorUnits: $0.value, currencyCode: $0.key), locale: locale) }
            .joined(separator: " + ")
    }

    /// A signed balance in words, so VoiceOver says who owes whom instead of "plus" or "minus".
    static func spokenBalance(_ money: Money, locale: Locale = .current) -> String {
        let amount = magnitudeString(money, locale: locale)
        if money.minorUnits > 0 { return String(localized: "You're owed \(amount)") }
        if money.minorUnits < 0 { return String(localized: "You owe \(amount)") }
        return String(localized: "Settled up")
    }
}
