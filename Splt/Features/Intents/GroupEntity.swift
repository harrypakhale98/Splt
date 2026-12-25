import AppIntents
import CoreSpotlight
import Foundation
import SpltCore

/// A group, as Siri, Shortcuts and Spotlight know it.
struct GroupEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Group")
    static let defaultQuery = GroupEntityQuery()

    var id: UUID

    @Property(title: "Name")
    var name: String

    /// The Face ID lock is on, so this stands for a group a shortcut was saved with, without its name.
    var isHidden = false

    /// Stands for a group a shortcut was saved with that is deleted, archived or left since.
    var isMissing = false

    var displayRepresentation: DisplayRepresentation {
        if isMissing { return DisplayRepresentation(title: "\(name)") }
        return isHidden
            ? DisplayRepresentation(title: "\(name)", subtitle: "Splt Is Locked")
            : DisplayRepresentation(title: "\(name)", subtitle: "Splt group")
    }

    init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }

    init(_ group: SplitGroup) {
        self.init(id: group.id.rawValue, name: group.name)
    }

    /// The same group without its name. The id stays, so a shortcut or Focus saved with it still uses it.
    var hidden: GroupEntity {
        var entity = GroupEntity(id: id, name: String(localized: "Hidden Group"))
        entity.isHidden = true
        return entity
    }

    /// In place of a group that can't be found, so an intent can say so.
    static func missing(_ id: UUID) -> GroupEntity {
        var entity = GroupEntity(id: id, name: String(localized: "Group Not Found"))
        entity.isMissing = true
        return entity
    }
}

struct GroupEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [GroupEntity] {
        IntentGroups.saved(identifiers)
    }

    @MainActor
    func entities(matching string: String) async throws -> [GroupEntity] {
        try IntentGroups.matching(string)
    }

    @MainActor
    func suggestedEntities() async throws -> [GroupEntity] {
        IntentGroups.suggested()
    }
}

/// Active groups that people made, without the hidden two person groups behind friends.
@MainActor
enum IntentGroups {
    static func all(services: DataServices? = IntentServices.shared.live(), left: LeftGroupsStore = LeftGroupsStore()) -> [GroupEntity] {
        guard let services else { return [] }
        return ((try? services.groups.groups(includeArchived: false)) ?? [])
            .filter { $0.kind != .friend && !left.contains($0.id) }
            .map(GroupEntity.init)
    }

    // the three below hide names while the Face ID lock is on, and say when a group can't be found, as
    // `IntentFriends` does

    static func suggested(
        services: DataServices? = IntentServices.shared.live(), left: LeftGroupsStore = LeftGroupsStore(),
        store: UserDefaults = .standard
    ) -> [GroupEntity] {
        IntentLock.hidesNames(store: store) ? [] : all(services: services, left: left)
    }

    static func matching(
        _ string: String, services: DataServices? = IntentServices.shared.live(), left: LeftGroupsStore = LeftGroupsStore(),
        store: UserDefaults = .standard
    ) throws -> [GroupEntity] {
        guard !IntentLock.hidesNames(store: store) else { throw IntentError.namesHidden() }
        let found = all(services: services, left: left).filter {
            $0.name.range(of: string, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        guard !found.isEmpty else { throw IntentError(.unknownGroup) }
        return found
    }

    static func saved(
        _ identifiers: [UUID], services: DataServices? = IntentServices.shared.live(), left: LeftGroupsStore = LeftGroupsStore(),
        store: UserDefaults = .standard
    ) -> [GroupEntity] {
        let groups = all(services: services, left: left)
        let hidesNames = IntentLock.hidesNames(store: store)
        return identifiers.map { id in
            guard let group = groups.first(where: { $0.id == id }) else { return .missing(id) }
            return hidesNames ? group.hidden : group
        }
    }
}
