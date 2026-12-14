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
        let notes = fixture.services.conflictNotes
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
        let notes = fixture.services.conflictNotes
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
        #expect(fixture.services.conflictNotes.note(for: expense.id) == nil)
    }

    // MARK: Payments

    /// A payment from Sam to me, synced, with the server's copy as it was then.
    private func syncedPayment(_ fixture: Fixture) throws -> (record: PaymentRecord, server: SyncPayload) {
        let tracker = fixture.services.environment.tracker
        let payment = Payment(
            groupID: fixture.group.id, payer: fixture.sam.id, receiver: fixture.me.id, amount: usdAmount(500), date: fixture.clock.start
        )
        try fixture.services.payments.record(payment)
        let record = try #require(try PaymentRecord.find(recordName: payment.id.rawValue.uuidString, in: tracker.context))
        let server = try #require(try tracker.payload(recordType: .payment, recordName: record.recordName))
        try tracker.markSynced(recordType: .payment, recordName: record.recordName, sentModifiedAt: record.modifiedAt, systemFields: Data([1]))
        return (record, server)
    }

    @Test func anUndoReplacedByANewerEditIsNotedOnThePayment() throws {
        let fixture = try Fixture()
        let (record, server) = try syncedPayment(fixture)
        let id = PaymentID(rawValue: record.id)
        let notes = fixture.services.conflictNotes
        defer { notes.dismiss(id) }
        try fixture.services.payments.undo(id: id)

        var theirs = server
        theirs.modifiedAt = record.modifiedAt.addingTimeInterval(60)
        theirs.fields.set("note", "Cash")
        #expect(try fixture.services.environment.tracker.applyRemote(theirs) == .replacedLocalChanges)
        #expect(notes.note(for: id)?.kind == .replaced)

        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        #expect(model.conflictText(for: id) == "Your change to this payment was replaced by a newer edit.")
        model.dismissConflictNote(for: id)
        #expect(model.conflictText(for: id) == nil)
        #expect(notes.note(for: id) == nil)
    }

    @Test func aRestoreThatBringsBackAnUndonePaymentIsNoted() throws {
        let fixture = try Fixture()
        let (record, _) = try syncedPayment(fixture)
        let id = PaymentID(rawValue: record.id)
        let notes = fixture.services.conflictNotes
        defer { notes.dismiss(id) }
        let tracker = fixture.services.environment.tracker
        try fixture.services.payments.undo(id: id)
        let undone = try #require(try tracker.payload(recordType: .payment, recordName: record.recordName))
        try tracker.markSynced(recordType: .payment, recordName: record.recordName, sentModifiedAt: record.modifiedAt, systemFields: Data([1]))
        try fixture.services.payments.restore(id: id)

        #expect(try tracker.applyRemote(undone) == .keptLocal)
        #expect(notes.note(for: id)?.kind == .revived)
        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        #expect(model.conflictText(for: id) == "This payment was undone on another device, but your change brought it back.")
    }

    @Test func aChangeLostToANewerUndoIsNoted() throws {
        let fixture = try Fixture()
        let (record, server) = try syncedPayment(fixture)
        let id = PaymentID(rawValue: record.id)
        let notes = fixture.services.conflictNotes
        defer { notes.dismiss(id) }
        let tracker = fixture.services.environment.tracker
        // undone and restored here, so a change waits to be sent
        try fixture.services.payments.undo(id: id)
        try fixture.services.payments.restore(id: id)
        #expect(record.isDirty)

        var deleted = server
        deleted.modifiedAt = record.modifiedAt.addingTimeInterval(60)
        deleted.deletedAt = deleted.modifiedAt
        #expect(try tracker.applyRemote(deleted) == .replacedLocalChanges)
        #expect(notes.note(for: id)?.kind == .deletedElsewhere)
        let model = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        #expect(model.conflictText(for: id) == "This payment was undone on another device, so your change wasn't kept.")
    }

    @Test func aPaymentThatDiffersOnlyByAClaimedPlaceholderLeavesNoNote() {
        let placeholder = UUID(), claimer = UUID(), me = UUID()
        let local = PaymentRecord(payerID: claimer, receiverID: me, amountMinorUnits: 500, currencyCode: "USD", date: .now)
        local.isDirty = true
        var theirs = local.syncPayload
        theirs.modifiedAt = local.modifiedAt.addingTimeInterval(60)
        theirs.fields.set("payerID", placeholder)

        #expect(SyncConflictNotes.note(local: local, remote: theirs, localWins: false, now: .now)?.kind == .replaced)
        #expect(SyncConflictNotes.note(local: local, remote: theirs, localWins: false, now: .now, claims: [placeholder: claimer]) == nil)
    }
}
