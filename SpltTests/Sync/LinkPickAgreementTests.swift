import CloudKit
import Foundation
import SpltCore
import Testing
@testable import Splt

/// A friend's picks from a balance link are saved by the phone that shared the link, and every other
/// phone then decides for itself whether to believe what it was sent (`ItemClaimTrustTests`). These
/// run that decision on a second phone, the one whose person added the expense where that matters, and
/// check that the sharer never saves a pick it would turn down: nothing sent is refused, and both phones
/// end with the same split and the same picks.
@MainActor
@Suite("Picks from a link agree on every phone")
struct LinkPickAgreementTests {
    /// Who the link's picks are for, as the sharer's phone knows them.
    enum Picker: String, CaseIterable, Sendable {
        /// Added by name, without the app.
        case withoutTheApp
        /// On Splt, though this phone has no iCloud identity for them yet.
        case friend
        /// On Splt with a known iCloud identity, and not in this group's share yet.
        case friendOnICloud
        /// Added by name, then joined as that person from another phone.
        case joinedAsAName

        var kind: PersonKind { self == .withoutTheApp || self == .joinedAsAName ? .placeholder : .friend }
        var cloudUser: String? { self == .friendOnICloud || self == .joinedAsAName ? "_sam" : nil }
        var isOnSplt: Bool { self != .withoutTheApp }
    }

    /// Which iCloud user last wrote each record, as CloudKit reports it to the phones that fetch it.
    @MainActor
    private final class Authors {
        var byRecord: [CKRecord.ID: String] = [:]
        private var seen: [CKRecord.ID: CKRecord] = [:]

        func note(_ cloud: FakeCloud, writtenBy author: String) {
            for (id, record) in cloud.records where seen[id] !== record {
                byRecord[id] = author
                seen[id] = record
            }
        }
    }

    /// The sharer's phone and the phone of Dev, another member, with one receipt split by item: the
    /// salad is the sharer's, the pizza the sharer's and Sam's, the wine Dev's.
    @MainActor
    private struct Phones {
        let sharer: PopulatedDevice
        let other: SyncDevice
        let dev: Person
        let expense: Expense
        let cloud = FakeCloud()
        private let authors = Authors()
        private let store: BalanceReplyStore
        private let token: String

        var sam: Person { sharer.sam }

        /// `share` is what the sharer's phone knows of who has the group. By default the group is the
        /// sharer's own and only Dev has joined it, so the phone knows Sam has not.
        init(
            picker: Picker, addedByOther: Bool,
            share: GroupShareState = .shared(accepted: AcceptedParticipants(["_sharer", "_dev"]), isOwner: true)
        ) throws {
            sharer = try PopulatedDevice()
            other = try SyncDevice()
            let services = sharer.device.services
            services.memberStatus.publish([sharer.group.id: share], unlisted: .unknown)
            // Dev is "me" on the other phone, so that phone folds picks into what Dev added
            let devThere = try other.services.people.ensureMe(name: "Dev")
            dev = Person(id: devThere.id, name: "Dev", claimedByCloudUserID: "_dev", createdAt: sharer.device.clock.start)
            try services.people.add(dev)
            try services.groups.addMember(dev.id, to: sharer.group.id)
            var sam = sharer.sam
            sam.kind = picker.kind
            sam.claimedByCloudUserID = picker.cloudUser
            try services.people.update(sam)

            let items = [
                SplitItem(name: "Salad", amount: usdAmount(1000), assignees: [sharer.me.id]),
                SplitItem(name: "Pizza", amount: usdAmount(2000), assignees: [sharer.me.id, sharer.sam.id]),
                SplitItem(name: "Wine", amount: usdAmount(500), assignees: [dev.id])
            ]
            expense = Expense(
                groupID: sharer.group.id, title: "Dinner", total: usdAmount(3500), date: sharer.device.clock.start,
                paidBy: sharer.me.id, split: .itemized(ItemizedSplit(items: items))
            )
            if addedByOther {
                try SwiftDataExpenseRepository(services.environment).insertBatch([expense], createdBy: dev.id)
                try services.environment.save()
            } else {
                try services.expenses.add(expense)
            }

            let authors = authors
            for (device, user) in [(sharer.device, "_sharer"), (other, "_dev")] {
                device.adapter.updateMetadata { $0.userRecordName = user }
                device.adapter.lastModifier = { authors.byRecord[$0.recordID] }
            }
            let start = sharer.device.clock.start
            store = BalanceReplyStore(
                defaults: UserDefaults(suiteName: "splt.tests.agreement.\(UUID().uuidString)")!, now: { start }
            )
            token = store.token(
                for: sharer.group.id, people: [sharer.me.id, sharer.sam.id, dev.id],
                listed: BalanceSnapshot.listedExpenses([expense])
            )
        }

        /// Sends what the sharer's phone has waiting and fetches it on the other phone.
        func sendFromSharer() throws -> ApplyReport {
            try cloud.upload(from: sharer.device)
            authors.note(cloud, writtenBy: "_sharer")
            return try cloud.download(to: other)
        }

        /// The other phone folds what it believes, as it does after a fetch, and the sharer fetches the result.
        func foldOnOtherAndSendBack() throws -> ApplyReport {
            other.clock.advance(by: 3600)
            try other.services.claims.foldClaims(inGroups: nil)
            try cloud.upload(from: other)
            authors.note(cloud, writtenBy: "_dev")
            return try cloud.download(to: sharer.device)
        }

        /// Sam picks the salad on the link, and the sharer reviews the reply and adds it if the review lets them.
        func reviewSamsPicks() throws -> ReplyReviewModel {
            var reply = BalanceReplyFormatTests.picks(author: 1, items: [0])
            reply.token = token
            return ReplyReviewModel(
                fragment: try reply.fragment(), services: sharer.device.services, store: store,
                now: sharer.device.clock.start
            )
        }

        func assignees(on device: SyncDevice) throws -> [Set<PersonID>] {
            let stored = try #require(try device.services.expenses.expense(id: expense.id))
            guard case .itemized(let split) = stored.split else { return [] }
            return split.items.map(\.assignees)
        }

        /// Who picked what, as the expense screen reads it.
        func picks(on device: SyncDevice) throws -> [PersonID: Set<UUID>] {
            let claims = try device.services.claims.claims(on: expense.id)
            return Dictionary(claims.map { ($0.personID, $0.itemIDs) }, uniquingKeysWith: { first, _ in first })
        }

        func unsentClaims(on device: SyncDevice) throws -> Int {
            try device.tracker.pendingChanges().filter { $0.recordType == .itemClaim }.count
        }
    }

    @Test(arguments: Picker.allCases, [false, true])
    func nothingTheSharerSavesIsRefusedAndBothPhonesAgree(picker: Picker, addedByOther: Bool) throws {
        let phones = try Phones(picker: picker, addedByOther: addedByOther)
        #expect(try phones.sendFromSharer().refused.isEmpty)
        let before = try phones.assignees(on: phones.sharer.device)
        #expect(try phones.assignees(on: phones.other) == before)

        let model = try phones.reviewSamsPicks()
        let added = model.add() != nil
        // someone on Splt, on an expense another member added, is the one case with no safe way to save
        #expect(added == !(picker.isOnSplt && addedByOther))
        if !added {
            #expect(model.state == .problem(.picksNeedAdder(name: "Sam", adder: "Dev")))
            #expect(try phones.sharer.device.adapter.collectOutgoing().saves.isEmpty)
        }
        // a claim in the name of someone on Splt is what other phones refuse, so none is ever waiting
        #expect(try phones.unsentClaims(on: phones.sharer.device) == (picker.isOnSplt ? 0 : 1))

        // the other phone believes everything it is sent
        let report = try phones.sendFromSharer()
        #expect(report.refused.isEmpty)
        // and so does the sharer's, once the phone that added the expense has folded the picks in
        #expect(try phones.foldOnOtherAndSendBack().refused.isEmpty)

        let onSharer = try phones.assignees(on: phones.sharer.device)
        #expect(try phones.assignees(on: phones.other) == onSharer)
        #expect(try phones.picks(on: phones.other) == phones.picks(on: phones.sharer.device))
        if added {
            // what the review said was saved is what every phone shows
            #expect(onSharer[0] == [phones.sharer.me.id, phones.sam.id])
            let kept: [PersonID: Set<UUID>] = picker.isOnSplt ? [:] : [phones.sam.id: [phones.expense.itemIDs[0]]]
            #expect(try phones.picks(on: phones.other) == kept)
        } else {
            #expect(onSharer == before)
            #expect(try phones.picks(on: phones.other).isEmpty)
        }
    }

    /// Where the sharer's phone cannot tell who has the group, someone on iCloud may have it and pick
    /// there. A reply in their name is turned down before anything is saved or sent, whoever added the
    /// expense, so a made-up reply never changes the picks of a member who has the group.
    @Test(arguments: [Picker.friendOnICloud, .joinedAsAName], [false, true])
    func picksInTheNameOfSomeoneWhoMayHaveJoinedAreNeverSavedOrSent(picker: Picker, addedByOther: Bool) throws {
        let unsure: [GroupShareState] = [.unknown, .shared(accepted: AcceptedParticipants(["_owner", "_sharer"]), isOwner: false)]
        for share in unsure {
            let phones = try Phones(picker: picker, addedByOther: addedByOther, share: share)
            #expect(try phones.sendFromSharer().refused.isEmpty)
            let before = try phones.assignees(on: phones.sharer.device)

            let model = try phones.reviewSamsPicks()
            #expect(model.state == .problem(.picksInApp(name: "Sam", isYou: false)))
            #expect(model.add() == nil)
            #expect(try phones.sharer.device.adapter.collectOutgoing().saves.isEmpty)
            #expect(try phones.unsentClaims(on: phones.sharer.device) == 0)
            // and asking the data layer directly gets the same answer
            #expect(throws: DataError.picksNotYoursToSave(phones.sam.id)) {
                try phones.sharer.device.services.claims.setPicks(
                    [phones.expense.itemIDs[0]], on: phones.expense.id, for: phones.sam.id
                )
            }

            #expect(try phones.sendFromSharer().refused.isEmpty)
            #expect(try phones.foldOnOtherAndSendBack().refused.isEmpty)
            #expect(try phones.assignees(on: phones.sharer.device) == before)
            #expect(try phones.assignees(on: phones.other) == before)
            #expect(try phones.picks(on: phones.other).isEmpty)
            #expect(try phones.picks(on: phones.sharer.device).isEmpty)
        }
    }

    /// What the cases above guard against: a claim written for someone on Splt by another member is
    /// turned down by the phone that fetches it, so the phone that wrote it would be alone in showing it.
    @Test(arguments: [Picker.friend, .friendOnICloud, .joinedAsAName])
    func aClaimSavedForSomeoneOnSpltWouldBeRefused(picker: Picker) throws {
        let phones = try Phones(picker: picker, addedByOther: true)
        #expect(try phones.sendFromSharer().refused.isEmpty)
        let tracker = phones.sharer.device.tracker
        let claim = ItemClaimRecord(
            groupID: phones.sharer.group.id.rawValue, expenseID: phones.expense.id.rawValue,
            personID: phones.sam.id.rawValue, itemIDs: [phones.expense.itemIDs[0]], createdAt: phones.sharer.device.clock.now()
        )
        tracker.context.insert(claim)
        tracker.recordEdit(claim)
        try tracker.save()

        let report = try phones.sendFromSharer()
        #expect(report.refused.map(\.recordName) == [claim.recordName])
        #expect(try phones.picks(on: phones.other).isEmpty)
        #expect(try phones.picks(on: phones.sharer.device).count == 1)
        // the data layer itself won't write one, whoever asks
        #expect(throws: DataError.picksNotYoursToSave(phones.sam.id)) {
            try phones.sharer.device.services.claims.setPicks([phones.expense.itemIDs[1]], on: phones.expense.id, for: phones.sam.id)
        }
    }
}

private extension Expense {
    var itemIDs: [UUID] {
        guard case .itemized(let split) = split else { return [] }
        return split.items.map(\.id)
    }
}
