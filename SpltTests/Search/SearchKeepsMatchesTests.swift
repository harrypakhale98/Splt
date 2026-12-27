import Foundation
import SpltCore
import Testing
@testable import Splt

private struct FixedReader: SearchIntentReader {
    var isAvailable = true
    var reading: SearchIntentReading

    func read(_ query: String, names: [String]) async throws -> SearchIntentReading { reading }
}

@MainActor
@Suite("Search keeps what the words found")
struct SearchKeepsMatchesTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// 15 June 2026.
    private let now = Date(timeIntervalSince1970: 1_781_524_800)

    private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func model(_ fixture: Fixture, reading: SearchIntentReading) -> SearchModel {
        let now = now
        return SearchModel(
            services: fixture.services,
            recentStore: RecentSearchesStore(defaults: isolatedDefaults()),
            visibility: FriendVisibilityStore(defaults: isolatedDefaults()),
            leftGroups: isolatedLeftGroups(),
            reader: FixedReader(reading: reading),
            now: { now },
            calendar: calendar,
            defaults: isolatedDefaults()
        )
    }

    /// "Pizza from märz" is a title here, and the model takes it for a question about March.
    @Test func aTitleThatMatchesStaysWhenTheModelReadsAQuestion() async throws {
        let fixture = try Fixture()
        try fixture.addExpense("Pizza from März", cents: 2000, date: day(2026, 5, 2, hour: 12))
        try fixture.addExpense("Taxi home", cents: 1500, date: day(2026, 3, 21, hour: 12))
        try fixture.addExpense("Groceries", cents: 1500, date: day(2026, 4, 2, hour: 12))
        var reading = SearchIntentReading()
        reading.month = 3
        let model = model(fixture, reading: reading)
        model.query = "pizza from märz"
        await model.search()
        #expect(model.expenses.map(\.title) == ["Pizza from März", "Taxi home"])

        // and after the data changes, with each expense once
        model.refresh()
        #expect(model.expenses.map(\.title) == ["Pizza from März", "Taxi home"])
    }

    @Test func anExpenseBothFindIsShownOnce() async throws {
        let fixture = try Fixture()
        try fixture.addExpense("Pizza from März", cents: 2000, date: day(2026, 3, 2, hour: 12))
        var reading = SearchIntentReading()
        reading.month = 3
        let model = model(fixture, reading: reading)
        model.query = "pizza from märz"
        await model.search()
        #expect(model.expenses.map(\.title) == ["Pizza from März"])
    }

    // MARK: Since

    private func period(_ query: String) -> Range<Date>? {
        NaturalSearchParser(
            people: [Person(name: "Sam Rivera")], now: now, calendar: calendar, locale: Locale(identifier: "en_US")
        ).parse(query).period
    }

    @Test func sinceRunsFromThenOn() {
        #expect(period("coffee since March") == day(2026, 3, 1)..<Date.distantFuture)
        #expect(period("coffee since may") == day(2026, 5, 1)..<Date.distantFuture)
        #expect(period("coffee since November") == day(2025, 11, 1)..<Date.distantFuture)
        #expect(period("coffee since march 2024") == day(2024, 3, 1)..<Date.distantFuture)
        #expect(period("coffee since 2024") == day(2024, 1, 1)..<Date.distantFuture)
        #expect(period("coffee since last month") == day(2026, 5, 1)..<Date.distantFuture)
        #expect(period("coffee since yesterday") == day(2026, 6, 14)..<Date.distantFuture)
    }

    @Test func otherPeriodsStillEnd() {
        #expect(period("coffee in March") == day(2026, 3, 1)..<day(2026, 4, 1))
        #expect(period("coffee last month") == day(2026, 5, 1)..<day(2026, 6, 1))
        #expect(period("coffee in 2025") == day(2025, 1, 1)..<day(2026, 1, 1))
    }

    @Test func sinceIsNotLookedForAsAWord() {
        let filter = NaturalSearchParser(people: [], now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
            .parse("taxi since last week")
        #expect(filter.terms.isEmpty || filter.terms == ["taxi"])
    }
}
