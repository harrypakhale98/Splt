import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Activity repository")
struct ActivityRepositoryTests {
    @Test func newGroupsStartWithACreatedEvent() throws {
        let fixture = try Fixture()
        let entries = try fixture.services.activity.entries(limit: 10)
        #expect(entries.map(\.event) == [.groupCreated(name: "Flat")])
        #expect(entries[0].groupID == fixture.group.id)
    }

    @Test func entriesAreNewestFirstAndLimited() throws {
        let fixture = try Fixture()
        try fixture.addExpense("One")
        try fixture.addExpense("Two")
        let titles = try fixture.services.activity.entries(limit: 2).compactMap { entry -> String? in
            if case .expenseAdded(let reference) = entry.event { reference.title } else { nil }
        }
        #expect(titles == ["Two", "One"])
    }

    @Test func entriesCanBeFilteredByGroup() throws {
        let fixture = try Fixture()
        let other = SplitGroup(name: "Other", currencyCode: "USD", memberIDs: [fixture.me.id])
        try fixture.services.groups.create(other)
        #expect(try fixture.services.activity.entries(in: other.id, limit: 10).count == 1)
        #expect(try fixture.services.activity.entries(in: fixture.group.id, limit: 10).count == 1)
        #expect(try fixture.services.activity.entries(limit: 10).count == 2)
    }

    @Test func everyKindOfChangeLeavesAnEntry() throws {
        let fixture = try Fixture()
        let services = fixture.services
        var expense = try fixture.addExpense()
        expense.note = "changed"
        try services.expenses.update(expense)
        try services.expenses.delete(id: expense.id)
        try services.expenses.restore(id: expense.id)
        let payment = try services.payments.settle(
            Debt(debtor: fixture.sam.id, creditor: fixture.me.id, amount: usdAmount(100)), in: fixture.group.id, date: fixture.clock.start
        )
        try services.payments.undo(id: payment.id)
        try services.groups.setArchived(true, id: fixture.group.id)
        try services.groups.setArchived(false, id: fixture.group.id)
        let alex = Person(name: "Alex")
        try services.people.add(alex)
        try services.groups.addMember(alex.id, to: fixture.group.id)
        try services.groups.removeMember(alex.id, from: fixture.group.id)
        try services.comments.add(ExpenseComment(groupID: fixture.group.id, authorID: fixture.me.id, text: "hi"))

        let kinds = Set(try services.activity.entries(limit: 100).map(\.event.kind))
        #expect(kinds == [
            .groupCreated, .expenseAdded, .expenseEdited, .expenseDeleted, .expenseRestored,
            .paymentRecorded, .paymentUndone, .groupArchived, .groupRestored, .memberAdded, .memberRemoved, .commentAdded
        ])
    }

    /// Delivers an event the way sync does, as something Sam did on another device.
    private func receive(_ event: ActivityEvent, in fixture: Fixture, from actor: PersonID? = nil) throws {
        let record = ActivityRecord(ActivityEntry(
            groupID: fixture.group.id, actorID: actor ?? fixture.sam.id, event: event, createdAt: fixture.clock.now()
        ))
        try fixture.services.makeChangeTracker().applyRemote(record.syncPayload)
    }

    @Test func whatYouDidYourselfIsNotUnread() throws {
        let fixture = try Fixture()
        try fixture.addExpense()
        try fixture.services.groups.setArchived(true, id: fixture.group.id)
        let entries = try fixture.services.activity.entries(limit: 10)
        #expect(entries.count == 3)
        #expect(entries.allSatisfy { $0.isRead && $0.actorID == fixture.me.id })
        #expect(try fixture.services.activity.unreadCount() == 0)
    }

    @Test func whatOthersDidArrivesUnread() throws {
        let fixture = try Fixture()
        try receive(.groupRenamed(from: "Flat", to: "Home"), in: fixture)
        #expect(try fixture.services.activity.unreadCount() == 1)
        let entry = try #require(try fixture.services.activity.entries(limit: 1).first)
        #expect(entry.actorID == fixture.sam.id)
        #expect(!entry.isRead)
    }

    @Test func activityThisVersionCannotReadIsNotCounted() throws {
        let fixture = try Fixture()
        let shown = try fixture.services.activity.entries(limit: 10).count
        let record = ActivityRecord(ActivityEntry(
            groupID: fixture.group.id, actorID: fixture.sam.id, event: .groupRenamed(from: "Flat", to: "Home"),
            createdAt: fixture.clock.now()
        ))
        var payload = record.syncPayload
        payload.fields.set("kind", "somethingFromALaterVersion")
        payload.fields.set("event", Data(#"{"somethingFromALaterVersion":{}}"#.utf8))
        try fixture.services.makeChangeTracker().applyRemote(payload)
        #expect(try fixture.services.activity.entries(limit: 10).count == shown)
        #expect(try fixture.services.activity.unreadCount() == 0)
    }

    /// It only tells the phone of whoever shared the group that they have it.
    @Test func aRowThatOnlySaysSomeoneHasTheGroupIsNeverShown() throws {
        let fixture = try Fixture()
        let shown = try fixture.services.activity.entries(limit: 10).count
        try receive(.memberJoined, in: fixture)
        try receive(.memberJoined, in: fixture, from: fixture.me.id)
        #expect(try fixture.services.activity.entries(limit: 10).count == shown)
        #expect(try fixture.services.activity.unreadCount() == 0)
    }

    @Test func whatYouDidOnAnotherDeviceArrivesRead() throws {
        let fixture = try Fixture()
        try receive(.groupRenamed(from: "Flat", to: "Home"), in: fixture, from: fixture.me.id)
        #expect(try fixture.services.activity.unreadCount() == 0)
    }

    @Test func readStateCanBeTrackedPerEntryOrAllAtOnce() throws {
        let fixture = try Fixture()
        try receive(.groupRenamed(from: "Flat", to: "Home"), in: fixture)
        try receive(.groupArchived, in: fixture)
        try receive(.groupRestored, in: fixture)
        let services = fixture.services
        #expect(try services.activity.unreadCount() == 3)
        let first = try #require(try services.activity.entries(limit: 10).first)
        try services.activity.markRead(ids: [first.id])
        #expect(try services.activity.unreadCount() == 2)
        try services.activity.markAllRead()
        #expect(try services.activity.unreadCount() == 0)
        #expect(try services.activity.entries(limit: 10).allSatisfy(\.isRead))
    }

    @Test func markingReadDoesNotCreateSyncWork() throws {
        let fixture = try Fixture()
        let tracker = fixture.services.makeChangeTracker()
        for change in try tracker.pendingChanges() {
            let payload = try #require(try tracker.payload(recordType: change.recordType, recordName: change.recordName))
            try tracker.markSynced(recordType: change.recordType, recordName: change.recordName, sentModifiedAt: payload.modifiedAt, systemFields: nil)
        }
        try fixture.services.activity.markAllRead()
        #expect(try tracker.pendingChanges().isEmpty)
    }
}
