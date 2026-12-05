import Foundation
import SpltCore
@testable import Splt

/// A throwaway preferences store for one test.
func isolatedDefaults() -> UserDefaults {
    UserDefaults(suiteName: "splt.tests.friends.\(UUID().uuidString)")!
}

func summary(_ name: String, _ amounts: [Money] = [], lastShared: Date? = nil) -> FriendSummary {
    FriendSummary(person: Person(name: name), balance: amounts, byGroup: [], lastSharedDate: lastShared)
}

/// Stores an expense as a newer version of Splt might, with a split this version can't read, and tells the
/// balances, as a sync would.
@MainActor
func addUnreadableExpense(in group: GroupID, _ fixture: Fixture) throws {
    let record = ExpenseRecord(
        groupID: group.rawValue, title: "From the future", totalMinorUnits: 500, currencyCode: "USD",
        date: fixture.clock.start, splitData: Data(#"{"futureSplit":{}}"#.utf8)
    )
    let environment = fixture.services.environment
    environment.context.insert(record)
    environment.tracker.noteBalanceChange(record, zone: group.rawValue.uuidString)
    try environment.context.save()
}
