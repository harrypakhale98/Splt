import Foundation
import SpltCore

/// Who paid for an expense, in the one wording every row and screen uses.
enum ExpenseSummary {
    static func payerText(_ payers: [PersonID: Money], currentPerson: PersonID?, names: [PersonID: String]) -> String {
        let ordered = payers.keys.sorted()
        func name(_ id: PersonID) -> String {
            if id == currentPerson { return String(localized: "You") }
            return names[id] ?? String(localized: "Someone")
        }
        switch ordered.count {
        case 0:
            return String(localized: "Nobody paid")
        case 1:
            let who = name(ordered[0])
            return ordered[0] == currentPerson ? String(localized: "You paid") : String(localized: "\(who) paid")
        case 2:
            // you come first, so the sentence never has a capital You in the middle
            if let other = ordered.first(where: { $0 != currentPerson }), ordered.contains(where: { $0 == currentPerson }) {
                let name = name(other)
                return String(localized: "You and \(name) paid")
            }
            let first = name(ordered[0]), second = name(ordered[1])
            return String(localized: "\(first) and \(second) paid")
        default:
            let count = ordered.count
            return String(localized: "\(count) people paid")
        }
    }
}
