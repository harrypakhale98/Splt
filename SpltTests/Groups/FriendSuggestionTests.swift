import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Friend suggestions")
struct FriendSuggestionTests {
    private let ruchita = Person(name: "Ruchita Shah")
    private let rubén = Person(name: "Rubén")
    private let mary = Person(name: "Mary-Ann O'Neil")
    private let alan = Person(name: "Alan")

    // MARK: Matching

    @Test func aHalfTypedFirstNameFindsTheFriend() {
        #expect(FriendMatcher.matches(for: "ruc", in: [ruchita, mary]).map(\.id) == [ruchita.id])
        #expect(FriendMatcher.matches(for: " RUCHITA S ", in: [ruchita]).map(\.id) == [ruchita.id])
    }

    @Test func anyWordInTheNameCounts() {
        #expect(FriendMatcher.matches(for: "sha", in: [ruchita]).map(\.id) == [ruchita.id])
        #expect(FriendMatcher.matches(for: "ann", in: [mary]).map(\.id) == [mary.id])
        #expect(FriendMatcher.matches(for: "neil", in: [mary]).map(\.id) == [mary.id])
    }

    @Test func caseAndAccentsDontMatter() {
        #expect(FriendMatcher.matches(for: "RUBEN", in: [rubén]).map(\.id) == [rubén.id])
    }

    @Test func theMiddleOfAWordIsNoMatch() {
        #expect(FriendMatcher.matches(for: "hit", in: [ruchita]).isEmpty)
        #expect(FriendMatcher.matches(for: "   ", in: [ruchita]).isEmpty)
    }

    @Test func theWholeNameComesFirstThenStartsThenLaterWords() {
        let shahrukh = Person(name: "Shahrukh")
        let sha = Person(name: "Sha")
        let found = FriendMatcher.matches(for: "sha", in: [ruchita, shahrukh, sha])
        #expect(found.map(\.id) == [sha.id, shahrukh.id, ruchita.id])
    }

    @Test func showsAtMostThree() {
        let friends = ["Sam", "Sami", "Samir", "Samuel"].map { Person(name: $0) }
        #expect(FriendMatcher.matches(for: "sa", in: friends).count == 3)
    }

    // MARK: New Group

    private func newGroup(_ services: DataServices) -> CreateGroupViewModel {
        CreateGroupViewModel(
            services: services, defaultCurrencyCode: "EUR", today: utcDate(2026, 5, 8), calendar: GroupsTestCalendar.utc
        )
    }

    @Test func returnOnAHalfTypedNameAddsTheFriendNotANewPerson() throws {
        let fixture = try Fixture()
        let model = newGroup(fixture.services)
        #expect(model.addTypedMember("pri"))
        #expect(model.isSelected(fixture.priya))
        #expect(model.members.count == 1)

        model.name = "Dinner"
        let peopleBefore = try fixture.services.people.allPeople().count
        let id = try model.create()
        #expect(try fixture.services.groups.group(id: id)?.memberIDs == [fixture.me.id, fixture.priya.id])
        #expect(try fixture.services.people.allPeople().count == peopleBefore)
    }

    @Test func returnSkipsAFriendAlreadyOnTheList() throws {
        let fixture = try Fixture()
        let sal = Person(name: "Sal")
        try fixture.services.people.add(sal)
        let model = newGroup(fixture.services)
        model.toggle(fixture.sam)
        #expect(model.addTypedMember("sa"))
        #expect(model.isSelected(sal))
        // everyone "sa" matches is on the list now, so nobody new called Sa appears
        #expect(!model.addTypedMember("sa"))
        #expect(model.members.count == 2)
    }

    @Test func aNameNoFriendMatchesIsANewPerson() throws {
        let fixture = try Fixture()
        let model = newGroup(fixture.services)
        #expect(model.friendSuggestions(for: "Zoe").isEmpty)
        #expect(!model.offersNewPerson(for: "Zoe"))
        #expect(model.addTypedMember("Zoe"))
        #expect(model.members.map(\.name) == ["Zoe"])
        #expect(model.members.first?.existingID == nil)
    }

    @Test func aNewPersonWhoseNameStartsLikeAFriendIsStillAChoice() throws {
        let services = try DataServices.inMemory()
        try services.people.add(alan)
        let model = newGroup(services)
        #expect(model.friendSuggestions(for: "Al").map(\.id) == [alan.id])
        #expect(model.offersNewPerson(for: "Al"))
        #expect(model.addMember(named: "Al"))
        #expect(model.members.first?.existingID == nil)
        // the whole name of a friend is that friend, so it isn't offered as someone new
        #expect(!model.offersNewPerson(for: "alan"))
    }

    // MARK: Group Settings

    private func settings(_ fixture: Fixture) -> GroupSettingsViewModel {
        GroupSettingsViewModel(
            groupID: fixture.group.id, services: fixture.services, leftGroups: isolatedLeftGroups(),
            now: { utcDate(2026, 5, 20) }, calendar: GroupsTestCalendar.utc
        )
    }

    @Test func settingsReturnOnAHalfTypedNameAddsTheFriend() throws {
        let fixture = try Fixture()
        try fixture.services.people.add(ruchita)
        let model = settings(fixture)
        let everyone = try fixture.services.people.allPeople().count
        model.addTypedMember("ruc")
        #expect(model.isMember(ruchita))
        #expect(try fixture.services.people.allPeople().count == everyone)
        #expect(model.errorMessage == nil)
    }

    @Test func settingsSaysWhenEveryoneItMatchesIsAlreadyIn() throws {
        let fixture = try Fixture()
        let model = settings(fixture)
        let everyone = try fixture.services.people.allPeople().count
        #expect(model.friendSuggestions(for: "pri").map(\.id) == [fixture.priya.id])
        model.addTypedMember("pri")
        #expect(try fixture.services.people.allPeople().count == everyone)
        #expect(model.errorMessage == "Priya is already in this group.")
    }
}
