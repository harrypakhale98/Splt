import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Taken away groups store")
struct TakenAwayGroupsStoreTests {
    /// Settings of its own for each test, so nothing is shared and nothing reaches the app's.
    private let defaults: UserDefaults
    private let suiteName = "TakenAwayGroupsStoreTests." + UUID().uuidString
    private let start = Date(timeIntervalSince1970: 1_750_000_000)

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    private func group(_ name: String, after seconds: TimeInterval = 0, id: GroupID = GroupID()) -> TakenAwayGroup {
        TakenAwayGroup(id: id, name: name, date: start.addingTimeInterval(seconds))
    }

    /// Counts the times the store said it changed while `body` ran.
    private func posts(during body: () -> Void) -> Int {
        let seen = Recorder<Int>()
        let token = NotificationCenter.default.addObserver(
            forName: TakenAwayGroupsStore.didChange, object: nil, queue: nil
        ) { _ in seen.append(1) }
        defer { NotificationCenter.default.removeObserver(token) }
        body()
        return seen.count
    }

    @Test func groupsAreKeptOldestFirstAndReadBackByANewStore() {
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = TakenAwayGroupsStore(defaults: defaults)
        #expect(store.groups.isEmpty)
        let later = group("Lisbon", after: 60)
        let earlier = group("Flat")
        store.add(later)
        store.add(earlier)
        #expect(store.groups == [earlier, later])
        // what is written is what is read back, also after the app starts again
        #expect(TakenAwayGroupsStore(defaults: defaults).groups == [earlier, later])
    }

    @Test func aGroupTakenAwayAgainKeepsOneEntryWithTheLatestName() {
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = TakenAwayGroupsStore(defaults: defaults)
        let id = GroupID()
        store.add(group("Flat", id: id))
        store.add(group("Flat 2", after: 60, id: id))
        #expect(store.groups == [group("Flat 2", after: 60, id: id)])
    }

    @Test func acknowledgingRemovesOnlyTheGroupsThePersonWasToldAbout() {
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = TakenAwayGroupsStore(defaults: defaults)
        let flat = group("Flat"), trip = group("Lisbon", after: 60), club = group("Club", after: 120)
        [flat, trip, club].forEach(store.add)
        store.acknowledge([flat.id, club.id])
        #expect(store.groups == [trip])
        store.acknowledge([trip.id])
        #expect(store.groups.isEmpty)
        #expect(TakenAwayGroupsStore(defaults: defaults).groups.isEmpty)
    }

    @Test func aGroupThatCameBackIsDropped() {
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = TakenAwayGroupsStore(defaults: defaults)
        let flat = group("Flat"), trip = group("Lisbon", after: 60)
        store.add(flat)
        store.add(trip)
        store.cameBack(flat.id)
        #expect(store.groups == [trip])
    }

    @Test func aChangeIsAnnouncedAndNoChangeIsNot() {
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = TakenAwayGroupsStore(defaults: defaults)
        let flat = group("Flat")
        #expect(posts { store.add(flat) } == 1)
        // nothing listed under these ids, so nothing changed and no screen is asked to look again
        #expect(posts { store.acknowledge([GroupID()]) } == 0)
        #expect(posts { store.cameBack(GroupID()) } == 0)
        #expect(posts { store.acknowledge([flat.id]) } == 1)
    }

    @Test func aListThatCannotBeReadIsEmptyAndCanBeWrittenAgain() {
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(Data("not a list".utf8), forKey: "sync.takenAwayGroups")
        let store = TakenAwayGroupsStore(defaults: defaults)
        #expect(store.groups.isEmpty)
        let flat = group("Flat")
        store.add(flat)
        #expect(store.groups == [flat])
    }

    @Test func aStoreInMemoryNeverReachesTheAppsSettings() {
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let memory = TakenAwayGroupsStore.inMemory()
        let flat = group("Flat")
        memory.add(flat)
        #expect(memory.groups == [flat])
        #expect(TakenAwayGroupsStore(defaults: defaults).groups.isEmpty)
        // two in-memory stores share nothing either
        #expect(TakenAwayGroupsStore.inMemory().groups.isEmpty)
    }
}
