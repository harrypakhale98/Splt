import Foundation
import SpltCore
import Testing
@testable import Splt

/// Done in Group Settings writes only what was changed there, so it never undoes what other members did.
@MainActor
@Suite("Group settings saving")
struct GroupSettingsSavingTests {
    private func makeModel(_ fixture: Fixture, groupID: GroupID? = nil) -> GroupSettingsViewModel {
        let model = GroupSettingsViewModel(
            groupID: groupID ?? fixture.group.id, services: fixture.services, leftGroups: isolatedLeftGroups(),
            now: { utcDate(2026, 5, 20) }, calendar: GroupsTestCalendar.utc
        )
        model.locale = GroupsTestCalendar.english
        return model
    }

    /// Marks the group as uploaded, so any later write shows.
    private func markSynced(_ groupID: GroupID, _ tracker: ChangeTracker) throws {
        try tracker.markSynced(
            recordType: .group, recordName: groupID.description, sentModifiedAt: .distantFuture, systemFields: Data([1])
        )
    }

    @Test func doneWithNothingChangedWritesNothing() throws {
        let fixture = try Fixture()
        let tracker = fixture.services.makeChangeTracker()
        try markSynced(fixture.group.id, tracker)
        let record = try #require(try GroupRecord.find(recordName: fixture.group.id.description, in: tracker.context))
        let before = record.modifiedAt

        try makeModel(fixture).save()
        #expect(record.modifiedAt == before)
        #expect(!record.isDirty)

        // a real change still goes out
        let model = makeModel(fixture)
        model.name = "Flat 4B"
        try model.save()
        #expect(record.modifiedAt > before)
        #expect(record.isDirty)
        #expect(record.name == "Flat 4B")
    }

    @Test func doneWithNothingChangedKeepsAChangeStillOnItsWay() throws {
        let fixture = try Fixture()
        let tracker = fixture.services.makeChangeTracker()
        try markSynced(fixture.group.id, tracker)
        // another member renames the group and adds someone, but this phone hasn't fetched it yet
        let alex = UUID()
        var theirs = try #require(try tracker.payload(recordType: .group, recordName: fixture.group.id.description))
        theirs.fields.set("name", "Flat 2")
        theirs.fields.set("memberIDs", RecordCoding.encode(fixture.group.memberIDs.map(\.rawValue) + [alex]))
        fixture.clock.advance(by: 60)
        theirs.modifiedAt = fixture.clock.now()
        fixture.clock.advance(by: 60)

        try makeModel(fixture).save()
        try tracker.applyRemote(theirs)
        let saved = try #require(try fixture.services.groups.group(id: fixture.group.id))
        #expect(saved.name == "Flat 2")
        #expect(saved.memberIDs.map(\.rawValue).contains(alex))
    }

    @Test func aTripWithoutDatesOnlyGetsThemWhenTheyAreChanged() throws {
        let fixture = try Fixture()
        let trip = SplitGroup(name: "Porto", currencyCode: "EUR", kind: .trip, memberIDs: [fixture.me.id])
        try fixture.services.groups.create(trip)
        let model = makeModel(fixture, groupID: trip.id)
        #expect(!model.hasFieldEdits)
        try model.save()
        #expect(try fixture.services.groups.group(id: trip.id)?.tripStart == nil)

        let edited = makeModel(fixture, groupID: trip.id)
        edited.tripEnd = utcDate(2026, 5, 22)
        #expect(edited.hasFieldEdits)
        try edited.save()
        let saved = try #require(try fixture.services.groups.group(id: trip.id))
        #expect(saved.tripStart == TripDay.stored(utcDate(2026, 5, 20), calendar: GroupsTestCalendar.utc))
        #expect(saved.tripEnd == TripDay.stored(utcDate(2026, 5, 22), calendar: GroupsTestCalendar.utc))
    }

    @Test func aNameThatSyncedInIsNotAnEditOfYours() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        var synced = try #require(try fixture.services.groups.group(id: fixture.group.id))
        synced.name = "Flat 2"
        try fixture.services.groups.update(synced)
        // adding someone reads the group again, new name included
        model.addTypedMember("Alex")
        #expect(model.group?.name == "Flat 2")
        #expect(!model.hasFieldEdits)
        try model.save()
        #expect(try fixture.services.groups.group(id: fixture.group.id)?.name == "Flat 2")
    }

    @Test func aGroupDeletedWhileOpenLetsTheSheetClose() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.name = "Flat 4B"
        #expect(model.checkGroupExists())
        #expect(model.hasFieldEdits)

        try fixture.services.groups.delete(id: fixture.group.id)
        #expect(!model.checkGroupExists())
        #expect(model.group == nil)
        // edits to a group that is gone hold nothing back
        #expect(!model.hasFieldEdits)
    }
}
