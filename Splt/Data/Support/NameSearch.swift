import Foundation

/// How a friend or group is found by name, in the app and by Siri and Shortcuts: the name holds every word typed,
/// in any order and any case, without accents.
enum NameSearch {
    static func words(in query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// No words match every name.
    static func matches(_ name: String, _ words: [String]) -> Bool {
        words.allSatisfy { name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}
