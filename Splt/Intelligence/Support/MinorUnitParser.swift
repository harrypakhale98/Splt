import Foundation
import SpltCore

/// Turns typed or recognised amounts such as "1,234.50" or "12,5" into integer minor units.
///
/// Money never passes through Double or Decimal here: the digits are read as text and scaled
/// by the currency's number of fraction digits.
enum MinorUnitParser {
    /// Number of digits after the decimal point for an ISO 4217 code (2 for USD, 0 for JPY).
    static func fractionDigits(for currencyCode: String) -> Int {
        Currency.minorUnitExponent(for: currencyCode)
    }

    /// Currencies written with a comma for decimals, so a point before three digits can only group thousands.
    private static let commaDecimals: Set<String> = [
        "ALL", "AMD", "ANG", "AOA", "ARS", "AWG", "AZN", "BAM", "BGN", "BOB", "BRL", "BYN", "COP", "CRC", "CVE", "CZK", "DKK",
        "DZD", "EUR", "GEL", "HUF", "IDR", "KGS", "KZT", "LAK", "MAD", "MDL", "MKD", "MZN", "NOK", "PLN", "RON", "RSD", "RUB",
        "SEK", "SRD", "STN", "TJS", "TMT", "TRY", "UAH", "UYU", "UZS", "VED", "VES"
    ]

    /// True for one point before exactly three digits in a currency that writes its decimals with a point: "$3.499" is
    /// a fuel price to one person and 3,499 to another.
    static func hasUnclearPoint(_ text: String, currencyCode: String) -> Bool {
        guard fractionDigits(for: currencyCode) == 2, !commaDecimals.contains(currencyCode.uppercased()) else { return false }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && !text.contains(",") && parts[1].filter(\.isNumber).count == 3
    }

    /// Reads an amount a person typed in this currency, with the marks of their region when it is given.
    /// Nil when what the point means can't be told, in every region.
    static func minorUnits(from text: String, currencyCode: String, locale: Locale? = nil) -> Int64? {
        guard !hasUnclearPoint(text, currencyCode: currencyCode) else { return nil }
        let digits = fractionDigits(for: currencyCode)
        guard let locale else { return minorUnits(from: text, fractionDigits: digits) }
        return minorUnits(from: text, fractionDigits: digits, locale: locale)
    }

    /// Reads a non-negative amount. Returns nil for anything that is not clearly a number.
    static func minorUnits(from text: String, fractionDigits: Int) -> Int64? {
        let allowedGroupMarks: Set<Character> = ["'", "\u{2019}", "\u{00A0}", "\u{202F}"]
        var cleaned = ""
        for character in text.trimmingCharacters(in: .whitespacesAndNewlines) {
            if character.isASCII, character.isNumber || character == "." || character == "," {
                cleaned.append(character)
            } else if allowedGroupMarks.contains(character) {
                continue
            } else {
                return nil
            }
        }
        guard cleaned.contains(where: \.isNumber) else { return nil }

        let (integerDigits, fractionPart) = split(cleaned, fractionDigits: fractionDigits) ?? ("", nil)
        guard !integerDigits.isEmpty || fractionPart != nil else { return nil }
        return compose(integerDigits: integerDigits, fractionPart: fractionPart ?? "", fractionDigits: fractionDigits)
    }

    /// Where an amount is written, which says how far its marks can be trusted.
    enum Source {
        /// Typed on this phone, so with its own marks.
        case typed
        /// Printed on a receipt, maybe one from another country. Its prices always print their decimals.
        case printed
    }

    /// Reads an amount with the marks this phone's region uses, as the amount field does. They only matter for one mark
    /// before exactly three digits: "12,500" Tunisian dinars is twelve and a half where the comma is the decimal
    /// mark, and thousands where it groups them. Nil when the two can't be told apart.
    static func minorUnits(from text: String, fractionDigits: Int, locale: Locale, source: Source = .typed) -> Int64? {
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let marks = plain.filter { $0 == "." || $0 == "," }
        guard marks.count == 1, let mark = marks.first, let index = plain.firstIndex(of: mark),
              plain[plain.index(after: index)...].filter(\.isNumber).count == 3 else {
            return minorUnits(from: text, fractionDigits: fractionDigits)
        }
        let whole = plain[..<index].filter(\.isNumber)
        // four digits before the mark are not grouped, so what follows is a fraction
        guard fractionDigits == 3 else {
            return whole.count > 3 ? nil : minorUnits(from: text, fractionDigits: fractionDigits)
        }
        let decimal = minorUnits(from: plain.replacingOccurrences(of: ",", with: "."), fractionDigits: 3)
        if whole.count > 3 || whole.first == "0" || String(mark) == Self.mark(locale.decimalSeparator) { return decimal }
        let groups = String(mark) == Self.mark(locale.groupingSeparator)
        if mark == "." { return groups && source == .typed ? nil : decimal }
        return groups && source == .typed ? minorUnits(from: text, fractionDigits: 3) : nil
    }

    /// A region's mark as it is typed on a plain keyboard: Arabic marks stand for the point and the comma.
    private static func mark(_ separator: String?) -> String? {
        switch separator {
        case "\u{066B}": "."
        case "\u{066C}": ","
        case let other: other
        }
    }

    private static func split(_ text: String, fractionDigits: Int) -> (String, String?)? {
        let separators = text.enumerated().filter { $0.element == "." || $0.element == "," }
        guard let last = separators.last else { return (text, nil) }

        let kinds = Set(separators.map(\.element))
        var decimalIndex: Int?

        if kinds.count == 2 {
            decimalIndex = last.offset
        } else if separators.count == 1 {
            let digitsAfter = text.count - last.offset - 1
            let isDot = last.element == "."
            if digitsAfter == 0 {
                decimalIndex = last.offset
            } else if fractionDigits == 0 {
                guard digitsAfter == 3, text.first != "0" else { return nil }
            } else if digitsAfter == 3 && !(fractionDigits == 3 && isDot) {
                guard text.first != "0" else { return nil }
                decimalIndex = nil
            } else if digitsAfter <= fractionDigits {
                decimalIndex = last.offset
            } else {
                return nil
            }
        } else {
            let groups = text.split(separator: last.element, omittingEmptySubsequences: false).dropFirst()
            // the last group has three digits, the ones before two or three: 1,234,567 or 1,23,456
            guard groups.last?.count == 3, groups.dropLast().allSatisfy({ (2...3).contains($0.count) }) else { return nil }
        }

        if let decimalIndex {
            let characters = Array(text)
            let integerPart = String(characters[..<decimalIndex]).filter(\.isNumber)
            let fraction = String(characters[(decimalIndex + 1)...]).filter(\.isNumber)
            guard fraction.count <= fractionDigits else { return nil }
            return (integerPart, fraction)
        }
        return (text.filter(\.isNumber), nil)
    }

    private static func compose(integerDigits: String, fractionPart: String, fractionDigits: Int) -> Int64? {
        let paddedFraction = fractionPart.padding(toLength: fractionDigits, withPad: "0", startingAt: 0)
        let digits = integerDigits + paddedFraction
        guard !digits.isEmpty, digits.count <= 17 else { return nil }
        guard let value = Int64(digits), value <= MoneyParser.maximumMinorUnits else { return nil }
        return value
    }
}
