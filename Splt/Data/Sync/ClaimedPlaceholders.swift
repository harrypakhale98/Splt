import Foundation

/// The placeholders this device has claimed, and who claimed each. It stays on this device and
/// never syncs, so the record format is unchanged and other phones only ever see ordinary edits.
struct ClaimedPlaceholders {
    private static let key = "sync.claimedPlaceholders"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Placeholder id to the id of the person who claimed it.
    var all: [UUID: UUID] {
        let stored = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        var result: [UUID: UUID] = [:]
        for (placeholder, person) in stored {
            guard let from = UUID(uuidString: placeholder), let to = UUID(uuidString: person) else { continue }
            result[from] = to
        }
        return result
    }

    var isEmpty: Bool { all.isEmpty }

    func record(_ placeholder: UUID, claimedBy person: UUID) {
        guard placeholder != person else { return }
        var stored = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        stored[placeholder.uuidString] = person.uuidString
        defaults.set(stored, forKey: Self.key)
    }

    func forget(_ placeholder: UUID) {
        guard var stored = defaults.dictionary(forKey: Self.key) as? [String: String],
              stored.removeValue(forKey: placeholder.uuidString) != nil else { return }
        defaults.set(stored, forKey: Self.key)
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
}
