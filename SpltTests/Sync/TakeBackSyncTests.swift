import CloudKit
import Foundation
import SpltCore
import SwiftData
import Testing
@testable import Splt

/// Undo after a To Split swipe takes the expense back. Whatever had been sent by then, no phone in the
/// group is left with a row in Activity about an expense that was never meant to be there.
@MainActor
@Suite("An expense taken back, on every phone")
struct TakeBackSyncTests {
    /// The phone that swiped and a member's phone, with the group already on both.
    @MainActor
    private struct Phones {
        let mine: PopulatedDevice
        let theirs: SyncDevice
        let cloud = FakeCloud()

        init() throws {
            mine = try PopulatedDevice()
            theirs = try SyncDevice()
            try theirs.services.people.ensureMe(name: "Dev")
            try cloud.upload(from: mine.device)
            try cloud.download(to: theirs)
            // what the group's own history left unread is not what these tests count
            try theirs.services.activity.markAllRead()
        }

        /// The rows about one expense that a phone shows.
        func rows(about expense: ExpenseID, on device: SyncDevice) throws -> [ActivityKind] {
            try device.services.activity.entries(in: mine.group.id, limit: 100).compactMap { entry in
                switch entry.event {
                case .expenseAdded(let reference), .expenseEdited(let reference), .expenseDeleted(let reference),
                     .expenseRestored(let reference):
                    reference.id == expense ? entry.event.kind : nil
                default: nil
                }
            }
        }

        /// The stored "added" row of an expense on the phone that added it.
        func addedRow(of expense: ExpenseID) throws -> ActivityRecord {
            let marker = Data(expense.rawValue.uuidString.utf8)
            return try #require(try mine.device.tracker.context.fetch(FetchDescriptor<ActivityRecord>()).first {
                $0.kindRaw == ActivityKind.expenseAdded.rawValue && $0.eventData.range(of: marker) != nil
            })
        }

        /// Sends what my phone has waiting and hands the member's phone what changed on the server: the
        /// records as they are now, and the deletions.
        func sendAndFetch() throws -> ApplyReport {
            let plan = try cloud.upload(from: mine.device)
            return try theirs.adapter.applyFetched(
                modifications: Array(cloud.records.values),
                deletions: plan.deletes.map { (id: $0, recordType: SyncRecordType.activity.rawValue) }
            )
        }

        func messages(for report: ApplyReport) -> [String] {
            let services = theirs.services
            let names = ChangeMessages.Names(
                me: try? services.people.me()?.id,
                person: { (try? services.people.person(id: $0))?.name },
                group: { (try? services.groups.group(id: $0))?.name }
            )
            let activities = report.inserted.filter { $0.recordType == .activity }
            return ChangeMessages.contents(for: activities, names: names, now: theirs.clock.now()).map(\.body)
        }
    }

    @Test func afterTheAddSyncedTheRowIsDeletedOnEveryPhone() throws {
        let phones = try Phones()
        let expense = try phones.mine.addExpense("Trader Joe's")
        let arrived = try phones.sendAndFetch()
        // the member saw it: one unread row, and a message
        #expect(try phones.rows(about: expense.id, on: phones.theirs) == [.expenseAdded])
        #expect(try phones.theirs.services.activity.unreadCount() == 1)
        #expect(phones.messages(for: arrived).contains { $0.contains("Trader Joe's") })
        let name = try phones.addedRow(of: expense.id).recordName

        try phones.mine.device.services.expenses.takeBack(id: expense.id)
        let plan = try phones.mine.device.adapter.collectOutgoing()
        #expect(plan.deletes.map(\.recordName) == [name])
        let report = try phones.sendAndFetch()

        // gone from iCloud, and from both phones
        #expect(!phones.cloud.records.keys.contains { $0.recordName == name })
        #expect(try phones.rows(about: expense.id, on: phones.mine.device).isEmpty)
        #expect(try phones.rows(about: expense.id, on: phones.theirs).isEmpty)
        #expect(try phones.theirs.services.activity.unreadCount() == 0)
        #expect(report.removedActivity == [RemovedActivity(recordName: name, kind: .expenseAdded)])
        // and nothing new is said about it
        #expect(phones.messages(for: report).isEmpty)
        // the expense itself is deleted there too, so both phones agree on the balances
        #expect(try phones.theirs.services.expenses.expense(id: expense.id)?.isDeleted == true)
        #expect(try phones.theirs.services.expenses.expenses(in: phones.mine.group.id).isEmpty)
        #expect(try phones.mine.device.tracker.pendingChanges().isEmpty)
    }

    @Test func beforeTheAddSyncedNoRowEverLeavesThisPhone() throws {
        let phones = try Phones()
        let expense = try phones.mine.addExpense("Trader Joe's")
        let name = try phones.addedRow(of: expense.id).recordName

        try phones.mine.device.services.expenses.takeBack(id: expense.id)
        let report = try phones.sendAndFetch()

        #expect(!phones.cloud.records.keys.contains { $0.recordName == name })
        #expect(try phones.rows(about: expense.id, on: phones.mine.device).isEmpty)
        #expect(try phones.rows(about: expense.id, on: phones.theirs).isEmpty)
        #expect(try phones.theirs.services.activity.unreadCount() == 0)
        #expect(phones.messages(for: report).isEmpty)
        // the expense arrives already deleted, and counts for nothing
        #expect(try phones.theirs.services.expenses.expense(id: expense.id)?.isDeleted == true)
        #expect(try phones.mine.device.tracker.pendingChanges().isEmpty)
    }

    /// Undo tapped while the add is on its way: the server accepts a row this phone has already dropped.
    @Test func whileTheAddIsOnItsWayTheServersCopyIsDeletedToo() throws {
        let phones = try Phones()
        let mine = phones.mine.device
        let expense = try phones.mine.addExpense("Trader Joe's")
        let name = try phones.addedRow(of: expense.id).recordName
        let (plan, sent) = try mine.outgoing()
        #expect(sent.contains { $0.recordID.recordName == name })

        try mine.services.expenses.takeBack(id: expense.id)
        let orphans = try mine.adapter.didSend(saved: sent, deleted: plan.deletes)
        // the engine deletes these next (`SyncCoordinator`), which takes the row off every phone
        #expect(orphans.map(\.recordName) == [name])
        // and the expense, changed during its upload, is still waiting to go up as deleted
        let pending = try mine.tracker.pendingChanges()
        #expect(pending.map(\.recordName) == [expense.id.description])
        let record = try #require(try mine.adapter.outgoingRecord(for: plan.saves.first { $0.recordName == expense.id.description }!))
        #expect(record[RecordSchema.deletedAtKey] as? Date != nil)
    }

    @Test func deletingAnExpenseAnyOtherWayStillTellsTheGroup() throws {
        let phones = try Phones()
        let expense = try phones.mine.addExpense("Trader Joe's")
        _ = try phones.sendAndFetch()
        try phones.theirs.services.activity.markAllRead()

        try phones.mine.device.services.expenses.delete(id: expense.id)
        let report = try phones.sendAndFetch()
        #expect(Set(try phones.rows(about: expense.id, on: phones.theirs)) == [.expenseAdded, .expenseDeleted])
        #expect(try phones.theirs.services.activity.unreadCount() == 1)
        #expect(report.removedActivity.isEmpty)
        #expect(phones.messages(for: report).contains { $0.contains("deleted Trader Joe's") })
    }
}
