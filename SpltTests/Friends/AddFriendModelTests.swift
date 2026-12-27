import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Add friend")
struct AddFriendModelTests {
    private func model(_ services: DataServices) -> AddFriendModel {
        AddFriendModel(services: services, defaults: isolatedDefaults())
    }

    @Test func addsAPlaceholderByName() throws {
        let services = try DataServices.inMemory()
        let model = model(services)
        model.name = "  Maya   Chen "
        #expect(model.canAddByName)
        let result = try #require(model.addByName())
        guard case .created(let person) = result else { Issue.record("expected a new person"); return }
        #expect(person.name == "Maya Chen")
        #expect(person.kind == .placeholder)
        #expect(model.name.isEmpty)
        #expect(try services.people.friends().map(\.name) == ["Maya Chen"])
    }

    @Test func doesNotAddTheSameNameTwice() throws {
        let services = try DataServices.inMemory()
        let model = model(services)
        model.name = "Maya"
        _ = model.addByName()
        model.name = "maya"
        let result = try #require(model.addByName())
        guard case .existing = result else { Issue.record("expected the existing person"); return }
        #expect(try services.people.friends().count == 1)
    }

    @Test func emptyNamesAreRefused() throws {
        let services = try DataServices.inMemory()
        let model = model(services)
        model.name = "   "
        #expect(!model.canAddByName)
        #expect(model.addByName() == nil)
        #expect(model.errorMessage != nil)
    }

    @Test func contactsBecomePlaceholdersWithAHint() throws {
        let services = try DataServices.inMemory()
        let model = model(services)
        let results = model.add(contacts: [
            MemberDraft(name: "Priya Nair", contactHint: "priya@example.com"),
            MemberDraft(name: "Diego")
        ])
        #expect(results.count == 2)
        let priya = try #require(try services.people.friends().first { $0.name == "Priya Nair" })
        #expect(priya.contactHint == "priya@example.com")
        #expect(priya.kind == .placeholder)
    }

    @Test func aContactOfTheSameNameNeverChangesWhoAFriendIsPaidAt() throws {
        let services = try DataServices.inMemory()
        let hana = Person(name: "Hana", kind: .placeholder)
        let ken = Person(name: "Ken", contactHint: "ken@example.com", kind: .placeholder)
        let sam = Person(name: "Sam", kind: .friend)
        // joined as a name someone typed, so on Splt whatever the kind says
        let leo = Person(name: "Leo", kind: .placeholder, claimedByCloudUserID: "_leo")
        for person in [hana, ken, sam, leo] { try services.people.add(person) }
        let results = model(services).add(contacts: ["Hana", "Ken", "Sam", "Leo"].map { MemberDraft(name: $0, contactHint: "555-0100") })
        #expect(results.map(\.person.id) == [hana.id, ken.id, sam.id, leo.id])
        #expect(try services.people.person(id: hana.id)?.contactHint == nil)
        #expect(try services.people.person(id: ken.id)?.contactHint == "ken@example.com")
        #expect(try services.people.person(id: sam.id)?.contactHint == nil)
        #expect(try services.people.person(id: leo.id)?.contactHint == nil)
    }

    @Test func acceptingAnInviteAddsThePersonByName() throws {
        let services = try DataServices.inMemory()
        let model = model(services)
        guard case .created(let sam) = try #require(model.accept(FriendInvite(name: "Sam"))) else {
            Issue.record("expected a new person")
            return
        }
        // not on Splt yet, until they join a group with you and take the name over
        #expect(sam.kind == .placeholder)
        #expect(sam.isWithoutTheApp)
    }

    @Test func anOlderLinksIdOnlyRecognisesSomeoneAlreadyHere() throws {
        let services = try DataServices.inMemory()
        let known = Person(name: "Samuel", kind: .friend)
        try services.people.add(known)
        let model = model(services)
        guard case .existing(let person) = try #require(model.accept(FriendInvite(name: "Sam", personID: known.id.rawValue))) else {
            Issue.record("expected the person already here")
            return
        }
        #expect(person.id == known.id)
        #expect(try services.people.friends().count == 1)
    }

    @Test func anOlderLinkFromAPhoneWithoutItsICloudIdNeverMakesAFriendNobodyCanTakeOver() throws {
        // the sender's phone hadn't taken its iCloud id yet, so the link's id is not the one they will join
        // groups as. A friend made with it would sit beside them for good, as a second Sam.
        let services = try DataServices.inMemory()
        let model = model(services)
        let oldID = UUID()
        let result = try #require(model.accept(FriendInvite(name: "Sam", personID: oldID)))
        guard case .created(let sam) = result else { Issue.record("expected a new person"); return }
        #expect(sam.id.rawValue != oldID)
        #expect(sam.kind == .placeholder)
        #expect(sam.isWithoutTheApp)
        #expect(try services.people.person(id: PersonID(rawValue: oldID)) == nil)
        // the same link again finds them by name
        guard case .existing(let again) = try #require(model.accept(FriendInvite(name: "Sam", personID: oldID))) else {
            Issue.record("expected the same person the second time")
            return
        }
        #expect(again.id == sam.id)
        #expect(try services.people.friends().count == 1)
    }

    @Test func anInviteFromYourselfIsRefused() throws {
        let services = try DataServices.inMemory()
        let me = try services.people.ensureMe(name: "Me")
        let model = model(services)
        #expect(model.accept(FriendInvite(name: "Me", personID: me.id.rawValue)) == nil)
        #expect(model.errorMessage != nil)
    }

    @Test func aLinkWithYourOwnInviteNameIsRefused() throws {
        let services = try DataServices.inMemory()
        _ = try services.people.ensureMe(name: "Me")
        let defaults = isolatedDefaults()
        // Account keeps this in step with your name, and older versions let you type it
        defaults.set("Jamie Rivera", forKey: AddFriendModel.inviteNameKey)
        let model = AddFriendModel(services: services, defaults: defaults)
        // your own link, pasted back in: it carries only the name
        #expect(model.accept(FriendInvite(name: "  jamie rivera ")) == nil)
        #expect(model.errorMessage == "That invite is from you.")
        #expect(try services.people.friends().isEmpty)
        // only the exact name: another Jamie is someone else
        model.errorMessage = nil
        guard case .created(let other) = try #require(model.accept(FriendInvite(name: "Jamie"))) else {
            Issue.record("expected a new person")
            return
        }
        #expect(other.name == "Jamie")
        #expect(model.errorMessage == nil)
    }

    @Test func withoutASavedInviteNameYourOwnNameIsRecognised() throws {
        let services = try DataServices.inMemory()
        _ = try services.people.ensureMe(name: "Jamie")
        let model = model(services)
        #expect(model.accept(FriendInvite(name: "Jamie")) == nil)
        #expect(model.errorMessage == "That invite is from you.")
    }

    @Test func anInviteWithNoIdAddsThePersonOnce() throws {
        let services = try DataServices.inMemory()
        let model = model(services)
        let invite = FriendInvite(name: "Sam", personID: nil)
        guard case .created = try #require(model.accept(invite)) else { Issue.record("expected a new person"); return }
        guard case .existing = try #require(model.accept(invite)) else { Issue.record("expected the same person"); return }
        #expect(try services.people.friends().count == 1)
    }

    /// A name that came with two spaces, as from an imported file, is still that friend's name.
    @Test(arguments: ["Ken  Abe", "Ken\u{A0}Abe", " Ken Abe"])
    func aFriendStoredWithExtraSpacesIsNotAddedAgain(stored: String) throws {
        let services = try DataServices.inMemory()
        let ken = Person(name: stored)
        try services.people.add(ken)
        let model = model(services)
        #expect(model.add(contacts: [MemberDraft(name: "Ken Abe", contactHint: "555-0100")]).map(\.person.id) == [ken.id])
        #expect(model.accept(FriendInvite(name: "ken abe", personID: nil))?.person.id == ken.id)
        model.name = "Ken Abe"
        #expect(model.addByName()?.person.id == ken.id)
        #expect(try services.people.friends().map(\.id) == [ken.id])
    }

    // MARK: Hidden and blocked

    /// Two people with one name, one of them hidden: Return means the one in the Friends list, whichever comes first
    /// in the store, and the hidden one stays hidden.
    @Test func returnTakesTheVisibleFriendOfTwoWithTheSameName() throws {
        let services = try DataServices.inMemory()
        for name in ["Alex", "alex"] { try services.people.add(Person(name: name)) }
        let alexes = try services.people.friends()
        for (visible, hidden) in [(alexes[0], alexes[1]), (alexes[1], alexes[0])] {
            for typed in ["Alex", "al"] {
                let defaults = isolatedDefaults()
                let visibility = FriendVisibilityStore(defaults: defaults)
                visibility.set(.hidden, for: hidden.id)
                let model = AddFriendModel(services: services, defaults: defaults)
                model.name = typed
                #expect(model.suggestions.map(\.id) == [visible.id, hidden.id])
                #expect(model.addTyped() == .existing(visible))
                #expect(visibility.state(of: hidden.id) == .hidden)
            }
        }
    }

    @Test func addingAHiddenFriendAgainShowsThem() throws {
        let services = try DataServices.inMemory()
        let maya = Person(name: "Maya")
        try services.people.add(maya)
        let defaults = isolatedDefaults()
        let visibility = FriendVisibilityStore(defaults: defaults)
        let model = AddFriendModel(services: services, defaults: defaults)

        visibility.set(.hidden, for: maya.id)
        model.name = "maya"
        #expect(model.addByName() == .existing(maya))
        #expect(visibility.state(of: maya.id) == nil)

        // an invite from them does the same
        visibility.set(.hidden, for: maya.id)
        #expect(model.accept(FriendInvite(name: "Maya", personID: maya.id.rawValue)) == .existing(maya))
        #expect(visibility.state(of: maya.id) == nil)
        #expect(try services.people.friends().count == 1)
    }

    @Test func addingABlockedFriendAgainNeitherUnblocksNorDuplicatesThem() throws {
        let services = try DataServices.inMemory()
        let maya = Person(name: "Maya")
        try services.people.add(maya)
        let defaults = isolatedDefaults()
        let visibility = FriendVisibilityStore(defaults: defaults)
        visibility.set(.blocked, for: maya.id)
        let model = AddFriendModel(services: services, defaults: defaults)
        model.name = "Maya"
        #expect(model.addByName() == .existing(maya))
        #expect(visibility.state(of: maya.id) == .blocked)
        #expect(try services.people.friends().count == 1)
    }

    // MARK: Your own name

    @Test func yourOwnNameIsNotAFriend() throws {
        let services = try DataServices.inMemory()
        _ = try services.people.ensureMe(name: "Jamie Rivera")
        let model = model(services)
        let words = "That's your own name. For someone else with the same name, add their last name too."
        for name in ["Jamie Rivera", "jamie rivera", "You"] {
            model.name = name
            model.errorMessage = nil
            #expect(model.addByName() == nil)
            #expect(model.errorMessage == words)
        }
        // a contact and an invite bring their name with them, so there is no last name to add to it
        let brought = "That's your own name, so nobody was added. If it's someone else, type a name that tells you apart."
        model.errorMessage = nil
        #expect(model.add(contacts: [MemberDraft(name: "Jamie Rivera", contactHint: "555-0100")]).isEmpty)
        #expect(model.errorMessage == brought)
        model.errorMessage = nil
        #expect(model.accept(FriendInvite(name: "Jamie Rivera", personID: UUID())) == nil)
        #expect(model.errorMessage == brought)
        #expect(try services.people.friends().isEmpty)
    }

    // MARK: Suggestions

    @Test func aHalfTypedNameIsTheFriendItMatches() throws {
        let services = try DataServices.inMemory()
        let sam = Person(name: "Sam Rivera")
        try services.people.add(sam)
        let model = model(services)
        model.name = "Sam"
        #expect(model.suggestions == [sam])
        #expect(model.offersNewPerson)
        #expect(model.addTyped() == .existing(sam))
        #expect(model.name.isEmpty)
        #expect(try services.people.friends().count == 1)

        // the row under it still makes someone new
        model.name = "Sam"
        guard case .created(let other) = try #require(model.addByName()) else {
            Issue.record("expected a new person")
            return
        }
        #expect(other.name == "Sam")
        // now the whole name is someone here
        model.name = "Sam"
        #expect(!model.offersNewPerson)
    }

    @Test func aBlockedPersonIsNeverSuggestedOnlyRecognised() throws {
        let services = try DataServices.inMemory()
        let maya = Person(name: "Maya"), mayaChen = Person(name: "Maya Chen")
        try services.people.add(maya)
        try services.people.add(mayaChen)
        let defaults = isolatedDefaults()
        FriendVisibilityStore(defaults: defaults).set(.blocked, for: maya.id)
        let model = AddFriendModel(services: services, defaults: defaults)
        model.name = "Maya"
        #expect(model.suggestions == [mayaChen])
        #expect(!model.offersNewPerson)
        #expect(model.addTyped() == .existing(maya))
        #expect(try services.people.friends().count == 2)
    }
}
