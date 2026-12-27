import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Group settings")
struct GroupSettingsViewModelTests {
    private func makeModel(
        _ fixture: Fixture, groupID: GroupID? = nil, leftGroups: LeftGroupsStore = isolatedLeftGroups(),
        visibility: FriendVisibilityStore = FriendVisibilityStore(defaults: isolatedDefaults())
    ) -> GroupSettingsViewModel {
        let model = GroupSettingsViewModel(
            groupID: groupID ?? fixture.group.id, services: fixture.services, leftGroups: leftGroups,
            now: { utcDate(2026, 5, 20) }, calendar: GroupsTestCalendar.utc, visibility: visibility
        )
        model.locale = GroupsTestCalendar.english
        return model
    }

    // MARK: Editing

    @Test func loadsTheCurrentValues() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        #expect(model.name == "Flat")
        #expect(model.currencyCode == "USD")
        #expect(model.memberRows.count == 3)
        #expect(!model.isTrip)
        #expect(model.canSave)
    }

    @Test func savingChangesNameSymbolAndCurrency() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.name = "  Flat 4B "
        model.chooseSymbol("house.fill")
        model.currencyCode = "eur"
        try model.save()

        let saved = try #require(try fixture.services.groups.group(id: fixture.group.id))
        #expect(saved.name == "Flat 4B")
        #expect(saved.symbol == "house.fill")
        #expect(saved.currencyCode == "EUR")
        #expect(saved.memberIDs == fixture.group.memberIDs)
    }

    @Test func aBlankNameCannotBeSaved() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.name = "   "
        #expect(!model.canSave)
        try model.save()
        #expect(try fixture.services.groups.group(id: fixture.group.id)?.name == "Flat")
    }

    private func tripFixture() throws -> (Fixture, SplitGroup) {
        let fixture = try Fixture()
        let trip = SplitGroup(
            name: "Lisbon", currencyCode: "EUR", kind: .trip, memberIDs: [fixture.me.id, fixture.sam.id],
            tripStart: utcDate(2026, 5, 8), tripEnd: utcDate(2026, 5, 14)
        )
        try fixture.services.groups.create(trip)
        return (fixture, trip)
    }

    @Test func aRateStartsWithTheDefaultCurrencySetting() throws {
        let (fixture, trip) = try tripFixture()
        func suggested(_ setting: String) -> String {
            GroupSettingsViewModel(
                groupID: trip.id, services: fixture.services, leftGroups: isolatedLeftGroups(), defaultCurrencyCode: setting
            ).rateCurrencyCode
        }
        #expect(suggested("CHF") == "CHF")
        #expect(suggested("JPY") == "JPY")
        // the trip's own currency needs no rate
        #expect(suggested("EUR") == "USD")
    }

    @Test func tripDatesAndAPinnedRateAreSaved() throws {
        let (fixture, trip) = try tripFixture()
        let model = makeModel(fixture, groupID: trip.id)
        #expect(model.isTrip)
        #expect(model.tripStart == utcDate(2026, 5, 8))

        model.tripEnd = utcDate(2026, 5, 20)
        model.pinsRate = true
        model.rateCurrencyCode = "USD"
        model.rateText = "0.92"
        #expect(model.canSave)
        try model.save()

        let saved = try #require(try fixture.services.groups.group(id: trip.id))
        #expect(saved.tripEnd == TripDay.stored(utcDate(2026, 5, 20), calendar: GroupsTestCalendar.utc))
        #expect(saved.pinnedRate == PinnedRate(from: "USD", to: "EUR", rate: Decimal(string: "0.92")!))

        let reloaded = makeModel(fixture, groupID: trip.id)
        #expect(reloaded.pinsRate)
        #expect(reloaded.rateCurrencyCode == "USD")
        #expect(reloaded.rate == Decimal(string: "0.92"))

        reloaded.pinsRate = false
        try reloaded.save()
        #expect(try fixture.services.groups.group(id: trip.id)?.pinnedRate == nil)
    }

    @Test func aPinnedRateNeedsAValidRateAndAnotherCurrency() throws {
        let (fixture, trip) = try tripFixture()
        let model = makeModel(fixture, groupID: trip.id)
        model.pinsRate = true
        model.rateCurrencyCode = "USD"

        model.rateText = ""
        #expect(!model.canSave)
        model.rateText = "abc"
        #expect(!model.canSave)
        model.rateText = "0"
        #expect(!model.canSave)
        model.rateText = "1.1"
        #expect(model.canSave)
        model.rateCurrencyCode = "EUR"
        #expect(!model.canSave)
    }

    @Test func aTripCannotEndBeforeItStarts() throws {
        let (fixture, trip) = try tripFixture()
        let model = makeModel(fixture, groupID: trip.id)
        model.tripEnd = utcDate(2026, 5, 1)
        #expect(!model.canSave)
        model.tripStart = utcDate(2026, 5, 1)
        model.tripStartChanged()
        #expect(model.canSave)
    }

    @Test func rateTextFollowsTheLocale() {
        let german = Locale(identifier: "de_DE")
        #expect(RateInput.parse("1,08", locale: german) == Decimal(string: "1.08"))
        #expect(RateInput.parse("1.08", locale: GroupsTestCalendar.english) == Decimal(string: "1.08"))
        #expect(RateInput.parse(" 2 ", locale: GroupsTestCalendar.english) == 2)
        #expect(RateInput.parse("-1", locale: GroupsTestCalendar.english) == nil)
        #expect(RateInput.parse("x", locale: GroupsTestCalendar.english) == nil)
        #expect(RateInput.parse("1.08", locale: german) == Decimal(string: "1.08"))
        #expect(RateInput.parse("1,5", locale: GroupsTestCalendar.english) == Decimal(string: "1.5"))
        #expect(RateInput.parse("0.9", locale: Locale(identifier: "ar_SA")) == Decimal(string: "0.9"))
        #expect(RateInput.parse("\u{0660}\u{066B}\u{0669}", locale: Locale(identifier: "ar_SA")) == Decimal(string: "0.9"))
        #expect(RateInput.parse("25,000", locale: GroupsTestCalendar.english) == 25_000)
        #expect(RateInput.parse("1.085", locale: german) == 1_085)
        #expect(RateInput.parse("0.125", locale: german) == Decimal(string: "0.125"))
        #expect(RateInput.parse("0,125", locale: GroupsTestCalendar.english) == Decimal(string: "0.125"))
        #expect(RateInput.parse(".125", locale: german) == Decimal(string: "0.125"))
        #expect(RateInput.parse("1234,567", locale: GroupsTestCalendar.english) == Decimal(string: "1234.567"))
        #expect(RateInput.parse("1.08abc", locale: GroupsTestCalendar.english) == nil)
        #expect(RateInput.parse("1.2.3", locale: GroupsTestCalendar.english) == nil)
        #expect(RateInput.parse("1e3", locale: GroupsTestCalendar.english) == nil)
        #expect(RateInput.parse("0", locale: GroupsTestCalendar.english) == nil)
        #expect(RateInput.parse(".", locale: GroupsTestCalendar.english) == nil)
        #expect(RateInput.string(Decimal(string: "0.0065")!, locale: GroupsTestCalendar.english) == "0.0065")
        #expect(RateInput.string(Decimal(string: "0.00671234")!, locale: GroupsTestCalendar.english) == "0.00671234")
    }

    // MARK: Members

    @Test func aMemberWhoIsOwedCannotBeRemoved() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000, paidBy: fixture.sam)
        let model = makeModel(fixture)
        let row = try #require(model.memberRows.first { $0.person.id == fixture.sam.id })

        model.remove(row)
        let message = try #require(model.blockedMessage)
        #expect(message.contains("Sam"))
        #expect(message.contains("is owed $20.00"))
        #expect(model.memberRows.count == 3)
        #expect(try fixture.services.groups.group(id: fixture.group.id)?.memberIDs.contains(fixture.sam.id) == true)
    }

    @Test func aMemberWhoOwesCannotBeRemovedEither() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000, paidBy: fixture.me)
        let model = makeModel(fixture)
        let row = try #require(model.memberRows.first { $0.person.id == fixture.sam.id })
        model.remove(row)
        #expect(try #require(model.blockedMessage).contains("owes $10.00"))
    }

    private func addRent(_ fixture: Fixture) throws {
        try fixture.services.recurring.add(RecurringExpense(
            groupID: fixture.group.id, title: "Rent", total: usdAmount(900), payers: [fixture.me.id: usdAmount(900)],
            split: .equal(participants: [fixture.me.id, fixture.sam.id]),
            rule: RecurrenceRule(frequency: .monthly, startDate: fixture.clock.start)
        ))
    }

    @Test func aMemberOnARecurringExpenseIsToldWhichOne() throws {
        let fixture = try Fixture()
        try addRent(fixture)
        let model = makeModel(fixture)
        let sam = try #require(model.memberRows.first { $0.person.id == fixture.sam.id })
        #expect(!sam.canRemove)
        model.remove(sam)
        let message = try #require(model.blockedMessage)
        #expect(message.contains("Sam"))
        #expect(message.contains("Rent"))
        #expect(try fixture.services.groups.group(id: fixture.group.id)?.memberIDs.contains(fixture.sam.id) == true)

        model.blockedMessage = nil
        let priya = try #require(model.memberRows.first { $0.person.id == fixture.priya.id })
        #expect(priya.canRemove)
    }

    @Test func youCannotLeaveWhileOnARecurringExpense() async throws {
        let fixture = try Fixture()
        try addRent(fixture)
        let leftGroups = isolatedLeftGroups()
        let model = makeModel(fixture, leftGroups: leftGroups)
        let joined = JoinedSharing(groups: [fixture.group.id])
        await model.loadSharing(using: joined)
        let block = try #require(model.leaveBlock)
        #expect(block.contains("Rent"))
        #expect(await model.leave(using: joined) == false)
        #expect(!leftGroups.contains(fixture.group.id))
    }

    @Test func theRepositoryErrorNamesTheRecurringExpense() {
        #expect(GroupErrorMessage.text(for: DataError.memberOnRecurringExpense("Rent")).contains("Rent"))
    }

    @Test func aSettledMemberCanBeRemoved() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000, splitBetween: [fixture.me.id, fixture.sam.id])
        let model = makeModel(fixture)
        let row = try #require(model.memberRows.first { $0.person.id == fixture.priya.id })

        model.remove(row)
        #expect(model.blockedMessage == nil)
        #expect(model.memberRows.map(\.person.id).contains(fixture.priya.id) == false)
        #expect(model.friendsToAdd.map(\.id) == [fixture.priya.id])
    }

    // MARK: Removing someone who has the group

    private func shared(_ accepted: Set<String>, isOwner: Bool) -> GroupShareState {
        .shared(accepted: AcceptedParticipants(accepted), isOwner: isOwner)
    }

    /// Removes Sam, whose iCloud user is known, with `share` as what this phone knows about the group.
    private func removeSam(_ share: GroupShareState) throws -> GroupSettingsViewModel {
        let fixture = try Fixture()
        try fixture.services.people.claim(fixture.sam.id, cloudUserID: "_sam")
        fixture.services.memberStatus.publish([fixture.group.id: share], unlisted: .unknown)
        let model = makeModel(fixture)
        model.remove(try #require(model.memberRows.first { $0.id == fixture.sam.id }))
        #expect(!model.memberRows.contains { $0.id == fixture.sam.id })
        return model
    }

    @Test func removingSomeoneWhoJoinedSaysTheyStillHaveTheGroup() throws {
        let mine = try #require(try removeSam(shared(["_me", "_sam"], isOwner: true)).keptAccess)
        #expect(mine.canManageAccess)
        #expect(mine.title == "Sam Still Has This Group")
        #expect(mine.message == "They can see and change it until you remove them in Manage Access. They could still join again while anyone with the link can join.")
        // only the owner can end it
        let joined = try #require(try removeSam(shared(["_owner", "_me", "_sam"], isOwner: false)).keptAccess)
        #expect(!joined.canManageAccess)
        #expect(joined.title == "Sam Still Has This Group")
        #expect(joined.message == "Removing someone here doesn't take the group off their phone. Only the person who shared the group can do that.")
    }

    @Test func removingSomeoneWhoMayHaveJoinedOnlySaysTheyMayHaveTheGroup() throws {
        // a phone that joined can't always tell who else has
        let joined = try #require(try removeSam(shared(["_owner", "_me"], isOwner: false)).keptAccess)
        #expect(!joined.canManageAccess)
        #expect(joined.title == "Sam May Still Have This Group")
        #expect(joined.message == "Removing someone here doesn't take the group off their phone. Only the person who shared the group can do that.")

        // the owner's phone can't either for an older friend whose iCloud user it never learned
        let fixture = try Fixture()
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_me"], isOwner: true)], unlisted: .unknown)
        let model = makeModel(fixture)
        model.remove(try #require(model.memberRows.first { $0.id == fixture.sam.id }))
        let mine = try #require(model.keptAccess)
        #expect(mine.canManageAccess)
        #expect(mine.title == "Sam May Still Have This Group")
        #expect(mine.message == "If they joined, they can see and change it until you remove them in Manage Access. They could still join again while anyone with the link can join.")
    }

    @Test func someoneWithChangesOfTheirOwnMayHaveLostTheGroupSince() throws {
        let fixture = try Fixture()
        try fixture.services.people.claim(fixture.sam.id, cloudUserID: "_sam")
        let share = GroupShareState.shared(accepted: AcceptedParticipants(["_me"]), isOwner: true, active: [fixture.sam.id])
        fixture.services.memberStatus.publish([fixture.group.id: share], unlisted: .unknown)
        let model = makeModel(fixture)
        let row = try #require(model.memberRows.first { $0.id == fixture.sam.id })
        #expect(model.status(of: row) == .unknown)
        model.remove(row)
        #expect(model.keptAccess?.title == "Sam May Still Have This Group")
    }

    @Test func removingSomeoneWhoNeverHadTheGroupSaysNothingMore() throws {
        #expect(try removeSam(shared(["_me"], isOwner: true)).keptAccess == nil)
        #expect(try removeSam(.notShared).keptAccess == nil)
        // iCloud is off, so the group isn't known to be shared at all
        #expect(try removeSam(.unknown).keptAccess == nil)

        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_me"], isOwner: true)], unlisted: .unknown)
        let model = makeModel(fixture)
        model.remove(try #require(model.memberRows.first { $0.id == hana.id }))
        #expect(model.keptAccess == nil)
    }

    @Test func aShareNotReadYetStillCountsOnceSyncSaysWhoseItIs() async throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        await model.loadSharing(using: OwnerSharing())
        model.remove(try #require(model.memberRows.first { $0.id == fixture.sam.id }))
        #expect(model.keptAccess == GroupSettingsViewModel.KeptAccess(name: "Sam", isCertain: false, canManageAccess: true))
    }

    @Test func aRemovalThatDidNotHappenSaysNothingAboutAccess() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000)
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_me"], isOwner: true)], unlisted: .unknown)
        let model = makeModel(fixture)
        let row = try #require(model.memberRows.first { $0.id == fixture.sam.id })
        model.remove(row)
        #expect(model.blockedMessage != nil)
        #expect(model.keptAccess == nil)

        // nothing stops this one, but the group went while the sheet was open
        let gone = try Fixture()
        gone.services.memberStatus.publish([gone.group.id: shared(["_me"], isOwner: true)], unlisted: .unknown)
        let late = makeModel(gone)
        let lateRow = try #require(late.memberRows.first { $0.id == gone.sam.id })
        try gone.services.groups.delete(id: gone.group.id)
        late.remove(lateRow)
        #expect(late.errorMessage != nil)
        #expect(late.keptAccess == nil)
    }

    @Test func removalWorksOnceThePersonSettlesUp() throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000, splitBetween: [fixture.me.id, fixture.sam.id])
        try fixture.services.payments.settle(
            Debt(debtor: fixture.sam.id, creditor: fixture.me.id, amount: usdAmount(1500)),
            in: fixture.group.id, date: utcDate(2026, 5, 1)
        )
        let model = makeModel(fixture)
        let row = try #require(model.memberRows.first { $0.person.id == fixture.sam.id })
        model.remove(row)
        #expect(model.blockedMessage == nil)
        #expect(!model.memberRows.contains { $0.person.id == fixture.sam.id })
    }

    @Test func youCannotRemoveYourself() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        let mine = try #require(model.myRow)
        model.remove(mine)
        #expect(model.memberRows.count == 3)
    }

    @Test func addingByNameMakesAPlaceholderMember() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.addMember(named: " Alex ", contactHint: "alex@example.com")
        let row = try #require(model.memberRows.first { $0.person.name == "Alex" })
        #expect(row.person.isPlaceholder)
        #expect(row.person.contactHint == "alex@example.com")
        #expect(model.memberRows.count == 4)

        model.addMember(named: "   ")
        #expect(model.memberRows.count == 4)
    }

    @Test func typingANameAlreadyInTheGroupAddsNobody() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        let everyone = try fixture.services.people.allPeople().count
        model.addMember(named: " SAM ")
        #expect(model.memberRows.count == 3)
        #expect(try fixture.services.people.allPeople().count == everyone)
        #expect(model.errorMessage == "Sam is already in this group.")
    }

    @Test func typingTheNameOfAFriendAddsThatFriend() throws {
        let fixture = try Fixture()
        let outsider = Person(name: "Dee")
        try fixture.services.people.add(outsider)
        let model = makeModel(fixture)
        let everyone = try fixture.services.people.allPeople().count
        model.addMember(named: "dee")
        #expect(model.memberRows.map(\.person.id).contains(outsider.id))
        #expect(try fixture.services.people.allPeople().count == everyone)
        #expect(model.errorMessage == nil)
    }

    @Test func addingAFriendReusesThePerson() throws {
        let fixture = try Fixture()
        let outsider = Person(name: "Dee")
        try fixture.services.people.add(outsider)
        let model = makeModel(fixture)
        #expect(model.friendsToAdd.map(\.id) == [outsider.id])
        model.addMember(outsider)
        #expect(model.memberRows.map(\.person.id).contains(outsider.id))
        #expect(model.friendsToAdd.isEmpty)
    }

    // MARK: Leaving, archiving, deleting

    // MARK: A name still in the field, and contacts

    @Test func doneAddsANameStillInTheField() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        // the only change, so nothing else asks to be saved
        #expect(!model.hasFieldEdits)
        #expect(model.canSave)
        #expect(model.addLeftoverMember(" Alex "))
        try model.save()
        let group = try #require(try fixture.services.groups.group(id: fixture.group.id))
        #expect(try fixture.services.people.people(ids: group.memberIDs).map(\.name).contains("Alex"))
        #expect(model.addLeftoverMember("   "))
    }

    @Test func aLeftoverNameOfAMemberIsNoReasonToStop() throws {
        let fixture = try Fixture()
        try fixture.services.people.add(Person(name: "Samantha", kind: .placeholder))
        let model = makeModel(fixture)
        let before = model.memberRows.map(\.id)
        #expect(model.addLeftoverMember("sam"))
        #expect(model.memberRows.map(\.id) == before)
        #expect(model.errorMessage == nil)
    }

    @Test func aLeftoverNameThatCannotBeAddedKeepsTheSheetOpen() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        try fixture.services.groups.delete(id: fixture.group.id)
        #expect(!model.addLeftoverMember("Alex"))
        #expect(model.errorMessage != nil)
    }

    @Test func aContactOfTheSameNameNeverChangesWhoAFriendIsPaidAt() throws {
        let fixture = try Fixture()
        let people = fixture.services.people
        let hana = Person(name: "Hana", kind: .placeholder)
        let ken = Person(name: "Ken", contactHint: "ken@example.com", kind: .placeholder)
        try people.add(hana)
        try people.add(ken)
        let model = makeModel(fixture)
        #expect(model.addMember(named: "Hana", contactHint: "555-0100"))
        #expect(model.addMember(named: "Ken", contactHint: "555-0100"))
        #expect(try people.person(id: hana.id)?.contactHint == nil)
        #expect(try people.person(id: ken.id)?.contactHint == "ken@example.com")
        // Sam is in the group and on Splt
        #expect(!model.addMember(named: "Sam", contactHint: "555-0100"))
        #expect(model.errorMessage == "Sam is already in this group.")
        #expect(try people.person(id: fixture.sam.id)?.contactHint != "555-0100")
    }

    /// Typed with a second space, as Add Friend reads it.
    @Test func extraSpacesInANameAreTheSamePerson() throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana Mori"), old = Person(name: "Ken  Abe")
        try fixture.services.people.add(hana)
        try fixture.services.people.add(old)
        let model = makeModel(fixture)
        #expect(!model.offersNewPerson(for: "Hana  Mori"))
        #expect(model.addTypedMember(" Hana  Mori "))
        // and one saved with two spaces, before they were taken out
        #expect(model.addMember(named: "Ken Abe"))
        #expect(model.memberRows.suffix(2).map(\.id) == [hana.id, old.id])
        #expect(!model.addMember(named: "Hana   Mori"))
        #expect(model.addLeftoverMember("Hana  Mori"))
        #expect(model.memberRows.count == 5)
        #expect(model.addMember(named: "Lea  Roth"))
        #expect(model.memberRows.last?.person.name == "Lea Roth")
    }

    /// Three people with one name: the one in the Friends list is meant, then the hidden one, then the blocked one,
    /// as in Add Friend, whichever comes first in the store and however the name is typed in.
    @Test func aNameSeveralPeopleHaveIsTheOneAddFriendWouldTake() throws {
        for start in 0..<3 {
            let fixture = try Fixture()
            for name in ["Alex", "alex", "ALEX"] { try fixture.services.people.add(Person(name: name)) }
            let alexes = try fixture.services.people.friends().filter { $0.name.lowercased() == "alex" }.map(\.id)
            let blocked = alexes[start], hidden = alexes[(start + 1) % 3], visible = alexes[(start + 2) % 3]
            let visibility = FriendVisibilityStore(defaults: isolatedDefaults())
            visibility.set(.blocked, for: blocked)
            visibility.set(.hidden, for: hidden)
            func added(_ add: (GroupSettingsViewModel) -> Bool) throws -> PersonID? {
                let model = makeModel(fixture, visibility: visibility)
                #expect(add(model))
                #expect(model.memberRows.count == 4)
                let new = try #require(model.memberRows.last?.id)
                try fixture.services.groups.removeMember(new, from: fixture.group.id)
                return new
            }
            #expect(try added { $0.addMember(named: "Alex") } == visible)
            #expect(try added { $0.addTypedMember("Alex") } == visible)
            #expect(try added { $0.addTypedMember("al") } == visible)
            #expect(try added { $0.addLeftoverMember("Alex") } == visible)
            visibility.set(.blocked, for: visible)
            #expect(try added { $0.addMember(named: "Alex") } == hidden)
        }
    }

    @Test func youCanLeaveWhenSettled() async throws {
        let fixture = try Fixture()
        let leftGroups = isolatedLeftGroups()
        let model = makeModel(fixture, leftGroups: leftGroups)
        let joined = JoinedSharing(groups: [fixture.group.id])
        await model.loadSharing(using: joined)
        #expect(model.leaveBlock == nil)
        let left = await model.leave(using: joined)
        #expect(left)
        #expect(leftGroups.contains(fixture.group.id))
        let group = try #require(try fixture.services.groups.group(id: fixture.group.id))
        #expect(!group.memberIDs.contains(fixture.me.id))
    }

    private struct OwnerSharing: GroupSharing {
        func inviteURL(for groupID: GroupID, groupName: String) async throws -> URL { URL(string: "splt://group")! }
        func isInviteOnly(groupID: GroupID) async throws -> Bool { false }
        func leave(groupID: GroupID) async throws { Issue.record("An owner must not reach leave") }
        func isSharedByMe(groupID: GroupID) async -> Bool { true }
        func groupsSharedWithMe() async -> Set<GroupID> { [] }
        func groupsSharedByMe() async -> Set<GroupID> { [] }
    }

    @Test func aGroupOfYourOwnIsDeletedNotLeft() async throws {
        let fixture = try Fixture()
        let leftGroups = isolatedLeftGroups()
        let model = makeModel(fixture, leftGroups: leftGroups)
        #expect(!model.canLeave)
        #expect(!model.canDelete)
        await model.loadSharing(using: LocalGroupSharing())
        #expect(!model.canLeave)
        #expect(model.canDelete)

        #expect(await model.leave(using: LocalGroupSharing()) == false)
        #expect(model.leaveBlockedMessage?.contains("Delete this group instead") == true)
        #expect(model.blockedMessage == nil)
        #expect(!leftGroups.contains(fixture.group.id))
        #expect(try fixture.services.groups.group(id: fixture.group.id)?.memberIDs.contains(fixture.me.id) == true)
        #expect(model.delete())
    }

    @Test func aGroupYouJoinedIsLeftNotDeleted() async throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        await model.loadSharing(using: JoinedSharing(groups: [fixture.group.id]))
        #expect(model.canLeave)
        #expect(!model.canDelete)

        #expect(!model.delete())
        #expect(model.errorMessage?.contains("Leave it instead") == true)
        #expect(try fixture.services.groups.group(id: fixture.group.id) != nil)
    }

    @Test func theOwnerOfASharedGroupCannotLeaveAndIsToldWhatToDo() async throws {
        let fixture = try Fixture()
        let leftGroups = isolatedLeftGroups()
        let model = makeModel(fixture, leftGroups: leftGroups)
        await model.loadSharing(using: OwnerSharing())
        let block = try #require(model.leaveBlock)
        #expect(block.contains("Stop sharing in Manage Access"))
        #expect(block.contains("delete"))
        #expect(await model.leave(using: OwnerSharing()) == false)
        #expect(model.leaveBlockedMessage == block)
        #expect(!leftGroups.contains(fixture.group.id))
        #expect(try fixture.services.groups.group(id: fixture.group.id)?.memberIDs.contains(fixture.me.id) == true)
    }

    @Test func aShareMadeSinceTheScreenOpenedStillBlocksLeaving() async throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        #expect(await model.leave(using: OwnerSharing()) == false)
    }

    @Test func youCannotLeaveWithABalance() async throws {
        let fixture = try Fixture()
        try fixture.addExpense(cents: 3000)
        let leftGroups = isolatedLeftGroups()
        let model = makeModel(fixture, leftGroups: leftGroups)
        let joined = JoinedSharing(groups: [fixture.group.id])
        await model.loadSharing(using: joined)
        let block = try #require(model.leaveBlock)
        #expect(block.contains("You're owed $20.00"))
        #expect(await model.leave(using: joined) == false)
        #expect(model.leaveBlockedMessage == block)
        #expect(model.blockedMessage == nil)
        #expect(!leftGroups.contains(fixture.group.id))
        #expect(try fixture.services.groups.group(id: fixture.group.id)?.memberIDs.contains(fixture.me.id) == true)
    }

    @Test func aNetOfZeroWithDebtsLeftBlocksLeavingAndRemoving() async throws {
        // a chain, not a loop: Priya owes me and I owe Sam, so my net is zero but I still owe Sam
        let fixture = try Fixture(simplifies: false)
        try fixture.addExpense(cents: 1000, paidBy: fixture.me, splitBetween: [fixture.priya.id])
        try fixture.addExpense(cents: 1000, paidBy: fixture.sam, splitBetween: [fixture.me.id])
        let leftGroups = isolatedLeftGroups()
        let model = makeModel(fixture, leftGroups: leftGroups)
        let joined = JoinedSharing(groups: [fixture.group.id])
        await model.loadSharing(using: joined)
        #expect(try #require(model.myRow).balance.isEmpty)

        let block = try #require(model.leaveBlock)
        #expect(block.contains("debts with other members"))
        #expect(await model.leave(using: joined) == false)
        #expect(model.leaveBlockedMessage == block)
        #expect(!leftGroups.contains(fixture.group.id))
        #expect(try fixture.services.groups.group(id: fixture.group.id)?.memberIDs.contains(fixture.me.id) == true)

        // Sam in the middle of a chain this time
        let other = try Fixture(simplifies: false)
        try other.addExpense(cents: 1000, paidBy: other.sam, splitBetween: [other.priya.id])
        try other.addExpense(cents: 1000, paidBy: other.me, splitBetween: [other.sam.id])
        let otherModel = makeModel(other, leftGroups: isolatedLeftGroups())
        await otherModel.loadSharing(using: JoinedSharing(groups: [other.group.id]))
        let row = try #require(otherModel.memberRows.first { $0.person.id == other.sam.id })
        #expect(!row.canRemove)
        otherModel.remove(row)
        #expect(try #require(otherModel.blockedMessage).contains("Sam still has debts"))
        #expect(otherModel.memberRows.count == 3)
    }

    @Test func aLoopOfDebtsThatCancelsOutDoesNotBlockLeaving() async throws {
        // Priya owes me, I owe Sam and Sam owes Priya the same amount, so nobody owes anything
        let fixture = try Fixture(simplifies: false)
        try fixture.addExpense(cents: 1000, paidBy: fixture.me, splitBetween: [fixture.priya.id])
        try fixture.addExpense(cents: 1000, paidBy: fixture.sam, splitBetween: [fixture.me.id])
        try fixture.addExpense(cents: 1000, paidBy: fixture.priya, splitBetween: [fixture.sam.id])
        let model = makeModel(fixture, leftGroups: isolatedLeftGroups())
        await model.loadSharing(using: JoinedSharing(groups: [fixture.group.id]))
        #expect(model.leaveBlock == nil)
        #expect(try #require(model.memberRows.first { $0.person.id == fixture.sam.id }).canRemove)
    }

    @Test func aJoinedGroupCanAlwaysBeLeftInTheEnd() async throws {
        let fixture = try Fixture()
        // the last one in it
        let solo = SplitGroup(name: "Solo", currencyCode: "USD", memberIDs: [fixture.me.id])
        try fixture.services.groups.create(solo)
        let leftGroups = isolatedLeftGroups()
        let last = makeModel(fixture, groupID: solo.id, leftGroups: leftGroups)
        let joined = JoinedSharing(groups: [solo.id, fixture.group.id])
        await last.loadSharing(using: joined)
        #expect(last.leaveBlock == nil)
        #expect(await last.leave(using: joined))
        #expect(leftGroups.contains(solo.id))

        // already taken off the member list by its owner
        let tracker = fixture.services.makeChangeTracker()
        let record = try #require(try GroupRecord.find(recordName: fixture.group.id.description, in: tracker.context))
        record.memberIDs.removeAll { $0 == fixture.me.id.rawValue }
        try tracker.save()
        let removed = makeModel(fixture, leftGroups: leftGroups)
        await removed.loadSharing(using: joined)
        #expect(removed.myRow == nil)
        #expect(removed.leaveBlock == nil)
        #expect(await removed.leave(using: joined))
        #expect(leftGroups.contains(fixture.group.id))
    }

    @Test func aGroupOfYourOwnWithOnlyYouInItIsDeletedNotLeft() async throws {
        let fixture = try Fixture()
        let solo = SplitGroup(name: "Solo", currencyCode: "USD", memberIDs: [fixture.me.id])
        try fixture.services.groups.create(solo)
        let model = makeModel(fixture, groupID: solo.id)
        await model.loadSharing(using: LocalGroupSharing())
        #expect(model.leaveBlock?.contains("Delete this group instead") == true)
    }

    @Test func archiveAndRestoreToggle() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.toggleArchived()
        #expect(model.group?.isArchived == true)
        #expect(try fixture.services.groups.group(id: fixture.group.id)?.isArchived == true)
        model.toggleArchived()
        #expect(model.group?.isArchived == false)
    }

    @Test func deleteRemovesTheGroupAndItsExpenses() throws {
        let fixture = try Fixture()
        try fixture.addExpense()
        let model = makeModel(fixture)
        #expect(model.delete())
        #expect(try fixture.services.groups.group(id: fixture.group.id) == nil)
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).isEmpty)
    }

    @Test func savingKeepsWhatSyncedInWhileTheSheetWasOpen() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        // another member archives the group and renames it while this sheet is open
        var synced = try #require(try fixture.services.groups.group(id: fixture.group.id))
        synced.name = "Flat 2"
        synced.isArchived = true
        try fixture.services.groups.update(synced)
        model.chooseSymbol("house.fill")
        try model.save()
        let saved = try #require(try fixture.services.groups.group(id: fixture.group.id))
        #expect(saved.isArchived)
        #expect(saved.name == "Flat 2")
        #expect(saved.symbol == "house.fill")
    }

    @Test func movingTheStartOfATripWithNoEndKeepsTheDayItShowed() throws {
        let fixture = try Fixture()
        let trip = SplitGroup(
            name: "Porto", currencyCode: "EUR", kind: .trip, memberIDs: [fixture.me.id],
            tripStart: utcDate(2026, 3, 5), tripEnd: nil
        )
        try fixture.services.groups.create(trip)
        let model = makeModel(fixture, groupID: trip.id)
        model.tripStart = utcDate(2026, 3, 3)
        try model.save()
        let saved = try #require(try fixture.services.groups.group(id: trip.id))
        #expect(saved.tripStart == TripDay.stored(utcDate(2026, 3, 3), calendar: GroupsTestCalendar.utc))
        #expect(saved.tripEnd == TripDay.stored(utcDate(2026, 3, 5), calendar: GroupsTestCalendar.utc))
    }

    @Test func aRateEditedHereTakesItsCurrencyWithIt() throws {
        let (fixture, trip) = try tripFixture()
        let model = makeModel(fixture, groupID: trip.id)
        // another member switches the trip to pounds while this sheet is open
        var synced = try #require(try fixture.services.groups.group(id: trip.id))
        synced.currencyCode = "GBP"
        try fixture.services.groups.update(synced)
        model.pinsRate = true
        model.rateCurrencyCode = "USD"
        model.rateText = "0.92"
        try model.save()
        let saved = try #require(try fixture.services.groups.group(id: trip.id))
        // what this sheet showed is saved whole, so the rate always names the group's own currency
        #expect(saved.currencyCode == "EUR")
        #expect(saved.pinnedRate == PinnedRate(from: "USD", to: "EUR", rate: Decimal(string: "0.92")!))
    }

    @Test func aSecondSaveKeepsWhatSyncedInAfterTheFirst() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        // another member renames the group while this sheet is open
        var synced = try #require(try fixture.services.groups.group(id: fixture.group.id))
        synced.name = "Flat 2"
        try fixture.services.groups.update(synced)
        model.chooseSymbol("house.fill")
        try model.save()
        // the sheet still shows the old name, and is saved again
        try model.save()
        let saved = try #require(try fixture.services.groups.group(id: fixture.group.id))
        #expect(saved.name == "Flat 2")
        #expect(saved.symbol == "house.fill")
    }

    @Test func savingKeepsAnArchivedGroupArchived() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.toggleArchived()
        model.name = "Renamed"
        try model.save()
        let saved = try #require(try fixture.services.groups.group(id: fixture.group.id))
        #expect(saved.isArchived)
        #expect(saved.name == "Renamed")
    }
}
