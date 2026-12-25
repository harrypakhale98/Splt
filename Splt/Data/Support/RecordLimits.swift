import Foundation

/// How much text one field keeps. A CloudKit record holds about a megabyte and a record that does not
/// fit can never upload, so a pasted book is cut here, well above anything typed on purpose.
enum RecordLimits {
    static let name = 500
    static let text = 10_000
    /// The most of a text that is drawn, in UTF-16 units. Text layout refuses a paragraph of more than 10,240,
    /// and on iOS 26.0 that ends the app when the paragraph is Arabic or mixes writing directions.
    static let drawn = PasteGuard.drawn
}

extension String {
    func limited(to characters: Int) -> String {
        // bytes are cheap to count and never fewer than characters
        utf8.count <= characters ? self : String(prefix(characters))
    }

    /// The text, or as much of its start as is safe to draw. See `RecordLimits.drawn`.
    var drawable: String { cut(toUnits: RecordLimits.drawn) }

    /// A title or name out of a record. Older versions synced them uncut, and one character can hold any
    /// number of accents, so both are counted.
    var fittedName: String { limited(to: RecordLimits.name).drawable }
}
