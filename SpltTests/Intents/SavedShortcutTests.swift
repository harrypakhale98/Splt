import AppIntents
import Foundation
import SpltCore
import Testing
@testable import Splt

/// A shortcut saved with a group or friend that can't be found any more says so. It never goes on with the group
/// used last, or with your balance overall.
@MainActor
@Suite("Saved shortcuts whose group or friend is gone")
struct SavedShortcutTests {
    private let english = Locale(identifier: "en_US")
    private let fixture: Fixture
    /// A second group with Sam in it, which the shortcuts were saved with. The group used last is Flat.
    private let trip: SplitGroup
    private let defaults = isolatedDefaults()

    init() throws {
        fixture = try Fixture()
        trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(trip)
        defaults.set(fixture.group.id.description, forKey: ExpenseFormModel.lastGroupKey)
    }

    private var actions: IntentActions {
        IntentActions(
            services: fixture.services, now: { fixture.clock.start }, leftGroups: LeftGroupsStore(defaults: defaults), defaults: defaults,
            categories: KeywordCategorySuggester()
        )
    }

    private func savedGroup(_ id: GroupID) -> GroupEntity? {
        IntentGroups.saved([id.rawValue], services: fixture.services, left: LeftGroupsStore(defaults: defaults), store: defaults).first
    }

    private func savedFriend(_ id: PersonID) -> FriendEntity? {
        IntentFriends.saved([id.rawValue], services: fixture.services, visibility: FriendVisibilityStore(defaults: defaults), store: defaults).first
    }

    /// Add Expense and View Balance, as they run with what the system found for a saved group and friend.
    private func add(group: GroupEntity?, friend: FriendEntity?) async throws -> String {
        let chosen = try IntentActions.chosen(group: group, friend: friend)
        return try await actions.addExpense(title: "Tea", amount: 6, group: chosen.group, friend: chosen.friend).groupName
    }

    private func balance(group: GroupEntity?, friend: FriendEntity?) throws -> String {
        let chosen = try IntentActions.chosen(group: group, friend: friend)
        return try actions.balanceSentence(friend: chosen.friend, group: chosen.group, locale: english)
    }

    private func said(_ failure: IntentActions.Failure) -> String {
        String(localized: IntentError(failure).localizedStringResource)
    }

    private func nothingWasAdded() throws -> Bool {
        try fixture.services.groups.groups(includeArchived: true).allSatisfy { try fixture.services.expenses.expenses(in: $0.id).isEmpty }
    }

    enum Gone: CaseIterable { case deleted, archived, left, neverHere }

    @Test(arguments: Gone.allCases, [false, true])
    func aGoneGroupFails(_ gone: Gone, locked: Bool) async throws {
        #expect(savedGroup(trip.id)?.isMissing == false)
        defaults.set(locked, forKey: Preferences.Key.biometricLockEnabled)
        var id = trip.id
        switch gone {
        case .deleted: try fixture.services.groups.delete(id: id)
        case .archived: try fixture.services.groups.setArchived(true, id: id)
        case .left: LeftGroupsStore(defaults: defaults).insert(id)
        case .neverHere: id = GroupID()
        }
        // the system passes on nothing for an id that is left out, so it has to come back
        let group = try #require(savedGroup(id))
        #expect(group.id == id.rawValue)
        #expect(group.isMissing)
        await #expect(throws: IntentActions.Failure.unknownGroup) { try await add(group: group, friend: nil) }
        #expect(throws: IntentActions.Failure.unknownGroup) { try balance(group: group, friend: nil) }
        // the group wins over a friend saved with it, even when it is the one that is gone
        await #expect(throws: IntentActions.Failure.unknownGroup) { try await add(group: group, friend: savedFriend(fixture.sam.id)) }
        #expect(try nothingWasAdded())
        #expect(said(.unknownGroup) == "Splt can't find that group.")
    }

    @Test(arguments: [false, true])
    func aBlockedFriendFails(locked: Bool) async throws {
        defaults.set(locked, forKey: Preferences.Key.biometricLockEnabled)
        #expect(savedFriend(fixture.sam.id)?.isMissing == false)
        FriendVisibilityStore(defaults: defaults).set(.blocked, for: fixture.sam.id)
        try await expectGone(fixture.sam.id)
    }

    @Test func aDeletedFriendFails() async throws {
        let ana = Person(name: "Ana")
        try fixture.services.people.add(ana)
        #expect(savedFriend(ana.id)?.isMissing == false)
        try fixture.services.people.delete(ana.id)
        try await expectGone(ana.id)
    }

    private func expectGone(_ id: PersonID) async throws {
        let friend = try #require(savedFriend(id))
        #expect(friend.id == id.rawValue)
        #expect(friend.isMissing)
        // nothing about who it was
        #expect(friend.name == "Friend Not Found")
        await #expect(throws: IntentActions.Failure.unknownFriend) { try await add(group: nil, friend: friend) }
        #expect(throws: IntentActions.Failure.unknownFriend) { try balance(group: nil, friend: friend) }
        #expect(try nothingWasAdded())
        #expect(said(.unknownFriend) == "Splt can't find that friend.")
    }

    @Test func wordsThatMatchNothingFail() throws {
        func group(_ words: String) throws -> [String] {
            try IntentGroups.matching(words, services: fixture.services, left: LeftGroupsStore(defaults: defaults), store: defaults).map(\.name)
        }
        func friend(_ words: String) throws -> [String] {
            try IntentFriends.matching(words, services: fixture.services, visibility: FriendVisibilityStore(defaults: defaults), store: defaults).map(\.name)
        }
        #expect(try group("tri") == ["Trip"])
        #expect(try friend("sam") == ["Sam"])
        let noGroup = #expect(throws: IntentError.self) { try group("Cabin") }
        #expect(noGroup.map { String(localized: $0.localizedStringResource) } == "Splt can't find that group.")
        let noFriend = #expect(throws: IntentError.self) { try friend("Zed") }
        #expect(noFriend.map { String(localized: $0.localizedStringResource) } == "Splt can't find that friend.")
    }

    /// Unlocking doesn't help here, so it says what does, and names the switch as Account does.
    @Test func askingByNameWithTheLockOnSaysWhatToTurnOff() throws {
        defaults.set(true, forKey: Preferences.Key.biometricLockEnabled)
        func text(_ error: IntentError?) -> String? { error.map { String(localized: $0.localizedStringResource) } }
        let friend = #expect(throws: IntentError.self) {
            try IntentFriends.matching("sam", services: fixture.services, visibility: FriendVisibilityStore(defaults: defaults), store: defaults)
        }
        let group = #expect(throws: IntentError.self) {
            try IntentGroups.matching("tri", services: fixture.services, left: LeftGroupsStore(defaults: defaults), store: defaults)
        }
        let onThisPhone = "Turn off Require \(BiometricAuth().kind().name) in Splt to choose by name."
        #expect(text(friend) == onThisPhone)
        #expect(text(group) == onThisPhone)
        #expect(text(.namesHidden(.touchID)) == "Turn off Require Touch ID in Splt to choose by name.")
        #expect(text(.locked) == "Splt is locked. Unlock it to continue.")
    }

    @Test func withNothingChosenTheGroupUsedLastIsUsed() async throws {
        // $6 between three people, so there is no odd cent to land on someone
        #expect(try await add(group: nil, friend: nil) == "Flat")
        #expect(try balance(group: nil, friend: nil) == "You're owed $4.00.")
    }

    @Test func aSavedGroupOrFriendStillHereIsUsed() async throws {
        #expect(try await add(group: savedGroup(trip.id), friend: nil) == "Trip")
        #expect(try await add(group: nil, friend: savedFriend(fixture.sam.id)) == "Sam")
        // a group that is here wins over a friend who isn't
        FriendVisibilityStore(defaults: defaults).set(.blocked, for: fixture.sam.id)
        #expect(try await add(group: savedGroup(trip.id), friend: savedFriend(fixture.sam.id)) == "Trip")
    }

    @Test func aFocusWhoseGroupIsGoneUsesTheUsualGroup() async throws {
        let shared = PaymentInboxFile.sharedDefaults, before = shared.string(forKey: SplitTargetPicker.focusGroupKey)
        defer { shared.set(before, forKey: SplitTargetPicker.focusGroupKey) }
        let filter = SpltFocusFilter()
        filter.group = savedGroup(trip.id)
        #expect(filter.displayRepresentation.subtitle.map { String(localized: $0) } == "Payments go to Trip")
        _ = try await filter.perform()
        #expect(shared.string(forKey: SplitTargetPicker.focusGroupKey) == trip.id.rawValue.uuidString)

        try fixture.services.groups.delete(id: trip.id)
        filter.group = savedGroup(trip.id)
        #expect(filter.displayRepresentation.subtitle.map { String(localized: $0) } == "Payments go to the usual group")
        _ = try await filter.perform()
        #expect(shared.string(forKey: SplitTargetPicker.focusGroupKey) == nil)
    }

    @Test func settleUpAsksAgainForAFriendWhoIsGone() async throws {
        let intent = SettleUpIntent()
        intent.friend = .missing(UUID())
        await #expect(throws: (any Error).self) { _ = try await intent.perform() }
        intent.friend = try #require(savedFriend(fixture.sam.id))
        _ = try await intent.perform()
    }
}
