import Foundation
import SpltCore

/// Notes about an expense or payment where a change made on this device lost to a newer one from
/// another device, or brought back one someone deleted. They stay on this device and never sync,
/// so the record format is unchanged; the expense or payment shows the note until it is dismissed.
struct SyncConflictNotes {
    struct Note: Codable, Hashable, Sendable {
        enum Kind: String, Codable, Sendable {
            /// Your change was replaced by a newer version.
            case replaced
            /// Your change brought back an expense that was deleted elsewhere.
            case revived
            /// The expense was deleted elsewhere after your change, so your change was not kept.
            case deletedElsewhere
            /// It arrived naming a placeholder claimed here, but that person and the one who claimed
            /// them both hold an amount in it, so it could not be moved over.
            case claimBlocked
        }

        var kind: Kind
        var title: String
        /// Who made the version that won, when its history says.
        var editor: PersonID?
        var date: Date
    }

    private static let key = "sync.conflictNotes"
    private let read: () -> Data?
    private let write: (Data?) -> Void

    init(defaults: UserDefaults = .standard) {
        read = { defaults.data(forKey: Self.key) }
        write = { defaults.set($0, forKey: Self.key) }
    }

    /// Notes kept only while the store lives, for in-memory services, so tests never share them.
    static func inMemory() -> SyncConflictNotes {
        SyncConflictNotes(store: MemoryStore())
    }

    private init(store: MemoryStore) {
        read = { store.data }
        write = { store.data = $0 }
    }

    private final class MemoryStore {
        var data: Data?
    }

    private var all: [String: Note] {
        guard let data = read() else { return [:] }
        return (try? JSONDecoder().decode([String: Note].self, from: data)) ?? [:]
    }

    private func save(_ notes: [String: Note]) {
        write(try? JSONEncoder().encode(notes))
    }

    func note(for expense: ExpenseID) -> Note? {
        all[expense.rawValue.uuidString]
    }

    func record(_ note: Note, for expense: ExpenseID) {
        record(note, key: expense.rawValue.uuidString)
    }

    func dismiss(_ expense: ExpenseID) {
        dismiss(key: expense.rawValue.uuidString)
    }

    func note(for payment: PaymentID) -> Note? {
        all[payment.rawValue.uuidString]
    }

    func record(_ note: Note, for payment: PaymentID) {
        record(note, key: payment.rawValue.uuidString)
    }

    func dismiss(_ payment: PaymentID) {
        dismiss(key: payment.rawValue.uuidString)
    }

    private func record(_ note: Note, key: String) {
        var notes = all
        notes[key] = note
        // only the latest few matter
        if notes.count > 50, let oldest = notes.min(by: { $0.value.date < $1.value.date })?.key {
            notes.removeValue(forKey: oldest)
        }
        save(notes)
    }

    private func dismiss(key: String) {
        var notes = all
        guard notes.removeValue(forKey: key) != nil else { return }
        save(notes)
    }

    /// The note for an expense this device changed while another version arrived, or nil when
    /// nothing typed here was lost or revived. `localWins` is the merge policy's answer.
    ///
    /// A change counts when the local copy has an edit in its history the other copy lacks, or
    /// when the local copy was deleted. Bookkeeping that every device works out adds no edit.
    static func note(local: ExpenseRecord, remote: SyncPayload, localWins: Bool, now: Date) -> Note? {
        let theirs = ExpenseEditHistory.entries(in: remote.fields.data("editHistory") ?? Data("[]".utf8))
        let theirIDs = Set(theirs.map(\.id))
        let editedHere = local.history.contains { !theirIDs.contains($0.id) }
        let deletedHere = local.deletedAt != nil && remote.deletedAt == nil
        guard editedHere || deletedHere else { return nil }
        if localWins {
            guard editedHere, local.deletedAt == nil, remote.deletedAt != nil else { return nil }
            return Note(kind: .revived, title: local.title, editor: nil, date: now)
        }
        if remote.deletedAt != nil, local.deletedAt == nil {
            return Note(kind: .deletedElsewhere, title: local.title, editor: nil, date: now)
        }
        let title = remote.fields.string("title") ?? local.title
        return Note(kind: .replaced, title: title, editor: theirs.last?.editor, date: now)
    }

    /// The note for a payment this device changed while another version arrived, or nil when
    /// nothing done here was lost or revived. A payment keeps no history, so a change counts when
    /// the two copies differ. `claims` are the placeholders claimed here: a copy that differs only
    /// by naming one of them is the same payment, so a claim moving it over is no change of yours.
    static func note(local: PaymentRecord, remote: SyncPayload, localWins: Bool, now: Date, claims: [UUID: UUID] = [:]) -> Note? {
        var theirs = remote.fields
        for key in ["payerID", "receiverID"] {
            guard let id = theirs.uuid(key), let person = ClaimedPlaceholders.resolve(id, in: claims) else { continue }
            theirs.set(key, person)
        }
        let mine = local.syncFields
        let fieldsDiffer = mine.values.contains { theirs.values[$0.key] != $0.value }
        let localDeleted = local.deletedAt != nil
        let remoteDeleted = remote.deletedAt != nil
        if localWins {
            guard !localDeleted, remoteDeleted else { return nil }
            return Note(kind: .revived, title: "", editor: nil, date: now)
        }
        if remoteDeleted {
            guard !localDeleted else { return nil }
            return Note(kind: .deletedElsewhere, title: "", editor: nil, date: now)
        }
        guard fieldsDiffer || localDeleted else { return nil }
        return Note(kind: .replaced, title: "", editor: nil, date: now)
    }
}
