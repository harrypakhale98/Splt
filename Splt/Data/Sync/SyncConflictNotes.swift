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

    /// The note for an expense with nothing waiting to be sent here, when the version that arrives
    /// lacks an edit this person made. Their edit reached iCloud, and a later save from a phone that
    /// never saw it replaced the whole record. Nil unless that is certain.
    ///
    /// A history only grows at its end. So the other phone saw every edit up to the last one both
    /// histories hold, and none of the edits here after it. With an edit in common that settles it,
    /// also when a version with a size limit has cut older edits from the start: what is cut there
    /// was seen.
    ///
    /// With no edit in common the histories cannot tell. The other phone may never have seen the
    /// edits here. Or it saw them all, and an older version of the app dropped a history it could
    /// not read, or a limit cut it right down. Then the arriving version itself has to show that it
    /// was made without them (`overwrites`), and when it does not, nothing is noted.
    ///
    /// An edit only counts when this person typed it: `me` made it, and it is not a fold of picked
    /// items, which their phone works out by itself and works out again when it is lost.
    static func note(sent local: ExpenseRecord, remote: SyncPayload, me: PersonID?, now: Date) -> Note? {
        // only a newer version replaces a change, and an expense deleted on both sides shows no difference
        guard let me, remote.modifiedAt > local.modifiedAt, local.deletedAt == nil || remote.deletedAt == nil else {
            return nil
        }
        let mine = local.history
        guard !mine.isEmpty else { return nil }
        let theirs = ExpenseEditHistory.entries(in: remote.fields.data("editHistory") ?? Data("[]".utf8))
        let theirIDs = Set(theirs.map(\.id))
        let lastShared = mine.lastIndex { theirIDs.contains($0.id) }
        let unseen = mine[(lastShared.map { $0 + 1 } ?? 0)...]
        let lost = unseen.filter { $0.editor == me && !isFold($0) }
        guard !lost.isEmpty else { return nil }
        let myIDs = Set(mine.map(\.id))
        let added = theirs.filter { !myIDs.contains($0.id) }
        if lastShared == nil, !overwrites(lost, local: local, remote: remote, added: added) { return nil }
        if remote.deletedAt != nil {
            return Note(kind: .deletedElsewhere, title: local.title, editor: nil, date: now)
        }
        let title = remote.fields.string("title") ?? local.title
        // the last edit this device has not seen made the version that won, if any edit did
        return Note(kind: .replaced, title: title, editor: added.last?.editor, date: now)
    }

    /// A fold of picked items takes its id from what it changed (`ItemClaimFold.editID`), which makes
    /// it a version 5 UUID. An edit a person types gets a random one, version 4.
    private static func isFold(_ entry: ExpenseEditEntry) -> Bool {
        entry.id.uuid.6 >> 4 == 5
    }

    /// Whether the arriving version shows it was made without the edits lost here, for when the two
    /// histories share nothing. `added` are its edits, oldest first.
    ///
    /// Its own edits can say so: the first to change the title, or the total, changed it from the
    /// very value this person had changed it from, which is not what is here now. The two were made
    /// side by side. Or the title, total, payers, split or note this person set is no longer there,
    /// though none of its edits changed it. A version built on the edits here does neither, whatever
    /// became of its history. The other fields are not asked: not every version writes them back
    /// the same, so a difference there proves nothing.
    private static func overwrites(
        _ lost: [ExpenseEditEntry], local: ExpenseRecord, remote: SyncPayload, added: [ExpenseEditEntry]
    ) -> Bool {
        if let from = added.first(where: { $0.changedFields.contains(.title) })?.previousTitle, from != local.title,
           lost.contains(where: { $0.changedFields.contains(.title) && $0.previousTitle == from }) {
            return true
        }
        let total = Money(minorUnits: local.totalMinorUnits, currencyCode: local.currencyCode)
        if let from = added.first(where: { $0.changedFields.contains(.total) })?.previousTotal, from != total,
           lost.contains(where: { $0.changedFields.contains(.total) && $0.previousTotal == from }) {
            return true
        }
        let changedThere = Set(added.flatMap { $0.changedFields })
        let changedHere = Set(lost.flatMap { $0.changedFields })
        let fields = remote.fields
        for field in changedHere.subtracting(changedThere) {
            switch field {
            case .title:
                if let title = fields.string("title"), title != local.title { return true }
            case .total:
                if let units = fields.int("totalMinorUnits"), let code = fields.string("currencyCode"),
                   Money(minorUnits: units, currencyCode: code.uppercased()) != total {
                    return true
                }
            case .payers:
                if differ([PersonID: Money].self, fields.data("payers"), local.payersData) { return true }
            case .split:
                if differ(SplitDefinition.self, fields.data("split"), local.splitData) { return true }
            case .note:
                if (fields.string("note") ?? "") != local.note { return true }
            case .date, .category, .group, .receipt, .location, .recurrence:
                continue
            }
        }
        return false
    }

    /// True when both blobs can be read and hold different values. One that cannot be read proves nothing.
    private static func differ<Value: Decodable & Equatable>(_ type: Value.Type, _ theirs: Data?, _ mine: Data) -> Bool {
        guard let theirs, theirs != mine, let there = try? RecordCoding.decode(type, from: theirs),
              let here = try? RecordCoding.decode(type, from: mine) else { return false }
        return there != here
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
