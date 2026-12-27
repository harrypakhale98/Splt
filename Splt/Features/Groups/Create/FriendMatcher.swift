import Foundation
import SpltCore

/// Finds the friends a half-typed name could mean, so "ruc" offers Ruchita instead of making a
/// new person called Ruc.
enum FriendMatcher {
    /// How many suggestions show under the name field.
    static let limit = 3

    /// Friends whose name, or any word in it, starts with what was typed. Case, accents and extra spaces don't
    /// matter. The whole name comes first, then names that start with it, then ones where a later
    /// word does, each A to Z. People with the same name keep the order of `friends`.
    static func matches(for query: String, in friends: [Person], limit: Int = limit) -> [Person] {
        let typed = query.tidied.matchKey
        guard !typed.isEmpty else { return [] }
        let ranked = friends.enumerated().compactMap { offset, friend -> (rank: Int, name: String, offset: Int, person: Person)? in
            let name = friend.name.tidied.matchKey
            if name == typed { return (0, name, offset, friend) }
            if name.hasPrefix(typed) { return (1, name, offset, friend) }
            if laterWordStarts(of: name).contains(where: { name[$0...].hasPrefix(typed) }) { return (2, name, offset, friend) }
            return nil
        }
        return ranked
            .sorted {
                if $0.rank != $1.rank { return $0.rank < $1.rank }
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.offset < $1.offset : order == .orderedAscending
            }
            .prefix(limit)
            .map(\.person)
    }

    /// True when the typed text is a friend's whole name, which already means that friend.
    static func isWholeName(_ query: String, of person: Person) -> Bool {
        let typed = query.tidied.matchKey
        return !typed.isEmpty && person.name.tidied.matchKey == typed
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
