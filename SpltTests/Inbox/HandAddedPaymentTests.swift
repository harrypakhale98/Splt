import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Payments added by hand")
struct HandAddedPaymentTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func usd(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "USD") }

    @Test func aPaymentSharedLongAfterItWasPaidIsKept() {
        var state = PaymentInboxState()
        let shared = state.capture(
            merchant: "Hotel Avenida", amount: usd(48_000), date: now.addingTimeInterval(-100 * day), source: .screenshot, now: now
        )
        #expect(shared.isNew)
        #expect(state.pending.map(\.id) == [shared.payment.id])
        // forgotten 90 days after it came in, not 90 days after it was paid
        state.prune(now: now.addingTimeInterval(89 * day))
        #expect(state.pending.count == 1)
        state.prune(now: now.addingTimeInterval(91 * day))
        #expect(state.pending.isEmpty)
    }

    @Test func aPaymentSharedDaysAfterItWasPaidWaitsAWeek() {
        var state = PaymentInboxState()
        let shared = state.capture(
            merchant: "Taqueria", amount: usd(6_480), date: now.addingTimeInterval(-10 * day), source: .screenshot, now: now
        ).payment
        #expect(shared.caughtAt == now)
        let snapshot = ToSplitSnapshot()
        #expect(snapshot.count(in: state.pending, at: now) == 1)
        let drop = now.addingTimeInterval(ToSplitSnapshot.staleAfter + 1)
        #expect(snapshot.changes(in: state.pending, after: now) == [drop])
        #expect(snapshot.count(in: state.pending, at: drop) == 0)
    }

    @Test func oneCaughtAsYouPayStillTurnsOldAWeekAfterItWasPaid() {
        // as ToSplitSnapshotTests.countDropsWhenAPaymentTurnsAWeekOld: Wallet and bank texts count from when they were paid
        var state = PaymentInboxState()
        state.capture(merchant: "Nobu", amount: usd(9_000), date: now.addingTimeInterval(-8 * day), source: .text, now: now)
        #expect(state.pending.count == 1)
        #expect(ToSplitSnapshot().count(in: state.pending, at: now) == 0)
    }

    @MainActor
    @Test func theListAsksAboutAPaymentSharedLate() throws {
        let services = try DataServices.inMemory()
        var state = PaymentInboxState()
        let shared = state.capture(
            merchant: "Hotel Avenida", amount: usd(48_000), date: now.addingTimeInterval(-10 * day), source: .screenshot, now: now
        ).payment
        let review = InboxReview(state: state, services: services, now: now)
        #expect(review.toSplit.map(\.id) == [shared.id])
        #expect(review.everythingElse.isEmpty)
    }

    @Test func aFileFromAnOlderBuildCountsFromWhenItWasPaid() throws {
        let id = UUID()
        let paid = now.addingTimeInterval(-10 * day).timeIntervalSinceReferenceDate
        let json = """
        {"payments": [{"id": "\(id.uuidString)", "merchant": "Taqueria", "amount": {"minorUnits": 6480, "currencyCode": "USD"},
          "date": \(paid), "source": "screenshot", "status": "pending"}]}
        """
        let state = try JSONDecoder().decode(PaymentInboxState.self, from: Data(json.utf8))
        let payment = try #require(state.payments.first)
        #expect(payment.caughtAt == nil)
        #expect(payment.agesFrom == payment.date)
        #expect(ToSplitSnapshot().count(in: state.pending, at: now) == 0)
    }

    @Test func anOlderBuildStillReadsTheFile() throws {
        // the fields an older build needs, read as it reads them, skipping the ones it doesn't know
        struct OlderPayment: Decodable {
            var id: UUID
            var merchant: String
            var amount: Money
            var date: Date
            var source: String
            var status: String
        }
        struct OlderState: Decodable {
            var payments: [OlderPayment]
        }
        var state = PaymentInboxState()
        let caught = state.capture(merchant: "Taqueria", amount: usd(6_480), date: now, source: .screenshot, now: now).payment
        let data = try JSONEncoder().encode(state)
        let older = try JSONDecoder().decode(OlderState.self, from: data)
        #expect(older.payments.map(\.id) == [caught.id])
        #expect(older.payments.first?.date == now)
        // and this build reads it back with the time it was caught
        #expect(try JSONDecoder().decode(PaymentInboxState.self, from: data).payments.first?.caughtAt == now)
    }

    @Test func sharingAPaymentMarkedMineAgainPutsItBack() throws {
        let paid = now.addingTimeInterval(-10 * day)
        var state = PaymentInboxState()
        let caught = state.capture(merchant: "Nobu", amount: usd(9_000), date: paid, source: .wallet, now: paid).payment
        state.resolve(id: caught.id, as: .dismissed, now: paid)

        let shared = state.capture(merchant: "NOBU", amount: usd(9_000), date: paid.addingTimeInterval(60), source: .screenshot, now: now)
        #expect(shared.isNew)
        #expect(shared.payment.id == caught.id)
        #expect(state.payments.count == 1)
        let back = try #require(state.payment(id: caught.id))
        #expect(back.status == .pending)
        #expect(back.resolvedAt == nil)
        #expect(back.caughtAt == now)
        // added by hand now, so it waits a week from now as the share sheet says
        #expect(ToSplitSnapshot().count(in: state.pending, at: now) == 1)
    }

    @Test func aPaymentCaughtAgainAutomaticallyStaysMine() {
        var state = PaymentInboxState()
        let caught = state.capture(merchant: "Nobu", amount: usd(9_000), date: now, source: .wallet, now: now).payment
        state.resolve(id: caught.id, as: .dismissed, now: now)
        // the Wallet automation running again, or the bank's text for it
        #expect(!state.capture(merchant: "Nobu", amount: usd(9_000), date: now.addingTimeInterval(5), source: .wallet, now: now).isNew)
        #expect(!state.capture(merchant: "NOBU", amount: usd(9_000), date: now.addingTimeInterval(60), source: .text, now: now).isNew)
        #expect(state.payment(id: caught.id)?.status == .dismissed)
    }

    @Test func sharingASplitPaymentAgainAddsNothing() {
        var state = PaymentInboxState()
        let caught = state.capture(merchant: "Nobu", amount: usd(9_000), date: now, source: .wallet, now: now).payment
        state.resolve(id: caught.id, as: .split, expenseID: UUID(), now: now)
        #expect(!state.capture(merchant: "Nobu", amount: usd(9_000), date: now.addingTimeInterval(60), source: .screenshot, now: now).isNew)
        #expect(state.payment(id: caught.id)?.status == .split)
        #expect(state.pending.isEmpty)
    }

    @Test func sharingAPaymentStillWaitingCountsFromNow() throws {
        let paid = now.addingTimeInterval(-10 * day)
        var state = PaymentInboxState()
        let caught = state.capture(merchant: "Nobu", amount: usd(9_000), date: paid, source: .wallet, now: paid).payment
        #expect(ToSplitSnapshot().count(in: state.pending, at: now) == 0)

        let shared = state.capture(merchant: "NOBU", amount: usd(9_000), date: paid.addingTimeInterval(60), source: .screenshot, now: now)
        #expect(!shared.isNew)
        let refreshed = try #require(state.payment(id: caught.id))
        #expect(refreshed.source == .screenshot)
        #expect(refreshed.caughtAt == now)
        #expect(ToSplitSnapshot().count(in: state.pending, at: now) == 1)

        // the same screenshot shared again is still the payment Wallet caught
        let again = state.capture(merchant: "NOBU", amount: usd(9_000), date: paid.addingTimeInterval(60), source: .screenshot, now: now)
        #expect(!again.isNew)
        #expect(again.payment.id == caught.id)
        #expect(state.pending.count == 1)
        #expect(state.payment(id: caught.id)?.caughtFrom == .wallet)
    }

    @Test func aSecondWalletPaymentAfterASharedOneIsItsOwn() {
        var state = PaymentInboxState()
        let first = state.capture(merchant: "Blue Bottle", amount: usd(640), date: now, source: .wallet, now: now).payment
        state.capture(merchant: "Blue Bottle", amount: usd(640), date: now.addingTimeInterval(30), source: .screenshot, now: now)
        // a second coffee two minutes later, caught by Wallet as you pay
        let second = state.capture(
            merchant: "Blue Bottle", amount: usd(640), date: now.addingTimeInterval(120), source: .wallet, now: now.addingTimeInterval(120)
        )
        #expect(second.isNew)
        #expect(second.payment.id != first.id)
        #expect(state.pending.count == 2)
    }

    @Test func whereAPaymentWasFirstCaughtIsKeptInTheFile() throws {
        var state = PaymentInboxState()
        let caught = state.capture(merchant: "Nobu", amount: usd(9_000), date: now, source: .wallet, now: now).payment
        #expect(state.payment(id: caught.id)?.firstSource == nil)
        state.capture(merchant: "Nobu", amount: usd(9_000), date: now.addingTimeInterval(60), source: .screenshot, now: now)
        let read = try JSONDecoder().decode(PaymentInboxState.self, from: JSONEncoder().encode(state))
        let payment = try #require(read.payment(id: caught.id))
        #expect(payment.source == .screenshot)
        #expect(payment.firstSource == .wallet)
        #expect(payment.caughtFrom == .wallet)
        // a file saved before this was kept counts from where it came from
        let older = PendingPayment(id: UUID(), merchant: "Taqueria", amount: usd(6_480), date: now, source: .text)
        #expect(older.caughtFrom == .text)
    }

    @Test func aTakenBackExpenseStaysWithThePaymentThroughMineAndShare() throws {
        var state = PaymentInboxState()
        let caught = state.capture(merchant: "Nobu", amount: usd(9_000), date: now, source: .wallet, now: now).payment
        let made = UUID()
        let before = state.memory(for: caught)
        state.resolve(id: caught.id, as: .split, expenseID: made, now: now)
        let afterSplit = state.memory(for: caught)
        let undoneSplit = state.reopen(id: caught.id, from: .split, expenseID: made, before: before, after: afterSplit)
        #expect(undoneSplit)

        // Mine keeps it, and Undo of that Mine still puts the payment back
        let beforeMine = state.memory(for: caught)
        state.resolve(id: caught.id, as: .dismissed, now: now)
        #expect(state.payment(id: caught.id)?.expenseID == made)
        let afterMine = state.memory(for: caught)
        let undoneMine = state.reopen(id: caught.id, from: .dismissed, before: beforeMine, after: afterMine)
        #expect(undoneMine)
        #expect(state.payment(id: caught.id)?.expenseID == made)

        // Mine again, then shared again: still kept
        state.resolve(id: caught.id, as: .dismissed, now: now)
        let shared = state.capture(merchant: "Nobu", amount: usd(9_000), date: now.addingTimeInterval(60), source: .screenshot, now: now)
        #expect(shared.payment.id == caught.id)
        #expect(state.payment(id: caught.id)?.status == .pending)
        #expect(state.payment(id: caught.id)?.expenseID == made)

        // so once that expense is restored, the payment counts as split
        let settled = state.settleRestored(isLive: { $0 == made }, now: now)
        #expect(settled)
        #expect(state.payment(id: caught.id)?.status == .split)
        #expect(state.payment(id: caught.id)?.expenseID == made)
    }

    @Test func aStalePaymentSharedAgainCountsOnTheWidget() throws {
        let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "Shared-\(UUID().uuidString).json"))
        let suite = "HandAddedPaymentTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: file.url)
            defaults.removePersistentDomain(forName: suite)
        }
        let paid = now.addingTimeInterval(-10 * day)
        let caught = try #require(file.update {
            $0.capture(merchant: "Nobu", amount: usd(9_000), date: paid, source: .wallet, now: paid).payment
        })
        // the app looked at it and set it aside as more than a week old
        let other = UUID()
        ToSplitSnapshot(reviewed: [caught.id, other], counted: [other]).save(to: defaults)
        #expect(ToSplitSnapshot.load(from: defaults).count(in: file.read().pending, at: now) == 0)

        // as the share extension saves it
        let shared = file.captureByHand(
            merchant: "NOBU", amount: usd(9_000), date: paid.addingTimeInterval(60), timeKnown: true, now: now, defaults: defaults
        )
        #expect(shared?.id == caught.id)
        let snapshot = ToSplitSnapshot.load(from: defaults)
        #expect(snapshot.count(in: file.read().pending, at: now) == 1)
        // the rest of what the app decided stays
        #expect(snapshot.reviewed == [other])
        #expect(snapshot.counted == [other])
    }

    @Test func mineThenSharedThenMineAgainIsOneDismissal() {
        var state = PaymentInboxState()
        let caught = state.capture(merchant: "Nobu", amount: usd(9_000), date: now, source: .wallet, now: now).payment
        state.resolve(id: caught.id, as: .dismissed, now: now)
        state.capture(merchant: "Nobu", amount: usd(9_000), date: now.addingTimeInterval(60), source: .screenshot, now: now)
        #expect(state.memory(for: caught) == nil)
        // the same payment marked Mine twice never mutes its merchant
        let muted = state.resolve(id: caught.id, as: .dismissed, now: now)
        #expect(!muted)
        #expect(state.memory(for: caught)?.dismissCount == 1)
        #expect(state.memory(for: caught)?.isMuted == false)
    }

    @Test func sharingAPaymentThatTaughtNothingLeavesTheCountAlone() {
        var state = PaymentInboxState()
        let payments = (0..<3).map { index in
            state.capture(
                merchant: "Nobu", amount: usd(9_000), date: now.addingTimeInterval(Double(index) * day), source: .wallet, now: now
            ).payment
        }
        // turned off in a trip's wrap-up, which teaches nothing, then two marked Mine that mute the shop
        state.resolve(id: payments[0].id, as: .dismissed, learns: false, now: now)
        state.resolve(id: payments[1].id, as: .dismissed, now: now)
        state.resolve(id: payments[2].id, as: .dismissed, now: now)
        let shared = state.capture(
            merchant: "Nobu", amount: usd(9_000), date: now.addingTimeInterval(60), source: .screenshot, now: now
        )
        #expect(shared.payment.id == payments[0].id)
        #expect(state.memory(for: payments[0])?.dismissCount == 2)
        #expect(state.memory(for: payments[0])?.isMuted == true)
    }

    @Test func sharingAPaymentMarkedMineLiftsTheMuteItCaused() {
        var state = PaymentInboxState()
        let payments = (0..<2).map { index in
            state.capture(
                merchant: "Nobu", amount: usd(9_000), date: now.addingTimeInterval(Double(index) * day), source: .wallet, now: now
            ).payment
        }
        for payment in payments { state.resolve(id: payment.id, as: .dismissed, now: now) }
        #expect(state.memory(for: payments[0])?.isMuted == true)
        // as putting it back does: one Mine alone doesn't mute a shop
        state.capture(merchant: "Nobu", amount: usd(9_000), date: now.addingTimeInterval(60), source: .screenshot, now: now)
        #expect(state.payment(id: payments[0].id)?.status == .pending)
        #expect(state.memory(for: payments[0])?.isMuted != true)
    }

    @Test func undoTakesBackOnlyWhatTheSwipeTaught() throws {
        let group = UUID()
        var state = PaymentInboxState()
        let lunch = state.capture(merchant: "Nobu", amount: usd(4_000), date: now, source: .wallet, now: now).payment
        let dinner = state.capture(merchant: "Nobu", amount: usd(9_000), date: now.addingTimeInterval(3_600), source: .wallet, now: now).payment
        let before = state.memory(for: lunch)
        state.resolve(id: lunch.id, as: .split, expenseID: UUID(), groupID: group, category: .dining, now: now)
        let after = state.memory(for: lunch)
        // learned after the swipe, from another payment
        state.resolve(id: dinner.id, as: .split, expenseID: UUID(), groupID: group, category: .dining, now: now)

        let expenseID = try #require(state.payment(id: lunch.id)?.expenseID)
        let reopened = state.reopen(id: lunch.id, from: .split, expenseID: expenseID, before: before, after: after)
        #expect(reopened)
        let memory = try #require(state.memory(for: lunch))
        #expect(memory.splitCount == 1)
        #expect(memory.groupID == group)
        #expect(memory.category == .dining)
        // the payment keeps the taken-back expense's id, in case that expense is restored
        #expect(state.payment(id: lunch.id)?.expenseID == expenseID)
        #expect(state.payment(id: lunch.id)?.status == .pending)
    }

    @Test func undoOfASplitPutsBackTheMineCountItReset() throws {
        var state = PaymentInboxState()
        let coffee = state.capture(merchant: "Blue Bottle", amount: usd(640), date: now, source: .wallet, now: now).payment
        let beans = state.capture(merchant: "Blue Bottle", amount: usd(2_200), date: now.addingTimeInterval(3_600), source: .wallet, now: now).payment
        state.resolve(id: coffee.id, as: .dismissed, now: now)
        let before = state.memory(for: beans)
        state.resolve(id: beans.id, as: .split, expenseID: UUID(), groupID: UUID(), now: now)
        let after = state.memory(for: beans)
        #expect(after?.dismissCount == 0)

        let expenseID = try #require(state.payment(id: beans.id)?.expenseID)
        state.reopen(id: beans.id, from: .split, expenseID: expenseID, before: before, after: after)
        #expect(state.memory(for: beans) == before)
    }

    @MainActor
    @Test func theReviewReadsNoFurtherBackThanPaymentsAreKept() {
        let ancient = PendingPayment(
            id: UUID(), merchant: "Hotel", amount: usd(48_000), date: now.addingTimeInterval(-400 * day), caughtAt: now, source: .screenshot
        )
        let recent = PendingPayment(id: UUID(), merchant: "Taqueria", amount: usd(6_480), date: now, source: .wallet)
        let hours = TimeInterval(3 * 3_600)
        #expect(InboxReview.readsFrom(pending: [recent, ancient], now: now)
            == now.addingTimeInterval(-PaymentInboxState.keepPendingFor - hours))
        #expect(InboxReview.readsFrom(pending: [recent], now: now) == now.addingTimeInterval(-30 * day - hours))
    }

    @Test func mineOnTheWidgetThenSharedAgainComesBack() throws {
        let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "Shared-\(UUID().uuidString).json"))
        defer { try? FileManager.default.removeItem(at: file.url) }
        let caught = try #require(file.update {
            $0.capture(merchant: "Blue Bottle", amount: usd(1_240), date: now, source: .wallet, now: now).payment
        })
        #expect(NotSharedIntent.markMine(caught.id, in: file, now: now))
        // as the share extension saves it
        file.update {
            $0.capture(merchant: "Blue Bottle", amount: usd(1_240), date: now.addingTimeInterval(120), source: .screenshot, now: now)
        }
        let state = file.read()
        #expect(state.pending.map(\.id) == [caught.id])
    }
}
