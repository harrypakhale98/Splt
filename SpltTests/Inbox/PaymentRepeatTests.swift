import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Catching one payment once")
struct PaymentRepeatTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func usd(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "USD") }

    @Test func walletAndABankTextWithAnotherNameAreOnePayment() {
        var state = PaymentInboxState()
        state.capture(merchant: "Starbucks", amount: usd(575), date: now, source: .wallet, now: now)
        let text = state.capture(merchant: "SQ *STARBUCKS 1234", amount: usd(575), date: now.addingTimeInterval(15), source: .text, now: now)
        #expect(!text.isNew)
        state.capture(merchant: "Uber", amount: usd(2_345), date: now, source: .wallet, now: now)
        #expect(!state.capture(merchant: "Uber Trip", amount: usd(2_345), date: now.addingTimeInterval(10), source: .text, now: now).isNew)
        state.capture(merchant: "Café de Flore", amount: usd(4_500), date: now, source: .wallet, now: now)
        #expect(!state.capture(merchant: "CAFE DE FLORE", amount: usd(4_500), date: now.addingTimeInterval(30), source: .text, now: now).isNew)
        #expect(state.payments.count == 3)
    }

    @Test func aLateTextIsStillTheSamePayment() {
        var state = PaymentInboxState()
        state.capture(merchant: "Trader Joe's", amount: usd(2_317), date: now, source: .wallet, now: now)
        #expect(!state.capture(merchant: "TRADER JOE'S #552", amount: usd(2_317), date: now.addingTimeInterval(180), source: .text, now: now).isNew)
        #expect(state.capture(merchant: "Trader Joe's", amount: usd(2_317), date: now.addingTimeInterval(3_600), source: .text, now: now).isNew)
    }

    @Test func twoRealPaymentsFromOneSourceAreKept() {
        var state = PaymentInboxState()
        state.capture(merchant: "Blue Bottle Coffee", amount: usd(450), date: now, source: .wallet, now: now)
        #expect(state.capture(merchant: "Blue Bottle Coffee", amount: usd(450), date: now.addingTimeInterval(60), source: .wallet, now: now).isNew)
        #expect(state.payments.count == 2)
    }

    @Test func aTextWithOnlyTheDayMatchesThatDaysPayment() {
        var calendar = Calendar.current
        calendar.timeZone = .current
        let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: now)!
        let midday = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now)!
        var state = PaymentInboxState()
        state.capture(merchant: "Trader Joe's", amount: usd(2_317), date: morning, source: .wallet, now: now)
        #expect(!state.capture(merchant: "TRADER JOE'S", amount: usd(2_317), date: midday, source: .text, timeKnown: false, now: now).isNew)
        #expect(state.capture(merchant: "Safeway", amount: usd(2_317), date: midday, source: .text, timeKnown: false, now: now).isNew)
    }
}
