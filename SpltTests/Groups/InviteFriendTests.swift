import Foundation
import SpltCore
import Testing
@testable import Splt

/// Invites for a friend who is already on Splt: they are waiting like someone added by name, but they
/// join as themselves and never take anybody over.
@MainActor
@Suite("Invites for a friend already on Splt")
struct InviteFriendTests {
    private let shareURL = URL(string: "https://www.icloud.com/share/0AbCdEfGhIjKlMnOp")!

    /// The fixture's flat, with Sam and Priya as this phone knows friends on Splt: by their iCloud users.
    @MainActor
    private struct Flat {
        let base: Fixture
        let sam: Person
        let priya: Person

        var services: DataServices { base.services }
        var group: SplitGroup { base.group }
        var me: Person { base.me }
        var clock: TestClock { base.clock }
    }

    /// The flat on its owner's phone: Sam and Priya are friends on Splt, Ruchi too and she has joined,
    /// and Hana was added by name.
    private func scene() throws -> (fixture: Flat, ruchi: Person, hana: Person) {
        let base = try Fixture()
        var sam = base.sam, priya = base.priya
        sam.claimedByCloudUserID = "_sam"
        priya.claimedByCloudUserID = "_priya"
        try base.services.people.update(sam)
        try base.services.people.update(priya)
        let fixture = Flat(base: base, sam: sam, priya: priya)
        let ruchi = Person(id: CloudIdentity.personID(forUserRecordName: "_ruchi"), name: "Ruchi", kind: .friend)
        let hana = Person(name: "Hana Sato", kind: .placeholder)
        for person in [ruchi, hana] {
            try fixture.services.people.add(person)
            try fixture.services.groups.addMember(person.id, to: fixture.group.id)
        }
        return (fixture, ruchi, hana)
    }

    private func shared(_ accepted: Set<String>, isOwner: Bool) -> GroupShareState {
        .shared(accepted: AcceptedParticipants(accepted), isOwner: isOwner)
    }

    private struct ICloudSharing: GroupSharing {
        let url: URL
        var onInvite: @MainActor @Sendable () -> Void = {}
        func inviteURL(for groupID: GroupID, groupName: String) async throws -> URL {
            await onInvite()
            return url
        }
        func isInviteOnly(groupID: GroupID) async throws -> Bool { false }
        func leave(groupID: GroupID) async throws {}
        func isSharedByMe(groupID: GroupID) async -> Bool { true }
        func groupsSharedWithMe() async -> Set<GroupID> { [] }
        func groupsSharedByMe() async -> Set<GroupID> { [] }
    }

    private func links(_ model: InvitePersonModel, sharing: ICloudSharing? = nil) async throws -> InvitePersonModel.Links {
        await model.load(using: sharing ?? ICloudSharing(url: shareURL))
        guard case .ready(let links) = model.state else {
            Issue.record("not ready: \(model.state)")
            throw CancellationError()
        }
        return links
    }

    // MARK: Who is waiting

    @Test func onTheOwnersPhoneFriendsWhoHaveNotJoinedAreWaitingToo() throws {
        let (fixture, _, hana) = try scene()
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_me", "_ruchi"], isOwner: true)], unlisted: .unknown)
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
        // in the group's own order, without you and without Ruchi, who has it
        #expect(model.waiting == [fixture.sam, fixture.priya, hana])
    }

    @Test func aGroupNobodyElseHasYetHasEveryoneWaiting() throws {
        let (fixture, ruchi, hana) = try scene()
        // made a moment ago on this phone, so sync has no zone for it
        fixture.services.memberStatus.publish([:], unlisted: .notShared)
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
        #expect(model.waiting == [fixture.sam, fixture.priya, ruchi, hana])
    }

    /// A friend record from an older version: a real person with no iCloud user and an id no iCloud user
    /// could have. No share can ever show they joined, so the owner's phone does not call them waiting.
    @Test func aFriendNoShareCouldEverMatchIsNotListedAsWaiting() throws {
        let (fixture, ruchi, hana) = try scene()
        let old = Person(name: "Dev", kind: .friend)
        try fixture.services.people.add(old)
        try fixture.services.groups.addMember(old.id, to: fixture.group.id)
        for state in [shared(["_me", "_ruchi"], isOwner: true), .notShared] {
            fixture.services.memberStatus.publish([fixture.group.id: state], unlisted: .unknown)
            let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
            #expect(!model.waiting.contains(old))
            #expect(fixture.services.memberStatus.status(of: old, in: fixture.group.id) == .unknown)
            #expect(model.waiting.contains(fixture.sam) && model.waiting.contains(hana))
            // and with someone nobody can speak for, no count of who has joined is given
            let members = [fixture.me, fixture.sam, fixture.priya, ruchi, hana, old]
            #expect(fixture.services.memberStatus.summary(of: members, in: fixture.group.id) == nil)
        }
    }

    @Test func aPhoneThatCannotTellOnlyListsPeopleAddedByName() throws {
        let (fixture, _, hana) = try scene()
        // nothing from sync, as with iCloud off
        #expect(InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services).waiting == [hana])
        // a phone that joined the group may not see everyone in its share
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_owner", "_me"], isOwner: false)], unlisted: .notShared)
        #expect(InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services).waiting == [hana])
    }

    @Test func makingTheInviteCanBeWhenThisPhoneLearnsWhoHasJoined() async throws {
        let (fixture, _, hana) = try scene()
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
        #expect(model.waiting == [hana])
        let status = fixture.services.memberStatus
        let group = fixture.group.id
        let state = shared(["_me", "_ruchi"], isOwner: true)
        // making the invite makes or reads the share
        let sharing = ICloudSharing(url: shareURL) { status.publish([group: state], unlisted: .unknown) }
        let made = try await links(model, sharing: sharing)
        #expect(model.waiting == [fixture.sam, fixture.priya, hana])
        let snapshot = try BalanceLink.snapshot(fromFragment: try #require(made.send.fragment))
        #expect(snapshot.groupJoin?.seats.map { snapshot.members[$0.person].name } == ["Sam", "Priya", "Hana Sato"])
    }

    // MARK: The links

    @Test func oneLinkForTheGroupChatHasASeatForEachFriendWaiting() async throws {
        let (fixture, _, hana) = try scene()
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_me", "_ruchi"], isOwner: true)], unlisted: .unknown)
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
        let made = try await links(model)
        for link in [made.send, made.scan] {
            let snapshot = try BalanceLink.snapshot(fromFragment: try #require(link.fragment))
            let seats = try #require(snapshot.groupJoin).seats
            #expect(seats.map { snapshot.members[$0.person].name } == ["Sam", "Priya", "Hana Sato"])
            // only the name nobody has joined as has an id to take over
            #expect(seats.map(\.personID) == [nil, nil, hana.id.rawValue])
            #expect(JoinInvite(url: link)?.joinAs == .askWho)
        }
    }

    @Test func anInviteForAFriendSaysWhoItIsForWithoutTheirID() async throws {
        let (fixture, _, _) = try scene()
        fixture.services.memberStatus.publish([fixture.group.id: .notShared], unlisted: .unknown)
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .person(fixture.sam), services: fixture.services)
        #expect(model.title == "Invite Sam")
        let made = try await links(model)
        for link in [made.send, made.scan] {
            // the page still shows whose invite it is, by their place in the list
            let snapshot = try BalanceLink.snapshot(fromFragment: try #require(link.fragment))
            let join = try #require(snapshot.join)
            #expect(snapshot.members[join.person].name == "Sam")
            #expect(join.personID == nil)
            // and the app joins them as themselves: the group knows them when they arrive
            let invite = try #require(JoinInvite(url: link))
            #expect(invite.personID == nil)
            #expect(invite.name == nil)
            #expect(invite.joinAs == .askWho)
            #expect(invite.url.query()?.contains("as=") == false)
        }
    }

    /// The Join button on the invite page opens Splt with whatever id the link carried.
    @Test func theIDThatStandsInForNoneIsReadAsNone() throws {
        let share = try #require(shareURL.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let opened = try #require(URL(string: "splt://join?share=\(share)&as=00000000-0000-0000-0000-000000000000&name=Sam"))
        let invite = try #require(JoinInvite(url: opened))
        #expect(invite.shareURL == shareURL)
        #expect(invite.personID == nil)
        #expect(invite.name == nil)
        #expect(invite.joinAs == .askWho)
        #expect(BalanceSnapshot.Join.noID.uuidString == "00000000-0000-0000-0000-000000000000")
    }

    // MARK: What a link gives away

    /// What a link unpacks to, which has to be all there is after its `#`.
    private func contents(of link: URL) throws -> String {
        let fragment = try #require(link.fragment)
        let json = try BalanceLink.inflate(try #require(BalanceLink.data(base64URL: fragment)))
        #expect(try BalanceLink.base64URL(BalanceLink.deflate(json)) == fragment, "the link holds more than its contents")
        return try #require(String(data: json, encoding: .utf8))
    }

    /// Everything a link says: its address, and what the text after the `#` unpacks to. That text itself is left
    /// out, because it is packed and made of letters and `_`, so it spells a short name like `_me` by chance.
    private func words(in link: URL) throws -> String {
        var address = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false))
        address.fragment = nil
        let shown = try #require(address.string)
        return try [shown, #require(shown.removingPercentEncoding), contents(of: link)].joined(separator: "\n")
    }

    /// Every id in a link's contents, whatever key it sits under.
    private func ids(in link: URL) throws -> Set<UUID> {
        let json = try contents(of: link)
        let shape = /[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/
        return Set(try json.matches(of: shape).map { try #require(UUID(uuidString: String($0.output))) })
    }

    /// A friend's id is made from their iCloud user, so it is the same in every group and on every phone.
    /// A link can be forwarded and read without joining, so two links carrying it would tie one person
    /// across groups. Only someone added by name, whose id is random, has it in a link, and only an invite does.
    @Test func noLinkCarriesTheIDOfAnyoneOnSplt() async throws {
        let (fixture, ruchi, hana) = try scene()
        let services = fixture.services
        // Maya is known by her iCloud user, and Leo joined as a name someone had added
        let maya = Person(id: CloudIdentity.personID(forUserRecordName: "_maya"), name: "Maya", kind: .friend, claimedByCloudUserID: "_maya")
        let leo = Person(name: "Leo", kind: .placeholder, claimedByCloudUserID: "_leo")
        for person in [maya, leo] {
            try services.people.add(person)
            try services.groups.addMember(person.id, to: fixture.group.id)
        }
        let items = [
            SplitItem(name: "Pizza", amount: usdAmount(2000), assignees: [fixture.me.id, maya.id, hana.id]),
            SplitItem(name: "Wine", amount: usdAmount(1000), assignees: [ruchi.id, leo.id, fixture.sam.id])
        ]
        try services.expenses.add(Expense(
            groupID: fixture.group.id, title: "Dinner", total: usdAmount(3000), date: fixture.clock.start,
            paidBy: maya.id, split: .itemized(ItemizedSplit(items: items))
        ))
        try services.expenses.add(fixture.base.expense("Taxi", cents: 1200, paidBy: fixture.priya))
        // the owner's phone: nobody but Ruchi has joined, so everyone else is waiting
        services.memberStatus.publish([fixture.group.id: shared(["_me", "_ruchi"], isOwner: true)], unlisted: .unknown)
        let onSplt = [fixture.me, fixture.sam, fixture.priya, ruchi, maya, leo]

        var made: [(kind: String, link: URL, allowed: Set<UUID>)] = []
        for person in [fixture.sam, maya, leo] {
            let model = InvitePersonModel(groupID: fixture.group.id, invitee: .person(person), services: services)
            let links = try await links(model)
            made += [("invite for \(person.name)", links.send, []), ("invite for \(person.name), QR", links.scan, [])]
        }
        let forHana = try await links(InvitePersonModel(groupID: fixture.group.id, invitee: .person(hana), services: services))
        made += [("invite for Hana", forHana.send, [hana.id.rawValue]), ("invite for Hana, QR", forHana.scan, [hana.id.rawValue])]
        let everyone = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: services)
        let forEveryone = try await links(everyone)
        #expect(Set(everyone.waiting.map(\.id)) == [fixture.sam.id, fixture.priya.id, maya.id, leo.id, hana.id])
        made += [("invite for everyone", forEveryone.send, [hana.id.rawValue]), ("invite for everyone, QR", forEveryone.scan, [hana.id.rawValue])]

        // balance links, with and without expenses and a reply code
        let group = try #require(try services.groups.group(id: fixture.group.id))
        let people = Dictionary(uniqueKeysWithValues: try services.people.allPeople().map { ($0.id, $0) })
        for (expenses, token) in [(true, "Qm9vdHN0cmFwUmVwbHlDb2Rl"), (true, nil), (false, nil)] {
            let snapshot = BalanceSnapshot(
                group: group, me: fixture.me.id, people: people,
                expenses: try services.expenses.expenses(in: group.id),
                balances: try services.groups.balances(for: group.id),
                includesExpenses: expenses, now: fixture.clock.start, replyToken: token,
                share: services.memberStatus.share(for: group.id)
            )
            made.append(("balance link", try BalanceLink.url(for: snapshot), []))
        }

        #expect(made.count == 13)
        for (kind, link, allowed) in made {
            // the id that stands in for none is nobody's
            let found = try ids(in: link).subtracting([BalanceSnapshot.Join.noID])
            #expect(found == allowed, "\(kind) carries \(found)")
            for person in onSplt {
                #expect(!found.contains(person.id.rawValue), "\(kind) carries the id of \(person.name)")
            }
            // nor is an iCloud user named, in the link or in what it unpacks to
            let text = try words(in: link)
            for user in ["_maya", "_leo", "_ruchi", "_me", "_sam", "_priya"] {
                #expect(!text.contains(user), "\(kind) names the iCloud user \(user)")
            }
        }
    }

    /// What the page hands to Splt is built from the link alone, so it can carry no more than the link does.
    @Test func joiningFromALinkForAFriendNeverSendsTheirID() async throws {
        let (fixture, _, hana) = try scene()
        fixture.services.memberStatus.publish([fixture.group.id: .notShared], unlisted: .unknown)
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
        let made = try await links(model)
        let snapshot = try BalanceLink.snapshot(fromFragment: try #require(made.send.fragment))
        let seats = try #require(snapshot.groupJoin).seats
        #expect(seats.count == 4)
        for seat in seats {
            // as the page does when someone picks their name: the same invite, for that seat
            var picked = snapshot
            picked.groupJoin = nil
            picked.join = BalanceSnapshot.Join(shareURL: shareURL, person: seat.person, personID: seat.personID)
            let invite = try #require(JoinInvite(url: try BalanceLink.url(for: picked)))
            let isHana = snapshot.members[seat.person].name == "Hana Sato"
            #expect(invite.personID == (isHana ? hana.id : nil))
            #expect(invite.joinAs == (isHana ? .person(hana.id) : .askWho))
            #expect((invite.url.query() ?? "").contains("as=") == isHana)
        }
    }

    // MARK: Joining

    /// The same flat on the phone of a friend who just joined it. `fixture.me` is that friend.
    private func joined() throws -> (fixture: Fixture, hana: Person) {
        let fixture = try Fixture()
        let hana = Person(name: "Hana Sato", kind: .placeholder)
        try fixture.services.people.add(hana)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        try fixture.services.expenses.add(fixture.expense("Groceries", cents: 4000, paidBy: fixture.sam, splitBetween: [fixture.sam.id, hana.id]))
        return (fixture, hana)
    }

    @Test func anInviteMadeForYouAsYouAreOffersNobodyToTakeOver() throws {
        let (fixture, hana) = try joined()
        let model = JoinGroupModel(claim: JoinClaim(group: fixture.group.id, person: fixture.me.id), services: fixture.services)
        #expect(model.invited == nil)
        #expect(model.others.isEmpty)
        #expect(model.isEmpty)
        // Hana is still there for whoever she is
        #expect(try fixture.services.people.person(id: hana.id) == hana)
    }

    @Test func anInviteMadeForAnotherFriendOnSpltOffersNobodyEither() throws {
        let (fixture, _) = try joined()
        // Sam's own invite, opened by someone else: it was never about a person added by name
        let model = JoinGroupModel(claim: JoinClaim(group: fixture.group.id, person: fixture.sam.id), services: fixture.services)
        #expect(model.isEmpty)
    }

    @Test func anInviteMadeForSomeoneAddedByNameStillOffersThem() throws {
        let (fixture, hana) = try joined()
        let model = JoinGroupModel(claim: JoinClaim(group: fixture.group.id, person: hana.id), services: fixture.services)
        #expect(model.invited == hana)
        // and the group chat link still asks someone the group did not know
        let asked = JoinGroupModel(claim: JoinClaim(group: fixture.group.id, person: nil), services: fixture.services)
        #expect(asked.others == [hana])
    }

    // MARK: What the group's screen is told

    private func runtime(_ fixture: Fixture) -> SyncRuntime {
        let services = fixture.services
        return SyncRuntime(liveServices: { services }, leftGroups: isolatedLeftGroups())
    }

    @Test func aFriendInvitedAsThemselvesIsNotAskedWhoTheyAre() throws {
        let (fixture, _) = try joined()
        let runtime = runtime(fixture)
        // the friend opened their own invite
        runtime.noteClaim(.person(fixture.me.id), in: fixture.group.id)
        #expect(runtime.takeClaim(for: fixture.group.id) == nil)
        // or someone else opened it
        runtime.noteClaim(.person(fixture.sam.id), in: fixture.group.id)
        #expect(runtime.takeClaim(for: fixture.group.id) == nil)
    }

    @Test func someoneInvitedByNameIsStillAsked() throws {
        let (fixture, hana) = try joined()
        let runtime = runtime(fixture)
        runtime.noteClaim(.person(hana.id), in: fixture.group.id)
        #expect(runtime.takeClaim(for: fixture.group.id) == .person(hana.id))
        #expect(runtime.takeClaim(for: fixture.group.id) == nil)

        // the group already had them, perhaps from an earlier join as someone new: the invite is still for Hana
        runtime.noteJoinedAsThemselves(in: fixture.group.id)
        runtime.noteClaim(.person(hana.id), in: fixture.group.id)
        #expect(runtime.takeClaim(for: fixture.group.id) == .person(hana.id))

        // someone already claimed, whose record is gone, is asked about the others as before
        let gone = PersonID()
        runtime.noteClaim(.person(gone), in: fixture.group.id)
        #expect(runtime.takeClaim(for: fixture.group.id) == .person(gone))
    }

    @Test func aFriendTheGroupAlreadyListedIsNotAskedAfterTheGroupChatLink() throws {
        let (fixture, _) = try joined()
        let runtime = runtime(fixture)
        runtime.noteClaim(.askWho, in: fixture.group.id)
        runtime.noteJoinedAsThemselves(in: fixture.group.id)
        #expect(runtime.takeClaim(for: fixture.group.id) == nil)

        // that was about one invitation: the next one to a group that does not list them asks
        runtime.noteClaim(.askWho, in: fixture.group.id)
        #expect(runtime.takeClaim(for: fixture.group.id) == .askWho)
    }

    @Test func itDoesNotMatterWhichComesFirstTheInviteOrTheGroup() throws {
        let (fixture, _) = try joined()
        let runtime = runtime(fixture)
        // a slow fetch: the group, and that it listed them, arrives after the invitation was answered
        runtime.noteJoinedAsThemselves(in: fixture.group.id)
        runtime.noteClaim(.askWho, in: fixture.group.id)
        #expect(runtime.takeClaim(for: fixture.group.id) == nil)
        // a group opened with no invite waiting forgets it too
        runtime.noteJoinedAsThemselves(in: fixture.group.id)
        #expect(runtime.takeClaim(for: fixture.group.id) == nil)
        runtime.noteClaim(.askWho, in: fixture.group.id)
        #expect(runtime.takeClaim(for: fixture.group.id) == .askWho)
    }
}
