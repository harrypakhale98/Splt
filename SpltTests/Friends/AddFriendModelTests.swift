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
        let model = model(services)
        model.inviteName = "Jamie Rivera"
        // your own link, pasted back in: it carries only the name now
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

    @Test func theInviteNeedsYourName() throws {
        let services = try DataServices.inMemory()
        let me = try services.people.ensureMe(name: String(localized: "You"))
        let model = model(services)
        #expect(model.myInvite == nil)
        model.inviteName = "  Jamie "
        let invite = try #require(model.myInvite)
        #expect(invite.name == "Jamie")
        // the link carries the name only
        #expect(invite.personID == nil)
        #expect(!invite.url.absoluteString.contains(me.id.rawValue.uuidString))
    }

    @Test func theInviteNameIsRemembered() throws {
        let services = try DataServices.inMemory()
        let defaults = isolatedDefaults()
        AddFriendModel(services: services, defaults: defaults).inviteName = "Jamie"
        #expect(AddFriendModel(services: services, defaults: defaults).inviteName == "Jamie")
    }

    @Test func anInviteWithNoIdAddsThePersonOnce() throws {
        let services = try DataServices.inMemory()
        let model = model(services)
        let invite = FriendInvite(name: "Sam", personID: nil)
        guard case .created = try #require(model.accept(invite)) else { Issue.record("expected a new person"); return }
        guard case .existing = try #require(model.accept(invite)) else { Issue.record("expected the same person"); return }
        #expect(try services.people.friends().count == 1)
    }
}
