import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Payment inbox")
struct PaymentInboxStateTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func usd(_ dollars: Int64) -> Money { Money(minorUnits: dollars * 100, currencyCode: "USD") }

    @Test func sameTapTwiceIsKeptOnce() {
        var state = PaymentInboxState()
        let first = state.capture(merchant: "NOBU #12", amount: usd(142), date: now, source: .wallet, now: now)
        let again = state.capture(merchant: "Nobu", amount: usd(142), date: now.addingTimeInterval(5), source: .wallet, now: now)
        #expect(first.isNew)
        #expect(!again.isNew)
        #expect(again.payment.id == first.payment.id)
        #expect(state.pending.count == 1)
        #expect(state.lastWalletCaptureAt == now)
    }

    @Test func aFoundCategoryIsStoredOnceAndKept() {
        var state = PaymentInboxState()
        let caught = state.capture(merchant: "Luigi's", amount: usd(60), date: now, source: .wallet, category: .dining, now: now).payment
        #expect(caught.category == .dining)
        state.setCategory(.shopping, for: caught.id)
        #expect(state.payment(id: caught.id)?.category == .dining)

        let unnamed = state.capture(merchant: "Kiosk 7", amount: usd(3), date: now, source: .wallet, now: now).payment
        state.setCategory(.drinks, for: unnamed.id)
        #expect(state.payment(id: unnamed.id)?.category == .drinks)
    }

    @Test func samePaymentLaterIsANewOne() {
        var state = PaymentInboxState()
        state.capture(merchant: "Nobu", amount: usd(142), date: now, source: .wallet, now: now)
        let later = state.capture(merchant: "Nobu", amount: usd(142), date: now.addingTimeInterval(600), source: .wallet, now: now)
        #expect(later.isNew)
        #expect(state.pending.count == 2)
    }

    @Test func emptyMerchantGetsAName() {
        var state = PaymentInboxState()
        let caught = state.capture(merchant: "  ", amount: usd(5), date: now, source: .text, now: now)
        #expect(!caught.payment.merchant.isEmpty)
        #expect(state.lastWalletCaptureAt == nil)
    }

    // MARK: Payments with no name

    @Test func paymentsWithNoNameTeachNothing() {
        var state = PaymentInboxState()
        // three unnamed payments of one amount, a month apart
        let unnamed = (0..<3).map { month in
            state.capture(merchant: "", amount: usd(45), date: now.addingTimeInterval(Double(month) * 30 * 86_400), source: .text, now: now).payment
        }
        for payment in unnamed {
            #expect(payment.isUnnamed)
            #expect(!state.isRecurring(payment))
        }
        let mutedAfterOne = state.resolve(id: unnamed[0].id, as: .dismissed, now: now)
        let mutedAfterTwo = state.resolve(id: unnamed[1].id, as: .dismissed, now: now)
        #expect(!mutedAfterOne)
        #expect(!mutedAfterTwo)
        state.resolve(id: unnamed[2].id, as: .split, groupID: UUID(), category: .dining, now: now)
        #expect(state.merchants.isEmpty)

        let next = state.capture(merchant: "", amount: usd(90), date: now.addingTimeInterval(86_400), source: .text, now: now).payment
        #expect(state.memory(for: next) == nil)
        #expect(PaymentScorer().priority(of: next, in: state) == .high)
    }

    @Test func anUnnamedPaymentIsKnownInAnyLanguage() throws {
        // saved while the phone was in German, read after it was changed
        let saved = PendingPayment(
            id: UUID(), merchant: "Kartenzahlung", amount: usd(45), date: now, source: .text, hasName: false
        )
        let read = try JSONDecoder().decode(PendingPayment.self, from: JSONEncoder().encode(saved))
        #expect(read.isUnnamed)
        // one from before that was kept, by the only name it was ever given
        #expect(PendingPayment.isUnnamed("Card Payment"))
        #expect(PendingPayment.isUnnamed("  "))
        #expect(!PendingPayment.isUnnamed("Taqueria"))
        #expect(!PendingPayment.isUnnamed("7-11"))
    }

    @Test func aMuteOnEveryUnnamedPaymentIsFreed() throws {
        var old = PaymentInboxState()
        old.merchants = [
            MerchantKey.make("Card Payment"): MerchantMemory(groupID: UUID(), dismissCount: 2, isMuted: true),
            "blue bottle": MerchantMemory(dismissCount: 2, isMuted: true)
        ]
        let read = try JSONDecoder().decode(PaymentInboxState.self, from: JSONEncoder().encode(old))
        #expect(read.merchants.keys.sorted() == ["blue bottle"])
        #expect(read.merchants["blue bottle"]?.isMuted == true)
    }

    // MARK: Muted shops

    /// Marks two payments from the shop Mine, which mutes it.
    private func mute(_ merchant: String, in state: inout PaymentInboxState) -> [PendingPayment] {
        let payments = [0.0, 1.0].map { day in
            state.capture(merchant: merchant, amount: usd(9), date: now.addingTimeInterval(-day * 86_400), source: .wallet, now: now).payment
        }
        for payment in payments { state.resolve(id: payment.id, as: .dismissed, now: now) }
        return payments
    }

    @Test func aMutedShopIsListedByItsOwnName() throws {
        var state = PaymentInboxState()
        for shop in ["Joe's Coffee", "7-Eleven", "CVS", "H&M"] { _ = mute(shop, in: &state) }
        #expect(state.mutedShops.map(\.name) == ["7-Eleven", "CVS", "H&M", "Joe's Coffee"])
        #expect(Set(state.mutedShops.map(\.key)) == Set(state.merchants.keys))
        let read = try JSONDecoder().decode(PaymentInboxState.self, from: JSONEncoder().encode(state))
        #expect(read.mutedShops == state.mutedShops)
    }

    @Test func aShopMutedBeforeNamesWereKeptIsStillListed() throws {
        let older = Data(#"{"payments":[],"merchants":{"blue bottle":{"splitCount":0,"dismissCount":2,"isMuted":true}}}"#.utf8)
        let read = try JSONDecoder().decode(PaymentInboxState.self, from: older)
        #expect(read.mutedShops.map(\.name) == ["Blue Bottle"])
    }

    @Test func aShopsNameIsKeptOnlyWhileItIsMuted() throws {
        // unmuted in Catch Payments
        var state = PaymentInboxState()
        _ = mute("CVS", in: &state)
        state.setMuted(false, merchantKey: "cvs")
        #expect(state.mutedShops.isEmpty)
        #expect(state.merchants["cvs"]?.name == nil)

        // put back from Marked Mine: with both Mines taken back, nothing is left to remember
        state = PaymentInboxState()
        let marked = mute("CVS", in: &state)
        for payment in marked { state.putBack(id: payment.id, now: now) }
        #expect(state.merchants["cvs"]?.name == nil)
        #expect(state.mutedShops.isEmpty)

        // a split unmutes it, and Undo on that split mutes it again, by the same name
        state = PaymentInboxState()
        _ = mute("CVS", in: &state)
        let next = state.capture(merchant: "CVS", amount: usd(12), date: now, source: .text, now: now).payment
        let before = state.memory(for: next)
        state.resolve(id: next.id, as: .split, now: now)
        let after = state.memory(for: next)
        #expect(after?.name == nil)
        let reopened = state.reopen(id: next.id, from: .split, before: before, after: after)
        #expect(reopened)
        #expect(state.mutedShops.map(\.name) == ["CVS"])
    }

    // MARK: The first tap

    @Test func aWalletTapCountsEvenWhenATextCaughtThePaymentFirst() {
        var state = PaymentInboxState()
        state.capture(merchant: "NOBU NYC", amount: usd(142), date: now, source: .text, now: now)
        #expect(state.lastWalletCaptureAt == nil)
        let tap = now.addingTimeInterval(60)
        let again = state.capture(merchant: "Nobu", amount: usd(142), date: tap, source: .wallet, now: tap)
        #expect(!again.isNew)
        #expect(state.pending.count == 1)
        #expect(state.lastWalletCaptureAt == tap)
    }

    // MARK: Marked Mine

    @Test func markedMineIsNewestFirstAndLastsThirtyDays() {
        var state = PaymentInboxState()
        let names = ["Taxi", "Nobu", "Blue Bottle"]
        // paid three, one and two days ago
        let payments = zip(names, [3.0, 1.0, 2.0]).map { name, days in
            state.capture(merchant: name, amount: usd(9), date: now.addingTimeInterval(-days * 86_400), source: .wallet, now: now).payment
        }
        for payment in payments { state.resolve(id: payment.id, as: .dismissed, now: now) }
        let split = state.capture(merchant: "Dinner", amount: usd(60), date: now, source: .wallet, now: now).payment
        state.resolve(id: split.id, as: .split, now: now)

        #expect(state.markedMine(at: now).map(\.merchant) == ["Nobu", "Blue Bottle", "Taxi"])
        #expect(state.markedMine(at: now.addingTimeInterval(30 * 86_400)).count == 3)
        #expect(state.markedMine(at: now.addingTimeInterval(30 * 86_400 + 60)).isEmpty)
    }

    @Test func puttingBackTakesBackWhatMineTaught() {
        var state = PaymentInboxState()
        let payments = (0..<2).map { day in
            state.capture(merchant: "Blue Bottle", amount: usd(6), date: now.addingTimeInterval(Double(day) * 86_400), source: .wallet, now: now).payment
        }
        state.resolve(id: payments[0].id, as: .dismissed, now: now)
        state.resolve(id: payments[1].id, as: .dismissed, now: now)
        #expect(state.memory(for: payments[0])?.isMuted == true)

        // the older of the two, long after its own Undo went
        let later = now.addingTimeInterval(5 * 86_400)
        let back = state.putBack(id: payments[0].id, now: later)
        #expect(back)
        #expect(state.payment(id: payments[0].id)?.status == .pending)
        #expect(state.payment(id: payments[0].id)?.resolvedAt == nil)
        // unmuted, and counting starts again, as after Undo
        #expect(state.memory(for: payments[0]) == nil)
        #expect(state.markedMine(at: later).map(\.id) == [payments[1].id])
        // one no longer marked Mine changes nothing
        let again = state.putBack(id: payments[0].id, now: later)
        #expect(!again)
    }

    @Test func puttingBackOneATripLeftOutTakesNothingBack() {
        var state = PaymentInboxState()
        let payments = (0..<3).map { day in
            state.capture(merchant: "Blue Bottle", amount: usd(6), date: now.addingTimeInterval(Double(day) * 86_400), source: .wallet, now: now).payment
        }
        // turned off in a wrap-up, which teaches nothing, then two marked Mine that mute the shop
        state.resolve(id: payments[0].id, as: .dismissed, learns: false, now: now)
        state.resolve(id: payments[1].id, as: .dismissed, now: now)
        state.resolve(id: payments[2].id, as: .dismissed, now: now)
        let back = state.putBack(id: payments[0].id, now: now)
        #expect(back)
        #expect(state.memory(for: payments[0])?.isMuted == true)
        #expect(state.memory(for: payments[0])?.dismissCount == 2)
    }

    @Test func merchantKeyDropsStoreNumbers() {
        #expect(MerchantKey.make("STARBUCKS #1234") == "starbucks")
        #expect(MerchantKey.make("Blue Bottle Coffee") == "blue bottle coffee")
    }

    @Test func twoDismissalsMuteAndASplitRemembers() {
        var state = PaymentInboxState()
        let one = state.capture(merchant: "Blue Bottle", amount: usd(6), date: now, source: .wallet, now: now).payment
        let two = state.capture(merchant: "Blue Bottle", amount: usd(7), date: now.addingTimeInterval(86_400), source: .wallet, now: now).payment
        let mutedAfterOne = state.resolve(id: one.id, as: .dismissed, now: now)
        let mutedAfterTwo = state.resolve(id: two.id, as: .dismissed, now: now)
        #expect(!mutedAfterOne)
        #expect(mutedAfterTwo)
        #expect(state.memory(for: one)?.isMuted == true)

        let group = UUID()
        let dinner = state.capture(merchant: "Nobu", amount: usd(90), date: now, source: .wallet, now: now).payment
        state.resolve(id: dinner.id, as: .split, groupID: group, category: .dining, now: now)
        #expect(state.memory(for: dinner)?.groupID == group)
        #expect(state.memory(for: dinner)?.category == .dining)
        #expect(state.pending.isEmpty)
    }

    @Test func wrappingUpATripDoesNotMute() {
        var state = PaymentInboxState()
        for day in 0..<3 {
            let payment = state.capture(
                merchant: "Pastelaria", amount: usd(4), date: now.addingTimeInterval(Double(day) * 86_400), source: .wallet, now: now
            ).payment
            state.resolve(id: payment.id, as: .dismissed, learns: false, now: now)
        }
        #expect(state.merchants["pastelaria"]?.isMuted != true)
    }

    @Test func oldDecisionsAreForgotten() {
        var state = PaymentInboxState()
        let payment = state.capture(merchant: "Uber", amount: usd(20), date: now, source: .wallet, now: now).payment
        state.resolve(id: payment.id, as: .split, now: now)
        state.prune(now: now.addingTimeInterval(31 * 86_400))
        #expect(state.payments.isEmpty)
    }

    /// The privacy page's 30 and 90 days hold with no new payment: opening the app is enough.
    @MainActor
    @Test func openingTheAppForgetsOldPayments() throws {
        let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "PaymentInbox-\(UUID().uuidString).json"))
        defer { try? FileManager.default.removeItem(at: file.url) }
        /// A new number each time the file is written, since the write replaces it.
        func written() throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: file.url.path(percentEncoded: false))[.systemFileNumber] as? Int
        }
        let day: TimeInterval = 86_400
        let waiting = try #require(file.update { state in
            let mine = state.capture(merchant: "Uber", amount: usd(20), date: now, source: .wallet, now: now).payment
            state.resolve(id: mine.id, as: .dismissed, now: now)
            let id = state.capture(merchant: "Nobu", amount: usd(90), date: now, source: .wallet, now: now).payment.id
            state.setCategory(.dining, for: id)
            return id
        })
        let inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        inbox.services = try DataServices.inMemory()

        let untouched = try #require(try written())
        inbox.now = { now.addingTimeInterval(29 * day) }
        inbox.refresh()
        #expect(try written() == untouched)
        #expect(file.read().payments.count == 2)

        inbox.now = { now.addingTimeInterval(31 * day) }
        inbox.refresh()
        #expect(file.read().payments.map(\.id) == [waiting])
        #expect(inbox.state.payments.map(\.id) == [waiting])

        inbox.now = { now.addingTimeInterval(91 * day) }
        inbox.refresh()
        #expect(file.read().payments.isEmpty)
        // what was learned about the shop stays
        #expect(file.read().merchants["uber"]?.dismissCount == 1)
    }

    @Test func monthlyChargeIsRecurring() {
        var state = PaymentInboxState()
        let first = state.capture(merchant: "Netflix", amount: usd(15), date: now, source: .wallet, now: now).payment
        #expect(!state.isRecurring(first))
        let second = state.capture(merchant: "Netflix", amount: usd(15), date: now.addingTimeInterval(30 * 86_400), source: .wallet, now: now).payment
        #expect(state.isRecurring(second))
    }

    @Test func oneUnreadablePaymentLeavesTheRest() throws {
        let id = UUID()
        let json = """
        {"payments": [
          {"id": "\(id.uuidString)", "merchant": "Taqueria", "amount": {"minorUnits": 1200, "currencyCode": "USD"}, "date": 0},
          {"id": "not a uuid", "merchant": "Broken"}
        ],
        "merchants": {"taqueria": {"splitCount": 2}, "broken": {"isMuted": "yes"}}}
        """
        let state = try JSONDecoder().decode(PaymentInboxState.self, from: Data(json.utf8))
        #expect(state.payments.map(\.id) == [id])
        // fields added later default when an older file lacks them
        #expect(state.payments.first?.status == .pending)
        #expect(state.payments.first?.source == .wallet)
        #expect(state.merchants["taqueria"]?.splitCount == 2)
        #expect(state.merchants["broken"]?.isMuted == false)
    }

    @Test func anUnreadableFileIsPutAsideNotOverwritten() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = PaymentInboxFile(url: folder.appending(path: "PaymentInbox.json"))
        try Data("not json".utf8).write(to: file.url)
        file.update { $0.capture(merchant: "Cafe", amount: usd(4), date: now, source: .text, now: now) }
        let aside = try Data(contentsOf: folder.appending(path: "PaymentInbox.unreadable.json"))
        #expect(String(decoding: aside, as: UTF8.self) == "not json")
        #expect(file.read().payments.count == 1)
    }

    /// The privacy page's 90 days hold for a damaged inbox too, and never cost anything that can be read.
    @MainActor
    @Test func aDamagedInboxPutAsideIsForgottenAfter90Days() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = PaymentInboxFile(url: folder.appending(path: "PaymentInbox.json"))
        let aside = PaymentInboxFile.aside(of: file.url)
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
        /// As if the file had last been written this many days ago.
        func age(_ url: URL, days: Double) throws {
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: url.path(percentEncoded: false)
            )
        }
        let damaged = Data("not json".utf8)
        try damaged.write(to: file.url)
        // damaged long ago and only found now, so the copy is new
        try age(file.url, days: 200)
        let inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        inbox.services = try DataServices.inMemory()
        inbox.refresh()
        #expect(try Data(contentsOf: aside) == damaged)
        #expect(try Data(contentsOf: file.url) == damaged)

        // reading the damaged inbox again, as every opening does, never makes the copy new
        try age(aside, days: 89)
        inbox.refresh()
        #expect(try Data(contentsOf: aside) == damaged)
        #expect(try Data(contentsOf: file.url) == damaged)
        try age(aside, days: 91)
        inbox.refresh()
        #expect(!exists(aside))
        // still there, and readable again, so the damaged one isn't put aside once more
        #expect(try JSONDecoder().decode(PaymentInboxState.self, from: Data(contentsOf: file.url)) == PaymentInboxState())
        inbox.refresh()
        #expect(!exists(aside))
    }

    @MainActor
    @Test func forgettingADamagedCopyKeepsWhatWasCaughtSince() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = PaymentInboxFile(url: folder.appending(path: "PaymentInbox.json"))
        try Data("not json".utf8).write(to: file.url)
        let caught = try #require(file.update { $0.capture(merchant: "Cafe", amount: usd(4), date: Date(), source: .text, now: Date()).payment })
        let aside = PaymentInboxFile.aside(of: file.url)
        file.forgetAside(now: Date().addingTimeInterval(89 * 86_400))
        #expect(FileManager.default.fileExists(atPath: aside.path(percentEncoded: false)))
        file.forgetAside(now: Date().addingTimeInterval(91 * 86_400))
        #expect(!FileManager.default.fileExists(atPath: aside.path(percentEncoded: false)))
        #expect(file.read().payments.map(\.id) == [caught.id])
    }

    /// An extension can find the inbox damaged again, and put a new copy aside, while the app waits to delete an old one.
    @Test func aCopyPutAsideWhileTheAppWaitsIsKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = PaymentInboxFile(url: folder.appending(path: "PaymentInbox.json"))
        let aside = PaymentInboxFile.aside(of: file.url)
        try Data("damaged long ago".utf8).write(to: aside)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-91 * 86_400)], ofItemAtPath: aside.path(percentEncoded: false)
        )
        let fresh = Data("damaged just now".utf8)
        let (holding, held) = AsyncStream.makeStream(of: Void.self)
        let other = Task.detached {
            var error: NSError?
            NSFileCoordinator().coordinate(writingItemAt: file.url, options: .forMerging, error: &error) { _ in
                held.finish()
                // long enough for the app to see the old copy and start to wait
                Thread.sleep(forTimeInterval: 0.5)
                try? fresh.write(to: aside, options: .atomic)
            }
        }
        for await _ in holding {}
        file.forgetAside(now: Date())
        await other.value
        #expect(try Data(contentsOf: aside) == fresh)
    }

    @Test func aFileThatCannotBeOpenedIsLeftAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)")
        let file = PaymentInboxFile(url: folder.appending(path: "PaymentInbox.json"))
        // something is there, but it can't be read as a file
        try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: true)
        let result = file.update { $0.capture(merchant: "Cafe", amount: usd(4), date: now, source: .text, now: now) }
        #expect(result == nil)
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false), isDirectory: &isFolder))
        #expect(isFolder.boolValue)
    }

    @MainActor
    @Test func aFileThatCannotBeReadIsNotTakenForEmpty() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = PaymentInboxFile(url: folder.appending(path: "PaymentInbox.json"))
        file.update { $0.capture(merchant: "Cafe", amount: usd(4), date: now, source: .text, now: now) }
        let inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        // something is there, but it can't be read as a file
        try FileManager.default.removeItem(at: file.url)
        try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: true)
        #expect(file.readIfPossible() == nil)
        let isRead = inbox.reload()
        #expect(!isRead)
        #expect(inbox.state.payments.count == 1)
    }

    @Test func noFileYetStartsEmpty() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)")
        let file = PaymentInboxFile(url: folder.appending(path: "PaymentInbox.json"))
        #expect(file.read().payments.isEmpty)
        file.update { $0.capture(merchant: "Cafe", amount: usd(4), date: now, source: .text, now: now) }
        #expect(file.read().payments.count == 1)
    }
}

@Suite("Payment scoring")
struct PaymentScorerTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func at(hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: hour))!
    }

    private func payment(_ merchant: String, cents: Int64, hour: Int, currency: String = "USD") -> PendingPayment {
        PendingPayment(id: UUID(), merchant: merchant, amount: Money(minorUnits: cents, currencyCode: currency), date: at(hour: hour), source: .wallet)
    }

    @Test func bigPaymentGetsANudge() {
        let scorer = PaymentScorer(calendar: calendar)
        #expect(scorer.priority(of: payment("Apple Store", cents: 12_900, hour: 11), in: PaymentInboxState()) == .high)
    }

    @Test func morningCoffeeWaitsQuietly() {
        let scorer = PaymentScorer(calendar: calendar)
        #expect(scorer.priority(of: payment("Blue Bottle Coffee", cents: 650, hour: 8), in: PaymentInboxState()) == .normal)
    }

    @Test func dinnerIsLikelyShared() {
        let scorer = PaymentScorer(calendar: calendar)
        #expect(scorer.priority(of: payment("Pizza Restaurant", cents: 2_500, hour: 20), in: PaymentInboxState()) == .high)
        #expect(scorer.priority(of: payment("Pizza Restaurant", cents: 2_500, hour: 12), in: PaymentInboxState()) == .normal)
    }

    @Test func aDetectedCategoryCountsForScoring() {
        let scorer = PaymentScorer(calendar: calendar)
        // the word table knows nothing of "Luigi's", but the category found when it was caught says dinner
        var dinner = payment("Luigi's", cents: 2_500, hour: 20)
        #expect(scorer.priority(of: dinner, in: PaymentInboxState()) == .normal)
        dinner.category = .dining
        #expect(PaymentScorer.kind(of: dinner) == .dining)
        #expect(scorer.priority(of: dinner, in: PaymentInboxState()) == .high)
    }

    @Test func mutedMerchantStaysQuiet() {
        var state = PaymentInboxState()
        state.setMuted(true, merchantKey: "apple store")
        let scorer = PaymentScorer(calendar: calendar)
        #expect(scorer.priority(of: payment("Apple Store", cents: 50_000, hour: 11), in: state) == .quiet)
    }

    @Test func anythingOnATripIsShared() {
        let range = at(hour: 0)..<at(hour: 23)
        let scorer = PaymentScorer(calendar: calendar, tripRange: range)
        #expect(scorer.priority(of: payment("Kiosk", cents: 300, hour: 9, currency: "EUR"), in: PaymentInboxState()) == .high)
    }

    @Test func unknownCurrencyUsesWhatYouUsuallySpend() {
        var state = PaymentInboxState()
        let base = at(hour: 9)
        for (index, units) in [Int64(100), 120, 90, 110, 100].enumerated() {
            state.capture(merchant: "Shop \(index)", amount: Money(minorUnits: units * 100, currencyCode: "THB"),
                          date: base.addingTimeInterval(Double(index) * 3_600), source: .wallet, now: base)
        }
        #expect(PaymentScorer.bigAmount(for: "THB", in: state) == 25_000)
    }
}

@Suite("Bank text parsing")
struct PaymentTextParserTests {
    @Test func readsAnIndianUPIDebit() throws {
        let text = "Rs.1,250.00 debited from A/c XX1234 on 12-11-26 to VPA swiggy.food@icici (UPI Ref 6312). Not you? Call 1800"
        let parsed = try #require(PaymentTextParser.parse(text, localCurrency: "INR"))
        #expect(parsed.amount == Money(minorUnits: 125_000, currencyCode: "INR"))
        #expect(parsed.merchant == "swiggy food")
    }

    @Test func readsACardAlert() throws {
        let parsed = try #require(PaymentTextParser.parse("You spent $42.50 at NOBU MALIBU on your card ending 1234.", localCurrency: "USD"))
        #expect(parsed.amount == Money(minorUnits: 4_250, currencyCode: "USD"))
        #expect(parsed.merchant == "Nobu Malibu")
    }

    @Test(arguments: [
        ("Paid 45.00 USD 14:32 at Blue Bottle", "USD", 4_500),
        ("Bezahlt 12,50 € 14:32 Uhr bei Rewe", "EUR", 1_250),
        ("Purchase of 23.50 EUR 12/03 at Fnac", "EUR", 2_350),
        ("You paid 1,250.00 AED 05-Dec-2025 at Carrefour", "AED", 125_000),
        ("Card 1234 USD 45.00 charged at Target", "USD", 4_500),
        ("You sent a payment of $32.00 USD to Sam Reed.", "USD", 3_200),
    ])
    func aNumberAfterTheCurrencyIsNotTakenForTheAmount(text: String, code: String, minor: Int64) throws {
        let parsed = try #require(PaymentTextParser.parse(text, localCurrency: code))
        #expect(parsed.amount == Money(minorUnits: minor, currencyCode: code))
    }

    @Test(arguments: [
        // a dollar phone elsewhere: the written code says which dollars
        ("You sent a payment of $32.00 USD to Sam Reed.", "CAD", "USD", 3_200),
        ("Paid $1,250 USD at Apple", "AUD", "USD", 125_000),
        // no decimals on either side: the currency written first
        ("Card ending 4521 INR 500 spent at Chai Point", "INR", "INR", 50_000),
        ("Card 1234 JPY 5,000 used at Lawson", "JPY", "JPY", 5_000),
    ])
    func aCurrencyBetweenTwoNumbersStillReadsAnAmount(text: String, local: String, code: String, minor: Int64) throws {
        let parsed = try #require(PaymentTextParser.parse(text, localCurrency: local))
        #expect(parsed.amount == Money(minorUnits: minor, currencyCode: code))
    }

    @Test(arguments: [
        // "kr" and "kr." read the same symbol two ways; a time after the amount is not a second one
        ("Paid 250,00 kr. 14:32 at ICA", "SEK", "SEK", 25_000),
        ("Spent USD 12.00 EUR 5.00 at Fnac", "USD", "USD", 1_200),
        ("Paid 05-Dec-2025 SEK 120,00 at ICA", "SEK", "SEK", 12_000),
        // a reference stuck to the amount is not a date, so the card number never wins
        ("Debited: Card 4521 INR 500.00-UPI/12345 SWIGGY", "INR", "INR", 50_000),
        // the card number before a foreign amount and its local one
        ("Purchase on Card 4521 USD 45.00 AED 165.30 at AMAZON.COM", "AED", "USD", 4_500),
        // a date written year first
        ("Paid 12 USD 2025-12-03 at CVS", "USD", "USD", 1_200),
        ("Paid 120 SEK 2025-12-03 ICA Maxi", "SEK", "SEK", 12_000),
        // a foreign amount, then what it cost here: each number keeps the currency written after it
        ("Compra aprovada 100 USD 520,40 BRL paid Amazon", "BRL", "USD", 10_000),
        ("Purchase of 3,000 JPY 20.15 USD at FamilyMart", "USD", "JPY", 3_000),
        ("Paid 30 EUR 28.40 CHF at Coop", "CHF", "EUR", 3_000),
        // and a time, count or date after the local amount does not hand the local amount the foreign code
        ("Paid 45,00 USD 412,30 NOK 14.32 Rema", "NOK", "USD", 4_500),
        ("Paid 12,00 EUR 89,50 DKK 3 stk", "DKK", "EUR", 1_200),
        // a card number, or a date joined to the amount, is never the amount
        ("Charged on Card 4521 JPY 3,000 USD 20.15", "USD", "JPY", 3_000),
        ("Paid on 12/03 100.50 USD 14.32 Rema", "USD", "USD", 10_050),
        ("Paid 12/03 249,99 BRL 2 parcelas", "BRL", "BRL", 24_999),
        // a price that looks like a time is still a price when nothing else competes for it
        ("Paid 12.30 EUR at Café Lisboa", "EUR", "EUR", 1_230),
        // yen never have cents, a code before "$" names the dollar, and "45,-" is a whole amount
        ("Paid ¥15.50 at Shanghai Metro", "USD", "CNY", 1_550),
        ("You paid US $45.00 to eBay seller", "CAD", "USD", 4_500),
        ("Purchase of AUD $45.00 at Kmart", "USD", "AUD", 4_500),
        ("Bezahlt 45,- EUR 2 Personen", "EUR", "EUR", 4_500),
        ("Paid KWD 0,500 at Avenues", "KWD", "KWD", 500),
        // the rate between two amounts is neither
        ("Txn of USD 50.00 at 83.25 INR 4162 debited", "INR", "INR", 416_200),
        // "$" is the peso where the peso is the money, and "NT$" the Taiwan dollar
        ("You paid $12.990 at Lider", "CLP", "CLP", 12_990),
        ("You paid $ 1.234,56 at Mercado Libre", "ARS", "ARS", 123_456),
        ("You paid NT $1,200 at 7-Eleven", "TWD", "TWD", 120_000),
    ])
    func anAmountNextToATimeOrAnotherCurrencyIsReadRight(text: String, local: String, code: String, minor: Int64) throws {
        let parsed = try #require(PaymentTextParser.parse(text, localCurrency: local))
        #expect(parsed.amount == Money(minorUnits: minor, currencyCode: code))
    }

    @Test func aTimeWithDotsIsNeverTheAmount() {
        for (text, local) in [("Paid 249,00 SEK 14.32 ICA Maxi", "SEK"), ("Paid 45.50 CHF 12.03. Migros", "CHF")] {
            let amount = PaymentTextParser.parse(text, localCurrency: local)?.amount
            #expect(amount == nil || amount?.minorUnits == 24_900 || amount?.minorUnits == 4_550, "\(text)")
        }
    }

    @Test func aLongLineOfAmountsIsReadQuickly() {
        // this thread's own work, not the clock: the other tests run at the same time, and waiting for them isn't slow reading
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        for unit in ["1.00 USD ", "USD 1.00 EUR ", "1 USD 2 "] {
            _ = PaymentTextParser.located(in: String(repeating: unit, count: 3_000), localCurrency: "USD")
        }
        #expect(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start < 5_000_000_000)
    }

    /// A foreign charge is split in the money it was spent in, not what the card turned it into.
    @Test func aConvertedChargeIsReadInItsOwnCurrency() {
        let charges: [(String, String, String, Int64)] = [
            ("Revolut: Paid €45.00 at Café de Flore. Total charged £38.90 including fees.", "GBP", "EUR", 4_500),
            ("ANZ: Purchase of USD 30.00 at NETFLIX.COM. Converted amount AUD 46.12.", "AUD", "USD", 3_000),
            ("N26: You paid $45.00 at Amazon.com. Amount charged: €41.20.", "EUR", "USD", 4_500),
            ("Capital One: A charge of $48.72 (EUR 45.00) was made at CAFE DE FLORE.", "USD", "EUR", 4_500),
            ("Your card was charged $48.72 for a €45.00 purchase at CAFE DE FLORE.", "USD", "EUR", 4_500),
            ("Wise: You paid 43.21 GBP. Maria receives 50.00 EUR", "GBP", "EUR", 5_000),
        ]
        for (text, local, code, minor) in charges {
            #expect(PaymentTextParser.chargeAmount(in: [text], localCurrency: local) == Money(minorUnits: minor, currencyCode: code), "\(text)")
        }
        #expect(PaymentTextParser.chargeAmount(in: ["Original amount €45.00", "Amount $48.72"], localCurrency: "USD")
            == Money(minorUnits: 4_500, currencyCode: "EUR"))
        // two amounts that aren't one converted into the other: the charge is read as before
        #expect(PaymentTextParser.chargeAmount(in: ["Spent USD 12.00 EUR 5.00 at Fnac"], localCurrency: "USD")
            == Money(minorUnits: 1_200, currencyCode: "USD"))
    }

    @Test func onlyTheRealTotalIsTheCharge() {
        let charges: [([String], String, Int64)] = [
            (["Apple Card", "Daily Cash $0.90", "Blue Bottle $45.00"], "USD", 4_500),
            (["Subtotal $41.50", "Total $45.00", "Total Tax $3.50"], "USD", 4_500),
            (["You paid $45.00", "Total rewards earned $0.90"], "USD", 4_500),
            (["Total $45.00", "Total tendered $50.00"], "USD", 4_500),
            (["Total $45.00", "Total Discounts $3.50"], "USD", 4_500),
            (["Total $45.00", "Total cost per mile $0.45"], "USD", 4_500),
            (["Total $45.00", "Total tip $5.00", "Total with tip $50.00"], "USD", 5_000),
            (["Summe 45,00 EUR", "Gesamtbetrag netto 37,82 EUR"], "EUR", 4_500),
            (["Gesamt 45,00 €", "MwSt gesamt 7,18 €"], "EUR", 4_500),
            (["Available balance", "HKD $12,345.67", "PARKnSHOP", "HKD $45.00"], "HKD", 4_500),
            (["Conversion rate USD 1 = INR 83.25", "Amount: INR 3,746.25"], "INR", 374_625),
            (["SHELL", "PRICE/G $3.499", "FUEL SALE $45.00"], "USD", 4_500),
            (["Sous-total HT   1 041,67 €", "TVA 20 %   208,33 €", "Total TTC   1 250,00 €"], "EUR", 125_000),
            (["Vara   1 199,00 kr", "Att betala   1 199,00 kr", "Varav moms   239,80 kr"], "SEK", 119_900),
            (["Item   ¥444", "TOTAL   ￥1,501"], "JPY", 1_501),
            (["小計 ¥1,364", "消費税 ¥136", "合計 ¥1,500"], "JPY", 1_500),
            (["Flat White   £3.45", "Croissant   £2.95", "Total incl. VAT   £6.40"], "GBP", 640),
            (["Brötchen   1,20 €", "Kaffee   2,80 €", "Gesamt inkl. MwSt.   4,00 €"], "EUR", 400),
            (["Avl. Bal.   ₹10,000.00", "Debited   ₹500.00"], "INR", 50_000),
            (["Total 45,00 €", "Total HT 37,50 €"], "EUR", 4_500),
            (["Total $45.00", "Total Taxes $3.00"], "USD", 4_500),
            (["Total   $44.00", "Sub-Total   $40.00"], "USD", 4_400),
            (["Item   Rs.200.00", "Net Amt.   Rs.450.00"], "INR", 45_000),
            (["Total $49.00", "Tip Guide", "18% = $8.82 (Total $57.82)", "22% = $10.78 (Total $59.78)"], "USD", 4_900),
            (["Subtotal $40.00", "Tax $3.00", "Amount Due $43.00", "18% Tip $7.74 Total $50.74"], "USD", 4_300),
            (["Coffee $5.00", "Bagel $3.00", "Total (2 items) $8.00"], "USD", 800),
            (["Subtotal $50.00", "Discount -$10.00", "Total after discount $40.00"], "USD", 4_000),
            (["Subtotal $45.00", "Tip $9.00", "Total w/ tip $54.00"], "USD", 5_400),
            (["Lidl", "Kaffee 3,50 €", "Kuchen 4,20 €", "Zu zahlen 7,70 €"], "EUR", 770),
            (["Café 2,50 €", "Croissant 1,80 €", "NET A PAYER 4,30 €"], "EUR", 430),
            (["Item A   A$2.01", "Item B   A$11.41", "Amount   A$13.42"], "AUD", 1_342),
            (["Credit line   $5,000.00", "Starbucks   $6.45"], "USD", 645),
            (["Card Balance", "$1,234.56", "Minimum Payment Due", "$35.00", "Starbucks   $6.45"], "USD", 645),
            (["Shell", "Pre-authorization hold   $150.00", "Final charge   $62.40"], "USD", 6_240),
            (["ATM fee   $3.00", "Withdrawal   $100.00"], "USD", 10_000),
            (["Foreign transaction fee   $1.31", "Purchase   $43.50"], "USD", 4_350),
            (["£4.50 spent at Pret A Manger. £12.30 left to spend today."], "GBP", 450),
            (["Rs 500 spent at Swiggy. Rs 4,500 remaining of your Rs 5,000 budget."], "INR", 50_000),
            (["$85.00 charged at Shell. $15.00 off with fuel rewards."], "USD", 8_500),
            (["Subtotal", "$42.00", "Tax", "$3.72", "Total", "$45.72"], "USD", 4_572),
            (["Zwischensumme", "16,64 €", "Gesamt", "19,80 €"], "EUR", 1_980),
            (["Deliveroo", "Subtotal", "$30.62", "Delivery Fee", "SGD 3.00", "Taxes", "S$2.44", "You paid", "SGD 39.12"], "SGD", 3_912),
            (["Base fare", "$73.55", "Taxes, fees & charges", "USD 14.71", "Total (2 passengers)", "$88.26"], "USD", 8_826),
            (["Ticket 380,00 €", "Service 76,20 €", "Gesamtsumme 456,20 €"], "EUR", 45_620),
            (["Position 1 380,00 €", "Position 2 76,20 €", "Rechnungsbetrag 456,20 €"], "EUR", 45_620),
            (["ラーメン ¥900", "ご利用金額 ¥1,350"], "JPY", 1_350),
            (["Fare $380.00", "Taxes $76.20", "Price $456.20"], "USD", 45_620),
            (["Subtotal £37.50", "VAT £7.50", "Total inc. VAT £45.00"], "GBP", 4_500),
            (["Burger $14.50", "Total (inc. GST) $45.00"], "AUD", 4_500),
            (["Burger $14.50", "Grand Tot. $45.00"], "USD", 4_500),
            (["Subtotal $50.00", "Total incl. 10% tip: $55.00"], "USD", 5_500),
            (["Monzo: £4.50 at Pret A Manger. You've spent £230.10 on eating out this month."], "GBP", 450),
            (["$45.00 charged at Target. You've now spent $1,234.56 this month"], "USD", 4_500),
            (["Purchase alert: $45.00 at Target. Total spent today: $120.00"], "USD", 4_500),
            (["Booking confirmed. Total $456.00. Paid today $100.00. Amount due at property $356.00"], "USD", 45_600),
            (["Total $45.72", "Gift Card $20.00", "Amount remaining on card: $14.28"], "USD", 4_572),
            (["Total $45.72", "Gift card applied $20.00", "Amount charged to Visa $25.72"], "USD", 2_572),
            (["We charged $9.99 for Duolingo Super. Price increases to $12.99 on Feb 1."], "USD", 999),
            (["You were charged $9.99. Regular price $19.99. You saved $10.00"], "USD", 999),
            (["US Bank: Card ending in 1234 was used for $45.00 at STARBUCKS. This exceeds your alert amount of $25.00."], "USD", 4_500),
            (["UPI-Mandate: Rs.199.00 debited from A/c XX1234 for NETFLIX on 03-12-25. Mandate max amount Rs.649.00."], "INR", 19_900),
            (["You spent £4.50 at Greggs. Round-up amount: £0.50 moved to your Pot."], "GBP", 450),
            (["Truist Alert: A purchase over $25.00 was made with your debit card ending 1234 for $45.00 at STARBUCKS."], "USD", 4_500),
            (["You spent $45.00 at Target. Total today: $120.00."], "USD", 4_500),
            (["You spent £4.50 at Pret. Today's total: £23.80."], "GBP", 450),
            (["Target: You saved $5.00 on your $45.00 purchase with Target Circle Card."], "USD", 4_500),
            (["Rs.500.00 spent on your ICICI Credit Card XX1234 at SWIGGY. Total Amount Due: Rs.12,345.00."], "INR", 50_000),
            (["Uber", "Total   $23.45", "Fare amount   $18.00"], "USD", 2_345),
            (["Total   $45.00", "Gratuity amount   $8.00"], "USD", 4_500),
            (["Coop", "Item A   S$3.52", "Item B   S$72.48", "Total after savings   S$76.00"], "SGD", 7_600),
        ]
        for (lines, local, minor) in charges {
            #expect(PaymentTextParser.chargeAmount(in: lines, localCurrency: local) == Money(minorUnits: minor, currencyCode: local), "\(lines)")
        }
        #expect(PaymentTextParser.chargeAmount(in: ["TOTAL TIME 14.32", "AMOUNT 23.45"], localCurrency: "USD") == nil)
        // a currency the phone doesn't use, OCR damage, an Arabic decimal mark or money coming in: nothing, not a guess
        let unread: [([String], String)] = [
            (["TOTAL ฿350.00"], "USD"), (["TOTAL PHP 1,250.00"], "USD"), (["Grand Total: IDR 150,000.00"], "USD"),
            (["TOTAL Rp 150.000,00"], "USD"), (["Toplam 150,00 TL"], "USD"), (["Total RM25.90"], "USD"),
            (["Total 45,90 zł"], "USD"), (["Итого 250,00 руб"], "USD"), (["TOTAL 45.000 ₫"], "JPY"),
            (["Burger $12.00", "Fries $5.00", "Total $18.5O"], "USD"), (["Total $1, 234.56"], "USD"), (["Total $123 4.56"], "USD"),
            (["Item A   1 494,32 €", "Total   l 494,33 €"], "EUR"), (["Item A   CHF 2'043.76", "Total   CHF 2'O43.77"], "CHF"),
            (["Item A   3 013,73 kr", "Total   3 D13,74 kr"], "SEK"), (["Purchase of AED 45٫50 at Carrefour"], "AED"),
            (["AMAZON MKTP", "$25.00", "Refund", "Dec 10"], "USD"), (["Starbucks", "+ $25.00", "Refund"], "USD"),
            (["Amazon", "Gutschrift   25,00 €"], "EUR"), (["Chargeback   $25.00"], "USD"),
            (["TOTAL Php 450.00", "CASH Php 500.00"], "USD"), (["TOTAL KSh 1,250.00"], "USD"), (["Total 45.90 euros"], "USD"),
            (["TOTAL 2 45.72"], "USD"), (["Gift Card: $50.00", "Mastercard: $73.45"], "USD"),
            (["Uber Eats", "Promotion", "-MXN 5.00", "Subtotal", "MXN 391.14", "Taxes", "MXN 31.29"], "BRL"),
            (["Latte   $5.45", "Muffin   $3.25", "Total", "$8.7O"], "USD"),
            (["小計 ¥1,364", "(内消費税等 136円)", "合計 ¥1,500"], "CNY"),
            (["合計 ¥1,500", "お預り 2,000円", "お釣り 500円"], "CNY"),
            (["Netflix.com", "Item 1   ¥503", "Tax   50円", "Total   ¥553"], "CNY"),
            (["OCBC: You spent ¥8,370 (¥80.88) at Apple Services."], "CNY"),
            (["Total   $456.00", "Paid   $100.00", "Amount due   $356.00"], "USD"),
            (["You paid Sam: \"my half of the $50 dinner\" $25.00"], "USD"),
        ]
        for (lines, local) in unread {
            #expect(PaymentTextParser.chargeAmount(in: lines, localCurrency: local) == nil, "\(lines)")
        }
        #expect(PaymentTextParser.chargeAmount(in: ["Total 2 450.00"], localCurrency: "USD") == nil)
        // a share, a first instalment, or two orders on one screen
        #expect(PaymentTextParser.chargeAmount(in: ["Your share   $25.00", "Total bill   $100.00"], localCurrency: "USD") == nil)
        #expect(PaymentTextParser.chargeAmount(in: ["Pay in 4", "Total   $100.00", "Due today   $25.00"], localCurrency: "USD") == nil)
        #expect(PaymentTextParser.chargeAmount(
            in: ["Order #112-3344", "Order Total   $45.00", "Order #112-3300", "Order Total   $30.00"], localCurrency: "USD"
        ) == nil)
    }

    @Test func aTotalWithNoCurrencyIsReadOnlyWhereNothingNamesOne() {
        #expect(PaymentTextParser.chargeAmount(in: ["Total 45.00"], localCurrency: "USD") == Money(minorUnits: 4_500, currencyCode: "USD"))
        #expect(PaymentTextParser.chargeAmount(in: ["Grand total Bus 42", "BRL 670,63"], localCurrency: "KRW")?.currencyCode != "KRW")
        #expect(PaymentTextParser.chargeAmount(in: ["Total charged 2 @ 22.50 EUR"], localCurrency: "USD") == nil)
        #expect(PaymentTextParser.chargeAmount(in: ["Total Qty 2 120.00"], localCurrency: "USD") == nil)
    }

    @Test func overlappingReadingsAreNeverBothKept() {
        for (text, local) in [("Köp 250,00 kr. 14:32 ICA", "SEK"), ("250,00 kr. 1 stk", "NOK"), ("Købt 199,00 kr. 2 stk", "DKK")] {
            let found = PaymentTextParser.located(in: text, localCurrency: local)
            for (index, one) in found.enumerated() {
                #expect(!found[(index + 1)...].contains { $0.range.overlaps(one.range) }, "\(text)")
            }
        }
    }

    @Test(arguments: [
        // the number written like money is the amount, and the count or date is not
        ("Spent 99.00 GBP 2 items at Boots", "GBP", ["9900 GBP"]),
        ("On 05.12 INR 500 debited at Chai Point", "INR", []),
        // a time or date written with dots looks like money too
        ("Spent 500.00 INR 05.12 at Swiggy", "INR", ["50000 INR"]),
        ("Paid 45 EUR 03.12 REWE", "EUR", ["4500 EUR"]),
        // the end of a date joined to the amount by a space
        ("Debited on 12/03 450 INR at Swiggy", "INR", ["45000 INR"]),
        ("Paid 03.12 249 kr Rema", "NOK", ["24900 NOK"]),
        ("Paid 249 kr 14.32 ICA", "SEK", ["24900 SEK"]),
        // the dollars or the rupees: never the rate between them
        ("Txn of USD 50.00 at 83.25 INR 4162 debited", "INR", ["5000 USD", "416200 INR"]),
        // two amounts in a row: either one, but never the second number in the first currency
        ("Purchase of 45.00 USD 41.20 EUR at Fnac", "EUR", ["4500 USD", "4120 EUR"]),
        ("Spent EUR 45.00 USD 14:32", "USD", ["4500 EUR"]),
        ("Compra paid 100 USD 520,40 BRL 2 parcelas", "BRL", ["10000 USD", "52040 BRL"]),
        ("Compra paid 100 USD 520,40 BRL 14.32 Loja", "BRL", ["10000 USD", "52040 BRL"]),
        ("Purchase 20.00 USD 3,100 JPY 3 items", "JPY", ["2000 USD", "310000 JPY"]),
        ("Paid 12.30 EUR 2 items", "EUR", ["1230 EUR"]),
        // a space between groups of digits reads just like a space between two amounts
        ("Paid CNY 20 249,15 INR 14.32", "INR", ["2000 CNY", "24915 INR"]),
        ("Paid 14.32 ZAR 3 100,000.00 BRL ICA", "BRL", ["300 ZAR", "10000000 BRL"]),
        // and a number never starts inside another one
        ("Paid 03.12 EUR 30,50 249,99 BRL at Coop", "BRL", ["3050 EUR", "24999 BRL"]),
        ("Paid MXN 4,500 520,00 BRL", "BRL", ["450000 MXN", "52000 BRL"]),
        // a "$" with a code and a number after it reads both ways
        ("Charged $45.00 USD 03 Dec 2025", "CAD", ["4500 USD"]),
        ("You paid $12.99 USD 1 item", "CAD", ["1299 USD"]),
        ("Charged $249,00 MXN30 10:32 AM", "CAD", ["24900 MXN", "24900 CAD", "3000 MXN"]),
        // a clash beside it never hands a currency to a card number
        ("Paid 4521 SGD 28 kr12.00", "NOK", ["2800 SGD", "1200 NOK"]),
        ("Approved and paid 4521 KRW 1500000", "KRW", ["1500000 KRW"]),
        // digits grouped by spaces that could be two numbers, a year, a percentage
        ("Paid €45 100 Main St", "EUR", ["4500 EUR"]),
        ("Paid Qty 2 450 EUR", "EUR", ["45000 EUR"]),
        ("Paid Dec 3 249.00 USD", "USD", ["24900 USD"]),
        ("Spent 100 USD 4.99% APR", "USD", ["10000 USD"]),
        ("Paid 3 Dec 5000 KRW 2 items", "KRW", ["5000 KRW"]),
        // a price per unit, a size word, or a label number joined by a space
        ("You paid $0.125 per kWh", "USD", []),
        ("Rs 1.5 lakh debited", "INR", []),
        ("Spent $2k on flights", "USD", []),
        ("Paid Table 4 249.00 USD", "USD", ["24900 USD"]),
        ("Paid le 05/12 a 14h30 120,00 EUR", "EUR", ["12000 EUR"]),
        ("Charged 15.00USD $28.00", "CAD", ["1500 USD", "2800 CAD"]),
        ("Purchase Ref No 98765 +123,456EUR $20,40 MXN100 at 12.30", "USD", ["2040 USD", "10000 MXN"]),
        ("Paid AED 56,14500 ml", "AED", ["5614 AED"]),
        // a fuel price, a store number before a code and "$", a rate, and French Canada's "45,99 $"
        ("You paid $3.499", "USD", []),
        ("Purchase WOOLWORTHS 3366 AUD $45.00 approved", "AUD", ["4500 AUD"]),
        ("Order 1949 HKD $45.00 paid", "HKD", ["4500 HKD"]),
        ("Conversion rate USD 1 = INR 83.25", "INR", []),
        ("Achat de 45,99 $ 2 articles", "CAD", ["4599 CAD"]),
        // "Rs", "$" and "C$" are each several currencies; a code in brackets names the dollar
        ("Rs.1,500.00 debited at KFC", "PKR", ["150000 PKR"]),
        ("You spent $5,000.00 at Hi-Lo", "JMD", ["500000 JMD"]),
        ("Total (MXN)   $3,950.00", "USD", ["395000 MXN"]),
        ("Total   $45.00 (CAD)", "EUR", ["4500 CAD"]),
        ("Total   $45.00 (EUR)", "USD", []),
        ("Paid $12.500,00 at Tienda", "USD", []),
        ("38,52 l x 1,859 EUR/l", "EUR", []),
        ("You paid $2chainz $25.00", "USD", ["2500 USD"]),
        ("Rs 1.5L debited", "INR", []),
    ])
    func aTextThatCouldMeanEitherNeverGivesAWrongAmountOrFallsOver(text: String, local: String, allowed: [String]) {
        guard let amount = PaymentTextParser.parse(text, localCurrency: local)?.amount else { return }
        #expect(allowed.contains("\(amount.minorUnits) \(amount.currencyCode)"), "\(text) read as \(amount)")
    }

    @Test func readsEuroWithACommaDecimal() throws {
        let parsed = try #require(PaymentTextParser.parse("Card payment of 12,50 € at Café Lisboa was charged.", localCurrency: "EUR"))
        #expect(parsed.amount == Money(minorUnits: 1_250, currencyCode: "EUR"))
    }

    @Test func skipsCodesOffersAndMoneyComingIn() {
        #expect(PaymentTextParser.parse("123456 is your OTP for a payment of Rs 500 at Amazon. Do not share.", localCurrency: "INR") == nil)
        #expect(PaymentTextParser.parse("Rs 5,000 credited to your account from Priya.", localCurrency: "INR") == nil)
        #expect(PaymentTextParser.parse("Get 20% cashback offer! Spend Rs 999 at Myntra today.", localCurrency: "INR") == nil)
        #expect(PaymentTextParser.parse("Refund of $20.00 to your card from Uber.", localCurrency: "USD") == nil)
    }

    @Test func readsIndianGrouping() {
        #expect(PaymentTextParser.decimal("1,00,000") == 100_000)
        #expect(PaymentTextParser.decimal("1.234,50") == Decimal(string: "1234.5"))
        #expect(PaymentTextParser.decimal("1.2.3") == nil)
        // a lone dash, as a cleared share-sheet field, reads nothing and doesn't trap
        for dash in ["-", "–", ",-", ".–", " - ", ""] { #expect(PaymentTextParser.decimal(dash) == nil, "\(dash)") }
        #expect(PaymentTextParser.decimal("45,-") == 45)
        #expect(PaymentTextParser.decimal("45-") == 45)
    }

    @Test func readsOneDecimalAndDotThousands() throws {
        #expect(PaymentTextParser.decimal("12,5") == Decimal(string: "12.5"))
        #expect(PaymentTextParser.decimal("1.234") == 1_234)
        #expect(PaymentTextParser.decimal("1.234.567") == 1_234_567)
        #expect(PaymentTextParser.decimal("1,234") == 1_234)
        #expect(PaymentTextParser.decimal("1.50") == Decimal(string: "1.5"))
        let parsed = try #require(PaymentTextParser.parse("Card payment of 1.234 € at Hotel Lisboa was charged.", localCurrency: "EUR"))
        #expect(parsed.amount == Money(minorUnits: 123_400, currencyCode: "EUR"))
    }

    @Test func screenshotPrefersTheTotalLine() {
        let reading = ScreenshotPaymentReader.reading(
            from: ["9:41", "Latest Transactions", "Trattoria Roma", "Pasta €18.00", "Wine €24.00", "Total €42.00"],
            localCurrency: "EUR"
        )
        #expect(reading.merchant == "Trattoria Roma")
        #expect(reading.amount == Money(minorUnits: 4_200, currencyCode: "EUR"))
    }
}

@MainActor
@Suite("Payment splitting and trips")
struct PaymentSplitterTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    @Test func splitsLikeTheGroupUsuallyDoes() throws {
        let services = try DataServices.inMemory()
        let me = try services.people.ensureMe(name: "Me")
        let leo = Person(name: "Leo")
        try services.people.add(leo)
        let group = SplitGroup(name: "Flat", currencyCode: "USD", memberIDs: [me.id, leo.id])
        try services.groups.create(group)
        let payment = PendingPayment(
            id: UUID(), merchant: "Trader Joe's", amount: Money(minorUnits: 6_000, currencyCode: "USD"), date: Date(), source: .wallet
        )
        let expense = try PaymentSplitter(services: services, defaults: isolatedDefaults()).split(payment, into: group, category: nil)
        #expect(expense.payers == [me.id: payment.amount])
        #expect(expense.split == .equal(participants: [me.id, leo.id]))
        #expect(try services.expenses.expenses(in: group.id).count == 1)
    }

    @Test func tripCoversWholeDays() throws {
        // saved as the app saves trip days, from dates picked at any time of day
        let start = TripDay.stored(calendar.date(from: DateComponents(year: 2027, month: 5, day: 1, hour: 15))!, calendar: calendar)
        let end = TripDay.stored(calendar.date(from: DateComponents(year: 2027, month: 5, day: 4, hour: 9))!, calendar: calendar)
        let trip = SplitGroup(name: "Lisbon", currencyCode: "EUR", kind: .trip, tripStart: start, tripEnd: end)
        let range = try #require(SplitTargetPicker.tripRange(of: trip, calendar: calendar))
        #expect(range.lowerBound == calendar.date(from: DateComponents(year: 2027, month: 5, day: 1)))
        #expect(range.upperBound == calendar.date(from: DateComponents(year: 2027, month: 5, day: 5)))
        let lateOnLastDay = calendar.date(from: DateComponents(year: 2027, month: 5, day: 4, hour: 23))!
        #expect(SplitTargetPicker.activeTrip(among: [trip], on: lateOnLastDay, calendar: calendar)?.id == trip.id)
        #expect(SplitTargetPicker.activeTrip(among: [trip], on: range.upperBound, calendar: calendar) == nil)
    }

    /// An inbox in its own file with two payments waiting from a trip, and the wrap-up offered for them.
    private func tripToWrapUp() throws -> (services: DataServices, inbox: PaymentInbox, wrapUp: InboxReview.WrapUp) {
        let services = try DataServices.inMemory()
        let me = try services.people.ensureMe(name: "Me")
        let leo = Person(name: "Leo")
        try services.people.add(leo)
        let trip = SplitGroup(name: "Lisbon", currencyCode: "EUR", kind: .trip, memberIDs: [me.id, leo.id])
        try services.groups.create(trip)
        let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "PaymentInbox-\(UUID().uuidString).json"))
        let now = Date()
        let taxi = try #require(file.update {
            $0.capture(merchant: "Taxi", amount: Money(minorUnits: 2_400, currencyCode: "EUR"), date: now, source: .wallet, now: now).payment
        })
        let dinner = try #require(file.update {
            $0.capture(
                merchant: "Time Out Market", amount: Money(minorUnits: 8_600, currencyCode: "EUR"),
                date: now.addingTimeInterval(3_600), source: .wallet, now: now
            ).payment
        })
        let inbox = PaymentInbox(file: file)
        inbox.runsEffects = false
        inbox.defaults = isolatedDefaults()
        let wrapUp = InboxReview.WrapUp(trip: trip, payments: [taxi, dinner], offeredUntil: now.addingTimeInterval(14 * 86_400))
        return (services, inbox, wrapUp)
    }

    @Test func aPaymentIsNeverSplitTwice() throws {
        let (services, inbox, wrapUp) = try tripToWrapUp()
        let taxi = wrapUp.payments[0]
        #expect(try inbox.split(taxi, into: wrapUp.trip, services: services) != nil)
        // the wrap-up still holds the payment as it was when the sheet opened
        #expect(try inbox.split(taxi, into: wrapUp.trip, services: services) == nil)
        #expect(try services.expenses.expenses(in: wrapUp.trip.id, includeDeleted: false).count == 1)
    }

    @Test func tryingAWrapUpAgainAddsEachPaymentOnce() throws {
        let (services, inbox, wrapUp) = try tripToWrapUp()
        let controller = InboxController(services: services, inbox: inbox)
        var choices = WrapUpChoices(payments: wrapUp.payments)
        // the first try split the taxi before it stopped
        try inbox.split(wrapUp.payments[0], into: wrapUp.trip, services: services)

        let done = controller.wrapUp(wrapUp, choices: &choices)
        #expect(done)
        let expenses = try services.expenses.expenses(in: wrapUp.trip.id, includeDeleted: false)
        #expect(expenses.map(\.title).sorted() == ["Taxi", "Time Out Market"])
        #expect(wrapUp.payments.allSatisfy { inbox.payment(id: $0.id)?.status == .split })
        #expect(controller.wrapUpError == nil)
    }

    @Test func aPaymentKeptAsMineIsLeftOutOfTheWrapUp() throws {
        let (services, inbox, wrapUp) = try tripToWrapUp()
        let controller = InboxController(services: services, inbox: inbox)
        let dinner = wrapUp.payments[1]
        // marked Mine from its notification while the wrap-up was open
        inbox.dismiss(dinner.id)

        var choices = WrapUpChoices(payments: wrapUp.payments)
        let done = controller.wrapUp(wrapUp, choices: &choices)
        #expect(done)
        let expenses = try services.expenses.expenses(in: wrapUp.trip.id, includeDeleted: false)
        #expect(expenses.map(\.title) == ["Taxi"])
        #expect(inbox.payment(id: dinner.id)?.status == .dismissed)
    }

    @Test func paymentLinkRoundTrips() {
        let id = UUID()
        #expect(DeepLink(url: DeepLink.payment(id).url) == .payment(id))
    }
}
