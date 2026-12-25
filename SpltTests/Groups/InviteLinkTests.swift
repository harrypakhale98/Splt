import Foundation
import SpltCore
import Testing
@testable import Splt

/// The address invites point at, what opens from it, and what is read from pasted text.
@MainActor
@Suite("Invite links")
struct InviteLinkTests {
    private let shareURL = URL(string: "https://www.icloud.com/share/0AbCdEfGhIjKlMnOpQrStUvWx")!
    private let hana = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!

    private enum Kind { case person, everyone, balances }

    /// Maya shares a trip with Hana, who was added by name.
    private func snapshot(_ kind: Kind, share: URL? = nil) -> BalanceSnapshot {
        let share = share ?? shareURL
        var made = BalanceSnapshot(
            groupName: "Lisbon trip", currencies: [.init(code: "EUR", digits: 2)],
            members: [.init(name: "Maya", colorIndex: 0, paid: 1000), .init(name: "Hana Sato", colorIndex: 1, paid: 0)],
            transfers: [.init(from: 1, to: 0, amount: 500)], sharedBy: 0, createdAt: utcDate(2026, 12, 23)
        )
        switch kind {
        case .person: made.join = .init(shareURL: share, person: 1, personID: hana)
        case .everyone: made.groupJoin = .init(shareURL: share, seats: [.init(person: 1, personID: hana)])
        case .balances: break
        }
        return made
    }

    private var forHana: JoinInvite { JoinInvite(shareURL: shareURL, personID: PersonID(rawValue: hana), name: "Hana Sato") }
    private var forAnyone: JoinInvite { JoinInvite(shareURL: shareURL, personID: nil) }

    private func oldAddress(_ kind: Kind) throws -> URL {
        try #require(URL(string: "https://splt-app.com/b/#" + BalanceLink.fragment(for: snapshot(kind))))
    }

    // MARK: The address

    @Test func invitesHaveTheirOwnAddressAndBalanceLinksKeepTheirs() throws {
        for kind in [Kind.person, .everyone] {
            let link = try BalanceLink.url(for: snapshot(kind))
            // the same contents as before, so the invite page reads it as it always did
            #expect(link.absoluteString == "https://join.splt-app.com/#" + (try BalanceLink.fragment(for: snapshot(kind))))
        }
        #expect(try BalanceLink.url(for: snapshot(.balances)).absoluteString.hasPrefix("https://splt-app.com/b/#"))
    }

    // MARK: Opening

    @Test func anInviteOpensFromItsAddressAndFromTheOldOne() throws {
        for (kind, invite) in [(Kind.person, forHana), (.everyone, forAnyone)] {
            let link = try BalanceLink.url(for: snapshot(kind))
            #expect(DeepLink(url: link) == .join(invite))
            let old = try oldAddress(kind)
            #expect(DeepLink(url: old) == .join(invite))
            #expect(DeepLink(url: try #require(URL(string: old.absoluteString.replacing("//splt", with: "//www.splt")))) == .join(invite))
            // it is only asked about: nothing joins until the person says so
            let router = Router()
            #expect(router.open(link))
            #expect(router.pendingJoin == invite)
            #expect(router.webPage == nil)
        }
    }

    @Test func aBalanceLinkIsNeverAnInvite() throws {
        let link = try BalanceLink.url(for: snapshot(.balances))
        #expect(DeepLink(url: link) == nil)
        #expect(JoinInvite(text: link.absoluteString) == nil)
        let router = Router()
        #expect(router.open(link))
        #expect(router.pendingJoin == nil)
        #expect(router.webPage == link)
    }

    @Test func aWebLinkSpltCannotReadOpensThePageInstead() throws {
        let json = String(decoding: try JSONEncoder().encode(snapshot(.everyone)), as: UTF8.self)
        let newer = BalanceLink.base64URL(try BalanceLink.deflate(Data(json.replacing("\"v\":1", with: "\"v\":2").utf8)))
        let pages = [
            "https://join.splt-app.com/#" + newer: "https://splt-app.com/b/#" + newer,
            "https://join.splt-app.com/#cutShort": "https://splt-app.com/b/#cutShort",
            "https://join.splt-app.com/": "https://splt-app.com/b/",
            // Splt is handed every reply, so one it can't read must not be sent straight back to itself
            "https://splt-app.com/b/#r.": "https://splt-app.com/b/",
            "https://splt-app.com/b/index.html#r.abc": "https://splt-app.com/b/index.html"
        ]
        for (link, page) in pages {
            let router = Router()
            #expect(router.open(try #require(URL(string: link))), "\(link)")
            #expect(router.webPage?.absoluteString == page, "\(link)")
            #expect(router.pendingJoin == nil)
        }
        for other in ["https://example.com/b/#abc", "http://join.splt-app.com/#abc", "https://join.splt-app.com.example.com/#abc", "splt://unknown"] {
            let router = Router()
            #expect(!router.open(try #require(URL(string: other))), "\(other)")
            #expect(router.webPage == nil, "\(other)")
        }
    }

    @Test func aLinkLongerThanThePageReadsIsNotUnpacked() throws {
        func withMembers(_ count: Int) throws -> String {
            var large = snapshot(.everyone)
            large.members += (0..<count).map { _ in .init(name: UUID().uuidString, colorIndex: 0, paid: 0) }
            return try BalanceLink.fragment(for: large)
        }
        let fits = try withMembers(300), tooLong = try withMembers(600)
        #expect(fits.count < BalanceLink.maxReadableLength)
        #expect(tooLong.count > BalanceLink.maxReadableLength)
        #expect(throws: Never.self) { try BalanceLink.snapshot(fromFragment: fits) }
        #expect(throws: BalanceLink.LinkError.malformed) { try BalanceLink.snapshot(fromFragment: tooLong) }
    }

    @Test func aBrokenJoinLinkSaysSo() throws {
        let broken = [
            "splt://join", "splt://join?as=\(hana)", "splt://join?share=https%3A%2F%2Fevil.example%2Fx",
            "splt://join?share=https%3A%2F%2Fwww.icloud.com%2Fshare%2Fx&as=nope"
        ]
        for link in broken {
            let router = Router()
            router.present(.account)
            #expect(router.open(try #require(URL(string: link))), "\(link)")
            #expect(router.hasBrokenJoin, "\(link)")
            #expect(router.pendingJoin == nil)
            // the alert can't show over it
            #expect(router.sheet == nil)
        }
        #expect(DeepLink(url: DeepLink.brokenJoin.url) == .brokenJoin)
    }

    // MARK: During the welcome tour

    @Test func anInviteOpenedDuringTheTourIsHandedToIt() {
        let router = Router(showsOnboarding: true)
        #expect(router.inviteDuringTour == nil)
        router.open(.group(UUID()))
        #expect(router.inviteDuringTour == nil)
        router.open(.join(forHana))
        #expect(router.inviteDuringTour == .group(forHana))
        #expect(router.pendingJoin == nil)
        // the tour ends for it, once
        router.showsOnboarding = false
        #expect(router.inviteDuringTour == nil)
        #expect(router.pendingJoin == nil)
        router.onboardingDidDismiss()
        #expect(router.pendingJoin == forHana)
    }

    @Test func aPastedInviteIsNotHandedBackToTheTourItEnded() {
        let router = Router(showsOnboarding: true)
        // what the tour does with a pasted invite: it starts to close, then opens the link
        router.showsOnboarding = false
        router.open(.join(forHana))
        #expect(router.inviteDuringTour == nil)
        router.onboardingDidDismiss()
        #expect(router.pendingJoin == forHana)
    }

    @Test func aBrokenInviteDuringTheTourIsSaidThereAndAfterIt() {
        let router = Router(showsOnboarding: true)
        router.open(.brokenJoin)
        #expect(router.isInviteDuringTourBroken)
        #expect(router.inviteDuringTour == nil)
        router.showsOnboarding = false
        router.onboardingDidDismiss()
        #expect(!router.isInviteDuringTourBroken)
        #expect(router.hasBrokenJoin)
    }

    // MARK: Pasting

    @Test func aPastedICloudLinkIsAnInvite() {
        let link = shareURL.absoluteString
        for text in [link, link + "#Lisbon_trip", "Join my group: \(link).", "(\(link))", "Join \(link)#Trip, please", "\(link)\nSent from my iPhone"] {
            #expect(JoinInvite(text: text) == forAnyone, "\(text)")
        }
        for other in ["https://www.icloud.com/notes/0AbCdEf", "https://www.icloud.com/photos/#0AbCdEf", "https://example.com/share/0AbCdEf"] {
            #expect(JoinInvite(text: other) == nil, "\(other)")
        }
    }

    @Test func wordsAfterAPastedLinkStayOutOfTheName() throws {
        let link = forHana.url.absoluteString
        for text in [link, "\(link) See you there", "Join: \(link)\nLove, Maya", "(\(link)).", "“\(link)”", "\(link), then pick your name"] {
            #expect(JoinInvite(text: text) == forHana, "\(text)")
        }
        // a name that ends in a full stop or a bracket keeps it, and a link without a name never gets one
        for name in ["Sam Jr.", "Sam (work)"] {
            let invite = JoinInvite(shareURL: shareURL, personID: PersonID(rawValue: hana), name: name)
            #expect(JoinInvite(text: invite.url.absoluteString) == invite)
            #expect(JoinInvite(text: "\(invite.url.absoluteString) see you") == invite)
        }
        #expect(JoinInvite(text: "Join \(forAnyone.url.absoluteString).") == forAnyone)
        // a link whose person can't be read is broken, not an invite for anyone
        #expect(JoinInvite(text: "splt://join?share=\(shareURL.absoluteString)&as=nope") == nil)
    }

    @Test func aPastedWebLinkEndsWhereItsContentsDo() throws {
        for (kind, invite) in [(Kind.person, forHana), (.everyone, forAnyone)] {
            for link in [try BalanceLink.url(for: snapshot(kind)), try oldAddress(kind)] {
                let text = link.absoluteString
                for message in [text, "Join us:\(text)", "Join us (\(text)).", "\(text), see you", "\(text)\n\nSent from my iPhone", "加入\(text)谢谢"] {
                    #expect(JoinInvite(text: message) == invite, "\(message)")
                }
            }
        }
    }

    @Test func aLongPastedLinkIsReadWhole() throws {
        // the system's link detector, which read these before, cut 25 of the 200 short at a "-"
        var cut: [Int] = []
        for second in 0..<200 {
            var long = snapshot(.everyone)
            long.createdAt = Date(timeIntervalSince1970: TimeInterval(second * 7919))
            long.members += (0..<60).map { .init(name: "\(($0 + 1) * (second + 3) * 104_729)", colorIndex: 0, paid: Int64($0 * second)) }
            let link = "https://splt-app.com/b/#" + (try BalanceLink.fragment(for: long))
            if JoinInvite(text: "Join us on Splt.\n" + link) != forAnyone { cut.append(second) }
        }
        #expect(cut == [])
    }

    // MARK: The group's name in the iCloud link

    /// iOS 26.0 puts a plain group name after the "#" of the iCloud link, however long it is.
    @Test func anyGroupNameFitsInTheInvite() throws {
        let long = try #require(URL(string: shareURL.absoluteString + "#" + String(repeating: "Lisbon_", count: 60)))
        #expect(long.absoluteString.count > 300)

        let maya = Person(name: "Maya", kind: .me), sato = Person(id: PersonID(rawValue: hana), name: "Hana Sato", kind: .placeholder)
        let group = SplitGroup(name: String(repeating: "Lisbon ", count: 60), currencyCode: "EUR", memberIDs: [maya.id, sato.id])
        func made(_ person: PersonID?) -> BalanceSnapshot {
            BalanceSnapshot(
                group: group, me: maya.id, people: [maya.id: maya, sato.id: sato], expenses: [], balances: nil,
                includesExpenses: false, now: utcDate(2026, 12, 23), invite: person.map { (long, $0) },
                inviteEveryone: person == nil ? (long, [sato.id]) : nil
            )
        }
        // the link carries only the part that opens the group, short enough for older versions of Splt too
        #expect(made(sato.id).join?.shareURL == shareURL)
        #expect(made(nil).groupJoin?.shareURL == shareURL)
        #expect(JoinInvite(url: try BalanceLink.url(for: made(sato.id))) == forHana)
        #expect(JoinInvite(url: try BalanceLink.url(for: made(nil))) == forAnyone)

        // and one an older version made is read, from the page and from its Join button
        #expect(JoinInvite(url: try BalanceLink.url(for: snapshot(.person, share: long))) == forHana)
        #expect(JoinInvite(url: try BalanceLink.url(for: snapshot(.everyone, share: long))) == forAnyone)
        #expect(JoinInvite(url: JoinInvite(shareURL: long, personID: PersonID(rawValue: hana), name: "Hana Sato").url) == forHana)
        #expect(JoinInvite(text: long.absoluteString) == forAnyone)
    }

    // MARK: The QR code

    @Test func aLongInviteStillGetsAQRCode() throws {
        for length in [2_331, 2_332, 2_953] {
            let code = try #require(QRCodeImage.make(from: String(repeating: "a", count: length)), "\(length)")
            #expect(code.size.width == code.size.height)
        }
        // longer than any QR code: the card says so instead
        #expect(QRCodeImage.make(from: String(repeating: "a", count: 2_954)) == nil)
    }
}
