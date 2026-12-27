import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("To Split widget count")
struct ToSplitSnapshotTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func payment(daysAgo: Double) -> PendingPayment {
        PendingPayment(
            id: UUID(), merchant: "Nobu", amount: Money(minorUnits: 4_200, currencyCode: "USD"),
            date: now.addingTimeInterval(-daysAgo * day), source: .wallet
        )
    }

    @Test func countsWhatTheAppCountedAndSkipsTheRest() {
        let counted = payment(daysAgo: 1)
        let quiet = payment(daysAgo: 1)
        let snapshot = ToSplitSnapshot(reviewed: [counted.id, quiet.id], counted: [counted.id])
        #expect(snapshot.count(in: [counted, quiet], at: now) == 1)
    }

    @Test func aSharedPaymentTheAppHasNotSeenCounts() {
        let seen = payment(daysAgo: 1)
        let shared = payment(daysAgo: 0)
        let snapshot = ToSplitSnapshot(reviewed: [seen.id], counted: [seen.id])
        #expect(snapshot.count(in: [seen, shared], at: now) == 2)
    }

    @Test func nothingSavedYetCountsEveryRecentPayment() {
        let recent = payment(daysAgo: 2)
        let old = payment(daysAgo: 8)
        #expect(ToSplitSnapshot().count(in: [recent, old], at: now) == 1)
    }

    @Test func countDropsWhenAPaymentTurnsAWeekOld() {
        let older = payment(daysAgo: 6)
        let newer = payment(daysAgo: 2)
        let snapshot = ToSplitSnapshot(reviewed: [older.id, newer.id], counted: [older.id, newer.id])
        let drops = snapshot.changes(in: [older, newer], after: now)
        #expect(drops.count == 2)
        #expect(drops[0] < drops[1])
        #expect(snapshot.count(in: [older, newer], at: drops[0].addingTimeInterval(-2)) == 2)
        #expect(snapshot.count(in: [older, newer], at: drops[0]) == 1)
        #expect(snapshot.count(in: [older, newer], at: drops[1]) == 0)
    }

    @Test func aWrapUpKeepsOnlyWhatStillWaitsAndEndsOnTime() {
        let left = payment(daysAgo: 9)
        let resolved = UUID()
        let until = now.addingTimeInterval(3 * day)
        let wrapUp = ToSplitSnapshot.WrapUp(groupID: UUID(), tripName: "Lisbon", paymentIDs: [left.id, resolved], offeredUntil: until)
        let snapshot = ToSplitSnapshot(reviewed: [left.id], wrapUps: [wrapUp])
        #expect(snapshot.wrapUps(in: [left], at: now).first?.paymentIDs == [left.id])
        #expect(snapshot.wrapUps(in: [left], at: until).isEmpty)
        #expect(snapshot.wrapUps(in: [], at: now).isEmpty)
        #expect(snapshot.changes(in: [left], after: now) == [until])
    }

    /// Saved while the trip was on, and shown from its last evening without Splt running again.
    @Test func aWrapUpSavedAheadShowsOnceItOpens() {
        let taxi = payment(daysAgo: 1)
        let opens = now.addingTimeInterval(5 * 3_600), until = now.addingTimeInterval(14 * day)
        let wrapUp = ToSplitSnapshot.WrapUp(
            groupID: UUID(), tripName: "Lisbon", paymentIDs: [taxi.id], offeredFrom: opens, offeredUntil: until
        )
        let snapshot = ToSplitSnapshot(reviewed: [taxi.id], wrapUps: [wrapUp])
        #expect(snapshot.wrapUps(in: [taxi], at: now).isEmpty)
        #expect(snapshot.wrapUps(in: [taxi], at: opens.addingTimeInterval(-1)).isEmpty)
        #expect(snapshot.wrapUps(in: [taxi], at: opens).map(\.tripName) == ["Lisbon"])
        #expect(snapshot.changes(in: [taxi], after: now) == [opens, until])
        #expect(snapshot.timelineMoments(in: [taxi], from: now).contains(opens))
        // with nothing from it left there is nothing to change for
        #expect(snapshot.changes(in: [], after: now).isEmpty)
    }

    @MainActor
    @Test func theAppSavesTheWrapUpsStillToCome() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ day: Int, _ hour: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour))! }
        let services = try DataServices.inMemory()
        let me = try services.people.ensureMe(name: "Me")
        let trip = SplitGroup(
            name: "Lisbon", currencyCode: "EUR", kind: .trip, memberIDs: [me.id],
            tripStart: TripDay.stored(at(1, 12), calendar: calendar), tripEnd: TripDay.stored(at(5, 12), calendar: calendar)
        )
        try services.groups.create(trip)
        var state = PaymentInboxState()
        let taxi = state.capture(merchant: "Taxi", amount: usdAmount(2_000), date: at(4, 10), source: .wallet, now: at(4, 10)).payment
        let review = InboxReview(state: state, services: services, now: at(4, 11), calendar: calendar, defaults: isolatedDefaults())
        #expect(review.wrapUps.isEmpty)
        #expect(review.upcomingWrapUps.map(\.opens) == [at(5, InboxReview.wrapUpHour)])

        let snapshot = ToSplitSnapshot(review, services: services, hidesDetails: false)
        #expect(snapshot.wrapUps(in: state.pending, at: at(5, 19)).isEmpty)
        let open = snapshot.wrapUps(in: state.pending, at: at(5, 20))
        #expect(open.map(\.groupID) == [trip.id.rawValue])
        #expect(open.first?.paymentIDs == [taxi.id])
        // and it goes when the app stops offering it
        #expect(snapshot.wrapUps(in: state.pending, at: at(20, 0)).isEmpty)
        #expect(!snapshot.wrapUps(in: state.pending, at: at(19, 23)).isEmpty)
    }

    @Test func namesNothingUnderTheFaceIDLock() throws {
        let taxi = payment(daysAgo: 1)
        let wrapUp = ToSplitSnapshot.WrapUp(groupID: UUID(), tripName: "Lisbon", paymentIDs: [taxi.id], offeredUntil: now.addingTimeInterval(day))
        let open = ToSplitSnapshot(reviewed: [taxi.id], counted: [taxi.id], wrapUps: [wrapUp], targets: [taxi.id: "Sam"])
        var locked = open
        locked.setHidesDetails(true)
        #expect(locked == ToSplitSnapshot(reviewed: [taxi.id], counted: [taxi.id], wrapUps: [wrapUp], targets: [taxi.id: "Sam"], hidesDetails: true))
        #expect(locked.wrapUps.isEmpty && locked.targets.isEmpty && locked.hidesDetails)
        // the count, Mine and the control go on as before
        #expect(locked.toSplit(in: [taxi], at: now) == open.toSplit(in: [taxi], at: now))
        #expect(SplitLastPaymentIntent.destination(pending: [taxi], snapshot: locked, now: now) == SpltWidgetKind.paymentURL(taxi.id))

        // one an older build saved under the lock has the names, and loses them as soon as it is read
        var saved = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(open)) as? [String: Any])
        saved["hidesDetails"] = true
        let defaults = isolatedDefaults()
        defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: ToSplitSnapshot.key)
        #expect(ToSplitSnapshot.load(from: defaults) == locked)
    }

    @Test func theTimelineStopsAfterADaySoCaptionsKeepMoving() {
        let caught = payment(daysAgo: 0)
        let wrapUp = ToSplitSnapshot.WrapUp(
            groupID: UUID(), tripName: "Lisbon", paymentIDs: [caught.id], offeredUntil: now.addingTimeInterval(10 * day)
        )
        let snapshot = ToSplitSnapshot(wrapUps: [wrapUp])
        let end = now.addingTimeInterval(day)
        let moments = snapshot.timelineMoments(in: [caught], from: now)
        #expect(moments.first == now)
        #expect(moments.last == end)
        #expect(moments.allSatisfy { $0 <= end })
        #expect(moments.count == 25)
    }

    @Test func theTimelineKeepsADropWithinTheDay() {
        let older = payment(daysAgo: 6.5)
        let snapshot = ToSplitSnapshot(reviewed: [older.id], counted: [older.id])
        let drop = older.date.addingTimeInterval(ToSplitSnapshot.staleAfter + 1)
        let moments = snapshot.timelineMoments(in: [older], from: now)
        #expect(moments.contains(drop))
        #expect(moments.last == now.addingTimeInterval(day))
        #expect(snapshot.count(in: [older], at: drop) == 0)
    }

    @Test func toSplitIsNewestFirst() {
        let older = payment(daysAgo: 3)
        let newer = payment(daysAgo: 1)
        #expect(ToSplitSnapshot().toSplit(in: [older, newer], at: now).map(\.id) == [newer.id, older.id])
    }

    @Test func readsOneSavedByTheLastBuild() throws {
        let id = UUID()
        let old = Data(#"{"reviewed":["\#(id.uuidString)"],"counted":["\#(id.uuidString)"]}"#.utf8)
        let snapshot = try JSONDecoder().decode(ToSplitSnapshot.self, from: old)
        #expect(snapshot.counted == [id])
        #expect(snapshot.wrapUps.isEmpty)
        #expect(!snapshot.hidesDetails)
    }

    @Test func survivesAWriteAndRead() throws {
        let defaults = try #require(UserDefaults(suiteName: "ToSplitSnapshotTests"))
        defaults.removePersistentDomain(forName: "ToSplitSnapshotTests")
        let snapshot = ToSplitSnapshot(reviewed: [UUID(), UUID()], counted: [UUID()], hidesDetails: true)
        snapshot.save(to: defaults)
        #expect(ToSplitSnapshot.load(from: defaults) == snapshot)
    }
}
