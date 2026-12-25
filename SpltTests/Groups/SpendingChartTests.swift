import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Spending chart")
struct SpendingChartTests {
    private let alice = PersonID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-0000000000C1")!)
    private let bob = PersonID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-0000000000C2")!)
    private var names: [PersonID: String] { [alice: "Alice", bob: "Bob"] }

    private func expense(_ cents: Int64, payer: PersonID, category: ExpenseCategory) -> Expense {
        Expense(
            title: "Item", total: usdAmount(cents), date: Date(timeIntervalSince1970: 0),
            category: category, payers: [payer: usdAmount(cents)], split: .equal(participants: [alice, bob])
        )
    }

    /// The figures behind the charts, with Alice as the person whose share is counted.
    private func bucket(_ expenses: [Expense]) throws -> SpendingSummary.Bucket {
        try #require(SpendingSummary.make(
            expenses: expenses, me: alice, range: .allTime, now: Date(timeIntervalSince1970: 0),
            calendar: GroupsTestCalendar.utc
        ).buckets.first)
    }

    /// Alice pays a 100 dollar hotel and Bob logs a 30 dollar refund.
    private func hotelWithRefund() throws -> SpendingSummary.Bucket {
        try bucket([
            expense(10_000, payer: alice, category: .lodging),
            expense(-3_000, payer: bob, category: .entertainment)
        ])
    }

    @Test func refundsStayOnTheChartSoTheRowsAddUpToTheTotal() throws {
        let hotel = try hotelWithRefund()
        let people = hotel.personRows(names: names)
        #expect(hotel.totalMoney == usdAmount(7_000))
        #expect(people.map(\.label) == ["Alice", "Bob"])
        #expect(people.map(\.money.minorUnits).reduce(0, +) == hotel.total)
        #expect(hotel.categoryRows.map(\.money.minorUnits).reduce(0, +) == hotel.share)
        #expect(people.last?.money == usdAmount(-3_000))
    }

    @Test func rowsThatCancelOutAreLeftOff() throws {
        let figures = try bucket([
            expense(5_000, payer: alice, category: .dining),
            expense(2_000, payer: bob, category: .dining),
            expense(-2_000, payer: bob, category: .transport),
            expense(2_000, payer: alice, category: .transport)
        ])
        let people = figures.personRows(names: names)
        #expect(people.map(\.label) == ["Alice"])
        #expect(figures.categoryRows.map(\.label) == [ExpenseCategory.dining.title])
        #expect(people.map(\.money.minorUnits).reduce(0, +) == figures.total)
    }

    @Test func refundBarsRunLeftFromZeroToScale() {
        let scale = SpendingScale(values: [10_000, -3_000])
        #expect(scale.hasNegatives)
        #expect(abs(scale.zero - 3.0 / 13.0) < 1e-9)
        let spend = scale.bar(for: 10_000)
        let refund = scale.bar(for: -3_000)
        #expect(abs(spend.start - scale.zero) < 1e-9)
        #expect(abs(refund.start) < 1e-9)
        #expect(abs(refund.start + refund.length - scale.zero) < 1e-9)
        #expect(abs(spend.length / refund.length - 10.0 / 3.0) < 1e-9)
        #expect(spend.start + spend.length <= 1 + 1e-9)
    }

    @Test func withoutRefundsZeroIsTheLeftEdgeAndTheLargestFillsTheWidth() {
        let scale = SpendingScale(values: [4_000, 1_000])
        #expect(!scale.hasNegatives)
        #expect(scale.zero == 0)
        #expect(abs(scale.bar(for: 4_000).length - 1) < 1e-9)
        #expect(abs(scale.bar(for: 1_000).length - 0.25) < 1e-9)
    }

    @Test func aRefundIsPrintedWithAMinusAndSpokenAsARefund() throws {
        let people = try hotelWithRefund().personRows(names: names)
        let refund = try #require(people.last)
        let english = Locale(identifier: "en_US")
        #expect(refund.amountText(locale: english) == "\u{2212}$30.00")
        #expect(people.first?.amountText(locale: english) == "$100.00")
        let spoken = SpendingRow.spokenSummary(people, locale: english)
        #expect(spoken.contains("Bob, refund $30.00"))
    }

    @Test func repeatedNamesGetDistinctChartLabels() {
        let rows = ["Sam", "Sam", "Ana"].enumerated().map {
            SpendingRow(id: "\($0.offset)", label: $0.element, money: usdAmount(100), personID: nil)
        }
        #expect(SpendingRow.distinctLabels(rows) == ["Sam", "Sam (2)", "Ana"])
    }
}

@Suite("Currency order")
struct CurrencyOrderTests {
    private let ana = PersonID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-0000000000D1")!)

    private func expense(_ minor: Int64, _ currency: String) -> Expense {
        let money = Money(minorUnits: minor, currencyCode: currency)
        return Expense(
            title: "Item", total: money, date: Date(timeIntervalSince1970: 0),
            payers: [ana: money], split: .equal(participants: [ana])
        )
    }

    @Test func bigNumbersInACheapCurrencyDoNotOutrankTheGroupsOwn() {
        let expenses = [expense(1_000_000, "IDR"), expense(1_000_000, "IDR"), expense(10_000, "USD")]
        let led = GroupTotals.make(expenses: expenses, names: [:], leadCurrency: "USD")
        #expect(led.map(\.currencyCode) == ["USD", "IDR"])
    }

    @Test func withoutALeadTheMostUsedCurrencyComesFirstThenByCode() {
        let expenses = [expense(100, "USD"), expense(500_000, "JPY"), expense(200, "USD"), expense(300, "EUR")]
        let totals = GroupTotals.make(expenses: expenses, names: [:])
        #expect(totals.map(\.currencyCode) == ["USD", "EUR", "JPY"])
    }

    @Test func aLeadWithoutSpendingIsSimplyAbsent() {
        let totals = GroupTotals.make(expenses: [expense(100, "EUR")], names: [:], leadCurrency: "USD")
        #expect(totals.map(\.currencyCode) == ["EUR"])
    }
}
