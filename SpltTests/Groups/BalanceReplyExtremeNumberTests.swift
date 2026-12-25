import Foundation
import SpltCore
import Testing
@testable import Splt

/// Anyone can write a reply or a balance link, so every whole number in one can be as large or as
/// small as an Int64 holds. Reading one must end in a reply or an error, never in a stopped app.
@Suite("Balance reply extreme numbers")
struct BalanceReplyExtremeNumberTests {
    private static let token = "Qm9vdHN0cmFwUmVwbHlDb2Rl"

    private static let expense =
        #"{"v":1,"r":"TOKEN","g":"Flat","a":1,"t":1794427200,"c":["USD",2],"m":1234,"k":"e","n":"Taxi","d":"2026-05-01","p":1,"w":[0,1]}"#
    private static let payment =
        #"{"v":1,"r":"TOKEN","g":"Flat","a":1,"t":1794427200,"c":["USD",2],"m":1234,"k":"p","f":1,"o":0}"#
    private static let picks =
        #"{"v":1,"r":"TOKEN","g":"Flat","a":1,"t":1794427200,"c":["USD",2],"m":1234,"k":"i","x":0,"i":[0,1]}"#

    private static func json(_ base: String) -> String {
        base.replacingOccurrences(of: "TOKEN", with: token)
    }

    private static func fragment(_ json: String) throws -> String {
        BalanceLink.base64URL(try BalanceLink.deflate(Data(json.utf8)))
    }

    private static func read(_ base: String, replacing old: String, with new: String) throws -> BalanceReply {
        let text = json(base)
        #expect(text.contains(old))
        return try BalanceReply(fragment: try fragment(text.replacingOccurrences(of: old, with: new)))
    }

    /// The crash the audit found: `abs` of the lowest Int64 has no answer, and the app stopped as the link opened.
    @Test func picksThatAddUpToTheLowestNumberAreRefused() throws {
        #expect(throws: BalanceReply.FormatError.invalid("amount")) {
            try Self.read(Self.picks, replacing: #""m":1234"#, with: #""m":-9223372036854775808"#)
        }
        #expect(throws: BalanceReply.FormatError.invalid("amount")) {
            try Self.read(Self.picks, replacing: #""m":1234"#, with: #""m":-9223372036854775807"#)
        }
        #expect(throws: BalanceReply.FormatError.invalid("amount")) {
            try Self.read(Self.picks, replacing: #""m":1234"#, with: #""m":9223372036854775807"#)
        }
    }

    /// One character can carry thousands of combining marks, and drawing enough of them stops the app, so a
    /// name or title is refused by its length in UTF-16 as well as in characters.
    @Test func textThatIsOneCharacterButVeryLongIsRefused() throws {
        let long = "\u{0627}" + String(repeating: "\u{064E}", count: 11_000)
        #expect(long.count == 1)
        #expect(throws: BalanceReply.FormatError.invalid("group")) {
            try Self.read(Self.payment, replacing: #""g":"Flat""#, with: #""g":"\#(long)""#)
        }
        #expect(throws: BalanceReply.FormatError.invalid("title")) {
            try Self.read(Self.expense, replacing: #""n":"Taxi""#, with: #""n":"\#(long)""#)
        }
        #expect(throws: BalanceReply.FormatError.invalid("names")) {
            try Self.read(Self.payment, replacing: #""k":"p""#, with: #""k":"p","u":[[1,"\#(long)"]]"#)
        }
        for day in ["-99999-1-1", "99999-1-01", "-2026-05-1"] {
            #expect(throws: BalanceReply.FormatError.invalid("day")) {
                try Self.read(Self.expense, replacing: #""d":"2026-05-01""#, with: #""d":"\#(day)""#)
            }
        }
    }

    /// Picks can still add up to less than nothing, down to the same limit an amount has upwards.
    @Test func picksKeepTheirLimitsBothWays() throws {
        // a trillion dollars, in cents
        let limit: Int64 = 100_000_000_000_000
        #expect(try Self.read(Self.picks, replacing: #""m":1234"#, with: #""m":-200"#).amount == -200)
        #expect(try Self.read(Self.picks, replacing: #""m":1234"#, with: #""m":0"#).amount == 0)
        #expect(try Self.read(Self.picks, replacing: #""m":1234"#, with: #""m":-\#(limit)"#).amount == -limit)
        #expect(try Self.read(Self.picks, replacing: #""m":1234"#, with: #""m":\#(limit)"#).amount == limit)
        #expect(throws: BalanceReply.FormatError.invalid("amount")) {
            try Self.read(Self.picks, replacing: #""m":1234"#, with: #""m":-\#(limit + 1)"#)
        }
        #expect(throws: BalanceReply.FormatError.invalid("amount")) {
            try Self.read(Self.picks, replacing: #""m":1234"#, with: #""m":\#(limit + 1)"#)
        }
        // an expense and a payment are never nothing or less
        #expect(throws: BalanceReply.FormatError.invalid("amount")) {
            try Self.read(Self.payment, replacing: #""m":1234"#, with: #""m":-9223372036854775808"#)
        }
        #expect(throws: BalanceReply.FormatError.invalid("amount")) {
            try Self.read(Self.expense, replacing: #""m":1234"#, with: #""m":0"#)
        }
    }

    /// Every whole number in a reply of each kind, swapped for an extreme one. What still reads can be
    /// shown and written back.
    @Test func everyNumberAtItsExtremesIsReadOrRefused() throws {
        let extremes = [
            "9223372036854775807", "-9223372036854775808", "-9223372036854775807", "-1", "0", "1000000",
            "99999999999999999999999", "1e99", "1.5"
        ]
        let numbers = try NSRegularExpression(pattern: "(?<=[:,\\[])-?[0-9]+")
        var stillRead = 0
        for base in [Self.expense, Self.payment, Self.picks] {
            let text = Self.json(base)
            _ = try BalanceReply(fragment: try Self.fragment(text))
            for hit in numbers.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let range = try #require(Range(hit.range, in: text))
                for value in extremes {
                    let changed = try Self.fragment(text.replacingCharacters(in: range, with: value))
                    guard let reply = try? BalanceReply(fragment: changed) else { continue }
                    stillRead += 1
                    _ = reply.money
                    _ = reply.date()
                    _ = reply.people
                    #expect(try BalanceReply(fragment: try reply.fragment()) == reply)
                }
            }
        }
        // some stay valid, such as another amount or another member number
        #expect(stillRead > 0)
    }

    /// The time is whole seconds since 1970. One no clock gives is refused: it would become the date of
    /// a payment, and one far enough out could not be written back as whole seconds at all.
    @Test func aTimeNoClockGivesIsRefused() throws {
        for time in ["9223372036854775807", "-9223372036854775808", "-1", "253402300800"] {
            for base in [Self.expense, Self.payment, Self.picks] {
                #expect(throws: BalanceReply.FormatError.invalid("time")) {
                    try Self.read(base, replacing: #""t":1794427200"#, with: #""t":\#(time)"#)
                }
            }
        }
        for time: Int64 in [0, 1_794_427_200, 253_402_300_799] {
            let reply = try Self.read(Self.payment, replacing: #""t":1794427200"#, with: #""t":\#(time)"#)
            #expect(reply.createdAt == Date(timeIntervalSince1970: TimeInterval(time)))
            #expect(try BalanceReply(fragment: try reply.fragment()) == reply)
        }
    }

    /// The same for a balance link, which an invite is read from.
    @Test func aBalanceLinkWithATimeNoClockGivesIsRefused() throws {
        let snapshot = BalanceSnapshot(
            groupName: "Flat", currencies: [.init(code: "USD", digits: 2)],
            members: [.init(name: "Me", colorIndex: 0, paid: 0), .init(name: "Sam", colorIndex: 1, paid: 0)],
            transfers: [.init(from: 1, to: 0, amount: 500)], expenses: nil, sharedBy: 0,
            createdAt: Date(timeIntervalSince1970: 1_794_336_000)
        )
        let text = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        #expect(text.contains(#""t":1794336000"#))
        #expect(try BalanceLink.snapshot(fromFragment: try Self.fragment(text)) == snapshot)
        for time in ["9223372036854775807", "-9223372036854775808", "-1", "253402300800"] {
            let changed = text.replacingOccurrences(of: #""t":1794336000"#, with: #""t":\#(time)"#)
            #expect(throws: BalanceSnapshot.FormatError.invalid("time")) {
                try BalanceLink.snapshot(fromFragment: try Self.fragment(changed))
            }
        }
        let latest = text.replacingOccurrences(of: #""t":1794336000"#, with: #""t":253402300799"#)
        let read = try BalanceLink.snapshot(fromFragment: try Self.fragment(latest))
        #expect(try BalanceLink.snapshot(fromFragment: try BalanceLink.fragment(for: read)) == read)
    }
}
