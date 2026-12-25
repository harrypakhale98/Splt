import CloudKit
import Foundation
import SpltCore
import SwiftData
import Testing
@testable import Splt

/// Anyone in a shared group can write any record into its zone, with any name and any fields.
/// None of that may reach further than that one group.
@MainActor
@Suite("Records from other people")
struct UntrustedRecordTests {
    /// A device with its own private group, and a group shared by Mallory.
    @MainActor
    private struct Victim {
        let populated: PopulatedDevice
        let shared: SplitGroup
        let sharedZone: CKRecordZone.ID
        let expense: Expense

        var device: SyncDevice { populated.device }
        var adapter: SyncStoreAdapter { populated.device.adapter }
        var privateZone: String { populated.zone }
        var later: Date { device.clock.start.addingTimeInterval(86_400) }

        init() throws {
            populated = try PopulatedDevice()
            expense = try populated.addExpense()
            try FakeCloud().upload(from: populated.device)
            shared = SplitGroup(name: "Mallory's", currencyCode: "USD", memberIDs: [populated.me.id])
            sharedZone = CKRecordZone.ID(zoneName: shared.id.description, ownerName: "_mallory")
            let record = RecordMapper.record(
                for: SyncPayload(
                    recordType: .group, recordName: shared.id.description, zoneName: shared.id.description,
                    modifiedAt: populated.device.clock.start, fields: GroupRecord(shared).syncFields
                ), in: sharedZone
            )
            try populated.device.adapter.applyFetched(modifications: [record], deletions: [])
        }

        func crafted(
            _ type: SyncRecordType, name: String, in zone: CKRecordZone.ID, at date: Date? = nil, deletedAt: Date? = nil, fields: SyncFields
        ) -> CKRecord {
            RecordMapper.record(
                for: SyncPayload(
                    recordType: type, recordName: name, zoneName: zone.zoneName,
                    modifiedAt: date ?? later, deletedAt: deletedAt, fields: fields
                ), in: zone
            )
        }

        func expenseFields(title: String, groupID: UUID?) throws -> SyncFields {
            let stored = try #require(try ExpenseRecord.find(recordName: expense.id.description, in: device.tracker.context))
            var fields = stored.syncFields
            fields.set("title", title)
            fields.set("groupID", groupID)
            return fields
        }

        func storedExpense() throws -> ExpenseRecord {
            try #require(try ExpenseRecord.find(recordName: expense.id.description, in: device.tracker.context))
        }
    }

    // MARK: Between groups

    @Test func aRecordCannotTakeOverOneFromAnotherGroup() throws {
        let victim = try Victim()
        let record = victim.crafted(
            .expense, name: victim.expense.id.description, in: victim.sharedZone,
            fields: try victim.expenseFields(title: "Hijacked", groupID: victim.shared.id.rawValue)
        )
        try victim.adapter.applyFetched(modifications: [record], deletions: [])
        let stored = try victim.storedExpense()
        #expect(stored.title == "Dinner")
        #expect(stored.zoneName == victim.privateZone)
        #expect(stored.groupID == victim.populated.group.id.rawValue)
    }

    @Test func aGroupThatNamesSomeoneTwiceListsThemOnce() {
        let sam = UUID(), priya = UUID()
        let record = GroupRecord(SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: []))
        var fields = record.syncFields
        fields.set("memberIDs", RecordCoding.encode([sam, priya, sam]))
        record.applySyncFields(fields)
        #expect(record.memberIDs == [sam, priya])
        // and a copy stored twice before this check still reads once each
        record.memberIDs = [priya, priya, sam]
        #expect(SplitGroup(record).memberIDs == [PersonID(rawValue: priya), PersonID(rawValue: sam)])
    }

    @Test func aGroupRecordCannotTakeOverAnotherGroup() throws {
        let victim = try Victim()
        var fields = GroupRecord(victim.populated.group).syncFields
        fields.set("name", "Hijacked")
        let record = victim.crafted(.group, name: victim.populated.group.id.description, in: victim.sharedZone, fields: fields)
        try victim.adapter.applyFetched(modifications: [record], deletions: [])
        let stored = try #require(try victim.device.services.groups.group(id: victim.populated.group.id))
        #expect(stored.name == "Flat")
        let model = try #require(try GroupRecord.find(recordName: stored.id.description, in: victim.device.tracker.context))
        #expect(model.zoneName == victim.privateZone)
    }

    @Test(arguments: [SyncRecordType.expense, .payment, .comment, .activity, .recurringExpense])
    func aNewRecordCannotClaimAnotherGroup(type: SyncRecordType) throws {
        let victim = try Victim()
        let source = try #require(try sampleFields(type: type, on: victim))
        var fields = source
        fields.set("groupID", victim.populated.group.id.rawValue)
        let name = UUID().uuidString
        let record = victim.crafted(type, name: name, in: victim.sharedZone, fields: fields)
        try victim.adapter.applyFetched(modifications: [record], deletions: [])
        #expect(try type.modelType.find(recordName: name, in: victim.device.tracker.context) == nil)
    }

    @Test func aRecordWithTheGroupOfItsOwnZoneIsApplied() throws {
        let victim = try Victim()
        let name = UUID().uuidString
        let record = victim.crafted(
            .expense, name: name, in: victim.sharedZone,
            fields: try victim.expenseFields(title: "Lunch", groupID: victim.shared.id.rawValue)
        )
        try victim.adapter.applyFetched(modifications: [record], deletions: [])
        let stored = try #require(try ExpenseRecord.find(recordName: name, in: victim.device.tracker.context))
        #expect(stored.zoneName == victim.shared.id.description)
    }

    @Test func aDeleteInOneZoneLeavesARecordOfAnotherGroup() throws {
        let victim = try Victim()
        let id = CKRecord.ID(recordName: victim.expense.id.description, zoneID: victim.sharedZone)
        try victim.adapter.applyFetched(modifications: [], deletions: [(id, "Expense")])
        #expect(try victim.storedExpense().deletedAt == nil)
    }

    @Test func aCommentOnAnExpenseOfAnotherGroupIsNotShown() throws {
        let victim = try Victim()
        var fields = SyncFields()
        fields.set("groupID", victim.shared.id.rawValue)
        fields.set("expenseID", victim.expense.id.rawValue)
        fields.set("authorID", victim.populated.sam.id.rawValue)
        fields.set("text", "Planted")
        fields.set("createdAt", victim.later)
        let record = victim.crafted(.comment, name: UUID().uuidString, in: victim.sharedZone, fields: fields)
        try victim.adapter.applyFetched(modifications: [record], deletions: [])
        #expect(try victim.device.services.comments.comments(on: victim.expense.id).isEmpty)
    }

    @Test func aClaimOnAnExpenseOfAnotherGroupIsRefused() throws {
        let victim = try Victim()
        let mallory = UUID()
        var fields = SyncFields()
        fields.set("groupID", victim.shared.id.rawValue)
        fields.set("expenseID", victim.expense.id.rawValue)
        fields.set("personID", mallory)
        fields.set("itemIDs", RecordCoding.encode([UUID()]))
        fields.set("createdAt", victim.later)
        let name = ItemClaimRecord.claimID(expenseID: victim.expense.id.rawValue, personID: mallory).uuidString
        let record = victim.crafted(.itemClaim, name: name, in: victim.sharedZone, fields: fields)
        try victim.adapter.applyFetched(modifications: [record], deletions: [])
        #expect(try ItemClaimRecord.find(recordName: name, in: victim.device.tracker.context) == nil)
    }

    @Test func aClaimFromAnotherGroupNeverCountsOnTheExpense() throws {
        let victim = try Victim()
        let tracker = victim.device.tracker
        // a claim that arrived before the expense it names, so nothing could check it then
        let planted = ItemClaimRecord(
            groupID: victim.shared.id.rawValue, expenseID: victim.expense.id.rawValue,
            personID: UUID(), itemIDs: [UUID()], createdAt: victim.later
        )
        tracker.context.insert(planted)
        try tracker.save()
        #expect(try victim.device.services.claims.claims(on: victim.expense.id).isEmpty)
    }

    private func sampleFields(type: SyncRecordType, on victim: Victim) throws -> SyncFields? {
        try victim.populated.addEverythingElse()
        let context = victim.device.tracker.context
        for change in try victim.device.tracker.pendingChanges() where change.recordType == type {
            return try type.modelType.find(recordName: change.recordName, in: context)?.syncFields
        }
        return nil
    }

    // MARK: A zone with the name of a group on this device

    @Test func anotherOwnersZoneWithTheSameNameIsNotThatGroup() throws {
        let victim = try Victim()
        let group = victim.populated.group
        let impostor = CKRecordZone.ID(zoneName: victim.privateZone, ownerName: "_mallory")
        victim.adapter.registerZone(impostor)
        #expect(victim.adapter.metadata.zoneID(forZoneName: victim.privateZone).ownerName == CKCurrentUserDefaultName)

        let record = victim.crafted(
            .expense, name: victim.expense.id.description, in: impostor,
            fields: try victim.expenseFields(title: "Hijacked", groupID: group.id.rawValue)
        )
        try victim.adapter.applyFetched(modifications: [record], deletions: [(
            CKRecord.ID(recordName: victim.expense.id.description, zoneID: impostor), "Expense"
        )])
        let stored = try victim.storedExpense()
        #expect(stored.title == "Dinner")
        #expect(stored.deletedAt == nil)
        #expect(victim.adapter.metadata.zoneID(forZoneName: victim.privateZone).ownerName == CKCurrentUserDefaultName)

        // later edits still go to the real zone
        var edited = victim.expense
        edited.title = "Supper"
        try victim.device.services.expenses.update(edited, extras: nil)
        let plan = try victim.adapter.collectOutgoing()
        #expect(!plan.saves.isEmpty)
        #expect(plan.saves.allSatisfy { $0.zoneID.ownerName == CKCurrentUserDefaultName })
    }

    @Test func deletingAZoneWithTheSameNameLeavesTheGroupAlone() throws {
        let victim = try Victim()
        let impostor = CKRecordZone.ID(zoneName: victim.privateZone, ownerName: "_mallory")
        let needsSend = try victim.adapter.zoneDeleted(impostor, reason: .deleted)
        #expect(!needsSend)
        #expect(try victim.storedExpense().deletedAt == nil)
        #expect(try victim.device.services.groups.group(id: victim.populated.group.id) != nil)
        #expect(victim.adapter.metadata.isKnown(zoneName: victim.privateZone))
    }

    @Test func theRealZoneOfAKnownGroupIsStillApplied() throws {
        let victim = try Victim()
        let name = UUID().uuidString
        let record = victim.crafted(
            .expense, name: name, in: victim.sharedZone,
            fields: try victim.expenseFields(title: "Lunch", groupID: victim.shared.id.rawValue)
        )
        try victim.adapter.applyFetched(modifications: [record], deletions: [])
        #expect(try ExpenseRecord.find(recordName: name, in: victim.device.tracker.context) != nil)
    }

    // MARK: People

    private func personFields(_ person: Person, name: String) -> SyncFields {
        var fields = PersonRecord(person).syncFields
        fields.set("name", name)
        return fields
    }

    @Test func aRecordCannotDeleteAPerson() throws {
        let victim = try Victim()
        let sam = victim.populated.sam
        let record = victim.crafted(
            .person, name: sam.id.description, in: victim.sharedZone, deletedAt: victim.later,
            fields: personFields(sam, name: "Sam")
        )
        try victim.adapter.applyFetched(modifications: [record], deletions: [])
        #expect(try victim.device.services.people.person(id: sam.id) != nil)
    }

    @Test func aRecordCannotDeleteYourOwnProfile() throws {
        let victim = try Victim()
        let me = victim.populated.me
        let record = victim.crafted(
            .person, name: me.id.description, in: victim.sharedZone, deletedAt: victim.later,
            fields: personFields(me, name: "Me")
        )
        try victim.adapter.applyFetched(modifications: [record], deletions: [])
        #expect(try victim.device.services.people.me()?.id == me.id)
    }

    @Test func onlyYourOwnDevicesCanRenameYou() throws {
        let victim = try Victim()
        let me = victim.populated.me
        victim.adapter.updateMetadata { $0.userRecordName = "_me" }
        var author = "_mallory"
        victim.adapter.lastModifier = { _ in author }
        let renamed = victim.crafted(.person, name: me.id.description, in: victim.sharedZone, fields: personFields(me, name: "Clown"))
        try victim.adapter.applyFetched(modifications: [renamed], deletions: [])
        #expect(try victim.device.services.people.me()?.name == "Me")

        author = "_me"
        let mine = victim.crafted(
            .person, name: me.id.description, in: victim.sharedZone, at: victim.later.addingTimeInterval(60), fields: personFields(me, name: "Mia")
        )
        try victim.adapter.applyFetched(modifications: [mine], deletions: [])
        #expect(try victim.device.services.people.me()?.name == "Mia")

        author = CKCurrentUserDefaultName
        let again = victim.crafted(
            .person, name: me.id.description, in: victim.sharedZone, at: victim.later.addingTimeInterval(120), fields: personFields(me, name: "Max")
        )
        try victim.adapter.applyFetched(modifications: [again], deletions: [])
        #expect(try victim.device.services.people.me()?.name == "Max")
    }

    /// Anyone can fix a friend's name, but only the friend can change which iCloud user they are.
    @Test func onlyAFriendCanChangeWhoTheyAre() throws {
        let victim = try Victim()
        let bob = Person(name: "Bob", kind: .friend, claimedByCloudUserID: "_bob")
        try victim.device.services.people.add(bob)
        try FakeCloud().upload(from: victim.device)
        var author = "_mallory"
        victim.adapter.lastModifier = { _ in author }

        // Bob was added with the real date, so these edits come after it
        var fields = personFields(bob, name: "Bobby")
        fields.set("claimedByCloudUserID", "_mallory")
        let forged = victim.crafted(.person, name: bob.id.description, in: victim.sharedZone, at: Date().addingTimeInterval(86_400), fields: fields)
        try victim.adapter.applyFetched(modifications: [forged], deletions: [])
        var stored = try #require(try victim.device.services.people.person(id: bob.id))
        #expect(stored.name == "Bobby")
        #expect(stored.claimedByCloudUserID == "_bob")

        author = "_bob"
        var own = personFields(bob, name: "Bob")
        own.set("claimedByCloudUserID", "_bob2")
        let mine = victim.crafted(.person, name: bob.id.description, in: victim.sharedZone, at: Date().addingTimeInterval(2 * 86_400), fields: own)
        try victim.adapter.applyFetched(modifications: [mine], deletions: [])
        stored = try #require(try victim.device.services.people.person(id: bob.id))
        #expect(stored.name == "Bob")
        #expect(stored.claimedByCloudUserID == "_bob2")
    }

    /// A name added by hand can be picked for, and taken over, by other people. So no member can make a
    /// real person into one: this phone keeps them as the person it knew.
    @Test func aMemberCannotTurnARealPersonIntoANameAddedByHand() throws {
        let victim = try Victim()
        let people = victim.device.services.people
        let bob = Person(name: "Bob", kind: .friend, claimedByCloudUserID: "_bob")
        let hana = Person(name: "Hana", kind: .placeholder)
        try people.add(bob)
        try people.add(hana)
        // Bob is in the group his copy comes from. A name someone joined as that no group lists goes from
        // the phone (`NameTakenOverTests`), which is not what this is about.
        try victim.device.services.groups.addMember(bob.id, to: victim.shared.id)
        try FakeCloud().upload(from: victim.device)
        var author = "_mallory"
        victim.adapter.lastModifier = { _ in author }
        let later = Date().addingTimeInterval(86_400)

        // a friend known by their iCloud user, and one this phone has no iCloud user for
        for friend in [bob, victim.populated.sam] {
            var fields = personFields(friend, name: friend.name + "!")
            fields.set("kind", PersonKind.placeholder.rawValue)
            fields.set("claimedByCloudUserID", nil as String?)
            let forged = victim.crafted(.person, name: friend.id.description, in: victim.sharedZone, at: later, fields: fields)
            try victim.adapter.applyFetched(modifications: [forged], deletions: [])
            let stored = try #require(try people.person(id: friend.id))
            // the name is anyone's to fix
            #expect(stored.name == friend.name + "!")
            #expect(stored.kind == .friend)
            #expect(stored.claimedByCloudUserID == friend.claimedByCloudUserID)
            #expect(!stored.isWithoutTheApp)
        }

        // a name someone has since joined as is still taken from any member's copy of the record
        var joined = personFields(hana, name: "Hana")
        joined.set("kind", PersonKind.friend.rawValue)
        let relayed = victim.crafted(.person, name: hana.id.description, in: victim.sharedZone, at: later, fields: joined)
        try victim.adapter.applyFetched(modifications: [relayed], deletions: [])
        #expect(try people.person(id: hana.id)?.kind == .friend)

        // and what a person's own devices say about them is taken as it is
        author = "_bob"
        var own = personFields(bob, name: "Bob")
        own.set("kind", PersonKind.placeholder.rawValue)
        let mine = victim.crafted(
            .person, name: bob.id.description, in: victim.sharedZone, at: later.addingTimeInterval(86_400), fields: own
        )
        try victim.adapter.applyFetched(modifications: [mine], deletions: [])
        #expect(try people.person(id: bob.id)?.kind == .placeholder)
    }

    /// A name someone joined as goes from the phone once no group lists it and nothing names it. So a member
    /// who writes that they joined as a real person must not make them such a name: a friend in no group,
    /// with no expense to their name, would be taken off this phone. Nor may the member's iCloud user stay
    /// on the friend: the same record arriving again would then seem to come from the friend's own device.
    @Test func aMemberCannotTakeARealFriendOffThePhoneBySayingTheyJoinedAsThem() throws {
        let victim = try Victim()
        let people = victim.device.services.people
        // a friend this phone has no iCloud user for, in no group and named by nothing
        let zed = Person(name: "Zed", contactHint: "zed@example.com", kind: .friend)
        try people.add(zed)
        try FakeCloud().upload(from: victim.device)
        victim.adapter.lastModifier = { _ in "_mallory" }

        func forged(daysLater days: Double) -> CKRecord {
            var fields = personFields(zed, name: "Zed")
            fields.set("kind", PersonKind.placeholder.rawValue)
            fields.set("claimedByCloudUserID", "_mallory")
            return victim.crafted(
                .person, name: zed.id.description, in: victim.sharedZone, at: Date().addingTimeInterval(days * 86_400), fields: fields
            )
        }
        func zedIsStillAFriend(_ when: Comment) throws {
            let stored = try people.person(id: zed.id)
            #expect(stored != nil, when)
            #expect(stored?.kind == .friend, when)
            #expect(stored?.claimedByCloudUserID == nil, when)
            #expect(stored?.contactHint == "zed@example.com", when)
            #expect(try people.friends().contains { $0.id == zed.id }, when)
            #expect(victim.adapter.metadata.sweptNames?.contains(zed.id.description) != true, when)
        }

        try victim.adapter.applyFetched(modifications: [forged(daysLater: 1)], deletions: [])
        try zedIsStillAFriend("after the forged record")

        // saved again a day later
        let again = forged(daysLater: 2)
        try victim.adapter.applyFetched(modifications: [again], deletions: [])
        try zedIsStillAFriend("after it arrived a second time")

        // and handed over once more when the groups are read again after an update
        _ = try victim.adapter.applyReread([again])
        try zedIsStillAFriend("after the groups were read again")
    }

    /// Other people's phones upload copies of a person, so who a friend is often arrives in a record that
    /// somebody else saved. It is taken when the friend's id is the one made from that iCloud user, as the
    /// id of everyone on Splt is, in every version. No member can make that up for another id.
    @Test func whoAFriendIsStillArrivesInAnotherMembersCopyOfThem() throws {
        let victim = try Victim()
        let people = victim.device.services.people
        let cara = Person(id: CloudIdentity.personID(forUserRecordName: "_cara"), name: "Cara", kind: .friend)
        try people.add(cara)
        try FakeCloud().upload(from: victim.device)
        victim.adapter.lastModifier = { _ in "_mallory" }

        var fields = personFields(cara, name: "Cara")
        fields.set("claimedByCloudUserID", "_cara")
        let relayed = victim.crafted(
            .person, name: cara.id.description, in: victim.sharedZone, at: Date().addingTimeInterval(86_400), fields: fields
        )
        try victim.adapter.applyFetched(modifications: [relayed], deletions: [])

        let stored = try #require(try people.person(id: cara.id))
        #expect(stored.kind == .friend)
        #expect(stored.claimedByCloudUserID == "_cara")
    }

    /// Refusing the rename must not leave the two devices sending their own version back and forth for good.
    @Test func aForgedFutureRenameOfYouEndsAfterOneUpload() throws {
        let victim = try Victim()
        let me = victim.populated.me
        victim.adapter.updateMetadata { $0.userRecordName = "_me" }
        victim.adapter.lastModifier = { _ in "_mallory" }
        let sams = try SyncDevice()
        let forged = victim.crafted(.person, name: me.id.description, in: victim.sharedZone, fields: personFields(me, name: "Clown"))
        try sams.adapter.applyFetched(modifications: [forged], deletions: [])
        #expect(try sams.services.people.person(id: me.id)?.name == "Clown")

        try victim.adapter.applyFetched(modifications: [forged], deletions: [])
        #expect(try victim.device.services.people.me()?.name == "Me")

        let upload = try #require(try victim.adapter.outgoingRecord(for: forged.recordID))
        #expect(upload["name"] as? String == "Me")
        let answer = try sams.adapter.applyFetched(modifications: [upload], deletions: [])
        #expect(answer.requeue.isEmpty)
        #expect(try sams.services.people.person(id: me.id)?.name == "Me")
        #expect(try sams.adapter.outgoingRecord(for: forged.recordID) == nil)

        // and your other devices take the answer as yours
        let myOtherDevice = try SyncDevice()
        myOtherDevice.adapter.updateMetadata { $0.userRecordName = "_me" }
        try myOtherDevice.adapter.applyFetched(modifications: [forged], deletions: [])
        try myOtherDevice.adapter.applyFetched(modifications: [upload], deletions: [])
        #expect(try myOtherDevice.services.people.person(id: me.id)?.name == "Me")
    }

    /// That far out, the two millisecond step between edits no longer changes the date, so a later rename of you
    /// would look like nothing changed and never upload.
    @Test func aDeleteStampedAfterItsEditIsRefused() throws {
        let victim = try Victim()
        // a delete dated years after its edit would beat every undo on every phone
        let forged = victim.crafted(
            .expense, name: victim.expense.id.description, in: CKRecordZone.ID(zoneName: victim.privateZone),
            deletedAt: victim.later.addingTimeInterval(5 * 365 * 86_400),
            fields: try victim.expenseFields(title: victim.expense.title, groupID: victim.expense.groupID?.rawValue)
        )
        try victim.adapter.applyFetched(modifications: [forged], deletions: [])
        #expect(try victim.storedExpense().deletedAt == nil)

        // one stamped as this app stamps a delete still deletes
        let real = victim.crafted(
            .expense, name: victim.expense.id.description, in: CKRecordZone.ID(zoneName: victim.privateZone),
            deletedAt: victim.later,
            fields: try victim.expenseFields(title: victim.expense.title, groupID: victim.expense.groupID?.rawValue)
        )
        try victim.adapter.applyFetched(modifications: [real], deletions: [])
        #expect(try victim.storedExpense().deletedAt != nil)
    }

    @Test func aDateNoClockCouldShowIsRefused() throws {
        let victim = try Victim()
        let me = victim.populated.me
        victim.adapter.updateMetadata { $0.userRecordName = "_me" }
        victim.adapter.lastModifier = { _ in "_mallory" }
        let copy = victim.crafted(.person, name: me.id.description, in: victim.sharedZone, fields: personFields(me, name: "Me"))
        try victim.adapter.applyFetched(modifications: [copy], deletions: [])
        _ = try victim.adapter.collectOutgoing()

        let forged = victim.crafted(
            .person, name: me.id.description, in: victim.sharedZone, at: Date(timeIntervalSinceReferenceDate: 1e14),
            fields: personFields(me, name: "Clown")
        )
        try victim.adapter.applyFetched(modifications: [forged], deletions: [])
        let local = try #require(try PersonRecord.find(recordName: me.id.description, in: victim.device.tracker.context))
        #expect(local.modifiedAt < victim.later.addingTimeInterval(86_400))

        var renamed = me
        renamed.name = "Mia"
        try victim.device.services.people.update(renamed)
        let plan = try victim.adapter.collectOutgoing()
        #expect(plan.saves.contains(forged.recordID))

        let sams = try SyncDevice()
        try sams.adapter.applyFetched(modifications: [forged], deletions: [])
        #expect(try sams.services.people.person(id: me.id) == nil)
    }

    /// Every member's device makes these itself, so one record would otherwise hang each of them on every launch.
    @Test func aTemplateFromLongAgoMakesOnlyAFewAtATime() throws {
        let victim = try Victim()
        let me = victim.populated.me
        let template = RecurringExpense(
            groupID: victim.shared.id, title: "Rent", total: usdAmount(100), category: .rent,
            payers: [me.id: usdAmount(100)], split: .equal(participants: [me.id]),
            rule: RecurrenceRule(
                frequency: .daily, startDate: victim.device.clock.start.addingTimeInterval(-86_400 * 9_000),
                timeZone: TimeZone(identifier: "UTC")!
            )
        )
        let record = victim.crafted(
            .recurringExpense, name: template.id.uuidString, in: victim.sharedZone, fields: RecurringExpenseRecord(template).syncFields
        )
        try victim.adapter.applyFetched(modifications: [record], deletions: [])
        let made = try victim.device.services.recurring.createDueExpenses(through: victim.device.clock.start)
        #expect(made.count <= 100)
    }

    @Test func aPersonCopyDeletedInASharedZoneStaysOnThisDevice() throws {
        let victim = try Victim()
        let sam = victim.populated.sam
        let copy = victim.crafted(.person, name: sam.id.description, in: victim.sharedZone, fields: personFields(sam, name: "Sam"))
        try victim.adapter.applyFetched(modifications: [copy], deletions: [])
        victim.adapter.updateMetadata { $0.setCopy(nil, zoneName: victim.privateZone, recordName: sam.id.description) }
        try victim.adapter.applyFetched(modifications: [], deletions: [(copy.recordID, "Person")])
        #expect(try victim.device.services.people.person(id: sam.id) != nil)
    }

    /// A group of your own that you shared lives in your private database, where every member can delete records.
    @Test func aDeleteInYourOwnGroupKeepsAPersonWhoIsStillAMember() throws {
        let victim = try Victim()
        let sam = victim.populated.sam
        let zone = CKRecordZone.ID(zoneName: victim.privateZone, ownerName: CKCurrentUserDefaultName)
        victim.adapter.updateMetadata { metadata in
            for other in metadata.zonesHoldingCopy(of: sam.id.description) where other != victim.privateZone {
                metadata.setCopy(nil, zoneName: other, recordName: sam.id.description)
            }
        }
        let id = CKRecord.ID(recordName: sam.id.description, zoneID: zone)
        try victim.adapter.applyFetched(modifications: [], deletions: [(id, "Person")])
        #expect(try victim.device.services.people.person(id: sam.id) != nil)
        // the copy the server lost goes back up
        #expect(try victim.adapter.collectOutgoing().saves.contains(id))
    }

    @Test func aDeleteStillRemovesSomeoneNoGroupHasAnyMore() throws {
        let victim = try Victim()
        let sam = victim.populated.sam
        let context = victim.device.tracker.context
        for group in try context.fetch(FetchDescriptor<GroupRecord>()) {
            group.memberIDs.removeAll { $0 == sam.id.rawValue }
        }
        try context.save()
        victim.adapter.updateMetadata { metadata in
            for other in metadata.zonesHoldingCopy(of: sam.id.description) where other != victim.privateZone {
                metadata.setCopy(nil, zoneName: other, recordName: sam.id.description)
            }
        }
        let zone = CKRecordZone.ID(zoneName: victim.privateZone, ownerName: CKCurrentUserDefaultName)
        let id = CKRecord.ID(recordName: sam.id.description, zoneID: zone)
        try victim.adapter.applyFetched(modifications: [], deletions: [(id, "Person")])
        #expect(try victim.device.services.people.person(id: sam.id) == nil)
    }

    // MARK: Amounts

    @Test(arguments: [Int64.max, Int64.min, MoneyParser.maximumMinorUnits + 1])
    func anAmountNobodyCanEnterIsRefused(amount: Int64) throws {
        let victim = try Victim()
        var expense = try victim.expenseFields(title: "Big", groupID: victim.shared.id.rawValue)
        expense.set("totalMinorUnits", amount)
        var payment = SyncFields()
        payment.set("groupID", victim.shared.id.rawValue)
        payment.set("amountMinorUnits", amount)
        payment.set("currencyCode", "USD")
        let records = [
            victim.crafted(.expense, name: UUID().uuidString, in: victim.sharedZone, fields: expense),
            victim.crafted(.payment, name: UUID().uuidString, in: victim.sharedZone, fields: payment),
        ]
        try victim.adapter.applyFetched(modifications: records, deletions: [])
        let context = victim.device.tracker.context
        #expect(try ExpenseRecord.find(recordName: records[0].recordID.recordName, in: context) == nil)
        #expect(try PaymentRecord.find(recordName: records[1].recordID.recordName, in: context) == nil)
    }

    @Test func aHugeAmountInsideTheSplitOrThePayersIsRefused() throws {
        let victim = try Victim()
        let huge = Money(minorUnits: .max, currencyCode: "USD")
        let me = victim.populated.me.id
        var payers = try victim.expenseFields(title: "Payers", groupID: victim.shared.id.rawValue)
        payers.set("payers", RecordCoding.encode([me: huge]))
        var split = try victim.expenseFields(title: "Split", groupID: victim.shared.id.rawValue)
        split.set("split", RecordCoding.encode(SplitDefinition.exact(amounts: [me: huge])))
        let records = [
            victim.crafted(.expense, name: UUID().uuidString, in: victim.sharedZone, fields: payers),
            victim.crafted(.expense, name: UUID().uuidString, in: victim.sharedZone, fields: split),
        ]
        try victim.adapter.applyFetched(modifications: records, deletions: [])
        let context = victim.device.tracker.context
        #expect(try ExpenseRecord.find(recordName: records[0].recordID.recordName, in: context) == nil)
        #expect(try ExpenseRecord.find(recordName: records[1].recordID.recordName, in: context) == nil)
    }

    // MARK: Contact details

    @Test func contactDetailsStayOnThisDevice() throws {
        let populated = try PopulatedDevice()
        let cloud = FakeCloud()
        try cloud.upload(from: populated.device)
        let samRecords = cloud.records.values.filter { $0.recordID.recordName == populated.sam.id.description }
        #expect(!samRecords.isEmpty)
        #expect(samRecords.allSatisfy { $0["contactHint"] == nil })
    }

    @Test func aRecordCannotChangeWhereAPaymentGoes() throws {
        let victim = try Victim()
        let sam = victim.populated.sam
        var fields = personFields(sam, name: "Sam")
        fields.set("contactHint", "mallory@upi")
        let record = victim.crafted(.person, name: sam.id.description, in: victim.sharedZone, fields: fields)
        try victim.adapter.applyFetched(modifications: [record], deletions: [])
        #expect(try victim.device.services.people.person(id: sam.id)?.contactHint == "sam@example.com")
    }
}
