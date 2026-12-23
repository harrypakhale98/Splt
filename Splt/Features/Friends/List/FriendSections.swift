import Foundation
import SpltCore

/// Friends sorted into the sections of the Friends tab.
struct FriendSections: Equatable, Sendable {
    var owesYou: [FriendSummary] = []
    var youOwe: [FriendSummary] = []
    /// Owes you in one currency and is owed in another, or owes you in one group and is owed the same in another.
    var mixed: [FriendSummary] = []
    /// Settled up within the last week: still shown among the others, so a payment just made is seen to land.
    var justSettled: [FriendSummary] = []
    /// Settled up longer ago. These fold away while anyone else is shown.
    var settled: [FriendSummary] = []
    private var isSearching = false

    /// How long a friend you settled up with stays among the others, as a settled group does.
    static let settledGrace: TimeInterval = 7 * 24 * 60 * 60

    init(summaries: [FriendSummary], leftOut: Set<PersonID> = [], query: String = "", now: Date = Date()) {
        let words = Self.words(in: query)
        isSearching = !words.isEmpty
        for summary in summaries where !leftOut.contains(summary.id) {
            guard words.allSatisfy({ Self.matches(summary.person.name, $0) }) else { continue }
            var direction = Self.direction(of: summary.balance)
            // owed in one group and owing in another, for amounts that cancel: money still goes both ways
            if direction == .settled, !summary.isSettled { direction = .mixed }
            switch direction {
            case .owed: owesYou.append(summary)
            case .owes: youOwe.append(summary)
            case .mixed: mixed.append(summary)
            case .settled:
                // nothing known to have moved between you counts as long ago
                if let last = summary.lastSharedDate, now.timeIntervalSince(last) <= Self.settledGrace {
                    justSettled.append(summary)
                } else {
                    settled.append(summary)
                }
            }
        }
    }

    var isEmpty: Bool { count == 0 }
    var count: Int { owesYou.count + youOwe.count + mixed.count + justSettled.count + settled.count }
    /// Everyone settled up, the newly settled first.
    var allSettled: [FriendSummary] { justSettled + settled }

    /// Friends settled up over a week ago fold away while anyone else is shown. A search shows them,
    /// and so does having no one else to show.
    var foldsSettled: Bool { !settled.isEmpty && !isSearching && count > settled.count }

    /// The open sections take headers only when there are two or more to tell apart. One alone is
    /// already named by the hero above it and by its rows, as open groups are.
    var titlesOpen: Bool { [owesYou, youOwe, mixed].filter { !$0.isEmpty }.count > 1 }
    /// Settled friends take a header only below someone who still owes or is owed.
    var titlesSettled: Bool { count > allSettled.count }

    enum Direction: Equatable, Sendable {
        case owed
        case owes
        case mixed
        case settled
    }

    static func direction(of balance: [Money]) -> Direction {
        let owed = balance.contains { $0.isPositive }
        let owes = balance.contains { $0.isNegative }
        switch (owed, owes) {
        case (true, true): return .mixed
        case (true, false): return .owed
        case (false, true): return .owes
        case (false, false): return .settled
        }
    }

    /// People whose name holds every word typed, in any case and without accents: the one way every list
    /// of friends searches. Nothing typed keeps them all.
    static func search(_ people: [Person], for query: String) -> [Person] {
        let words = words(in: query)
        return people.filter { person in words.allSatisfy { matches(person.name, $0) } }
    }

    private static func words(in query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func matches(_ name: String, _ word: String) -> Bool {
        name.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}
