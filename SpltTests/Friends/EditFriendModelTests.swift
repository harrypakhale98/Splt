import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Edit friend")
struct EditFriendModelTests {
    private func stored(_ id: PersonID, _ fixture: Fixture) throws -> Person {
        try #require(try fixture.services.people.person(id: id))
    }

    private func addHana(_ fixture: Fixture, contact: String? = nil) throws -> Person {
        let hana = Person(name: "Hana", contactHint: contact, kind: .placeholder)
        try fixture.services.people.add(hana)
        return hana
    }

    @Test func aNameAddedHereIsTrimmedAndSaved() throws {
        let fixture = try Fixture()
        let hana = try addHana(fixture)
        let model = EditFriendModel(friend: hana, services: fixture.services)
        #expect(model.canRename)
        #expect(!model.hasChanges)
        model.name = "  Hana   Sato "
        #expect(model.save())
        #expect(try stored(hana.id, fixture).name == "Hana Sato")
        model.name = "   "
        #expect(!model.canSave)
        #expect(!model.save())
        #expect(try stored(hana.id, fixture).name == "Hana Sato")
    }

    /// Their own iPhone sends its name out again over any other.
    @Test func aFriendOnSpltIsNotOfferedARenameThatWouldBeUndone() throws {
        let fixture = try Fixture()
        try fixture.services.people.claim(fixture.sam.id, cloudUserID: "_sam")
        let claimed = EditFriendModel(friend: try stored(fixture.sam.id, fixture), services: fixture.services)
        #expect(!claimed.canRename)
        claimed.name = "Samuel"
        #expect(!claimed.hasChanges)
        #expect(claimed.save())
        #expect(try stored(fixture.sam.id, fixture).name == "Sam")

        // known by an id made from their iCloud user, before their record says which
        let joined = Person(id: CloudIdentity.personID(forUserRecordName: "_leo"), name: "Leo")
        #expect(!EditFriendModel.canRename(joined))
        // someone added by an older version, whom nobody has joined as
        #expect(EditFriendModel.canRename(fixture.priya))
    }

    /// A restored backup gives everyone in it an id that looks like one made from an iCloud user.
    @Test func aRestoredFriendAddedByNameCanStillBeRenamed() throws {
        let fixture = try Fixture()
        let hana = Person(id: PersonID(rawValue: BackupIDMap.derived(UUID(), salt: UUID())), name: "Hana", kind: .placeholder)
        #expect(CloudIdentity.isDerived(hana.id))
        try fixture.services.people.add(hana)
        let model = EditFriendModel(friend: hana, services: fixture.services)
        #expect(model.canRename)
        model.name = "Hana Sato"
        #expect(model.save())
        #expect(try stored(hana.id, fixture).name == "Hana Sato")

        // once someone has joined as them, their own iPhone says what they are called
        try fixture.services.people.claim(hana.id, cloudUserID: "_hana")
        #expect(!EditFriendModel.canRename(try stored(hana.id, fixture)))
    }

    @Test func aSavedPhoneOrEmailCanBeChangedAndRemoved() throws {
        let fixture = try Fixture()
        let hana = try addHana(fixture, contact: "hana@old.example")
        let model = EditFriendModel(friend: hana, services: fixture.services)
        #expect(model.contact == "hana@old.example")
        model.contact = " +44 7700 900123 "
        #expect(model.save())
        #expect(try stored(hana.id, fixture).contactHint == "+44 7700 900123")

        let again = EditFriendModel(friend: try stored(hana.id, fixture), services: fixture.services)
        again.contact = ""
        #expect(again.save())
        #expect(try stored(hana.id, fixture).contactHint == nil)
        #expect(try stored(hana.id, fixture).name == "Hana")
    }

    @Test func aContactCanBeSavedForSomeoneOnSpltWithoutSendingAnything() throws {
        let fixture = try Fixture()
        try fixture.services.people.claim(fixture.sam.id, cloudUserID: "_sam")
        let context = fixture.services.environment.context
        let record = try #require(try PersonRecord.find(recordName: fixture.sam.id.description, in: context))
        record.isDirty = false
        let modified = record.modifiedAt
        let model = EditFriendModel(friend: Person(record), services: fixture.services)
        model.contact = "sam@example.com"
        #expect(model.save())
        #expect(record.contactHint == "sam@example.com")
        #expect(!record.isDirty)
        #expect(record.modifiedAt == modified)
    }

    @Test func whatNoMessageCouldBeSentToIsNotSaved() throws {
        let fixture = try Fixture()
        let hana = try addHana(fixture, contact: "$hana")
        let model = EditFriendModel(friend: hana, services: fixture.services)
        // saved by an older version: left alone, it doesn't stop a new name
        #expect(!model.isContactUnreadable)
        model.name = "Hana Sato"
        #expect(model.save())
        #expect(try stored(hana.id, fixture).contactHint == "$hana")
        model.contact = "at home"
        #expect(model.isContactUnreadable)
        #expect(!model.canSave)
        #expect(!model.save())
        #expect(try stored(hana.id, fixture).contactHint == "$hana")
    }

    /// Only what was changed is written, onto the friend as they are now.
    @Test func aNameThatSyncedInMeanwhileIsKept() throws {
        let fixture = try Fixture()
        let hana = try addHana(fixture)
        let model = EditFriendModel(friend: hana, services: fixture.services)
        var renamed = hana
        renamed.name = "Hana Ito"
        try fixture.services.people.update(renamed)
        model.contact = "hana@example.com"
        #expect(model.save())
        #expect(try stored(hana.id, fixture).name == "Hana Ito")
        #expect(try stored(hana.id, fixture).contactHint == "hana@example.com")
    }
}
