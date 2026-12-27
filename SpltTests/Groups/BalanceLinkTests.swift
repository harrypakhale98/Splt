import Foundation
import SpltCore
import Testing
@testable import Splt

@Suite("Balance link")
struct BalanceLinkTests {
    private let maya = Person(
        id: PersonID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-0000000000A1")!), name: "Maya",
        contactHint: "maya@example.com", kind: .me, claimedByCloudUserID: "_cloudUserMaya123"
    )
    private let leo = Person(
        id: PersonID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-0000000000A2")!), name: "Leo",
        contactHint: "+44 7700 900123"
    )
    private let priya = Person(id: PersonID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-0000000000A3")!), name: "Priya")
    private let sam = Person(id: PersonID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-0000000000A4")!), name: "Sam")

    private var people: [PersonID: Person] {
        [maya.id: maya, leo.id: leo, priya.id: priya, sam.id: sam]
    }

    private var group: SplitGroup {
        SplitGroup(
            name: "Lisbon trip", currencyCode: "EUR", memberIDs: [maya.id, leo.id, priya.id, sam.id],
            tripStart: utcDate(2026, 11, 7), tripEnd: utcDate(2026, 11, 14)
        )
    }

    private func euros(_ cents: Int64) -> Money { Money(minorUnits: cents, currencyCode: "EUR") }

    private func expense(_ title: String, _ cents: Int64, day: Int, paidBy payer: Person, among members: [Person]) -> Expense {
        Expense(
            title: title, total: euros(cents), date: utcDate(2026, 11, day), paidBy: payer.id,
            split: .equal(participants: Set(members.map(\.id)))
        )
    }

    private var expenses: [Expense] {
        let everyone = [maya, leo, priya, sam]
        return (1...12).map { day in
            expense("Day \(day) dinner", 4000 + Int64(day) * 100, day: day, paidBy: everyone[day % 4], among: everyone)
        }
    }

    private func snapshot(includesExpenses: Bool = true, memberIDs: [PersonID]? = nil) -> BalanceSnapshot {
        var group = group
        if let memberIDs { group.memberIDs = memberIDs }
        let ledger = Ledger(expenses: expenses, payments: [])
        return BalanceSnapshot(
            group: group, me: maya.id, people: people, expenses: expenses,
            balances: GroupBalances(groupID: group.id, ledger: ledger, simplifiesDebts: true),
            includesExpenses: includesExpenses, now: utcDate(2026, 11, 10, hour: 18),
            calendar: GroupsTestCalendar.utc
        )
    }

    private func json(_ snapshot: BalanceSnapshot) throws -> String {
        let fragment = try BalanceLink.fragment(for: snapshot)
        let packed = try #require(BalanceLink.data(base64URL: fragment))
        return String(decoding: try BalanceLink.inflate(packed), as: UTF8.self)
    }

    // MARK: Format

    @Test func roundTripsThroughTheLink() throws {
        let original = snapshot()
        let url = try BalanceLink.url(for: original)
        #expect(url.absoluteString.hasPrefix("https://splt-app.com/b/#"))
        let decoded = try BalanceLink.snapshot(fromFragment: try #require(url.fragment))
        #expect(decoded == original)
    }

    @Test func aNameThePageWouldReadAsEmptyFallsBack() {
        for invisible in ["\u{FEFF}", "\u{1}", " \u{7F} ", "\u{FEFF}\u{2028}"] {
            #expect(BalanceSnapshot.clipped(invisible, limit: 40, fallback: "Someone") == "Someone")
        }
        #expect(BalanceSnapshot.clipped("Sam\u{1}Lee", limit: 40, fallback: "Someone") == "Sam Lee")
        #expect(BalanceSnapshot.clipped("\u{FEFF}Sam", limit: 40, fallback: "Someone") == "Sam")
    }

    /// A reply takes such marks out of a name and refuses an empty one, so nobody could send one back.
    @Test func aNameAReplyWouldReadAsEmptyFallsBack() throws {
        for invisible in ["\u{200E}", "\u{200E} \u{200F}", "\u{2060}", " \u{202E}\u{202C}"] {
            var odd = group
            odd.name = invisible
            var named = people
            named[leo.id]?.name = invisible
            let built = BalanceSnapshot(
                group: odd, me: maya.id, people: named, expenses: expenses, balances: nil, includesExpenses: true,
                now: utcDate(2026, 11, 13), replyToken: BalanceReplyFormatTests.token
            )
            #expect(built.groupName == "Group")
            #expect(built.members[1].name == "Someone")
            // what the page sends back carries the names it was given
            let reply = BalanceReply(
                token: BalanceReplyFormatTests.token, groupName: built.groupName, author: 1,
                names: [0: built.members[0].name, 1: built.members[1].name], currencyCode: "EUR", digits: 2, amount: 1000,
                kind: .payment(from: 1, to: 0), createdAt: Date(timeIntervalSince1970: 1_794_427_200)
            )
            #expect(try BalanceReply(fragment: try reply.fragment()) == reply)
        }
        // marks beside something to read stay as they are
        #expect(BalanceSnapshot.clipped("\u{200E}Sam", limit: 40, fallback: "Someone") == "\u{200E}Sam")
    }

    /// One character can carry thousands of accents. A reply refuses a name that long, and the page the whole link.
    @Test func aNameWithThousandsOfAccentsIsCutToWhatAReplyTakes() throws {
        for count in [2_500, 5_000] {
            let accents = String(repeating: "\u{301}", count: count)
            var odd = group
            odd.name = "Trip\(accents)"
            var named = people
            named[maya.id]?.name = "Maya\(accents)"
            named[leo.id]?.name = "L\(accents)"
            var listed = expenses
            for index in listed.indices { listed[index].title = "Dinner\(accents)" }
            let built = BalanceSnapshot(
                group: odd, me: maya.id, people: named, expenses: listed, balances: nil, includesExpenses: true,
                now: utcDate(2026, 11, 13), replyToken: BalanceReplyFormatTests.token
            )
            #expect(built.groupName == "Tri…")
            #expect(built.members[0].name == "May…")
            // nothing is left of a name that is one such character
            #expect(built.members[1].name == "Someone")
            let title = try #require(built.expenses?.first?.title)
            #expect(title == "Dinne…")

            let names = [0: built.members[0].name, 1: built.members[1].name]
            for kind in [
                BalanceReply.Kind.payment(from: 1, to: 0),
                .expense(title: title, day: "2026-11-12", payer: 1, participants: [0, 1])
            ] {
                let reply = BalanceReply(
                    token: BalanceReplyFormatTests.token, groupName: built.groupName, author: 1,
                    names: names, currencyCode: "EUR", digits: 2, amount: 1000,
                    kind: kind, createdAt: Date(timeIntervalSince1970: 1_794_427_200)
                )
                #expect(try BalanceReply(fragment: try reply.fragment()) == reply)
            }
        }
    }

    /// Twenty UTF-16 units for each character allowed, the length a reply takes.
    @Test func aNameIsCutByLengthOnlyPastTheLimit() {
        func accented(_ text: String, units: Int) -> String {
            text + String(repeating: "\u{301}", count: units - text.utf16.count)
        }
        let atLimit = accented("Leo", units: 800)
        #expect(BalanceSnapshot.clipped(atLimit, limit: 40, fallback: "Someone") == atLimit)
        #expect(BalanceSnapshot.clipped(accented("Leo", units: 801), limit: 40, fallback: "Someone") == "Le…")
        // forty families are forty characters and 440 units, so they stay whole
        let families = String(repeating: "👨‍👩‍👧‍👦", count: 40)
        #expect(BalanceSnapshot.clipped(families, limit: 40, fallback: "Someone") == families)
        let long = BalanceSnapshot.clipped(String(repeating: accented("e", units: 25), count: 60), limit: 40, fallback: "Someone")
        #expect(long.hasSuffix("…"))
        #expect(long.utf16.count <= 800)
    }

    @Test func carriesAVersion() throws {
        let text = try json(snapshot())
        #expect(text.contains("\"v\":1"))

        let future = text.replacingOccurrences(of: "\"v\":1", with: "\"v\":2")
        #expect(throws: BalanceSnapshot.FormatError.unsupportedVersion(2)) {
            try JSONDecoder().decode(BalanceSnapshot.self, from: Data(future.utf8))
        }
    }

    @Test func leavesOutIdsAndContactDetails() throws {
        let text = try json(snapshot())
        for person in people.values {
            #expect(!text.localizedCaseInsensitiveContains(person.id.rawValue.uuidString))
        }
        #expect(!text.localizedCaseInsensitiveContains(group.id.rawValue.uuidString))
        for expense in expenses {
            #expect(!text.localizedCaseInsensitiveContains(expense.id.rawValue.uuidString))
        }
        #expect(!text.contains("maya@example.com"))
        #expect(!text.contains("7700"))
        #expect(!text.contains("_cloudUserMaya123"))
    }

    @Test func rejectsIndexesThatPointNowhere() throws {
        let text = try json(snapshot()).replacingOccurrences(of: "\"s\":0", with: "\"s\":9")
        #expect(throws: BalanceSnapshot.FormatError.self) {
            try JSONDecoder().decode(BalanceSnapshot.self, from: Data(text.utf8))
        }
        #expect(throws: (any Error).self) { try BalanceLink.snapshot(fromFragment: "not*base64") }
    }

    // MARK: Content

    @Test func showsWhoPaysWhomAsTheGroupDoes() throws {
        let built = snapshot()
        let balances = GroupBalances(groupID: group.id, ledger: Ledger(expenses: expenses, payments: []), simplifiesDebts: true)
        let order = [maya.id, leo.id, priya.id, sam.id]
        let expected = balances.suggestedSettlements.map {
            BalanceSnapshot.Transfer(
                from: order.firstIndex(of: $0.debtor)!, to: order.firstIndex(of: $0.creditor)!, amount: $0.amount.minorUnits
            )
        }
        #expect(built.transfers == expected)
        #expect(built.members.map(\.name) == ["Maya", "Leo", "Priya", "Sam"])
        #expect(built.sharedBy == 0)
        #expect(built.tripDays == ["2026-11-07", "2026-11-14"])
        #expect(built.currencies == [.init(code: "EUR", digits: 2)])
    }

    /// The strip on the page has the widths of the one on the group's screen: refunds come off, and a group with
    /// no spending in its own currency goes by its biggest one. The page refuses an amount below zero.
    @Test func whatEachPersonPaidIsAsOnTheGroupsScreen() throws {
        func paid(_ expenses: [Expense]) -> [Int64] {
            let built = BalanceSnapshot(
                group: group, me: maya.id, people: people, expenses: expenses, balances: nil, includesExpenses: false,
                now: utcDate(2026, 11, 13)
            )
            return built.members.map(\.paid)
        }
        let everyone = [maya, leo, priya, sam]
        let hotel = expense("Hotel", 10_000, day: 1, paidBy: maya, among: everyone)
        let refund = expense("Refund", -4000, day: 2, paidBy: maya, among: everyone)
        let dinner = expense("Dinner", 3000, day: 2, paidBy: leo, among: everyone)
        #expect(paid([hotel, refund, dinner]) == [6000, 3000, 0, 0])
        let totals = GroupTotals.make(expenses: [hotel, refund, dinner], names: [:], leadCurrency: "EUR")
        #expect(PaidStrip(members: group.memberIDs, paid: totals[0].byPerson).weights?.prefix(2) == [6000, 3000])
        #expect(paid([refund, dinner]) == [0, 3000, 0, 0])
        let yen = Expense(
            title: "Ramen", total: Money(minorUnits: 5000, currencyCode: "JPY"), date: utcDate(2026, 11, 3),
            paidBy: priya.id, split: .equal(participants: Set(everyone.map(\.id)))
        )
        #expect(paid([yen]) == [0, 0, 5000, 0])
        // the group's own currency still leads when it has any
        #expect(paid([yen, dinner]) == [0, 3000, 0, 0])
        // past what a number holds in a browser, it stops there
        let huge = (1...10).map { expense("Huge", 1_000_000_000_000_000, day: $0, paidBy: maya, among: everyone) }
        #expect(paid(huge)[0] == 9_007_199_254_740_991)
    }

    @Test func keepsTheLatestExpensesWhenAsked() throws {
        let built = snapshot()
        let lines = try #require(built.expenses)
        // all twelve fit under the limit, newest first
        #expect(lines.count == 12)
        #expect(lines.last?.title == "Day 1 dinner")
        #expect(lines.first?.title == "Day 12 dinner")
        #expect(lines.first?.day == "2026-11-12")
        #expect(lines.first?.shares.map(\.amount).reduce(0, +) == lines.first?.total)
        #expect(snapshot(includesExpenses: false).expenses == nil)
    }

    @Test func marksSomeoneWhoLeftButStillOwes() throws {
        let built = snapshot(memberIDs: [maya.id, leo.id, priya.id])
        let sam = try #require(built.members.first { $0.name == "Sam" })
        #expect(sam.hasLeft)
        #expect(!built.members[0].hasLeft)
    }

    // MARK: Size

    @Test func aLargeGroupStillFits() throws {
        let large = Self.largeSnapshot(members: 30)
        let url = try BalanceLink.url(for: large)
        let fragment = try #require(url.fragment)
        #expect(fragment.count <= BalanceLink.maxFragmentLength)
        let decoded = try BalanceLink.snapshot(fromFragment: fragment)
        #expect(decoded.members.count == 30)
        #expect(decoded.expenses?.count == 10)
    }

    @Test func dropsTheOldestExpensesBeforeGivingUp() throws {
        let huge = Self.largeSnapshot(members: 150)
        #expect(try BalanceLink.fragment(for: huge).count > BalanceLink.maxFragmentLength)
        let url = try BalanceLink.url(for: huge)
        let decoded = try BalanceLink.snapshot(fromFragment: try #require(url.fragment))
        let kept = try #require(decoded.expenses)
        #expect(kept.count < 10)
        #expect(kept == Array(huge.expenses!.prefix(kept.count)))

        #expect(throws: BalanceLink.LinkError.tooLarge) {
            try BalanceLink.url(for: Self.largeSnapshot(members: 800))
        }
    }

    /// A group with long, varied names and amounts that don't repeat, so it compresses badly.
    static func largeSnapshot(members count: Int) -> BalanceSnapshot {
        var seed: UInt64 = 42
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        let syllables = ["ka", "lo", "mi", "ra", "su", "te", "vin", "do", "xa", "be", "nor", "phi", "zu", "qe"]
        func word(_ length: Int) -> String {
            (0..<length).map { _ in syllables[next(syllables.count)] }.joined().capitalized
        }
        let members = (0..<count).map { index in
            BalanceSnapshot.Member(name: "\(word(3)) \(word(4))", colorIndex: index % 12, paid: Int64(next(900_000)))
        }
        let transfers = (1..<count).map { index in
            BalanceSnapshot.Transfer(from: index, to: next(index), amount: Int64(next(90_000)))
        }
        let expenses = (0..<10).map { index in
            BalanceSnapshot.ExpenseLine(
                title: "\(word(4)) \(word(5)) \(word(3))", day: "2026-11-\(String(format: "%02d", 20 - index))",
                currency: 0, total: Int64(next(900_000)),
                payers: [.init(person: next(count), amount: Int64(next(900_000)))],
                shares: (0..<count).map { .init(person: $0, amount: Int64(next(30_000))) }
            )
        }
        return BalanceSnapshot(
            groupName: "Summer house with everyone from work", tripDays: ["2026-11-01", "2026-11-20"],
            currencies: [.init(code: "EUR", digits: 2)], members: members, transfers: transfers,
            expenses: expenses, sharedBy: 0, createdAt: Date(timeIntervalSince1970: 1_794_336_000)
        )
    }

    // MARK: Fixtures for the web page

    /// The snapshot `website/b/test/decode-fixture.mjs` expects, written beside it so the page's decoder
    /// is checked against what the app actually produces.
    static var fixture: BalanceSnapshot {
        BalanceSnapshot(
            groupName: "Lisbon trip <b>", tripDays: ["2026-11-07", "2026-11-14"],
            currencies: [.init(code: "EUR", digits: 2), .init(code: "JPY", digits: 0)],
            members: [
                .init(name: "Maya", colorIndex: 0, paid: 9600),
                .init(name: "Leo", colorIndex: 5, paid: 2400),
                .init(name: "Priya", colorIndex: 10, paid: 0),
                .init(name: "Zoë Ångström", colorIndex: 2, paid: 3840, hasLeft: true)
            ],
            transfers: [
                .init(from: 1, to: 0, amount: 8420),
                .init(from: 2, to: 0, amount: 1500),
                .init(from: 2, to: 3, amount: 1200, currency: 1)
            ],
            expenses: [
                .init(
                    title: "Dinner at Taberna", day: "2026-11-07", currency: 0, total: 9600,
                    payers: [.init(person: 0, amount: 9600)],
                    shares: (0..<4).map { .init(person: $0, amount: 2400) }
                ),
                .init(
                    title: "<img src=x onerror=alert(1)>", day: "2026-11-06", currency: 1, total: 1200,
                    payers: [.init(person: 3, amount: 1200)], shares: [.init(person: 2, amount: 1200)]
                )
            ],
            sharedBy: 0,
            createdAt: Date(timeIntervalSince1970: 1_794_336_000)
        )
    }

    @Test func daysAreGregorianOnAPhoneWithAnotherCalendar() {
        for identifier in [Calendar.Identifier.buddhist, .japanese] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            #expect(BalanceSnapshot.day(utcDate(2026, 11, 15), calendar: calendar) == "2026-11-15")
            let ledger = Ledger(expenses: expenses, payments: [])
            let built = BalanceSnapshot(
                group: group, me: maya.id, people: people, expenses: expenses,
                balances: GroupBalances(groupID: group.id, ledger: ledger, simplifiesDebts: true),
                includesExpenses: true, now: utcDate(2026, 11, 10, hour: 18), calendar: calendar
            )
            #expect(built.tripDays == ["2026-11-07", "2026-11-14"])
            #expect(built.expenses?.allSatisfy { $0.day.hasPrefix("2026-11-") } == true)
        }
    }

    /// The fixture with Leo able to pick items on the dinner, for the page's Pick Your Items.
    static var itemsFixture: BalanceSnapshot {
        var snapshot = fixture
        snapshot.replyToken = BalanceReplyFormatTests.token
        // Priya has joined with iCloud, so the page sends her to the app to pick
        snapshot.members[2].usesSplt = true
        snapshot.receipts = [
            .init(expense: 0, items: [
                .init(name: "Bacalhau", amount: 3600, people: [0, 1]),
                .init(name: "Vinho <i>", amount: 4800, people: [0, 1, 2, 3]),
                .init(name: "Pastéis", amount: 1200, people: [2])
            ])
        ]
        return snapshot
    }

    @Test func marksWhoUsesSplt() throws {
        var leoOnSplt = leo
        leoOnSplt.claimedByCloudUserID = "_cloudUserLeo"
        // Priya and Sam were added by name and don't have the app
        var priyaByName = priya, samByName = sam
        priyaByName.kind = .placeholder
        samByName.kind = .placeholder
        let everyone = [maya.id: maya, leo.id: leoOnSplt, priya.id: priyaByName, sam.id: samByName]
        func snapshot(_ share: GroupShareState, replies: Bool = true) -> BalanceSnapshot {
            BalanceSnapshot(
                group: group, me: maya.id, people: everyone, expenses: expenses, balances: nil,
                includesExpenses: true, now: utcDate(2026, 11, 13),
                replyToken: replies ? BalanceReplyFormatTests.token : nil, share: share
            )
        }
        func shared(_ accepted: Set<String>, isOwner: Bool) -> GroupShareState {
            .shared(accepted: AcceptedParticipants(accepted), isOwner: isOwner)
        }
        // Leo accepted the group's share, so he has it in the app and picks there
        let built = snapshot(shared(["_cloudUserMaya123", "_cloudUserLeo"], isOwner: true))
        #expect(built.members.map(\.usesSplt) == [true, true, false, false])
        #expect(try BalanceLink.snapshot(fromFragment: try BalanceLink.fragment(for: built)) == built)
        // a link without replies doesn't say who uses Splt
        #expect(snapshot(shared(["_cloudUserMaya123", "_cloudUserLeo"], isOwner: true), replies: false).members.allSatisfy { !$0.usesSplt })

        // Leo is on Splt but has not joined this group, so he can't open it there: the page lets him pick
        let onlyMaya = [true, false, false, false]
        #expect(snapshot(shared(["_cloudUserMaya123"], isOwner: true)).members.map(\.usesSplt) == onlyMaya)
        #expect(snapshot(.notShared).members.map(\.usesSplt) == onlyMaya)
        // Where this phone cannot tell, on a phone that joined the group and with iCloud off, he may have
        // the group, so the page sends him to the app, as the review would turn his picks down
        let mayaAndLeo = [true, true, false, false]
        #expect(snapshot(shared(["_owner", "_cloudUserMaya123"], isOwner: false)).members.map(\.usesSplt) == mayaAndLeo)
        #expect(snapshot(.unknown).members.map(\.usesSplt) == mayaAndLeo)
        // a phone that joined sends someone it does see in the share to the app
        #expect(snapshot(shared(["_cloudUserMaya123", "_cloudUserLeo"], isOwner: false)).members.map(\.usesSplt)
            == [true, true, false, false])
        // the format is as it was: the people on Splt are listed under the same key
        let packed = try BalanceLink.fragment(for: built)
        #expect(try BalanceLink.snapshot(fromFragment: packed).members.map(\.usesSplt) == [true, true, false, false])
        // a friend added from their invite who hasn't joined this group with iCloud can't see it in the app,
        // so the page lets them pick
        let friend = BalanceSnapshot(
            group: group, me: maya.id, people: [maya.id: maya, leo.id: leo, priya.id: priyaByName, sam.id: samByName],
            expenses: expenses, balances: nil, includesExpenses: true, now: utcDate(2026, 11, 13),
            replyToken: BalanceReplyFormatTests.token
        )
        #expect(friend.members.map(\.usesSplt) == [true, false, false, false])
    }

    @Test func receiptsGoWithTheirExpenses() throws {
        let packed = try BalanceLink.fragment(for: Self.itemsFixture)
        #expect(try BalanceLink.snapshot(fromFragment: packed) == Self.itemsFixture)

        var stray = Self.itemsFixture
        stray.receipts = [.init(expense: 5, items: [.init(name: "X", amount: 1)])]
        #expect(throws: BalanceSnapshot.FormatError.invalid("receipt")) {
            try BalanceLink.snapshot(fromFragment: try BalanceLink.fragment(for: stray))
        }
        var nobody = Self.itemsFixture
        nobody.receipts = [.init(expense: 0, items: [.init(name: "X", amount: 1, people: [9])])]
        #expect(throws: BalanceSnapshot.FormatError.invalid("receipt")) {
            try BalanceLink.snapshot(fromFragment: try BalanceLink.fragment(for: nobody))
        }
    }

    @Test func aBuiltLinkListsReceiptsInTheStoresOrder() throws {
        let items = [
            SplitItem(name: "Soup", amount: Money(minorUnits: 600, currencyCode: "EUR"), assignees: [maya.id]),
            SplitItem(name: "Fish", amount: Money(minorUnits: 1800, currencyCode: "EUR"), assignees: [maya.id, leo.id])
        ]
        let receipt = Expense(
            groupID: group.id, title: "Lunch", total: Money(minorUnits: 2400, currencyCode: "EUR"),
            date: utcDate(2026, 11, 12), paidBy: leo.id, split: .itemized(ItemizedSplit(items: items))
        )
        let all = expenses + [receipt]
        let built = BalanceSnapshot(
            group: group, me: maya.id, people: people, expenses: all, balances: nil,
            includesExpenses: true, now: utcDate(2026, 11, 13)
        )
        let listed = BalanceSnapshot.listedExpenses(all)
        #expect(listed.count == built.expenses?.count)
        let place = try #require(built.receipts?.first?.expense)
        #expect(built.expenses?[place].title == "Lunch")
        #expect(listed[place].expense == receipt.id.rawValue)
        #expect(listed[place].items == items.map(\.id))
        #expect(built.receipts?.first?.items.map(\.name) == ["Soup", "Fish"])
        #expect(built.receipts?.first?.items.last?.people.count == 2)
    }

    @Test func writesFixturesForTheWebPage() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "website/b/test")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let small = try BalanceLink.url(for: Self.fixture)
        let large = try BalanceLink.url(for: Self.largeSnapshot(members: 30))
        try (small.absoluteString + "\n").write(to: folder.appending(path: "fixture.txt"), atomically: true, encoding: .utf8)
        try (large.absoluteString + "\n").write(to: folder.appending(path: "fixture-large.txt"), atomically: true, encoding: .utf8)
        let withItems = try BalanceLink.url(for: Self.itemsFixture)
        try (withItems.absoluteString + "\n").write(to: folder.appending(path: "fixture-items.txt"), atomically: true, encoding: .utf8)
        #expect(try BalanceLink.snapshot(fromFragment: try #require(small.fragment)) == Self.fixture)
    }
}
