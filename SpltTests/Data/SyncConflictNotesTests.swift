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

    // MARK: An edit that was sent, then replaced

    /// An expense this person retitled, with the edit sent, so nothing waits here. `base` is the
    /// server's copy from before the edit.
    private func editSent(_ fixture: Fixture) throws -> (record: ExpenseRecord, base: SyncPayload) {
        let tracker = fixture.services.environment.tracker
        var expense = try fixture.addExpense("Dinner")
        let record = try #require(try ExpenseRecord.find(recordName: expense.id.rawValue.uuidString, in: tracker.context))
        let base = try #require(try tracker.payload(recordType: .expense, recordName: record.recordName))
        try tracker.markSynced(recordType: .expense, recordName: record.recordName, sentModifiedAt: record.modifiedAt, systemFields: Data([1]))
        expense.title = "Dinner in Lisbon"
        try fixture.services.expenses.update(expense)
        try tracker.markSynced(recordType: .expense, recordName: record.recordName, sentModifiedAt: record.modifiedAt, systemFields: Data([2]))
        #expect(!record.isDirty)
        return (record, base)
    }

    @Test func anEditThatWasSentAndThenReplacedIsNoted() throws {
        let fixture = try Fixture()
        let (record, base) = try editSent(fixture)
        let id = ExpenseID(rawValue: record.id)
        // Sam retitled the copy from before this edit, a minute later, and Sam's phone won
        var theirs = base
        theirs.modifiedAt = record.modifiedAt.addingTimeInterval(60)
        theirs.fields.set("title", "Supper")
        theirs.fields.set("editHistory", RecordCoding.encode([
            ExpenseEditEntry(date: theirs.modifiedAt, editor: fixture.sam.id, changedFields: [.title], previousTitle: "Dinner"),
        ]))

        #expect(try fixture.services.environment.tracker.applyRemote(theirs) == .updated)
        #expect(record.title == "Supper")
        let note = try #require(fixture.services.conflictNotes.note(for: id))
        #expect(note.kind == .replaced)
        #expect(note.title == "Supper")
        #expect(note.editor == fixture.sam.id)
        let model = ExpenseDetailModel(expenseID: id, services: fixture.services)
        #expect(model.conflictText == "Your change to Supper was replaced by Sam's newer edit.")
    }

    @Test func aSentEditLostToAnEditOfSomethingElseIsNoted() throws {
        let fixture = try Fixture()
        let (record, base) = try editSent(fixture)
        // Sam only added a note, to the copy that still had the old title
        var theirs = base
        theirs.modifiedAt = record.modifiedAt.addingTimeInterval(60)
        theirs.fields.set("note", "Cash")
        theirs.fields.set("editHistory", RecordCoding.encode([
            ExpenseEditEntry(date: theirs.modifiedAt, editor: fixture.sam.id, changedFields: [.note]),
        ]))

        #expect(try fixture.services.environment.tracker.applyRemote(theirs) == .updated)
        let note = try #require(fixture.services.conflictNotes.note(for: ExpenseID(rawValue: record.id)))
        #expect(note.kind == .replaced)
        #expect(note.title == "Dinner")
    }

    @Test func aSentEditLostToADeleteOfTheOlderCopyIsNoted() throws {
        let fixture = try Fixture()
        let (record, base) = try editSent(fixture)
        // deleted on a phone that still had the copy from before the edit
        var theirs = base
        theirs.modifiedAt = record.modifiedAt.addingTimeInterval(60)
        theirs.deletedAt = theirs.modifiedAt

        #expect(try fixture.services.environment.tracker.applyRemote(theirs) == .updated)
        let note = try #require(fixture.services.conflictNotes.note(for: ExpenseID(rawValue: record.id)))
        #expect(note.kind == .deletedElsewhere)
        #expect(note.title == "Dinner in Lisbon")
    }

    @Test func theFirstCopyOfAnExpenseToArriveLeavesNoNote() throws {
        let source = try Fixture()
        let (record, _) = try editSent(source)
        let payload = try #require(try source.services.environment.tracker.payload(recordType: .expense, recordName: record.recordName))
        // a phone that has never had this expense
        let fresh = try Fixture()
        #expect(try fresh.services.environment.tracker.applyRemote(payload) == .inserted)
        #expect(fresh.services.conflictNotes.note(for: ExpenseID(rawValue: record.id)) == nil)
    }

    @Test func theSameVersionArrivingAgainLeavesNoNote() throws {
        let fixture = try Fixture()
        let (record, _) = try editSent(fixture)
        let tracker = fixture.services.environment.tracker
        // a fetch of everything hands this phone its own edit back
        let same = try #require(try tracker.payload(recordType: .expense, recordName: record.recordName))
        #expect(try tracker.applyRemote(same) == .updated)
        #expect(fixture.services.conflictNotes.note(for: ExpenseID(rawValue: record.id)) == nil)
        #expect(record.title == "Dinner in Lisbon")
    }

    @Test func aNewerEditBuiltOnASentEditLeavesNoNote() throws {
        let fixture = try Fixture()
        let (record, _) = try editSent(fixture)
        let tracker = fixture.services.environment.tracker
        // Sam had this edit and changed the title again
        var theirs = try #require(try tracker.payload(recordType: .expense, recordName: record.recordName))
        theirs.modifiedAt = record.modifiedAt.addingTimeInterval(60)
        theirs.fields.set("title", "Supper")
        theirs.fields.set("editHistory", RecordCoding.encode(record.history + [
            ExpenseEditEntry(date: theirs.modifiedAt, editor: fixture.sam.id, changedFields: [.title], previousTitle: "Dinner in Lisbon"),
        ]))
        #expect(try tracker.applyRemote(theirs) == .updated)
        #expect(record.title == "Supper")
        #expect(fixture.services.conflictNotes.note(for: ExpenseID(rawValue: record.id)) == nil)
    }

    // MARK: Telling a lost edit from a history that only looks shorter

    private let me = PersonID()
    private let sam = PersonID()
    private let start = Date(timeIntervalSince1970: 1_750_000_000)

    /// An expense as it is on this phone with nothing waiting to be sent.
    private func sent(history: [ExpenseEditEntry], title: String = "Dinner in Lisbon") -> ExpenseRecord {
        let record = ExpenseRecord(title: title, totalMinorUnits: 3000, currencyCode: "USD", date: start, createdAt: start)
        record.splitData = RecordCoding.encode(SplitDefinition.equal(participants: [me, sam]))
        record.history = history
        return record
    }

    /// A version a minute newer than the one here, with this history and whatever `change` sets.
    private func arriving(
        over local: ExpenseRecord, history: [ExpenseEditEntry], _ change: (inout SyncFields) -> Void = { _ in }
    ) -> SyncPayload {
        var payload = local.syncPayload
        payload.modifiedAt = local.modifiedAt.addingTimeInterval(60)
        change(&payload.fields)
        payload.fields.set("editHistory", RecordCoding.encode(history))
        return payload
    }

    private func edit(by editor: PersonID?, _ fields: [ExpenseField], previousTitle: String? = nil, previousTotal: Money? = nil) -> ExpenseEditEntry {
        ExpenseEditEntry(date: start, editor: editor, changedFields: fields, previousTitle: previousTitle, previousTotal: previousTotal)
    }

    private func lostEdit(_ local: ExpenseRecord, _ remote: SyncPayload) -> SyncConflictNotes.Note? {
        SyncConflictNotes.note(sent: local, remote: remote, me: me, now: start)
    }

    @Test func anEditAfterTheLastOneBothHistoriesHoldIsLost() {
        let shared = edit(by: sam, [.note])
        let local = sent(history: [shared, edit(by: me, [.category])])
        // the other phone had Sam's edit and not this person's. Nothing else is needed to know.
        let theirs = edit(by: sam, [.date])
        let note = lostEdit(local, arriving(over: local, history: [shared, theirs]))
        #expect(note?.kind == .replaced)
        #expect(note?.editor == sam)
    }

    @Test func aLostEditNamesNobodyWhenNoEditMadeTheVersionThatWon() {
        let shared = edit(by: sam, [.note])
        let local = sent(history: [shared, edit(by: me, [.category])])
        // restored or rewritten elsewhere, which adds no edit: Sam's old edit did not make this version
        let note = lostEdit(local, arriving(over: local, history: [shared]))
        #expect(note?.kind == .replaced)
        #expect(note?.editor == nil)
    }

    @Test func myOwnEditArrivingFromAnotherDeviceLeavesNoNote() {
        let first = edit(by: me, [.title], previousTitle: "Dinner")
        let local = sent(history: [first])
        // made on this person's other phone, on top of the edit here
        let second = edit(by: me, [.title], previousTitle: "Dinner in Lisbon")
        let remote = arriving(over: local, history: [first, second]) { $0.set("title", "Supper") }
        #expect(lostEdit(local, remote) == nil)
    }

    @Test func aHistoryCutFromItsStartByASizeLimitLeavesNoNote() {
        let old = edit(by: me, [.title], previousTitle: "Dinner")
        let later = edit(by: sam, [.note])
        let local = sent(history: [old, later])
        // a version that keeps only the newest edits dropped this person's old one. It was seen, not lost.
        let remote = arriving(over: local, history: [later, edit(by: sam, [.title], previousTitle: "Dinner in Lisbon")]) {
            $0.set("title", "Supper")
        }
        #expect(lostEdit(local, remote) == nil)
    }

    @Test func aHistoryCutDownToNothingInCommonLeavesNoNote() {
        let local = sent(history: [edit(by: me, [.title], previousTitle: "Dinner")])
        // every edit this phone knows is gone from the list, and the ones that are left say what they changed
        let remote = arriving(over: local, history: [
            edit(by: sam, [.title, .total], previousTitle: "Dinner in Lisbon", previousTotal: usdAmount(3000)),
            edit(by: sam, [.title], previousTitle: "Supper"),
        ]) {
            $0.set("title", "Late supper")
            $0.set("totalMinorUnits", Int64(4000))
        }
        #expect(lostEdit(local, remote) == nil)
    }

    @Test func aHistoryAnOlderVersionDroppedLeavesNoNote() {
        let local = sent(history: [edit(by: me, [.title, .split], previousTitle: "Dinner")])
        // An older version could not read the history, so its edit starts a new one. It was made on top
        // of the edit here: the title and the split are still what this person set.
        let remote = arriving(over: local, history: [edit(by: sam, [.note])]) { $0.set("note", "Cash") }
        #expect(lostEdit(local, remote) == nil)
    }

    @Test func aVersionWithNoHistoryAtAllLeavesNoNoteWhileWhatWasSetIsStillThere() {
        let local = sent(history: [edit(by: me, [.title], previousTitle: "Dinner")])
        var remote = arriving(over: local, history: [])
        remote.fields.set("editHistory", Data?.none)
        #expect(lostEdit(local, remote) == nil)
    }

    @Test func twoEditsOfTheTotalFromTheSameAmountWereMadeSideBySide() {
        let local = sent(history: [edit(by: me, [.total], previousTotal: usdAmount(2500))])
        // Sam also changed it from 25.00, so Sam never saw the 30.00 set here
        let remote = arriving(over: local, history: [edit(by: sam, [.total], previousTotal: usdAmount(2500))]) {
            $0.set("totalMinorUnits", Int64(2800))
        }
        #expect(lostEdit(local, remote)?.kind == .replaced)
    }

    @Test func aSplitThatIsGoneThoughNobodyChangedItIsLost() {
        let local = sent(history: [edit(by: me, [.split])])
        // Sam retitled a copy that still had the old split
        let remote = arriving(over: local, history: [edit(by: sam, [.title], previousTitle: "Dinner in Lisbon")]) {
            $0.set("title", "Supper")
            $0.set("split", RecordCoding.encode(SplitDefinition.equal(participants: [self.me])))
        }
        #expect(lostEdit(local, remote)?.kind == .replaced)
    }

    @Test func aSplitWrittenAnotherWayButTheSameLeavesNoNote() throws {
        let local = sent(history: [edit(by: me, [.split])])
        // the same split with a space added to its bytes, as another version might write it
        let bytes = try #require(String(data: local.splitData, encoding: .utf8)).replacingOccurrences(of: ":", with: ": ")
        let remote = arriving(over: local, history: [edit(by: sam, [.title], previousTitle: "Dinner in Lisbon")]) {
            $0.set("title", "Supper")
            $0.set("split", Data(bytes.utf8))
        }
        #expect(remote.fields.data("split") != local.splitData)
        #expect(lostEdit(local, remote) == nil)
    }

    @Test func aFoldOfPickedItemsThatWasLostLeavesNoNote() {
        // the phone folds picks in by itself, under an id made from what it changed, and folds them in again
        let empty = ItemizedSplit(items: [])
        var fold = edit(by: me, [.split])
        fold.id = ItemClaimFold.editID(expense: ExpenseID(), from: empty, to: empty)
        let shared = edit(by: sam, [.note])
        let local = sent(history: [shared, fold])
        #expect(lostEdit(local, arriving(over: local, history: [shared, edit(by: sam, [.title])])) == nil)
    }

    @Test func aVersionThatDiffersOnlyByBookkeepingLeavesNoNote() {
        let mine = edit(by: me, [.title], previousTitle: "Dinner")
        let local = sent(history: [mine])
        // a photo sent later by another phone: the same edits, and the modified date does not move
        var photo = local.syncPayload
        photo.fields.set("receiptFileName", "receipt.jpg")
        #expect(lostEdit(local, photo) == nil)
        // a person renamed in it elsewhere: a later date, and still every edit this phone has
        let renamed = arriving(over: local, history: [mine]) { $0.set("createdByID", UUID()) }
        #expect(lostEdit(local, renamed) == nil)
    }

    @Test func someoneElsesLostEditLeavesNoNote() {
        let shared = edit(by: sam, [.note])
        let local = sent(history: [shared, edit(by: sam, [.category]), edit(by: nil, [.date])])
        #expect(lostEdit(local, arriving(over: local, history: [shared, edit(by: sam, [.title])])) == nil)
    }

    @Test func aVersionThatIsNotNewerLeavesNoNote() {
        let shared = edit(by: sam, [.note])
        let local = sent(history: [shared, edit(by: me, [.category])])
        var stale = arriving(over: local, history: [shared])
        stale.modifiedAt = local.modifiedAt.addingTimeInterval(-60)
        #expect(lostEdit(local, stale) == nil)
        stale.modifiedAt = local.modifiedAt
        #expect(lostEdit(local, stale) == nil)
    }

    @Test func anExpenseDeletedOnBothSidesLeavesNoNote() {
        let shared = edit(by: sam, [.note])
        let local = sent(history: [shared, edit(by: me, [.category])])
        local.deletedAt = local.modifiedAt
        var remote = arriving(over: local, history: [shared])
        remote.deletedAt = remote.modifiedAt
        #expect(lostEdit(local, remote) == nil)
    }

    @Test func withoutAProfileNothingIsNoted() {
        let shared = edit(by: sam, [.note])
        let local = sent(history: [shared, edit(by: me, [.category])])
        let remote = arriving(over: local, history: [shared])
        #expect(SyncConflictNotes.note(sent: local, remote: remote, me: nil, now: start) == nil)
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
