import CloudKit
import Foundation
import SpltCore
import SwiftData
import Testing
@testable import Splt

@MainActor
@Suite("Cloud identity")
struct CloudIdentityTests {
    @Test func theSameUserAlwaysGetsTheSamePerson() {
        let first = CloudIdentity.personID(forUserRecordName: "_abc123")
        let second = CloudIdentity.personID(forUserRecordName: "_abc123")
        #expect(first == second)
        #expect(first != CloudIdentity.personID(forUserRecordName: "_abc124"))
    }

    @Test func idsLookLikeNormalUUIDs() {
        let id = CloudIdentity.personID(forUserRecordName: "_abc123").rawValue.uuidString
        #expect(id.count == 36)
        let characters = Array(id)
        #expect(characters[14] == "5")
        #expect("89AB".contains(characters[19]))
    }

    @Test func theIdentityIsFixedForAKnownName() {
        #expect(CloudIdentity.personID(forUserRecordName: "_known").rawValue.uuidString == CloudIdentity.personID(forUserRecordName: "_known").rawValue.uuidString)
    }

    @Test func aDeviceWithoutAProfileRecognizesItselfWhenItsPersonArrives() throws {
        let device = try SyncDevice()
        let mine = CloudIdentity.personID(forUserRecordName: "_me")
        var fields = SyncFields()
        fields.set("name", "Sam")
        fields.set("kind", PersonKind.friend.rawValue)
        try device.tracker.applyRemote(SyncPayload(
            recordType: .person, recordName: mine.description, modifiedAt: device.clock.start, fields: fields
        ))
        #expect(try IdentityAdopter(tracker: device.tracker).adopt(userRecordName: "_me") == .adopted(mine))
        #expect(try device.services.people.me()?.id == mine)
        #expect(try device.services.people.me()?.name == "Sam")
        #expect(try device.services.people.friends().isEmpty)
        #expect(try device.tracker.pendingChanges().isEmpty)
    }

    @Test func adoptingRewritesTheProfileAndEveryReference() throws {
        let populated = try PopulatedDevice()
        let expense = try populated.addExpense()
        let old = populated.me.id
        let tracker = populated.device.tracker
        let result = try IdentityAdopter(tracker: tracker).adopt(userRecordName: "_alice")
        let new = CloudIdentity.personID(forUserRecordName: "_alice")
        #expect(result == .adopted(new))

        let services = populated.device.services
        let me = try #require(try services.people.me())
        #expect(me.id == new)
        #expect(me.name == "Me")
        #expect(me.claimedByCloudUserID == "_alice")
        #expect(try services.people.person(id: old) == nil)

        let group = try #require(try services.groups.group(id: populated.group.id))
        #expect(group.memberIDs.contains(new))
        #expect(!group.memberIDs.contains(old))
        let stored = try #require(try services.expenses.expense(id: expense.id))
        #expect(stored.payers.keys.contains(new))
        #expect(!stored.payers.keys.contains(old))
        #expect(stored.participants.contains(new))
        #expect(!stored.participants.contains(old))
        let balances = try services.groups.balances(for: group.id)
        #expect(!balances.netBalances.isEmpty)
    }

    @Test func adoptingIsRepeatableAndLeavesOtherDevicesWithTheSameIdentity() throws {
        let first = try PopulatedDevice()
        let second = try PopulatedDevice()
        let adopter1 = IdentityAdopter(tracker: first.device.tracker)
        let adopter2 = IdentityAdopter(tracker: second.device.tracker)
        let id = CloudIdentity.personID(forUserRecordName: "_alice")
        #expect(try adopter1.adopt(userRecordName: "_alice") == .adopted(id))
        #expect(try adopter1.adopt(userRecordName: "_alice") == .alreadyUsing(id))
        #expect(try adopter2.adopt(userRecordName: "_alice") == .adopted(id))
        #expect(try first.device.services.people.me()?.id == second.device.services.people.me()?.id)
    }

    @Test func noProfileMeansNothingToAdopt() throws {
        let device = try SyncDevice()
        #expect(try IdentityAdopter(tracker: device.tracker).adopt(userRecordName: "_alice") == .noProfile)
    }

    @Test func anExistingRecordForTheIdentityBecomesTheProfile() throws {
        let populated = try PopulatedDevice()
        let target = CloudIdentity.personID(forUserRecordName: "_alice")
        try populated.device.services.people.add(Person(
            id: target, name: "Alice from cloud", kind: .friend, createdAt: populated.device.clock.start
        ))
        let result = try IdentityAdopter(tracker: populated.device.tracker).adopt(userRecordName: "_alice")
        #expect(result == .adopted(target))
        let me = try #require(try populated.device.services.people.me())
        #expect(me.id == target)
        #expect(me.name == "Alice from cloud")
        #expect(try populated.device.services.people.friends().filter { $0.id == target }.isEmpty)
    }

    @Test func theOldProfileIsDeletedOnTheServerOnlyIfItWasUploaded() throws {
        let populated = try PopulatedDevice()
        let cloud = FakeCloud()
        try cloud.upload(from: populated.device)
        try IdentityAdopter(tracker: populated.device.tracker).adopt(userRecordName: "_alice")
        let plan = try populated.device.adapter.collectOutgoing()
        #expect(plan.deletes.contains { $0.recordName == populated.me.id.description })
    }

    @Test func aProfileWithTheSameFriendInTheSameExpenseIsLeftAlone() throws {
        let populated = try PopulatedDevice()
        let target = CloudIdentity.personID(forUserRecordName: "_alice")
        try populated.device.services.people.add(Person(
            id: target, name: "Alice", kind: .friend, createdAt: populated.device.clock.start
        ))
        let tangled = Expense(
            groupID: populated.group.id, title: "Both", total: usdAmount(1000), date: populated.device.clock.start,
            paidBy: populated.me.id, split: .equal(participants: [populated.me.id, target])
        )
        try populated.device.services.groups.addMember(target, to: populated.group.id)
        try populated.device.services.expenses.add(tangled)
        let result = try IdentityAdopter(tracker: populated.device.tracker).adopt(userRecordName: "_alice")
        #expect(result == .blocked(records: 1))
        #expect(try populated.device.services.people.me()?.id == populated.me.id)
    }

    @Test func adoptingMovesYourItemPicksToTheNewIdentity() throws {
        let populated = try PopulatedDevice()
        let services = populated.device.services
        let pizza = UUID()
        let split = ItemizedSplit(items: [
            SplitItem(id: pizza, name: "Pizza", amount: usdAmount(2000), assignees: [populated.me.id, populated.sam.id])
        ])
        let expense = Expense(
            groupID: populated.group.id, title: "Night out", total: usdAmount(2000), date: populated.device.clock.start,
            paidBy: populated.sam.id, split: .itemized(split)
        )
        // added by Sam, so the picks are only stored here and never folded into the split
        try SwiftDataExpenseRepository(services.environment).insertBatch([expense], createdBy: populated.sam.id)
        try services.environment.save()
        try services.claims.setMyPicks([pizza], on: expense.id)
        let old = ItemClaimRecord.claimID(expenseID: expense.id.rawValue, personID: populated.me.id.rawValue)

        try IdentityAdopter(tracker: populated.device.tracker).adopt(userRecordName: "_alice")

        let new = CloudIdentity.personID(forUserRecordName: "_alice")
        let claims = try services.claims.claims(on: expense.id)
        #expect(claims.map(\.personID) == [new])
        #expect(claims.first?.itemIDs == [pizza])
        // it was never uploaded, so it is simply gone
        #expect(try ItemClaimRecord.find(recordName: old.uuidString, in: populated.device.tracker.context) == nil)
    }
}

@MainActor
@Suite("Placeholder claims")
struct PlaceholderClaimTests {
    private struct Setup {
        let populated: PopulatedDevice
        let hana: Person
        let casey: Person
    }

    private func setup() throws -> Setup {
        let populated = try PopulatedDevice()
        let created = populated.device.clock.start
        let hana = Person(name: "Hana", contactHint: "hana@example.com", kind: .placeholder, avatarSeed: 7, createdAt: created)
        let casey = Person(
            id: CloudIdentity.personID(forUserRecordName: "_casey"), name: "Casey", kind: .friend,
            claimedByCloudUserID: "_casey", createdAt: created
        )
        try populated.device.services.people.add(hana)
        try populated.device.services.people.add(casey)
        try populated.device.services.groups.addMember(hana.id, to: populated.group.id)
        return Setup(populated: populated, hana: hana, casey: casey)
    }

    @Test func claimingMovesEveryReferenceAndRemovesThePlaceholder() throws {
        let setup = try setup()
        let services = setup.populated.device.services
        let dinner = Expense(
            groupID: setup.populated.group.id, title: "Dinner", total: usdAmount(3000),
            date: setup.populated.device.clock.start, paidBy: setup.hana.id,
            split: .equal(participants: [setup.populated.me.id, setup.hana.id])
        )
        try services.expenses.add(dinner)
        try services.groups.addMember(setup.casey.id, to: setup.populated.group.id)
        let count = try PlaceholderClaimer(tracker: setup.populated.device.tracker)
            .claim(placeholder: setup.hana.id, by: setup.casey.id)
        #expect(count >= 2)

        let stored = try #require(try services.expenses.expense(id: dinner.id))
        #expect(stored.payers.keys.contains(setup.casey.id))
        #expect(!stored.participants.contains(setup.hana.id))
        let group = try #require(try services.groups.group(id: setup.populated.group.id))
        #expect(!group.memberIDs.contains(setup.hana.id))
        #expect(group.memberIDs.filter { $0 == setup.casey.id }.count == 1)
        #expect(try services.people.person(id: setup.hana.id) == nil)
        let casey = try #require(try services.people.person(id: setup.casey.id))
        #expect(casey.contactHint == "hana@example.com")
    }

    @Test func claimedChangesAreMarkedForUpload() throws {
        let setup = try setup()
        let cloud = FakeCloud()
        try cloud.upload(from: setup.populated.device)
        try PlaceholderClaimer(tracker: setup.populated.device.tracker).claim(placeholder: setup.hana.id, by: setup.casey.id)
        let pending = try setup.populated.device.tracker.pendingChanges()
        #expect(pending.contains { $0.recordType == .group })
        #expect(pending.contains { $0.recordType == .person && $0.operation == .delete })
    }

    @Test func aPlaceholderClaimedOnAnotherDeviceIsRemovedFromICloudToo() throws {
        let setup = try setup()
        try setup.populated.device.services.groups.addMember(setup.casey.id, to: setup.populated.group.id)
        let cloud = FakeCloud()
        try cloud.upload(from: setup.populated.device)
        let other = try SyncDevice()
        try cloud.download(to: other)
        try PlaceholderClaimer(tracker: other.tracker).claim(placeholder: setup.hana.id, by: setup.casey.id)
        let plan = try other.adapter.collectOutgoing()
        #expect(plan.deletes.contains { $0.recordName == setup.hana.id.description })
        try cloud.upload(from: other)
        #expect(!cloud.records.keys.contains { $0.recordName == setup.hana.id.description })
        #expect(try other.services.people.person(id: setup.hana.id) == nil)
    }

    @Test func onlyPlaceholdersCanBeClaimed() throws {
        let setup = try setup()
        let claimer = PlaceholderClaimer(tracker: setup.populated.device.tracker)
        #expect(throws: ClaimError.notAPlaceholder) {
            try claimer.claim(placeholder: setup.populated.sam.id, by: setup.casey.id)
        }
        #expect(throws: ClaimError.unknownPerson) {
            try claimer.claim(placeholder: PersonID(), by: setup.casey.id)
        }
    }

    // MARK: A name someone has already joined as

    /// Marks Hana as a name the iCloud user has joined as, the way a record from the group says it.
    private func markHana(_ setup: Setup, joinedBy user: String) throws {
        var hana = setup.hana
        hana.claimedByCloudUserID = user
        try setup.populated.device.services.people.update(hana)
    }

    @Test func aNameSomeoneElseJoinedAsCannotBeTakenOver() throws {
        let setup = try setup()
        let services = setup.populated.device.services
        try markHana(setup, joinedBy: "_hana")
        let dinner = Expense(
            groupID: setup.populated.group.id, title: "Dinner", total: usdAmount(3000),
            date: setup.populated.device.clock.start, paidBy: setup.hana.id,
            split: .equal(participants: [setup.populated.me.id, setup.hana.id])
        )
        try services.expenses.add(dinner)

        #expect(throws: ClaimError.notAPlaceholder) {
            try PlaceholderClaimer(tracker: setup.populated.device.tracker).claim(placeholder: setup.hana.id, by: setup.casey.id)
        }
        // nothing moved: Hana is still Hana, with what was added for her
        #expect(try services.people.person(id: setup.hana.id)?.claimedByCloudUserID == "_hana")
        #expect(try services.expenses.expense(id: dinner.id)?.payers.keys.contains(setup.hana.id) == true)
        #expect(ClaimedPlaceholders().person(for: setup.hana.id.rawValue) == nil)
        // and the screens say why in words they already have
        do {
            try LivePlaceholderMerger(services: services).merge(setup.hana.id, into: setup.casey.id)
            Issue.record("the merge should have been refused")
        } catch let error as MergeError {
            #expect(error == .notAPlaceholder)
            #expect(error.message == "Only people who haven't joined Splt can be merged.")
        }
    }

    @Test func theSameICloudUserStillTakesOverTheNameTheyJoinedAs() throws {
        // a second device, a reinstall or joining again: the name is theirs already
        let setup = try setup()
        defer { ClaimedPlaceholders().forget(setup.hana.id.rawValue) }
        try markHana(setup, joinedBy: "_casey")
        try PlaceholderClaimer(tracker: setup.populated.device.tracker).claim(placeholder: setup.hana.id, by: setup.casey.id)
        #expect(try setup.populated.device.services.people.person(id: setup.hana.id) == nil)
        let group = try #require(try setup.populated.device.services.groups.group(id: setup.populated.group.id))
        #expect(group.memberIDs.contains(setup.casey.id))
        #expect(!group.memberIDs.contains(setup.hana.id))
    }

    @Test func whoMayTakeANameOverIsOneRule() {
        let casey = CloudIdentity.personID(forUserRecordName: "_casey")
        let name = Person(name: "Hana", kind: .placeholder)
        let joinedByCasey = Person(name: "Hana", kind: .placeholder, claimedByCloudUserID: "_casey")
        let onRecord = Person(id: PersonID(), name: "Casey", claimedByCloudUserID: "_casey")
        // the id alone says who they are, before their record names the iCloud user
        let byID = Person(id: casey, name: "Casey")
        let someoneElse = Person(id: CloudIdentity.personID(forUserRecordName: "_mallory"), name: "Mallory", claimedByCloudUserID: "_mallory")
        let unknown = Person(name: "Sam")

        // a name nobody joined as is anyone's to take
        for claimant in [onRecord, byID, someoneElse, unknown] {
            #expect(name.canBeTakenOver(by: claimant))
        }
        #expect(name.canBeTakenOver(by: nil))
        #expect(joinedByCasey.canBeTakenOver(by: onRecord))
        #expect(joinedByCasey.canBeTakenOver(by: byID))
        #expect(!joinedByCasey.canBeTakenOver(by: someoneElse))
        #expect(!joinedByCasey.canBeTakenOver(by: unknown))
        #expect(!joinedByCasey.canBeTakenOver(by: nil))
        // someone on Splt is never taken over, whoever asks
        #expect(!onRecord.canBeTakenOver(by: byID))
        #expect(!unknown.canBeTakenOver(by: onRecord))
    }

    @Test func aPlaceholderAndClaimerInTheSameExpenseCannotBeMergedAutomatically() throws {
        let setup = try setup()
        let services = setup.populated.device.services
        try services.groups.addMember(setup.casey.id, to: setup.populated.group.id)
        let both = Expense(
            groupID: setup.populated.group.id, title: "Both", total: usdAmount(1000),
            date: setup.populated.device.clock.start, paidBy: setup.populated.me.id,
            split: .equal(participants: [setup.hana.id, setup.casey.id])
        )
        try services.expenses.add(both)
        #expect(throws: ClaimError.bothInSameRecord(1)) {
            try PlaceholderClaimer(tracker: setup.populated.device.tracker)
                .claim(placeholder: setup.hana.id, by: setup.casey.id)
        }
        #expect(try services.people.person(id: setup.hana.id) != nil)
    }

    // MARK: Item picks

    /// An itemized expense that Sam added, with every item shared by you and Hana. Sam's device folds
    /// the picks, so here they are only stored.
    private func addItemized(_ setup: Setup, items: [UUID]) throws -> Expense {
        let populated = setup.populated
        let services = populated.device.services
        let people: Set<PersonID> = [populated.me.id, setup.hana.id]
        let split = ItemizedSplit(items: items.map { SplitItem(id: $0, name: "Item", amount: usdAmount(1000), assignees: people) })
        let expense = Expense(
            groupID: populated.group.id, title: "Night out", total: usdAmount(Int64(items.count) * 1000),
            date: populated.device.clock.start, paidBy: populated.me.id, split: .itemized(split)
        )
        try SwiftDataExpenseRepository(services.environment).insertBatch([expense], createdBy: populated.sam.id)
        try services.environment.save()
        return expense
    }

    @Test func claimingAPlaceholderMovesTheirItemPicksToTheRealPerson() throws {
        let setup = try setup()
        let device = setup.populated.device
        let services = device.services
        defer { ClaimedPlaceholders().forget(setup.hana.id.rawValue) }
        try services.groups.addMember(setup.casey.id, to: setup.populated.group.id)
        let pizza = UUID(), beer = UUID()
        let expense = try addItemized(setup, items: [pizza, beer])
        try services.claims.setPicks([pizza], on: expense.id, for: setup.hana.id)
        try FakeCloud().upload(from: device)
        let old = ItemClaimRecord.claimID(expenseID: expense.id.rawValue, personID: setup.hana.id.rawValue)

        try PlaceholderClaimer(tracker: device.tracker).claim(placeholder: setup.hana.id, by: setup.casey.id)

        let claims = try services.claims.claims(on: expense.id)
        #expect(claims.map(\.personID) == [setup.casey.id])
        #expect(claims.first?.itemIDs == [pizza])
        #expect(claims.allSatisfy { $0.hasItsOwnID })
        let previous = try #require(try ItemClaimRecord.find(recordName: old.uuidString, in: device.tracker.context))
        #expect(previous.deletedAt != nil)
        #expect(previous.pendingOperation == .delete)
        let moved = try #require(claims.first)
        let pending = try device.tracker.pendingChanges()
        #expect(pending.contains { $0.recordName == moved.id.uuidString && $0.operation == .save })
    }

    @Test func claimingAPlaceholderKeepsThePicksTheRealPersonAlreadyHad() throws {
        let setup = try setup()
        let services = setup.populated.device.services
        defer { ClaimedPlaceholders().forget(setup.hana.id.rawValue) }
        try services.groups.addMember(setup.casey.id, to: setup.populated.group.id)
        let pizza = UUID(), beer = UUID()
        let expense = try addItemized(setup, items: [pizza, beer])
        try services.claims.setPicks([pizza], on: expense.id, for: setup.hana.id)
        // Casey is on Splt, so Casey's own picks come from Casey's phone: this one never writes them
        let tracker = setup.populated.device.tracker
        let own = ItemClaimRecord(
            groupID: setup.populated.group.id.rawValue, expenseID: expense.id.rawValue, personID: setup.casey.id.rawValue,
            itemIDs: [beer], createdAt: setup.populated.device.clock.now()
        )
        tracker.context.insert(own)
        try tracker.save()

        try PlaceholderClaimer(tracker: setup.populated.device.tracker).claim(placeholder: setup.hana.id, by: setup.casey.id)

        let claims = try services.claims.claims(on: expense.id)
        #expect(claims.map(\.personID) == [setup.casey.id])
        #expect(claims.first?.itemIDs == [pizza, beer])
    }

    // MARK: Records that arrive after the claim

    /// A record a friend added offline, as the server hands it over after the claim: made here,
    /// its payload kept, then taken out of the store as if it had never arrived.
    private func arrivingLater(_ setup: Setup, type: SyncRecordType, id: UUID) throws -> CKRecord {
        let device = setup.populated.device
        let tracker = device.tracker
        let payload = try #require(try tracker.payload(recordType: type, recordName: id.uuidString))
        let record = try #require(try type.modelType.find(recordName: id.uuidString, in: tracker.context))
        tracker.context.delete(record)
        try tracker.save()
        return RecordMapper.record(for: payload, in: device.adapter.metadata.zoneID(forZoneName: setup.populated.zone))
    }

    @Test func recordsThatArriveAfterTheClaimAreMovedOverAndSent() throws {
        let setup = try setup()
        let device = setup.populated.device
        let services = device.services
        defer { ClaimedPlaceholders().forget(setup.hana.id.rawValue) }
        try services.groups.addMember(setup.casey.id, to: setup.populated.group.id)
        let late = Expense(
            groupID: setup.populated.group.id, title: "Late dinner", total: usdAmount(3000),
            date: device.clock.start, paidBy: setup.hana.id,
            split: .equal(participants: [setup.populated.me.id, setup.hana.id])
        )
        try services.expenses.add(late)
        let payment = Payment(
            groupID: setup.populated.group.id, payer: setup.hana.id, receiver: setup.populated.me.id,
            amount: usdAmount(500), date: device.clock.start
        )
        try services.payments.record(payment)
        let arriving = [
            try arrivingLater(setup, type: .expense, id: late.id.rawValue),
            try arrivingLater(setup, type: .payment, id: payment.id.rawValue),
        ]
        try PlaceholderClaimer(tracker: device.tracker).claim(placeholder: setup.hana.id, by: setup.casey.id)
        let cloud = FakeCloud()
        try cloud.upload(from: device)
        let waiting = Set(try device.tracker.pendingChanges().map(\.recordName))

        try device.adapter.applyFetched(modifications: arriving, deletions: [])

        let expense = try #require(try services.expenses.expense(id: late.id))
        #expect(Set(expense.payers.keys) == [setup.casey.id])
        #expect(expense.participants == [setup.populated.me.id, setup.casey.id])
        let moved = try #require(try services.payments.payments(ids: [payment.id]).first)
        #expect(moved.payer == setup.casey.id)
        // the rewrite goes to the others as an ordinary edit
        let pending = Set(try device.tracker.pendingChanges().map(\.recordName))
        #expect(pending.subtracting(waiting) == [late.id.rawValue.uuidString, payment.id.rawValue.uuidString])

        // the old version arriving again changes nothing: this device's edit is newer
        try device.adapter.applyFetched(modifications: arriving, deletions: [])
        #expect(Set(try #require(try services.expenses.expense(id: late.id)).payers.keys) == [setup.casey.id])
        try cloud.upload(from: device)
        #expect(Set(try device.tracker.pendingChanges().map(\.recordName)).isSubset(of: waiting))
        #expect(try ClaimFollowUp(tracker: device.tracker).rewrite(arrived: try cloud.records.values.map(RecordMapper.payload(from:))) == 0)
    }

    @Test func aLateRecordNamingBothPeopleIsLeftAndNoted() throws {
        let setup = try setup()
        let device = setup.populated.device
        let services = device.services
        defer { ClaimedPlaceholders().forget(setup.hana.id.rawValue) }
        try services.groups.addMember(setup.casey.id, to: setup.populated.group.id)
        let both = Expense(
            groupID: setup.populated.group.id, title: "Both", total: usdAmount(1000),
            date: device.clock.start, paidBy: setup.populated.me.id,
            split: .equal(participants: [setup.hana.id, setup.casey.id])
        )
        try services.expenses.add(both)
        let notes = device.services.conflictNotes
        defer { notes.dismiss(both.id) }
        let arriving = try arrivingLater(setup, type: .expense, id: both.id.rawValue)
        try PlaceholderClaimer(tracker: device.tracker).claim(placeholder: setup.hana.id, by: setup.casey.id)
        try FakeCloud().upload(from: device)
        let waiting = Set(try device.tracker.pendingChanges().map(\.recordName))

        try device.adapter.applyFetched(modifications: [arriving], deletions: [])

        let stored = try #require(try services.expenses.expense(id: both.id))
        #expect(stored.split.participants == [setup.hana.id, setup.casey.id])
        #expect(Set(try device.tracker.pendingChanges().map(\.recordName)) == waiting)
        #expect(notes.note(for: both.id)?.kind == .claimBlocked)
        let model = ExpenseDetailModel(expenseID: both.id, services: services)
        #expect(model.conflictText == MergeError.sharedRecord(1).message)
    }

    @Test func claimsFollowAPlaceholderMergedOnwardAndStopAtALoop() {
        let first = UUID(), second = UUID(), third = UUID()
        #expect(ClaimedPlaceholders.resolve(first, in: [first: second, second: third]) == third)
        #expect(ClaimedPlaceholders.resolve(first, in: [first: second, second: first]) == nil)
        #expect(ClaimedPlaceholders.resolve(third, in: [first: second]) == nil)
    }
}

@MainActor
@Suite("Participants")
struct ParticipantImporterTests {
    private func snapshot(_ name: String, display: String?, hints: [String] = [], joined: Bool = true, current: Bool = false) -> ParticipantSnapshot {
        ParticipantSnapshot(userRecordName: name, displayName: display, contactHints: hints, isCurrentUser: current, hasJoined: joined)
    }

    @Test func joinedParticipantsBecomePeopleWithADerivedID() throws {
        let populated = try PopulatedDevice()
        let importer = ParticipantImporter(services: populated.device.services)
        try importer.importPeople(
            from: [snapshot("_casey", display: "Casey Lee"), snapshot("_pending", display: "Nope", joined: false)],
            myUserRecordName: "_me"
        )
        let id = CloudIdentity.personID(forUserRecordName: "_casey")
        let person = try #require(try populated.device.services.people.person(id: id))
        #expect(person.name == "Casey Lee")
        #expect(person.claimedByCloudUserID == "_casey")
        #expect(try populated.device.services.people.person(id: CloudIdentity.personID(forUserRecordName: "_pending")) == nil)
    }

    /// A friend this phone knew by id alone, such as one added from their invite. Once the share has
    /// them, their record names their iCloud user here, so nobody else can write picks in their name.
    @Test func someoneTheShareHasIsKnownByTheirICloudUserFromThenOn() throws {
        let populated = try PopulatedDevice()
        let people = populated.device.services.people
        let casey = Person(id: CloudIdentity.personID(forUserRecordName: "_casey"), name: "Casey", kind: .friend)
        let waiting = Person(id: CloudIdentity.personID(forUserRecordName: "_pending"), name: "Pat", kind: .friend)
        for friend in [casey, waiting] {
            try people.add(friend)
            try populated.device.services.groups.addMember(friend.id, to: populated.group.id)
        }
        try FakeCloud().upload(from: populated.device)
        let unsent = Set(try populated.device.tracker.pendingChanges())
        let me = try #require(try people.me())

        try ParticipantImporter(services: populated.device.services).importPeople(
            from: [
                snapshot("_casey", display: "Casey Lee"), snapshot("_pending", display: "Pat", joined: false),
                snapshot("_me", display: "Me", current: true)
            ],
            myUserRecordName: "_me"
        )

        let stored = try #require(try people.person(id: casey.id))
        #expect(stored.claimedByCloudUserID == "_casey")
        // the name and kind this phone had are kept
        #expect(stored.name == "Casey")
        #expect(stored.kind == .friend)
        // someone who has not accepted is not named, and neither are you
        #expect(try people.person(id: waiting.id)?.claimedByCloudUserID == nil)
        #expect(try people.me() == me)
        // it stays on this phone: nothing is sent for it
        #expect(try Set(populated.device.tracker.pendingChanges()) == unsent)
        // and a share that has them now speaks for them by that user
        let owned = GroupShareState.shared(accepted: AcceptedParticipants(["_me", "_casey"]), isOwner: true)
        #expect(MemberStatus.of(stored, share: owned) == .joined)
        #expect(MemberStatus.unknown.picksOnlyInApp(stored))
    }

    @Test func importingTwiceDoesNotDuplicateAndSkipsYou() throws {
        let populated = try PopulatedDevice()
        let importer = ParticipantImporter(services: populated.device.services)
        let before = try populated.device.services.people.allPeople().count
        let list = [snapshot("_casey", display: "Casey"), snapshot("_me", display: "Me", current: true)]
        try importer.importPeople(from: list, myUserRecordName: "_me")
        try importer.importPeople(from: list, myUserRecordName: "_me")
        #expect(try populated.device.services.people.allPeople().count == before + 1)
    }

    @Test func nameFallsBackWhenTheParticipantIsNotDiscoverable() throws {
        let populated = try PopulatedDevice()
        try ParticipantImporter(services: populated.device.services)
            .importPeople(from: [snapshot("_quiet", display: nil)], myUserRecordName: "_me")
        let person = try populated.device.services.people.person(id: CloudIdentity.personID(forUserRecordName: "_quiet"))
        #expect(person?.name == "Friend")
    }

    @Test func youAreAddedToTheGroupOnlyOnce() throws {
        let populated = try PopulatedDevice()
        let importer = ParticipantImporter(services: populated.device.services)
        let mine = CloudIdentity.personID(forUserRecordName: "_me")
        try populated.device.services.people.add(Person(id: mine, name: "Me again", createdAt: populated.device.clock.start))
        try importer.ensureMembership(ofMe: "_me", inZone: populated.zone)
        try importer.ensureMembership(ofMe: "_me", inZone: populated.zone)
        let group = try #require(try populated.device.services.groups.group(id: populated.group.id))
        #expect(group.memberIDs.filter { $0 == mine }.count == 1)
    }

    @Test func zonesThatAreNotGroupsAreIgnored() throws {
        let populated = try PopulatedDevice()
        try ParticipantImporter(services: populated.device.services).ensureMembership(ofMe: "_me", inZone: "not-a-uuid")
        try ParticipantImporter(services: populated.device.services).ensureMembership(ofMe: "_me", inZone: UUID().uuidString)
    }
}
