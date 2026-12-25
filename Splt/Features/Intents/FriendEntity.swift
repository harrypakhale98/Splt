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

    /// The same words in Siri, Shortcuts and Spotlight, and as Search says it in the app.
    var subtitle: LocalizedStringResource {
        isOnSplt ? "Splt friend" : "Added by name"
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: subtitle)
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

    /// Being on Splt belongs to the person, not to a group: anyone but someone added by name who hasn't claimed it.
    static func isOnSplt(_ person: Person) -> Bool {
        !(person.isPlaceholder && person.claimedByCloudUserID == nil)
    }
}

struct FriendEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [FriendEntity] {
        let wanted = Set(identifiers)
        return IntentFriends.all().filter { wanted.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [FriendEntity] {
        IntentFriends.all().filter {
            $0.name.range(of: string, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    @MainActor
    func suggestedEntities() async throws -> [FriendEntity] {
        IntentFriends.all()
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
}
