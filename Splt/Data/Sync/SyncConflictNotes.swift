import Foundation
import SpltCore

/// Notes about an expense where a change made on this device lost to a newer one from another
/// device, or brought back an expense someone deleted. They stay on this device and never sync,
/// so the record format is unchanged; the expense shows the note until it is dismissed.
struct SyncConflictNotes {
    struct Note: Codable, Hashable, Sendable {
        enum Kind: String, Codable, Sendable {
            /// Your change was replaced by a newer version.
            case replaced
            /// Your change brought back an expense that was deleted elsewhere.
            case revived
            /// The expense was deleted elsewhere after your change, so your change was not kept.
            case deletedElsewhere
        }

        var kind: Kind
        var title: String
        /// Who made the version that won, when its history says.
        var editor: PersonID?
        var date: Date
    }

    private static let key = "sync.conflictNotes"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var all: [String: Note] {
        guard let data = defaults.data(forKey: Self.key) else { return [:] }
        return (try? JSONDecoder().decode([String: Note].self, from: data)) ?? [:]
    }

    private func save(_ notes: [String: Note]) {
        defaults.set(try? JSONEncoder().encode(notes), forKey: Self.key)
    }

    func note(for expense: ExpenseID) -> Note? {
        all[expense.rawValue.uuidString]
    }

    func record(_ note: Note, for expense: ExpenseID) {
        var notes = all
        notes[expense.rawValue.uuidString] = note
        // only the latest few matter
        if notes.count > 50, let oldest = notes.min(by: { $0.value.date < $1.value.date })?.key {
            notes.removeValue(forKey: oldest)
        }
        save(notes)
    }

    func dismiss(_ expense: ExpenseID) {
        var notes = all
        guard notes.removeValue(forKey: expense.rawValue.uuidString) != nil else { return }
        save(notes)
    }

    /// The note for an expense this device changed while another version arrived, or nil when
    /// nothing typed here was lost or revived. `localWins` is the merge policy's answer.
    ///
    /// A change counts when the local copy has an edit in its history the other copy lacks, or
    /// when the local copy was deleted. Bookkeeping that every device works out adds no edit.
    static func note(local: ExpenseRecord, remote: SyncPayload, localWins: Bool, now: Date) -> Note? {
        let theirs = (try? RecordCoding.decode([ExpenseEditEntry].self, from: remote.fields.data("editHistory") ?? Data("[]".utf8))) ?? []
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
}
