import SpltCore

struct ImportWarning: Hashable, Sendable {
    /// The line in the file, counting the header as line 1.
    var line: Int
    var message: String
}

/// What a group's CSV export contains once read.
struct GroupCSVImport: Sendable {
    /// Member names in column order. A repeated name gets a number, such as "Sam (2)".
    var memberNames: [String]
    /// The person for each member name. Names that matched a known person reuse their id.
    var members: [String: PersonID]
    var expenses: [Expense]
    var payments: [Payment]
    var warnings: [ImportWarning]
}
