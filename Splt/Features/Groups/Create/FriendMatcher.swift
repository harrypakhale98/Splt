import Foundation
import SpltCore

/// Finds the friends a half-typed name could mean, so "ruc" offers Ruchita instead of making a
/// new person called Ruc.
enum FriendMatcher {
    /// How many suggestions show under the name field.
    static let limit = 3

    /// Friends whose name, or any word in it, starts with what was typed. Case and accents don't
    /// matter. The whole name comes first, then names that start with it, then ones where a later
    /// word does, each A to Z.
    static func matches(for query: String, in friends: [Person], limit: Int = limit) -> [Person] {
        let typed = fold(query)
        guard !typed.isEmpty else { return [] }
        let ranked = friends.compactMap { friend -> (rank: Int, person: Person)? in
            let name = fold(friend.name)
            if name == typed { return (0, friend) }
            if name.hasPrefix(typed) { return (1, friend) }
            if laterWordStarts(of: name).contains(where: { name[$0...].hasPrefix(typed) }) { return (2, friend) }
            return nil
        }
        return ranked
            .sorted {
                if $0.rank != $1.rank { return $0.rank < $1.rank }
                return $0.person.name.localizedStandardCompare($1.person.name) == .orderedAscending
            }
            .prefix(limit)
            .map(\.person)
    }

    /// True when the typed text is a friend's whole name, which already means that friend.
    static func isWholeName(_ query: String, of person: Person) -> Bool {
        let typed = fold(query)
        return !typed.isEmpty && fold(person.name) == typed
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Where each word after the first begins: after a space, a hyphen or an apostrophe.
    private static func laterWordStarts(of name: String) -> [String.Index] {
        var starts: [String.Index] = []
        var previous: Character?
        for index in name.indices {
            let character = name[index]
            if let previous, !character.isWhitespace, previous.isWhitespace || previous == "-" || previous == "'" {
                starts.append(index)
            }
            previous = character
        }
        return starts
    }
}
