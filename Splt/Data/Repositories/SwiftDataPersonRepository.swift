import Foundation
import SpltCore
import SwiftData

@MainActor
final class SwiftDataPersonRepository: PersonRepository {
    let env: RepositoryContext

    init(_ env: RepositoryContext) {
        self.env = env
    }

    func me() throws -> Person? {
        try env.currentUser().map(Person.init)
    }

    @discardableResult
    func ensureMe(name: String) throws -> Person {
        if let existing = try me() { return existing }
        let person = Person(name: name, kind: .me, createdAt: env.now())
        try add(person)
        return person
    }

    func person(id: PersonID) throws -> Person? {
        try env.personRecord(id).map(Person.init)
    }

    func people(ids: [PersonID]) throws -> [Person] {
        let wanted = Set(ids.map(\.rawValue))
        let descriptor = FetchDescriptor<PersonRecord>(predicate: #Predicate { $0.deletedAt == nil })
        let byID = Dictionary(
            try env.context.fetch(descriptor).filter { wanted.contains($0.id) }.map { ($0.personID, Person($0)) },
            uniquingKeysWith: { first, _ in first }
        )
        // each person once, at the first place their id has: callers key dictionaries by these people,
        // and an id that is listed twice would stop the app there
        var listed: Set<PersonID> = []
        return ids.compactMap { listed.insert($0).inserted ? byID[$0] : nil }
    }

    func allPeople() throws -> [Person] {
        let descriptor = FetchDescriptor<PersonRecord>(predicate: #Predicate { $0.deletedAt == nil })
        return try env.context.fetch(descriptor).map(Person.init).sorted(by: Self.byName)
    }

    func friends() throws -> [Person] {
        try allPeople().filter { !$0.isMe }
    }

    func add(_ person: Person) throws {
        var person = person
        person.name = person.name.limited(to: RecordLimits.name)
        let record = PersonRecord(person)
        env.context.insert(record)
        env.tracker.recordEdit(record)
        try env.save()
    }

    func update(_ person: Person) throws {
        var person = person
        person.name = person.name.limited(to: RecordLimits.name)
        guard let record = try env.personRecord(person.id) else { throw DataError.notFound("person \(person.id)") }
        record.update(from: person)
        env.tracker.recordEdit(record)
        try env.save()
    }

    func setContact(_ contact: String?, for id: PersonID) throws {
        guard let record = try env.personRecord(id) else { throw DataError.notFound("person \(id)") }
        record.contactHint = contact?.limited(to: RecordLimits.name)
        try env.save()
    }

    func claim(_ id: PersonID, cloudUserID: String) throws {
        guard let record = try env.personRecord(id) else { throw DataError.notFound("person \(id)") }
        record.claimedByCloudUserID = cloudUserID
        if record.kind == .placeholder {
            record.kind = .friend
        }
        env.tracker.recordEdit(record)
        try env.save()
    }

    func friendBalance(with friend: PersonID) throws -> FriendBalance {
        try friendBalances().first { $0.friendID == friend } ?? FriendBalance(friendID: friend, total: [], byGroup: [])
    }

    func friendBalances() throws -> [FriendBalance] {
        guard let me = try env.currentUser()?.personID else { return [] }
        var amounts: [PersonID: [GroupID: [Money]]] = [:]
        for group in try env.allGroups() {
            let ledger = try env.ledger(forGroup: group.id)
            for (friend, owed) in ledger.balances(with: me, simplified: group.simplifiesDebts) {
                amounts[friend, default: [:]][group.id, default: []] += owed
            }
        }
        let names = Dictionary(
            try allPeople().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }
        )
        return amounts.keys
            .sorted { (names[$0] ?? "", $0) < (names[$1] ?? "", $1) }
            .map { friend in
                let groups = amounts[friend] ?? [:]
                let byGroup = groups.keys.sorted().compactMap { groupID -> GroupAmounts? in
                    let summed = MoneyTotals.sum(groups[groupID] ?? [])
                    return summed.isEmpty ? nil : GroupAmounts(groupID: groupID, amounts: summed)
                }
                return FriendBalance(
                    friendID: friend, total: MoneyTotals.sum(byGroup.flatMap(\.amounts)), byGroup: byGroup
                )
            }
    }

    func unreadableExpenseCount(sharedWith friend: PersonID?) throws -> Int {
        guard let me = try env.currentUser()?.personID else { return 0 }
        let pair: Set<PersonID> = friend.map { [me, $0] } ?? [me]
        var count = 0
        for group in try env.allGroups() {
            let unreadable = try env.unreadableExpenseCount(inGroup: group.id)
            guard unreadable > 0 else { continue }
            // someone who left a group can still have a balance in it, so its ledger counts as well as its members
            let people = Set(group.memberIDs).union(try env.ledger(forGroup: group.id).people)
            if pair.isSubset(of: people) { count += unreadable }
        }
        return count
    }

    func lastSharedDates() throws -> [PersonID: Date] {
        guard let me = try env.currentUser()?.personID else { return [:] }
        var latest: [PersonID: Date] = [:]
        for group in try env.allGroups() {
            let ledger = try env.ledger(forGroup: group.id)
            guard ledger.people.contains(me) else { continue }
            latest.merge(ledger.latestDates(sharedWith: me), uniquingKeysWith: max)
        }
        return latest
    }

    private static func byName(_ lhs: Person, _ rhs: Person) -> Bool {
        let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }
}
