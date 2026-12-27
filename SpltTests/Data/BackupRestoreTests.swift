import Foundation
import SpltCore
import SwiftData
import Testing
import UIKit
@testable import Splt

@MainActor
@Suite("Backup and restore")
struct BackupRestoreTests {
    /// A device with every kind of record, a receipt photo with a location, an edited and a deleted
    /// expense, and a group with a cover photo and a default split.
    private struct Source {
        let populated: PopulatedDevice
        let receipt: String
        let cover: String
        let lunch: Expense

        var device: SyncDevice { populated.device }
    }

    private func jpeg(_ color: UIColor = .systemTeal) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60)).jpegData(withCompressionQuality: 0.8) { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
        }
    }

    private func source() throws -> Source {
        let populated = try PopulatedDevice()
        try populated.addEverythingElse()
        let device = populated.device
        let services = device.services
        let receipt = try device.photos.store(.receipts).save(jpeg(.systemOrange))
        let cover = try device.photos.store(.covers).save(jpeg())

        var lunch = Expense(
            groupID: populated.group.id, title: "Lunch", total: usdAmount(4500), date: device.clock.start,
            paidBy: populated.sam.id, split: .equal(participants: [populated.me.id, populated.sam.id, populated.priya.id])
        )
        try services.expenses.add(lunch, extras: ExpenseExtras(
            receiptFileName: receipt, location: ExpenseLocation(name: "Cafe", latitude: 38.7, longitude: -9.1)
        ))
        lunch.title = "Long Lunch"
        try services.expenses.update(lunch)
        let mistake = try populated.addExpense("Mistake", cents: 100)
        try services.expenses.delete(id: mistake.id)

        let tracker = device.tracker
        let group = try #require(try GroupRecord.find(recordName: populated.zone, in: tracker.context))
        group.coverFileName = cover
        group.defaultSplitData = RecordCoding.encode(DefaultSplit(
            method: .shares, weights: [populated.me.id: 100, populated.sam.id: 150, populated.priya.id: 100]
        ))
        tracker.recordEdit(group)
        try tracker.save()
        return Source(populated: populated, receipt: receipt, cover: cover, lunch: lunch)
    }

    private func writer(_ device: SyncDevice) -> BackupWriter {
        BackupWriter(
            context: device.services.environment.context,
            receipts: device.photos.store(.receipts), covers: device.photos.store(.covers)
        )
    }

    private func restorer(_ device: SyncDevice) -> BackupRestorer {
        BackupRestorer(
            environment: device.services.environment,
            receipts: device.photos.store(.receipts), covers: device.photos.store(.covers)
        )
    }

    /// Writes the file the way the app does and reads it back.
    private func backup(of device: SyncDevice, photos: Bool = true) throws -> BackupDocument {
        let contents = try writer(device).contents(now: device.clock.start, appVersion: "test")
        let directory = FileManager.default.temporaryDirectory.appending(path: "BackupTests-" + UUID().uuidString)
        let url = try BackupFileJob(contents: contents, includesPhotos: photos, directory: directory).write().url
        defer { try? FileManager.default.removeItem(at: directory) }
        return try BackupDocument.decode(Data(contentsOf: url))
    }

    private func emptyDevice() throws -> (device: SyncDevice, me: Person) {
        let device = try SyncDevice(start: 1_760_000_000)
        let me = try device.services.people.ensureMe(name: "Me")
        return (device, me)
    }

    /// The map a restore on a device with `me` should use.
    private func expectedMap(from source: SyncDevice, sourceMe: PersonID, to me: PersonID) throws -> BackupIDMap {
        var map = BackupIDMap(salt: me.rawValue)
        map.set(sourceMe.rawValue, to: me.rawValue)
        for case let claim as ItemClaimRecord in try source.tracker.allNonPersonRecords() {
            map.set(claim.id, to: ItemClaimRecord.claimID(expenseID: map[claim.expenseID], personID: map[claim.personID]))
        }
        return map
    }

    /// Every record name on the device, with whether it waits to upload, to show that nothing changed.
    private func snapshot(_ device: SyncDevice) throws -> [String] {
        let tracker = device.tracker
        var records: [any SyncTracked] = try tracker.allNonPersonRecords()
        records += try tracker.context.fetch(FetchDescriptor<PersonRecord>())
        return records.map { "\($0.recordName) \($0.isDirty) \($0.modifiedAt.timeIntervalSinceReferenceDate)" }.sorted()
    }

    private func balancesByName(_ device: SyncDevice, group: GroupID) throws -> [String: Int64] {
        let ledger = try device.services.environment.freshLedger(forGroup: group)
        let names = Dictionary(try device.services.people.allPeople().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return Dictionary(
            (ledger.netBalances["USD"] ?? [:]).map { (names[$0.key] ?? "?", $0.value.minorUnits) }, uniquingKeysWith: +
        )
    }

    private func files(in store: PhotoStore) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: store.directory.path)) ?? []).filter { $0.hasSuffix(".jpg") }
    }

    // MARK: Round trip

    /// A restored person's new id is worked out from the old one, and carries the same name-based mark
    /// as an id made from an iCloud user, though no iCloud user has it. Restored people are added by
    /// name, so no phone ever says such a person "hasn't joined yet": they are not on Splt, as far as
    /// the restored group can tell, until they join and take the name over.
    @Test func aRestoredFriendIsAddedByNameAndNeverSaidToBeWaitingToJoin() throws {
        let populated = try PopulatedDevice()
        try populated.addExpense()
        let groups = populated.device.services.groups, people = populated.device.services.people
        // friends on Splt, as the phone that wrote the backup knew them: by iCloud user, and by id alone
        let ruchi = Person(
            id: CloudIdentity.personID(forUserRecordName: "_ruchi"), name: "Ruchi", kind: .friend, claimedByCloudUserID: "_ruchi"
        )
        let leo = Person(id: CloudIdentity.personID(forUserRecordName: "_leo"), name: "Leo", kind: .friend)
        for friend in [ruchi, leo] {
            try people.add(friend)
            try groups.addMember(friend.id, to: populated.group.id)
        }
        let document = try backup(of: populated.device)
        let (target, me) = try emptyDevice()
        #expect(try restorer(target).restore(document).groupsRestored == 1)

        let owned: [GroupShareState] = [.notShared, .shared(accepted: AcceptedParticipants(["_me"]), isOwner: true)]
        let others: [GroupShareState] = [.unknown, .shared(accepted: AcceptedParticipants(["_owner", "_me"]), isOwner: false)]
        for friend in [ruchi, leo, populated.sam] {
            let id = PersonID(rawValue: BackupIDMap.derived(friend.id.rawValue, salt: me.id.rawValue))
            let restored = try #require(try target.services.people.person(id: id))
            #expect(restored.name == friend.name)
            #expect(restored.kind == .placeholder)
            #expect(restored.claimedByCloudUserID == nil)
            #expect(restored.isWithoutTheApp)
            // the mark alone cannot tell this id from one made from an iCloud user
            #expect(CloudIdentity.isDerived(restored.id))
            for state in owned + others {
                #expect(MemberStatus.of(restored, share: state) == .notOnSplt)
            }
            // nobody on Splt has the old id here either
            #expect(try target.services.people.person(id: friend.id) == nil)
        }
        // nobody but you came back as a person on Splt
        #expect(try target.services.people.friends().allSatisfy(\.isWithoutTheApp))

        // once one of them joins and takes the name over, the share speaks for them by their iCloud user
        let id = PersonID(rawValue: BackupIDMap.derived(ruchi.id.rawValue, salt: me.id.rawValue))
        try target.services.people.claim(id, cloudUserID: "_ruchi")
        let joined = try #require(try target.services.people.person(id: id))
        #expect(MemberStatus.of(joined, share: .shared(accepted: AcceptedParticipants(["_me", "_ruchi"]), isOwner: true)) == .joined)
        #expect(MemberStatus.of(joined, share: owned[1]) == .notJoinedYet)
    }

    @Test func aNoteAsLongAsTheAppKeepsComesBackInAnyScript() throws {
        let populated = try PopulatedDevice()
        var expense = try populated.addExpense()
        // ten thousand characters, as the app keeps, at 25 bytes each
        expense.note = String(repeating: "👨‍👩‍👧‍👦", count: RecordLimits.text)
        try populated.device.services.expenses.update(expense)
        let document = try backup(of: populated.device)
        let (target, _) = try emptyDevice()
        let summary = try restorer(target).restore(document)
        #expect(summary.groupsRestored == 1)
        let group = try #require(try target.services.groups.groups(includeArchived: true).first)
        let restored = try target.services.expenses.expenses(in: group.id)
        #expect(restored.first?.note.count == RecordLimits.text)
    }

    @Test func roundTripRestoresEveryRecordWithNewIDsConsistently() throws {
        let source = try source()
        let document = try backup(of: source.device)
        let (target, me) = try emptyDevice()

        let summary = try restorer(target).restore(document)
        #expect(summary.groupsRestored == 1)
        #expect(summary.groupsAlreadyHere == 0)
        #expect(summary.people == 2)
        #expect(summary.photos == 2)

        let map = try expectedMap(from: source.device, sourceMe: source.populated.me.id, to: me.id)
        let originals = try source.device.tracker.allNonPersonRecords()
        let restored = try target.tracker.allNonPersonRecords()
        #expect(restored.count == originals.count)
        let restoredByName = Dictionary(uniqueKeysWithValues: restored.map { ($0.recordName, $0) })
        let zone = map[source.populated.group.id.rawValue].uuidString

        for original in originals {
            let id = map[try #require(UUID(uuidString: original.recordName))].uuidString
            let copy = try #require(restoredByName[id], "\(original.recordType) \(original.recordName)")
            var expected = map.remapped(original.syncFields)
            var actual = copy.syncFields
            for key in ["receiptFileName", "coverFileName"] {
                expected.set(key, nil as String?)
                actual.set(key, nil as String?)
            }
            #expect(actual == expected, "\(original.recordType)")
            #expect(copy.deletedAt == original.deletedAt)
            #expect(copy.zoneName == zone)
        }

        // no id from the source is left anywhere, inside blobs included
        var sourceIDs = Set(originals.map { $0.recordName.uppercased() })
        sourceIDs.formUnion([source.populated.sam, source.populated.priya, source.populated.me].map { $0.id.rawValue.uuidString })
        for record in restored {
            #expect(record.syncFields.referencedUUIDs.isDisjoint(with: sourceIDs), "\(record.recordType)")
        }

        let people = try target.services.people.allPeople()
        #expect(Set(people.map(\.name)) == ["Me", "Sam", "Priya"])
        let sam = try #require(people.first { $0.name == "Sam" })
        #expect(sam.id.rawValue == map[source.populated.sam.id.rawValue])
        #expect(sam.kind == .placeholder)
        #expect(sam.contactHint == "sam@example.com")
        #expect(sam.avatarSeed == source.populated.sam.avatarSeed)
        #expect(try target.services.people.me()?.id == me.id)

        let newGroup = GroupID(rawValue: map[source.populated.group.id.rawValue])
        #expect(try balancesByName(target, group: newGroup) == balancesByName(source.device, group: source.populated.group.id))
        let group = try #require(try target.services.groups.group(id: newGroup))
        #expect(group.memberIDs.contains(me.id))
    }

    @Test func idsInsideSplitsDefaultSplitAndHistoryPointAtRestoredPeople() throws {
        let source = try source()
        let (target, me) = try emptyDevice()
        try restorer(target).restore(try backup(of: source.device))

        let people = Set(try target.services.people.allPeople().map(\.id))
        let context = target.services.environment.context
        let lunchRecord = try #require(try context.fetch(FetchDescriptor<ExpenseRecord>(predicate: #Predicate { $0.title == "Long Lunch" })).first)
        let lunch = try Expense(lunchRecord)
        #expect(Set(lunch.payers.keys).isSubset(of: people))
        #expect(lunch.split.participants.isSubset(of: people))
        #expect(lunch.split.participants.contains(me.id))
        #expect(lunchRecord.locationName == "Cafe")
        #expect(lunchRecord.latitude == 38.7)
        let history = try RecordCoding.decode([ExpenseEditEntry].self, from: lunchRecord.editHistoryData)
        #expect(!history.isEmpty)

        let group = try #require(try context.fetch(FetchDescriptor<GroupRecord>()).first)
        let split = try RecordCoding.decode(DefaultSplit.self, from: try #require(group.defaultSplitData))
        #expect(Set(split.weights.keys) == people)

        let claim = try #require(try context.fetch(FetchDescriptor<ItemClaimRecord>()).first)
        #expect(claim.id == ItemClaimRecord.claimID(expenseID: claim.expenseID, personID: claim.personID))
        #expect(people.contains(PersonID(rawValue: claim.personID)))
        #expect(try ExpenseRecord.find(recordName: claim.expenseID.uuidString, in: context) != nil)
    }

    /// An occurrence of a recurring expense gets its id from its date in whole seconds. iCloud keeps whole
    /// milliseconds and may hand a date back cut to the one before, so a date made just past a half second
    /// comes back just before it and rounds the other way. The file's copy is still that occurrence:
    /// restored, it has the id the app works out for it, and the app does not add it a second time.
    @Test(arguments: [0.0, 1.0])
    func anOccurrenceWhoseDateICloudCutIsNotMadeTwice(millisecondsBefore: Double) throws {
        let populated = try PopulatedDevice()
        let source = populated.device
        let everyone: Set = [populated.me.id, populated.sam.id, populated.priya.id]
        // made just past a half second
        let made = source.clock.start.addingTimeInterval(0.5004)
        let rent = RecurringExpense(
            groupID: populated.group.id, title: "Rent", total: usdAmount(90_000), category: .rent,
            payers: [populated.me.id: usdAmount(90_000)], split: .equal(participants: everyone),
            rule: RecurrenceRule(frequency: .monthly, startDate: made, timeZone: TimeZone(identifier: "UTC")!),
            createdAt: source.clock.start
        )
        try source.services.recurring.add(rent)
        let through = made.addingTimeInterval(10)
        let occurrence = try #require(try source.services.recurring.createDueExpenses(through: through).first)
        #expect(occurrence.id == OccurrenceID.expenseID(template: rent.id, occurrence: made))

        // what coming back from the server does to each date. The rule is kept as data, so its start is not cut.
        let cut = { (date: Date) in
            Date(timeIntervalSince1970: ((date.timeIntervalSince1970 * 1000).rounded(.down) - millisecondsBefore) / 1000)
        }
        let tracker = source.tracker
        let expense = try #require(try ExpenseRecord.find(recordName: occurrence.id.description, in: tracker.context))
        let template = try #require(try RecurringExpenseRecord.find(recordName: rent.id.uuidString, in: tracker.context))
        expense.date = cut(expense.date)
        template.lastCreatedOccurrence = template.lastCreatedOccurrence.map(cut)
        try tracker.save()
        // only the date cut to the millisecond before is in another whole second than the id was made from
        let roundsTheOtherWay = expense.date.timeIntervalSince1970.rounded() != made.timeIntervalSince1970.rounded()
        #expect(roundsTheOtherWay == (millisecondsBefore == 1))

        let (target, me) = try emptyDevice()
        let summary = try restorer(target).restore(try backup(of: source))
        #expect(summary.expenses == 1)
        let group = try #require(summary.firstGroup)

        // the id every phone works out for this occurrence of the restored recurring expense
        let restoredRent = BackupIDMap.derived(rent.id, salt: me.id.rawValue)
        let restored = OccurrenceID.expenseID(template: restoredRent, occurrence: made)
        #expect(try target.services.expenses.expenses(in: group, includeDeleted: true).map(\.id) == [restored])
        // and the row that announced it
        let context = target.services.environment.context
        let announced = OccurrenceID.addedEntryID(expense: restored).uuidString
        #expect(try ActivityRecord.find(recordName: announced, in: context) != nil)

        // the date of the latest occurrence came back cut, so it is due again, and only its id says it is here
        #expect(try target.services.recurring.createDueExpenses(through: through).isEmpty)
        #expect(try target.services.expenses.expenses(in: group, includeDeleted: true).count == 1)
    }

    // MARK: Groups already here

    @Test func groupAlreadyHereIsSkippedWithEverythingInIt() throws {
        let source = try source()
        let document = try backup(of: source.device)
        let before = try snapshot(source.device)

        let plan = try restorer(source.device).plan(for: document)
        #expect(plan.groupsToRestore == 0)
        #expect(plan.groupsAlreadyHere == ["Flat"])
        #expect(!plan.canRestore)

        let summary = try restorer(source.device).restore(document)
        #expect(summary.groupsRestored == 0)
        #expect(summary.groupsAlreadyHere == 1)
        #expect(try snapshot(source.device) == before)
    }

    @Test func restoringTheSameBackupTwiceAddsNothingTheSecondTime() throws {
        let source = try source()
        let document = try backup(of: source.device)
        let (target, _) = try emptyDevice()
        try restorer(target).restore(document)
        let before = try snapshot(target)

        #expect(try restorer(target).plan(for: document).groupsAlreadyHere == ["Flat"])
        let summary = try restorer(target).restore(document)
        #expect(summary.groupsRestored == 0)
        #expect(summary.people == 0)
        #expect(try snapshot(target) == before)
    }

    /// Deleting a group by mistake is what a backup is for, so a tombstone under the group's own id
    /// doesn't count as the group being here. (This test used to expect Flat to be skipped.)
    @Test func groupDeletedHereIsRestoredWithTheOthers() throws {
        let source = try source()
        let services = source.device.services
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [source.populated.me.id, source.populated.priya.id])
        try services.groups.create(trip)
        try services.expenses.add(Expense(
            groupID: trip.id, title: "Ferry", total: usdAmount(2000), date: source.device.clock.start,
            paidBy: source.populated.priya.id, split: .equal(participants: [source.populated.me.id, source.populated.priya.id])
        ))
        let document = try backup(of: source.device)

        let (target, _) = try emptyDevice()
        let tracker = target.tracker
        let deleted = GroupRecord.blank(recordName: source.populated.zone)
        deleted.deletedAt = target.clock.start
        tracker.context.insert(deleted)
        try tracker.save()

        let plan = try restorer(target).plan(for: document)
        #expect(plan.groupsToRestore == 2)
        #expect(plan.groupsAlreadyHere.isEmpty)
        let summary = try restorer(target).restore(document)
        #expect(summary.groupsRestored == 2)
        #expect(summary.groupsAlreadyHere == 0)
        let titles = Set(try tracker.context.fetch(FetchDescriptor<ExpenseRecord>()).map(\.title))
        #expect(titles.isSuperset(of: ["Ferry", "Long Lunch"]))
        #expect(Set(try target.services.people.allPeople().map(\.name)) == ["Me", "Sam", "Priya"])
    }

    /// Restoring on a phone that already has the people of a group keeps them as they are, rather
    /// than adding a second Sam beside the first.
    @Test func peopleAlreadyHereAreNotAddedAgain() throws {
        let source = try source()
        let document = try backup(of: source.device)
        let (target, me) = try emptyDevice()
        try target.services.people.add(source.populated.sam)

        let summary = try restorer(target).restore(document)
        #expect(summary.groupsRestored == 1)
        #expect(summary.people == 1)
        let people = try target.services.people.allPeople()
        #expect(people.filter { $0.name == "Sam" }.map(\.id) == [source.populated.sam.id])
        #expect(people.count == 3)

        let restoredID = try #require(summary.firstGroup)
        let group = try #require(try target.services.groups.group(id: restoredID))
        #expect(group.memberIDs.contains(source.populated.sam.id))
        #expect(group.memberIDs.contains(me.id))
        #expect(try balancesByName(target, group: group.id) == balancesByName(source.device, group: source.populated.group.id))
    }

    /// A restored copy that was deleted again, after its delete synced, leaves tombstones under the
    /// ids that copy had. Restoring once more makes a second copy with ids of its own.
    @Test func restoredCopyDeletedAgainComesBackUnderNewIDs() throws {
        let source = try source()
        let document = try backup(of: source.device)
        let (target, me) = try emptyDevice()
        let first = try restorer(target).restore(document)

        let tracker = target.tracker
        for record in try tracker.allNonPersonRecords() {
            record.deletedAt = target.clock.start
        }
        try tracker.save()
        #expect(try restorer(target).plan(for: document).groupsToRestore == 1)

        let second = try restorer(target).restore(document)
        #expect(second.groupsRestored == 1)
        #expect(second.expenses == first.expenses)
        #expect(second.people == 0)
        let round1 = BackupIDMap.derived(source.populated.group.id.rawValue, salt: me.id.rawValue, round: 1)
        #expect(second.firstGroup == GroupID(rawValue: round1))
        let group = try #require(try target.services.groups.group(id: GroupID(rawValue: round1)))
        #expect(Set(group.memberIDs).count == 3)

        // and a third time it is already here
        #expect(try restorer(target).restore(document).groupsRestored == 0)
    }

    /// The new ids are made from your person's id, which changes once when Splt takes on the id of
    /// your iCloud account. A restore made before that is still found afterwards.
    @Test func restoreBeforeTheICloudIdentityIsNotDoubledAfterIt() throws {
        let source = try source()
        let document = try backup(of: source.device)
        let (target, me) = try emptyDevice()
        try restorer(target).restore(document)

        #expect(try IdentityAdopter(tracker: target.tracker).adopt(userRecordName: "_restorer") != .alreadyUsing(me.id))
        #expect(try target.services.people.me()?.id != me.id)
        let before = try target.tracker.allNonPersonRecords().count

        let plan = try restorer(target).plan(for: document)
        #expect(plan.groupsAlreadyHere == ["Flat"])
        let summary = try restorer(target).restore(document)
        #expect(summary.groupsRestored == 0)
        #expect(summary.people == 0)
        #expect(try target.tracker.allNonPersonRecords().count == before)
    }

    /// The file keeps dates to the sub-millisecond. iCloud keeps whole milliseconds and may hand a date
    /// back cut to the one before, so a copy that has synced is not made at the file's exact instant any
    /// more. It is still the copy: restoring the same file again, after the ids changed, adds nothing.
    @Test(arguments: [0.0, 1.0])
    func aCopyWhoseDateICloudCutIsNotDoubled(millisecondsBefore: Double) throws {
        let source = try source()
        // made between two milliseconds, as real groups and friends are
        let made = source.device.clock.start.addingTimeInterval(0.0007654)
        let sourceTracker = source.device.tracker
        let flat = try #require(try GroupRecord.find(recordName: source.populated.zone, in: sourceTracker.context))
        flat.createdAt = made
        sourceTracker.recordEdit(flat)
        try sourceTracker.save()
        // a friend in no group is only known by name and date once the ids change
        try source.device.services.people.add(Person(name: "Dana", createdAt: made))
        let document = try backup(of: source.device)

        let (target, me) = try emptyDevice()
        let first = try restorer(target).restore(document)
        #expect(first.groupsRestored == 1)
        #expect(first.people == 3)

        // what coming back from the server does to each date
        let tracker = target.tracker
        let cut = { (date: Date) in
            Date(timeIntervalSinceReferenceDate: ((date.timeIntervalSinceReferenceDate * 1000).rounded(.down) - millisecondsBefore) / 1000)
        }
        let groups = try tracker.context.fetch(FetchDescriptor<GroupRecord>())
        let people = try tracker.context.fetch(FetchDescriptor<PersonRecord>())
        for group in groups { group.createdAt = cut(group.createdAt) }
        for person in people { person.createdAt = cut(person.createdAt) }
        try tracker.save()
        #expect(groups.map(\.createdAt) != [made])

        #expect(try IdentityAdopter(tracker: target.tracker).adopt(userRecordName: "_restorer") != .alreadyUsing(me.id))
        let before = try target.tracker.allNonPersonRecords().count

        let plan = try restorer(target).plan(for: document)
        #expect(plan.groupsAlreadyHere == ["Flat"])
        #expect(plan.groupsToRestore == 0)
        let summary = try restorer(target).restore(document)
        #expect(summary.groupsRestored == 0)
        #expect(summary.people == 0)
        #expect(try target.tracker.allNonPersonRecords().count == before)
        #expect(try target.services.people.allPeople().count(where: { $0.name == "Dana" }) == 1)
    }

    /// Only a few milliseconds count as the same moment. A group of your own with the same name, made a
    /// second away from the one in the file, is another group, and the file's group is still restored.
    @Test func aGroupWithTheSameNameMadeASecondAwayIsAnotherGroup() throws {
        let source = try source()
        let document = try backup(of: source.device)
        let (target, me) = try emptyDevice()
        let made = try #require(try GroupRecord.find(recordName: source.populated.zone, in: source.device.tracker.context)).createdAt

        for offset in [-1.0, 1.0] {
            let own = SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [me.id])
            try target.services.groups.create(own)
            let tracker = target.tracker
            let record = try #require(try GroupRecord.find(recordName: own.id.description, in: tracker.context))
            record.createdAt = made.addingTimeInterval(offset)
            try tracker.save()
        }

        let plan = try restorer(target).plan(for: document)
        #expect(plan.groupsToRestore == 1)
        #expect(plan.groupsAlreadyHere.isEmpty)
        #expect(try restorer(target).restore(document).groupsRestored == 1)
    }

    // MARK: Groups you left

    /// Leaving a shared group offline, or with changes still to send, only hides it until they have gone
    /// out. It is still in the store with no deletion date, and the backup holds what you can see, so the
    /// group stays out with its expenses and photos. Nothing in the store changes, so what waits to be
    /// sent still goes out.
    @Test func aGroupYouLeftThatIsOnlyHiddenStaysOutOfTheBackup() throws {
        let source = try source()
        let services = source.device.services
        let trip = SplitGroup(name: "Trip", currencyCode: "USD", memberIDs: [source.populated.me.id, source.populated.priya.id])
        try services.groups.create(trip)
        try services.expenses.add(Expense(
            groupID: trip.id, title: "Ferry", total: usdAmount(2000), date: source.device.clock.start,
            paidBy: source.populated.priya.id, split: .equal(participants: [source.populated.me.id, source.populated.priya.id])
        ))
        let left = isolatedLeftGroups()
        var writer = writer(source.device)
        writer.leftGroups = left

        let all = try writer.contents(now: source.device.clock.start, appVersion: "test")
        #expect(Set(all.document.groups.map { $0.group.syncFields.string("name") }) == ["Flat", "Trip"])
        #expect(Set(all.photos.map(\.name)) == [source.receipt, source.cover])

        left.insert(source.populated.group.id)
        let before = try snapshot(source.device)
        let contents = try writer.contents(now: source.device.clock.start, appVersion: "test")

        #expect(contents.document.groups.map(\.group.id) == [trip.id.rawValue])
        let titles = contents.document.groups.flatMap(\.expenses).map { $0.syncFields.string("title") }
        #expect(titles == ["Ferry"])
        #expect(contents.photos.isEmpty)
        // its people are still on the phone, as they are once the group has gone
        #expect(Set(contents.document.people.map { $0.syncFields.string("name") }) == ["Me", "Sam", "Priya"])
        // the group is only left out of the file: it and its unsent changes are as they were
        #expect(try snapshot(source.device) == before)
        #expect(before.contains { $0.hasPrefix(source.populated.zone + " true") })
    }

    // MARK: Photos

    @Test func photosComeBackUnderNewNames() throws {
        let source = try source()
        let (target, _) = try emptyDevice()
        try restorer(target).restore(try backup(of: source.device))

        let context = target.services.environment.context
        let lunch = try #require(try context.fetch(FetchDescriptor<ExpenseRecord>(predicate: #Predicate { $0.title == "Long Lunch" })).first)
        let receipt = try #require(lunch.receiptFileName)
        #expect(receipt != source.receipt)
        #expect(target.photos.store(.receipts).image(named: receipt) == source.device.photos.store(.receipts).image(named: source.receipt))

        let group = try #require(try context.fetch(FetchDescriptor<GroupRecord>()).first)
        let cover = try #require(group.coverFileName)
        #expect(cover != source.cover)
        #expect(target.photos.store(.covers).image(named: cover) == source.device.photos.store(.covers).image(named: source.cover))
    }

    @Test func aPhotoThatCannotBeReadIsCounted() throws {
        let source = try source()
        var contents = try writer(source.device).contents(now: source.device.clock.start, appVersion: "test")
        #expect(contents.photos.count == 2)
        // the receipt goes missing between gathering and writing
        let receipt = try #require(contents.photos.first { $0.folder == .receipts })
        try FileManager.default.removeItem(at: receipt.url)
        let directory = FileManager.default.temporaryDirectory.appending(path: "BackupTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }

        let output = try BackupFileJob(contents: contents, includesPhotos: true, directory: directory).write()
        #expect(output.skippedPhotos == 1)
        #expect(try BackupDocument.decode(Data(contentsOf: output.url)).photos.count == 1)

        contents.photos.removeAll { $0.folder == .receipts }
        #expect(try BackupFileJob(contents: contents, includesPhotos: true, directory: directory).write().skippedPhotos == 0)
    }

    @Test func withoutPhotosNoRecordNamesAMissingPhoto() throws {
        let source = try source()
        let document = try backup(of: source.device, photos: false)
        #expect(document.photos.isEmpty)
        let (target, _) = try emptyDevice()
        let summary = try restorer(target).restore(document)
        #expect(summary.photos == 0)
        let context = target.services.environment.context
        #expect(try context.fetch(FetchDescriptor<ExpenseRecord>()).allSatisfy { $0.receiptFileName == nil })
        #expect(try context.fetch(FetchDescriptor<GroupRecord>()).allSatisfy { $0.coverFileName == nil })
    }

    @Test func estimateCountsPhotosOnlyWhenIncluded() throws {
        let source = try source()
        let contents = try writer(source.device).contents(now: source.device.clock.start, appVersion: "test")
        #expect(contents.photos.count == 2)
        #expect(contents.photoBytes > 0)
        // no sync bookkeeping and no iCloud user in the file
        let text = String(decoding: try contents.document.encoded(), as: UTF8.self)
        for word in ["systemFields", "isDirty", "zoneName", "pendingOperation", "claimedByCloudUserID", "recordName"] {
            #expect(!text.contains(word), "\(word)")
        }
    }

    // MARK: Files that can't be restored

    @Test func damagedOrNewerFilesAreRefused() throws {
        let source = try source()
        let data = try backup(of: source.device).encoded()
        #expect(throws: BackupError.unreadable) { try BackupDocument.decode(data.prefix(data.count / 2)) }
        #expect(throws: BackupError.unreadable) { try BackupDocument.decode(Data(#"{"name":"Flat"}"#.utf8)) }
        #expect(throws: BackupError.unreadable) { try BackupDocument.decode(Data()) }

        var newer = try backup(of: source.device)
        newer.formatVersion = BackupDocument.currentVersion + 1
        newer.groups = []
        #expect(throws: BackupError.newerVersion) { try BackupDocument.decode(try newer.encoded()) }
    }

    @Test func craftedFilesChangeNothing() throws {
        let source = try source()
        let original = try backup(of: source.device)
        let (target, _) = try emptyDevice()
        let before = try snapshot(target)

        var huge = original
        huge.groups[0].expenses[0].fields["totalMinorUnits"] = .int(.max)
        var outside = original
        outside.groups[0].payments[0].fields["groupID"] = .string(UUID().uuidString)
        var twice = original
        twice.groups[0].expenses.append(twice.groups[0].expenses[0])
        var hugeSplit = original
        hugeSplit.groups[0].expenses[0].fields["payers"] = .data(Data(#"{"x":{"minorUnits":1e30,"currencyCode":"USD"}}"#.utf8))

        for crafted in [huge, outside, twice, hugeSplit] {
            #expect(throws: BackupError.self) { try BackupDocument.decode(try crafted.encoded()) }
            #expect(throws: BackupError.self) { try restorer(target).restore(crafted) }
        }
        #expect(try snapshot(target) == before)
        #expect(files(in: target.photos.store(.receipts)).isEmpty)
        #expect(files(in: target.photos.store(.covers)).isEmpty)
    }

    @Test func datesOutOfRangeAreRefusedBeforeTheRestore() throws {
        let source = try source()
        let original = try backup(of: source.device)
        let (target, _) = try emptyDevice()
        let before = try snapshot(target)

        // a recurring occurrence works its id out from the date, so a date like this used to crash
        var crafted: [BackupDocument] = []
        for seconds: Double in [1e300, -1e300, .infinity, .nan] {
            var document = original
            document.groups[0].expenses[0].fields["recurringExpenseID"] = .string(UUID().uuidString)
            document.groups[0].expenses[0].fields["date"] = .date(Date(timeIntervalSince1970: seconds))
            crafted.append(document)
        }
        var deleted = original
        deleted.groups[0].expenses[0].deletedAt = Date(timeIntervalSince1970: .nan)
        crafted.append(deleted)

        // the file says {"date":1e+300} or {"date":"nan"}, which a hand-made file can hold
        let text = try crafted.map { String(decoding: try $0.encoded(), as: UTF8.self) }
        #expect(text[0].contains(#"{"date":1e+300}"#))
        #expect(text[3].contains(#"{"date":"nan"}"#))

        for document in crafted {
            let decoded = #expect(throws: BackupError.self) { try BackupDocument.decode(try document.encoded()) }
            guard case .invalid(_)? = decoded else {
                Issue.record("Expected an invalid backup, got \(String(describing: decoded))")
                continue
            }
            let restored = #expect(throws: BackupError.self) { try restorer(target).restore(document) }
            guard case .invalid(_)? = restored else {
                Issue.record("Expected an invalid backup, got \(String(describing: restored))")
                continue
            }
        }
        #expect(try snapshot(target) == before)
    }

    @Test func occurrenceIDForADateOutOfRangeDoesNotCrash() throws {
        let template = try #require(UUID(uuidString: "6F1A2B3C-0000-4000-8000-000000000001"))
        for seconds: Double in [1e300, .infinity, -.infinity, .nan] {
            let date = Date(timeIntervalSince1970: seconds)
            #expect(OccurrenceID.expenseID(template: template, occurrence: date) == OccurrenceID.expenseID(template: template, occurrence: date))
        }
        // a real date keeps the id it always had, so every device still agrees
        let date = Date(timeIntervalSince1970: 1_794_312_000)
        #expect(OccurrenceID.expenseID(template: template, occurrence: date).rawValue.uuidString == "D1B8FE56-FB99-50D2-8C88-AF7343223B32")
    }

    @Test func fileNamesInTheFileAreNeverUsedAsPaths() throws {
        let source = try source()
        var document = try backup(of: source.device)
        let index = try #require(document.groups[0].expenses.firstIndex { $0.fields["receiptFileName"] != nil })
        let escape = "../../../Library/escape.jpg"
        document.groups[0].expenses[index].fields["receiptFileName"] = .string(escape)
        document.photos = [
            BackupPhoto(folder: .receipts, name: escape, data: jpeg()),
            BackupPhoto(folder: .covers, name: source.cover, data: Data("not a photo".utf8))
        ]
        let (target, _) = try emptyDevice()
        let summary = try restorer(target).restore(document)

        let receipts = target.photos.store(.receipts)
        let context = target.services.environment.context
        let restored = try #require(try context.fetch(FetchDescriptor<ExpenseRecord>()).compactMap(\.receiptFileName).first)
        #expect(UUID(uuidString: String(restored.dropLast(4))) != nil)
        #expect(files(in: receipts) == [restored])
        #expect(!FileManager.default.fileExists(atPath: receipts.directory.appending(path: escape).standardizedFileURL.path))
        // a photo that isn't an image is left out, and the group shows its symbol
        #expect(try context.fetch(FetchDescriptor<GroupRecord>()).first?.coverFileName == nil)
        #expect(summary.photos == 1)
    }

    // MARK: Sync

    @Test func restoredRecordsAreQueuedForSync() throws {
        let source = try source()
        let (target, me) = try emptyDevice()
        try target.tracker.save()
        let before = Set(try target.tracker.pendingChanges().map(\.recordName))
        try restorer(target).restore(try backup(of: source.device))

        let tracker = target.tracker
        let pending = try tracker.pendingChanges().filter { !before.contains($0.recordName) }
        let restored = try tracker.allNonPersonRecords()
        #expect(Set(pending.map(\.recordName)).isSuperset(of: restored.map(\.recordName)))
        #expect(pending.allSatisfy { $0.operation == .save })
        let zone = BackupIDMap.derived(source.populated.group.id.rawValue, salt: me.id.rawValue).uuidString
        #expect(pending.filter { $0.recordType != .person }.allSatisfy { $0.zoneName == zone })
        #expect(pending.filter { $0.recordType == .person }.count == 2)
        // and the engine can build every upload
        #expect(try target.outgoing().records.count >= restored.count)
    }

    @Test func openingABackupFromFilesShowsItInAccount() {
        let router = Router()
        let url = URL(fileURLWithPath: "/private/var/mobile/Splt Backup 2026-11-10.spltbackup")
        #expect(router.open(url))
        #expect(router.openedBackup?.url == url)
        #expect(router.sheet == .account)

        let busy = Router()
        busy.hasUnsavedForm = true
        busy.present(.addExpense)
        #expect(busy.open(url))
        #expect(busy.sheet == .addExpense)
        #expect(busy.openedBackup?.url == url)
    }

    @Test func aBackupOpenedDuringTheWelcomeTourWaitsForIt() {
        let router = Router(showsOnboarding: true)
        let url = URL(fileURLWithPath: "/private/var/mobile/Splt Backup 2026-11-10.spltbackup")
        #expect(router.open(url))
        #expect(router.sheet == nil)
        #expect(router.showsOnboarding)
        #expect(router.openedBackup?.url == url)

        router.showsOnboarding = false
        router.onboardingDidDismiss()
        #expect(router.sheet == .account)
        #expect(router.openedBackup?.url == url)
    }

    @Test func endingTheTourWithoutABackupOpensNothing() {
        let router = Router(showsOnboarding: true)
        router.showsOnboarding = false
        router.onboardingDidDismiss()
        #expect(router.sheet == nil)
    }

    @Test func fileNameCarriesTheDate() {
        let date = Date(timeIntervalSince1970: 1_794_312_000) // 2026-11-10 12:00 UTC
        #expect(BackupDocument.fileName(for: date, timeZone: TimeZone(identifier: "UTC")!) == "Splt Backup 2026-11-10.spltbackup")
    }
}
