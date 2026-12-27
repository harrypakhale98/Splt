import Foundation
import SpltCore
import Testing
@testable import Splt

/// An expense's date is not checked when it arrives from another phone. One dated in the year 1 made
/// All Time ask for some 24,000 months, each with a bar to draw. All Time now lists at most fifty years,
/// and anything older still counts, in the first month.
@MainActor
@Suite("Spending all time limit")
struct SpendingAllTimeLimitTests {
    private let me = PersonID()
    private let sam = PersonID()
    private let flat = GroupID()

    private nonisolated static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private nonisolated static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private nonisolated static func monthStart(_ year: Int, _ month: Int) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: 1))
    }

    private let now = SpendingAllTimeLimitTests.day(2026, 11, 10)

    private func expense(_ cents: Int64, on date: Date, category: ExpenseCategory = .general) -> Expense {
        Expense(
            groupID: flat, title: "Thing", total: usdAmount(cents), date: date,
            category: category, paidBy: sam, split: .equal(participants: [me, sam])
        )
    }

    private func make(_ expenses: [Expense], range: SpendingRange) -> SpendingSummary {
        SpendingSummary.make(expenses: expenses, me: me, range: range, now: now, calendar: Self.calendar)
    }

    @Test func allTimeListsNoMoreThanFiftyYearsOfMonths() {
        let longAgo = [
            Date.distantPast, Date(timeIntervalSince1970: -1e15), Date(timeIntervalSince1970: TimeInterval(Int64.min)),
            Self.day(1900, 1, 1), Self.day(1976, 11, 30)
        ]
        for earliest in longAgo {
            let months = SpendingRange.allTime.months(now: now, earliest: earliest, calendar: Self.calendar)
            #expect(months.count == SpendingRange.mostMonths)
            #expect(months.first == Self.monthStart(1976, 12))
            #expect(months.last == Self.monthStart(2026, 11))
        }
    }

    @Test func allTimeInsideTheLimitStartsWhereItDid() {
        let calendar = Self.calendar
        #expect(SpendingRange.allTime.months(now: now, earliest: Self.day(1976, 12, 15), calendar: calendar).count == 600)
        let months = SpendingRange.allTime.months(now: now, earliest: Self.day(1977, 1, 2), calendar: calendar)
        #expect(months.count == 599)
        #expect(months.first == Self.monthStart(1977, 1))
        #expect(SpendingRange.allTime.months(now: now, earliest: Self.day(2024, 3, 9), calendar: calendar).count == 33)
        // a date still to come never starts the range
        #expect(SpendingRange.allTime.months(now: now, earliest: Self.day(2030, 1, 1), calendar: calendar).count == 1)
        #expect(SpendingRange.allTime.months(now: now, earliest: .distantFuture, calendar: calendar).count == 1)
    }

    @Test func anExpenseDatedLongAgoStillCountsInAllTime() throws {
        let summary = make([
            expense(4_000, on: .distantPast, category: .lodging),
            expense(2_000, on: Self.day(1950, 6, 1)),
            expense(6_000, on: Self.day(2024, 3, 9)),
            expense(10_000, on: Self.day(2026, 11, 2))
        ], range: .allTime)
        let bucket = try #require(summary.buckets.first)

        #expect(summary.months.count == SpendingRange.mostMonths)
        #expect(bucket.months.count == SpendingRange.mostMonths)
        // half of each is mine
        #expect(bucket.share == 11_000)
        #expect(bucket.total == 22_000)
        #expect(bucket.expenseCount == 4)
        #expect(summary.yourExpenseCount == 4)
        // the two older than the first month are counted in it
        #expect(bucket.months.first == 3_000)
        #expect(bucket.months.last == 5_000)
        #expect(bucket.months.reduce(0, +) == bucket.share)
        #expect(bucket.categories[.lodging] == 2_000)
        #expect(bucket.groups[flat] == 11_000)
        #expect(bucket.payers[sam] == 22_000)
    }

    @Test func allTimeInsideTheLimitCountsEachExpenseInItsOwnMonth() throws {
        let summary = make([
            expense(6_000, on: Self.day(2024, 3, 9)),
            expense(10_000, on: Self.day(2026, 11, 2))
        ], range: .allTime)
        let bucket = try #require(summary.buckets.first)
        #expect(summary.months.count == 33)
        #expect(bucket.months.first == 3_000)
        #expect(bucket.months.last == 5_000)
        #expect(bucket.months.dropFirst().dropLast().allSatisfy { $0 == 0 })
    }

    @Test func otherRangesStillLeaveOlderExpensesOut() throws {
        let expenses = [
            expense(4_000, on: .distantPast),
            expense(9_000, on: Self.day(2025, 11, 30)),
            expense(10_000, on: Self.day(2026, 11, 2))
        ]
        for range in [SpendingRange.last12Months, .thisYear, .thisMonth] {
            let bucket = try #require(make(expenses, range: range).buckets.first)
            #expect(bucket.share == 5_000)
            #expect(bucket.expenseCount == 1)
        }
    }

    /// The balances, the recap and the PDF count an expense from the day it is added, whatever its date.
    @Test func allTimeCountsExpensesDatedInLaterMonths() throws {
        let expenses = [
            expense(10_000, on: Self.day(2026, 11, 2)),
            expense(8_000, on: Self.day(2026, 12, 1), category: .lodging),
            expense(6_000, on: Self.day(2027, 2, 10))
        ]
        let summary = make(expenses, range: .allTime)
        let bucket = try #require(summary.buckets.first)
        // November to February, each month with its own
        #expect(summary.months.first == Self.monthStart(2026, 11))
        #expect(summary.months.last == Self.monthStart(2027, 2))
        #expect(bucket.months == [5_000, 4_000, 0, 3_000])
        #expect(bucket.share == 12_000)
        #expect(bucket.total == 24_000)
        #expect(bucket.expenseCount == 3)
        #expect(bucket.categories[.lodging] == 4_000)
        #expect(bucket.total == GroupTotals.make(expenses: expenses, names: [:]).first?.total.minorUnits)

        // the other periods end with this month
        for range in [SpendingRange.last12Months, .thisYear, .thisMonth] {
            let other = make(expenses, range: range)
            #expect(other.months.last == Self.monthStart(2026, 11))
            #expect(other.buckets.first?.share == 5_000)
        }
    }

    /// The chart opens on this month, not on one still to come.
    @Test func theChartStartsOnThisMonth() {
        let months = SpendingRange.allTime.months(
            now: now, earliest: Self.day(2026, 9, 9), latest: Self.day(2027, 2, 10), calendar: Self.calendar
        )
        #expect(months.count == 6)
        #expect(MonthBars.startingIndex(in: months, now: now) == 2)
        #expect(MonthBars.startingIndex(in: Array(months.prefix(3)), now: now) == 2)
        #expect(MonthBars.startingIndex(in: [], now: now) == 0)
    }

    @Test func anExpenseDatedFarAheadStillCountsInAllTime() throws {
        for date in [Self.day(9999, 1, 1), .distantFuture, Date(timeIntervalSince1970: TimeInterval(Int64.max))] {
            let summary = make([
                expense(6_000, on: Self.day(2026, 9, 9)), expense(10_000, on: Self.day(2026, 11, 2)), expense(4_000, on: date)
            ], range: .allTime)
            let bucket = try #require(summary.buckets.first)
            #expect(summary.months.count == SpendingRange.mostMonths)
            #expect(summary.months.first == Self.monthStart(2026, 9))
            #expect(bucket.share == 10_000)
            #expect(bucket.months.prefix(3) == [3_000, 0, 5_000])
            // later than the last month listed, so counted in it
            #expect(bucket.months.last == 2_000)
        }
        // with one as far back too, the months still end no earlier than this one
        let both = make([expense(6_000, on: .distantPast), expense(4_000, on: .distantFuture)], range: .allTime)
        #expect(both.months.count == SpendingRange.mostMonths)
        #expect(both.months.last == Self.monthStart(2026, 11))
        #expect(both.buckets.first?.share == 5_000)
    }

    /// The whole screen's model, over a store that holds such an expense.
    @Test func theSpendingScreenStaysSmallWithAnExpenseDatedInTheYearOne() async throws {
        let now = self.now
        let services = try DataServices.inMemory(now: { now })
        let me = try services.people.ensureMe(name: "Me")
        let leo = Person(name: "Leo")
        try services.people.add(leo)
        let group = SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [me.id, leo.id])
        try services.groups.create(group)
        for (cents, date) in [(Int64(4_000), Date.distantPast), (10_000, now.addingTimeInterval(-3 * 86_400))] {
            try services.expenses.add(Expense(
                groupID: group.id, title: "Thing", total: usdAmount(cents), date: date,
                paidBy: leo.id, split: .equal(participants: [me.id, leo.id])
            ))
        }

        let name = "spending-limit-\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        store.removePersistentDomain(forName: name)
        store.set("USD", forKey: Preferences.Key.defaultCurrency)
        let model = SpendingModel(
            services: services, range: .allTime, defaults: store, leftGroups: LeftGroupsStore(defaults: store), now: { now }
        )
        await model.ratesLoaded()

        #expect(model.summary.months.count == SpendingRange.mostMonths)
        #expect(model.share == usdAmount(7_000))
        #expect(model.bucket?.months.first == 2_000)
    }
}
