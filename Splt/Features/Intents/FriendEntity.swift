import AppIntents
import CoreSpotlight
import Foundation
import SpltCore

/// A friend, as Siri, Shortcuts and Spotlight know them.
struct FriendEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Friend")
    static let defaultQuery = FriendEntityQuery()

    var id: UUID

    @Property(title: "Name")
    var name: String

    /// False for someone added by name, whom nobody has joined as yet. They may well use Splt.
    var isOnSplt: Bool

    /// The Face ID lock is on, so this stands for a friend a shortcut was saved with, without their name.
    var isHidden = false

    /// Stands for a friend a shortcut was saved with who is deleted or blocked since.
    var isMissing = false

    /// The same words in Siri, Shortcuts and Spotlight, and as Search says it in the app.
    var subtitle: LocalizedStringResource {
        if isHidden { return "Splt Is Locked" }
        return isOnSplt ? "Splt friend" : "Added by name"
    }

    var displayRepresentation: DisplayRepresentation {
        isMissing ? DisplayRepresentation(title: "\(name)") : DisplayRepresentation(title: "\(name)", subtitle: subtitle)
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = CSSearchableItemAttributeSet(contentType: .content)
        attributes.title = name
        attributes.displayName = name
        attributes.contentDescription = String(localized: subtitle)
        attributes.keywords = [name, "Splt", "friend"]
        return attributes
    }

    init(id: UUID, name: String, isOnSplt: Bool = true) {
        self.id = id
        // before the name, whose @Property setter needs everything else set
        self.isOnSplt = isOnSplt
        self.name = name
    }

    init(_ person: Person) {
        self.init(id: person.id.rawValue, name: person.name, isOnSplt: Self.isOnSplt(person))
    }

    /// The same friend without their name. The id stays, so a shortcut saved with them still runs for them.
    var hidden: FriendEntity {
        var entity = FriendEntity(id: id, name: String(localized: "Hidden Friend"))
        entity.isHidden = true
        return entity
    }

    /// In place of a friend who can't be found, so an intent can say so.
    static func missing(_ id: UUID) -> FriendEntity {
        var entity = FriendEntity(id: id, name: String(localized: "Friend Not Found"))
        entity.isMissing = true
        return entity
    }

    /// Being on Splt belongs to the person, not to a group: anyone but someone added by name who hasn't claimed it.
    static func isOnSplt(_ person: Person) -> Bool {
        !(person.isPlaceholder && person.claimedByCloudUserID == nil)
    }
}

struct FriendEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [FriendEntity] {
        IntentFriends.saved(identifiers)
    }

    @MainActor
    func entities(matching string: String) async throws -> [FriendEntity] {
        try IntentFriends.matching(string)
    }

    @MainActor
    func suggestedEntities() async throws -> [FriendEntity] {
        IntentFriends.suggested()
    }
}

/// The friends that intents may offer: everyone except you and people you blocked.
@MainActor
enum IntentFriends {
    static func all(services: DataServices? = IntentServices.shared.live(), visibility: FriendVisibilityStore = FriendVisibilityStore()) -> [FriendEntity] {
        guard let services else { return [] }
        let blocked = visibility.ids(in: .blocked)
        return ((try? services.people.friends()) ?? []).filter { !blocked.contains($0.id) }.map(FriendEntity.init)
    }

    /// The friends to pick from, and the ones a Siri phrase can name. None while the Face ID lock is on.
    static func suggested(
        services: DataServices? = IntentServices.shared.live(), visibility: FriendVisibilityStore = FriendVisibilityStore(),
        store: UserDefaults = .standard
    ) -> [FriendEntity] {
        IntentLock.hidesNames(store: store) ? [] : all(services: services, visibility: visibility)
    }

    /// The friends whose name has these words in it, found as the app's own search finds them. Finding nobody is an
    /// error, and so are no words at all and asking while the Face ID lock is on: an empty answer would let a
    /// shortcut go on without the friend it asked for.
    static func matching(
        _ string: String, services: DataServices? = IntentServices.shared.live(),
        visibility: FriendVisibilityStore = FriendVisibilityStore(), store: UserDefaults = .standard
    ) throws -> [FriendEntity] {
        guard !IntentLock.hidesNames(store: store) else { throw IntentError.namesHidden() }
        let words = NameSearch.words(in: string)
        let found = all(services: services, visibility: visibility).filter { NameSearch.matches($0.name, words) }
        guard !words.isEmpty, !found.isEmpty else { throw IntentError(.unknownFriend) }
        return found
    }

    /// The friends a shortcut was saved with. While the Face ID lock is on they come back without their names, so
    /// the shortcut still runs for the right friend. One who can't be found comes back as missing: the system drops
    /// an id left out here, and the shortcut would run as if no friend was chosen.
    static func saved(
        _ identifiers: [UUID], services: DataServices? = IntentServices.shared.live(),
        visibility: FriendVisibilityStore = FriendVisibilityStore(), store: UserDefaults = .standard
    ) -> [FriendEntity] {
        let friends = all(services: services, visibility: visibility)
        let hidesNames = IntentLock.hidesNames(store: store)
        return identifiers.map { id in
            guard let friend = friends.first(where: { $0.id == id }) else { return .missing(id) }
            return hidesNames ? friend.hidden : friend
        }
    }
}
