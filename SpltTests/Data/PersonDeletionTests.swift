import Foundation
import SpltCore
import SwiftData
import Testing
@testable import Splt

/// A friend can be deleted only when they share nothing with you.
@MainActor
@Suite("Deleting a friend")
struct PersonDeletionTests {
    /// Hana, who was in the fixture's group once and is in no group now.
    private func scene(whileIn work: (Fixture, Person) throws -> Void = { _, _ in }) throws -> (Fixture, Person) {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        try work(fixture, hana)
        try fixture.services.groups.removeMember(hana.id, from: fixture.group.id)
        return (fixture, hana)
    }

    private func expectKept(_ id: PersonID, _ fixture: Fixture, _ comment: Comment) throws {
        #expect(try !fixture.services.people.canDelete(id), comment)
        #expect(throws: DataError.personInUse(id), comment) { try fixture.services.people.delete(id) }
        #expect(try fixture.services.people.person(id: id) != nil, comment)
    }

    @Test func someoneAddedByMistakeCanBeDeleted() throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        #expect(try fixture.services.people.canDelete(hana.id))
        try fixture.services.people.delete(hana.id)
        #expect(try fixture.services.people.person(id: hana.id) == nil)
        #expect(try fixture.services.people.friends().map(\.id).contains(hana.id) == false)
        // a tombstone, so sync takes your own copies away too
        let record = try #require(try PersonRecord.find(
            recordName: hana.id.description, in: fixture.services.environment.context
        ))
        #expect(record.deletedAt != nil)
        #expect(record.pendingOperation == .delete)
    }

    @Test func someoneWhoOnlyJoinedAGroupAndWasTakenOffCanBeDeleted() throws {
        let (fixture, hana) = try scene { fixture, hana in
            try fixture.services.environment.log(.memberJoined, groupID: fixture.group.id, actor: hana.id)
        }
        #expect(try fixture.services.people.canDelete(hana.id))
    }

    @Test func someoneTakenOffAGroupAgainCanBeDeleted() throws {
        let (fixture, hana) = try scene()
        #expect(try fixture.services.people.canDelete(hana.id))
        try fixture.services.people.delete(hana.id)
        #expect(try fixture.services.people.person(id: hana.id) == nil)
    }

    @Test func nobodyInAGroupIsDeletedArchivedAndOneToOneIncluded() throws {
        let fixture = try Fixture()
        try expectKept(fixture.sam.id, fixture, "in a group")

        let hana = Person(name: "Hana", kind: .placeholder), ken = Person(name: "Ken", kind: .placeholder)
        try fixture.services.people.add(hana)
        try fixture.services.people.add(ken)
        let old = SplitGroup(name: "Old trip", currencyCode: "USD", memberIDs: [fixture.me.id, hana.id])
        try fixture.services.groups.create(old)
        try fixture.services.groups.setArchived(true, id: old.id)
        try expectKept(hana.id, fixture, "in an archived group")

        _ = try DirectGroupResolver.group(with: ken.id, services: fixture.services)
        try expectKept(ken.id, fixture, "in a one-to-one group")
    }

    @Test func anExpenseKeepsThemEvenADeletedOne() throws {
        var id: ExpenseID?
        // paid by Hana for herself, so she owes nothing and could leave the group
        let (fixture, hana) = try scene { fixture, hana in
            id = try fixture.addExpense("Taxi", cents: 1500, paidBy: hana, splitBetween: [hana.id]).id
        }
        try expectKept(hana.id, fixture, "in an expense")
        try fixture.services.expenses.delete(id: try #require(id))
        // it can be put back
        try expectKept(hana.id, fixture, "in a deleted expense")
    }

    @Test func aPaymentKeepsThemEvenAnUndoneOne() throws {
        let (fixture, hana) = try scene { fixture, hana in
            let payment = Payment(
                groupID: fixture.group.id, payer: hana.id, receiver: fixture.me.id, amount: usdAmount(500), date: fixture.clock.start
            )
            try fixture.services.payments.record(payment)
            try fixture.services.payments.undo(id: payment.id)
        }
        try expectKept(hana.id, fixture, "in an undone payment")
    }

    @Test func aReminderKeepsThem() throws {
        let (fixture, hana) = try scene { fixture, hana in
            try fixture.services.activity.recordReminder(to: hana.id, amounts: [usdAmount(500)], in: fixture.group.id)
        }
        try expectKept(hana.id, fixture, "in a reminder")
    }

    @Test func aRecurringExpenseKeepsThem() throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        // as it can arrive by sync: the group's member list no longer has her, the template still does
        try fixture.services.recurring.add(RecurringExpense(
            groupID: fixture.group.id, title: "Rent", total: usdAmount(900), payers: [fixture.me.id: usdAmount(900)],
            split: .equal(participants: [fixture.me.id, hana.id]),
            rule: RecurrenceRule(frequency: .monthly, startDate: fixture.clock.start)
        ))
        try expectKept(hana.id, fixture, "in a recurring expense")
    }

    @Test func whatADeletedGroupHeldKeepsNobody() throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [fixture.me.id, hana.id])
        try fixture.services.groups.create(trip)
        try fixture.services.expenses.add(Expense(
            groupID: trip.id, title: "Hotel", total: usdAmount(9000), date: fixture.clock.start,
            paidBy: fixture.me.id, split: .equal(participants: [fixture.me.id, hana.id])
        ))
        try expectKept(hana.id, fixture, "in a group")
        try fixture.services.groups.delete(id: trip.id)
        #expect(try fixture.services.people.canDelete(hana.id))
    }

    @Test func youAreNeverDeleted() throws {
        let services = try DataServices.inMemory()
        let me = try services.people.ensureMe(name: "Me")
        #expect(try !services.people.canDelete(me.id))
        #expect(throws: DataError.personInUse(me.id)) { try services.people.delete(me.id) }
        #expect(try services.people.me() != nil)
    }

    // MARK: The friend's page

    @Test func theFriendPageOffersItOnlyThenAndForgetsWhatThisPhoneKeptAboutThem() throws {
        let fixture = try Fixture()
        let visibility = FriendVisibilityStore(defaults: isolatedDefaults())
        #expect(!FriendDetailModel(friendID: fixture.sam.id, services: fixture.services, visibility: visibility).canDelete)

        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        visibility.set(.hidden, for: hana.id)
        let model = FriendDetailModel(
            friendID: hana.id, services: fixture.services, visibility: visibility, reminders: idleReminders()
        )
        #expect(model.canDelete)
        #expect(model.delete())
        #expect(try fixture.services.people.person(id: hana.id) == nil)
        #expect(visibility.state(of: hana.id) == nil)
    }

    @Test func someoneAddedToAGroupWhileThePageIsOpenStays() throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        let model = FriendDetailModel(
            friendID: hana.id, services: fixture.services, visibility: FriendVisibilityStore(defaults: isolatedDefaults())
        )
        #expect(model.canDelete)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        #expect(!model.delete())
        #expect(model.errorMessage == "You still share something with this person, so they can't be deleted.")
        #expect(!model.canDelete)
        #expect(try fixture.services.people.person(id: hana.id) != nil)
    }
}
