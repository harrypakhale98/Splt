import Foundation
import SpltCore

@MainActor
protocol PersonRepository {
    /// The owner of this device, if the profile exists yet.
    func me() throws -> Person?
    /// Returns the current user, creating the profile with `name` on first use.
    @discardableResult func ensureMe(name: String) throws -> Person
    func person(id: PersonID) throws -> Person?
    /// People in the order of `ids`. Unknown ids are skipped, and an id listed twice gives its person once.
    func people(ids: [PersonID]) throws -> [Person]
    /// Everyone, sorted by name.
    func allPeople() throws -> [Person]
    /// Everyone except the current user, sorted by name.
    func friends() throws -> [Person]
    func add(_ person: Person) throws
    func update(_ person: Person) throws
    /// Keeps a phone number or email for someone, or forgets it with nil. It never leaves this device (see
    /// `PersonRecord.syncFields`), so nothing is sent: an upload would only put this phone's idea of their
    /// name over theirs.
    func setContact(_ contact: String?, for id: PersonID) throws
    /// True for a friend who shares nothing with anyone here: no group, archived and one-to-one ones
    /// included, and no expense, payment, recurring expense, comment, pick or reminder that names them.
    func canDelete(_ id: PersonID) throws -> Bool
    /// Deletes a friend `canDelete` is true for, and throws `DataError.personInUse` for anyone else.
    func delete(_ id: PersonID) throws
    /// Turns a placeholder into a friend who owns the given iCloud user.
    func claim(_ id: PersonID, cloudUserID: String) throws
    /// What one friend owes you across every group.
    func friendBalance(with friend: PersonID) throws -> FriendBalance
    /// A balance for every friend you share a group with, sorted by friend name.
    func friendBalances() throws -> [FriendBalance]
    /// How many expenses from a newer version of Splt are left out of the friend balances: those in groups you are
    /// part of, and the friend too when one is given.
    func unreadableExpenseCount(sharedWith friend: PersonID?) throws -> Int
    /// For every friend you share an expense or payment with, the date of the newest one you are both on.
    func lastSharedDates() throws -> [PersonID: Date]
}
