import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("App sweep fixes on the screens")
struct AppSweepTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func shared(_ accepted: Set<String>, isOwner: Bool) -> GroupShareState {
        .shared(accepted: AcceptedParticipants(accepted), isOwner: isOwner)
    }

    /// An expense as a newer version of Splt might save it: a split this version doesn't understand.
    private func addFromNewerVersion(to fixture: Fixture) throws {
        let record = ExpenseRecord(
            groupID: fixture.group.id.rawValue, title: "From the future", totalMinorUnits: 500, currencyCode: "USD",
            date: Date(), splitData: Data(#"{"futureSplit":{}}"#.utf8)
        )
        fixture.services.environment.context.insert(record)
        try fixture.services.environment.context.save()
    }

    private struct SharedWithMe: GroupSharing {
        let groups: Set<GroupID>
        var sharedByMe: Set<GroupID> = []
        func inviteURL(for groupID: GroupID, groupName: String) async throws -> URL { DeepLink.group(groupID.rawValue).url }
        func isInviteOnly(groupID: GroupID) async throws -> Bool { false }
        func leave(groupID: GroupID) async throws {}
        func isSharedByMe(groupID: GroupID) async -> Bool { sharedByMe.contains(groupID) }
        func groupsSharedWithMe() async -> Set<GroupID> { groups }
        func groupsSharedByMe() async -> Set<GroupID> { sharedByMe }
    }

    // MARK: B6, a new phone waits for iCloud

    @Test func aNewPhoneWaitsForICloudInsteadOfOfferingToCreateAGroup() throws {
        let services = try DataServices.inMemory()
        _ = try services.people.ensureMe(name: "Me")
        let empty = GroupsListViewModel(services: services, leftGroups: isolatedLeftGroups())
        #expect(empty.emptyState(fetchingFirstTime: true, status: .syncing) == .waitingForICloud)
        #expect(empty.emptyState(fetchingFirstTime: false, status: .idle) == .noGroups(iCloudNote: nil))

        // once a group is here the list shows it, fetching or not
        let fixture = try Fixture()
        let listed = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        #expect(listed.emptyState(fetchingFirstTime: true, status: .syncing) == nil)
        listed.query = "Nothing like it"
        #expect(listed.emptyState(fetchingFirstTime: true, status: .syncing) == .noResults)
    }

    @Test func offlineOrInTroubleBeforeTheFirstFetchOffersToStartWithANote() throws {
        let services = try DataServices.inMemory()
        _ = try services.people.ensureMe(name: "Me")
        let empty = GroupsListViewModel(services: services, leftGroups: isolatedLeftGroups())
        // nothing is on its way while iCloud can't be reached, so a spinner would wait for good
        #expect(empty.emptyState(fetchingFirstTime: true, status: .offline)
            == .noGroups(iCloudNote: "You're offline, so Splt can't check iCloud for your groups yet."))
        #expect(empty.emptyState(fetchingFirstTime: true, status: .error("Your iCloud storage is full."))
            == .noGroups(iCloudNote: "Splt can't reach iCloud right now, so your groups may not all be here yet."))
        // once iCloud has been read, an empty list is just empty
        #expect(empty.emptyState(fetchingFirstTime: false, status: .offline) == .noGroups(iCloudNote: nil))
        #expect(empty.emptyState(fetchingFirstTime: true, status: .unavailable(.starting)) == .waitingForICloud)
        // Restore Backup says the same, from the same place
        #expect(OfflineNote.groupsNotChecked(for: .offline) == "You're offline, so Splt can't check iCloud for your groups yet.")
        #expect(OfflineNote.groupsNotChecked(for: .syncing) == nil)
    }

    // MARK: B7, exports say what they leave out

    @Test func anExportSaysHowManyExpensesFromANewerSpltItLeavesOut() async throws {
        let fixture = try Fixture()
        try fixture.addExpense("Dinner", cents: 3000)
        let model = GroupSettingsViewModel(groupID: fixture.group.id, services: fixture.services, leftGroups: isolatedLeftGroups())
        model.exportDirectory = FileManager.default.temporaryDirectory.appending(path: "splt-tests-\(UUID().uuidString)")
        await model.prepareExport(.csv)
        #expect(model.exportLeftOut == 0)

        try addFromNewerVersion(to: fixture)
        await model.prepareExport(.json)
        guard case .ready(let url) = model.exportState(.json) else {
            Issue.record("the export didn't finish")
            return
        }
        #expect(model.exportLeftOut == 1)
        let json = try String(contentsOf: url, encoding: .utf8)
        #expect(json.contains("Dinner"))
        #expect(!json.contains("From the future"))
    }

    // MARK: B9, friend invites

    /// The message older versions shared with a friend invite.
    private func olderMessage(_ invite: FriendInvite) -> String {
        AppStoreLink.signed("Let's split costs on Splt. It's free, with no ads. Add me: \(invite.url.absoluteString)")
    }

    @Test func theWelcomePasteBoxTakesAFriendInviteAsWellAsAGroupInvite() throws {
        let friend = FriendInvite(name: "Sam Lee")
        let message = olderMessage(friend)
        // the whole message, as it is copied from Messages
        #expect(PastedInvite(text: message) == .friend(friend))
        #expect(PastedInvite(text: friend.url.absoluteString) == .friend(friend))
        #expect(PastedInvite(text: "(\(friend.url.absoluteString)).") == .friend(friend))
        // a name that ends in a full stop or a bracket keeps it
        for name in ["Sam Jr.", "Sam (work)"] {
            let invite = FriendInvite(name: name)
            #expect(PastedInvite(text: olderMessage(invite)) == .friend(invite))
            #expect(PastedInvite(text: invite.url.absoluteString) == .friend(invite))
        }
        // copied from the link to the end of the message: the rest stays out of the name
        let fromTheLink = try #require(message.range(of: friend.url.absoluteString))
        #expect(PastedInvite(text: String(message[fromTheLink.lowerBound...])) == .friend(friend))

        let group = JoinInvite(shareURL: try #require(URL(string: "https://www.icloud.com/share/0AbCdEfGhIjKlMnOp")), personID: nil, name: nil)
        #expect(PastedInvite(text: "Join us: \(group.url.absoluteString)") == .group(group))

        #expect(PastedInvite(text: "See you at 8") == nil)
        #expect(PastedInvite(text: AppStoreLink.signature) == nil)
    }

    // MARK: W2, the invite footer

    private func footer(_ status: SyncStatus, canInvite: Bool = false, isSharedByMe: Bool = false) -> String? {
        GroupInviteSection.footer(for: status, canInvite: canInvite, isSharedByMe: isSharedByMe)
    }

    @Test func theInviteFooterOnlyAsksToSignInToICloudWhenItIsOff() {
        #expect(footer(.noAccount) == "Sign in to iCloud in the Settings app to invite people.")
        let others: [SyncStatus] = [
            .offline, .restricted, .error("Your iCloud storage is full. Free up space and try again."),
            .unavailable(.starting), .unavailable(.simulator), .unavailable(.notSetUp)
        ]
        for status in others {
            #expect(footer(status)?.contains("Sign in to iCloud") == false, "\(status)")
            // the owner is told the same: there is no Manage Access to explain without iCloud
            #expect(footer(status, isSharedByMe: true) == footer(status), "\(status)")
        }
        #expect(footer(.offline)?.hasPrefix("You're offline.") == true)
        #expect(footer(.restricted)?.hasPrefix("iCloud is restricted") == true)
        #expect(footer(.error("x"))?.hasPrefix("iCloud sync needs attention") == true)
    }

    @Test func onlyTheOwnerOfASharedGroupIsToldWhatManageAccessDoes() throws {
        // joined, or not shared yet: nothing to explain
        #expect(footer(.idle, canInvite: true) == nil)
        #expect(footer(.syncing, canInvite: true) == nil)
        let owner = try #require(footer(.idle, canInvite: true, isSharedByMe: true))
        #expect(owner.contains("If you stop letting anyone with the link join, everyone who joined with it is removed."))
    }

    @Test func groupSettingsOffersOneWayToInviteAndTheOwnerManageAccess() {
        // your own group, not shared yet, and a group you joined
        #expect(GroupInviteSection.rows(canInvite: true, isSharedByMe: false) == [.invite])
        // your own group, shared
        #expect(GroupInviteSection.rows(canInvite: true, isSharedByMe: true) == [.invite, .manageAccess])
        // iCloud off, whoever's group it is
        #expect(GroupInviteSection.rows(canInvite: false, isSharedByMe: true).isEmpty)
        #expect(GroupInviteSection.rows(canInvite: false, isSharedByMe: false).isEmpty)
    }

    // MARK: W7, deleting an expense

    @Test func onlyADeleteThatWorkedReportsSuccess() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        let model = ExpenseDetailModel(expenseID: expense.id, services: fixture.services)
        #expect(model.delete())
        #expect(model.isDeleted)
        #expect(model.actionError == nil)

        // nothing to delete: the screen shows its alert and no haptic or "Expense deleted"
        let missing = ExpenseDetailModel(expenseID: ExpenseID(), services: fixture.services)
        #expect(!missing.delete())
        #expect(missing.actionError != nil)
    }

    // MARK: P2, the offline line

    @Test func theOfflineLineShowsOnlyWhileOfflineAndSaysWhatAccountSays() {
        #expect(OfflineNote.text(for: .offline) == SyncStatus.offline.detail)
        #expect(OfflineNote.text(for: .offline) == "Changes are saved on this iPhone and will sync when you're back online.")
        let quiet: [SyncStatus] = [
            .idle, .syncing, .noAccount, .restricted, .error("x"), .unavailable(.starting), .unavailable(.simulator)
        ]
        for status in quiet {
            #expect(OfflineNote.text(for: status) == nil, "\(status)")
        }
    }

    // MARK: P3, restoring a deleted expense from Activity

    @Test func aDeletedExpenseCanBeRestoredFromItsNewestActivityRow() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense("Dinner")
        let kept = try fixture.addExpense("Taxi")
        try fixture.services.expenses.delete(id: expense.id)
        let model = ActivityModel(services: fixture.services, calendar: calendar, leftGroups: isolatedLeftGroups())

        let deleted = try #require(model.entries.first { if case .expenseDeleted(let reference) = $0.event { reference.id == expense.id } else { false } })
        let added = try #require(model.entries.first { if case .expenseAdded(let reference) = $0.event { reference.id == expense.id } else { false } })
        let other = try #require(model.entries.first { if case .expenseAdded(let reference) = $0.event { reference.id == kept.id } else { false } })
        #expect(model.restorableExpenses == [deleted.id])
        #expect(!model.restorableExpenses.contains(added.id))
        #expect(!model.restorableExpenses.contains(other.id))

        model.restoreExpense(on: deleted)
        #expect(try fixture.services.expenses.expense(id: expense.id)?.isDeleted == false)
        #expect(model.restorableExpenses.isEmpty)
        let newest = try #require(model.entries.first)
        if case .expenseRestored(let reference) = newest.event {
            #expect(reference.id == expense.id)
        } else {
            Issue.record("the newest row should say the expense was restored, not \(newest.event)")
        }
        // the deleted row opens the expense, which has its own Undo
        let groups = [fixture.group.id: fixture.group]
        #expect(ActivityDestination.route(for: deleted, me: fixture.me.id, groups: groups) == .expense(expense.id.rawValue))
    }

    @Test func aGroupYouAreLeavingOffersNoRestore() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense("Dinner")
        try fixture.services.expenses.delete(id: expense.id)
        let leftGroups = isolatedLeftGroups()
        leftGroups.insert(fixture.group.id)
        let model = ActivityModel(services: fixture.services, calendar: calendar, leftGroups: leftGroups)
        let deleted = try #require(model.entries.first { if case .expenseDeleted(let reference) = $0.event { reference.id == expense.id } else { false } })
        #expect(model.restorableExpenses.isEmpty)
        model.restoreExpense(on: deleted)
        #expect(try fixture.services.expenses.expense(id: expense.id)?.isDeleted == true)
    }

    @Test func restoringFromActivitySyncsAsANormalEdit() throws {
        let fixture = try Fixture()
        let expense = try fixture.addExpense()
        try fixture.services.expenses.delete(id: expense.id)
        let tracker = fixture.services.makeChangeTracker()
        let record = try #require(try ExpenseRecord.find(recordName: expense.id.description, in: fixture.services.container.mainContext))
        try tracker.markSynced(recordType: .expense, recordName: record.recordName, sentModifiedAt: .distantFuture, systemFields: Data([1]))
        let model = ActivityModel(services: fixture.services, calendar: calendar, leftGroups: isolatedLeftGroups())
        let row = try #require(model.entries.first { model.restorableExpenses.contains($0.id) })

        model.restoreExpense(on: row)
        // the same record comes back and is sent as a save, never a delete and a new copy
        #expect(record.deletedAt == nil)
        #expect(record.pendingOperation == .save)
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).map(\.id) == [expense.id])
    }

    // MARK: P4, archiving a shared group asks first

    @Test func archivingAsksFirstOnlyForAGroupOtherPeopleHave() {
        let anyone = shared(["_me"], isOwner: true)
        #expect(!GroupArchiving.asksFirst(share: .notShared, sharedWithMe: false, sharedByMe: false))
        #expect(!GroupArchiving.asksFirst(share: .unknown, sharedWithMe: false, sharedByMe: false))
        #expect(GroupArchiving.asksFirst(share: anyone, sharedWithMe: false, sharedByMe: false))
        #expect(GroupArchiving.asksFirst(share: shared(["_me", "_sam"], isOwner: false), sharedWithMe: false, sharedByMe: false))
        #expect(GroupArchiving.asksFirst(share: .unknown, sharedWithMe: true, sharedByMe: false))
        #expect(GroupArchiving.asksFirst(share: .unknown, sharedWithMe: false, sharedByMe: true))
    }

    @Test func theGroupsListAsksBeforeArchivingASharedGroupOnly() async throws {
        let fixture = try Fixture()
        let mine = SplitGroup(name: "Just mine", currencyCode: "USD", memberIDs: [fixture.me.id])
        let theirs = SplitGroup(name: "Sam's trip", currencyCode: "USD", memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(mine)
        try fixture.services.groups.create(theirs)
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_me", "_sam"], isOwner: true)], unlisted: .notShared)
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        await model.loadSharing(using: SharedWithMe(groups: [theirs.id]))

        #expect(model.asksBeforeArchiving(fixture.group.id))
        #expect(model.asksBeforeArchiving(theirs.id))
        #expect(!model.asksBeforeArchiving(mine.id))
    }

    @Test func theGroupsListAsksBeforeArchivingAGroupYouSharedBeforeSyncHasReadItsShare() async throws {
        let fixture = try Fixture()
        // Splt opened offline: sync hasn't read any share this session
        fixture.services.memberStatus.publish([:], unlisted: .unknown)
        let model = GroupsListViewModel(services: fixture.services, leftGroups: isolatedLeftGroups())
        await model.loadSharing(using: SharedWithMe(groups: []))
        #expect(!model.asksBeforeArchiving(fixture.group.id))

        await model.loadSharing(using: SharedWithMe(groups: [], sharedByMe: [fixture.group.id]))
        #expect(model.asksBeforeArchiving(fixture.group.id))

        // where sync answers it from, with no network: the shares this device last saw
        var metadata = SyncMetadata()
        metadata.ownedShares = [fixture.group.id.description, "not a group"]
        #expect(metadata.groupsSharedByMe == [fixture.group.id])
        #expect(SyncMetadata().groupsSharedByMe.isEmpty)
    }

    @Test func groupSettingsAsksBeforeArchivingASharedGroupOnly() async throws {
        let fixture = try Fixture()
        let model = GroupSettingsViewModel(groupID: fixture.group.id, services: fixture.services, leftGroups: isolatedLeftGroups())
        fixture.services.memberStatus.publish([:], unlisted: .notShared)
        await model.loadSharing(using: SharedWithMe(groups: []))
        #expect(!model.asksBeforeArchiving)
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_me"], isOwner: true)], unlisted: .notShared)
        #expect(model.asksBeforeArchiving)
        fixture.services.memberStatus.publish([:], unlisted: .unknown)
        await model.loadSharing(using: SharedWithMe(groups: [fixture.group.id]))
        #expect(model.asksBeforeArchiving)
    }
}
