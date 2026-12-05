import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Sync conflict notes")
struct SyncConflictNotesTests {
    /// An expense synced as Dinner, then retitled here, with the server's copy as it was before.
    private func editedHere(_ fixture: Fixture) throws -> (record: ExpenseRecord, server: SyncPayload) {
        let tracker = fixture.services.environment.tracker
        var expense = try fixture.addExpense("Dinner")
        let record = try #require(try ExpenseRecord.find(recordName: expense.id.rawValue.uuidString, in: tracker.context))
        let server = try #require(try tracker.payload(recordType: .expense, recordName: record.recordName))
        try tracker.markSynced(recordType: .expense, recordName: record.recordName, sentModifiedAt: record.modifiedAt, systemFields: Data([1]))
        expense.title = "Dinner in Lisbon"
        try fixture.services.expenses.update(expense)
        #expect(record.isDirty)
        return (record, server)
    }

    private func theirEdit(_ server: SyncPayload, by editor: PersonID, title: String, at date: Date) -> SyncPayload {
        var payload = server
        payload.modifiedAt = date
        payload.fields.set("title", title)
        payload.fields.set("editHistory", RecordCoding.encode([ExpenseEditEntry(date: date, editor: editor, changedFields: [.title])]))
        return payload
    }

    @Test func aChangeReplacedByANewerEditIsNoted() throws {
        let fixture = try Fixture()
        let (record, server) = try editedHere(fixture)
        let id = ExpenseID(rawValue: record.id)
        let notes = SyncConflictNotes()
        defer { notes.dismiss(id) }

        let theirs = theirEdit(server, by: fixture.sam.id, title: "Supper", at: record.modifiedAt.addingTimeInterval(60))
        #expect(try fixture.services.environment.tracker.applyRemote(theirs) == .replacedLocalChanges)
        let note = try #require(notes.note(for: id))
        #expect(note.kind == .replaced)
        #expect(note.title == "Supper")
        #expect(note.editor == fixture.sam.id)

        let model = ExpenseDetailModel(expenseID: id, services: fixture.services)
        #expect(model.conflictText == "Your change to Supper was replaced by Sam's newer edit.")
        model.dismissConflictNote()
        #expect(notes.note(for: id) == nil)
    }

    @Test func anOfflineEditThatBringsBackADeletedExpenseIsNoted() throws {
        let fixture = try Fixture()
        let (record, server) = try editedHere(fixture)
        let id = ExpenseID(rawValue: record.id)
        let notes = SyncConflictNotes()
        defer { notes.dismiss(id) }

        var deleted = server
        deleted.modifiedAt = record.modifiedAt.addingTimeInterval(-10)
        deleted.deletedAt = deleted.modifiedAt
        #expect(try fixture.services.environment.tracker.applyRemote(deleted) == .keptLocal)
        #expect(notes.note(for: id)?.kind == .revived)
    }

    @Test func aNewerVersionWithoutALocalEditLeavesNoNote() throws {
        let fixture = try Fixture()
        let tracker = fixture.services.environment.tracker
        let expense = try fixture.addExpense("Dinner")
        let record = try #require(try ExpenseRecord.find(recordName: expense.id.rawValue.uuidString, in: tracker.context))
        let server = try #require(try tracker.payload(recordType: .expense, recordName: record.recordName))
        // only bookkeeping waits here, no edit typed on this device
        tracker.recordBookkeeping(record)
        let theirs = theirEdit(server, by: fixture.sam.id, title: "Supper", at: record.modifiedAt.addingTimeInterval(60))
        var withHistory = theirs
        withHistory.fields.set("editHistory", RecordCoding.encode(record.history + [ExpenseEditEntry(date: theirs.modifiedAt, editor: fixture.sam.id, changedFields: [.title])]))
        #expect(try tracker.applyRemote(withHistory) == .replacedLocalChanges)
        #expect(SyncConflictNotes().note(for: expense.id) == nil)
    }
}
