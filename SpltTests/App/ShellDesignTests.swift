import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Net position")
struct UINetPositionTests {
    private func usd(_ minor: Int64) -> Money { Money(minorUnits: minor, currencyCode: "USD") }
    private func eur(_ minor: Int64) -> Money { Money(minorUnits: minor, currencyCode: "EUR") }

    @Test func settledWhenNothingIsOwed() {
        let position = NetPosition(totals: .zero)
        #expect(position.primary == nil)
        #expect(position.others.isEmpty)
    }

    @Test func netsWhatIsOwedAgainstWhatYouOwe() {
        let position = NetPosition(totals: BalanceTotals(owedToYou: [usd(60_000)], youOwe: [usd(8_815)]))
        #expect(position.primary == usd(51_185))
    }

    @Test func owingMoreGivesANegativeFigure() {
        let position = NetPosition(totals: BalanceTotals(owedToYou: [usd(1_000)], youOwe: [usd(2_500)]))
        #expect(position.primary == usd(-1_500))
    }

    @Test func equalAmountsInOneCurrencyAreSquare() {
        let position = NetPosition(totals: BalanceTotals(owedToYou: [usd(1_000)], youOwe: [usd(1_000)]))
        #expect(position.primary == nil)
    }

    @Test func evenIsNotCalledSettledUp() {
        let even = NetPosition(totals: BalanceTotals(owedToYou: [usd(1_000)], youOwe: [usd(1_000)]))
        #expect(even.isEven)
        #expect(even.settledTitle == "You're even")
        let square = NetPosition(totals: .zero)
        #expect(!square.isEven)
        #expect(square.settledTitle == "All settled up")
    }

    @Test func ratesDecideWhichCurrencyLeads() {
        let yen = Money(minorUnits: 5_000, currencyCode: "JPY")
        let totals = (owed: [yen], owe: [usd(4_000)])
        // without rates the bigger number leads; with them, $40 outweighs ¥5,000
        #expect(NetPosition(owedToYou: totals.owed, youOwe: totals.owe).primary == yen)
        let rated = NetPosition(owedToYou: totals.owed, youOwe: totals.owe, unitValues: ["USD": 1, "JPY": 0.0066])
        #expect(rated.primary == usd(-4_000))
        #expect(rated.others == [yen])
    }

    /// With one side in each currency the figures already say it all, so no sentence repeats them.
    @Test func theSentenceIsOnlyForAmountsThatWereNetted() {
        #expect(!NetPosition.netsSomething(owedToYou: [eur(9_000)], youOwe: [usd(500)]))
        #expect(!NetPosition.netsSomething(owedToYou: [usd(500)], youOwe: []))
        #expect(NetPosition.netsSomething(owedToYou: [usd(500)], youOwe: [usd(200)]))
    }

    @Test func theBiggestSwingLeadsAndTheRestFollowByCode() {
        let totals = BalanceTotals(owedToYou: [usd(500), eur(9_000)], youOwe: [Money(minorUnits: 300, currencyCode: "GBP")])
        let position = NetPosition(totals: totals)
        #expect(position.primary == eur(9_000))
        #expect(position.others.map(\.currencyCode) == ["GBP", "USD"])
        #expect(position.others.first?.minorUnits == -300)
    }
}

@Suite("The strip under a balance")
struct BalanceStripTests {
    private let maya = Person(name: "Maya"), priya = Person(name: "Priya"), sam = Person(name: "Sam")
    private func usd(_ minor: Int64) -> Money { Money(minorUnits: minor, currencyCode: "USD") }

    @Test func eachPersonIsAsWideAsWhatIsBetweenYou() {
        let strip = BalanceStrip(
            owedBy: [BalanceParty(person: priya, amounts: [usd(2_500)]), BalanceParty(person: maya, amounts: [usd(5_000)])],
            owedTo: [BalanceParty(person: sam, amounts: [usd(-2_500)])]
        )
        // who owes you comes first, the biggest leading
        #expect(strip.people == [maya.id, priya.id, sam.id])
        #expect(strip.weights == [5_000, 2_500, 2_500])
    }

    @Test func aSmallAmountKeepsASliver() {
        let strip = BalanceStrip(owedBy: [
            BalanceParty(person: maya, amounts: [usd(99_990)]), BalanceParty(person: priya, amounts: [usd(10)])
        ], owedTo: [])
        #expect(strip.weights == [99_990, 100_000 * PaidStrip.sliver])
    }

    @Test func ratesWeighOneCurrencyAgainstAnother() {
        let yen = Money(minorUnits: 5_000, currencyCode: "JPY")
        let parties = [BalanceParty(person: maya, amounts: [yen]), BalanceParty(person: priya, amounts: [usd(4_000)])]
        #expect(BalanceStrip(owedBy: parties, owedTo: [], unitValues: ["USD": 1, "JPY": 0.0066]).people == [priya.id, maya.id])
    }

    @Test func nothingToWeighGivesEveryoneTheSame() {
        let strip = BalanceStrip(owedBy: [BalanceParty(person: maya, amounts: []), BalanceParty(person: sam, amounts: [])], owedTo: [])
        #expect(strip.people == [maya.id, sam.id])
        #expect(strip.weights == nil)
    }
}

@Suite("The big figure on a group")
struct GroupHeroLineTests {
    private func usd(_ minor: Int64) -> Money { Money(minorUnits: minor, currencyCode: "USD") }
    private func eur(_ minor: Int64) -> Money { Money(minorUnits: minor, currencyCode: "EUR") }

    private func main(owed: [Money], owe: [Money]) -> HeroLine? {
        HeroLine.main(of: HeroLine.lines(of: BalanceTotals(owedToYou: owed, youOwe: owe)), currencyCode: "USD")
    }

    @Test func theLargerSideLeadsWhenMoneyGoesBothWays() {
        #expect(main(owed: [usd(6_377)], owe: [usd(15_192)]) == HeroLine(isOwed: false, money: usd(15_192)))
        #expect(main(owed: [usd(15_192)], owe: [usd(6_377)]) == HeroLine(isOwed: true, money: usd(15_192)))
        #expect(main(owed: [usd(500)], owe: [usd(500)]) == HeroLine(isOwed: true, money: usd(500)))
    }

    @Test func theGroupsOwnCurrencyLeadsOverAnother() {
        #expect(main(owed: [eur(90_000)], owe: [usd(100)]) == HeroLine(isOwed: false, money: usd(100)))
        #expect(main(owed: [eur(90_000)], owe: []) == nil)
    }
}

@Suite("Onboarding gate")
struct UIOnboardingGateTests {
    @Test func showsOnFirstLaunch() {
        #expect(OnboardingGate.shouldShow(arguments: [], completed: false))
    }

    @Test func staysAwayOnceCompleted() {
        #expect(!OnboardingGate.shouldShow(arguments: [], completed: true))
    }

    @Test func testRunsSkipIt() {
        #expect(!OnboardingGate.shouldShow(arguments: ["-uitesting"], completed: false))
        #expect(!OnboardingGate.shouldShow(arguments: ["-sampledata"], completed: false))
    }

    @Test func theFlagForcesIt() {
        #expect(OnboardingGate.shouldShow(arguments: ["-onboarding", "-uitesting"], completed: true))
    }
}

@MainActor
@Suite("Shell design")
struct UIShellDesignTests {
    @Test func onlyGroupAndFriendRoutesZoom() {
        let id = UUID()
        #expect(Route.group(id).zoomSourceID == .group(id))
        #expect(Route.friend(id).zoomSourceID == .friend(id))
        #expect(Route.expense(id).zoomSourceID == nil)
        #expect(Route.recurringExpenses(id).zoomSourceID == nil)
        #expect(Route.groupActivity(id).zoomSourceID == nil)
    }

    @Test func onboardingCompletionIsStored() {
        let suite = "splt.tests.onboarding.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suite)!
        #expect(!Preferences(store: store).onboardingCompleted)
        Preferences(store: store).onboardingCompleted = true
        #expect(Preferences(store: store).onboardingCompleted)
        store.removePersistentDomain(forName: suite)
    }

    @Test func routerOpensTheTour() {
        let router = Router()
        #expect(!router.showsOnboarding)
        router.showsOnboarding = true
        #expect(router.showsOnboarding)
    }
}
