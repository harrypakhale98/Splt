import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Widget intents")
struct WidgetIntentTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func payment(daysAgo: Double) -> PendingPayment {
        PendingPayment(
            id: UUID(), merchant: "Nobu", amount: Money(minorUnits: 4_200, currencyCode: "USD"),
            date: now.addingTimeInterval(-daysAgo * day), source: .wallet
        )
    }

    @Test func splitLastPaymentOpensTheOneTheListShowsFirst() {
        let quiet = payment(daysAgo: 0)
        let asked = payment(daysAgo: 1)
        // the app decided not to ask about the newest one, so the list starts with the next
        let snapshot = ToSplitSnapshot(reviewed: [quiet.id, asked.id], counted: [asked.id])
        let url = SplitLastPaymentIntent.destination(pending: [quiet, asked], snapshot: snapshot, now: now)
        #expect(url == SpltWidgetKind.paymentURL(asked.id))
    }

    @Test func splitLastPaymentSkipsPaymentsAWeekOld() {
        let old = payment(daysAgo: 8)
        let url = SplitLastPaymentIntent.destination(pending: [old], snapshot: ToSplitSnapshot(), now: now)
        #expect(url == SpltWidgetKind.activityURL)
    }

    @Test func splitLastPaymentOpensToSplitWhenNothingWaits() {
        #expect(SplitLastPaymentIntent.destination(pending: [], snapshot: ToSplitSnapshot(), now: now) == SpltWidgetKind.activityURL)
    }

    @Test func mineKeepsThePaymentAndLearnsFromIt() throws {
        let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "Mine-\(UUID().uuidString).json"))
        defer { try? FileManager.default.removeItem(at: file.url) }
        let caught = try #require(file.update {
            $0.capture(merchant: "Blue Bottle", amount: Money(minorUnits: 640, currencyCode: "USD"), date: now, source: .wallet, now: now)
        })
        #expect(NotSharedIntent.markMine(caught.payment.id, in: file, now: now))
        let state = file.read()
        #expect(state.payment(id: caught.payment.id)?.status == .dismissed)
        #expect(state.pending.isEmpty)
        #expect(state.memory(for: caught.payment)?.dismissCount == 1)
        // a second tap, or one after the app already split it, changes nothing
        #expect(!NotSharedIntent.markMine(caught.payment.id, in: file, now: now))
        #expect(file.read().memory(for: caught.payment)?.dismissCount == 1)
    }

    @Test func mineOnTheWidgetNeverMutesAMerchant() throws {
        let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "Mine-\(UUID().uuidString).json"))
        defer { try? FileManager.default.removeItem(at: file.url) }
        for day in 0..<2 {
            let date = now.addingTimeInterval(Double(day) * 86_400)
            let caught = try #require(file.update {
                $0.capture(merchant: "Blue Bottle", amount: Money(minorUnits: 640, currencyCode: "USD"), date: date, source: .wallet, now: date)
            })
            #expect(NotSharedIntent.markMine(caught.payment.id, in: file, now: date))
        }
        // the widget can't say so or offer Undo, so the merchant is still asked about
        let memory = try #require(file.read().merchants.values.first)
        #expect(memory.dismissCount == 2)
        #expect(!memory.isMuted)
    }

    @Test func theEveningSummaryStaysWhileSomethingFromTodayWaits() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let today = payment(daysAgo: 0)
        let yesterday = payment(daysAgo: 1)
        let both = ToSplitSnapshot(reviewed: [today.id, yesterday.id], counted: [today.id, yesterday.id])
        #expect(NotSharedIntent.othersWaitToday(pending: [today, yesterday], snapshot: both, now: now, calendar: calendar))
        // only yesterday's is left, so the summary of today has nothing to say
        #expect(!NotSharedIntent.othersWaitToday(pending: [yesterday], snapshot: both, now: now, calendar: calendar))
        #expect(!NotSharedIntent.othersWaitToday(pending: [], snapshot: ToSplitSnapshot(), now: now, calendar: calendar))
    }

    @Test func mineKeepsTheSummaryOnlyForThePaymentsItLists() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour))!
        }
        func paid(_ date: Date) -> PendingPayment {
            PendingPayment(id: UUID(), merchant: "Nobu", amount: Money(minorUnits: 4_200, currencyCode: "USD"), date: date, source: .wallet)
        }
        let afternoon = paid(at(1, 14)), late = paid(at(1, 22))
        // the next morning, tonight's summary still lists last night's payment, so it stays for that one
        #expect(NotSharedIntent.othersWaitToday(pending: [late], snapshot: ToSplitSnapshot(), now: at(2, 10), calendar: calendar))
        // late the same evening, the afternoon's was in the summary that has fired, so it doesn't keep the next one
        #expect(!NotSharedIntent.othersWaitToday(pending: [afternoon], snapshot: ToSplitSnapshot(), now: at(1, 23), calendar: calendar))
    }

    @Test func mineOnAPaymentThatIsGoneDoesNothing() {
        let file = PaymentInboxFile(url: FileManager.default.temporaryDirectory.appending(path: "Mine-\(UUID().uuidString).json"))
        defer { try? FileManager.default.removeItem(at: file.url) }
        #expect(!NotSharedIntent.markMine(UUID(), in: file, now: now))
    }

    @MainActor
    @Test func mineAndTheAppShareTheEveningSummarysID() {
        // the widget's Mine takes the summary back by this id, so it must be the one the app schedules
        #expect(PaymentNotifier.digestID == PendingPayment.digestNotificationID)
        #expect(PaymentNotifier.scheduledByThis(among: [PendingPayment.digestNotificationID]) == [PendingPayment.digestNotificationID])
    }

    @Test func toSplitKeepsEachPaymentsGroupAndReadsOlderSaves() throws {
        let id = UUID()
        let snapshot = ToSplitSnapshot(counted: [id], targets: [id: "Lisbon"])
        let data = try JSONEncoder().encode(snapshot)
        #expect(try JSONDecoder().decode(ToSplitSnapshot.self, from: data).targets[id] == "Lisbon")
        let older = Data(#"{"reviewed":[],"counted":[]}"#.utf8)
        #expect(try JSONDecoder().decode(ToSplitSnapshot.self, from: older).targets.isEmpty)
    }

    @Test func theWidgetSaysWhenAsTheListDoes() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let english = Locale(identifier: "en_US")
        func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, year: Int = 2026) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
        }
        let now = at(11, 16, 21, 30)
        func when(_ date: Date) -> String {
            PaymentWhen.text(for: date, now: now, calendar: calendar, locale: english)
        }
        #expect(when(at(11, 16, 19, 30)) == "2 hours ago")
        #expect(when(at(11, 15, 23, 30)) == "22 hours ago")
        #expect(when(at(11, 15, 20)) == "yesterday")
        // nearly two days before, and still yesterday
        #expect(when(at(11, 15, 0, 10)) == "yesterday")
        // from then on the day, as every other list writes it
        #expect(when(at(11, 14, 23, 50)) == "Nov 14")
        #expect(when(at(10, 27, 12)) == "Oct 27")
        #expect(when(at(12, 30, 12, year: 2025)) == "Dec 30, 2025")
    }

    @Test func totalsAddUpPerCurrency() {
        let amounts = [
            Money(minorUnits: 1_000, currencyCode: "USD"), Money(minorUnits: 500, currencyCode: "EUR"),
            Money(minorUnits: 250, currencyCode: "USD"),
        ]
        let locale = Locale(identifier: "en_US")
        let expected = MoneyFormatting.magnitudeString(Money(minorUnits: 500, currencyCode: "EUR"), locale: locale)
            + " + " + MoneyFormatting.magnitudeString(Money(minorUnits: 1_250, currencyCode: "USD"), locale: locale)
        #expect(MoneyFormatting.total(amounts, locale: locale) == expected)
    }
}
