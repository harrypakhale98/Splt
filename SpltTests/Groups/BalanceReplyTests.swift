import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Balance reply format")
struct BalanceReplyFormatTests {
    static let token = "Qm9vdHN0cmFwUmVwbHlDb2Rl"

    static func expense(
        author: Int = 1, payer: Int = 1, participants: [Int] = [0, 1, 2], amount: Int64 = 3000,
        code: String = "USD", digits: Int = 2, title: String = "Taxi", day: String = "2026-11-11"
    ) -> BalanceReply {
        BalanceReply(
            token: token, groupName: "Flat", author: author, names: [0: "Me", 1: "Sam", 2: "Priya"],
            currencyCode: code, digits: digits, amount: amount,
            kind: .expense(title: title, day: day, payer: payer, participants: participants),
            createdAt: Date(timeIntervalSince1970: 1_794_427_200)
        )
    }

    static func payment(from: Int = 1, to: Int = 0, amount: Int64 = 1000) -> BalanceReply {
        BalanceReply(
            token: token, groupName: "Flat", author: from, names: [0: "Me", 1: "Sam"],
            currencyCode: "USD", digits: 2, amount: amount, kind: .payment(from: from, to: to),
            createdAt: Date(timeIntervalSince1970: 1_794_427_200)
        )
    }

    static func picks(author: Int = 1, expense: Int = 0, items: [Int] = [0, 1], amount: Int64 = 3000) -> BalanceReply {
        BalanceReply(
            token: token, groupName: "Flat", author: author, names: [author: "Sam"],
            currencyCode: "USD", digits: 2, amount: amount, kind: .items(expense: expense, items: items),
            createdAt: Date(timeIntervalSince1970: 1_794_427_200)
        )
    }

    @Test func roundTripsThroughAFragment() throws {
        for reply in [Self.expense(), Self.payment(), Self.picks(), Self.picks(amount: -200)] {
            #expect(try BalanceReply(fragment: try reply.fragment()) == reply)
        }
    }

    /// The page writes this file; see website/b/test/decode-fixture.mjs.
    @Test func readsAReplyThePageMade() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "website/b/test/reply-fixture.txt")
        let link = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let marker = "#r."
        let range = try #require(link.range(of: marker))
        let reply = try BalanceReply(fragment: String(link[range.upperBound...]))
        #expect(reply.groupName == "Lisbon trip")
        #expect(reply.author == 1)
        #expect(reply.names == [0: "Maya", 1: "Leo", 2: "Priya"])
        #expect(reply.money == Money(minorUnits: 2400, currencyCode: "EUR"))
        #expect(reply.kind == .expense(title: "Taxi <b>", day: "2026-11-11", payer: 1, participants: [0, 1, 2]))
        #expect(reply.createdAt == Date(timeIntervalSince1970: 1794428100))
        #expect(BalanceSnapshot.isReplyToken(reply.token))
    }

    /// The page writes this file too: Leo's picks on the first receipt of fixture-items.txt.
    @Test func readsPicksThePageMade() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "website/b/test/reply-items-fixture.txt")
        let link = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let range = try #require(link.range(of: "#r."))
        let reply = try BalanceReply(fragment: String(link[range.upperBound...]))
        #expect(reply.author == 1)
        #expect(reply.kind == .items(expense: 0, items: [0, 2]))
        #expect(reply.money == Money(minorUnits: 4800, currencyCode: "EUR"))
    }

    @Test func refusesRepliesThatDontAddUp() throws {
        let bad: [BalanceReply] = [
            Self.expense(participants: []),
            Self.expense(participants: [0, 0]),
            Self.expense(amount: 0),
            Self.expense(amount: -5),
            Self.expense(code: "JPY", digits: 2),
            Self.expense(code: "QQQ"),
            Self.expense(title: "   "),
            Self.expense(day: "2026-02-30"),
            Self.expense(payer: 5_000),
            Self.payment(from: 1, to: 1),
            Self.picks(items: []),
            Self.picks(items: [2, 2]),
            Self.picks(items: [BalanceSnapshot.itemLimit]),
            Self.picks(expense: BalanceSnapshot.expenseLimit)
        ]
        for reply in bad {
            let fragment = try reply.fragment()
            #expect(throws: BalanceReply.FormatError.self) { try BalanceReply(fragment: fragment) }
        }
    }

    @Test func refusesBrokenAndFutureLinks() throws {
        #expect(throws: BalanceReply.FormatError.unreadable) { try BalanceReply(fragment: "not a link") }
        #expect(throws: BalanceReply.FormatError.tooLong) {
            try BalanceReply(fragment: String(repeating: "A", count: BalanceReply.maxFragmentLength + 1))
        }
        let text = String(decoding: try JSONEncoder().encode(Self.payment()), as: UTF8.self)
            .replacingOccurrences(of: "\"v\":1", with: "\"v\":2")
        let future = BalanceLink.base64URL(try BalanceLink.deflate(Data(text.utf8)))
        #expect(throws: BalanceReply.FormatError.unsupportedVersion(2)) { try BalanceReply(fragment: future) }
    }

    @Test func flattensNamesAndTitles() throws {
        var reply = Self.expense(title: "Taxi\nto the\u{0}airport")
        reply.names[1] = "Sam\nSmith"
        let back = try BalanceReply(fragment: try reply.fragment())
        #expect(back.kind == .expense(title: "Taxi to the airport", day: "2026-11-11", payer: 1, participants: [0, 1, 2]))
        #expect(back.names[1] == "Sam Smith")
    }

    @Test func readsTheDayAtNoonInTheGivenCalendar() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
        let date = try #require(Self.expense(day: "2026-11-11").date(calendar: calendar))
        let parts = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        #expect(parts == DateComponents(year: 2026, month: 11, day: 11, hour: 12))
        #expect(Self.payment().date(calendar: calendar) == nil)
    }

    @Test func readsTheDayAsGregorianOnAPhoneWithAnotherCalendar() throws {
        for identifier in [Calendar.Identifier.buddhist, .japanese] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = try #require(TimeZone(identifier: "Asia/Bangkok"))
            let date = try #require(Self.expense(day: "2026-11-11").date(calendar: calendar))
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = calendar.timeZone
            #expect(gregorian.dateComponents([.year, .month, .day, .hour], from: date) == DateComponents(year: 2026, month: 11, day: 11, hour: 12))
        }
    }

    @Test func namesEachReplyTheSameWayEveryTime() throws {
        let fragment = try Self.expense().fragment()
        #expect(BalanceReply.id(ofFragment: fragment) == BalanceReply.id(ofFragment: fragment))
        #expect(BalanceReply.id(ofFragment: fragment) != BalanceReply.id(ofFragment: try Self.payment().fragment()))
        #expect(BalanceReply.id(ofFragment: fragment).count == 32)
    }
}

@Suite("Balance link reply code")
struct BalanceLinkReplyCodeTests {
    @Test func aSnapshotCarriesItsReplyCode() throws {
        let me = Person(name: "Maya", kind: .me)
        let leo = Person(name: "Leo")
        let group = SplitGroup(name: "Flat", currencyCode: "EUR", memberIDs: [me.id, leo.id])
        let snapshot = BalanceSnapshot(
            group: group, me: me.id, people: [me.id: me, leo.id: leo], expenses: [], balances: nil,
            includesExpenses: false, now: Date(timeIntervalSince1970: 1_794_336_000), replyToken: BalanceReplyFormatTests.token
        )
        let decoded = try BalanceLink.snapshot(fromFragment: try BalanceLink.fragment(for: snapshot))
        #expect(decoded.replyToken == BalanceReplyFormatTests.token)
        #expect(decoded == snapshot)

        var crafted = snapshot
        crafted.replyToken = "too short"
        let fragment = try BalanceLink.fragment(for: crafted)
        #expect(throws: BalanceSnapshot.FormatError.invalid("reply")) {
            try BalanceLink.snapshot(fromFragment: fragment)
        }
    }

    @Test func madeCodesAreLongAndDifferent() {
        let codes = (0..<50).map { _ in BalanceReplyStore.makeToken() }
        #expect(Set(codes).count == 50)
        #expect(codes.allSatisfy(BalanceSnapshot.isReplyToken))
        #expect(!BalanceSnapshot.isReplyToken("abc"))
        #expect(!BalanceSnapshot.isReplyToken("ünïcödé-ünïcödé-ünïcödé"))
    }

    /// The order the store keeps has to number people exactly as the link does.
    @Test func memberOrderMatchesTheLinksNumbers() {
        let maya = Person(name: "Maya", kind: .me)
        let leo = Person(name: "Leo")
        let gone = Person(name: "Zoë")
        let group = SplitGroup(name: "Flat", currencyCode: "EUR", memberIDs: [maya.id, leo.id])
        let expenses = [
            Expense(
                groupID: group.id, title: "Old dinner", total: Money(minorUnits: 900, currencyCode: "EUR"),
                date: Date(timeIntervalSince1970: 1_794_000_000), paidBy: gone.id,
                split: .equal(participants: [maya.id, gone.id, leo.id])
            )
        ]
        let people = [maya.id: maya, leo.id: leo, gone.id: gone]
        let order = BalanceSnapshot.memberOrder(group: group, expenses: expenses, balances: nil)
        let withExpenses = BalanceSnapshot(
            group: group, me: maya.id, people: people, expenses: expenses, balances: nil,
            includesExpenses: true, now: Date()
        )
        let without = BalanceSnapshot(
            group: group, me: maya.id, people: people, expenses: expenses, balances: nil,
            includesExpenses: false, now: Date()
        )
        #expect(order.map { people[$0]?.name } == withExpenses.members.map(\.name))
        #expect(Array(order.prefix(without.members.count)).map { people[$0]?.name } == without.members.map(\.name))
    }
}

@Suite("Balance reply store")
struct BalanceReplyStoreTests {
    private func store(now: Date = Date(timeIntervalSince1970: 1_794_336_000)) -> (BalanceReplyStore, UserDefaults) {
        let defaults = UserDefaults(suiteName: "splt.tests.replies.\(UUID().uuidString)")!
        return (BalanceReplyStore(defaults: defaults, now: { now }), defaults)
    }

    @Test func keepsOneCodePerGroupAndOrder() {
        let (store, _) = store()
        let group = GroupID()
        let people = [PersonID(), PersonID()]
        let first = store.token(for: group, people: people)
        #expect(store.token(for: group, people: people) == first)
        #expect(store.token(for: group, people: people.reversed()) != first)
        #expect(store.token(for: GroupID(), people: people) != first)
        #expect(store.entry(for: first)?.people == people.map(\.rawValue))
    }

    @Test func forgetsOldLinks() {
        let start = Date(timeIntervalSince1970: 1_794_336_000)
        let (early, defaults) = store(now: start)
        let token = early.token(for: GroupID(), people: [PersonID()])
        let later = BalanceReplyStore(defaults: defaults, now: { start.addingTimeInterval(BalanceReplyStore.lifetime + 60) })
        #expect(early.entry(for: token) != nil)
        #expect(later.entry(for: token) == nil)
    }

    @Test func remembersWhatWasAdded() {
        let (store, _) = store()
        let token = store.token(for: GroupID(), people: [PersonID()])
        #expect(!store.wasAdded("abc", token: token))
        store.markAdded("abc", token: token)
        store.markAdded("abc", token: token)
        #expect(store.wasAdded("abc", token: token))
        #expect(store.entry(for: token)?.added == ["abc"])
        store.markAdded("abc", token: "unknown")
        #expect(!store.wasAdded("abc", token: "unknown"))
    }

    @Test func aClosedCodeIsRememberedAndNeverHandedOutAgain() {
        let (store, _) = store()
        let group = GroupID(), other = GroupID()
        let people = [PersonID(), PersonID()]
        let token = store.token(for: group, people: people)
        let elsewhere = store.token(for: other, people: people)
        #expect(store.entry(for: token)?.isAccepted(afterRemoval: nil) == true)

        store.close(group)
        #expect(store.entry(for: token)?.isAccepted(afterRemoval: nil) == false)
        #expect(store.entry(for: elsewhere)?.isAccepted(afterRemoval: nil) == true)
        // the same link made again gets a code of its own, which works
        let again = store.token(for: group, people: people)
        #expect(again != token)
        #expect(store.entry(for: again)?.isAccepted(afterRemoval: nil) == true)
        #expect(store.entry(for: token)?.isAccepted(afterRemoval: nil) == false)
    }

    @Test func aCodeFromBeforeSomeoneWasRemovedIsNotAcceptedOrHandedOutAgain() {
        let start = Date(timeIntervalSince1970: 1_794_336_000)
        let (store, defaults) = store(now: start)
        let group = GroupID()
        let people = [PersonID(), PersonID()]
        let token = store.token(for: group, people: people)
        // the phone that removed them has a clock ten minutes ahead
        let removal = start.addingTimeInterval(600)
        #expect(store.entry(for: token)?.isAccepted(afterRemoval: removal) == false)

        let soon = BalanceReplyStore(defaults: defaults, now: { start.addingTimeInterval(60) })
        let again = soon.token(for: group, people: people, afterRemoval: removal)
        #expect(again != token)
        #expect(soon.entry(for: again)?.isAccepted(afterRemoval: removal) == true)
        #expect(soon.token(for: group, people: people, afterRemoval: removal) == again)
        #expect(soon.entry(for: token)?.isAccepted(afterRemoval: removal) == false)
    }

    @Test func sharingTheSameLinkAgainDoesNotCarryItsCodePastARemoval() {
        let start = Date(timeIntervalSince1970: 1_794_336_000)
        let (store, defaults) = store(now: start)
        let group = GroupID()
        let people = [PersonID(), PersonID()]
        let token = store.token(for: group, people: people)

        // shared again before this phone has heard that someone was removed
        let later = BalanceReplyStore(defaults: defaults, now: { start.addingTimeInterval(900) })
        #expect(later.token(for: group, people: people) == token)
        #expect(later.entry(for: token)?.isAccepted(afterRemoval: start.addingTimeInterval(600)) == false)
    }

    @Test func codesFromAnEarlierVersionAreStillAccepted() throws {
        let (store, defaults) = store()
        let token = store.token(for: GroupID(), people: [PersonID()])
        // as an earlier version wrote it, with nothing about being closed
        let data = try #require(defaults.data(forKey: "balanceLink.replies"))
        #expect(!String(decoding: data, as: UTF8.self).contains("isClosed"))
        #expect(store.entry(for: token)?.isAccepted(afterRemoval: nil) == true)
    }

    @Test func keepsTheListShort() {
        let (store, _) = store()
        let group = GroupID()
        let first = store.token(for: group, people: [PersonID()])
        for _ in 0..<BalanceReplyStore.maxEntries { store.token(for: group, people: [PersonID()]) }
        #expect(store.entry(for: first) == nil)
    }
}

@MainActor
@Suite("Reviewing a balance reply")
struct ReplyReviewModelTests {
    private func setUp() throws -> (Fixture, BalanceReplyStore, String) {
        let fixture = try Fixture()
        let defaults = UserDefaults(suiteName: "splt.tests.review.\(UUID().uuidString)")!
        let store = BalanceReplyStore(defaults: defaults, now: { fixture.clock.start })
        let token = store.token(for: fixture.group.id, people: [fixture.me.id, fixture.sam.id, fixture.priya.id])
        return (fixture, store, token)
    }

    private func fragment(_ reply: BalanceReply, token: String) throws -> String {
        var reply = reply
        reply.token = token
        return try reply.fragment()
    }

    @Test func addsAnExpenseOnlyAfterReview() throws {
        let (fixture, store, token) = try setUp()
        let packed = try fragment(BalanceReplyFormatTests.expense(), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store, now: fixture.clock.start)

        guard case .ready(let proposal) = model.state else {
            Issue.record("expected a proposal, got \(model.state)")
            return
        }
        #expect(proposal.author.id == fixture.sam.id)
        #expect(proposal.me == fixture.me.id)
        #expect(proposal.name(of: fixture.me) == "You")
        if case .expense(_, _, let shares) = proposal.item {
            // in the group's order, each with their part
            #expect(shares.map(\.person.id) == [fixture.me.id, fixture.sam.id, fixture.priya.id])
            #expect(shares.map(\.amount) == [usdAmount(1000), usdAmount(1000), usdAmount(1000)])
        } else {
            Issue.record("expected an expense")
        }
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).isEmpty)

        #expect(model.add() == fixture.group.id)
        let stored = try #require(try fixture.services.expenses.expenses(in: fixture.group.id).first)
        #expect(stored.title == "Taxi")
        #expect(stored.payers == [fixture.sam.id: usdAmount(3000)])
        #expect(stored.split.participants == fixture.everyone)
        // anyone with the link can write a reply in Sam's name, so the note doesn't say Sam sent it
        #expect(stored.note == "Added from a link. It says Sam sent it, which Splt can't check.")
        #expect(Calendar.current.dateComponents([.year, .month, .day], from: stored.date)
            == DateComponents(year: 2026, month: 11, day: 11))
        #expect(try fixture.services.people.friendBalance(with: fixture.sam.id).total == [usdAmount(-1000)])
    }

    @Test func addsTheSameReplyOnlyOnce() throws {
        let (fixture, store, token) = try setUp()
        let packed = try fragment(BalanceReplyFormatTests.expense(), token: token)
        _ = ReplyReviewModel(fragment: packed, services: fixture.services, store: store).add()
        let again = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)
        #expect(again.state == .alreadyAdded(groupName: "Flat", group: fixture.group.id))
        #expect(again.add() == nil)
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).count == 1)
    }

    @Test func recordsAPayment() throws {
        let (fixture, store, token) = try setUp()
        let packed = try fragment(BalanceReplyFormatTests.payment(from: 1, to: 0), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store, now: fixture.clock.start)
        #expect(model.add() == fixture.group.id)
        let payment = try #require(try fixture.services.payments.payments(in: fixture.group.id).first)
        #expect(payment.payer == fixture.sam.id)
        #expect(payment.receiver == fixture.me.id)
        #expect(payment.amount == usdAmount(1000))
        #expect(payment.date <= fixture.clock.start)
    }

    @Test func goesByTheLinksOwnNumbersNotNames() throws {
        let (fixture, store, _) = try setUp()
        // the same group shared in another order: 0 is now Priya
        let token = store.token(for: fixture.group.id, people: [fixture.priya.id, fixture.sam.id, fixture.me.id])
        let packed = try fragment(BalanceReplyFormatTests.expense(author: 0, payer: 0, participants: [0, 2]), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)
        guard case .ready(let proposal) = model.state, case .expense(let expense, let payer, let shares) = proposal.item else {
            Issue.record("expected an expense, got \(model.state)")
            return
        }
        #expect(payer.id == fixture.priya.id)
        #expect(expense.split.participants == [fixture.priya.id, fixture.me.id])
        #expect(shares.map(\.person.id) == [fixture.me.id, fixture.priya.id])
    }

    @Test func refusesAReplyFromAnotherPhone() throws {
        let (fixture, store, _) = try setUp()
        let packed = try fragment(BalanceReplyFormatTests.expense(), token: BalanceReplyStore.makeToken())
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)
        #expect(model.state == .problem(.otherPhone(groupName: "Flat", sender: "Sam")))
        #expect(model.add() == nil)
        // a reply that names nobody says nothing about who sent it
        var unnamed = BalanceReplyFormatTests.expense()
        unnamed.names = [:]
        let other = ReplyReviewModel(
            fragment: try fragment(unnamed, token: BalanceReplyStore.makeToken()), services: fixture.services, store: store
        )
        #expect(other.state == .problem(.otherPhone(groupName: "Flat", sender: nil)))
    }

    @Test func aSendersNameIsOneLineThatTurnsNothingAround() throws {
        let (fixture, store, _) = try setUp()
        var reply = BalanceReplyFormatTests.expense()
        reply.names[1] = "Sam\u{202E}\n\u{7}Rivera"
        reply.groupName = "Flat\u{2028}\u{2067}"
        let model = ReplyReviewModel(
            fragment: try fragment(reply, token: BalanceReplyStore.makeToken()), services: fixture.services, store: store
        )
        #expect(model.state == .problem(.otherPhone(groupName: "Flat", sender: "Sam Rivera")))
    }

    @Test func refusesSomeoneTheLinkNeverNumbered() throws {
        let (fixture, store, token) = try setUp()
        let packed = try fragment(BalanceReplyFormatTests.expense(participants: [0, 7]), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)
        #expect(model.state == .problem(.unknownPerson))
    }

    /// Priya leaves on her own phone: she is off the list, and the row that says so is in her name.
    private func priyaLeaves(_ fixture: Fixture) throws {
        let context = fixture.services.environment.context
        let group = try #require(try GroupRecord.find(recordName: fixture.group.id.description, in: context))
        group.memberIDs.removeAll { $0 == fixture.priya.id.rawValue }
        context.insert(ActivityRecord(ActivityEntry(
            groupID: fixture.group.id, actorID: fixture.priya.id, event: .memberRemoved(fixture.priya.id),
            createdAt: fixture.clock.now()
        )))
        try fixture.services.environment.save()
    }

    @Test func refusesSomeoneWhoLeft() throws {
        let (fixture, store, token) = try setUp()
        try priyaLeaves(fixture)
        let packed = try fragment(BalanceReplyFormatTests.expense(), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)
        #expect(model.state == .problem(.personLeft(name: "Priya", groupName: "Flat")))
        // the link still works for everyone else
        let without = try fragment(BalanceReplyFormatTests.expense(participants: [0, 1]), token: token)
        let other = ReplyReviewModel(fragment: without, services: fixture.services, store: store)
        #expect(other.add() == fixture.group.id)
    }

    // MARK: A link that has ended

    @Test func refusesAReplyToALinkFromBeforeTheGroupsLinkWasClosed() throws {
        let (fixture, store, token) = try setUp()
        let packed = try fragment(BalanceReplyFormatTests.expense(), token: token)
        let added = try fragment(BalanceReplyFormatTests.payment(from: 1, to: 0), token: token)
        #expect(ReplyReviewModel(fragment: added, services: fixture.services, store: store).add() == fixture.group.id)
        let open = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)

        store.close(fixture.group.id)

        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)
        #expect(model.state == .problem(.linkEnded(groupName: "Flat")))
        #expect(model.add() == nil)
        // one that was on the screen when it closed is not added either
        #expect(open.add() == nil)
        #expect(open.state == .problem(.linkEnded(groupName: "Flat")))
        #expect(try fixture.services.expenses.expenses(in: fixture.group.id).isEmpty)
        // what was added before still says so
        #expect(ReplyReviewModel(fragment: added, services: fixture.services, store: store).state
            == .alreadyAdded(groupName: "Flat", group: fixture.group.id))
    }

    @Test func refusesAReplyToALinkFromBeforeSomeoneWasRemoved() throws {
        let (fixture, store, token) = try setUp()
        try fixture.services.groups.removeMember(fixture.priya.id, from: fixture.group.id)
        // it doesn't even name Priya, who may be the one who still has the link
        let packed = try fragment(BalanceReplyFormatTests.expense(participants: [0, 1]), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)
        #expect(model.state == .problem(.linkEnded(groupName: "Flat")))

        // a link made since works, for the same people in the same order
        let later = store.token(
            for: fixture.group.id, people: [fixture.me.id, fixture.sam.id, fixture.priya.id],
            afterRemoval: fixture.services.lastRemoval(in: fixture.group.id)
        )
        #expect(later != token)
        let again = try fragment(BalanceReplyFormatTests.expense(participants: [0, 1]), token: later)
        #expect(ReplyReviewModel(fragment: again, services: fixture.services, store: store).add() == fixture.group.id)
    }

    @Test func saysWhenALinkIsBroken() throws {
        let (fixture, store, _) = try setUp()
        let model = ReplyReviewModel(fragment: "AAAA", services: fixture.services, store: store)
        #expect(model.state == .problem(.unreadable))
    }

    // MARK: Item picks

    /// A receipt I added, or `creator` did: the salad is mine, the pizza Sam's and mine, the wine Priya's.
    private func receipt(_ fixture: Fixture, by creator: Person? = nil) throws -> Expense {
        let items = [
            SplitItem(name: "Salad", amount: usdAmount(1000), assignees: [fixture.me.id]),
            SplitItem(name: "Pizza", amount: usdAmount(2000), assignees: [fixture.me.id, fixture.sam.id]),
            SplitItem(name: "Wine", amount: usdAmount(500), assignees: [fixture.priya.id])
        ]
        let expense = Expense(
            groupID: fixture.group.id, title: "Dinner", total: usdAmount(3500), date: fixture.clock.start,
            paidBy: fixture.me.id, split: .itemized(ItemizedSplit(items: items))
        )
        if let creator {
            // as it arrives from the phone of the person who added it
            try SwiftDataExpenseRepository(fixture.services.environment).insertBatch([expense], createdBy: creator.id)
            try fixture.services.environment.save()
        } else {
            try fixture.services.expenses.add(expense)
        }
        return expense
    }

    private func assignees(of expense: Expense, in fixture: Fixture) throws -> [Set<PersonID>] {
        let stored = try #require(try fixture.services.expenses.expense(id: expense.id))
        guard case .itemized(let split) = stored.split else { return [] }
        return split.items.map(\.assignees)
    }

    /// Sam as a friend without the app, who picks on a balance link. Anyone on Splt picks in the app.
    private func makeSamAPlaceholder(_ fixture: Fixture) throws {
        var sam = fixture.sam
        sam.kind = .placeholder
        try fixture.services.people.update(sam)
    }

    private func pickSetUp(addedByPriya: Bool = false) throws -> (Fixture, BalanceReplyStore, String, Expense) {
        let fixture = try Fixture()
        try makeSamAPlaceholder(fixture)
        let expense = try receipt(fixture, by: addedByPriya ? fixture.priya : nil)
        let defaults = UserDefaults(suiteName: "splt.tests.picks.\(UUID().uuidString)")!
        let store = BalanceReplyStore(defaults: defaults, now: { fixture.clock.start })
        let token = store.token(
            for: fixture.group.id, people: [fixture.me.id, fixture.sam.id, fixture.priya.id],
            listed: BalanceSnapshot.listedExpenses([expense])
        )
        return (fixture, store, token, expense)
    }

    @Test func savesPicksTheWayTheAppDoes() throws {
        let (fixture, store, token, expense) = try pickSetUp()
        // Sam had the salad and the pizza
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 1, items: [0, 1]), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store, now: fixture.clock.start)
        guard case .ready(let proposal) = model.state, case .picks(_, let picker, let items, let creator) = proposal.item else {
            Issue.record("expected picks, got \(model.state)")
            return
        }
        #expect(picker.id == fixture.sam.id)
        #expect(items.map(\.name) == ["Salad", "Pizza"])
        #expect(creator == nil)
        #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)

        #expect(model.add() == fixture.group.id)
        let claim = try #require(try fixture.services.claims.claims(on: expense.id).first)
        #expect(claim.personID == fixture.sam.id)
        // I added the expense, so the picks fold into the split here, as in the app
        let stored = try #require(try fixture.services.expenses.expense(id: expense.id))
        guard case .itemized(let split) = stored.split else {
            Issue.record("expected a split by item")
            return
        }
        #expect(split.items[0].assignees == [fixture.me.id, fixture.sam.id])
        #expect(split.items[1].assignees == [fixture.me.id, fixture.sam.id])
        #expect(split.items[2].assignees == [fixture.priya.id])
    }

    @Test func refusesPicksOnAReceiptThatChanged() throws {
        let (fixture, store, token, expense) = try pickSetUp()
        var edited = expense
        edited.split = .itemized(ItemizedSplit(items: [
            SplitItem(name: "Everything", amount: usdAmount(3500), assignees: fixture.everyone)
        ]))
        try fixture.services.expenses.update(edited)
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 1, items: [0]), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)
        #expect(model.state == .problem(.receiptChanged(groupName: "Flat")))
    }

    @Test func refusesPicksFromSomeoneNotInTheExpense() throws {
        let fixture = try Fixture()
        try makeSamAPlaceholder(fixture)
        let expense = Expense(
            groupID: fixture.group.id, title: "Dinner", total: usdAmount(1000), date: fixture.clock.start,
            paidBy: fixture.me.id,
            split: .itemized(ItemizedSplit(items: [SplitItem(name: "Soup", amount: usdAmount(1000), assignees: [fixture.me.id])]))
        )
        try fixture.services.expenses.add(expense)
        let store = BalanceReplyStore(defaults: UserDefaults(suiteName: "splt.tests.picks.\(UUID().uuidString)")!)
        let token = store.token(
            for: fixture.group.id, people: [fixture.me.id, fixture.sam.id], listed: BalanceSnapshot.listedExpenses([expense])
        )
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 1, items: [0]), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)
        #expect(model.state == .problem(.notInExpense(name: "Sam")))
    }

    @Test func refusesPicksSentAsYou() throws {
        let (fixture, store, token, _) = try pickSetUp()
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 0, items: [0]), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)
        #expect(model.state == .problem(.picksInApp(name: fixture.me.name, isYou: true)))
        #expect(model.add() == nil)
    }

    @Test func takesPicksFromAFriendWhoHasntJoinedWithICloud() throws {
        let (fixture, store, token, expense) = try pickSetUp()
        // Sam added you from an invite but hasn't joined this group, so can't pick in the app
        var sam = try #require(try fixture.services.people.person(id: fixture.sam.id))
        sam.kind = .friend
        try fixture.services.people.update(sam)
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 1, items: [0]), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store, now: fixture.clock.start)
        guard case .ready = model.state else {
            Issue.record("Expected picks to review, got \(model.state)")
            return
        }
        #expect(model.add() == fixture.group.id)
        // Sam is on Splt, so a claim saved here in Sam's name would be refused by every other phone.
        // I added the expense, so the picks go straight into its split, which every phone takes.
        #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)
        #expect(try assignees(of: expense, in: fixture) == [[fixture.me.id, fixture.sam.id], [fixture.me.id, fixture.sam.id], [fixture.priya.id]])
    }

    @Test func takesPicksFromSomeoneOnSpltWhoHasNotJoinedThisGroup() throws {
        let (fixture, store, token, expense) = try pickSetUp()
        // Sam uses Splt, but has not accepted this group's share, so can't open it in the app
        var sam = fixture.sam
        sam.kind = .friend
        sam.claimedByCloudUserID = "_cloudUserSam"
        try fixture.services.people.update(sam)
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 1, items: [0]), token: token)
        // only a phone that knows Sam has not joined: the group is yours, and the share does not have Sam
        let states: [GroupShareState] = [
            .notShared,
            .shared(accepted: AcceptedParticipants(["_me"]), isOwner: true),
        ]
        for state in states {
            fixture.services.memberStatus.publish([fixture.group.id: state], unlisted: .unknown)
            let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store, now: fixture.clock.start)
            guard case .ready = model.state else {
                Issue.record("Expected picks to review with \(state), got \(model.state)")
                continue
            }
        }
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store, now: fixture.clock.start)
        #expect(model.add() == fixture.group.id)
        // no claim in Sam's name, which other phones would refuse: the split I own carries the picks
        #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)
        #expect(try assignees(of: expense, in: fixture) == [[fixture.me.id, fixture.sam.id], [fixture.me.id, fixture.sam.id], [fixture.priya.id]])
        #expect(model.state == .alreadyAdded(groupName: "Flat", group: fixture.group.id))
    }

    /// Where this phone cannot tell who has the group, someone on iCloud may well have it, and picks
    /// there as themselves. A reply in their name could be made up by anyone who has the link, so it is
    /// turned down as it was before phones could tell who had joined, on an expense you added too.
    @Test(arguments: [PersonKind.friend, .placeholder])
    func refusesPicksSentAsSomeoneOnICloudWhenThisPhoneCannotTellWhoJoined(kind: PersonKind) throws {
        let (fixture, store, token, expense) = try pickSetUp()
        var sam = fixture.sam
        sam.kind = kind
        sam.claimedByCloudUserID = "_cloudUserSam"
        try fixture.services.people.update(sam)
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 1, items: [0]), token: token)
        let before = try assignees(of: expense, in: fixture)
        let changes = try fixture.services.makeChangeTracker().pendingChanges().count
        let states: [GroupShareState?] = [
            // nothing published, as with iCloud off or before the share was read
            nil,
            .unknown,
            // a group you joined: its owner's phone knows, yours may not see everyone
            .shared(accepted: AcceptedParticipants(["_owner", "_me"]), isOwner: false),
        ]
        for state in states {
            if let state {
                fixture.services.memberStatus.publish([fixture.group.id: state], unlisted: .unknown)
            } else {
                fixture.services.memberStatus.clear()
            }
            let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store, now: fixture.clock.start)
            #expect(model.state == .problem(.picksInApp(name: "Sam", isYou: false)))
            #expect(model.add() == nil)
            #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)
            #expect(try assignees(of: expense, in: fixture) == before)
            #expect(try fixture.services.makeChangeTracker().pendingChanges().count == changes)
        }
        #expect(!store.wasAdded(BalanceReply.id(ofFragment: packed), token: token))
    }

    /// A friend whose id was made from their iCloud user, though their record here names none, such as
    /// one added from their invite. Their id says they are on iCloud whatever the record says, so where
    /// this phone cannot tell who joined, picks in their name are turned down like anyone's on iCloud.
    @Test func refusesPicksSentAsSomeoneWithAnICloudIDWhenThisPhoneCannotTellWhoJoined() throws {
        let (fixture, store, _, expense) = try pickSetUp()
        let dev = Person(id: CloudIdentity.personID(forUserRecordName: "_dev"), name: "Dev", kind: .friend)
        try fixture.services.people.add(dev)
        try fixture.services.groups.addMember(dev.id, to: fixture.group.id)
        let token = store.token(
            for: fixture.group.id, people: [fixture.me.id, dev.id], listed: BalanceSnapshot.listedExpenses([expense])
        )
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 1, items: [0]), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store, now: fixture.clock.start)
        #expect(model.state == .problem(.picksInApp(name: "Dev", isYou: false)))
        #expect(model.add() == nil)
        #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)

        // on the owner's phone, which knows Dev has not joined, the same reply is not turned down for that
        fixture.services.memberStatus.publish([fixture.group.id: .notShared], unlisted: .unknown)
        let owned = ReplyReviewModel(fragment: packed, services: fixture.services, store: store, now: fixture.clock.start)
        #expect(owned.state != .problem(.picksInApp(name: "Dev", isYou: false)))
    }

    // MARK: Reading the share again

    /// The share as a read from iCloud finds it, for the review to ask.
    private struct ShareReader: GroupSharing {
        var onRead: @MainActor @Sendable (GroupID) -> Void = { _ in }
        func inviteURL(for groupID: GroupID, groupName: String) async throws -> URL { throw CancellationError() }
        func isInviteOnly(groupID: GroupID) async throws -> Bool { false }
        func leave(groupID: GroupID) async throws {}
        func isSharedByMe(groupID: GroupID) async -> Bool {
            await onRead(groupID)
            return true
        }
        func groupsSharedWithMe() async -> Set<GroupID> { [] }
        func groupsSharedByMe() async -> Set<GroupID> { [] }
    }

    private func owned(_ accepted: Set<String>) -> GroupShareState {
        .shared(accepted: AcceptedParticipants(accepted), isOwner: true)
    }

    /// Sam on Splt, whom this phone last saw as not having joined, with picks waiting to be checked.
    private func picksResting() throws -> (fixture: Fixture, model: ReplyReviewModel, expense: Expense) {
        let (fixture, store, token, expense) = try pickSetUp()
        var sam = fixture.sam
        sam.kind = .friend
        sam.claimedByCloudUserID = "_cloudUserSam"
        try fixture.services.people.update(sam)
        fixture.services.memberStatus.publish([fixture.group.id: owned(["_me"])], unlisted: .unknown)
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 1, items: [0]), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store, now: fixture.clock.start)
        guard case .ready = model.state else {
            Issue.record("Expected picks to review, got \(model.state)")
            throw CancellationError()
        }
        return (fixture, model, expense)
    }

    /// What this phone knows of who joined is from the last time it read the share. Sam may have joined
    /// since, and then picks in the app, so the review reads the share again before the picks are added.
    @Test func picksForSomeoneWhoJoinedSinceThisPhoneLastLookedAreTurnedDown() async throws {
        let (fixture, model, expense) = try picksResting()
        let group = fixture.group.id
        let status = fixture.services.memberStatus
        let before = try assignees(of: expense, in: fixture)
        #expect(model.groupToReadAgain == group)

        let joined = owned(["_me", "_cloudUserSam"])
        let reads = Recorder<GroupID>()
        await model.readShareAgain(using: ShareReader { id in
            reads.append(id)
            status.publish([group: joined], unlisted: .unknown)
        })

        #expect(reads.values == [group])
        #expect(model.state == .problem(.picksInApp(name: "Sam", isYou: false)))
        #expect(model.groupToReadAgain == nil)
        #expect(model.add() == nil)
        #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)
        #expect(try assignees(of: expense, in: fixture) == before)
    }

    /// Offline, or when iCloud does not answer, the read finds nothing new. The review stays as it was,
    /// for you to check and add.
    @Test func aReadThatFindsNothingNewLeavesTheReviewAsItWas() async throws {
        let (fixture, model, expense) = try picksResting()
        let reads = Recorder<GroupID>()
        await model.readShareAgain(using: ShareReader { reads.append($0) })
        #expect(reads.values == [fixture.group.id])
        guard case .ready = model.state else {
            Issue.record("Expected the picks to still be there, got \(model.state)")
            return
        }
        // and without iCloud at all
        await model.readShareAgain(using: LocalGroupSharing())
        #expect(model.add() == fixture.group.id)
        #expect(try assignees(of: expense, in: fixture)[0] == [fixture.me.id, fixture.sam.id])
    }

    /// Saving looks at who has joined once more, so tapping Add before the read is back is safe either way.
    @Test func addingWhileTheShareIsBeingReadKeepsWhatWasAdded() async throws {
        let (fixture, model, expense) = try picksResting()
        let group = fixture.group.id
        let status = fixture.services.memberStatus
        let joined = owned(["_me", "_cloudUserSam"])
        // Add is tapped first, then the read comes back saying Sam joined
        await model.readShareAgain(using: ShareReader { _ in
            #expect(model.add() == group)
            status.publish([group: joined], unlisted: .unknown)
        })
        #expect(model.state == .alreadyAdded(groupName: "Flat", group: group))
        #expect(try assignees(of: expense, in: fixture)[0] == [fixture.me.id, fixture.sam.id])

        // the other way round: the read comes back first, and Add is turned down at the save
        let (other, late, receipt) = try picksResting()
        let before = try assignees(of: receipt, in: other)
        other.services.memberStatus.publish([other.group.id: joined], unlisted: .unknown)
        #expect(late.add() == nil)
        #expect(late.errorMessage != nil)
        #expect(try assignees(of: receipt, in: other) == before)
    }

    /// Only picks that rest on "has not joined" need the share read again.
    @Test func theShareIsNotReadAgainForAnythingElse() async throws {
        let reads = Recorder<GroupID>()
        let reader = ShareReader { reads.append($0) }
        // a friend without the app
        let (fixture, store, token, _) = try pickSetUp()
        fixture.services.memberStatus.publish([fixture.group.id: owned(["_me"])], unlisted: .unknown)
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 1, items: [0]), token: token)
        let byName = ReplyReviewModel(fragment: packed, services: fixture.services, store: store, now: fixture.clock.start)
        #expect(byName.groupToReadAgain == nil)
        await byName.readShareAgain(using: reader)
        // an expense someone sent back
        let (flat, replies, code) = try setUp()
        flat.services.memberStatus.publish([flat.group.id: owned(["_me"])], unlisted: .unknown)
        let expense = ReplyReviewModel(
            fragment: try fragment(BalanceReplyFormatTests.expense(), token: code), services: flat.services, store: replies
        )
        #expect(expense.groupToReadAgain == nil)
        await expense.readShareAgain(using: reader)
        // and picks for someone this phone has since learned did join
        let (resting, model, _) = try picksResting()
        resting.services.memberStatus.publish([resting.group.id: owned(["_me", "_cloudUserSam"])], unlisted: .unknown)
        #expect(model.groupToReadAgain == nil)
        await model.readShareAgain(using: reader)
        #expect(reads.values.isEmpty)
    }

    /// Someone on Splt who hasn't joined the group, on an expense another member added. Every other phone
    /// would refuse a claim saved here for them, and only the adder's phone changes the split, so nothing is
    /// saved and the review says who can add it.
    @Test func refusesPicksFromSomeoneOnSpltOnAnExpenseSomeoneElseAdded() throws {
        let (fixture, store, token, expense) = try pickSetUp(addedByPriya: true)
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 1, items: [0]), token: token)
        let before = try assignees(of: expense, in: fixture)
        let sure: [GroupShareState] = [.shared(accepted: AcceptedParticipants(["_me"]), isOwner: true), .notShared]
        let unsure: [GroupShareState] = [.shared(accepted: AcceptedParticipants(["_owner", "_me"]), isOwner: false), .unknown]
        for cloudUser in [nil, "_cloudUserSam"] {
            var sam = fixture.sam
            sam.kind = .friend
            sam.claimedByCloudUserID = cloudUser
            try fixture.services.people.update(sam)
            let changes = try fixture.services.makeChangeTracker().pendingChanges().count
            for state in sure + unsure {
                fixture.services.memberStatus.publish([fixture.group.id: state], unlisted: .unknown)
                let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store, now: fixture.clock.start)
                // someone on iCloud who may have joined is told to pick in the app, before anything about the adder
                let mayHaveJoined = cloudUser != nil && unsure.contains(state)
                #expect(model.state == .problem(
                    mayHaveJoined ? .picksInApp(name: "Sam", isYou: false) : .picksNeedAdder(name: "Sam", adder: "Priya")
                ))
                #expect(model.add() == nil)
                #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)
                #expect(try assignees(of: expense, in: fixture) == before)
                // nothing new is waiting to be sent to other phones
                #expect(try fixture.services.makeChangeTracker().pendingChanges().count == changes)
            }
        }
        #expect(!store.wasAdded(BalanceReply.id(ofFragment: packed), token: token))
    }

    @Test func refusesPicksFromSomeoneOnSpltWhenNobodyIsNamedAsTheAdder() throws {
        let fixture = try Fixture()
        let items = [SplitItem(name: "Soup", amount: usdAmount(1000), assignees: [fixture.me.id, fixture.sam.id])]
        let expense = Expense(
            groupID: fixture.group.id, title: "Lunch", total: usdAmount(1000), date: fixture.clock.start,
            paidBy: fixture.me.id, split: .itemized(ItemizedSplit(items: items))
        )
        try SwiftDataExpenseRepository(fixture.services.environment).insertBatch([expense], createdBy: nil)
        try fixture.services.environment.save()
        let store = BalanceReplyStore(defaults: UserDefaults(suiteName: "splt.tests.picks.\(UUID().uuidString)")!)
        let token = store.token(
            for: fixture.group.id, people: [fixture.me.id, fixture.sam.id], listed: BalanceSnapshot.listedExpenses([expense])
        )
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 1, items: [0]), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)
        #expect(model.state == .problem(.picksNeedAdder(name: "Sam", adder: nil)))
        #expect(model.add() == nil)
        #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)
    }

    /// A friend without the app has no other way to pick, and every phone takes their claim from any member,
    /// so it is saved for the adder's phone to fold in.
    @Test func keepsPicksFromAFriendWithoutTheAppOnAnExpenseSomeoneElseAdded() throws {
        let (fixture, store, token, expense) = try pickSetUp(addedByPriya: true)
        let before = try assignees(of: expense, in: fixture)
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 1, items: [0]), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store, now: fixture.clock.start)
        guard case .ready(let proposal) = model.state, case .picks(_, _, _, let creator) = proposal.item else {
            Issue.record("Expected picks to review, got \(model.state)")
            return
        }
        #expect(creator == "Priya")
        #expect(model.add() == fixture.group.id)
        let claim = try #require(try fixture.services.claims.claims(on: expense.id).first)
        #expect(claim.personID == fixture.sam.id)
        // Priya's phone updates the split, not this one
        #expect(try assignees(of: expense, in: fixture) == before)
    }

    @Test func refusesPicksSentAsSomeoneWhoHasJoinedTheGroup() throws {
        let (fixture, store, token, expense) = try pickSetUp()
        // Sam has joined with iCloud, so Sam picks in the app
        var sam = fixture.sam
        sam.kind = .friend
        sam.claimedByCloudUserID = "_cloudUserSam"
        try fixture.services.people.update(sam)
        fixture.services.memberStatus.publish(
            [fixture.group.id: .shared(accepted: AcceptedParticipants(["_me", "_cloudUserSam"]), isOwner: true)], unlisted: .unknown
        )
        let packed = try fragment(BalanceReplyFormatTests.picks(author: 1, items: [0]), token: token)
        let model = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)
        #expect(model.state == .problem(.picksInApp(name: "Sam", isYou: false)))
        #expect(model.add() == nil)
        #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)

        // the same on a phone that joined the group and sees Sam among those who accepted
        fixture.services.memberStatus.publish(
            [fixture.group.id: .shared(accepted: AcceptedParticipants(["_owner", "_me", "_cloudUserSam"]), isOwner: false)],
            unlisted: .unknown
        )
        let joined = ReplyReviewModel(fragment: packed, services: fixture.services, store: store)
        #expect(joined.state == .problem(.picksInApp(name: "Sam", isYou: false)))
        #expect(try fixture.services.claims.claims(on: expense.id).isEmpty)
    }

    @Test func aNewListOfExpensesGetsANewCode() throws {
        let (fixture, store, token, expense) = try pickSetUp()
        let people = [fixture.me.id, fixture.sam.id, fixture.priya.id]
        #expect(store.token(for: fixture.group.id, people: people, listed: BalanceSnapshot.listedExpenses([expense])) == token)
        #expect(store.token(for: fixture.group.id, people: people, listed: []) != token)
    }
}

@MainActor
@Suite("Reply links")
struct ReplyLinkRoutingTests {
    @Test func opensTheReviewSheet() throws {
        let url = try #require(URL(string: "splt://reply?d=AbC-_123"))
        #expect(DeepLink(url: url) == .reply("AbC-_123"))
        #expect(DeepLink(url: DeepLink.reply("AbC-_123").url) == .reply("AbC-_123"))
        #expect(DeepLink(url: try #require(URL(string: "splt://reply"))) == nil)
        #expect(DeepLink(url: try #require(URL(string: "splt://reply?d="))) == nil)

        // a reply comes from someone else, so any character in it must still make a link
        let awkward = "a b&c#d%e=f?"
        #expect(DeepLink(url: DeepLink.reply(awkward).url) == .reply(awkward))

        let router = Router()
        #expect(router.open(url))
        #expect(router.sheet == .reviewReply)
        #expect(router.pendingReply == "AbC-_123")

        router.open(.reply("second"))
        #expect(router.pendingReply == "second")

        router.sheet = nil
        #expect(router.pendingReply == nil)
    }
}
