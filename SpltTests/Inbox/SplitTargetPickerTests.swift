import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Split target picker")
struct SplitTargetPickerTests {
    private let now = Date()
    private var earliest: Date { now.addingTimeInterval(-31 * 86_400) }

    /// Two groups: one used long ago and one used yesterday. The old one is the group used last,
    /// so it is the fallback when nothing recent points elsewhere.
    @MainActor
    private struct Scene {
        let services: DataServices
        let me: Person
        let leo: Person
        let old: SplitGroup
        let recent: SplitGroup
        let defaults: UserDefaults
        let shared: UserDefaults

        func add(to group: SplitGroup, on date: Date) throws {
            try services.expenses.add(Expense(
                groupID: group.id, title: "Dinner", total: Money(minorUnits: 3_000, currencyCode: "USD"), date: date,
                paidBy: me.id, split: .equal(participants: [me.id, leo.id])
            ))
        }
    }

    private func scene() throws -> Scene {
        let services = try DataServices.inMemory()
        let me = try services.people.ensureMe(name: "Me")
        let leo = Person(name: "Leo")
        try services.people.add(leo)
        let old = SplitGroup(name: "Old flat", currencyCode: "USD", memberIDs: [me.id, leo.id])
        let recent = SplitGroup(name: "Climbing", currencyCode: "USD", memberIDs: [me.id, leo.id])
        try services.groups.create(old)
        try services.groups.create(recent)
        let defaults = UserDefaults(suiteName: "splt.tests.picker.\(UUID().uuidString)")!
        defaults.set(old.id.rawValue.uuidString, forKey: ExpenseFormModel.lastGroupKey)
        let shared = UserDefaults(suiteName: "splt.tests.picker.shared.\(UUID().uuidString)")!
        let scene = Scene(services: services, me: me, leo: leo, old: old, recent: recent, defaults: defaults, shared: shared)
        try scene.add(to: old, on: now.addingTimeInterval(-200 * 86_400))
        try scene.add(to: recent, on: now.addingTimeInterval(-86_400))
        return scene
    }

    private func picker(_ scene: Scene) -> SplitTargetPicker {
        SplitTargetPicker(
            services: scene.services, now: now, earliest: earliest, defaults: scene.defaults, shared: scene.shared
        )
    }

    private func payment(on date: Date) -> PendingPayment {
        PendingPayment(
            id: UUID(), merchant: "Corner Shop", amount: Money(minorUnits: 2_500, currencyCode: "USD"), date: date, source: .wallet
        )
    }

    @Test func aNewPaymentGoesToTheGroupUsedThisMonth() throws {
        let scene = try scene()
        let target = picker(scene).target(for: payment(on: now), memory: nil)
        #expect(target?.id == scene.recent.id)
    }

    @Test func anExpenseBeforeTheWindowDoesNotPickTheGroup() throws {
        let scene = try scene()
        // paid an hour after the old expense, which is long before the window starts
        let late = payment(on: now.addingTimeInterval(-200 * 86_400 + 3_600))
        let target = picker(scene).target(for: late, memory: nil)
        #expect(target?.id == scene.recent.id)
    }

    @Test func anExpenseNearThePaymentStillWins() throws {
        let scene = try scene()
        let twoDaysAgo = now.addingTimeInterval(-2 * 86_400)
        try scene.add(to: scene.old, on: twoDaysAgo)
        try scene.add(to: scene.recent, on: now.addingTimeInterval(-3_600))
        // the climbing group is busier this month, but the old group has an expense an hour from the payment
        let target = picker(scene).target(for: payment(on: twoDaysAgo.addingTimeInterval(3_600)), memory: nil)
        #expect(target?.id == scene.old.id)
    }
}
