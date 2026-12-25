import AppIntents
import CoreSpotlight
import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Intent actions")
struct IntentActionsTests {
    private let english = Locale(identifier: "en_US")

    private func actions(_ fixture: Fixture) -> IntentActions {
        IntentActions(services: fixture.services, now: { fixture.clock.start }, defaults: isolatedDefaults())
    }

    @Test func anUnlockedDeviceIsNeededToReadOrChangeMoney() {
        #expect(AddExpenseIntent.authenticationPolicy == .requiresAuthentication)
        #expect(ViewBalanceIntent.authenticationPolicy == .requiresAuthentication)
    }

    @Test func addsAnExpenseToTheNewestGroupSplitEqually() throws {
        let fixture = try Fixture()
        let added = try actions(fixture).addExpense(title: "Pizza", amount: 30, group: nil, friend: nil)
        #expect(added.amount == usdAmount(3000))
        #expect(added.groupName == "Flat")
        let stored = try #require(try fixture.services.expenses.expenses(in: fixture.group.id).first)
        #expect(stored.title == "Pizza")
        #expect(stored.payers == [fixture.me.id: usdAmount(3000)])
        #expect(stored.split.participants == fixture.everyone)
        #expect(try fixture.services.people.friendBalance(with: fixture.sam.id).total == [usdAmount(1000)])
    }

    @Test func addsToAChosenGroup() throws {
        let fixture = try Fixture()
        let trip = SplitGroup(name: "Trip", currencyCode: "EUR", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        let added = try actions(fixture).addExpense(title: "Museum", amount: 24.5, group: trip.id.rawValue, friend: nil)
        #expect(added.amount == Money(minorUnits: 2450, currencyCode: "EUR"))
        #expect(try fixture.services.expenses.expenses(in: trip.id).count == 1)
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).isEmpty)
    }

    @Test func splitsTheGroupsUsualWay() throws {
        let fixture = try Fixture()
        let home = SplitGroup(name: "Home", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(home)
        try fixture.services.groups.setDefaultSplit(
            DefaultSplit(method: .percentages, weights: [fixture.me.id: 6000, fixture.sam.id: 4000]), for: home.id
        )
        try actions(fixture).addExpense(title: "Rent", amount: 2000, group: home.id.rawValue, friend: nil)
        let stored = try #require(try fixture.services.expenses.expenses(in: home.id).first)
        #expect(stored.split == .percentages(basisPoints: [fixture.me.id: 6000, fixture.sam.id: 4000]))
        #expect(try stored.shares().shares == [fixture.me.id: usdAmount(120_000), fixture.sam.id: usdAmount(80_000)])
    }

    @Test func addsToTheGroupYouUsedLast() throws {
        let fixture = try Fixture()
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        let defaults = isolatedDefaults()
        defaults.set(fixture.group.id.description, forKey: ExpenseFormModel.lastGroupKey)
        var actions = actions(fixture)
        actions.defaults = defaults
        let added = try actions.addExpense(title: "Pizza", amount: 30, group: nil, friend: nil)
        #expect(added.groupName == "Flat")
        #expect(try fixture.services.expenses.expenses(in: trip.id).isEmpty)
    }

    @Test func addsToTheDirectGroupWithAFriend() throws {
        let fixture = try Fixture()
        let added = try actions(fixture).addExpense(title: "Coffee", amount: 8, group: nil, friend: fixture.sam.id.rawValue)
        #expect(added.groupName == "Sam")
        let balance = try fixture.services.people.friendBalance(with: fixture.sam.id)
        #expect(balance.total == [usdAmount(400)])
    }

    @Test func saysAnExpenseIsWithAFriendAndToAGroup() throws {
        let fixture = try Fixture()
        let actions = actions(fixture)
        let coffee = try actions.addExpense(title: "Coffee", amount: 8, group: nil, friend: fixture.sam.id.rawValue)
        #expect(coffee.sentence(locale: english) == "Added Coffee, $8.00, with Sam.")
        let pizza = try actions.addExpense(title: "Pizza", amount: 30, group: fixture.group.id.rawValue, friend: nil)
        #expect(pizza.sentence(locale: english) == "Added Pizza, $30.00, to Flat.")
    }

    @Test func aFailedSaveNamesWhatWasNotSaved() {
        #expect(String(localized: IntentError(.saveFailed).localizedStringResource) == "The expense couldn't be saved. Try again.")
        #expect(String(localized: IntentError.paymentNotSaved.localizedStringResource) == "The payment couldn't be saved. Try again.")
    }

    @Test func refusesBadInput() throws {
        let fixture = try Fixture()
        let actions = actions(fixture)
        #expect(throws: IntentActions.Failure.badAmount) {
            try actions.addExpense(title: "Free", amount: 0, group: nil, friend: nil)
        }
        #expect(throws: IntentActions.Failure.badAmount) {
            try actions.addExpense(title: "Negative", amount: -5, group: nil, friend: nil)
        }
        #expect(throws: IntentActions.Failure.unknownGroup) {
            try actions.addExpense(title: "Lost", amount: 5, group: UUID(), friend: nil)
        }
        #expect(throws: IntentActions.Failure.unknownFriend) {
            try actions.addExpense(title: "Lost", amount: 5, group: nil, friend: UUID())
        }
    }

    @Test func needsAGroupWhenNoneExists() throws {
        let services = try DataServices.inMemory()
        _ = try services.people.ensureMe(name: "Me")
        #expect(throws: IntentActions.Failure.noGroup) {
            try IntentActions(services: services).addExpense(title: "Lunch", amount: 10, group: nil, friend: nil)
        }
    }

    @Test func blankTitlesGetADefault() throws {
        let fixture = try Fixture()
        let added = try actions(fixture).addExpense(title: "   ", amount: 5, group: nil, friend: nil)
        #expect(added.title == "Expense")
    }

    @Test func describesBalancesWithAFriend() throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        let actions = actions(fixture)
        #expect(try actions.balanceSentence(friend: fixture.sam.id.rawValue, group: nil, locale: english) == "Sam owes you $10.00.")
        try fixture.addExpense("Taxi", cents: 5000, paidBy: fixture.sam, splitBetween: [fixture.me.id, fixture.sam.id])
        // The group simplifies: Priya now pays Sam directly, which leaves you owing Sam less.
        #expect(try actions.balanceSentence(friend: fixture.sam.id.rawValue, group: nil, locale: english) == "You owe Sam $5.00.")
    }

    @Test func describesGroupAndOverallBalances() throws {
        let fixture = try Fixture()
        let actions = actions(fixture)
        #expect(try actions.balanceSentence(friend: nil, group: fixture.group.id.rawValue, locale: english) == "You're settled up in Flat.")
        #expect(try actions.balanceSentence(friend: nil, group: nil, locale: english) == "You're settled up.")
        try fixture.addExpense("Dinner", cents: 3000)
        #expect(try actions.balanceSentence(friend: nil, group: fixture.group.id.rawValue, locale: english) == "In Flat, you're owed $20.00.")
        #expect(try actions.balanceSentence(friend: nil, group: nil, locale: english) == "You're owed $20.00.")
    }

    @Test func overallLeadsWithTheNetAndSaysWhenYouAreEven() {
        let both = BalanceTotals(owedToYou: [Money(minorUnits: 5_000, currencyCode: "USD")], youOwe: [Money(minorUnits: 3_000, currencyCode: "USD")])
        #expect(IntentActions.overallSentence(both, locale: english) == "You're owed $20.00 overall. Friends owe you $50.00, and you owe $30.00.")
        let even = BalanceTotals(owedToYou: [Money(minorUnits: 1_000, currencyCode: "USD")], youOwe: [Money(minorUnits: 1_000, currencyCode: "USD")])
        #expect(IntentActions.overallSentence(even, locale: english) == "You're even: friends owe you $10.00, and you owe $10.00.")
    }

    @Test func withAGroupAndAFriendBothIntentsUseTheGroup() throws {
        let fixture = try Fixture()
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        let actions = actions(fixture)
        let added = try actions.addExpense(title: "Museum", amount: 20, group: trip.id.rawValue, friend: fixture.sam.id.rawValue)
        #expect(added.groupName == "Trip")
        #expect(try fixture.services.expenses.expenses(in: trip.id).count == 1)
        #expect(try actions.balanceSentence(friend: fixture.sam.id.rawValue, group: trip.id.rawValue, locale: english)
            == "In Trip, you're owed $10.00.")
    }

    @Test func unknownTargetsThrow() throws {
        let fixture = try Fixture()
        #expect(throws: IntentActions.Failure.unknownFriend) {
            try actions(fixture).balanceSentence(friend: UUID(), group: nil)
        }
        #expect(throws: IntentActions.Failure.unknownGroup) {
            try actions(fixture).balanceSentence(friend: nil, group: UUID())
        }
    }

    @Test func settledFriendsAreSaidSo() {
        #expect(IntentActions.sentence(about: "Sam", amounts: [], locale: english) == "You and Sam are settled up.")
        #expect(IntentActions.sentence(about: "Sam", amounts: [usdAmount(100), Money(minorUnits: -200, currencyCode: "EUR")], locale: english)
            == "Sam owes you $1.00, and you owe Sam \u{20AC}2.00.")
    }
}

@Suite("Intent amounts")
struct IntentAmountTests {
    @Test func roundsToTheCurrencysSmallestUnit() {
        #expect(IntentAmount.money(from: 12.35, currencyCode: "USD") == usdAmount(1235))
        #expect(IntentAmount.money(from: 19.999, currencyCode: "USD") == usdAmount(2000))
        #expect(IntentAmount.money(from: 1500, currencyCode: "JPY") == Money(minorUnits: 1500, currencyCode: "JPY"))
        #expect(IntentAmount.money(from: 1.2345, currencyCode: "KWD") == Money(minorUnits: 1235, currencyCode: "KWD"))
    }

    @Test func refusesAmountsThatAreNotPositiveMoney() {
        #expect(IntentAmount.money(from: 0, currencyCode: "USD") == nil)
        #expect(IntentAmount.money(from: -1, currencyCode: "USD") == nil)
        #expect(IntentAmount.money(from: 0.004, currencyCode: "USD") == nil)
        #expect(IntentAmount.money(from: .nan, currencyCode: "USD") == nil)
        #expect(IntentAmount.money(from: .infinity, currencyCode: "USD") == nil)
    }
}

@MainActor
@Suite("Intent entities")
struct IntentEntityTests {
    @Test func friendsExcludeYouAndBlockedPeople() throws {
        let fixture = try Fixture()
        let visibility = FriendVisibilityStore(defaults: isolatedDefaults())
        visibility.set(.blocked, for: fixture.priya.id)
        let friends = IntentFriends.all(services: fixture.services, visibility: visibility)
        #expect(friends.map(\.name) == ["Sam"])
        #expect(friends.first?.id == fixture.sam.id.rawValue)
    }

    @Test func groupsSkipHiddenFriendGroups() throws {
        let fixture = try Fixture()
        try fixture.services.groups.create(SplitGroup(name: "Sam", currencyCode: "USD", kind: .friend, memberIDs: [fixture.me.id, fixture.sam.id]))
        #expect(IntentGroups.all(services: fixture.services).map(\.name) == ["Flat"])
    }

    @Test func entitiesCarryNameAndId() {
        let person = Person(name: "Maya Chen")
        let entity = FriendEntity(person)
        #expect(entity.id == person.id.rawValue)
        #expect(entity.name == "Maya Chen")
        let group = SplitGroup(name: "Trip", currencyCode: "EUR")
        #expect(GroupEntity(group).id == group.id.rawValue)
    }

    // MARK: With the Face ID lock on

    /// The words the system can show or say for an entity.
    private func words(_ display: DisplayRepresentation) -> [String] {
        [display.title, display.subtitle].compactMap { $0.map { String(localized: $0) } }
    }

    @Test func withTheLockOnNoFriendIsOfferedOrNamed() throws {
        let fixture = try Fixture()
        let store = isolatedDefaults(), visibility = FriendVisibilityStore(defaults: isolatedDefaults())
        let sam = fixture.sam.id.rawValue
        func suggested() -> [String] {
            IntentFriends.suggested(services: fixture.services, visibility: visibility, store: store).map(\.name).sorted()
        }
        func matching() throws -> [UUID] {
            try IntentFriends.matching("sa", services: fixture.services, visibility: visibility, store: store).map(\.id)
        }
        func saved() -> [FriendEntity] {
            IntentFriends.saved([sam], services: fixture.services, visibility: visibility, store: store)
        }
        #expect(suggested() == ["Priya", "Sam"])
        #expect(try matching() == [sam])
        #expect(saved().map(\.name) == ["Sam"])

        store.set(true, forKey: Preferences.Key.biometricLockEnabled)
        // nobody for the pickers and the "Settle up with" phrases
        #expect(suggested().isEmpty)
        // an error and not an empty answer, so a shortcut never goes on without the friend it asked for
        #expect(throws: IntentError.self) { try matching() }
        // a saved shortcut still finds its friend, with nothing about them
        let hidden = saved()
        #expect(hidden.map(\.id) == [sam])
        #expect(hidden.map(\.name) == ["Hidden Friend"])
        #expect(hidden.map { words($0.displayRepresentation) } == [["Hidden Friend", "Splt Is Locked"]])

        store.set(false, forKey: Preferences.Key.biometricLockEnabled)
        #expect(suggested() == ["Priya", "Sam"])
        #expect(try matching() == [sam])
        #expect(saved().map(\.name) == ["Sam"])
    }

    @Test func withTheLockOnNoGroupIsOfferedOrNamed() throws {
        let fixture = try Fixture()
        let store = isolatedDefaults(), left = LeftGroupsStore(defaults: isolatedDefaults())
        let flat = fixture.group.id.rawValue
        func suggested() -> [String] { IntentGroups.suggested(services: fixture.services, left: left, store: store).map(\.name) }
        func matching() throws -> [UUID] { try IntentGroups.matching("fl", services: fixture.services, left: left, store: store).map(\.id) }
        func saved() -> [GroupEntity] { IntentGroups.saved([flat], services: fixture.services, left: left, store: store) }
        #expect(suggested() == ["Flat"])
        #expect(try matching() == [flat])
        #expect(saved().map(\.name) == ["Flat"])

        store.set(true, forKey: Preferences.Key.biometricLockEnabled)
        #expect(suggested().isEmpty)
        #expect(throws: IntentError.self) { try matching() }
        let hidden = saved()
        #expect(hidden.map(\.id) == [flat])
        #expect(hidden.map { words($0.displayRepresentation) } == [["Hidden Group", "Splt Is Locked"]])
        // a Focus still sends payments to its group, and doesn't name it in Settings
        let filter = SpltFocusFilter()
        filter.group = hidden.first
        #expect(!words(filter.displayRepresentation).joined().contains("Flat"))

        store.set(false, forKey: Preferences.Key.biometricLockEnabled)
        #expect(suggested() == ["Flat"])
        #expect(saved().map(\.name) == ["Flat"])
    }

    /// A shortcut saved before the lock was turned on adds to its own group, never to the one used last.
    @Test func aSavedShortcutKeepsItsGroupAndFriendWithTheLockOn() throws {
        let fixture = try Fixture()
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        let defaults = isolatedDefaults(), store = isolatedDefaults()
        defaults.set(fixture.group.id.description, forKey: ExpenseFormModel.lastGroupKey)
        store.set(true, forKey: Preferences.Key.biometricLockEnabled)
        let actions = IntentActions(services: fixture.services, now: { fixture.clock.start }, defaults: defaults)

        let group = try #require(IntentGroups.saved([trip.id.rawValue], services: fixture.services, left: LeftGroupsStore(defaults: defaults), store: store).first)
        #expect(try actions.addExpense(title: "Museum", amount: 20, group: group.id, friend: nil).groupName == "Trip")
        let friend = try #require(IntentFriends.saved([fixture.sam.id.rawValue], services: fixture.services, visibility: FriendVisibilityStore(defaults: defaults), store: store).first)
        #expect(try actions.addExpense(title: "Coffee", amount: 8, group: nil, friend: friend.id).groupName == "Sam")
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).isEmpty)
    }

    @Test func settleUpOpensTheFriendThroughTheDeepLink() throws {
        let id = UUID()
        let url = DeepLink.settle(id).url
        #expect(DeepLink(url: url) == .settle(id))
    }
}

private final class RecordingIndex: FriendSearchIndex, @unchecked Sendable {
    private(set) var replaced: [[CSSearchableItem]] = []
    var fails = false

    func replaceAll(with items: [CSSearchableItem]) async throws {
        if fails { throw CocoaError(.fileWriteUnknown) }
        replaced.append(items)
    }
}

@MainActor
@Suite("Friend Spotlight")
struct FriendSpotlightTests {
    @Test func identifiersRoundTrip() {
        let id = PersonID()
        #expect(FriendSpotlight.personID(fromIdentifier: FriendSpotlight.identifier(for: id)) == id)
        #expect(FriendSpotlight.personID(fromIdentifier: "group.\(id)") == nil)
        #expect(FriendSpotlight.personID(fromIdentifier: "friend.nope") == nil)
    }

    @Test func indexesFriendsButNotYouOrBlockedPeople() {
        let me = Person(name: "Me", kind: .me)
        let ana = Person(name: "Ana")
        let ben = Person(name: "Ben")
        #expect(!FriendSpotlight.isIndexed(me, blocked: []))
        #expect(FriendSpotlight.isIndexed(ana, blocked: []))
        #expect(!FriendSpotlight.isIndexed(ben, blocked: [ben.id]))
    }

    @Test func itemsCarryTheNameAndIdentifier() {
        let ana = Person(name: "Ana Pena", kind: .placeholder)
        let item = FriendSpotlight.item(for: ana)
        #expect(item.uniqueIdentifier == FriendSpotlight.identifier(for: ana.id))
        #expect(item.domainIdentifier == FriendSpotlight.domain)
        #expect(item.attributeSet.title == "Ana Pena")
        #expect(item.attributeSet.contentDescription == "Added by name")
    }

    @Test func siriShortcutsAndSpotlightSayTheSameAboutBeingOnSplt() throws {
        let added = Person(name: "Ana", kind: .placeholder)
        let claimed = Person(name: "Ben", kind: .placeholder, claimedByCloudUserID: "_ben")
        let friend = Person(name: "Cy")
        for (person, isOnSplt) in [(added, false), (claimed, true), (friend, true)] {
            let entity = FriendEntity(person)
            #expect(entity.isOnSplt == isOnSplt)
            let picker = try #require(entity.displayRepresentation.subtitle)
            #expect(String(localized: picker) == (isOnSplt ? "Splt friend" : "Added by name"))
            #expect(FriendSpotlight.item(for: person).attributeSet.contentDescription == String(localized: picker))
        }
    }

    @Test func theIndexerReplacesEverythingAndSkipsBlockedPeople() async {
        let index = RecordingIndex()
        let ana = Person(name: "Ana"), ben = Person(name: "Ben"), me = Person(name: "Me", kind: .me)
        let count = await FriendIndexer(index: index).update(friends: [ana, ben, me], blocked: [ben.id])
        #expect(count == 1)
        #expect(index.replaced.count == 1)
        #expect(index.replaced.first?.first?.uniqueIdentifier == FriendSpotlight.identifier(for: ana.id))
    }

    @Test func aFailingIndexIndexesNothing() async {
        let index = RecordingIndex()
        index.fails = true
        #expect(await FriendIndexer(index: index).update(friends: [Person(name: "Ana")], blocked: []) == 0)
    }
}
