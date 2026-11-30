import Foundation
import SpltCore

/// Friends sorted into the sections of the Friends tab.
struct FriendSections: Equatable, Sendable {
    var owesYou: [FriendSummary] = []
    var youOwe: [FriendSummary] = []
    /// Owes you in one currency and is owed in another, or owes you in one group and is owed the same in another.
    var mixed: [FriendSummary] = []
    var settled: [FriendSummary] = []
    private var isSearching = false

    init(summaries: [FriendSummary], leftOut: Set<PersonID> = [], query: String = "") {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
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
            case .settled: settled.append(summary)
            }
        }
    }

    var isEmpty: Bool { owesYou.isEmpty && youOwe.isEmpty && mixed.isEmpty && settled.isEmpty }
    var count: Int { owesYou.count + youOwe.count + mixed.count + settled.count }

    /// Settled friends fold away under their header while others still owe or are owed. A search
    /// shows them, and so does having no one else to show.
    var foldsSettled: Bool { !settled.isEmpty && !isSearching && count > settled.count }

    /// The open sections take headers only when there are two or more to tell apart. One alone is
    /// already named by the hero above it and by its rows, as open groups are.
    var titlesOpen: Bool { [owesYou, youOwe, mixed].filter { !$0.isEmpty }.count > 1 }
    /// Settled friends take a header only below someone who still owes or is owed.
    var titlesSettled: Bool { count > settled.count }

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

    private static func matches(_ name: String, _ word: String) -> Bool {
        name.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}
