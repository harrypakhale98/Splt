import Foundation
import SpltCore
import Testing
@testable import Splt

/// The same charge every month is a subscription, unless it is one you split.
@Suite("Charges that come back")
struct SharedChargeTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    /// Pays the same amount at the same shop, `days` from the start.
    private func pay(_ merchant: String, dollars: Int64, days: Double, in state: inout PaymentInboxState) -> PendingPayment {
        let date = now.addingTimeInterval(days * day)
        return state.capture(
            merchant: merchant, amount: Money(minorUnits: dollars * 100, currencyCode: "USD"), date: date, source: .wallet, now: date
        ).payment
    }

    @Test func aChargeYouSplitLastMonthIsAskedAboutAgain() {
        var state = PaymentInboxState()
        let first = pay("City Internet", dollars: 30, days: 0, in: &state)
        state.resolve(id: first.id, as: .split, expenseID: UUID(), groupID: UUID(), now: first.date)
        let second = pay("City Internet", dollars: 30, days: 28, in: &state)
        #expect(state.payment(id: first.id) != nil)
        #expect(!state.isRecurring(second))
        #expect(PaymentScorer().priority(of: second, in: state) == .high)

        // and the month after, with the one before it still waiting
        let third = pay("City Internet", dollars: 30, days: 56, in: &state)
        #expect(PaymentScorer().priority(of: third, in: state) == .high)
    }

    @Test func aSubscriptionAtAShopYouSplitWithStaysQuietOnceMarkedMine() {
        var state = PaymentInboxState()
        let order = pay("Corner Shop", dollars: 80, days: 0, in: &state)
        state.resolve(id: order.id, as: .split, expenseID: UUID(), groupID: UUID(), now: order.date)
        let member = pay("Corner Shop", dollars: 15, days: 2, in: &state)
        state.resolve(id: member.id, as: .dismissed, now: member.date)
        let next = pay("Corner Shop", dollars: 15, days: 30, in: &state)
        #expect(state.isRecurring(next))
        #expect(PaymentScorer().priority(of: next, in: state) == .quiet)
    }

    @Test func aSubscriptionYouNeverSplitStaysQuiet() {
        var state = PaymentInboxState()
        _ = pay("Netflix", dollars: 15, days: 0, in: &state)
        let second = pay("NETFLIX", dollars: 15, days: 30, in: &state)
        #expect(PaymentScorer().priority(of: second, in: state) == .quiet)
        // another amount, or the same one sooner, isn't one
        let other = pay("Netflix", dollars: 22, days: 31, in: &state)
        #expect(!state.isRecurring(other))
        let soon = pay("Blue Bottle", dollars: 6, days: 0, in: &state)
        _ = pay("Blue Bottle", dollars: 6, days: 5, in: &state)
        #expect(!state.isRecurring(soon))
    }
}
