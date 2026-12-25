import Foundation
import SpltCore
import Testing
@testable import Splt

/// A list of ids can name someone twice: an ended recurring expense's payer who also shares it and has
/// left the group, or a member list from another phone. Screens key dictionaries by the people that
/// come back, and a dictionary with one key twice stops the app.
@MainActor
@Suite("People lookup with repeated ids")
struct PeopleLookupDuplicateTests {
    @Test func anIDListedTwiceGivesItsPersonOnceAtItsFirstPlace() throws {
        let services = try DataServices.inMemory()
        let a = Person(name: "A")
        let b = Person(name: "B")
        let c = Person(name: "C")
        for person in [a, b, c] { try services.people.add(person) }
        let missing = PersonID()

        let found = try services.people.people(ids: [b.id, a.id, b.id, missing, c.id, a.id, missing, b.id])
        #expect(found.map(\.name) == ["B", "A", "C"])
        // what the screens do with the list
        #expect(Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0.name) }).count == 3)

        #expect(try services.people.people(ids: [a.id, a.id]).map(\.id) == [a.id])
        #expect(try services.people.people(ids: [missing, missing]).isEmpty)
        #expect(try services.people.people(ids: []).isEmpty)
    }

    /// The crash the audit found. Sam paid for and shares a recurring expense that has ended, then left
    /// the group, so the form asked for him twice and its split bar keyed a dictionary by him twice.
    @Test func theFormOfAnEndedRecurringExpenseListsItsDepartedPayerOnce() throws {
        let harness = try ExpenseFormHarness()
        let fixture = harness.fixture
        let start = fixture.clock.start
        let template = RecurringExpense(
            groupID: fixture.group.id, title: "Rent", total: usdAmount(900), payers: [fixture.sam.id: usdAmount(900)],
            split: .equal(participants: [fixture.me.id, fixture.sam.id]),
            rule: RecurrenceRule(frequency: .monthly, startDate: start, endDate: start), lastCreatedOccurrence: start
        )
        try fixture.services.recurring.add(template)
        try fixture.services.groups.removeMember(fixture.sam.id, from: fixture.group.id)

        let form = ExpenseFormModel(mode: .editRecurring(template), services: fixture.services, dependencies: harness.dependencies)
        #expect(form.members.filter { $0.id == fixture.sam.id }.count == 1)
        #expect(Set(form.members.map(\.id)).count == form.members.count)
        #expect(form.barData != nil)
    }
}
