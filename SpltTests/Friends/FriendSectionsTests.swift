import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Friend sections")
struct FriendSectionsTests {
    @Test func sortsFriendsByWhoOwesWhom() {
        let sections = FriendSections(summaries: [
            summary("Ana", [usdAmount(500)]),
            summary("Ben", [usdAmount(-700)]),
            summary("Cy"),
            summary("Di", [usdAmount(300), Money(minorUnits: -100, currencyCode: "EUR")])
        ])
        #expect(sections.owesYou.map(\.person.name) == ["Ana"])
        #expect(sections.youOwe.map(\.person.name) == ["Ben"])
        #expect(sections.settled.map(\.person.name) == ["Cy"])
        #expect(sections.mixed.map(\.person.name) == ["Di"])
        #expect(sections.count == 4)
    }

    @Test func keepsTheOrderItWasGiven() {
        let sections = FriendSections(summaries: [summary("Zed", [usdAmount(100)]), summary("Amy", [usdAmount(900)])])
        #expect(sections.owesYou.map(\.person.name) == ["Zed", "Amy"])
    }

    @Test func searchMatchesEveryWordIgnoringCaseAndAccents() {
        let all = [summary("Jose Alvarez"), summary("Maria Gonzalez"), summary("Jo Smith")]
        #expect(FriendSections(summaries: all, query: "jos").settled.map(\.person.name) == ["Jose Alvarez"])
        #expect(FriendSections(summaries: all, query: "jose alv").count == 1)
        #expect(FriendSections(summaries: all, query: "JO").count == 2)
        #expect(FriendSections(summaries: all, query: "zzz").isEmpty)
        #expect(FriendSections(summaries: [summary("José")], query: "jose").count == 1)
    }

    @Test func leavesOutHiddenPeople() {
        let ana = summary("Ana", [usdAmount(500)])
        let ben = summary("Ben")
        let sections = FriendSections(summaries: [ana, ben], leftOut: [ana.id])
        #expect(sections.owesYou.isEmpty)
        #expect(sections.settled.map(\.person.name) == ["Ben"])
    }

    @Test func foldsSettledFriendsOnlyWhileOthersAreShown() {
        let ana = summary("Ana", [usdAmount(500)])
        let ben = summary("Ben")
        #expect(FriendSections(summaries: [ana, ben]).foldsSettled)
        // no one else to show, so the settled friends stay open
        #expect(!FriendSections(summaries: [ben]).foldsSettled)
        #expect(!FriendSections(summaries: [ana]).foldsSettled)
        // a search shows every match
        #expect(!FriendSections(summaries: [ana, ben], query: "a").foldsSettled)
        #expect(FriendSections(summaries: [ana, ben], query: "  ").foldsSettled)
    }

    @Test func titlesSectionsOnlyWhenThereIsMoreThanOne() {
        let ana = summary("Ana", [usdAmount(500)])
        let ben = summary("Ben", [usdAmount(-700)])
        let cy = summary("Cy")
        #expect(!FriendSections(summaries: [ana]).titlesOpen)
        #expect(!FriendSections(summaries: [ana, cy]).titlesOpen)
        #expect(FriendSections(summaries: [ana, ben]).titlesOpen)

        #expect(!FriendSections(summaries: [cy]).titlesSettled)
        #expect(FriendSections(summaries: [ana, cy]).titlesSettled)
    }

    @Test func keepsFriendsSettledThisWeekInView() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let ana = summary("Ana", [usdAmount(500)])
        let ben = summary("Ben", lastShared: now.addingTimeInterval(-2 * 24 * 60 * 60))
        let cy = summary("Cy", lastShared: now.addingTimeInterval(-FriendSections.settledGrace - 60))
        let di = summary("Di")

        let sections = FriendSections(summaries: [ana, ben, cy, di], now: now)
        #expect(sections.justSettled.map(\.person.name) == ["Ben"])
        // nothing known to have moved counts as long ago
        #expect(sections.settled.map(\.person.name) == ["Cy", "Di"])
        #expect(sections.allSettled.map(\.person.name) == ["Ben", "Cy", "Di"])
        #expect(sections.count == 4)
        #expect(sections.foldsSettled)
        #expect(sections.titlesSettled)

        // someone settled this week is enough to fold the rest under
        let quiet = FriendSections(summaries: [ben, cy], now: now)
        #expect(quiet.foldsSettled)
        #expect(!quiet.titlesSettled)
        // with only long settled friends there is nothing to fold them under
        #expect(!FriendSections(summaries: [cy, di], now: now).foldsSettled)
        #expect(FriendSections(summaries: [ben], now: now).settled.isEmpty)
    }

    @Test func readsDirectionFromTheSigns() {
        #expect(FriendSections.direction(of: []) == .settled)
        #expect(FriendSections.direction(of: [usdAmount(1)]) == .owed)
        #expect(FriendSections.direction(of: [usdAmount(-1)]) == .owes)
        #expect(FriendSections.direction(of: [usdAmount(1), Money(minorUnits: -1, currencyCode: "EUR")]) == .mixed)
    }
}
