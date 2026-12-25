import Foundation

/// The placeholders this device has claimed, and who claimed each, and which names other people joined as
/// in which group. It stays on this device and never syncs, so the record format is unchanged and other
/// phones only ever see ordinary edits.
struct ClaimedPlaceholders {
    private static let key = "sync.claimedPlaceholders"
    private static let unconfirmedKey = "sync.unconfirmedClaims"
    private static let joinedKey = "sync.joinedAsNames"
    private let read: (String) -> [String: String]
    private let write: (String, [String: String]) -> Void

    init(defaults: UserDefaults = .standard) {
        read = { defaults.dictionary(forKey: $0) as? [String: String] ?? [:] }
        write = { defaults.set($1, forKey: $0) }
    }

    /// Claims kept only while the store lives, so the phones in one test never share them.
    static func inMemory() -> ClaimedPlaceholders {
        ClaimedPlaceholders(store: MemoryStore())
    }

    private init(store: MemoryStore) {
        read = { store.values[$0] ?? [:] }
        write = { store.values[$0] = $1 }
    }

    private final class MemoryStore {
        var values: [String: [String: String]] = [:]
    }

    /// Placeholder id to the id of the person who claimed it.
    var all: [UUID: UUID] {
        var result: [UUID: UUID] = [:]
        for (placeholder, person) in read(Self.key) {
            guard let from = UUID(uuidString: placeholder), let to = UUID(uuidString: person) else { continue }
            result[from] = to
        }
        return result
    }

    var isEmpty: Bool { all.isEmpty }

    func record(_ placeholder: UUID, claimedBy person: UUID) {
        guard placeholder != person else { return }
        var stored = read(Self.key)
        stored[placeholder.uuidString] = person.uuidString
        write(Self.key, stored)
    }

    /// Forgets the claim and anything still kept to undo it.
    func forget(_ placeholder: UUID) {
        var stored = read(Self.key)
        if stored.removeValue(forKey: placeholder.uuidString) != nil {
            write(Self.key, stored)
        }
        confirm(placeholder)
    }

    /// Who a placeholder stands for now, following a placeholder that was itself merged into
    /// someone later. Nil when it was never claimed here, or the claims lead back to it.
    func person(for placeholder: UUID) -> UUID? {
        Self.resolve(placeholder, in: all)
    }

    static func resolve(_ placeholder: UUID, in claims: [UUID: UUID]) -> UUID? {
        var seen: Set<UUID> = [placeholder]
        var current = placeholder
        while let next = claims[current] {
            guard seen.insert(next).inserted else { return nil }
            current = next
        }
        return current == placeholder ? nil : current
    }

    // MARK: Who joined as a name, in each group

    /// For each name added by hand, the iCloud user who joined as it in each group zone whose copy of the
    /// name says so. A name is one record here with a copy in every group that has it, and anyone in a group
    /// can write that group's copy. So a copy is only believed about its own group: what one group says
    /// never reaches another, whose members have nothing to do with it.
    var joinedByName: [String: [String: String]] {
        var result: [String: [String: String]] = [:]
        for (key, user) in read(Self.joinedKey) {
            guard let slash = key.firstIndex(of: "/") else { continue }
            result[String(key[..<slash]), default: [:]][String(key[key.index(after: slash)...])] = user
        }
        return result
    }

    /// The groups someone has joined as this name in, each with that iCloud user.
    func joined(as name: String) -> [String: String] {
        joinedByName[name.uppercased()] ?? [:]
    }

    /// Who joined as the name in one group, or nil when nobody has as far as this device knows. `mark` is what
    /// the name's own record says, which only counts for a name no group has said anything about.
    func whoJoined(as name: String, in zone: String?, recordSays mark: String?) -> String? {
        let groups = joined(as: name)
        return groups.isEmpty ? mark : zone.flatMap { groups[$0] }
    }

    /// The first word about a name in a group stands. iCloud takes only one person's save of who joined as
    /// it, and nothing this app does writes another over that.
    func noteJoined(_ user: String, as name: String, in zone: String) {
        let key = name.uppercased() + "/" + zone
        var stored = read(Self.joinedKey)
        guard stored[key] == nil else { return }
        stored[key] = user
        write(Self.joinedKey, stored)
    }

    // MARK: Claims iCloud has not confirmed

    /// A claim made here for an iCloud user, until the group's iCloud has taken this phone's word that
    /// the name is theirs. Two people can take the same name before either phone has heard of the
    /// other. The one whose word arrives second gives back what it moved, and this is what it moved.
    struct Unconfirmed: Codable, Equatable, Sendable {
        /// The person everything was moved to.
        var claimant: UUID
        /// The iCloud user written on the name.
        var user: String
        var moved: [Moved]
        /// The name the claimant is to be called by once the claim stands, when they had none of their own.
        var wanted: WantedName?

        struct WantedName: Codable, Equatable, Sendable {
            var name: String
            /// What the claimant was called when they joined. Anything else by then is a name they chose.
            var earlier: String
            /// The group they joined as the name in.
            var zone: String
        }

        struct Moved: Codable, Equatable, Sendable {
            /// `SyncRecordType.rawValue`.
            var type: String
            var recordName: String
            /// The record's modified date once the claim had changed it. Only a record still at that date
            /// is given back: a later one is somebody's newer version, which stands.
            var stamp: Date
            var undo: Undo
        }

        enum Undo: Codable, Equatable, Sendable {
            /// The record named only the name that was taken, so every mention of the claimant came from it.
            case rename
            /// The record named the claimant as well. These are its fields from before.
            case restore(StoredFields)
            /// The claim made this record, or brought it back from deleted.
            case remove
        }
    }

    /// Remembers a claim, or more records moved for one that is already remembered.
    func noteUnconfirmed(_ claim: Unconfirmed, for placeholder: UUID) {
        var claim = claim
        if let earlier = unconfirmed(for: placeholder), earlier.claimant == claim.claimant, earlier.user == claim.user {
            let again = Set(claim.moved.map { $0.type + $0.recordName })
            claim.moved = earlier.moved.filter { !again.contains($0.type + $0.recordName) } + claim.moved
            claim.wanted = claim.wanted ?? earlier.wanted
        }
        store(claim, for: placeholder)
    }

    /// Someone with no name of their own joined as `name`, and is to be called by it. Two people can pick the
    /// same name at the same moment and only one of them gets it, so the name waits until the group's iCloud
    /// has taken this phone's word. Sync gives it to them then (`SyncStoreAdapter.takeWantedName`), and
    /// forgets it when the name went to the other person. Returns false when nothing is waiting to be
    /// confirmed, which is when the name can be taken at once.
    @discardableResult
    func noteNameWanted(_ name: String, earlier: String, in zone: String, for placeholder: UUID) -> Bool {
        guard var claim = unconfirmed(for: placeholder) else { return false }
        claim.wanted = Unconfirmed.WantedName(name: name, earlier: earlier, zone: zone)
        store(claim, for: placeholder)
        return true
    }

    func dropNameWanted(for placeholder: UUID) {
        guard var claim = unconfirmed(for: placeholder), claim.wanted != nil else { return }
        claim.wanted = nil
        store(claim, for: placeholder)
    }

    /// True while a name waits for its claim to stand. Nobody is asked what they are called meanwhile.
    var hasNameWanted: Bool {
        read(Self.unconfirmedKey).values.contains { text in
            (try? JSONDecoder().decode(Unconfirmed.self, from: Data(text.utf8)))?.wanted != nil
        }
    }

    /// Leaves only `moved` to give back for a claim: the rest has been, in a group where the name turned
    /// out to be someone else's.
    func keepUnconfirmed(_ moved: [Unconfirmed.Moved], for placeholder: UUID) {
        guard var claim = unconfirmed(for: placeholder) else { return }
        claim.moved = moved
        store(claim, for: placeholder)
    }

    private func store(_ claim: Unconfirmed, for placeholder: UUID) {
        guard let data = try? JSONEncoder().encode(claim), let text = String(data: data, encoding: .utf8) else { return }
        var stored = read(Self.unconfirmedKey)
        stored[placeholder.uuidString] = text
        write(Self.unconfirmedKey, stored)
    }

    func unconfirmed(for placeholder: UUID) -> Unconfirmed? {
        guard let text = read(Self.unconfirmedKey)[placeholder.uuidString] else { return nil }
        return try? JSONDecoder().decode(Unconfirmed.self, from: Data(text.utf8))
    }

    /// The claim stands, so there is nothing left to give back. The claim itself is still remembered.
    func confirm(_ placeholder: UUID) {
        var stored = read(Self.unconfirmedKey)
        guard stored.removeValue(forKey: placeholder.uuidString) != nil else { return }
        write(Self.unconfirmedKey, stored)
    }
}

/// A record's synced fields in a form that can be written down.
struct StoredFields: Codable, Equatable, Sendable {
    private var strings: [String: String] = [:]
    private var ints: [String: Int64] = [:]
    private var doubles: [String: Double] = [:]
    private var dates: [String: Date] = [:]
    private var datas: [String: Data] = [:]

    init(_ fields: SyncFields) {
        for (key, value) in fields.values {
            switch value {
            case .string(let value): strings[key] = value
            case .int(let value): ints[key] = value
            case .double(let value): doubles[key] = value
            case .date(let value): dates[key] = value
            case .data(let value): datas[key] = value
            }
        }
    }

    var fields: SyncFields {
        var values: [String: SyncValue] = [:]
        for (key, value) in strings { values[key] = .string(value) }
        for (key, value) in ints { values[key] = .int(value) }
        for (key, value) in doubles { values[key] = .double(value) }
        for (key, value) in dates { values[key] = .date(value) }
        for (key, value) in datas { values[key] = .data(value) }
        return SyncFields(values)
    }
}
