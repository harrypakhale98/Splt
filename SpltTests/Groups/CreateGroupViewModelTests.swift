import Foundation
import SpltCore
import Testing
import UIKit
@testable import Splt

@MainActor
@Suite("Create group")
struct CreateGroupViewModelTests {
    private func makeModel(
        _ services: DataServices, today: Date = utcDate(2026, 5, 8),
        visibility: FriendVisibilityStore = FriendVisibilityStore(defaults: isolatedDefaults())
    ) -> CreateGroupViewModel {
        CreateGroupViewModel(
            services: services, defaultCurrencyCode: "EUR", today: today, calendar: GroupsTestCalendar.utc, visibility: visibility
        )
    }

    @Test func needsAName() throws {
        let model = makeModel(try DataServices.inMemory())
        #expect(!model.canCreate)
        model.name = "   "
        #expect(!model.canCreate)
        model.name = "Flat"
        #expect(model.canCreate)
    }

    @Test func startsWithTheDefaultCurrency() throws {
        #expect(makeModel(try DataServices.inMemory()).currencyCode == "EUR")
    }

    @Test func aTripCannotEndBeforeItStarts() throws {
        let model = makeModel(try DataServices.inMemory())
        model.name = "Lisbon"
        model.selectTemplate(.trip)
        #expect(model.canCreate)
        model.tripEnd = model.tripStart.addingTimeInterval(-86_400)
        #expect(!model.canCreate)
    }

    @Test func movingTheStartPastTheEndMovesTheEnd() throws {
        let model = makeModel(try DataServices.inMemory())
        model.selectTemplate(.trip)
        model.tripStart = model.tripEnd.addingTimeInterval(86_400 * 3)
        model.tripStartChanged()
        #expect(model.tripEnd == model.tripStart)
    }

    /// Typed with a second space, as Add Friend reads it.
    @Test func extraSpacesInANameAreTheSamePerson() throws {
        let services = try DataServices.inMemory()
        _ = try services.people.ensureMe(name: "Jamie Rivera")
        let hana = Person(name: "Hana Mori")
        try services.people.add(hana)
        let model = makeModel(services)
        model.name = "Weekend"
        #expect(!model.offersNewPerson(for: "Hana  Mori"))
        #expect(model.addTypedMember("Hana  Mori"))
        #expect(model.members.map(\.existingID) == [hana.id])
        #expect(model.addMember(named: "Lea  Roth"))
        #expect(!model.addMember(named: "Lea Roth"))
        #expect(!model.addMember(named: "Jamie   Rivera"))
        #expect(model.members.map(\.name) == ["Hana Mori", "Lea Roth"])
        let group = try #require(try services.groups.group(id: try model.create(leftoverName: "Hana   Mori")))
        #expect(group.memberIDs.count == 3)
    }

    /// Three people with one name: the one in the Friends list is meant, then the hidden one, then the blocked one,
    /// as in Add Friend, whichever comes first in the store and however the name is typed in.
    @Test func aNameSeveralPeopleHaveIsTheOneAddFriendWouldTake() throws {
        let services = try DataServices.inMemory()
        _ = try services.people.ensureMe(name: "Jamie")
        for name in ["Alex", "alex", "ALEX"] { try services.people.add(Person(name: name)) }
        let alexes = try services.people.friends().map(\.id)
        for start in 0..<3 {
            let blocked = alexes[start], hidden = alexes[(start + 1) % 3], visible = alexes[(start + 2) % 3]
            let visibility = FriendVisibilityStore(defaults: isolatedDefaults())
            visibility.set(.blocked, for: blocked)
            visibility.set(.hidden, for: hidden)
            func added(_ add: (CreateGroupViewModel) -> Bool) -> [PersonID?] {
                let model = makeModel(services, visibility: visibility)
                #expect(add(model))
                return model.members.map(\.existingID)
            }
            #expect(added { $0.addMember(named: "Alex") } == [visible])
            #expect(added { $0.addTypedMember("Alex") } == [visible])
            #expect(added { $0.addTypedMember("al") } == [visible])
            #expect(makeModel(services, visibility: visibility).friendSuggestions(for: "alex").map(\.id) == [visible, hidden])
            visibility.set(.blocked, for: visible)
            #expect(added { $0.addMember(named: "Alex") } == [hidden])
        }
    }

    @Test func creatingAddsYouAndPlaceholdersForNamedPeople() throws {
        let services = try DataServices.inMemory()
        let model = makeModel(services)
        model.name = "Weekend"
        #expect(model.addMember(named: "  Alex "))
        #expect(model.addMember(named: "Jo", contactHint: "jo@example.com"))

        let id = try model.create()
        let group = try #require(try services.groups.group(id: id))
        #expect(group.name == "Weekend")
        #expect(group.currencyCode == "EUR")
        #expect(group.memberIDs.count == 3)

        let me = try #require(try services.people.me())
        #expect(group.memberIDs.first == me.id)
        let others = try services.people.people(ids: Array(group.memberIDs.dropFirst()))
        #expect(others.map(\.name) == ["Alex", "Jo"])
        #expect(others.allSatisfy { $0.isPlaceholder })
        #expect(others.last?.contactHint == "jo@example.com")
    }

    @Test func duplicateAndBlankNamesAreIgnored() throws {
        let model = makeModel(try DataServices.inMemory())
        #expect(model.addMember(named: "Alex"))
        #expect(!model.addMember(named: "alex"))
        #expect(!model.addMember(named: "   "))
        #expect(model.members.count == 1)
    }

    @Test func friendsAreReusedNotDuplicated() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture.services)
        #expect(Set(model.friends.map(\.id)) == [fixture.sam.id, fixture.priya.id])
        model.name = "Dinner club"
        model.toggle(fixture.sam)
        #expect(model.isSelected(fixture.sam))
        let peopleBefore = try fixture.services.people.allPeople().count

        let id = try model.create()
        let group = try #require(try fixture.services.groups.group(id: id))
        #expect(group.memberIDs == [fixture.me.id, fixture.sam.id])
        #expect(try fixture.services.people.allPeople().count == peopleBefore)

        model.toggle(fixture.sam)
        #expect(!model.isSelected(fixture.sam))
    }

    @Test func aTypedNameOfAFriendIsThatFriend() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture.services)
        model.name = "Dinner club"
        #expect(model.addMember(named: "  sám "))
        #expect(model.isSelected(fixture.sam))
        #expect(!model.addMember(named: "Sam"))
        #expect(model.addContact(MemberDraft(name: "PRIYA", contactHint: "priya@example.com")))
        let peopleBefore = try fixture.services.people.allPeople().count

        let id = try model.create()
        let group = try #require(try fixture.services.groups.group(id: id))
        #expect(group.memberIDs == [fixture.me.id, fixture.sam.id, fixture.priya.id])
        #expect(try fixture.services.people.allPeople().count == peopleBefore)
    }

    // MARK: Work that closing would lose

    @Test func anUntouchedFormHasNothingToLose() throws {
        let model = makeModel(try DataServices.inMemory())
        #expect(!model.hasUnsavedWork())
        #expect(!model.hasUnsavedWork(typing: "  "))
    }

    @Test func anythingTypedOrChosenCountsUntilTheGroupIsMade() throws {
        let fixture = try Fixture()
        #expect(makeModel(fixture.services).hasUnsavedWork(typing: "Al"))
        let withMember = makeModel(fixture.services)
        withMember.toggle(fixture.sam)
        #expect(withMember.hasUnsavedWork())
        let withCurrency = makeModel(fixture.services)
        withCurrency.currencyCode = "GBP"
        #expect(withCurrency.hasUnsavedWork())
        let trip = makeModel(fixture.services)
        trip.selectTemplate(.trip)
        #expect(trip.hasUnsavedWork())

        let model = makeModel(fixture.services)
        model.name = "Dinner"
        #expect(model.hasUnsavedWork())
        _ = try model.create()
        // saved, so opening the new group is never held back
        #expect(!model.hasUnsavedWork(typing: "Al"))
    }

    // MARK: A name still in the field

    @Test func createAddsANameStillInTheField() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture.services)
        model.name = "Dinner club"
        let id = try model.create(leftoverName: " Alex ")
        let group = try #require(try fixture.services.groups.group(id: id))
        #expect(try fixture.services.people.people(ids: group.memberIDs).map(\.name) == ["Me", "Alex"])
    }

    @Test func aLeftoverNameIsReadAsReturnWouldAndNeverAddedTwice() throws {
        let fixture = try Fixture()
        try fixture.services.people.add(Person(name: "Samantha", kind: .placeholder))
        // part of a friend's name is that friend
        let half = makeModel(fixture.services)
        half.name = "Half"
        let first = try #require(try fixture.services.groups.group(id: try half.create(leftoverName: "pri")))
        #expect(first.memberIDs == [fixture.me.id, fixture.priya.id])
        // Sam is listed already, and the text doesn't become Samantha either
        let listed = makeModel(fixture.services)
        listed.name = "Listed"
        listed.toggle(fixture.sam)
        let second = try #require(try fixture.services.groups.group(id: try listed.create(leftoverName: "sam")))
        #expect(second.memberIDs == [fixture.me.id, fixture.sam.id])
        #expect(listed.alreadyAddedMessage == nil)
    }

    // MARK: Contacts

    @Test func aContactAlreadyOnTheListSaysSo() throws {
        let model = makeModel(try DataServices.inMemory())
        #expect(model.addContact(MemberDraft(name: "Kate Bell")))
        #expect(model.alreadyAddedMessage == nil)
        #expect(!model.addContact(MemberDraft(name: "kate bell", contactHint: "555-0100")))
        #expect(model.alreadyAddedMessage == "Kate Bell is already in this group.")
        // listed once, and the number is left alone
        #expect(model.members.map(\.name) == ["Kate Bell"])
        #expect(model.members.first?.contactHint == nil)
    }

    @Test func aContactOfTheSameNameNeverChangesWhoAFriendIsPaidAt() throws {
        let fixture = try Fixture()
        let people = fixture.services.people
        let hana = Person(name: "Hana", kind: .placeholder)
        let ken = Person(name: "Ken", contactHint: "ken@example.com", kind: .placeholder)
        try people.add(hana)
        try people.add(ken)
        let model = makeModel(fixture.services)
        model.name = "Dinner club"
        for person in [hana, ken, fixture.sam] {
            #expect(model.addContact(MemberDraft(name: person.name, contactHint: "555-0100")))
        }
        _ = try model.create()
        #expect(try people.person(id: hana.id)?.contactHint == nil)
        #expect(try people.person(id: ken.id)?.contactHint == "ken@example.com")
        #expect(try people.person(id: fixture.sam.id)?.contactHint == fixture.sam.contactHint)
        #expect(fixture.sam.contactHint != "555-0100")
    }

    @Test func removingAMemberDropsItFromTheList() throws {
        let model = makeModel(try DataServices.inMemory())
        model.addMember(named: "Alex")
        model.addMember(named: "Jo")
        model.removeMembers(at: IndexSet(integer: 0))
        #expect(model.members.map(\.name) == ["Jo"])
    }

    @Test func aSecondCreateStoresNothing() throws {
        let services = try DataServices.inMemory()
        let model = makeModel(services)
        model.name = "Trip"
        model.addMember(named: "Alex")
        let first = try model.create()
        let peopleAfterFirst = try services.people.allPeople().count
        let second = try model.create()
        let groups = try services.groups.groups(includeArchived: true)
        let people = try services.people.allPeople()
        #expect(second == first)
        #expect(groups.count == 1)
        #expect(people.count == peopleAfterFirst)
    }

    @Test func templatesPickKindAndSymbol() throws {
        let services = try DataServices.inMemory()
        let model = makeModel(services)
        model.name = "Place"

        model.selectTemplate(.home)
        #expect(model.template.kind == .standard)
        #expect(model.symbol == "house.fill")

        model.selectTemplate(.couple)
        #expect(model.symbol == "heart.fill")

        let id = try model.create()
        let group = try #require(try services.groups.group(id: id))
        #expect(group.kind == .couple)
        #expect(group.tripStart == nil && group.tripEnd == nil)
    }

    @Test func tripsKeepTheirDates() throws {
        let services = try DataServices.inMemory()
        let model = makeModel(services, today: utcDate(2026, 5, 8))
        model.name = "Lisbon"
        model.selectTemplate(.trip)
        let id = try model.create()
        let group = try #require(try services.groups.group(id: id))
        #expect(group.kind == .trip)
        // saved as calendar days, so they read the same in every time zone
        #expect(group.tripStart == TripDay.stored(utcDate(2026, 5, 8), calendar: GroupsTestCalendar.utc))
        #expect(group.tripEnd == TripDay.stored(utcDate(2026, 5, 14), calendar: GroupsTestCalendar.utc))
    }

    @Test func theNameSuggestsASymbolUntilOneIsChosen() throws {
        let model = makeModel(try DataServices.inMemory())
        model.name = "Ski weekend"
        model.nameChanged()
        #expect(model.symbol == "figure.skiing.downhill")

        model.chooseSymbol("star.fill")
        model.name = "Beach days"
        model.nameChanged()
        model.selectTemplate(.trip)
        #expect(model.symbol == "star.fill")
    }

    @Test func simplifyDebtsIsSaved() throws {
        let services = try DataServices.inMemory()
        let model = makeModel(services)
        model.name = "Flat"
        model.simplifiesDebts = false
        let id = try model.create()
        #expect(try services.groups.group(id: id)?.simplifiesDebts == false)
    }

    @Test func creatingGroupsDoesNotNeedAnExistingProfile() throws {
        let services = try DataServices.inMemory()
        #expect(try services.people.me() == nil)
        let model = makeModel(services)
        model.name = "First"
        _ = try model.create()
        #expect(try services.people.me() != nil)
    }

    // MARK: Your own name, and names already listed

    @Test func yourOwnNameAddsNobody() throws {
        let services = try DataServices.inMemory()
        _ = try services.people.ensureMe(name: "Jamie Rivera")
        let model = makeModel(services)
        for name in ["Jamie Rivera", " jamie rivera ", "You"] {
            model.alreadyAddedMessage = nil
            #expect(!model.addMember(named: name))
            #expect(!model.addTypedMember(name))
            #expect(model.alreadyAddedMessage == "You're already in this group.")
        }
        #expect(!model.addContact(MemberDraft(name: "Jamie Rivera", contactHint: "555-0100")))
        #expect(model.members.isEmpty)
        // left in the field, it is no reason to stop
        model.name = "Flat"
        model.alreadyAddedMessage = nil
        let id = try model.create(leftoverName: "Jamie Rivera")
        #expect(try services.groups.group(id: id)?.memberIDs.count == 1)
        #expect(model.alreadyAddedMessage == nil)
    }

    @Test func aFriendWithYourNameCanStillBeAdded() throws {
        let services = try DataServices.inMemory()
        _ = try services.people.ensureMe(name: "Sam")
        let sam = Person(name: "Sam", kind: .placeholder)
        try services.people.add(sam)
        let model = makeModel(services)
        #expect(model.addMember(named: "Sam"))
        #expect(model.members.first?.existingID == sam.id)
    }

    @Test func aNameAlreadyListedSaysSo() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture.services)
        #expect(model.addTypedMember("Sam"))
        #expect(model.alreadyAddedMessage == nil)
        // the whole name, and one that only matches people who are listed
        for typed in ["sam", "Sa"] {
            model.alreadyAddedMessage = nil
            #expect(!model.addTypedMember(typed))
            #expect(model.alreadyAddedMessage == "Sam is already in this group.")
        }
        #expect(model.members.count == 1)
    }
}

@Suite("Symbols")
struct GroupSymbolTests {
    @Test func suggestsFromKeywordsAndPlurals() {
        #expect(GroupSymbolSuggester.symbol(for: "Lisbon Trip") == "airplane")
        #expect(GroupSymbolSuggester.symbol(for: "Flat 4B") == "house.fill")
        #expect(GroupSymbolSuggester.symbol(for: "Weekly groceries") == "cart.fill")
        #expect(GroupSymbolSuggester.symbol(for: "Birthdays") == "gift.fill")
        #expect(GroupSymbolSuggester.symbol(for: "Zzz") == nil)
        #expect(GroupSymbolSuggester.symbol(for: "") == nil)
    }

    @Test func everyOfferedSymbolExists() {
        for symbol in GroupSymbols.all {
            #expect(UIImage(systemName: symbol) != nil, "missing symbol \(symbol)")
        }
        #expect(Set(GroupSymbols.all).count == GroupSymbols.all.count)
    }

    @Test func everyTemplateSymbolAndSuggestionExists() {
        for template in GroupTemplate.allCases {
            #expect(UIImage(systemName: template.defaultSymbol) != nil)
        }
    }
}
