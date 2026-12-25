import CloudKit
import Foundation
import SpltCore
import SwiftData
import Testing
@testable import Splt

/// Someone added by name is taken over by whoever joins as them. Three phones on three iCloud accounts:
/// Alice shared the trip and added Sam by name, and Ben and Casey joined with her link.
@MainActor
@Suite("A name someone joined as")
struct NameTakenOverTests {
    @MainActor
    private struct Trip {
        let cloud = SharedCloud(owner: "_alice")
        let alice: Phone
        let ben: Phone
        let casey: Phone
        let group: SplitGroup
        let sam: Person
        /// Sam paid, and Alice and Sam share it.
        let dinner: Expense

        var phones: [Phone] { [alice, ben, casey] }
        var zone: String { group.id.description }

        init() throws {
            alice = try Phone(user: "_alice", start: 1_750_000_000)
            ben = try Phone(user: "_ben", start: 1_750_001_000)
            casey = try Phone(user: "_casey", start: 1_750_002_000)
            for phone in [alice, ben, casey] { cloud.attach(phone) }
            let me = try alice.makeProfile(name: "Alice")
            sam = Person(name: "Sam", kind: .placeholder, avatarSeed: 3, createdAt: alice.device.clock.start)
            try alice.services.people.add(sam)
            // Made at Alice's clock, as Sam and the dinner are. With today's date the group would be ahead of
            // every phone's clock, and each change to it would be stamped two milliseconds after the last
            // whichever phone made it: two phones changing the same version would tie, and the ids decide a tie.
            group = SplitGroup(
                name: "Lisbon Trip", currencyCode: "USD", memberIDs: [me.id, sam.id], createdAt: alice.device.clock.start
            )
            try alice.services.groups.create(group)
            dinner = Expense(
                groupID: group.id, title: "Dinner", total: usdAmount(3000), date: alice.device.clock.start,
                paidBy: sam.id, split: .equal(participants: [me.id, sam.id])
            )
            try alice.services.expenses.add(dinner)
            try cloud.send(from: alice)
        }

        /// Opens Alice's link on a phone: her groups arrive and the person joining is added to them.
        func join(_ phone: Phone, name: String, groups: [GroupID]? = nil) throws {
            phone.sees = Set((groups ?? [group.id]).map(\.description))
            // Alice's phone knows which of her groups other people are in
            let shared = phone.sees ?? []
            alice.device.adapter.updateMetadata { $0.ownedShares = ($0.ownedShares ?? []).union(shared) }
            try cloud.fetch(to: phone)
            let me = try phone.makeProfile(name: name)
            for group in groups ?? [group.id] {
                try phone.services.groups.addMember(me.id, to: group)
            }
            try cloud.send(from: phone)
        }

        /// "Which One Are You?", answered with Sam.
        func joinAsSam(on phone: Phone) throws {
            try LivePlaceholderMerger(services: phone.services).merge(sam.id, into: phone.me)
        }

        func payers(on phone: Phone) throws -> Set<PersonID> {
            Set(try #require(try phone.services.expenses.expense(id: dinner.id)).payers.keys)
        }

        func members(on phone: Phone) throws -> Set<PersonID> {
            Set(try #require(try phone.services.groups.group(id: group.id)).memberIDs)
        }

        func hasNothingToSend(_ phone: Phone) throws -> Bool {
            try phone.device.adapter.collectOutgoing().isEmpty
        }
    }

    // MARK: The old name

    @Test func theOldNameGoesFromEveryPhoneOnceSomeoneJoinedAsIt() throws {
        let trip = try Trip()
        try trip.join(trip.ben, name: "Ben")
        try trip.join(trip.casey, name: "Casey")
        try trip.cloud.fetch(to: trip.alice)
        #expect(try trip.casey.services.people.person(id: trip.sam.id) != nil)

        try trip.joinAsSam(on: trip.ben)
        try trip.cloud.settle(trip.phones)

        for phone in trip.phones {
            // the name is nobody's friend any more, so it cannot be invited or picked again
            #expect(try phone.services.people.person(id: trip.sam.id) == nil, "\(phone.user) still has Sam")
            #expect(try !phone.services.people.friends().contains { $0.id == trip.sam.id })
            #expect(try trip.payers(on: phone) == [trip.ben.me])
            #expect(try trip.members(on: phone) == [trip.alice.me, trip.ben.me, trip.casey.me])
            #expect(try trip.hasNothingToSend(phone))
        }
        // the group's copy of the name says who joined as it, for a phone that has yet to hear
        #expect(trip.cloud.fields(zone: trip.zone, name: trip.sam.id.description)?.string("claimedByCloudUserID") == "_ben")
    }

    @Test func aCopyOfTheNameArrivingAgainDoesNotBringItBack() throws {
        let trip = try Trip()
        try trip.join(trip.ben, name: "Ben")
        try trip.joinAsSam(on: trip.ben)
        try trip.cloud.settle(trip.phones)

        for phone in trip.phones {
            try trip.cloud.reread(to: phone)
            #expect(try phone.services.people.person(id: trip.sam.id) == nil, "\(phone.user) has Sam again")
            #expect(try trip.hasNothingToSend(phone))
        }
    }

    @Test func aNameMergedByWhoeverSharedTheGroupGoesFromTheOtherPhonesToo() throws {
        let trip = try Trip()
        try trip.join(trip.ben, name: "Ben")
        try trip.join(trip.casey, name: "Casey")
        try trip.cloud.fetch(to: trip.alice)

        // Alice merges Sam into Ben on her own phone. The others are in the group, so its copy of Sam stays
        // and says who Sam is now: a copy that is deleted would look like a friend Alice deleted.
        try LivePlaceholderMerger(services: trip.alice.services).merge(trip.sam.id, into: trip.ben.me)
        try trip.cloud.settle(trip.phones)

        #expect(trip.cloud.fields(zone: trip.zone, name: trip.sam.id.description)?.string("claimedByCloudUserID") == "_ben")
        for phone in trip.phones {
            #expect(try phone.services.people.person(id: trip.sam.id) == nil, "\(phone.user) still has Sam")
            #expect(try trip.payers(on: phone) == [trip.ben.me])
        }
    }

    @Test func someoneStillInAGroupIsKeptWhenTheirCopyIsDeletedInASharedOne() throws {
        let trip = try Trip()
        try trip.join(trip.casey, name: "Casey")
        // a member deletes Sam's copy from Alice's group, while the group still lists Sam
        let zone = CKRecordZone.ID(zoneName: trip.zone, ownerName: "_alice")
        let copy = CKRecord.ID(recordName: trip.sam.id.description, zoneID: zone)
        try trip.casey.device.adapter.applyFetched(modifications: [], deletions: [(copy, "Person")])
        #expect(try trip.casey.services.people.person(id: trip.sam.id) != nil)
    }

    // MARK: One name, two people

    /// A second group of Alice's that Sam is in as well, where Sam paid the rent.
    private func addFlat(to trip: Trip) throws -> (group: SplitGroup, rent: Expense) {
        let flat = SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [trip.alice.me, trip.sam.id])
        try trip.alice.services.groups.create(flat)
        let rent = Expense(
            groupID: flat.id, title: "Rent", total: usdAmount(90_000), date: trip.alice.device.clock.start,
            paidBy: trip.sam.id, split: .equal(participants: [trip.alice.me, trip.sam.id])
        )
        try trip.alice.services.expenses.add(rent)
        try trip.cloud.send(from: trip.alice)
        return (flat, rent)
    }

    private func payers(of expense: Expense, on phone: Phone) throws -> Set<PersonID> {
        Set(try #require(try phone.services.expenses.expense(id: expense.id)).payers.keys)
    }

    /// Who joined as Sam, as iCloud's copy of the name in one group says.
    private func mark(_ trip: Trip, in group: GroupID) -> String? {
        trip.cloud.fields(zone: group.description, name: trip.sam.id.description)?.string("claimedByCloudUserID")
    }

    @Test func aNameTakenInOneGroupIsStillFreeInAnother() throws {
        let trip = try Trip()
        let (flat, rent) = try addFlat(to: trip)
        // Casey joined both groups, and Ben only the trip
        try trip.join(trip.ben, name: "Ben")
        try trip.join(trip.casey, name: "Casey", groups: [trip.group.id, flat.id])
        try trip.joinAsSam(on: trip.ben)
        try trip.cloud.settle(trip.phones)

        // in the trip the name is Ben's, so nobody else is offered it there or can take it from the screen
        let casey = trip.casey.services
        let sam = try #require(try casey.people.person(id: trip.sam.id))
        #expect(!casey.canBeTakenOver(sam, in: trip.group.id, by: try casey.people.me()))
        #expect(JoinGroupModel(claim: JoinClaim(group: trip.group.id, person: trip.sam.id), services: casey).isEmpty)
        let inTheTrip = JoinGroupModel(claim: JoinClaim(group: trip.group.id, person: nil), services: casey)
        inTheTrip.join(as: sam)
        #expect(!inTheTrip.didJoin)
        #expect(inTheTrip.errorMessage == "Someone has already joined as Sam. You're in the group under your own name.")
        // in the flat, which Ben is not in, Sam is still a name nobody has joined as
        #expect(sam.claimedByCloudUserID == nil)
        #expect(JoinGroupModel(claim: JoinClaim(group: flat.id, person: trip.sam.id), services: casey).invited?.id == sam.id)

        try trip.joinAsSam(on: trip.casey)
        try trip.cloud.settle(trip.phones)

        // each has what was Sam's in the group they took it in, and nothing in the other changed
        for phone in trip.phones {
            #expect(try trip.payers(on: phone) == [trip.ben.me], "on \(phone.user)")
            #expect(try phone.services.people.person(id: trip.sam.id) == nil, "\(phone.user) still has Sam")
            #expect(try trip.hasNothingToSend(phone))
        }
        for phone in [trip.alice, trip.casey] {
            #expect(try payers(of: rent, on: phone) == [trip.casey.me], "on \(phone.user)")
        }
        #expect(mark(trip, in: trip.group.id) == "_ben")
        #expect(mark(trip, in: flat.id) == "_casey")
        for phone in [trip.ben, trip.casey] {
            #expect(phone.services.claimedPlaceholders.person(for: trip.sam.id.rawValue) == phone.me.rawValue)
            #expect(phone.services.claimedPlaceholders.unconfirmed(for: trip.sam.id.rawValue) == nil)
        }
    }

    @Test func aNameTakenInEveryGroupItIsInCannotBeTakenByAnother() throws {
        let trip = try Trip()
        try trip.join(trip.ben, name: "Ben")
        try trip.join(trip.casey, name: "Casey")
        // the dinner still names Sam on Casey's phone, as when Ben's edits have yet to arrive
        try trip.joinAsSam(on: trip.ben)
        let zone = CKRecordZone.ID(zoneName: trip.zone, ownerName: "_alice")
        var copy = try #require(try trip.casey.device.tracker.payload(recordType: .person, recordName: trip.sam.id.description))
        copy.fields.set("claimedByCloudUserID", "_ben")
        copy.modifiedAt = trip.ben.device.clock.now()
        copy.systemFields = nil
        try trip.casey.device.adapter.applyFetched(modifications: [RecordMapper.record(for: copy, in: zone)], deletions: [])

        #expect(try trip.casey.services.people.person(id: trip.sam.id)?.claimedByCloudUserID == "_ben")
        #expect(JoinGroupModel(claim: JoinClaim(group: trip.group.id, person: nil), services: trip.casey.services).isEmpty)
        #expect(throws: MergeError.notAPlaceholder) {
            try LivePlaceholderMerger(services: trip.casey.services).merge(trip.sam.id, into: trip.casey.me)
        }
        #expect(try trip.payers(on: trip.casey) == [trip.sam.id])
        #expect(trip.casey.services.claimedPlaceholders.person(for: trip.sam.id.rawValue) == nil)
    }

    @Test func aNameTakenInOneGroupIsNotMarkedInTheOthers() throws {
        let trip = try Trip()
        let (flat, rent) = try addFlat(to: trip)
        try trip.join(trip.ben, name: "Ben")
        try trip.joinAsSam(on: trip.ben)
        try trip.cloud.settle([trip.alice, trip.ben])
        // Ben is not in the flat, so nothing he does reaches it
        #expect(mark(trip, in: trip.group.id) == "_ben")
        #expect(mark(trip, in: flat.id) == nil)
        #expect(try payers(of: rent, on: trip.alice) == [trip.sam.id])

        // Casey gets the flat's records only, as someone who joined that group alone would
        let late = try Phone(user: "_casey", start: 1_750_009_000)
        trip.cloud.attach(late)
        late.sees = [flat.id.description]
        try trip.cloud.fetch(to: late)
        try late.makeProfile(name: "Casey")
        try late.services.groups.addMember(late.me, to: flat.id)
        #expect(try late.services.people.person(id: trip.sam.id)?.claimedByCloudUserID == nil)
        #expect(JoinGroupModel(claim: JoinClaim(group: flat.id, person: nil), services: late.services).others.map(\.id) == [trip.sam.id])
    }

    /// Anyone in a group can write its copy of a name, and say anything in it. What Casey writes in the trip
    /// must not reach the flat, which she is not in, through the phone of someone who is in both.
    @Test(arguments: [false, true])
    func whatAMemberWritesOnANameInOneGroupNeverReachesAnother(saysItIsAPerson: Bool) throws {
        let trip = try Trip()
        let (flat, rent) = try addFlat(to: trip)
        try trip.join(trip.casey, name: "Casey")
        try trip.cloud.fetch(to: trip.alice)

        let tracker = trip.casey.device.tracker
        let forged = try #require(try PersonRecord.find(recordName: trip.sam.id.description, in: tracker.context))
        forged.claimedByCloudUserID = "_casey"
        if saysItIsAPerson { forged.kindRaw = PersonKind.friend.rawValue }
        tracker.recordEdit(forged)
        try tracker.save()
        try trip.cloud.send(from: trip.casey)
        #expect(mark(trip, in: trip.group.id) == "_casey")
        try trip.cloud.fetch(to: trip.alice)

        // Alice changes Sam afterwards, which sends her copy to both groups
        let alice = trip.alice.services
        var sam = try #require(try alice.people.person(id: trip.sam.id))
        #expect(sam.isWithoutTheApp)
        sam.name = "Sammy"
        try alice.people.update(sam)
        try trip.cloud.settle([trip.alice, trip.casey])

        let inTheFlat = try #require(trip.cloud.fields(zone: flat.id.description, name: trip.sam.id.description))
        #expect(inTheFlat.string("name") == "Sammy")
        #expect(inTheFlat.string("claimedByCloudUserID") == nil)
        #expect(inTheFlat.string("kind") == PersonKind.placeholder.rawValue)
        // the word she got in first stands in the trip, as it did before
        #expect(mark(trip, in: trip.group.id) == "_casey")
        // and the person Sam really is can still take the name in the flat
        #expect(alice.canBeTakenOver(sam, in: flat.id, by: Person(id: trip.ben.me, name: "Ben")))
        #expect(!alice.canBeTakenOver(sam, in: trip.group.id, by: Person(id: trip.ben.me, name: "Ben")))
        #expect(try payers(of: rent, on: trip.alice) == [trip.sam.id])
    }

    /// Ben takes Sam in both groups, and Casey, who is only in the trip, got there first. That gives her the
    /// name in the trip, and nothing of Ben's in the flat.
    @Test func losingANameInOneGroupGivesNothingBackInAnother() throws {
        let trip = try Trip()
        let (flat, rent) = try addFlat(to: trip)
        try trip.join(trip.ben, name: "Ben", groups: [trip.group.id, flat.id])
        try trip.join(trip.casey, name: "Casey")
        try trip.cloud.settle(trip.phones)

        try trip.joinAsSam(on: trip.casey)
        try trip.joinAsSam(on: trip.ben)
        #expect(try trip.payers(on: trip.ben) == [trip.ben.me])
        #expect(try payers(of: rent, on: trip.ben) == [trip.ben.me])
        try trip.cloud.send(from: trip.casey)
        try trip.cloud.settle([trip.ben, trip.casey, trip.alice])

        for phone in trip.phones {
            #expect(try trip.payers(on: phone) == [trip.casey.me], "on \(phone.user)")
            #expect(try trip.members(on: phone) == [trip.alice.me, trip.ben.me, trip.casey.me], "on \(phone.user)")
            #expect(try trip.hasNothingToSend(phone))
        }
        for phone in [trip.alice, trip.ben] {
            #expect(try payers(of: rent, on: phone) == [trip.ben.me], "on \(phone.user)")
            #expect(try #require(try phone.services.groups.group(id: flat.id)).memberIDs.contains(trip.ben.me))
        }
        #expect(mark(trip, in: trip.group.id) == "_casey")
        #expect(mark(trip, in: flat.id) == "_ben")
        // Ben's phone still answers for the name in the flat, and has nothing left to give back
        let claims = trip.ben.services.claimedPlaceholders
        #expect(claims.person(for: trip.sam.id.rawValue) == trip.ben.me.rawValue)
        #expect(claims.unconfirmed(for: trip.sam.id.rawValue) == nil)

        // so what still names Sam later is his in the flat, and Casey's to move in the trip
        for (group, name) in [(trip.group.id, "Tram"), (flat.id, "Lamp")] {
            try trip.alice.services.expenses.add(Expense(
                groupID: group, title: name, total: usdAmount(1000), date: trip.alice.device.clock.start,
                paidBy: trip.sam.id, split: .equal(participants: [trip.alice.me, trip.sam.id])
            ))
        }
        try trip.cloud.settle(trip.phones)
        let tram = try #require(try trip.ben.services.expenses.expenses(in: trip.group.id).first { $0.title == "Tram" })
        let lamp = try #require(try trip.ben.services.expenses.expenses(in: flat.id).first { $0.title == "Lamp" })
        #expect(Set(tram.payers.keys) == [trip.casey.me])
        #expect(Set(lamp.payers.keys) == [trip.ben.me])
    }

    @Test func aNameComesBackWhenItsGroupArrivesAfterIt() throws {
        let trip = try Trip()
        let (flat, _) = try addFlat(to: trip)
        try trip.join(trip.ben, name: "Ben")
        try trip.joinAsSam(on: trip.ben)
        try trip.cloud.settle([trip.alice, trip.ben])

        // a new phone of Alice's gets the trip first: nothing there names Sam any more
        let second = try Phone(user: "_alice", start: 1_750_009_000)
        trip.cloud.attach(second)
        try trip.cloud.fetch(to: second, zones: [trip.zone])
        #expect(try second.services.people.person(id: trip.sam.id) == nil)
        // then the flat, which still lists Sam, and where nobody has joined as Sam
        try trip.cloud.fetch(to: second, zones: [flat.id.description])
        let sam = try #require(try second.services.people.person(id: trip.sam.id))
        #expect(sam.claimedByCloudUserID == nil)
        #expect(!second.services.canBeTakenOver(sam, in: trip.group.id, by: nil))
        #expect(try trip.hasNothingToSend(second))
    }

    @Test func aNameWithABalanceStaysUntilWhoeverTookItMovesTheBalance() throws {
        let trip = try Trip()
        try trip.join(trip.ben, name: "Ben")
        try trip.join(trip.casey, name: "Casey")
        try trip.cloud.settle(trip.phones)
        // Casey adds an expense for Sam while her phone has not heard that Ben joined as Sam
        let taxi = Expense(
            groupID: trip.group.id, title: "Taxi", total: usdAmount(2000), date: trip.casey.device.clock.start,
            paidBy: trip.casey.me, split: .equal(participants: [trip.casey.me, trip.sam.id])
        )
        try trip.casey.services.expenses.add(taxi)
        try trip.joinAsSam(on: trip.ben)
        try trip.cloud.send(from: trip.ben)

        // Alice hears of both: the taxi still names Sam, so Sam stays a person with a share on her phone
        try trip.cloud.send(from: trip.casey)
        try trip.cloud.fetch(to: trip.alice)
        #expect(try trip.alice.services.people.person(id: trip.sam.id) != nil)

        // Ben's phone moves the taxi over when it arrives, and then the name goes everywhere
        try trip.cloud.settle(trip.phones)
        for phone in trip.phones {
            #expect(try phone.services.people.person(id: trip.sam.id) == nil, "\(phone.user) still has Sam")
            let split = try #require(try phone.services.expenses.expense(id: taxi.id)).split.participants
            #expect(split == [trip.casey.me, trip.ben.me], "on \(phone.user)")
        }
    }

    @Test func aNameThatWentComesBackWhenARecordNamesIt() throws {
        let trip = try Trip()
        try trip.join(trip.ben, name: "Ben")
        try trip.join(trip.casey, name: "Casey")
        try trip.cloud.settle(trip.phones)
        // Casey adds a taxi Sam paid for while her phone has not heard that Ben joined as Sam
        let taxi = Expense(
            groupID: trip.group.id, title: "Taxi", total: usdAmount(2000), date: trip.casey.device.clock.start,
            paidBy: trip.sam.id, split: .equal(participants: [trip.casey.me, trip.sam.id])
        )
        try trip.casey.services.expenses.add(taxi)
        try trip.joinAsSam(on: trip.ben)
        try trip.cloud.send(from: trip.ben)

        // Alice hears of Ben first, and Sam goes from her phone: no group lists Sam and nothing names Sam
        try trip.cloud.fetch(to: trip.alice)
        #expect(try trip.alice.services.people.person(id: trip.sam.id) == nil)

        // then the taxi arrives. Sam paid it, so Sam is a person on her phone again and not nobody.
        try trip.cloud.send(from: trip.casey)
        try trip.cloud.fetch(to: trip.alice)
        #expect(try trip.alice.services.people.person(id: trip.sam.id)?.name == "Sam")
        #expect(try trip.hasNothingToSend(trip.alice))

        // Ben's phone moves the taxi over when it arrives, and then the name goes again, everywhere
        try trip.cloud.settle(trip.phones)
        for phone in trip.phones {
            #expect(try phone.services.people.person(id: trip.sam.id) == nil, "\(phone.user) still has Sam")
            #expect(try payers(of: taxi, on: phone) == [trip.ben.me], "on \(phone.user)")
        }
    }

    /// Who joined as a name in a group is remembered after the group has gone from a phone. That is no reason
    /// to let the name go later, when it is still a name of its own in another group.
    @Test func whatAGroupThatHasGoneSaidIsNoReasonToLetANameGo() throws {
        let trip = try Trip()
        // Sam is in a second group too, with nothing added for Sam there
        let flat = SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [trip.alice.me, trip.sam.id])
        try trip.alice.services.groups.create(flat)
        try trip.cloud.send(from: trip.alice)
        try trip.join(trip.casey, name: "Casey", groups: [trip.group.id, flat.id])
        try trip.join(trip.ben, name: "Ben")
        try trip.cloud.settle(trip.phones)

        // Ben joins as Sam in the trip. In the flat Sam is still who Alice said.
        try trip.joinAsSam(on: trip.ben)
        try trip.cloud.settle(trip.phones)
        let casey = trip.casey
        #expect(casey.services.claimedPlaceholders.joined(as: trip.sam.id.description) == [trip.zone: "_ben"])
        #expect(try casey.services.people.person(id: trip.sam.id) != nil)

        // the trip goes from Casey's phone
        try casey.device.adapter.zoneDeleted(CKRecordZone.ID(zoneName: trip.zone, ownerName: "_alice"), reason: .deleted)
        casey.sees = [flat.id.description]
        try trip.cloud.settle([trip.alice, casey])
        #expect(try casey.services.people.person(id: trip.sam.id) != nil)

        // Later Alice takes Sam out of the flat. Nobody ever joined as Sam there, so on Casey's phone Sam
        // stays a friend, like anyone who is taken out of a group.
        try trip.alice.services.groups.removeMember(trip.sam.id, from: flat.id)
        try trip.cloud.settle([trip.alice, casey])
        #expect(try casey.services.groups.group(id: flat.id)?.memberIDs.contains(trip.sam.id) == false)
        #expect(try casey.services.people.person(id: trip.sam.id)?.name == "Sam")
        #expect(try trip.hasNothingToSend(casey))
    }

    /// The same user joined as Sam in a group that has since gone, and someone else did in the trip. The
    /// group that has gone is no way to take Sam: nothing is left there to move, and in the trip Sam is Casey.
    @Test func aNameCannotBeTakenOnTheWordOfAGroupThatHasGone() throws {
        let trip = try Trip()
        let alice = trip.alice
        let claims = alice.services.claimedPlaceholders
        claims.noteJoined("_alice", as: trip.sam.id.description, in: GroupID().description)
        claims.noteJoined("_casey", as: trip.sam.id.description, in: trip.zone)
        let tracker = alice.device.tracker
        let sam = try #require(try PersonRecord.find(recordName: trip.sam.id.description, in: tracker.context))
        sam.claimedByCloudUserID = "_casey"
        try tracker.save()

        #expect(throws: MergeError.notAPlaceholder) {
            try LivePlaceholderMerger(services: alice.services).merge(trip.sam.id, into: alice.me)
        }
        #expect(try alice.services.people.person(id: trip.sam.id) != nil)
        #expect(try trip.payers(on: alice) == [trip.sam.id])
        #expect(claims.person(for: trip.sam.id.rawValue) == nil)
    }

    /// Both tap "Join as Sam" before either phone has heard of the other. Whichever reaches iCloud first
    /// keeps the name, and the other gives back what it moved.
    @Test(arguments: [true, false])
    func whenTwoPeopleTakeTheSameNameAtOnceTheFirstToReachICloudKeepsIt(benIsFirst: Bool) throws {
        let trip = try Trip()
        try trip.join(trip.ben, name: "Ben")
        try trip.join(trip.casey, name: "Casey")
        try trip.cloud.settle(trip.phones)
        let (first, second) = benIsFirst ? (trip.ben, trip.casey) : (trip.casey, trip.ben)

        try trip.joinAsSam(on: trip.ben)
        try trip.joinAsSam(on: trip.casey)
        #expect(try trip.payers(on: trip.ben) == [trip.ben.me])
        #expect(try trip.payers(on: trip.casey) == [trip.casey.me])

        try trip.cloud.send(from: first)
        try trip.cloud.send(from: second)
        try trip.cloud.settle(trip.phones)

        for phone in trip.phones {
            #expect(try trip.payers(on: phone) == [first.me], "on \(phone.user)")
            // nobody lost their place in the group over it
            #expect(try trip.members(on: phone) == [trip.alice.me, trip.ben.me, trip.casey.me], "on \(phone.user)")
            #expect(try phone.services.people.person(id: trip.sam.id) == nil, "\(phone.user) still has Sam")
            #expect(try trip.hasNothingToSend(phone))
        }
        #expect(trip.cloud.fields(zone: trip.zone, name: trip.sam.id.description)?.string("claimedByCloudUserID") == first.user)
        // only the phone that kept the name goes on moving late records over
        #expect(first.services.claimedPlaceholders.person(for: trip.sam.id.rawValue) == first.me.rawValue)
        #expect(second.services.claimedPlaceholders.person(for: trip.sam.id.rawValue) == nil)
        #expect(second.services.claimedPlaceholders.unconfirmed(for: trip.sam.id.rawValue) == nil)
        #expect(first.services.claimedPlaceholders.unconfirmed(for: trip.sam.id.rawValue) == nil)
    }

    @Test func aMergeThatLosesTheNameStillGivesBackWhenItsCopyWasDeletedInAnotherGroup() throws {
        let trip = try Trip()
        // only Alice is in the flat, so Sam's copy there is hers to delete
        let (_, rent) = try addFlat(to: trip)
        try trip.join(trip.ben, name: "Ben")
        try trip.join(trip.casey, name: "Casey")
        try trip.cloud.settle(trip.phones)
        // Alice adds a taxi Sam paid for, which Casey's phone has not seen, and merges Sam into Ben
        let taxi = Expense(
            groupID: trip.group.id, title: "Taxi", total: usdAmount(2000), date: trip.alice.device.clock.start,
            paidBy: trip.sam.id, split: .equal(participants: [trip.alice.me, trip.sam.id])
        )
        try trip.alice.services.expenses.add(taxi)
        try trip.cloud.send(from: trip.alice)
        try LivePlaceholderMerger(services: trip.alice.services).merge(trip.sam.id, into: trip.ben.me)
        // Casey joins as Sam at the same moment, and her phone reaches iCloud first
        try trip.joinAsSam(on: trip.casey)
        try trip.cloud.send(from: trip.casey)

        // In one send, iCloud deletes Sam's copy in the flat for Alice and refuses hers in the trip. The
        // delete going through must not settle the claim before the refusal is looked at.
        try trip.cloud.send(from: trip.alice)
        try trip.cloud.settle(trip.phones)

        for phone in trip.phones {
            #expect(try trip.payers(on: phone) == [trip.casey.me], "the dinner on \(phone.user)")
            #expect(try payers(of: taxi, on: phone) == [trip.casey.me], "the taxi on \(phone.user)")
            #expect(try phone.services.people.person(id: trip.sam.id) == nil, "\(phone.user) still has Sam")
            #expect(try trip.hasNothingToSend(phone))
        }
        // in the flat nobody else joined as Sam, so there Sam is who Alice said
        #expect(try payers(of: rent, on: trip.alice) == [trip.ben.me])
        #expect(mark(trip, in: trip.group.id) == "_casey")
        #expect(trip.alice.services.claimedPlaceholders.unconfirmed(for: trip.sam.id.rawValue) == nil)
    }

    @Test func whoeverLosesANameIsNotCalledByIt() throws {
        let trip = try Trip()
        // neither has ever given a name, so each is to be called by the one they join as
        try trip.join(trip.ben, name: "You")
        try trip.join(trip.casey, name: "You")
        try trip.cloud.settle(trip.phones)
        let bens = AccountProfile(defaults: isolatedDefaults(), deviceName: "iPhone")
        let caseys = AccountProfile(defaults: isolatedDefaults(), deviceName: "iPhone")

        for (phone, profile) in [(trip.ben, bens), (trip.casey, caseys)] {
            let sam = try #require(try phone.services.people.person(id: trip.sam.id))
            let model = JoinGroupModel(
                claim: JoinClaim(group: trip.group.id, person: trip.sam.id), services: phone.services, profile: profile
            )
            model.join(as: sam)
            #expect(model.didJoin)
            // the name waits for iCloud's word, and nobody is asked what they are called meanwhile
            #expect(try phone.services.people.me()?.name == "You")
            #expect(phone.services.claimedPlaceholders.hasNameWanted)
            #expect(!NameQuestion.isNeeded(services: phone.services, profile: profile))
        }
        try trip.cloud.send(from: trip.ben)
        try trip.cloud.send(from: trip.casey)
        try trip.cloud.settle(trip.phones)

        // Ben got the name, and is the one Sam everybody knows
        #expect(try trip.ben.services.people.me()?.name == "Sam")
        for phone in [trip.alice, trip.casey] {
            #expect(try phone.services.people.person(id: trip.ben.me)?.name == "Sam", "on \(phone.user)")
        }
        // Casey did not, and was never sent anywhere as Sam. She is asked what she is called, like anyone.
        #expect(try trip.casey.services.people.me()?.name == "You")
        for phone in [trip.alice, trip.ben] {
            #expect(try phone.services.people.person(id: trip.casey.me)?.name != "Sam", "on \(phone.user)")
        }
        #expect(NameQuestion.isNeeded(services: trip.casey.services, profile: caseys))
        for phone in [trip.ben, trip.casey] {
            #expect(!phone.services.claimedPlaceholders.hasNameWanted)
            #expect(try phone.services.people.person(id: trip.sam.id) == nil)
        }
    }

    /// Until the profile on the phone has the name too, it counts as never chosen: they would be asked for a
    /// name before their first invite, and the next name they joined as would replace it.
    @Test func aNameThatIsConfirmedIsTheNameChosenOnThisPhone() throws {
        let trip = try Trip()
        try trip.join(trip.ben, name: "You")
        try trip.cloud.settle([trip.alice, trip.ben])
        let profile = AccountProfile(defaults: isolatedDefaults(), deviceName: "iPhone")
        let services = trip.ben.services
        // as `SyncRuntime` sets the engine up
        trip.ben.device.adapter.onNameTaken = { try? profile.takeInvitedName($0, people: services.people) }

        let sam = try #require(try services.people.person(id: trip.sam.id))
        let model = JoinGroupModel(
            claim: JoinClaim(group: trip.group.id, person: trip.sam.id), services: services, profile: profile
        )
        model.join(as: sam)
        #expect(model.didJoin)
        // nothing is theirs yet: iCloud has not taken this phone's word
        #expect(!profile.hasChosenName)
        #expect(try services.people.me()?.name == "You")

        try trip.cloud.settle([trip.alice, trip.ben])
        #expect(try services.people.me()?.name == "Sam")
        #expect(profile.hasChosenName)
        #expect(profile.displayName == "Sam")
        #expect(!NameQuestion.isNeeded(services: services, profile: profile))
        #expect(try trip.hasNothingToSend(trip.ben))
        // everyone else knows them by it too
        #expect(try trip.alice.services.people.person(id: trip.ben.me)?.name == "Sam")
    }

    @Test func aRenameAtTheSameMomentKeepsWhoJoinedAsTheName() throws {
        let trip = try Trip()
        let (flat, _) = try addFlat(to: trip)
        try trip.join(trip.ben, name: "Ben")
        try trip.cloud.fetch(to: trip.alice)

        try trip.joinAsSam(on: trip.ben)
        try trip.cloud.send(from: trip.ben)
        // Alice renames Sam before her phone hears that Ben joined as Sam, and her edit is the later one
        trip.alice.device.clock.advance(by: 5_000)
        var renamed = trip.sam
        renamed.name = "Sammy"
        try trip.alice.services.people.update(renamed)
        try trip.cloud.settle(trip.phones)

        let sam = try #require(try trip.alice.services.people.person(id: trip.sam.id))
        #expect(sam.name == "Sammy")
        #expect(!trip.alice.services.canBeTakenOver(sam, in: trip.group.id, by: nil))
        #expect(mark(trip, in: trip.group.id) == "_ben")
        // the new name reaches the flat as well, where nobody has joined as Sam
        #expect(sam.claimedByCloudUserID == nil)
        #expect(trip.cloud.fields(zone: flat.id.description, name: trip.sam.id.description)?.string("name") == "Sammy")
        #expect(mark(trip, in: flat.id) == nil)
        #expect(try trip.ben.services.people.person(id: trip.sam.id) == nil)
    }

    // MARK: A friend deleted by hand

    /// Casey deletes Sam from her friends, as the Friends tab does, on a phone that knows Ben joined as Sam.
    private func caseyDeletesSam(_ trip: Trip) throws {
        let tracker = trip.casey.device.tracker
        let record = try #require(try PersonRecord.find(recordName: trip.sam.id.description, in: tracker.context))
        record.claimedByCloudUserID = "_ben"
        tracker.tombstone(record)
        try tracker.save()
    }

    @Test func aFriendYouDeleteIsNeverWrittenToAGroupSomeoneElseShared() throws {
        let trip = try Trip()
        try trip.join(trip.ben, name: "Ben")
        try trip.join(trip.casey, name: "Casey")
        let before = try #require(trip.cloud.fields(zone: trip.zone, name: trip.sam.id.description))
        try caseyDeletesSam(trip)

        // only a name taken over on this phone is saved to Alice's group. A delete sends nothing there.
        let plan = try trip.casey.device.adapter.collectOutgoing()
        #expect(!plan.saves.contains { $0.recordName == trip.sam.id.description })
        #expect(!plan.deletes.contains { $0.recordName == trip.sam.id.description })
        try trip.cloud.send(from: trip.casey)
        #expect(trip.cloud.fields(zone: trip.zone, name: trip.sam.id.description) == before)
        #expect(try trip.hasNothingToSend(trip.casey))
        // and Sam is still there for everyone else
        try trip.cloud.settle([trip.alice, trip.ben])
        #expect(try trip.alice.services.people.person(id: trip.sam.id) != nil)
        #expect(try trip.ben.services.people.person(id: trip.sam.id) != nil)
    }

    @Test func peopleYouDeletedComeBackWhenTheirGroupArrivesAgain() throws {
        let trip = try Trip()
        try trip.join(trip.casey, name: "Casey")
        let before = try #require(trip.cloud.fields(zone: trip.zone, name: trip.sam.id.description))
        // Casey deletes Alice and Sam from her friends, which is later than anything the group says of them
        let tracker = trip.casey.device.tracker
        for id in [trip.alice.me, trip.sam.id] {
            tracker.tombstone(try #require(try PersonRecord.find(recordName: id.description, in: tracker.context)))
        }
        try tracker.save()
        try trip.cloud.send(from: trip.casey)
        #expect(try trip.casey.services.people.person(id: trip.alice.me) == nil)
        #expect(try trip.casey.services.people.person(id: trip.sam.id) == nil)

        // The group is handed to her again, as when she joins it once more. Its copies of the two are older
        // than her deletes, but the group lists them, and its expenses would have nobody's name without them.
        trip.cloud.handOverAnew(to: trip.casey)
        try trip.cloud.fetch(to: trip.casey)

        #expect(try trip.casey.services.people.person(id: trip.alice.me)?.name == "Alice")
        #expect(try trip.casey.services.people.person(id: trip.sam.id)?.name == "Sam")
        #expect(try trip.payers(on: trip.casey) == [trip.sam.id])
        // they are as the group has them, so nothing of Casey's goes over the group's copies
        #expect(try trip.hasNothingToSend(trip.casey))
        #expect(trip.cloud.fields(zone: trip.zone, name: trip.sam.id.description) == before)
    }

    /// Hana was in the trip for a while and then taken off it, so the phones know her and nothing names her.
    private func addHanaForAWhile(to trip: Trip, with phones: [Phone]) throws -> Person {
        let hana = Person(name: "Hana", kind: .placeholder, avatarSeed: 9, createdAt: trip.alice.device.clock.start)
        try trip.alice.services.people.add(hana)
        try trip.alice.services.groups.addMember(hana.id, to: trip.group.id)
        try trip.cloud.settle(phones)
        try trip.alice.services.groups.removeMember(hana.id, from: trip.group.id)
        try trip.cloud.settle(phones)
        return hana
    }

    @Test func aFriendYouDeletedComesBackWhenAnotherPhoneAddsThemToAGroup() throws {
        let trip = try Trip()
        try trip.join(trip.casey, name: "Casey")
        let hana = try addHanaForAWhile(to: trip, with: [trip.alice, trip.casey])
        try trip.casey.services.people.delete(hana.id)
        try trip.cloud.send(from: trip.casey)
        #expect(try trip.casey.services.people.person(id: hana.id) == nil)

        // Alice, whose phone never hears of that, puts Hana back in the trip with an expense
        try trip.alice.services.groups.addMember(hana.id, to: trip.group.id)
        let taxi = Expense(
            groupID: trip.group.id, title: "Taxi", total: usdAmount(2000), date: trip.alice.device.clock.start,
            paidBy: hana.id, split: .equal(participants: [trip.alice.me, hana.id])
        )
        try trip.alice.services.expenses.add(taxi)
        try trip.cloud.settle([trip.alice, trip.casey])

        for phone in [trip.alice, trip.casey] {
            #expect(try phone.services.people.person(id: hana.id)?.name == "Hana", "on \(phone.user)")
            #expect(try trip.hasNothingToSend(phone))
        }
    }

    @Test func deletingAFriendTakesNobodyFromTheOtherPhones() throws {
        let trip = try Trip()
        try trip.join(trip.casey, name: "Casey")
        let hana = try addHanaForAWhile(to: trip, with: [trip.alice, trip.casey])

        // Alice deletes Hana from her friends, which removes the copy in the group she shares
        try trip.alice.services.people.delete(hana.id)
        try trip.cloud.settle([trip.alice, trip.casey])
        #expect(trip.cloud.fields(zone: trip.zone, name: hana.id.description) == nil)
        #expect(try trip.alice.services.people.person(id: hana.id) == nil)

        // Hana on Casey's phone is Casey's own friend, with whatever she typed for her, and stays
        #expect(try trip.casey.services.people.person(id: hana.id)?.name == "Hana")
        #expect(try trip.hasNothingToSend(trip.casey))
    }

    @Test func aNameTakenOverHereStaysGoneOnceItsRecordIsDropped() throws {
        let trip = try Trip()
        try trip.join(trip.ben, name: "Ben")
        try trip.joinAsSam(on: trip.ben)
        try trip.cloud.settle([trip.alice, trip.ben])
        // A month on, Ben's phone drops the deleted record. The group keeps its copy for the other phones.
        let context = trip.ben.device.tracker.context
        try trip.ben.device.adapter.purgeOldTombstones(olderThan: 0)
        #expect(try PersonRecord.find(recordName: trip.sam.id.description, in: context) == nil)

        // that copy read again must not turn up on Ben's phone as a name nobody joined as
        try trip.cloud.reread(to: trip.ben)
        #expect(try PersonRecord.find(recordName: trip.sam.id.description, in: context) == nil)
        #expect(try trip.payers(on: trip.ben) == [trip.ben.me])
        #expect(try trip.hasNothingToSend(trip.ben))
    }

    // MARK: On the phone that takes the name

    @Test func takingANameOverWritesWhoTookIt() throws {
        let trip = try Trip()
        try trip.join(trip.ben, name: "Ben")
        try trip.joinAsSam(on: trip.ben)
        let record = try #require(try PersonRecord.find(recordName: trip.sam.id.description, in: trip.ben.device.tracker.context))
        #expect(record.deletedAt != nil)
        #expect(record.claimedByCloudUserID == "_ben")
        // the group is Alice's, so the name's copy in it is saved with that, not deleted
        let plan = try trip.ben.device.adapter.collectOutgoing()
        #expect(plan.saves.contains { $0.recordName == trip.sam.id.description })
        #expect(!plan.deletes.contains { $0.recordName == trip.sam.id.description })
    }

    @Test func aNameTakenWithoutICloudIsSimplyGone() throws {
        // no iCloud user to write: nothing is kept to give back, and nothing waits for iCloud
        let fixture = try Fixture()
        let claims = ClaimedPlaceholders.inMemory()
        let name = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(name)
        try fixture.services.groups.addMember(name.id, to: fixture.group.id)
        var tracker = fixture.services.makeChangeTracker()
        tracker.claimedPlaceholders = claims
        try PlaceholderClaimer(tracker: tracker).claim(placeholder: name.id, by: fixture.sam.id)
        #expect(claims.person(for: name.id.rawValue) == fixture.sam.id.rawValue)
        #expect(claims.unconfirmed(for: name.id.rawValue) == nil)
        let record = try #require(try PersonRecord.find(recordName: name.id.description, in: tracker.context))
        #expect(record.claimedByCloudUserID == nil)
    }
}
