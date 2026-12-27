import Foundation
import SpltCore
import Testing
@testable import Splt

/// Sharing that always has a link, or fails first.
private struct ReviewSharing: GroupSharing {
    static let link = URL(string: "https://www.icloud.com/share/0AbCdEfGhIjKlMnOpQrStUvWx")!
    var failure: SyncError?

    func inviteURL(for groupID: GroupID, groupName: String) async throws -> URL {
        if let failure { throw failure }
        return Self.link
    }
    func isInviteOnly(groupID: GroupID) async throws -> Bool { false }
    func leave(groupID: GroupID) async throws {}
    func isSharedByMe(groupID: GroupID) async -> Bool { true }
    func groupsSharedWithMe() async -> Set<GroupID> { [] }
    func groupsSharedByMe() async -> Set<GroupID> { [] }
}

@MainActor
@Suite("One-to-one groups")
struct DirectGroupTests {
    /// A group for two as the friend who joined it has it: stored under their own name.
    private func joined() throws -> (Fixture, SplitGroup) {
        let fixture = try Fixture()
        let direct = SplitGroup(name: "Me", currencyCode: "USD", kind: .friend, memberIDs: [fixture.sam.id, fixture.me.id])
        try fixture.services.groups.create(direct)
        return (fixture, direct)
    }

    @Test func groupSettingsNeitherAddsNorRemovesAnyone() throws {
        let (fixture, direct) = try joined()
        let model = GroupSettingsViewModel(groupID: direct.id, services: fixture.services, leftGroups: isolatedLeftGroups())
        #expect(model.isDirect)
        #expect(!model.addMember(named: "Priya"))
        #expect(!model.addMember(named: "Somebody New"))
        #expect(!model.addTypedMember("Priya"))
        model.addMember(fixture.priya)
        #expect(model.addLeftoverMember("Priya"))
        if let row = model.memberRows.first(where: { $0.person.id == fixture.sam.id }) { model.remove(row) }
        #expect(try fixture.services.groups.group(id: direct.id)?.memberIDs == [fixture.sam.id, fixture.me.id])
        #expect(try fixture.services.people.friends().count == 2)
    }

    @Test func itIsNeverTitledWithYourOwnName() throws {
        let (fixture, direct) = try joined()
        #expect(GroupDetailViewModel(groupID: direct.id, services: fixture.services).title == "Sam")
        #expect(GroupSettingsViewModel(
            groupID: direct.id, services: fixture.services, leftGroups: isolatedLeftGroups()
        ).title == "Sam")
        // any other group keeps its own
        #expect(GroupDetailViewModel(groupID: fixture.group.id, services: fixture.services).title == "Flat")
    }

    @Test func shareAsALinkNeverTellsTheFriendTheirOwnName() throws {
        let fixture = try Fixture()
        let direct = SplitGroup(name: "Sam", currencyCode: "USD", kind: .friend, memberIDs: [fixture.me.id, fixture.sam.id])
        func shared(_ group: SplitGroup) -> BalanceSnapshot {
            ShareBalanceLinkView.snapshot(
                group: group, me: fixture.me.id,
                people: [fixture.me.id: fixture.me, fixture.sam.id: fixture.sam, fixture.priya.id: fixture.priya],
                expenses: [], balances: nil, includesExpenses: false, now: fixture.clock.start, replyToken: nil, share: .notShared
            )
        }
        // the page shows "Shared expenses" for it, and knows it by the sender's name
        #expect(shared(direct).groupName == "Me")
        #expect(shared(direct).members.map(\.name).contains("Me"))
        #expect(shared(fixture.group).groupName == "Flat")
        let words = ShareBalanceLinkView.words(for: direct)
        #expect(!words.subject.contains("Sam"))
        #expect(!words.message.contains("Sam"))
        #expect(ShareBalanceLinkView.words(for: fixture.group).message == "What everyone owes in Flat, from Splt.")
    }

    @Test func invitePeopleFromItsSettingsIsForTheFriend() throws {
        let fixture = try Fixture()
        let direct = try DirectGroupResolver.group(with: fixture.sam.id, services: fixture.services)
        let model = InvitePersonModel(
            groupID: direct, invitee: .everyone, services: fixture.services, replies: BalanceReplyStore(defaults: isolatedDefaults())
        )
        #expect(model.invitee == .person(fixture.sam))
        #expect(model.title == "Invite Sam")
        #expect(!model.footer(sendsTo: nil).contains("group chat"))
    }
}

@MainActor
@Suite("Reply codes in invites")
struct InviteReplyTests {
    private func links(_ model: InvitePersonModel) async throws -> [BalanceSnapshot] {
        await model.load(using: ReviewSharing())
        guard case .ready(let links) = model.state else {
            Issue.record("not ready: \(model.state)")
            return []
        }
        return try [links.send, links.scan].map { try BalanceLink.snapshot(fromFragment: try #require($0.fragment)) }
    }

    @Test func aReplyToAnInviteOpensAndCanBeAdded() async throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        try fixture.addExpense("Dinner", cents: 3000)
        let store = BalanceReplyStore(defaults: isolatedDefaults(), now: { fixture.clock.start })

        for invitee in [Invitee.person(hana), .everyone] {
            let model = InvitePersonModel(groupID: fixture.group.id, invitee: invitee, services: fixture.services, replies: store)
            for snapshot in try await links(model) {
                let token = try #require(snapshot.replyToken)
                let author = try #require(snapshot.members.firstIndex { $0.name == "Hana" })
                var reply = BalanceReplyFormatTests.payment(from: author, to: snapshot.sharedBy)
                reply.token = token
                let review = ReplyReviewModel(fragment: try reply.fragment(), services: fixture.services, store: store, now: fixture.clock.start)
                guard case .ready(let proposal) = review.state else {
                    Issue.record("can't be added: \(review.state)")
                    continue
                }
                #expect(proposal.author.id == hana.id)
            }
        }
    }

    @Test func withRepliesOffNeitherTheLinkNorTheCodeLetsAnyoneSendAnythingBack() async throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        let store = BalanceReplyStore(defaults: isolatedDefaults(), now: { fixture.clock.start })
        func snapshots(_ model: InvitePersonModel) throws -> [BalanceSnapshot] {
            guard case .ready(let links) = model.state else { return [] }
            return try [links.send, links.scan].map { try BalanceLink.snapshot(fromFragment: try #require($0.fragment)) }
        }

        for invitee in [Invitee.person(hana), .everyone] {
            let model = InvitePersonModel(groupID: fixture.group.id, invitee: invitee, services: fixture.services, replies: store)
            // on each time, as for a balance link
            #expect(model.allowsReplies)
            let before = try await links(model)
            #expect(before.count == 2)
            #expect(before.allSatisfy { $0.replyToken != nil })

            // switched while the links are on the screen: they change without asking iCloud again
            model.allowsReplies = false
            let off = try snapshots(model)
            #expect(off.count == 2)
            #expect(off.allSatisfy { $0.replyToken == nil })
            // everything else about the invite is as it was
            #expect(off.map(\.join) == before.map(\.join))
            #expect(off.map(\.groupJoin) == before.map(\.groupJoin))
            #expect(off.map { $0.members.map(\.name) } == before.map { $0.members.map(\.name) })

            model.allowsReplies = true
            #expect(try snapshots(model).map(\.replyToken) == before.map(\.replyToken))
        }

        // off from the start: no code is made at all
        let empty = BalanceReplyStore(defaults: isolatedDefaults(), now: { fixture.clock.start })
        let quiet = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services, replies: empty)
        quiet.allowsReplies = false
        #expect(try await links(quiet).allSatisfy { $0.replyToken == nil })
    }

    @Test func anInviteMadeAfterSomeoneWasRemovedOrTheLinkClosedHasItsOwnCode() async throws {
        let fixture = try Fixture()
        let store = BalanceReplyStore(defaults: isolatedDefaults(), now: { fixture.clock.start })
        func token() async throws -> String {
            let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services, replies: store)
            return try #require(try await links(model).first?.replyToken)
        }
        func isAccepted(_ token: String) -> Bool {
            store.entry(for: token)?.isAccepted(afterRemoval: fixture.services.lastRemoval(in: fixture.group.id)) == true
        }
        let first = try await token()
        try fixture.services.groups.removeMember(fixture.priya.id, from: fixture.group.id)
        #expect(!isAccepted(first))
        let second = try await token()
        #expect(isAccepted(second))
        store.close(fixture.group.id)
        #expect(!isAccepted(second))
        let third = try await token()
        #expect(isAccepted(third))
        #expect(Set([first, second, third]).count == 3)
    }

    @Test func theCodesEndWhenSyncHearsThatTheLinkDid() async throws {
        let store = BalanceReplyStore(defaults: isolatedDefaults())
        let group = GroupID()
        let token = store.token(for: group, people: [PersonID()])
        let runtime = SyncRuntime(liveServices: { nil }, leftGroups: isolatedLeftGroups(), replies: store)
        runtime.linkEnded(in: group)
        #expect(store.entry(for: token)?.isAccepted(afterRemoval: nil) == false)
    }

    @Test func aNewInviteKeepsEarlierOnesOpenForReplies() async throws {
        let fixture = try Fixture()
        let store = BalanceReplyStore(defaults: isolatedDefaults(), now: { fixture.clock.start })
        func token() async throws -> String {
            let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services, replies: store)
            return try #require(try await links(model).first?.replyToken)
        }
        let first = try await token()
        // nothing changed, so it is the same code
        #expect(try await token() == first)
        try fixture.addExpense("Taxi")
        let second = try await token()
        #expect(second != first)
        #expect(store.entry(for: first)?.group == fixture.group.id.rawValue)
        #expect(store.entry(for: second)?.group == fixture.group.id.rawValue)
    }
}

@MainActor
@Suite("Inviting")
struct InviteWordsTests {
    @Test func anInviteThatFailedCanBeTriedAgain() async throws {
        let fixture = try Fixture()
        let model = InvitePersonModel(
            groupID: fixture.group.id, invitee: .everyone, services: fixture.services, replies: BalanceReplyStore(defaults: isolatedDefaults())
        )
        await model.load(using: ReviewSharing(failure: .notReady))
        #expect(model.state == .failed(SyncError.notReady.localizedDescription))
        await model.load(using: ReviewSharing())
        guard case .ready = model.state else {
            Issue.record("not ready: \(model.state)")
            return
        }
    }

    /// Whoever sends it, and whichever way the money goes.
    @Test func theWordsHoldForAnyoneWhoSendsOrGetsThem() throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana Sato", kind: .placeholder)
        try fixture.services.people.add(hana)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        for invitee in [Invitee.person(hana), .everyone] {
            let message = InvitePersonModel(groupID: fixture.group.id, invitee: invitee, services: fixture.services).message
            #expect(message.contains("who owes what"))
            #expect(!message.contains("I've added"))
            #expect(!message.contains("you owe"))
            // without an iPhone the link still opens the balances
            #expect(message.hasSuffix("Joining needs an iPhone, but the link shows the balances on any phone."))
        }
    }

    @Test func whyJoiningAsSomeoneFailedIsSaidToThePersonJoining() {
        for error in [MergeError.notAPlaceholder, .unknownPerson, .sharedRecord(1)] {
            let words = error.joiningMessage(as: "Hana")
            #expect(words.contains("Hana"))
            #expect(words != error.message)
        }
    }
}

@MainActor
@Suite("Your name before the first invite")
struct InviteNameQuestionTests {
    private func question(_ name: String? = nil) -> (InviteNameQuestion, AccountProfile) {
        let defaults = isolatedDefaults()
        let profile = AccountProfile(defaults: defaults, deviceName: "iPhone")
        if let name {
            profile.displayName = name
            profile.save()
        }
        return (InviteNameQuestion(profile: profile, defaults: defaults), profile)
    }

    @Test func someoneWithoutANameIsAskedOnceAndTheAnswerIsTheirs() throws {
        let services = try DataServices.inMemory()
        _ = try services.people.ensureMe(name: "You")
        let (question, profile) = question()
        #expect(question.isDue(services: services))
        question.answer("  Jamie ", services: services)
        #expect(!question.isDue(services: services))
        #expect(profile.effectiveName == "Jamie")
        #expect(try services.people.me()?.name == "Jamie")
    }

    @Test func notNowIsNotAskedAgain() throws {
        let services = try DataServices.inMemory()
        _ = try services.people.ensureMe(name: "You")
        let (question, _) = question()
        question.answer(nil, services: services)
        #expect(!question.isDue(services: services))
        #expect(try services.people.me()?.name == "You")
    }

    @Test func someoneWithANameIsNeverAsked() throws {
        // chosen on this phone
        let services = try DataServices.inMemory()
        _ = try services.people.ensureMe(name: "You")
        #expect(!question("Jamie").0.isDue(services: services))
        // or on another device, which synced here
        let other = try DataServices.inMemory()
        _ = try other.people.ensureMe(name: "Jamie")
        #expect(!question().0.isDue(services: other))
    }
}
