import Foundation
import SpltCore
import Testing
@testable import Splt

/// Picks saved for someone else, as a balance link's review saves them. Other phones only believe a
/// claim written for a friend without the app, so the data layer writes no other kind, whoever asks.
@MainActor
@Suite("Saving picks for someone else")
struct PickSavingTests {
    private let salad = UUID()
    private let pizza = UUID()
    private let beer = UUID()

    private enum Adder {
        case me
        case someone(Person)
        /// An expense that doesn't say who added it.
        case nobody
    }

    /// People on Splt, as this phone can know them: a friend, with or without an iCloud identity here yet,
    /// and someone added by name who then joined as that person.
    private nonisolated static let onSplt: [(PersonKind, String?)] = [(.friend, "_sam"), (.friend, nil), (.placeholder, "_sam")]

    /// A receipt: the salad is mine, the pizza everyone's, the beer Priya's.
    private func addReceipt(_ fixture: Fixture, by adder: Adder = .me) throws -> Expense {
        let items = [
            SplitItem(id: salad, name: "Salad", amount: usdAmount(900), assignees: [fixture.me.id]),
            SplitItem(id: pizza, name: "Pizza", amount: usdAmount(2100), assignees: fixture.everyone),
            SplitItem(id: beer, name: "Beer", amount: usdAmount(600), assignees: [fixture.priya.id])
        ]
        let expense = Expense(
            groupID: fixture.group.id, title: "Night out", total: usdAmount(3600), date: fixture.clock.start,
            paidBy: fixture.me.id, split: .itemized(ItemizedSplit(items: items))
        )
        switch adder {
        case .me:
            try fixture.services.expenses.add(expense)
        case .someone(let person):
            try insert(expense, createdBy: person.id, in: fixture)
        case .nobody:
            try insert(expense, createdBy: nil, in: fixture)
        }
        return expense
    }

    /// As an expense arrives from another phone.
    private func insert(_ expense: Expense, createdBy: PersonID?, in fixture: Fixture) throws {
        try SwiftDataExpenseRepository(fixture.services.environment).insertBatch([expense], createdBy: createdBy)
        try fixture.services.environment.save()
    }

    private func items(of expense: Expense, in fixture: Fixture) throws -> [UUID: Set<PersonID>] {
        let stored = try #require(try fixture.services.expenses.expense(id: expense.id))
        guard case .itemized(let split) = stored.split else { return [:] }
        return Dictionary(uniqueKeysWithValues: split.items.map { ($0.id, $0.assignees) })
    }

    private func setSam(_ fixture: Fixture, kind: PersonKind, cloudUser: String? = nil) throws {
        var sam = fixture.sam
        sam.kind = kind
        sam.claimedByCloudUserID = cloudUser
        try fixture.services.people.update(sam)
    }

    private func unsent(_ fixture: Fixture) throws -> Set<PendingChange> {
        Set(try fixture.services.makeChangeTracker().pendingChanges())
    }

    /// What this phone knows of who has the fixture's group, as sync would publish it.
    private func share(_ state: GroupShareState, in fixture: Fixture) {
        fixture.services.memberStatus.publish([fixture.group.id: state], unlisted: .unknown)
    }

    private func shared(_ accepted: Set<String>, isOwner: Bool) -> GroupShareState {
        .shared(accepted: AcceptedParticipants(accepted), isOwner: isOwner)
    }

    /// The group is yours and nobody else has joined it, so this phone knows Sam has not.
    private var samHasNotJoined: [GroupShareState] { [.notShared, shared(["_me"], isOwner: true)] }

    /// This phone cannot tell who has the group: iCloud off or the share unread, or a group you joined.
    private var nobodyCanTell: [GroupShareState] { [.unknown, shared(["_owner", "_me"], isOwner: false)] }

    // MARK: The rule

    @Test func theRuleMirrorsWhatOtherPhonesBelieve() {
        let me = PersonID()
        let other = PersonID()
        let named = Person(name: "Ana", kind: .placeholder)
        let joinedAsAName = Person(name: "Ana", kind: .placeholder, claimedByCloudUserID: "_ana")
        let friend = Person(name: "Sam", kind: .friend)
        let friendOnICloud = Person(name: "Sam", kind: .friend, claimedByCloudUserID: "_sam")

        // a friend without the app: any member's phone can save their claim, on anyone's expense
        for creator in [me, other, nil] {
            #expect(PickSaving.of(picker: named, status: .notOnSplt, expenseCreatedBy: creator, me: me) == .claim)
        }
        // someone on Splt this phone knows has not joined: never a claim in their name
        for person in [joinedAsAName, friend, friendOnICloud] {
            #expect(PickSaving.of(picker: person, status: .notJoinedYet, expenseCreatedBy: me, me: me) == .split)
            #expect(PickSaving.of(picker: person, status: .notJoinedYet, expenseCreatedBy: other, me: me) == .refused)
            #expect(PickSaving.of(picker: person, status: .notJoinedYet, expenseCreatedBy: nil, me: me) == .refused)
        }
        // someone who has joined picks in the app, whoever added the expense
        for person in [joinedAsAName, friend, friendOnICloud] {
            for creator in [me, other, nil] {
                #expect(PickSaving.of(picker: person, status: .joined, expenseCreatedBy: creator, me: me) == .refused)
            }
        }
        // where this phone cannot tell, anyone on iCloud is taken to have joined
        for person in [joinedAsAName, friendOnICloud] {
            for creator in [me, other, nil] {
                #expect(PickSaving.of(picker: person, status: .unknown, expenseCreatedBy: creator, me: me) == .refused)
            }
        }
        // and so is a friend whose id was made from an iCloud user, though their record names none
        let friendByID = Person(id: CloudIdentity.personID(forUserRecordName: "_sam"), name: "Sam", kind: .friend)
        for creator in [me, other, nil] {
            #expect(PickSaving.of(picker: friendByID, status: .unknown, expenseCreatedBy: creator, me: me) == .refused)
        }
        #expect(PickSaving.of(picker: friendByID, status: .notJoinedYet, expenseCreatedBy: me, me: me) == .split)
        // someone the share has, whose record was rewritten to look like a name added by hand
        let rewritten = Person(id: CloudIdentity.personID(forUserRecordName: "_sam"), name: "Sam", kind: .placeholder)
        #expect(rewritten.isWithoutTheApp)
        for creator in [me, other, nil] {
            #expect(PickSaving.of(picker: rewritten, status: .joined, expenseCreatedBy: creator, me: me) == .refused)
        }
        // a friend no share could name is as before
        #expect(PickSaving.of(picker: friend, status: .unknown, expenseCreatedBy: me, me: me) == .split)
        #expect(PickSaving.of(picker: friend, status: .unknown, expenseCreatedBy: other, me: me) == .refused)
        // your own picks are your own claim
        let myself = Person(id: me, name: "Me", kind: .me)
        #expect(PickSaving.of(picker: myself, status: .joined, expenseCreatedBy: other, me: me) == .claim)
        // without knowing who you are, nothing can be said to be yours
        #expect(PickSaving.of(picker: named, status: .notOnSplt, expenseCreatedBy: nil, me: nil) == .refused)
    }

    // MARK: The repository

    @Test func picksForAFriendWithoutTheAppAreKeptAsTheirClaim() throws {
        let fixture = try Fixture()
        try setSam(fixture, kind: .placeholder)
        let expense = try addReceipt(fixture, by: .someone(fixture.priya))
        try fixture.services.claims.setPicks([salad], on: expense.id, for: fixture.sam.id)
        let claims = try fixture.services.claims.claims(on: expense.id)
        #expect(claims.map(\.personID) == [fixture.sam.id])
        #expect(claims.first?.itemIDs == [salad])
        // Priya's phone folds it, not this one
        #expect(try items(of: expense, in: fixture)[salad] == [fixture.me.id])
    }

    @Test(arguments: onSplt)
    func picksForSomeoneOnSpltGoStraightIntoAnExpenseYouAdded(kind: PersonKind, cloudUser: String?) throws {
        for state in samHasNotJoined {
            try picksGoStraightIn(kind: kind, cloudUser: cloudUser, share: state)
        }
    }

    private func picksGoStraightIn(kind: PersonKind, cloudUser: String?, share state: GroupShareState) throws {
        let fixture = try Fixture()
        try setSam(fixture, kind: kind, cloudUser: cloudUser)
        share(state, in: fixture)
        let expense = try addReceipt(fixture)
        try fixture.services.claims.setPicks([salad], on: expense.id, for: fixture.sam.id)

        #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)
        #expect(try unsent(fixture).filter { $0.recordType == .itemClaim }.isEmpty)
        let after = try items(of: expense, in: fixture)
        #expect(after[salad] == [fixture.me.id, fixture.sam.id])
        // items nobody picked keep their people, as when a claim is folded
        #expect(after[pizza] == fixture.everyone)
        #expect(after[beer] == [fixture.priya.id])
        let history = try #require(try fixture.services.expenses.details(id: expense.id)?.history)
        #expect(history.count == 1)
        #expect(history.first?.changedFields.contains(.split) == true)

        // the same picks again change nothing
        try fixture.services.claims.setPicks([salad], on: expense.id, for: fixture.sam.id)
        #expect(try fixture.services.expenses.details(id: expense.id)?.history.count == 1)

        // picking again folds as a changed claim does, and a later fold leaves it alone
        try fixture.services.claims.setPicks([beer], on: expense.id, for: fixture.sam.id)
        #expect(try items(of: expense, in: fixture)[beer] == [fixture.priya.id, fixture.sam.id])
        #expect(try fixture.services.claims.foldClaims(inGroups: nil) == 0)
        #expect(try fixture.services.expenses.details(id: expense.id)?.history.count == 2)
    }

    @Test(arguments: onSplt)
    func picksForSomeoneOnSpltAreNotSavedOnAnExpenseSomeoneElseAdded(kind: PersonKind, cloudUser: String?) throws {
        for adder in [Adder.someone(try Fixture().priya), .nobody] {
            let fixture = try Fixture()
            try setSam(fixture, kind: kind, cloudUser: cloudUser)
            share(.notShared, in: fixture)
            let expense: Expense
            if case .nobody = adder {
                expense = try addReceipt(fixture, by: .nobody)
            } else {
                expense = try addReceipt(fixture, by: .someone(fixture.priya))
            }
            let before = try items(of: expense, in: fixture)
            let waiting = try unsent(fixture)
            #expect(throws: DataError.picksNotYoursToSave(fixture.sam.id)) {
                try fixture.services.claims.setPicks([salad], on: expense.id, for: fixture.sam.id)
            }
            #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)
            #expect(try items(of: expense, in: fixture) == before)
            #expect(try unsent(fixture) == waiting)
        }
    }

    /// Where this phone cannot tell who has the group, someone on iCloud may have it and pick there, so
    /// picks sent in their name are not saved, even on an expense you added. Whoever asks.
    @Test(arguments: [PersonKind.friend, .placeholder])
    func picksForSomeoneOnICloudWhoMayHaveJoinedAreNotSaved(kind: PersonKind) throws {
        for state in nobodyCanTell {
            let fixture = try Fixture()
            try setSam(fixture, kind: kind, cloudUser: "_sam")
            share(state, in: fixture)
            try expectNothingSaved(in: fixture)
        }
        // and with nothing published at all, as with iCloud off
        let fixture = try Fixture()
        try setSam(fixture, kind: kind, cloudUser: "_sam")
        try expectNothingSaved(in: fixture)
    }

    @Test(arguments: [PersonKind.friend, .placeholder])
    func picksForSomeoneWhoHasJoinedAreNotSaved(kind: PersonKind) throws {
        for state in [shared(["_me", "_sam"], isOwner: true), shared(["_owner", "_me", "_sam"], isOwner: false)] {
            let fixture = try Fixture()
            try setSam(fixture, kind: kind, cloudUser: "_sam")
            share(state, in: fixture)
            try expectNothingSaved(in: fixture)
        }
    }

    /// Picks for Sam on an expense you added are turned down, and nothing at all is written.
    private func expectNothingSaved(in fixture: Fixture) throws {
        let expense = try addReceipt(fixture)
        let before = try items(of: expense, in: fixture)
        let waiting = try unsent(fixture)
        #expect(throws: DataError.picksNotYoursToSave(fixture.sam.id)) {
            try fixture.services.claims.setPicks([salad], on: expense.id, for: fixture.sam.id)
        }
        #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)
        #expect(try items(of: expense, in: fixture) == before)
        #expect(try unsent(fixture) == waiting)
        #expect(try fixture.services.expenses.details(id: expense.id)?.history.isEmpty == true)
    }

    /// Sam's record, rewritten by another member to look like a name nobody joined as, while the share
    /// has Sam. No claim is written in Sam's name, whoever asks the data layer.
    @Test func picksAreNotSavedForSomeoneTheShareHasWhateverTheirRecordSays() throws {
        let fixture = try Fixture()
        let sam = Person(id: CloudIdentity.personID(forUserRecordName: "_sam"), name: "Sam S", kind: .placeholder)
        try fixture.services.people.add(sam)
        try fixture.services.groups.addMember(sam.id, to: fixture.group.id)
        let items = [
            SplitItem(id: salad, name: "Salad", amount: usdAmount(900), assignees: [fixture.me.id]),
            SplitItem(id: pizza, name: "Pizza", amount: usdAmount(2100), assignees: [fixture.me.id, sam.id])
        ]
        let expense = Expense(
            groupID: fixture.group.id, title: "Night out", total: usdAmount(3000), date: fixture.clock.start,
            paidBy: fixture.me.id, split: .itemized(ItemizedSplit(items: items))
        )
        try fixture.services.expenses.add(expense)
        for state in [shared(["_me", "_sam"], isOwner: true), shared(["_owner", "_me", "_sam"], isOwner: false)] {
            share(state, in: fixture)
            let waiting = try unsent(fixture)
            #expect(throws: DataError.picksNotYoursToSave(sam.id)) {
                try fixture.services.claims.setPicks([salad], on: expense.id, for: sam.id)
            }
            #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)
            #expect(try unsent(fixture) == waiting)
        }
        // where the share does not have them, a name is a name, and its picks are a claim any member saves
        share(shared(["_me"], isOwner: true), in: fixture)
        try fixture.services.claims.setPicks([salad], on: expense.id, for: sam.id)
        #expect(try fixture.services.claims.claims(on: expense.id).map(\.personID) == [sam.id])
    }

    /// A friend without the app is unchanged by what the share says: their picks are a claim any member saves.
    @Test func picksForAFriendWithoutTheAppDoNotDependOnTheShare() throws {
        for state in samHasNotJoined + nobodyCanTell + [shared(["_me", "_sam"], isOwner: true)] {
            let fixture = try Fixture()
            try setSam(fixture, kind: .placeholder)
            share(state, in: fixture)
            let expense = try addReceipt(fixture, by: .someone(fixture.priya))
            try fixture.services.claims.setPicks([salad], on: expense.id, for: fixture.sam.id)
            #expect(try fixture.services.claims.claims(on: expense.id).map(\.personID) == [fixture.sam.id])
        }
    }

    // MARK: Picks that cannot go into the split

    /// A receipt Sam has no part in: nothing of his can be folded into it.
    private func addReceiptWithoutSam(_ fixture: Fixture) throws -> Expense {
        let items = [
            SplitItem(id: salad, name: "Salad", amount: usdAmount(900), assignees: [fixture.me.id]),
            SplitItem(id: pizza, name: "Pizza", amount: usdAmount(2100), assignees: [fixture.me.id, fixture.priya.id]),
            SplitItem(id: beer, name: "Beer", amount: usdAmount(600), assignees: [fixture.priya.id])
        ]
        let expense = Expense(
            groupID: fixture.group.id, title: "Night out", total: usdAmount(3600), date: fixture.clock.start,
            paidBy: fixture.me.id, split: .itemized(ItemizedSplit(items: items))
        )
        try fixture.services.expenses.add(expense)
        return expense
    }

    /// A fold passes over picks it cannot apply. Saved straight into the split there is no claim left to
    /// show for them, so they fail instead of being reported as saved.
    @Test func picksThatCannotGoIntoTheSplitFailInsteadOfSeemingSaved() throws {
        let fixture = try Fixture()
        share(.notShared, in: fixture)
        // someone who is not in the expense
        let without = try addReceiptWithoutSam(fixture)
        #expect(throws: DataError.picksNotApplied(fixture.sam.id)) {
            try fixture.services.claims.setPicks([salad], on: without.id, for: fixture.sam.id)
        }
        #expect(try items(of: without, in: fixture)[salad] == [fixture.me.id])
        #expect(try fixture.services.expenses.details(id: without.id)?.history.isEmpty == true)

        // an item the receipt no longer has: nothing is saved, not even the item it still has
        let expense = try addReceipt(fixture)
        let before = try items(of: expense, in: fixture)
        #expect(throws: DataError.picksNotApplied(fixture.sam.id)) {
            try fixture.services.claims.setPicks([salad, UUID()], on: expense.id, for: fixture.sam.id)
        }
        // and no items at all
        #expect(throws: DataError.picksNotApplied(fixture.sam.id)) {
            try fixture.services.claims.setPicks([], on: expense.id, for: fixture.sam.id)
        }
        #expect(try items(of: expense, in: fixture) == before)
        #expect(try fixture.services.expenses.details(id: expense.id)?.history.isEmpty == true)
        #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)
    }

    /// Picks the split already holds are saved as they stand: nothing to change is not a failure.
    @Test func picksTheSplitAlreadyHoldsAreSavedWithoutAnEdit() throws {
        let fixture = try Fixture()
        share(.notShared, in: fixture)
        let expense = try addReceipt(fixture)
        try fixture.services.claims.setPicks([pizza], on: expense.id, for: fixture.sam.id)
        #expect(try items(of: expense, in: fixture)[pizza] == fixture.everyone)
        #expect(try fixture.services.expenses.details(id: expense.id)?.history.isEmpty == true)
    }

    /// Their own claim, from when they could open the group, stays theirs: this phone cannot rewrite it.
    @Test func theirOwnOlderClaimIsLeftAsTheyWroteIt() throws {
        let fixture = try Fixture()
        try setSam(fixture, kind: .friend, cloudUser: "_sam")
        share(.notShared, in: fixture)
        let expense = try addReceipt(fixture)
        let tracker = fixture.services.makeChangeTracker()
        let own = ItemClaimRecord(
            groupID: fixture.group.id.rawValue, expenseID: expense.id.rawValue, personID: fixture.sam.id.rawValue,
            itemIDs: [beer], createdAt: fixture.clock.start
        )
        // older than the expense's split, so it only marks what Sam picked
        own.modifiedAt = fixture.clock.start.addingTimeInterval(-60)
        tracker.context.insert(own)
        try tracker.save()
        let waiting = try unsent(fixture).filter { $0.recordType == .itemClaim }

        try fixture.services.claims.setPicks([salad], on: expense.id, for: fixture.sam.id)
        let claims = try fixture.services.claims.claims(on: expense.id)
        #expect(claims.map(\.itemIDs) == [[beer]])
        #expect(try unsent(fixture).filter { $0.recordType == .itemClaim } == waiting)
        let after = try items(of: expense, in: fixture)
        #expect(after[salad] == [fixture.me.id, fixture.sam.id])
        // the new picks stand in for the old claim, so the old one adds nothing
        #expect(after[beer] == [fixture.priya.id])
    }

    @Test func picksForSomeoneUnknownAreNotSaved() throws {
        let fixture = try Fixture()
        let expense = try addReceipt(fixture)
        #expect(throws: DataError.self) {
            try fixture.services.claims.setPicks([salad], on: expense.id, for: PersonID())
        }
        #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)
    }

    @Test func yourOwnPicksAreStillYourClaimOnAnyExpense() throws {
        let fixture = try Fixture()
        let expense = try addReceipt(fixture, by: .someone(fixture.priya))
        try fixture.services.claims.setMyPicks([pizza], on: expense.id)
        #expect(try fixture.services.claims.claims(on: expense.id).map(\.personID) == [fixture.me.id])
    }
}
