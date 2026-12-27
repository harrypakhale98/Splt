import Foundation
import SpltCore
import SwiftData

@MainActor
final class SwiftDataExpenseRepository: ExpenseRepository {
    private let env: RepositoryContext

    init(_ env: RepositoryContext) {
        self.env = env
    }

    func expenses(in group: GroupID, includeDeleted: Bool) throws -> [Expense] {
        try env.expenses(inGroup: group, includeDeleted: includeDeleted)
    }

    func expenses(ids: Set<ExpenseID>) throws -> [Expense] {
        guard !ids.isEmpty else { return [] }
        let raw = ids.map(\.rawValue)
        let descriptor = FetchDescriptor<ExpenseRecord>(predicate: #Predicate { raw.contains($0.id) })
        return try env.context.fetch(descriptor).compactMap { try? Expense($0) }
    }

    func deletedExpenses(ids: Set<ExpenseID>) throws -> [Expense] {
        guard !ids.isEmpty else { return [] }
        let raw = ids.map(\.rawValue)
        let descriptor = FetchDescriptor<ExpenseRecord>(predicate: #Predicate { raw.contains($0.id) && $0.deletedAt != nil })
        return try env.context.fetch(descriptor).compactMap { try? Expense($0) }
    }

    func storedCount(in group: GroupID) throws -> Int {
        let gid: UUID? = group.rawValue
        return try env.context.fetchCount(FetchDescriptor<ExpenseRecord>(
            predicate: #Predicate { $0.groupID == gid && $0.deletedAt == nil }
        ))
    }

    func expenses(in groups: Set<GroupID>, dated window: Range<Date>) throws -> [Expense] {
        let start = window.lowerBound, end = window.upperBound
        // the date is indexed, so only the window is read; the group is checked on the few rows that come back
        let records = try env.context.fetch(FetchDescriptor<ExpenseRecord>(
            predicate: #Predicate { $0.deletedAt == nil && $0.date >= start && $0.date < end }
        ))
        return records.compactMap { record in
            guard let group = record.groupID, groups.contains(GroupID(rawValue: group)) else { return nil }
            return try? Expense(record)
        }
    }

    /// Only groups whose ledger has both of you on some entry can hold a shared expense, and the cached ledgers say
    /// which those are, so the rest of the store is never read. Expenses outside any group are always looked at.
    func sharedExpenses(with friend: PersonID) throws -> [Expense] {
        guard let me = try env.currentUser()?.personID else { return [] }
        var records: [ExpenseRecord] = []
        for group in try env.allGroups() {
            let people = try env.ledger(forGroup: group.id).people
            guard people.contains(me), people.contains(friend) else { continue }
            let gid: UUID? = group.id.rawValue
            records += try env.context.fetch(FetchDescriptor<ExpenseRecord>(
                predicate: #Predicate { $0.groupID == gid && $0.deletedAt == nil }
            ))
        }
        records += try env.context.fetch(FetchDescriptor<ExpenseRecord>(
            predicate: #Predicate { $0.groupID == nil && $0.deletedAt == nil }
        ))
        // each stored value is read once: reading a model's properties inside a sort comparison is slow
        let shared = records.compactMap { record -> (expense: Expense, createdAt: Date)? in
            guard let expense = try? Expense(record) else { return nil }
            let participants = expense.participants
            guard participants.contains(me), participants.contains(friend) else { return nil }
            return (expense, record.createdAt)
        }
        return shared
            .sorted { ($0.expense.date, $0.createdAt) > ($1.expense.date, $1.createdAt) }
            .map(\.expense)
    }

    func expense(id: ExpenseID) throws -> Expense? {
        try env.expenseRecord(id).map(Expense.init)
    }

    func details(id: ExpenseID) throws -> ExpenseDetails? {
        try env.expenseRecord(id)?.details
    }

    func dateAdded(ids: Set<ExpenseID>) throws -> [ExpenseID: Date] {
        guard !ids.isEmpty else { return [:] }
        let raw = ids.map(\.rawValue)
        let records = try env.context.fetch(FetchDescriptor<ExpenseRecord>(predicate: #Predicate { raw.contains($0.id) }))
        return Dictionary(records.map { (ExpenseID(rawValue: $0.id), $0.createdAt) }, uniquingKeysWith: { first, _ in first })
    }

    func add(_ expense: Expense, extras: ExpenseExtras) throws {
        try insert(expense, extras: extras, logsActivity: true)
        try env.save()
    }

    /// Stores an expense without saving. Importers pass `logsActivity: false` and write one summary entry instead.
    func insert(_ expense: Expense, extras: ExpenseExtras, logsActivity: Bool) throws {
        let expense = Self.fitted(expense)
        guard let groupID = expense.groupID else { throw DataError.missingGroup }
        guard try env.groupRecord(groupID) != nil else { throw DataError.notFound("group \(groupID)") }
        try Self.validate(expense)
        guard try env.expenseRecord(expense.id) == nil else { throw DataError.alreadyExists("expense \(expense.id)") }
        let me = try env.currentUser()?.personID
        let record = ExpenseRecord(expense, extras: extras, createdBy: me, createdAt: env.now())
        env.context.insert(record)
        env.tracker.recordEdit(record)
        if logsActivity {
            try env.log(.expenseAdded(Self.reference(expense)), groupID: groupID, actor: me)
        }
    }

    /// Stores many expenses without saving or logging. Everything is checked first, with a handful
    /// of queries instead of one per expense, so a bad row leaves the store untouched.
    func insertBatch(_ expenses: [Expense], extras: ExpenseExtras = ExpenseExtras(), createdBy: PersonID?) throws {
        let expenses = expenses.map(Self.fitted)
        var knownGroups = Set<GroupID>()
        var seen = Set<ExpenseID>()
        for expense in expenses {
            guard let groupID = expense.groupID else { throw DataError.missingGroup }
            if knownGroups.insert(groupID).inserted, try env.groupRecord(groupID) == nil {
                throw DataError.notFound("group \(groupID)")
            }
            try Self.validate(expense)
            guard seen.insert(expense.id).inserted else { throw DataError.alreadyExists("expense \(expense.id)") }
        }
        let existing = try env.existingExpenseIDs(among: expenses.map(\.id.rawValue))
        if let clash = expenses.first(where: { existing.contains($0.id.rawValue) }) {
            throw DataError.alreadyExists("expense \(clash.id)")
        }
        let created = env.now()
        for expense in expenses {
            let record = ExpenseRecord(expense, extras: extras, createdBy: createdBy, createdAt: created)
            env.context.insert(record)
            env.tracker.recordEdit(record)
        }
    }

    func update(_ expense: Expense, extras: ExpenseExtras?, editID: UUID?) throws {
        let expense = Self.fitted(expense)
        guard let record = try env.expenseRecord(expense.id), record.deletedAt == nil else {
            throw DataError.notFound("expense \(expense.id)")
        }
        guard let groupID = expense.groupID else { throw DataError.missingGroup }
        try Self.validate(expense)
        let old = try Expense(record)
        let oldExtras = record.extras
        let newExtras = extras ?? oldExtras
        let changes = ExpenseDiff.changes(from: old, to: expense, oldExtras: oldExtras, newExtras: newExtras)
        let changed = changes.map(\.field)
        guard !changed.isEmpty else { return }

        env.tracker.noteBalanceChange(type: .expense, zone: record.zoneName)
        let me = try env.currentUser()?.personID
        // The history inside the expense is what version 1.0 shows. The activity entry carries the
        // full change and shares the entry's id, so the detail screen shows each edit once.
        let editID = editID ?? UUID()
        let entry = ExpenseEditEntry(
            id: editID,
            date: env.now(),
            editor: me,
            changedFields: changed,
            previousTitle: changed.contains(.title) ? old.title : nil,
            previousTotal: changed.contains(.total) ? old.total : nil
        )
        record.update(from: expense)
        record.apply(newExtras)
        record.appendHistory(entry)
        env.tracker.recordEdit(record)
        var reference = Self.reference(expense)
        reference.changes = ExpenseChanges(changes)
        if try ActivityRecord.find(recordName: editID.uuidString, in: env.context) == nil {
            try env.log(.expenseEdited(reference), groupID: groupID, actor: me, id: editID)
        }
        try env.save()
    }

    func edits(of id: ExpenseID) throws -> [ActivityEntry] {
        let kind = ActivityKind.expenseEdited.rawValue
        let descriptor = FetchDescriptor<ActivityRecord>(
            predicate: #Predicate { $0.kindRaw == kind && $0.deletedAt == nil },
            sortBy: [SortDescriptor(\.createdAt)]
        )
        // only events that mention the expense are decoded
        let marker = Data(id.rawValue.uuidString.utf8)
        return try env.context.fetch(descriptor)
            .filter { $0.eventData.range(of: marker) != nil }
            .compactMap(ActivityEntry.init)
            .filter { entry in
                if case .expenseEdited(let reference) = entry.event { return reference.id == id }
                return false
            }
    }

    func delete(id: ExpenseID) throws {
        guard let record = try env.expenseRecord(id) else { throw DataError.notFound("expense \(id)") }
        guard record.deletedAt == nil else { return }
        let expense = try Expense(record)
        env.tracker.softDelete(record)
        try env.log(.expenseDeleted(Self.reference(expense)), groupID: expense.groupID)
        try env.save()
    }

    func restore(id: ExpenseID) throws {
        guard let record = try env.expenseRecord(id) else { throw DataError.notFound("expense \(id)") }
        guard record.deletedAt != nil else { return }
        // read first, so one this version can't read is left deleted
        let expense = try Expense(record)
        env.tracker.restore(record)
        try env.log(.expenseRestored(Self.reference(expense)), groupID: expense.groupID)
        try env.save()
    }

    func takeBack(id: ExpenseID) throws {
        guard let record = try env.expenseRecord(id) else { throw DataError.notFound("expense \(id)") }
        // one deleted some other way has said so in Activity, and that stays
        guard record.deletedAt == nil else { return }
        // read first, so a read that fails leaves nothing changed
        let rows = try storyRows(of: id)
        env.tracker.softDelete(record)
        // A row that already reached iCloud is deleted there, which takes it off every phone and out of their
        // unread counts. One still waiting to be sent is dropped here, and if its upload is on its way, sync
        // deletes what the server accepted (`SyncStoreAdapter.didSend`).
        for row in rows {
            env.tracker.tombstone(row)
        }
        try env.save()
    }

    /// The live activity rows that tell an expense's own story: added, edited, deleted and restored. A comment
    /// on it is the comment's row, and is not one of them.
    private func storyRows(of id: ExpenseID) throws -> [ActivityRecord] {
        let kinds = [ActivityKind.expenseAdded, .expenseEdited, .expenseDeleted, .expenseRestored].map(\.rawValue)
        let descriptor = FetchDescriptor<ActivityRecord>(
            predicate: #Predicate { kinds.contains($0.kindRaw) && $0.deletedAt == nil }
        )
        // only events that mention the expense are decoded
        let marker = Data(id.rawValue.uuidString.utf8)
        return try env.context.fetch(descriptor).filter { record in
            guard record.eventData.range(of: marker) != nil, let entry = ActivityEntry(record) else { return false }
            switch entry.event {
            case .expenseAdded(let reference), .expenseEdited(let reference), .expenseDeleted(let reference),
                 .expenseRestored(let reference):
                return reference.id == id
            default:
                return false
            }
        }
    }

    func duplicates(of expense: Expense, withinDays days: Int) throws -> [Expense] {
        guard let groupID = expense.groupID else { return [] }
        let gid: UUID? = groupID.rawValue
        let units = expense.total.minorUnits
        let currency = expense.total.currencyCode
        let descriptor = FetchDescriptor<ExpenseRecord>(
            predicate: #Predicate {
                $0.groupID == gid && $0.deletedAt == nil && $0.totalMinorUnits == units && $0.currencyCode == currency
            },
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        let window = TimeInterval(max(days, 0)) * 86_400
        return try env.context.fetch(descriptor)
            .filter { $0.id != expense.id.rawValue }
            .filter { abs($0.date.timeIntervalSince(expense.date)) <= window }
            .filter { TitleSimilarity.areSimilar($0.title, expense.title) }
            .compactMap { try? Expense($0) }
    }

    private static func fitted(_ expense: Expense) -> Expense {
        var expense = expense
        expense.title = expense.title.limited(to: RecordLimits.name)
        expense.note = expense.note.limited(to: RecordLimits.text)
        return expense
    }

    private static func validate(_ expense: Expense) throws {
        do {
            try expense.validate()
        } catch let error as ExpenseError {
            throw DataError.invalidExpense(error)
        }
    }

    static func reference(_ expense: Expense) -> ExpenseReference {
        ExpenseReference(id: expense.id, title: expense.title, amount: expense.total)
    }
}
