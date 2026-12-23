import Foundation
import SpltCore

/// A group someone else shared with this person that iCloud took off this device, though they
/// never asked to leave it.
struct TakenAwayGroup: Codable, Hashable, Identifiable {
    let id: GroupID
    /// The group's name as it was just before it went.
    let name: String
    /// When this device found out.
    let date: Date
}

/// The shared groups that went from this device without the person leaving them: the owner deleted
/// the group, stopped sharing it or removed them. It stays on this device: it never syncs or goes
/// into a Splt backup file. A group waits here until the person has been told, or until it comes back.
struct TakenAwayGroupsStore {
    /// Posted after the list changed, on the thread that changed it. Sync and the screens both
    /// change it on the main thread.
    static let didChange = Notification.Name("TakenAwayGroupsStore.didChange")

    private static let key = "sync.takenAwayGroups"
    private let read: () -> Data?
    private let write: (Data?) -> Void

    init(defaults: UserDefaults = .standard) {
        read = { defaults.data(forKey: Self.key) }
        write = { data in
            if let data {
                defaults.set(data, forKey: Self.key)
            } else {
                defaults.removeObject(forKey: Self.key)
            }
        }
    }

    /// A list kept only while the store lives, for in-memory services, so tests never share it
    /// and never leave a group waiting in the app's own settings.
    static func inMemory() -> TakenAwayGroupsStore {
        TakenAwayGroupsStore(store: MemoryStore())
    }

    private init(store: MemoryStore) {
        read = { store.data }
        write = { store.data = $0 }
    }

    private final class MemoryStore {
        var data: Data?
    }

    /// The groups the person has not been told about yet, oldest first.
    var groups: [TakenAwayGroup] {
        guard let data = read() else { return [] }
        return (try? JSONDecoder().decode([TakenAwayGroup].self, from: data)) ?? []
    }

    /// Remembers a group that was taken away. A group already waiting keeps one entry, the latest.
    func add(_ group: TakenAwayGroup) {
        var list = groups.filter { $0.id != group.id }
        list.append(group)
        list.sort { ($0.date, $0.id) < ($1.date, $1.id) }
        save(list)
    }

    /// The person has been told about these groups.
    func acknowledge(_ ids: [GroupID]) {
        remove(Set(ids))
    }

    /// The group is on this device again, so there is nothing left to tell.
    func cameBack(_ id: GroupID) {
        remove([id])
    }

    private func remove(_ ids: Set<GroupID>) {
        let all = groups
        let kept = all.filter { !ids.contains($0.id) }
        guard kept.count != all.count else { return }
        save(kept)
    }

    private func save(_ list: [TakenAwayGroup]) {
        let data: Data? = list.isEmpty ? nil : (try? JSONEncoder().encode(list))
        write(data)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}
