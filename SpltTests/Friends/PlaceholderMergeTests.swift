import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Merging placeholders")
struct PlaceholderMergeTests {
    private func scene() throws -> (fixture: Fixture, placeholder: Person) {
        let fixture = try Fixture()
        let placeholder = Person(name: "Sam P", kind: .placeholder)
        try fixture.services.people.add(placeholder)
        try fixture.services.groups.addMember(placeholder.id, to: fixture.group.id)
        return (fixture, placeholder)
    }

    @Test func movesSharedExpensesToTheRealPerson() throws {
        let (fixture, placeholder) = try scene()
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [fixture.me.id, placeholder.id])
        try fixture.services.groups.create(trip)
        try fixture.services.expenses.add(Expense(
            groupID: trip.id, title: "Museum", total: usdAmount(2000), date: fixture.clock.start,
            paidBy: fixture.me.id, split: .equal(participants: [fixture.me.id, placeholder.id])
        ))

        let model = MergeFriendModel(placeholder: placeholder, services: fixture.services, merger: LivePlaceholderMerger(services: fixture.services))
        model.merge(into: fixture.sam)

        #expect(model.didMerge == fixture.sam)
        #expect(model.errorMessage == nil)
        let balance = try fixture.services.people.friendBalance(with: fixture.sam.id)
        #expect(balance.total == [usdAmount(1000)])
        #expect(try fixture.services.people.person(id: placeholder.id) == nil)
        let members = try #require(try fixture.services.groups.group(id: trip.id)).memberIDs
        #expect(members.contains(fixture.sam.id))
        #expect(!members.contains(placeholder.id))
    }

    @Test func refusesWhenBothAreInTheSameExpense() throws {
        let (fixture, placeholder) = try scene()
        try fixture.addExpense("Dinner", cents: 4000, splitBetween: [fixture.me.id, fixture.sam.id, placeholder.id])

        let model = MergeFriendModel(placeholder: placeholder, services: fixture.services, merger: LivePlaceholderMerger(services: fixture.services))
        model.merge(into: fixture.sam)

        #expect(model.didMerge == nil)
        #expect(model.errorMessage == MergeError.sharedRecord(1).message)
        #expect(try fixture.services.people.person(id: placeholder.id) != nil)
    }

    @Test func onlyPlaceholdersCanBeMerged() throws {
        let fixture = try Fixture()
        let merger = LivePlaceholderMerger(services: fixture.services)
        #expect(throws: MergeError.notAPlaceholder) {
            try merger.merge(fixture.sam.id, into: fixture.priya.id)
        }
        #expect(throws: MergeError.unknownPerson) {
            try merger.merge(PersonID(), into: fixture.priya.id)
        }
    }

    @Test func suggestsLookAlikesFirst() throws {
        let (fixture, placeholder) = try scene()
        let model = MergeFriendModel(placeholder: placeholder, services: fixture.services, merger: LivePlaceholderMerger(services: fixture.services))
        #expect(model.suggestions.map(\.name) == ["Sam"])
        #expect(model.others.map(\.name) == ["Priya"])
    }

    @Test func someoneBlockedIsNotOffered() throws {
        let (fixture, placeholder) = try scene()
        let visibility = FriendVisibilityStore(defaults: isolatedDefaults())
        visibility.set(.blocked, for: fixture.sam.id)
        visibility.set(.hidden, for: fixture.priya.id)
        let model = MergeFriendModel(
            placeholder: placeholder, services: fixture.services,
            merger: LivePlaceholderMerger(services: fixture.services), visibility: visibility
        )
        #expect(model.suggestions.isEmpty)
        #expect(model.others.map(\.name) == ["Priya"])
    }

    @Test func searchNarrowsBothLists() throws {
        let (fixture, placeholder) = try scene()
        let model = MergeFriendModel(
            placeholder: placeholder, services: fixture.services, merger: LivePlaceholderMerger(services: fixture.services),
            visibility: FriendVisibilityStore(defaults: isolatedDefaults())
        )
        model.query = "PRÍ"
        #expect(model.suggestions.isEmpty)
        #expect(model.others.map(\.name) == ["Priya"])
        model.query = "zoe"
        #expect(model.others.isEmpty)
        // nothing found isn't the same as nobody to merge with
        #expect(!model.hasNobody)
        model.query = ""
        #expect(model.suggestions.map(\.name) == ["Sam"])
    }

    /// Both people had direct expenses with you, so there are two hidden groups with the same friend. Neither
    /// amount moves or is added up: the rows say who each was made for.
    @Test func twoDirectGroupsWithTheSameFriendAreToldApart() throws {
        let (fixture, placeholder) = try scene()
        for (friend, cents) in [(fixture.sam, Int64(2000)), (placeholder, 600)] {
            let group = try DirectGroupResolver.group(with: friend.id, services: fixture.services)
            try fixture.services.expenses.add(Expense(
                groupID: group, title: "Coffee", total: usdAmount(cents), date: fixture.clock.start,
                paidBy: fixture.me.id, split: .equal(participants: [fixture.me.id, friend.id])
            ))
        }
        try LivePlaceholderMerger(services: fixture.services).merge(placeholder.id, into: fixture.sam.id)

        let page = FriendDetailModel(friendID: fixture.sam.id, services: fixture.services)
        let rows = Dictionary(uniqueKeysWithValues: page.groupRows.map { ($0.name, $0.amounts) })
        #expect(rows == ["Direct expenses (Sam)": [usdAmount(1000)], "Direct expenses (Sam P)": [usdAmount(300)]])
        #expect(page.balance == [usdAmount(1300)])
        #expect(Set(page.legs.map(\.groupName)) == ["Direct expenses (Sam)", "Direct expenses (Sam P)"])
        // a reminder goes to Sam, who was never called anything else
        #expect(page.groupNamesOwedToYou == ["Direct expenses"])
    }

    @Test func directGroupsMadeUnderTheSameNameAreNumbered() {
        let me = PersonID(), sam = PersonID(), priya = PersonID()
        func direct(_ name: String, with friend: PersonID, daysAgo: Double) -> SplitGroup {
            SplitGroup(
                name: name, currencyCode: "USD", kind: .friend, memberIDs: [me, friend],
                createdAt: utcDate(2026, 5, 20).addingTimeInterval(-daysAgo * 86_400)
            )
        }
        let old = direct("Sam", with: sam, daysAgo: 9), new = direct("sam ", with: sam, daysAgo: 1)
        let other = direct("Priya", with: priya, daysAgo: 5)
        let names = SettleLeg.displayNames(of: [new, other, old])
        #expect(names[old.id] == "Direct expenses (1)")
        #expect(names[new.id] == "Direct expenses (2)")
        #expect(names[other.id] == "Direct expenses")
    }
}
