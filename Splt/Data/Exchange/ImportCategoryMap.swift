import SpltCore

/// Maps the category names in an imported CSV onto Splt's categories.
enum ImportCategoryMap {
    /// A keyword is a whole word or two in a row, and also matches its plural. One that ends in "*" is the start of a
    /// word, for a word with many endings: "grocer*" is grocery and groceries. A word that also starts
    /// other words is never one of those: "car" starts "card", and "bus" starts "business".
    private static let rules: [(keywords: [String], category: ExpenseCategory)] = [
        // before "food", so pet food is for the pet
        (["pet", "dog food", "cat food"], .pets),
        (["grocer*"], .groceries),
        (["liquor", "bar", "drink*", "coffee"], .drinks),
        (["dining", "restaurant", "food", "lunch", "dinner"], .dining),
        (["gas/fuel", "fuel", "petrol"], .fuel),
        (["taxi", "bus", "train", "transport*", "car", "parking", "bicycle", "uber"], .transport),
        (["plane", "flight", "travel*", "trip"], .travel),
        (["hotel", "lodging", "accommodation"], .lodging),
        (["rent*", "mortgage"], .rent),
        (["electric*", "heat", "heating", "water", "phone", "internet", "utilit*", "trash"], .utilities),
        (["entertainment", "movie", "music", "game", "sport"], .entertainment),
        (["household", "furniture", "cleaning", "maintenance", "home"], .home),
        (["medical", "health*"], .health),
        (["gift"], .gifts),
        (["cloth*", "shopping"], .shopping),
        (["education*", "school"], .education),
        (["subscription"], .subscriptions)
    ]

    static func category(for name: String) -> ExpenseCategory {
        let lowered = name.lowercased()
        if let exact = ExpenseCategory(rawValue: lowered) { return exact }
        let words = lowered.split { !$0.isLetter }.map(String.init)
        let terms = words + zip(words, words.dropFirst()).map { "\($0) \($1)" }
        for rule in rules where rule.keywords.contains(where: { keyword in terms.contains { matches(keyword, $0) } }) {
            return rule.category
        }
        return .general
    }

    private static func matches(_ keyword: String, _ word: String) -> Bool {
        if keyword.hasSuffix("*") { return word.hasPrefix(keyword.dropLast()) }
        if word == keyword { return true }
        let takesES = ["s", "x", "z", "ch", "sh"].contains { keyword.hasSuffix($0) }
        return word == keyword + (takesES ? "es" : "s")
    }
}
