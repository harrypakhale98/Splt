import CloudKit
import Foundation
import Testing
@testable import Splt

@Suite("Share service")
struct ShareServiceTests {
    private let zone = CKRecordZone.ID(zoneName: UUID().uuidString, ownerName: CKCurrentUserDefaultName)
    private let sharedZone = CKRecordZone.ID(zoneName: UUID().uuidString, ownerName: "_owner")

    private func make() -> (service: ShareService, privateDatabase: FakeShareDatabase, sharedDatabase: FakeShareDatabase) {
        let privateDatabase = FakeShareDatabase()
        let sharedDatabase = FakeShareDatabase()
        return (ShareService(privateDatabase: privateDatabase, sharedDatabase: sharedDatabase), privateDatabase, sharedDatabase)
    }

    private func shareID(_ zone: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone)
    }

    @Test func aFirstShareIsZoneWidePrivateAndTitled() async throws {
        let (service, privateDatabase, _) = make()
        let share = try await service.prepare(zoneID: zone, title: "Lisbon Trip")
        #expect(share.recordID == shareID(zone))
        #expect(share.publicPermission == CKShare.ParticipantPermission.none)
        #expect(share[CKShare.SystemFieldKey.title] as? String == "Lisbon Trip")
        #expect(privateDatabase.contains(shareID(zone)))
        #expect(privateDatabase.saveCount == 1)
    }

    @Test func preparingAgainReusesTheShare() async throws {
        let (service, privateDatabase, _) = make()
        let first = try await service.prepare(zoneID: zone, title: "Lisbon Trip")
        let second = try await service.prepare(zoneID: zone, title: "Renamed")
        #expect(second.recordID == first.recordID)
        #expect(privateDatabase.saveCount == 1)
    }

    @Test func aLinkShareIsOpenToAnyoneWithTheLink() async throws {
        let (service, _, _) = make()
        let share = try await service.prepare(zoneID: zone, title: "Lisbon Trip", anyoneWithLink: true)
        #expect(share.publicPermission == .readWrite)
    }

    @Test func askingForALinkOpensAnInviteOnlyShareOnce() async throws {
        let (service, privateDatabase, _) = make()
        _ = try await service.prepare(zoneID: zone, title: "Lisbon Trip")
        let opened = try await service.prepare(zoneID: zone, title: "Lisbon Trip", anyoneWithLink: true)
        #expect(opened.publicPermission == .readWrite)
        _ = try await service.prepare(zoneID: zone, title: "Lisbon Trip", anyoneWithLink: true)
        #expect(privateDatabase.saveCount == 2)
    }

    @Test func theInviteSheetNeverClosesAnOpenLink() async throws {
        let (service, privateDatabase, _) = make()
        _ = try await service.prepare(zoneID: zone, title: "Lisbon Trip", anyoneWithLink: true)
        let again = try await service.prepare(zoneID: zone, title: "Lisbon Trip")
        #expect(again.publicPermission == .readWrite)
        #expect(privateDatabase.saveCount == 1)
    }

    @Test func aShareIsRetitledOnlyWhenAskedAndOnlyWhenTheTitleDiffers() async throws {
        let (service, privateDatabase, _) = make()
        _ = try await service.prepare(zoneID: zone, title: "Sam", anyoneWithLink: true)
        let kept = try await service.prepare(zoneID: zone, title: "Shared Expenses", anyoneWithLink: true)
        #expect(kept[CKShare.SystemFieldKey.title] as? String == "Sam")
        #expect(privateDatabase.saveCount == 1)
        let retitled = try await service.prepare(zoneID: zone, title: "Shared Expenses", anyoneWithLink: true, retitles: true)
        #expect(retitled[CKShare.SystemFieldKey.title] as? String == "Shared Expenses")
        #expect(retitled.publicPermission == .readWrite)
        #expect(privateDatabase.saveCount == 2)
        _ = try await service.prepare(zoneID: zone, title: "Shared Expenses", anyoneWithLink: true, retitles: true)
        #expect(privateDatabase.saveCount == 2)
    }

    @Test func retitlingNeitherOpensNorClosesAShare() async throws {
        let (service, _, _) = make()
        _ = try await service.prepare(zoneID: zone, title: "Sam")
        let closed = try await service.prepare(zoneID: zone, title: "Shared Expenses", retitles: true)
        #expect(closed.publicPermission == CKShare.ParticipantPermission.none)
        #expect(closed[CKShare.SystemFieldKey.title] as? String == "Shared Expenses")

        let other = CKRecordZone.ID(zoneName: UUID().uuidString, ownerName: CKCurrentUserDefaultName)
        _ = try await service.prepare(zoneID: other, title: "Sam", anyoneWithLink: true)
        let open = try await service.prepare(zoneID: other, title: "Shared Expenses", retitles: true)
        #expect(open.publicPermission == .readWrite)
        #expect(open[CKShare.SystemFieldKey.title] as? String == "Shared Expenses")
    }

    @Test func otherFetchErrorsAreNotMistakenForNoShare() async {
        let (service, privateDatabase, _) = make()
        privateDatabase.fetchError = CKError(.networkUnavailable)
        await #expect(throws: CKError.self) { try await service.prepare(zoneID: zone, title: "x") }
        #expect(privateDatabase.saveCount == 0)
    }

    @Test func aMissingZoneMeansNotShared() async throws {
        let (service, privateDatabase, _) = make()
        privateDatabase.fetchError = CKError(.zoneNotFound)
        #expect(try await service.share(zoneID: zone) == nil)
    }

    @Test func lookingUpAShareUsesTheRightDatabase() async throws {
        let (service, privateDatabase, sharedDatabase) = make()
        sharedDatabase.put(CKShare(recordZoneID: sharedZone))
        #expect(try await service.share(zoneID: sharedZone)?.recordID == shareID(sharedZone))
        #expect(try await service.share(zoneID: zone) == nil)
        privateDatabase.put(CKShare(recordZoneID: zone))
        #expect(try await service.share(zoneID: zone) != nil)
    }
}
