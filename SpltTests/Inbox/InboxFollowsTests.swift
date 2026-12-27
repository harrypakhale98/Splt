import Foundation
import SpltCore
import Testing
@testable import Splt

/// What the app saves for the widgets, and leaves on screen, follows the store, blocked friends and the Face ID lock.
@MainActor
@Suite("To Split keeps up")
struct InboxFollowsTests {
    private let services: DataServices
    private let me: Person
    private let sam = Person(name: "Samira")
    private let direct: SplitGroup
    private let trip: SplitGroup
    private let inbox: PaymentInbox
    private let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "PaymentInbox-\(UUID().uuidString).json"))
    private let defaults = isolatedDefaults()
    private let widgets = isolatedDefaults()
    private let center = FakePaymentCenter()

    init() throws {
        services = try DataServices.inMemory()
        me = try services.people.ensureMe(name: "Me")
        try services.people.add(sam)
        direct = SplitGroup(name: "Samira", currencyCode: "USD", kind: .friend, memberIDs: [me.id, sam.id])
        // today is its last day but one, so its wrap-up is still to come
        trip = SplitGroup(
            name: "Lisbon", currencyCode: "EUR", kind: .trip, memberIDs: [me.id, sam.id],
            tripStart: TripDay.stored(Date().addingTimeInterval(-2 * 86_400)), tripEnd: TripDay.stored(Date().addingTimeInterval(86_400))
        )
        try services.groups.create(direct)
        try services.groups.create(trip)
        inbox = PaymentInbox(file: file)
        inbox.defaults = defaults
        inbox.widgetDefaults = widgets
        inbox.center = center
        inbox.categories = KeywordCategorySuggester()
        inbox.openStore = { nil }
    }

    private func pay(_ merchant: String) throws -> PendingPayment {
        let now = Date()
        return try #require(file.update {
            $0.capture(merchant: merchant, amount: usdAmount(2_000), date: now, source: .wallet, now: now).payment
        })
    }

    private var saved: ToSplitSnapshot { .load(from: widgets) }

    /// The names in what the widgets read, as it is stored.
    private func storedNames() -> [String] {
        let text = widgets.data(forKey: ToSplitSnapshot.key).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return ["Lisbon", "Samira"].filter(text.contains)
    }

    private func wait(until isTrue: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !isTrue(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: In the background

    /// A silent push or Siri opens the store where no window ever does. iOS may suspend the app right after a save.
    @Test func aTripThatLeavesThePhoneInTheBackgroundTakesItsWrapUpAlong() throws {
        let taxi = try pay("Taxi")
        inbox.isActive = { false }
        let intents = IntentServices(inbox: inbox, make: { [services] in services })
        #expect(intents.live() === services)
        #expect(inbox.services === services)
        inbox.refresh()
        #expect(saved.wrapUps.map(\.tripName) == ["Lisbon"])
        #expect(saved.targets == [taxi.id: "Lisbon"])

        try services.groups.delete(id: trip.id)
        #expect(saved.wrapUps.isEmpty)
        #expect(saved.targets[taxi.id] != "Lisbon")
    }

    /// The share sheet adds to the file while the app sleeps, and the next push has to see it.
    @Test func theBackgroundReadsTheInboxAgainFirst() throws {
        inbox.isActive = { false }
        inbox.services = services
        let taxi = try pay("Taxi")
        #expect(inbox.payment(id: taxi.id) == nil)
        var renamed = trip
        renamed.name = "Porto"
        try services.groups.update(renamed)
        #expect(saved.wrapUps.map(\.paymentIDs) == [[taxi.id]])
        #expect(saved.targets == [taxi.id: "Porto"])
    }

    @Test func aWindowOnOtherDataKeepsIt() throws {
        let sample = try DataServices.inMemory()
        inbox.services = sample
        _ = IntentServices(inbox: inbox, make: { [services] in services }).live()
        #expect(inbox.services === sample)
    }

    // MARK: A blocked friend

    @Test func blockingAFriendTakesTheirNudgeOffTheScreen() async throws {
        let cinema = try pay("Cinema"), taxi = try pay("Taxi"), unnamed = try pay("Kiosk")
        inbox.services = services
        let ids = [cinema, taxi, unnamed].map { PaymentNotifier.identifier(for: $0.id) }
        center.delivered = ids + [PaymentNotifier.digestID, "splt.other"]
        center.deliveredGroups = [
            ids[0]: direct.id.rawValue.uuidString, ids[1]: trip.id.rawValue.uuidString,
            // another of Splt's notifications is never this one's to take
            "splt.other": direct.id.rawValue.uuidString
        ]
        let visibility = FriendVisibilityStore(defaults: defaults)
        // hiding only keeps them out of the Friends list
        visibility.set(.hidden, for: sam.id)
        inbox.friendVisibilityChanged()
        try await Task.sleep(for: .milliseconds(300))
        #expect(center.delivered.contains(ids[0]))

        visibility.set(.blocked, for: sam.id)
        inbox.friendVisibilityChanged()
        try await wait { !center.delivered.contains(ids[0]) }
        #expect(center.delivered == [ids[1], ids[2], PaymentNotifier.digestID, "splt.other"])
        #expect(inbox.payment(id: cinema.id)?.status == .pending)
    }

    // MARK: Under the Face ID lock

    @Test func savesNoNamesUnderTheLock() throws {
        let taxi = try pay("Taxi")
        inbox.services = services
        inbox.refresh()
        #expect(storedNames() == ["Lisbon"])
        let open = saved

        defaults.set(true, forKey: Preferences.Key.biometricLockEnabled)
        inbox.refresh()
        #expect(storedNames().isEmpty)
        #expect(saved.hidesDetails)
        #expect(saved.reviewed == open.reviewed && saved.counted == open.counted && saved.counted == [taxi.id])

        defaults.set(false, forKey: Preferences.Key.biometricLockEnabled)
        inbox.refresh()
        #expect(saved == open)
    }

    /// The build before this one kept the names while the lock was on. A push can come before Splt is next opened,
    /// and takes them out of what is stored, whether or not a payment still waits.
    @Test(arguments: [true, false])
    func aBackgroundChangeTakesOutNamesAnOlderBuildLeft(stillWaits: Bool) throws {
        let taxi = try pay("Taxi")
        inbox.isActive = { false }
        inbox.services = services
        inbox.refresh()
        let open = try #require(widgets.data(forKey: ToSplitSnapshot.key))
        var old = try #require(try JSONSerialization.jsonObject(with: open) as? [String: Any])
        old["hidesDetails"] = true
        widgets.set(try JSONSerialization.data(withJSONObject: old), forKey: ToSplitSnapshot.key)
        defaults.set(true, forKey: Preferences.Key.biometricLockEnabled)
        #expect(storedNames() == ["Lisbon"])
        // the widget's Mine changes only the file
        if !stillWaits { NotSharedIntent.markMine(taxi.id, in: file, now: Date()) }

        try services.people.add(Person(name: "Lee"))
        #expect(storedNames().isEmpty)
        #expect(saved.hidesDetails && saved.counted == [taxi.id])
    }

    /// The store can fail to open. What was saved before still has the names, so they go without it.
    @Test func savesNoNamesUnderTheLockWithoutTheStore() throws {
        let taxi = try pay("Taxi")
        inbox.services = services
        inbox.refresh()
        #expect(storedNames() == ["Lisbon"])

        inbox.services = nil
        defaults.set(true, forKey: Preferences.Key.biometricLockEnabled)
        inbox.refresh()
        #expect(storedNames().isEmpty)
        #expect(saved.hidesDetails && saved.counted == [taxi.id])
    }
}
