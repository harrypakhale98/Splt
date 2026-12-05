/// Cancels loops in direct debts.
///
/// When A owes B, B owes C and C owes A, the smallest of the three comes off all of them, which
/// leaves everyone's net where it was. Debts only ever shrink or go away, they never appear or
/// change direction. The result only depends on the debts, never on dictionary order, so every
/// device shows the same debts.
enum DebtCycles {
    /// What each debtor owes each creditor, in minor units, all positive.
    typealias Owed = [PersonID: [PersonID: Int64]]

    static func cancel(_ owed: Owed) -> Owed {
        var owed = owed
        while let cycle = firstCycle(in: owed) {
            let legs = cycle.indices.map { (cycle[$0], cycle[($0 + 1) % cycle.count]) }
            guard let smallest = legs.compactMap({ owed[$0.0]?[$0.1] }).min() else { break }
            for (debtor, creditor) in legs {
                let left = (owed[debtor]?[creditor] ?? 0) - smallest
                owed[debtor]?[creditor] = left == 0 ? nil : left
                if owed[debtor]?.isEmpty == true { owed[debtor] = nil }
            }
        }
        return owed
    }

    /// The first loop a depth-first search finds, walking people in id order. Each person owes the next,
    /// and the last owes the first.
    private static func firstCycle(in owed: Owed) -> [PersonID]? {
        var finished = Set<PersonID>()
        var path: [PersonID] = []
        var onPath = Set<PersonID>()

        func visit(_ person: PersonID) -> [PersonID]? {
            path.append(person)
            onPath.insert(person)
            for next in (owed[person] ?? [:]).keys.sorted() where !finished.contains(next) {
                if onPath.contains(next), let start = path.firstIndex(of: next) {
                    return Array(path[start...])
                }
                if let cycle = visit(next) { return cycle }
            }
            path.removeLast()
            onPath.remove(person)
            finished.insert(person)
            return nil
        }

        for person in owed.keys.sorted() where !finished.contains(person) {
            if let cycle = visit(person) { return cycle }
        }
        return nil
    }
}
