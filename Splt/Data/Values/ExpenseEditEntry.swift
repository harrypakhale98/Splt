import Foundation
import SpltCore

enum ExpenseField: String, Hashable, Sendable, Codable, CaseIterable {
    case title
    case total
    case date
    case category
    case payers
    case split
    case note
    case group
    case receipt
    case location
    case recurrence
}

/// One edit in an expense's history.
struct ExpenseEditEntry: Hashable, Sendable, Codable, Identifiable {
    var id: UUID
    var date: Date
    var editor: PersonID?
    var changedFields: [ExpenseField]
    /// Fields named by a newer version of the app that this one doesn't know. Kept so writing the
    /// entry back never drops them for the phones that do.
    var otherFields: [String] = []
    /// The values before the edit, kept for the two fields people look for first.
    var previousTitle: String?
    var previousTotal: Money?

    init(
        id: UUID = UUID(),
        date: Date,
        editor: PersonID? = nil,
        changedFields: [ExpenseField],
        previousTitle: String? = nil,
        previousTotal: Money? = nil
    ) {
        self.id = id
        self.date = date
        self.editor = editor
        self.changedFields = changedFields
        self.previousTitle = previousTitle
        self.previousTotal = previousTotal
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, editor, changedFields, previousTitle, previousTotal
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        date = try container.decode(Date.self, forKey: .date)
        editor = try? container.decodeIfPresent(PersonID.self, forKey: .editor)
        let names = (try? container.decodeIfPresent([String].self, forKey: .changedFields)) ?? []
        changedFields = names.compactMap(ExpenseField.init(rawValue:))
        otherFields = names.filter { ExpenseField(rawValue: $0) == nil }
        previousTitle = try? container.decodeIfPresent(String.self, forKey: .previousTitle)
        previousTotal = try? container.decodeIfPresent(Money.self, forKey: .previousTotal)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(date, forKey: .date)
        try container.encodeIfPresent(editor, forKey: .editor)
        try container.encode(changedFields.map(\.rawValue) + otherFields, forKey: .changedFields)
        try container.encodeIfPresent(previousTitle, forKey: .previousTitle)
        try container.encodeIfPresent(previousTotal, forKey: .previousTotal)
    }
}

/// An expense's edit history as it is stored, shared with every version of the app in a group.
enum ExpenseEditHistory {
    /// Every entry this version can read. One it can't read is skipped, not the whole history.
    static func entries(in data: Data) -> [ExpenseEditEntry] {
        guard let items = try? RecordCoding.decode([Lenient].self, from: data) else { return [] }
        return items.compactMap(\.entry)
    }

    /// The stored history with `entry` added at the end. The entries already there are kept as they
    /// are, so ones written by a newer version keep what this version doesn't know.
    static func appending(_ entry: ExpenseEditEntry, to data: Data) -> Data {
        let added = RecordCoding.encode(entry)
        if let stored = (try? JSONSerialization.jsonObject(with: data)) as? [Any],
           let object = try? JSONSerialization.jsonObject(with: added),
           let joined = try? JSONSerialization.data(withJSONObject: stored + [object], options: [.sortedKeys]) {
            return joined
        }
        // nothing readable is stored, so the new entry starts the history
        return RecordCoding.encode([entry])
    }

    private struct Lenient: Decodable {
        let entry: ExpenseEditEntry?
        init(from decoder: any Decoder) throws {
            entry = try? ExpenseEditEntry(from: decoder)
        }
    }
}

/// Everything stored about an expense that `SpltCore.Expense` does not model.
struct ExpenseDetails: Hashable, Sendable {
    var extras: ExpenseExtras
    var history: [ExpenseEditEntry]
    var createdAt: Date
    var createdBy: PersonID?
    var modifiedAt: Date
}
