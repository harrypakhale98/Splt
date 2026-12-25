import Foundation

extension String {
    /// The text on one line, with nothing hidden in it that changes how the words around it read. For a
    /// name or a title someone else wrote, before it goes into a question or a row. Line breaks and
    /// control characters become a space. Marks that can't be seen are taken out, above all the ones that
    /// turn the direction of text: they can make a name read as something else, or turn the rest of the
    /// sentence around. Letters written from right to left keep their own direction, and what joins the
    /// parts of an emoji or of a word in some scripts stays.
    var onOneLine: String {
        var line = String.UnicodeScalarView()
        for scalar in unicodeScalars where !scalar.isHiddenMark {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: line.append(" ")
            default: line.append(scalar)
            }
        }
        return String(line).split(separator: " ").joined(separator: " ")
    }
}

private extension Unicode.Scalar {
    /// A formatting character with nothing to see, except the joiners and the tags that make up flags.
    var isHiddenMark: Bool {
        switch value {
        case 0x200C, 0x200D, 0xE0020...0xE007F: false
        default: properties.isBidiControl || (properties.generalCategory == .format && properties.isDefaultIgnorableCodePoint)
        }
    }
}
