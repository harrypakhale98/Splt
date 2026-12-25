import CloudKit
import Foundation
import SpltCore
import Testing
@testable import Splt

/// One person's phone in a shared group: a simulated device and the iCloud user it is signed in as.
/// Each phone remembers the names taken over on it by itself, as real phones do.
@MainActor
final class Phone {
    let device: SyncDevice
    let user: String
    /// The groups this person is in, which are all their phone is ever handed. Nil is every group: the
    /// phone of whoever shared them.
    var sees: Set<String>?
    /// The version of each record in iCloud this phone last had, by which a save is found to be late.
    fileprivate var seen: [SharedCloud.Key: Int] = [:]

    init(user: String, start: TimeInterval) throws {
        device = try SyncDevice(start: start, claims: .inMemory())
        self.user = user
        device.adapter.updateMetadata { $0.userRecordName = user }
    }

    var services: DataServices { device.services }
    var me: PersonID { CloudIdentity.personID(forUserRecordName: user) }

    /// This person's profile as sync leaves it once it knows their iCloud user.
    @discardableResult
    func makeProfile(name: String) throws -> Person {
        let person = Person(id: me, name: name, kind: .me, claimedByCloudUserID: user, avatarSeed: 5, createdAt: device.clock.start)
        try services.people.add(person)
        return person
    }
}

/// The iCloud of whoever shared the groups, as their phones and the phones of the people who joined
/// see it. A zone is in the owner's private database and in everyone else's shared one. It says who
/// last saved each record, and it refuses a save from a phone that has not seen the version it holds,
/// as CloudKit does, so the order in which two phones reach it is the order that counts.
@MainActor
final class SharedCloud {
    struct Key: Hashable {
        var zone: String
        var name: String
    }

    private struct Stored {
        var payload: SyncPayload
        var version: Int
        var author: String
    }

    let owner: String
    private var records: [Key: Stored] = [:]
    private var removed: [Key: (version: Int, type: String)] = [:]
    private var counter = 0

    init(owner: String) {
        self.owner = owner
    }

    /// Lets the phone ask who last saved a record, as a record from the server says.
    func attach(_ phone: Phone) {
        phone.device.adapter.lastModifier = { [weak self] record in
            self?.records[Key(zone: record.recordID.zoneID.zoneName, name: record.recordID.recordName)]?.author
        }
    }

    private func zoneID(_ zone: String, for phone: Phone) -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zone, ownerName: phone.user == owner ? CKCurrentUserDefaultName : owner)
    }

    private func record(_ stored: Stored, key: Key, for phone: Phone) -> CKRecord {
        RecordMapper.record(for: stored.payload, in: zoneID(key.zone, for: phone))
    }

    /// The fields of a record as iCloud holds it now, or nil when it holds none.
    func fields(zone: String, name: String) -> SyncFields? {
        records[Key(zone: zone, name: name)]?.payload.fields
    }

    /// Sends everything the phone has waiting, and goes on until it has nothing more to send: what a
    /// refused save leads to goes out with the next round, as the engine's next send would take it.
    /// What iCloud took is dealt with before what it refused, which is the order the app works in.
    func send(from phone: Phone) throws {
        let adapter = phone.device.adapter
        for _ in 0..<10 {
            let plan = try adapter.collectOutgoing()
            adapter.zonesSaved(plan.zonesToSave.map { CKRecordZone(zoneID: $0) })
            guard !plan.saves.isEmpty || !plan.deletes.isEmpty else { return }
            var saved: [CKRecord] = []
            var refused: [(record: CKRecord, error: CKError)] = []
            for id in plan.saves {
                guard let record = try adapter.outgoingRecord(for: id) else { continue }
                let key = Key(zone: id.zoneID.zoneName, name: id.recordName)
                if let stored = records[key], stored.version != phone.seen[key] {
                    phone.seen[key] = stored.version
                    refused.append((record, CKError(.serverRecordChanged, userInfo: [
                        CKRecordChangedErrorServerRecordKey: self.record(stored, key: key, for: phone),
                        CKRecordChangedErrorClientRecordKey: record,
                    ])))
                    continue
                }
                if records[key] == nil, phone.seen[key] != nil {
                    refused.append((record, CKError(.unknownItem)))
                    continue
                }
                counter += 1
                var payload = try RecordMapper.payload(from: record)
                payload.systemFields = nil
                records[key] = Stored(payload: payload, version: counter, author: phone.user)
                removed[key] = nil
                phone.seen[key] = counter
                saved.append(record)
            }
            for id in plan.deletes {
                let key = Key(zone: id.zoneID.zoneName, name: id.recordName)
                if let gone = records.removeValue(forKey: key) {
                    counter += 1
                    removed[key] = (counter, gone.payload.recordType.rawValue)
                }
                phone.seen[key] = nil
            }
            try adapter.didSend(saved: saved, deleted: plan.deletes)
            var missing: [CKRecord.ID] = []
            for failure in refused {
                let outcome = try adapter.saveFailed(record: failure.record, error: failure.error)
                let id = failure.record.recordID
                if outcome.askServerAboutRecord {
                    missing.append(id)
                } else if failure.error.code == .unknownItem {
                    phone.seen[Key(zone: id.zoneID.zoneName, name: id.recordName)] = nil
                }
            }
            // as the app does: fetch first, which hands over a delete, and send as new only what is still here
            if !missing.isEmpty {
                try fetch(to: phone)
                for id in try adapter.sendAsNew(missing) {
                    // still here, so iCloud takes it as new, also from a zone this phone's fetch leaves out
                    phone.seen[Key(zone: id.zoneID.zoneName, name: id.recordName)] = nil
                }
            }
        }
        Issue.record("\(phone.user) never ran out of changes to send")
    }

    /// The phone is handed everything in its groups anew with the next fetch, as when it joins a group again.
    func handOverAnew(to phone: Phone) {
        phone.seen = [:]
    }

    /// Hands the phone what changed since it last looked, in the order iCloud took it.
    /// `zones` limits it to some of the groups the phone sees, as a fetch that brings one group before another.
    @discardableResult
    func fetch(to phone: Phone, zones: Set<String>? = nil) throws -> ApplyReport {
        let within = zones ?? phone.sees
        let wanted = { (key: Key) in within?.contains(key.zone) ?? true }
        let news = records.filter { wanted($0.key) && phone.seen[$0.key] != $0.value.version }
            .sorted { $0.value.version < $1.value.version }
        let gone = removed.filter { wanted($0.key) && records[$0.key] == nil && phone.seen[$0.key] != nil }
        for (key, stored) in news { phone.seen[key] = stored.version }
        for key in gone.keys { phone.seen[key] = nil }
        return try phone.device.adapter.applyFetched(
            modifications: news.map { record($0.value, key: $0.key, for: phone) },
            deletions: gone.map { (CKRecord.ID(recordName: $0.key.name, zoneID: zoneID($0.key.zone, for: phone)), $0.value.type) }
        )
    }

    /// Hands the phone every record again, as reading the groups once more after an update does.
    func reread(to phone: Phone) throws {
        let all = records.filter { phone.sees?.contains($0.key.zone) ?? true }.sorted { $0.value.version < $1.value.version }
        for (key, stored) in all { phone.seen[key] = stored.version }
        _ = try phone.device.adapter.applyReread(all.map { record($0.value, key: $0.key, for: phone) })
    }

    /// Lets every phone fetch and send until they have all heard of each other's changes.
    func settle(_ phones: [Phone]) throws {
        for _ in 0..<4 {
            for phone in phones {
                try fetch(to: phone)
                try send(from: phone)
            }
        }
    }
}

@MainActor
@Suite("The fake iCloud")
struct SharedCloudTests {
    /// Where the app asks the server before it sends a missing record again, the fake has to as well.
    @Test func aRecurringExpenseDeletedElsewhereStaysDeletedWhenALateEditArrives() throws {
        let cloud = SharedCloud(owner: "_alice")
        let alice = try Phone(user: "_alice", start: 1_750_000_000)
        let ben = try Phone(user: "_ben", start: 1_750_001_000)
        for phone in [alice, ben] { cloud.attach(phone) }
        let me = try alice.makeProfile(name: "Alice")
        let group = SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [me.id], createdAt: alice.device.clock.start)
        try alice.services.groups.create(group)
        var rent = RecurringExpense(
            groupID: group.id, title: "Rent", total: usdAmount(90_000), category: .rent,
            payers: [me.id: usdAmount(90_000)], split: .equal(participants: [me.id]),
            rule: RecurrenceRule(
                frequency: .monthly, startDate: alice.device.clock.start, timeZone: TimeZone(identifier: "UTC")!
            ),
            createdAt: alice.device.clock.start
        )
        try alice.services.recurring.add(rent)
        alice.device.adapter.updateMetadata { $0.ownedShares = [group.id.description] }
        try cloud.send(from: alice)
        try cloud.fetch(to: ben)

        try alice.services.recurring.delete(id: rent.id)
        try cloud.send(from: alice)
        rent.title = "Rent and bills"
        try ben.services.recurring.update(rent)
        try cloud.send(from: ben)

        #expect(cloud.fields(zone: group.id.description, name: rent.id.uuidString) == nil)
        #expect(try ben.services.recurring.templates(in: group.id).isEmpty)
    }
}
