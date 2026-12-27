import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Charts open their expenses")
struct ChartDrillTests {
    private func makeModel(_ fixture: Fixture) -> GroupDetailViewModel {
        GroupDetailViewModel(
            groupID: fixture.group.id, services: fixture.services,
            now: { utcDate(2026, 5, 15) }, calendar: GroupsTestCalendar.utc
        )
    }

    @Test func aPersonsBarShowsTheExpensesTheyPaidFor() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000, paidBy: fixture.sam)
        let model = makeModel(fixture)
        model.segment = .totals
        model.filter.query = "old search"
        let before = model.drillRevision

        model.showExpenses(paidBy: fixture.sam.id)

        #expect(model.segment == .expenses)
        #expect(model.filter.payer == fixture.sam.id)
        #expect(model.filter.category == nil)
        #expect(model.filter.query.isEmpty)
        #expect(model.drillRevision == before + 1)
        #expect(model.filterDescription(locale: Locale(identifier: "en_US")) == "Paid by \(fixture.sam.name)")
    }

    @Test func aCategoryBarReplacesAnEarlierPayerFilter() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.showExpenses(paidBy: fixture.sam.id)
        model.showExpenses(in: .dining)
        #expect(model.filter.payer == nil)
        #expect(model.filter.category == .dining)
        #expect(model.filterDescription(locale: Locale(identifier: "en_US")) == ExpenseCategory.dining.title)
    }

    @Test func noFilterHasNoDescription() throws {
        let model = makeModel(try Fixture())
        #expect(model.filterDescription(locale: Locale(identifier: "en_US")) == nil)
    }
}

@Suite("Paid strip")
struct PaidStripTests {
    private let ana = PersonID(rawValue: UUID())
    private let ben = PersonID(rawValue: UUID())
    private let cy = PersonID(rawValue: UUID())

    private func paid(_ person: PersonID, _ cents: Int64) -> GroupTotals.PersonAmount {
        GroupTotals.PersonAmount(personID: person, name: "", paid: Money(minorUnits: cents, currencyCode: "USD"))
    }

    @Test func slicesFollowWhatEachPersonPaidLargestFirst() {
        let strip = PaidStrip(members: [ana, ben, cy], paid: [paid(ana, 1000), paid(ben, 9000)])
        #expect(strip.people == [ben, ana, cy])
        let weights = strip.weights ?? []
        #expect(weights[0] == 9000)
        #expect(weights[1] == 1000)
        // cy paid nothing but keeps a sliver so the strip still shows everyone
        #expect(weights[2] == 10_000 * PaidStrip.sliver)
    }

    @Test func withNoSpendingEveryoneGetsAnEqualSlice() {
        let strip = PaidStrip(members: [ana, ben], paid: [])
        #expect(strip.people == [ana, ben])
        #expect(strip.weights == nil)
    }

    @Test func refundsNeverMakeASliceNegative() {
        let strip = PaidStrip(members: [ana, ben], paid: [paid(ana, 5000), paid(ben, -2000)])
        #expect((strip.weights ?? []).allSatisfy { $0 > 0 })
    }

    /// Cy left the group. What he paid still counts, so Ana's percent is the recap's, and his share is spoken last
    /// so the percents add up.
    @Test func percentsAreOfEverythingPaidAsInTheRecap() throws {
        let expenses = [(ana, 5000), (ben, 2500), (cy, 2500)].map { payer, cents in
            Expense(
                title: "Bill", total: usdAmount(Int64(cents)), date: utcDate(2026, 5, 9), paidBy: payer,
                split: .equal(participants: [ana, ben, cy])
            )
        }
        let names = [ana: "Ana", ben: "Ben"]
        let strip = PaidStrip(members: [ana, ben], paid: GroupTotals.make(expenses: expenses, names: names)[0].byPerson)
        #expect(strip.people == [ana, ben])
        #expect(strip.weights == [5000, 2500])
        #expect(strip.spoken(names: names) == "Paid: Ana 50%, Ben 25%, people who left 25%")
        // also when only someone who left paid, and never for one who paid nothing
        let onlyCy = PaidStrip(members: [ana, ben], paid: [paid(cy, 2500)])
        #expect(onlyCy.spoken(names: names) == "Paid: Ana 0%, Ben 0%, people who left 100%")
        let cyNothing = PaidStrip(members: [ana, ben], paid: [paid(ana, 2500), paid(cy, 0)])
        #expect(cyNothing.spoken(names: names) == "Paid: Ana 100%, Ben 0%")
        let recap = try #require(RecapStats(
            group: SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [ana, ben]), expenses: expenses, names: names,
            now: utcDate(2026, 5, 20), calendar: GroupsTestCalendar.utc
        ))
        #expect(recap.topPayer?.percent == 50)
    }

    @Test func voiceOverReadsTheShares() {
        let strip = PaidStrip(members: [ana, ben], paid: [paid(ana, 7500), paid(ben, 2500)])
        #expect(strip.spoken(names: [ana: "Ana", ben: "Ben"]) == "Paid: Ana 75%, Ben 25%")
    }
}
