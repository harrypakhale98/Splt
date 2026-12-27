import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Orbit board")
struct OrbitBoardTests {
    private let me = Person(name: "Jamie Rivera", kind: .me)
    private let sam = Person(name: "Sam Lee")
    private let priya = Person(name: "Priya Nair")
    private let english = GroupsTestCalendar.english

    private func board(
        members: [Person]? = nil, me meID: PersonID? = nil, nets: [PersonID: Int64] = [:], debts: [Debt] = []
    ) -> OrbitBoard {
        OrbitBoard(
            members: members ?? [sam, priya, me],
            me: meID ?? me.id,
            nets: nets.mapValues(usdAmount),
            debts: debts,
            currencyCode: "USD"
        )
    }

    private func debt(_ from: Person, _ to: Person, _ cents: Int64) -> Debt {
        Debt(debtor: from.id, creditor: to.id, amount: usdAmount(cents))
    }

    @Test func youSitFirst() {
        #expect(board().nodes.map(\.name) == ["Jamie Rivera", "Sam Lee", "Priya Nair"])
        #expect(board().nodes.first?.isMe == true)
        #expect(board().nodes.map(\.firstName) == ["Jamie", "Sam", "Priya"])
    }

    @Test func peopleWhoLeftStillGetAPlaceWhenTheyAreInADebt() {
        let ghost = Person(name: "Gone")
        let board = board(debts: [Debt(debtor: ghost.id, creditor: me.id, amount: usdAmount(500))])
        #expect(board.nodes.count == 4)
        #expect(board.name(of: ghost.id) == "Someone")
    }

    @Test func theCenterShowsYourBalance() {
        let owed = board(nets: [me.id: 2000, sam.id: -2000])
        #expect(owed.center(for: .none) == OrbitCenter(kind: .owed, subject: "You", subjectIsMe: true, amount: usdAmount(2000)))
        let owing = board(nets: [me.id: -750])
        #expect(owing.center(for: .none).kind == .owes)
        #expect(owing.center(for: .none).amount == usdAmount(750))
    }

    @Test func theCenterFollowsTheFocus() {
        let board = board(nets: [me.id: 2000, sam.id: -1500, priya.id: -500])
        let center = board.center(for: .person(sam.id))
        #expect(center.kind == .owes)
        #expect(center.subject == "Sam")
        #expect(!center.subjectIsMe)
        #expect(center.amount == usdAmount(1500))
    }

    @Test func aSquareGroupIsSettled() {
        let board = board()
        #expect(board.isSettled)
        #expect(board.center(for: .none).kind == .settled)
        #expect(board.center(for: .none).amount.isZero)
        #expect(board.summary(locale: english) == "All settled up")
    }

    @Test func withoutAProfileTheCenterShowsWhatIsLeftToPay() {
        let board = OrbitBoard(
            members: [sam, priya], me: nil, nets: [:],
            debts: [debt(sam, priya, 1200), debt(priya, sam, 300)], currencyCode: "USD"
        )
        let center = board.center(for: .none)
        #expect(center.kind == .toSettle)
        #expect(center.amount == usdAmount(1500))
    }

    @Test func onlyThePickedCurrencyIsOnTheRing() {
        let yen = Money(minorUnits: 500, currencyCode: "JPY")
        let board = board(debts: [debt(sam, me, 400), Debt(debtor: sam.id, creditor: priya.id, amount: yen)])
        #expect(board.transfers.count == 1)
        #expect(board.transfers.first?.amount == usdAmount(400))
    }

    @Test func sentencesReadFromYourSide() {
        let board = board(debts: [debt(sam, me, 1000), debt(me, priya, 500), debt(sam, priya, 200)])
        let sentences = board.transfers.map { board.sentence(for: $0) }
        #expect(sentences == ["Sam Lee owes you", "You owe Priya Nair", "Sam Lee owes Priya Nair"])
        #expect(board.spoken(board.transfers[0], locale: english) == "Sam Lee owes you $10.00")
    }

    /// The ring draws them like anyone else, so VoiceOver says it, in the words of the Net balances list.
    @Test func someoneWhoLeftIsSaidToHaveLeft() {
        let gone = Person(name: "Gus Hill")
        let board = OrbitBoard(
            members: [sam, priya, me], me: me.id,
            nets: [me.id: usdAmount(500), gone.id: usdAmount(-500)],
            debts: [debt(gone, me, 500)], currencyCode: "USD", extraPeople: [gone.id: gone]
        )
        #expect(board.nodes.map { board.spoken($0, locale: english) } == [
            "You, is owed $5.00", "Sam Lee, settled up", "Priya Nair, settled up", "Gus Hill, left the group, owes $5.00"
        ])
    }

    /// A group can arrive before a member's profile does.
    @Test func aMemberWithoutAProfileHereHasNotLeft() {
        let unknown = Person(name: "Not Here Yet")
        let board = OrbitBoard(
            members: [sam, me], memberIDs: [sam.id, me.id, unknown.id], me: me.id,
            nets: [me.id: usdAmount(500), unknown.id: usdAmount(-500)],
            debts: [debt(unknown, me, 500)], currencyCode: "USD"
        )
        #expect(board.node(unknown.id)?.hasLeft == false)
        #expect(board.name(of: unknown.id) == "Someone")
    }

    @Test func theSummaryCountsPayments() {
        let board = board(debts: [debt(sam, me, 1000), debt(priya, me, 500)])
        #expect(board.summary(locale: english) == "2 payments would settle this group.")
        let one = self.board(debts: [debt(sam, me, 1000)])
        #expect(one.summary(locale: english) == "1 payment would settle this group.")
    }

    @Test func transfersKeepTheirOrderAndIds() {
        let board = board(debts: [debt(sam, me, 1000), debt(priya, me, 500)])
        #expect(board.transfers.map(\.id) == ["\(sam.id)>\(me.id)", "\(priya.id)>\(me.id)"])
        #expect(board.transfers[0].debt == debt(sam, me, 1000))
    }

    /// A group that settles pair by pair: the middle shows the larger side, as the group's hero leads, and what
    /// you are owed when both are the same. An even net with debts left is not settled.
    @Test func aPairwiseGroupCentersOnYourOwnDebts() {
        func pairwise(_ debts: [Debt], nets: [PersonID: Int64] = [:]) -> OrbitBoard {
            OrbitBoard(
                members: [sam, priya, me], me: me.id, nets: nets.mapValues(usdAmount), debts: debts,
                currencyCode: "USD", settlesPairwise: true
            )
        }
        let owed = pairwise([debt(sam, me, 2000), debt(me, priya, 500)], nets: [me.id: 1500])
        #expect(owed.center(for: .none) == OrbitCenter(kind: .owed, subject: "You", subjectIsMe: true, amount: usdAmount(2000)))
        let owesMore = pairwise([debt(sam, me, 500), debt(me, priya, 2000)], nets: [me.id: -1500])
        #expect(owesMore.center(for: .none) == OrbitCenter(kind: .owes, subject: "You", subjectIsMe: true, amount: usdAmount(2000)))
        let hero = HeroLine.main(
            of: HeroLine.lines(of: BalanceTotals(owedToYou: [usdAmount(500)], youOwe: [usdAmount(2000)])), currencyCode: "USD"
        )
        #expect(hero == HeroLine(isOwed: false, money: usdAmount(2000)))
        let even = pairwise([debt(sam, me, 500), debt(me, priya, 500)])
        #expect(even.center(for: .none).kind == .owed)
        #expect(even.center(for: .none).amount == usdAmount(500))
        let owing = pairwise([debt(me, priya, 500)])
        #expect(owing.center(for: .none).kind == .owes)
        #expect(owing.center(for: .person(sam.id)).kind == .settled)
    }
}
