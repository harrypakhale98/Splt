import Foundation
import SpltCore

/// An amount as a search can find it: "42.50", and also the way the person writes it, such as "42,50" in German.
enum AmountSearchText {
    static func texts(for amount: Money, locale: Locale = .current) -> [String] {
        let plain = amount.plainString(locale: posix)
        let mark = locale.decimalSeparator ?? "."
        guard mark != ".", plain.contains(".") else { return [plain] }
        return [plain, plain.replacingOccurrences(of: ".", with: mark)]
    }

    private static let posix = Locale(identifier: "en_US_POSIX")
}
