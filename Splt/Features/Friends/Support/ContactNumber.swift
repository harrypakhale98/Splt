import Foundation

/// Phone numbers as Contacts stores them: with any spacing and punctuation, invisible marks around a
/// pasted number, and sometimes an extension after a pause ("555-0100,,12") or an "ext.".
enum ContactNumber {
    /// The number to reach someone on, as it is written but without an extension or invisible marks.
    static func main(_ text: String) -> String {
        var visible = text
        visible.unicodeScalars.removeAll { $0.properties.generalCategory == .format }
        // the space keeps a username that ends like an extension whole
        let end = visible.firstRange(of: /[,;#]|\s+(?i:ext|x)\.?\s*\d+\s*$/)?.lowerBound ?? visible.endIndex
        let number = visible[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        // a code dialed first, as in "#31#", leaves nothing before it
        return number.isEmpty ? visible.trimmingCharacters(in: .whitespacesAndNewlines) : number
    }

    /// Digits only, with a plus in front if one comes before them, as in
    /// "(+44) 7700". Nil for anything that isn't a phone number, such as an email address or a username.
    static func dialable(_ text: String) -> String? {
        let number = main(text)
        guard number.allSatisfy({ $0.isWholeNumber || $0.isWhitespace || "+()-./\u{2010}\u{2011}\u{2012}\u{2013}".contains($0) }) else { return nil }
        let digits = number.compactMap(\.wholeNumberValue).map(String.init).joined()
        guard digits.count >= 7 else { return nil }
        return (number.prefix(while: { !$0.isWholeNumber }).contains("+") ? "+" : "") + digits
    }
}
