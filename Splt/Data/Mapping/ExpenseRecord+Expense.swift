import Foundation
import SpltCore

extension Expense {
    /// Reads an expense from its record. Throws `DataError.corruptRecord` if a stored blob cannot be decoded.
    init(_ record: ExpenseRecord) throws {
        let payers: [PersonID: Money]
        let split: SplitDefinition
        do {
            payers = try RecordCoding.decodeKept([PersonID: Money].self, from: record.payersData)
            split = try RecordCoding.decodeKept(SplitDefinition.self, from: record.splitData).withFittedItemNames
        } catch {
            throw DataError.corruptRecord("expense \(record.recordName)")
        }
        self.init(
            id: ExpenseID(rawValue: record.id),
            groupID: record.groupID.map { GroupID(rawValue: $0) },
            title: record.title.fittedName,
            total: Money(minorUnits: record.totalMinorUnits, currencyCode: record.currencyCode),
            date: record.date,
            category: ExpenseCategory(rawValue: record.categoryRaw) ?? .other,
            payers: payers,
            split: split,
            note: record.note,
            deletedAt: record.deletedAt
        )
    }
}

extension SplitDefinition {
    /// The items' names are stored inside the split, so they are cut here, as the title is.
    var withFittedItemNames: SplitDefinition {
        guard case .itemized(var itemized) = self,
              itemized.items.contains(where: { $0.name.utf8.count > RecordLimits.name }) else { return self }
        for index in itemized.items.indices { itemized.items[index].name = itemized.items[index].name.fittedName }
        return .itemized(itemized)
    }
}

extension ExpenseRecord {
    convenience init(_ expense: Expense, extras: ExpenseExtras = ExpenseExtras(), createdBy: PersonID? = nil, createdAt: Date = Date()) {
        self.init(
            id: expense.id.rawValue,
            groupID: expense.groupID?.rawValue,
            title: expense.title,
            totalMinorUnits: expense.total.minorUnits,
            currencyCode: expense.total.currencyCode,
            date: expense.date,
            categoryRaw: expense.category.rawValue,
            payersData: RecordCoding.encode(expense.payers),
            splitData: RecordCoding.encode(expense.split),
            note: expense.note,
            createdAt: createdAt
        )
        deletedAt = expense.deletedAt
        createdByID = createdBy?.rawValue
        apply(extras)
    }

    /// Copies the core fields. The tombstone is not touched: deleting goes through the repository.
    func update(from expense: Expense) {
        groupID = expense.groupID?.rawValue
        zoneName = groupID?.uuidString
        title = expense.title
        totalMinorUnits = expense.total.minorUnits
        currencyCode = expense.total.currencyCode
        date = expense.date
        // a category from a newer version reads as other here, so other keeps what is stored
        if expense.category != .other || ExpenseCategory(rawValue: categoryRaw) != nil {
            categoryRaw = expense.category.rawValue
        }
        payersData = RecordCoding.encode(expense.payers)
        splitData = RecordCoding.encode(expense.split)
        note = expense.note
    }

    var extras: ExpenseExtras {
        ExpenseExtras(
            receiptFileName: receiptFileName,
            location: latitude.flatMap { latitude in
                longitude.map { ExpenseLocation(name: locationName, latitude: latitude, longitude: $0) }
            },
            recurrence: recurrenceData.flatMap { try? RecordCoding.decode(RecurrenceRule.self, from: $0) },
            recurringExpenseID: recurringExpenseID
        )
    }

    func apply(_ extras: ExpenseExtras) {
        receiptFileName = extras.receiptFileName
        locationName = extras.location?.name
        latitude = extras.location?.latitude
        longitude = extras.location?.longitude
        recurrenceData = extras.recurrence.map { RecordCoding.encode($0) }
        recurringExpenseID = extras.recurringExpenseID
    }

    var history: [ExpenseEditEntry] {
        get { ExpenseEditHistory.entries(in: editHistoryData) }
        set { editHistoryData = RecordCoding.encode(newValue) }
    }

    /// Adds one edit without rewriting the ones already stored, which may come from a newer version.
    func appendHistory(_ entry: ExpenseEditEntry) {
        editHistoryData = ExpenseEditHistory.appending(entry, to: editHistoryData)
    }

    var details: ExpenseDetails {
        ExpenseDetails(
            extras: extras, history: history, createdAt: createdAt,
            createdBy: createdByID.map { PersonID(rawValue: $0) }, modifiedAt: modifiedAt
        )
    }
}
