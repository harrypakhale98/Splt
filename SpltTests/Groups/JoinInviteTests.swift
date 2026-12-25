import Foundation
import SpltCore
import Synchronization
import Testing
@testable import Splt

@MainActor
@Suite("Invites made for one person")
struct JoinInviteTests {
    private let shareURL = URL(string: "https://www.icloud.com/share/0AbCdEfGhIjKlMnOp")!

    /// The flat, with Hana added by name and owing Sam. The person joining is new, so they are in
    /// no expense yet, as on a device that just joined.
    private func scene() throws -> (fixture: Fixture, hana: Person) {
        let fixture = try Fixture()
        let hana = Person(name: "Hana Sato", kind: .placeholder)
        try fixture.services.people.add(hana)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        try fixture.services.expenses.add(fixture.expense("Groceries", cents: 4000, paidBy: fixture.sam, splitBetween: [fixture.sam.id, hana.id]))
        return (fixture, hana)
    }

    private func snapshot(_ fixture: Fixture, inviting person: PersonID) throws -> BalanceSnapshot {
        let group = try #require(try fixture.services.groups.group(id: fixture.group.id))
        let people = try fixture.services.people.people(ids: group.memberIDs)
        return BalanceSnapshot(
            group: group, me: fixture.me.id,
            people: Dictionary(uniqueKeysWithValues: people.map { ($0.id, $0) }),
            expenses: try fixture.services.expenses.expenses(in: group.id),
            balances: try fixture.services.groups.balances(for: group.id),
            includesExpenses: true, now: fixture.clock.start, invite: (shareURL, person)
        )
    }

    // MARK: The link

    @Test func theLinkCarriesTheInviteAndWhoItIsFor() throws {
        let (fixture, hana) = try scene()
        let made = try snapshot(fixture, inviting: hana.id)
        let join = try #require(made.join)
        #expect(made.members[join.person].name == "Hana Sato")
        #expect(join.personID == hana.id.rawValue)
        #expect(join.shareURL == shareURL)

        let link = try BalanceLink.url(for: made)
        let read = try BalanceLink.snapshot(fromFragment: try #require(link.fragment))
        #expect(read == made)
    }

    @Test func aBalanceLinkStaysWithoutAnInvite() throws {
        let (fixture, _) = try scene()
        let group = try #require(try fixture.services.groups.group(id: fixture.group.id))
        let plain = BalanceSnapshot(
            group: group, me: fixture.me.id, people: [:], expenses: [], balances: nil,
            includesExpenses: false, now: fixture.clock.start
        )
        #expect(plain.join == nil)
        #expect(!(try BalanceLink.fragment(for: plain)).isEmpty)
        let link = try BalanceLink.url(for: plain)
        #expect(JoinInvite(url: link) == nil)
    }

    @Test func refusesAnInviteThatIsNotICloud() throws {
        let (fixture, hana) = try scene()
        var made = try snapshot(fixture, inviting: hana.id)
        made.join?.shareURL = URL(string: "https://evil.example/share/x")!
        #expect(throws: BalanceSnapshot.FormatError.invalid("join")) { try made.validate() }
        made.join?.shareURL = URL(string: "https://icloud.com.evil.example/x")!
        #expect(throws: BalanceSnapshot.FormatError.invalid("join")) { try made.validate() }
        made.join?.shareURL = shareURL
        made.join?.person = 99
        #expect(throws: BalanceSnapshot.FormatError.invalid("join")) { try made.validate() }
    }

    // MARK: Reading invites

    @Test func readsTheAppLinkAndThePageLink() throws {
        let (fixture, hana) = try scene()
        let expected = JoinInvite(shareURL: shareURL, personID: hana.id, name: "Hana Sato")

        #expect(JoinInvite(url: expected.url) == expected)
        #expect(DeepLink(url: expected.url) == .join(expected))
        #expect(DeepLink.join(expected).url == expected.url)

        let page = try BalanceLink.url(for: try snapshot(fixture, inviting: hana.id))
        #expect(JoinInvite(url: page) == expected)
    }

    /// One character can carry enough combining marks to stop the app when drawn. A name cut down to nothing is no name.
    @Test func aNameThatIsOneVeryLongCharacterIsDropped() {
        let long = "\u{0627}" + String(repeating: "\u{064E}", count: 11_000)
        let invite = JoinInvite(shareURL: shareURL, personID: PersonID(), name: long)

        #expect(invite.name == nil)
        #expect(invite.url.query()?.contains("name=") == false)
    }

    @Test func findsTheInviteInAPastedMessage() throws {
        let (fixture, hana) = try scene()
        let page = try BalanceLink.url(for: try snapshot(fixture, inviting: hana.id))
        let message = "Hi Hana, join Flat on Splt to see who owes what and add expenses too.\n\(page.absoluteString)"
        #expect(JoinInvite(text: message) == JoinInvite(shareURL: shareURL, personID: hana.id, name: "Hana Sato"))
        #expect(JoinInvite(text: "  \(page.absoluteString)  ") != nil)
        #expect(JoinInvite(text: "See you at dinner") == nil)
        #expect(JoinInvite(text: "https://example.com/Splt/b/#abc") == nil)
    }

    @Test func refusesAppLinksThatAreNotInvites() {
        let id = UUID().uuidString
        #expect(JoinInvite(url: URL(string: "splt://join?as=\(id)")!) == nil)
        #expect(JoinInvite(url: URL(string: "splt://join?share=https%3A%2F%2Fevil.example%2Fx&as=\(id)")!) == nil)
        #expect(JoinInvite(url: URL(string: "splt://join?share=https%3A%2F%2Fwww.icloud.com%2Fshare%2Fx&as=nope")!) == nil)
    }

    @Test func theRouterHandsTheInviteToSync() {
        let router = Router()
        router.present(.addExpense)
        let invite = JoinInvite(shareURL: shareURL, personID: PersonID(), name: "Hana")
        #expect(router.open(invite.url))
        #expect(router.pendingJoin == invite)
        #expect(router.sheet == nil)
    }

    // MARK: Joining as the person

    @Test func joiningTakesOverThePersonAddedByName() throws {
        let (fixture, hana) = try scene()
        let profile = AccountProfile(defaults: freshDefaults(), deviceName: "iPhone")
        let model = JoinGroupModel(
            claim: JoinClaim(group: fixture.group.id, person: hana.id), services: fixture.services, profile: profile
        )
        #expect(model.invited == hana)
        #expect(model.others.isEmpty)
        #expect(model.invitedLine == "You owe Sam \(usdAmount(2000).formatted())")

        model.join(as: hana)

        #expect(model.didJoin)
        #expect(model.errorMessage == nil)
        #expect(try fixture.services.people.person(id: hana.id) == nil)
        let members = try #require(try fixture.services.groups.group(id: fixture.group.id)).memberIDs
        #expect(!members.contains(hana.id))
        #expect(members.contains(fixture.me.id))
        // the fixture's profile was never named on this device, so it takes the name the group knows
        #expect(profile.displayName == "Hana Sato")
        #expect(try fixture.services.people.me()?.name == "Hana Sato")
    }

    @Test func listsTheOthersStillWaiting() throws {
        let (fixture, hana) = try scene()
        let ken = Person(name: "Ken", kind: .placeholder)
        try fixture.services.people.add(ken)
        try fixture.services.groups.addMember(ken.id, to: fixture.group.id)
        let model = JoinGroupModel(claim: JoinClaim(group: fixture.group.id, person: hana.id), services: fixture.services)
        #expect(model.others == [ken])
        #expect(!model.isEmpty)
    }

    @Test func nothingToAskOnceThePersonWasClaimed() throws {
        let (fixture, _) = try scene()
        let model = JoinGroupModel(claim: JoinClaim(group: fixture.group.id, person: PersonID()), services: fixture.services)
        #expect(model.invited == nil)
        #expect(model.others.map(\.name) == ["Hana Sato"])
        let settled = try Fixture()
        let empty = JoinGroupModel(claim: JoinClaim(group: settled.group.id, person: PersonID()), services: settled.services)
        #expect(empty.isEmpty)
    }

    @Test func joiningAFriendsDirectGroupIsCalledAfterWhoAddedYou() throws {
        let fixture = try Fixture()
        // on the joining phone: the friend who added you, and you as they typed your name
        let hardik = Person(name: "Hardik")
        let sam = Person(name: "Sam Lee", kind: .placeholder)
        try fixture.services.people.add(hardik)
        try fixture.services.people.add(sam)
        let direct = SplitGroup(name: "Sam Lee", currencyCode: "USD", kind: .friend, memberIDs: [hardik.id, sam.id])
        try fixture.services.groups.create(direct)
        let model = JoinGroupModel(claim: JoinClaim(group: direct.id, person: sam.id), services: fixture.services)
        #expect(model.groupName == "Hardik")
        #expect(model.invited == sam)
    }

    // MARK: A name someone has already joined as

    @Test func aNameSomeoneElseJoinedAsIsNotOffered() throws {
        let (fixture, hana) = try scene()
        // Ken's record still says "added by name", but an iCloud user has joined as Ken
        let ken = Person(name: "Ken", kind: .placeholder, claimedByCloudUserID: "_ken")
        try fixture.services.people.add(ken)
        try fixture.services.groups.addMember(ken.id, to: fixture.group.id)

        let asked = JoinGroupModel(claim: JoinClaim(group: fixture.group.id, person: nil), services: fixture.services)
        #expect(asked.others == [hana])
        // an invite made for Ken is for the person Ken now is, so nobody is offered
        let forKen = JoinGroupModel(claim: JoinClaim(group: fixture.group.id, person: ken.id), services: fixture.services)
        #expect(forKen.isEmpty)
        // and the group's screen is not told to ask
        let services = fixture.services
        let runtime = SyncRuntime(liveServices: { services }, leftGroups: isolatedLeftGroups())
        runtime.noteClaim(.person(ken.id), in: fixture.group.id)
        #expect(runtime.takeClaim(for: fixture.group.id) == nil)
        runtime.noteClaim(.person(hana.id), in: fixture.group.id)
        #expect(runtime.takeClaim(for: fixture.group.id) == .person(hana.id))

        // even asked directly, the merge is refused and Ken keeps what was added for him
        forKen.join(as: ken)
        #expect(!forKen.didJoin)
        #expect(forKen.errorMessage == "Someone has already joined as Ken. You're in the group under your own name.")
        #expect(try fixture.services.people.person(id: ken.id) != nil)
    }

    @Test func aNameYouJoinedAsYourselfIsStillOffered() throws {
        // on a second device, or after a reinstall: the name carries your own iCloud user
        let (fixture, _) = try scene()
        var me = fixture.me
        me.claimedByCloudUserID = "_me"
        try fixture.services.people.update(me)
        let mine = Person(name: "Me, as typed", kind: .placeholder, claimedByCloudUserID: "_me")
        try fixture.services.people.add(mine)
        try fixture.services.groups.addMember(mine.id, to: fixture.group.id)

        let model = JoinGroupModel(
            claim: JoinClaim(group: fixture.group.id, person: mine.id), services: fixture.services,
            profile: AccountProfile(defaults: freshDefaults(), deviceName: "iPhone")
        )
        #expect(model.invited == mine)
        let services = fixture.services
        let runtime = SyncRuntime(liveServices: { services }, leftGroups: isolatedLeftGroups())
        runtime.noteClaim(.person(mine.id), in: fixture.group.id)
        #expect(runtime.takeClaim(for: fixture.group.id) == .person(mine.id))

        model.join(as: mine)
        defer { ClaimedPlaceholders().forget(mine.id.rawValue) }
        #expect(model.didJoin)
        #expect(try fixture.services.people.person(id: mine.id) == nil)
    }

    @Test func aDirectGroupIsCalledAfterWhoAddedYouEvenWhenTheirRecordSaysAddedByName() throws {
        let fixture = try Fixture()
        // the friend who added you joined as a name once, and their record still has that kind
        let hardik = Person(name: "Hardik", kind: .placeholder, claimedByCloudUserID: "_hardik")
        let sam = Person(name: "Sam Lee", kind: .placeholder)
        try fixture.services.people.add(hardik)
        try fixture.services.people.add(sam)
        let direct = SplitGroup(name: "Sam Lee", currencyCode: "USD", kind: .friend, memberIDs: [hardik.id, sam.id])
        try fixture.services.groups.create(direct)
        let model = JoinGroupModel(claim: JoinClaim(group: direct.id, person: sam.id), services: fixture.services)
        #expect(model.groupName == "Hardik")
        #expect(model.invited == sam)
        #expect(model.others.isEmpty)
    }

    @Test func describesTheBalanceInOneLine() {
        let hana = PersonID(), maya = PersonID(), jonas = PersonID()
        let names = [maya: "Maya", jonas: "Jonas"]
        let owe = Debt(debtor: hana, creditor: maya, amount: usdAmount(15623))
        #expect(JoinGroupModel.line(for: hana, debts: [owe], names: names) == "You owe Maya \(usdAmount(15623).formatted())")
        let owed = Debt(debtor: jonas, creditor: hana, amount: usdAmount(500))
        #expect(JoinGroupModel.line(for: hana, debts: [owed], names: names) == "Jonas owes you \(usdAmount(500).formatted())")
        #expect(JoinGroupModel.line(for: hana, debts: [], names: names) == "Settled up")
        let twice = [owe, Debt(debtor: hana, creditor: jonas, amount: usdAmount(100))]
        #expect(JoinGroupModel.line(for: hana, debts: twice, names: names) == "You owe 2 people")
    }

    // MARK: One link for the group chat

    private func groupSnapshot(_ fixture: Fixture, waiting: [PersonID]) throws -> BalanceSnapshot {
        let group = try #require(try fixture.services.groups.group(id: fixture.group.id))
        let people = try fixture.services.people.people(ids: group.memberIDs)
        return BalanceSnapshot(
            group: group, me: fixture.me.id,
            people: Dictionary(uniqueKeysWithValues: people.map { ($0.id, $0) }),
            expenses: [], balances: nil, includesExpenses: false, now: fixture.clock.start,
            inviteEveryone: (shareURL, waiting)
        )
    }

    @Test func oneLinkCarriesEveryoneStillWaiting() throws {
        let (fixture, hana) = try scene()
        let ken = Person(name: "Ken", kind: .placeholder)
        try fixture.services.people.add(ken)
        try fixture.services.groups.addMember(ken.id, to: fixture.group.id)
        let made = try groupSnapshot(fixture, waiting: [hana.id, ken.id])
        let group = try #require(made.groupJoin)
        #expect(group.seats.map { made.members[$0.person].name } == ["Hana Sato", "Ken"])
        #expect(made.join == nil)

        let link = try BalanceLink.url(for: made)
        #expect(try BalanceLink.snapshot(fromFragment: try #require(link.fragment)) == made)
        // pasted, it joins and then asks who you are
        let invite = try #require(JoinInvite(url: link))
        #expect(invite.personID == nil)
        #expect(invite.name == nil)
        #expect(invite.joinAs == .askWho)
        #expect(JoinInvite(url: invite.url) == invite)
    }

    @Test func aGroupLinkWithNobodyWaitingIsForAnyone() throws {
        let (fixture, _) = try scene()
        let made = try groupSnapshot(fixture, waiting: [])
        #expect(made.groupJoin == BalanceSnapshot.GroupJoin(shareURL: shareURL, seats: []))
        let link = try BalanceLink.url(for: made)
        let fragment = try #require(link.fragment)
        #expect(try BalanceLink.snapshot(fromFragment: fragment) == made)

        // the page reads `k` as the iCloud link and an empty list, under the same version
        let packed = try #require(BalanceLink.data(base64URL: fragment))
        let json = try #require(try JSONSerialization.jsonObject(with: try BalanceLink.inflate(packed)) as? [String: Any])
        let key = try #require(json["k"] as? [Any])
        #expect(key.count == 2)
        #expect(key.first as? String == shareURL.absoluteString)
        #expect((key.last as? [Any])?.isEmpty == true)
        #expect(json["v"] as? Int == 1)

        // pasted, alone or in its message, it joins with nobody to take over
        for text in [link.absoluteString, "Join Flat on Splt to see who owes what and add expenses too.\n\(link.absoluteString)"] {
            let invite = try #require(JoinInvite(text: text))
            #expect(invite == JoinInvite(shareURL: shareURL, personID: nil))
        }
    }

    @Test func aGroupLinkStillNeedsAnICloudInvite() throws {
        let (fixture, _) = try scene()
        var made = try groupSnapshot(fixture, waiting: [])
        made.groupJoin?.shareURL = try #require(URL(string: "https://example.com/share/abc"))
        #expect(throws: BalanceSnapshot.FormatError.invalid("join")) { try made.validate() }
        made = try groupSnapshot(fixture, waiting: [fixture.sam.id])
        made.groupJoin?.seats[0].person = 99
        #expect(throws: BalanceSnapshot.FormatError.invalid("join")) { try made.validate() }
    }

    @Test func aGroupLinkAsksWhoYouAre() throws {
        let (fixture, hana) = try scene()
        let model = JoinGroupModel(claim: JoinClaim(group: fixture.group.id, person: nil), services: fixture.services)
        #expect(model.invited == nil)
        #expect(model.others == [hana])
    }

    // MARK: Names

    private func freshDefaults() -> UserDefaults {
        let name = "join-invite-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func someoneWithoutANameTakesTheInvitedOne() throws {
        let services = try DataServices.inMemory()
        let profile = AccountProfile(defaults: freshDefaults(), deviceName: "Hana's iPhone")
        // a name only suggested from the device doesn't count as chosen
        #expect(profile.hasName)
        #expect(!profile.hasChosenName)
        try profile.takeInvitedName("Hana Sato", people: services.people)
        #expect(profile.displayName == "Hana Sato")
        #expect(profile.hasChosenName)
        #expect(try services.people.me()?.name == "Hana Sato")
    }

    @Test func aChosenNameStays() throws {
        let services = try DataServices.inMemory()
        let profile = AccountProfile(defaults: freshDefaults(), deviceName: "iPhone")
        profile.displayName = "Hana"
        profile.save()
        try profile.takeInvitedName("Hana Sato", people: services.people)
        #expect(profile.displayName == "Hana")
    }

    @Test func theAppLinkCarriesTheName() {
        let id = PersonID()
        let invite = JoinInvite(shareURL: shareURL, personID: id, name: "  Hana Sato \n")
        #expect(invite.name == "Hana Sato")
        #expect(JoinInvite(url: invite.url)?.name == "Hana Sato")
        // a name without a person means nothing, so a group link carries none
        #expect(JoinInvite(shareURL: shareURL, personID: nil, name: "Hana").url.query()?.contains("name") == false)
    }

    // MARK: The Invite sheet

    private struct ICloudSharing: GroupSharing {
        let url: URL
        func inviteURL(for groupID: GroupID, groupName: String) async throws -> URL { url }
        func isInviteOnly(groupID: GroupID) async throws -> Bool { false }
        func leave(groupID: GroupID) async throws {}
        func isSharedByMe(groupID: GroupID) async -> Bool { true }
        func groupsSharedWithMe() async -> Set<GroupID> { [] }
        func groupsSharedByMe() async -> Set<GroupID> { [] }
    }

    @Test func theInviteSheetMakesASendLinkAndAShorterScanLink() async throws {
        let (fixture, hana) = try scene()
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .person(hana), services: fixture.services)
        await model.load(using: ICloudSharing(url: shareURL))
        guard case .ready(let links) = model.state else {
            Issue.record("not ready: \(model.state)")
            return
        }
        #expect(links.scan.absoluteString.count < links.send.absoluteString.count)
        #expect(JoinInvite(url: links.send)?.personID == hana.id)
        #expect(JoinInvite(url: links.scan)?.personID == hana.id)
        #expect(model.title == "Invite Hana")
        #expect(model.text(with: links.send).hasSuffix(links.send.absoluteString))
    }

    @Test func anInviteNamesSomeoneWhoLeftButPaidARecentExpense() async throws {
        let (fixture, hana) = try scene()
        let priya = Person(name: "Priya Shah", kind: .friend)
        try fixture.services.people.add(priya)
        try fixture.services.groups.addMember(priya.id, to: fixture.group.id)
        // Priya paid for something only she had, so she owes nothing and can leave
        try fixture.services.expenses.add(fixture.expense("Taxi", cents: 1500, paidBy: priya, splitBetween: [priya.id]))
        try fixture.services.groups.removeMember(priya.id, from: fixture.group.id)
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .person(hana), services: fixture.services)
        await model.load(using: ICloudSharing(url: shareURL))
        guard case .ready(let links) = model.state else {
            Issue.record("not ready: \(model.state)")
            return
        }
        let snapshot = try BalanceLink.snapshot(fromFragment: try #require(links.send.fragment))
        #expect(snapshot.members.contains { $0.name == "Priya Shah" })
        #expect(!snapshot.members.contains { $0.name == "Someone" })
    }

    @Test func inviteEveryoneListsWhoIsWaiting() async throws {
        let (fixture, hana) = try scene()
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
        #expect(model.waiting == [hana])
        #expect(model.title == "Invite People")
        await model.load(using: ICloudSharing(url: shareURL))
        guard case .ready(let links) = model.state else {
            Issue.record("not ready: \(model.state)")
            return
        }
        let invite = try #require(JoinInvite(url: links.send))
        #expect(invite.personID == nil)
    }

    @Test func anInviteWithNobodyWaitingAddressesNobody() async throws {
        let fixture = try Fixture()
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
        await model.load(using: ICloudSharing(url: shareURL))
        guard case .ready(let links) = model.state else {
            Issue.record("not ready: \(model.state)")
            return
        }
        #expect(model.waiting.isEmpty)
        #expect(model.title == "Invite People")
        #expect(model.message == "Join Flat on Splt to see who owes what and add expenses too. Joining needs an iPhone, but the link shows the balances on any phone.")
        #expect(model.footer(sendsTo: nil) == "Anyone with the link can join and add expenses.")
        for link in [links.send, links.scan] {
            #expect(JoinInvite(text: model.text(with: link)) == JoinInvite(shareURL: shareURL, personID: nil))
        }
    }

    @Test func withPeopleWaitingTheFooterAlsoSaysAnyoneCanJoin() throws {
        let (fixture, _) = try scene()
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
        #expect(model.footer(sendsTo: nil).hasPrefix("Send it to the group chat."))
        #expect(model.footer(sendsTo: nil).hasSuffix("Anyone with the link can join and add expenses."))
    }

    @Test func anInviteForAnyoneToADirectGroupIsForTheFriend() throws {
        let fixture = try Fixture()
        let direct = try DirectGroupResolver.group(with: fixture.sam.id, services: fixture.services)
        let model = InvitePersonModel(groupID: direct, invitee: .everyone, services: fixture.services)
        #expect(model.message == "Hi Sam, join me on Splt to see who owes what and add expenses too. Joining needs an iPhone, but the link shows the balances on any phone.")
    }

    // MARK: Who can join

    /// Sharing that counts how often the link was asked for, which is what opens a share.
    private final class CountingSharing: GroupSharing {
        private let url: URL
        private let inviteOnly: Bool
        private let checkFailure: SyncError?
        private let linkFailure: SyncError?
        private let asked = Mutex(0)

        init(url: URL, inviteOnly: Bool, checkFailure: SyncError? = nil, linkFailure: SyncError? = nil) {
            self.url = url
            self.inviteOnly = inviteOnly
            self.checkFailure = checkFailure
            self.linkFailure = linkFailure
        }

        var linkRequests: Int { asked.withLock { $0 } }

        func inviteURL(for groupID: GroupID, groupName: String) async throws -> URL {
            asked.withLock { $0 += 1 }
            if let linkFailure { throw linkFailure }
            return url
        }

        func isInviteOnly(groupID: GroupID) async throws -> Bool {
            if let checkFailure { throw checkFailure }
            return inviteOnly
        }

        func leave(groupID: GroupID) async throws {}
        func isSharedByMe(groupID: GroupID) async -> Bool { true }
        func groupsSharedWithMe() async -> Set<GroupID> { [] }
        func groupsSharedByMe() async -> Set<GroupID> { [] }
    }

    @Test func anInviteOnlyShareIsLeftAloneUntilTheOwnerAsks() async throws {
        let fixture = try Fixture()
        let sharing = CountingSharing(url: shareURL, inviteOnly: true)
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
        await model.load(using: sharing)
        #expect(model.state == .inviteOnly)
        #expect(sharing.linkRequests == 0)
        await model.openToAnyone(using: sharing)
        guard case .ready = model.state else {
            Issue.record("not ready: \(model.state)")
            return
        }
        #expect(sharing.linkRequests == 1)
    }

    @Test func aShareThatCannotBeCheckedIsNotOpened() async throws {
        let fixture = try Fixture()
        let sharing = CountingSharing(url: shareURL, inviteOnly: false, checkFailure: .notReady)
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
        await model.load(using: sharing)
        #expect(model.state == .failed(SyncError.notReady.localizedDescription))
        #expect(sharing.linkRequests == 0)
    }

    @Test func someoneWhoJoinedIsToldWhoToAskWhenTheLinkIsOff() async throws {
        let fixture = try Fixture()
        let sharing = CountingSharing(url: shareURL, inviteOnly: false, linkFailure: .linkNotOpen)
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
        await model.load(using: sharing)
        #expect(model.state == .failed("This group's invite link is off. Ask the person who shared the group to send the invite."))
    }

    @Test func notificationsAreAskedAboutOnlyAfterALinkWasReady() {
        let defaults = freshDefaults()
        #expect(NotificationAsk.shouldAsk(afterInviteWithLink: true, openedAnotherLink: false, defaults: defaults))
        #expect(!NotificationAsk.shouldAsk(afterInviteWithLink: false, openedAnotherLink: false, defaults: defaults))
        // a link closed the sheet, and what it opens is on its way
        #expect(!NotificationAsk.shouldAsk(afterInviteWithLink: true, openedAnotherLink: true, defaults: defaults))
        NotificationAsk.markAsked(defaults: defaults)
        #expect(!NotificationAsk.shouldAsk(afterInviteWithLink: true, openedAnotherLink: false, defaults: defaults))
    }

    @Test func aFriendsDirectInviteDoesNotNameTheGroupAfterThem() throws {
        let fixture = try Fixture()
        let sam = Person(name: "Sam Lee", kind: .placeholder)
        try fixture.services.people.add(sam)
        let direct = try DirectGroupResolver.group(with: sam.id, services: fixture.services)
        let model = InvitePersonModel(groupID: direct, invitee: .person(sam), services: fixture.services)
        #expect(model.groupName == "Me")
        #expect(!model.message.contains("to Sam"))
        #expect(model.message == "Hi Sam, join me on Splt to see who owes what and add expenses too. Joining needs an iPhone, but the link shows the balances on any phone.")
    }

    @Test func withoutICloudThereIsNothingToSend() async throws {
        let (fixture, hana) = try scene()
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .person(hana), services: fixture.services)
        await model.load(using: LocalGroupSharing())
        #expect(model.state == .needsICloud)
    }

    @Test func sendsStraightToTheNumberOrAddressTheyWereAddedWith() {
        #expect(InvitePersonModel.Recipient(contactHint: "+44 7700 900123") == .phone("+44 7700 900123"))
        #expect(InvitePersonModel.Recipient(contactHint: " hana@example.com ") == .email("hana@example.com"))
        #expect(InvitePersonModel.Recipient(contactHint: "Hana") == nil)
        #expect(InvitePersonModel.Recipient(contactHint: nil) == nil)
    }

    // MARK: Sync

    @Test func anInviteLinkWithoutICloudFailsCalmly() async throws {
        let runtime = SyncRuntime()
        var failures: [String] = []
        runtime.onInvitationFailed = { failures.append($0) }
        await runtime.start(services: try DataServices.inMemory())
        runtime.receive(ShareInvitation(shareURL: shareURL, claim: .person(PersonID())))
        #expect(await eventually { failures == ["iCloud sync isn't available in this build."] })
        #expect(runtime.takeClaim(for: GroupID()) == nil)
    }

    // MARK: A plain iCloud link

    private func runtime(_ fixture: Fixture) -> (SyncRuntime, Recorder<GroupID>) {
        let services = fixture.services
        let runtime = SyncRuntime(liveServices: { services }, leftGroups: isolatedLeftGroups())
        let opened = Recorder<GroupID>()
        runtime.onGroupJoined = { opened.append($0) }
        return (runtime, opened)
    }

    /// A plain iCloud link, opened from a message, a code or the system's sharing sheet, said nothing of
    /// who was joining. Someone the owner had added by name landed in the group as a second person.
    @Test func aPlainICloudLinkAsksWhoIsJoining() throws {
        let (fixture, hana) = try scene()
        let (runtime, opened) = runtime(fixture)
        #expect(JoinAs.fromSystem == .askWho)

        // what the scene delegate hands over, once iCloud took the invitation
        runtime.accepted(.fromSystem, in: fixture.group.id, asOwner: false)

        #expect(opened.values == [fixture.group.id])
        let invitedAs = try #require(runtime.takeClaim(for: fixture.group.id))
        let claim = try #require(JoinClaim.asking(invitedAs, in: fixture.group.id, services: fixture.services))
        #expect(claim == JoinClaim(group: fixture.group.id, person: nil))
        let model = JoinGroupModel(claim: claim, services: fixture.services)
        #expect(model.invited == nil)
        #expect(model.others == [hana])
        // asked once
        #expect(runtime.takeClaim(for: fixture.group.id) == nil)
    }

    /// Most groups have nobody added by name. Joining one must not open a sheet with no one to pick,
    /// and what follows a join with nothing to ask, the question about notifications, comes instead.
    @Test func aPlainICloudLinkAsksNothingWhenNobodyIsWaiting() throws {
        let fixture = try Fixture()
        let (runtime, opened) = runtime(fixture)
        runtime.accepted(.fromSystem, in: fixture.group.id, asOwner: false)
        #expect(opened.values == [fixture.group.id])
        let invitedAs = try #require(runtime.takeClaim(for: fixture.group.id))
        #expect(JoinClaim.asking(invitedAs, in: fixture.group.id, services: fixture.services) == nil)

        // the same for an invite made for someone who was claimed since, and for a group that is not here
        #expect(JoinClaim.asking(.person(PersonID()), in: fixture.group.id, services: fixture.services) == nil)
        #expect(JoinClaim.asking(.askWho, in: GroupID(), services: fixture.services) == nil)
        // and for one whose only name added by hand another iCloud user has joined as
        let ken = Person(name: "Ken", kind: .placeholder, claimedByCloudUserID: "_ken")
        try fixture.services.people.add(ken)
        try fixture.services.groups.addMember(ken.id, to: fixture.group.id)
        #expect(JoinClaim.asking(.askWho, in: fixture.group.id, services: fixture.services) == nil)
    }

    @Test func anInviteForOnePersonStillPutsThemFirst() throws {
        let (fixture, hana) = try scene()
        #expect(JoinClaim.asking(.person(hana.id), in: fixture.group.id, services: fixture.services)
            == JoinClaim(group: fixture.group.id, person: hana.id))
        // someone else had been claimed, and Hana is still waiting: the others are offered, as before
        let gone = PersonID()
        #expect(JoinClaim.asking(.person(gone), in: fixture.group.id, services: fixture.services)
            == JoinClaim(group: fixture.group.id, person: gone))
    }

    /// The person who shared the group opened their own link, to try it or by mistake.
    @Test func theOwnerOpeningTheirOwnLinkIsAskedNothing() throws {
        let (fixture, _) = try scene()
        let (runtime, opened) = runtime(fixture)
        runtime.accepted(.fromSystem, in: fixture.group.id, asOwner: true)
        #expect(opened.values == [fixture.group.id])
        #expect(runtime.takeClaim(for: fixture.group.id) == nil)
    }

    /// The owner had added them as themselves, which the group's activity says, so there is nobody for
    /// them to become, whichever link they opened.
    @Test func someoneTheGroupListedBecauseTheOwnerAddedThemIsNotAskedAfterAPlainLink() throws {
        let (fixture, _) = try scene()
        let (runtime, _) = runtime(fixture)
        runtime.noteJoinedAsThemselves(in: fixture.group.id)
        runtime.accepted(.fromSystem, in: fixture.group.id, asOwner: false)
        #expect(runtime.takeClaim(for: fixture.group.id) == nil)
    }

    @Test func aClaimIsTakenOnce() {
        let runtime = SyncRuntime(liveServices: { nil })
        let group = GroupID(), person = PersonID()
        runtime.noteClaim(.person(person), in: group)
        #expect(runtime.takeClaim(for: group) == .person(person))
        #expect(runtime.takeClaim(for: group) == nil)
    }
}
