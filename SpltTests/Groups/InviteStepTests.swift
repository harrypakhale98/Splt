import Foundation
import SpltCore
import Testing
@testable import Splt

/// Who the group screens say has the group, and the invite step after Create. Every one of them asks
/// the member status store, so these publish what sync would and check what each screen shows.
@MainActor
@Suite("Invite step and member status on the group screens")
struct InviteStepTests {
    private func shared(_ accepted: Set<String>, isOwner: Bool) -> GroupShareState {
        .shared(accepted: AcceptedParticipants(accepted), isOwner: isOwner)
    }

    /// A group made in the New Group sheet with Sam, a friend on Splt whose iCloud is known, and Hana,
    /// added by name. Only someone a share could recognise is ever said not to have joined yet.
    private func created(_ fixture: Fixture) throws -> (group: GroupID, hana: Person) {
        try fixture.services.people.claim(fixture.sam.id, cloudUserID: "_sam")
        let model = CreateGroupViewModel(services: fixture.services, defaultCurrencyCode: "USD")
        model.name = "Lisbon"
        model.toggle(fixture.sam)
        #expect(model.addMember(named: "Hana"))
        let group = try model.create()
        let memberIDs = try #require(try fixture.services.groups.group(id: group)).memberIDs
        let hana = try #require(try fixture.services.people.people(ids: memberIDs).first { $0.name == "Hana" })
        #expect(hana.isPlaceholder)
        return (group, hana)
    }

    // MARK: The step after Create

    @Test func aNewGroupListsFriendsOnSpltAndPeopleAddedByName() throws {
        let fixture = try Fixture()
        // a group made a moment ago has no zone in sync yet, and nothing else could have it
        fixture.services.memberStatus.publish([:], unlisted: .notShared)
        let (group, hana) = try created(fixture)
        // Sam as stored now, with the iCloud user `created` gave him
        let sam = try #require(try fixture.services.people.person(id: fixture.sam.id))
        let step = try #require(InviteStep(groupID: group, services: fixture.services, canInvite: true))
        #expect(step.waiting(in: fixture.services.memberStatus) == [sam, hana])
        #expect(fixture.services.memberStatus.status(of: sam, in: group) == .notJoinedYet)
        #expect(fixture.services.memberStatus.status(of: hana, in: group) == .notOnSplt)
    }

    @Test func withoutICloudCreateGoesStraightIntoTheGroup() throws {
        let fixture = try Fixture()
        fixture.services.memberStatus.publish([:], unlisted: .notShared)
        let (group, _) = try created(fixture)
        #expect(InviteStep(groupID: group, services: fixture.services, canInvite: false) == nil)
    }

    @Test func withNobodyWaitingCreateGoesStraightIntoTheGroup() throws {
        let fixture = try Fixture()
        fixture.services.memberStatus.publish([:], unlisted: .notShared)
        let model = CreateGroupViewModel(services: fixture.services, defaultCurrencyCode: "USD")
        model.name = "Just me"
        let group = try model.create()
        #expect(InviteStep(groupID: group, services: fixture.services, canInvite: true) == nil)
    }

    @Test func aPhoneThatCannotTellOnlyOffersPeopleAddedByName() throws {
        let fixture = try Fixture()
        // sync hasn't listed every zone yet, so it can't say who has a group it doesn't know
        fixture.services.memberStatus.publish([:], unlisted: .unknown)
        let (group, hana) = try created(fixture)
        let step = try #require(InviteStep(groupID: group, services: fixture.services, canInvite: true))
        #expect(step.waiting(in: fixture.services.memberStatus) == [hana])

        // and a group of friends only has nobody it can be sure about
        let model = CreateGroupViewModel(services: fixture.services, defaultCurrencyCode: "USD")
        model.name = "Friends"
        model.toggle(fixture.sam)
        model.toggle(fixture.priya)
        #expect(InviteStep(groupID: try model.create(), services: fixture.services, canInvite: true) == nil)
    }

    @Test func theStepFollowsWhatSyncLearnsWhileItShows() throws {
        let fixture = try Fixture()
        fixture.services.memberStatus.publish([:], unlisted: .notShared)
        let (group, hana) = try created(fixture)
        let step = try #require(InviteStep(groupID: group, services: fixture.services, canInvite: true))
        // Sam accepted the share, which this phone read after the step opened
        fixture.services.memberStatus.publish([group: shared(["_me", "_sam"], isOwner: true)], unlisted: .notShared)
        #expect(step.waiting(in: fixture.services.memberStatus) == [hana])
    }

    // MARK: Group Settings

    private func settings(_ fixture: Fixture) -> GroupSettingsViewModel {
        GroupSettingsViewModel(groupID: fixture.group.id, services: fixture.services, leftGroups: isolatedLeftGroups())
    }

    /// Who the invite sheet opened from Group Settings lists.
    private func waiting(_ fixture: Fixture) -> [String] {
        InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services).waiting.map(\.name)
    }

    /// The flat with Hana added by name and Sam's and Priya's iCloud known, on the phone of the person who owns it.
    private func flat() throws -> (fixture: Fixture, hana: Person) {
        let fixture = try Fixture()
        let hana = Person(name: "Hana", kind: .placeholder)
        try fixture.services.people.add(hana)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        try fixture.services.people.claim(fixture.sam.id, cloudUserID: "_sam")
        try fixture.services.people.claim(fixture.priya.id, cloudUserID: "_priya")
        return (fixture, hana)
    }

    @Test func memberRowsSayWhoHasTheGroup() throws {
        let (fixture, _) = try flat()
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_me", "_sam"], isOwner: true)], unlisted: .unknown)
        let model = settings(fixture)
        let statuses = model.memberRows.map { model.status(of: $0) }
        // you, Sam who accepted, Priya who hasn't, and Hana added by name, in the group's own order
        #expect(statuses == [.joined, .joined, .notJoinedYet, .notOnSplt])
        #expect(waiting(fixture) == ["Priya", "Hana"])
    }

    @Test func aPhoneThatCannotTellLabelsOnlyPeopleAddedByName() throws {
        let (fixture, _) = try flat()
        // a phone that joined someone else's group may not see everyone in its share
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_owner", "_me"], isOwner: false)], unlisted: .unknown)
        let model = settings(fixture)
        #expect(model.memberRows.map { model.status(of: $0) } == [.joined, .unknown, .unknown, .notOnSplt])
        #expect(waiting(fixture) == ["Hana"])
    }

    @Test func memberRowsFollowSyncWhileTheSheetIsOpen() throws {
        let (fixture, _) = try flat()
        let model = settings(fixture)
        #expect(model.memberRows.map { model.status(of: $0) } == [.joined, .unknown, .unknown, .notOnSplt])
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_me"], isOwner: true)], unlisted: .unknown)
        #expect(model.memberRows.map { model.status(of: $0) } == [.joined, .notJoinedYet, .notJoinedYet, .notOnSplt])
        #expect(waiting(fixture) == ["Sam", "Priya", "Hana"])
    }

    // MARK: The group screen

    /// With iCloud sync connected unless `connected` says otherwise.
    private func detail(_ fixture: Fixture, group: GroupID? = nil, connected: Bool = true) -> GroupDetailViewModel {
        GroupDetailViewModel(groupID: group ?? fixture.group.id, services: fixture.services, canInvite: { connected })
    }

    @Test func theGroupScreenCountsWhoHasJoined() throws {
        let (fixture, _) = try flat()
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_me", "_sam"], isOwner: true)], unlisted: .unknown)
        #expect(detail(fixture).joinedSummary == JoinedSummary(joined: 2, total: 4))
    }

    @Test func theLineHidesWhenThePhoneCannotTellForSomeone() throws {
        let (fixture, _) = try flat()
        let model = detail(fixture)
        // nothing from sync, as with iCloud off
        #expect(model.joinedSummary == nil)
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_owner", "_me", "_sam"], isOwner: false)], unlisted: .unknown)
        #expect(model.joinedSummary == nil)
        // and shows once the owner's phone reads the share, without opening the screen again
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_me", "_sam"], isOwner: true)], unlisted: .unknown)
        #expect(model.joinedSummary == JoinedSummary(joined: 2, total: 4))
    }

    @Test func theLineHidesOnceEveryoneHasJoined() throws {
        let fixture = try Fixture()
        try fixture.services.people.claim(fixture.sam.id, cloudUserID: "_sam")
        try fixture.services.people.claim(fixture.priya.id, cloudUserID: "_priya")
        fixture.services.memberStatus.publish(
            [fixture.group.id: shared(["_me", "_sam", "_priya"], isOwner: true)], unlisted: .unknown
        )
        #expect(detail(fixture).joinedSummary == nil)
    }

    @Test func theLineHidesWhileICloudSyncIsNotConnected() throws {
        // nobody could be invited, and a group of you and people added by name would say "1 of 3 joined"
        let (fixture, _) = try flat()
        fixture.services.memberStatus.publish([fixture.group.id: shared(["_me", "_sam"], isOwner: true)], unlisted: .unknown)
        #expect(detail(fixture, connected: false).joinedSummary == nil)
        fixture.services.memberStatus.publish([:], unlisted: .notShared)
        #expect(detail(fixture, connected: false).joinedSummary == nil)
        #expect(detail(fixture, connected: true).joinedSummary != nil)
    }

    @Test func aOneToOneGroupHasNoLine() throws {
        let fixture = try Fixture()
        try fixture.services.people.claim(fixture.sam.id, cloudUserID: "_sam")
        try fixture.services.people.claim(fixture.priya.id, cloudUserID: "_priya")
        let direct = SplitGroup(name: "Sam", currencyCode: "USD", kind: .friend, memberIDs: [fixture.me.id, fixture.sam.id])
        try fixture.services.groups.create(direct)
        fixture.services.memberStatus.publish([:], unlisted: .notShared)
        #expect(detail(fixture, group: direct.id).joinedSummary == nil)
        // a group of people on Splt that nobody else has yet does show it
        #expect(detail(fixture).joinedSummary == JoinedSummary(joined: 1, total: 3))
    }

    // MARK: Words

    @Test func theGroupChatInviteNoLongerAssumesEveryonePicksAName() throws {
        let (fixture, _) = try flat()
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
        #expect(model.message == "Hi everyone, join Flat on Splt to see who owes what and add expenses too. If it asks, pick your name. Joining needs an iPhone, but the link shows the balances on any phone.")
    }
}

@MainActor
@Suite("Design review fixes on the invite screens")
struct InviteDesignFixTests {
    @Test func theStepsButtonNamesTheOnePersonWaiting() throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana Sato", kind: .placeholder)
        #expect(InviteStep.primary(for: [])?.title == nil)
        let one = try #require(InviteStep.primary(for: [hana]))
        #expect(one.title == "Invite Hana")
        #expect(one.invitee == .person(hana))
        let more = try #require(InviteStep.primary(for: [fixture.sam, hana]))
        #expect(more.title == "Invite People")
        #expect(more.invitee == .everyone)
    }

    @Test func theSheetsDiscsUseTheGroupsColors() throws {
        let fixture = try Fixture()
        let model = InvitePersonModel(groupID: fixture.group.id, invitee: .everyone, services: fixture.services)
        #expect(model.memberIDs == fixture.group.memberIDs)
    }

    @Test func onlySomeoneAddedByNameIsToldTheyKeepWhatWasAdded() throws {
        let fixture = try Fixture()
        let hana = Person(name: "Hana Sato", kind: .placeholder)
        try fixture.services.people.add(hana)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        let byName = InvitePersonModel(groupID: fixture.group.id, invitee: .person(hana), services: fixture.services)
        #expect(byName.footer(sendsTo: nil) == "The link is made for Hana, so joining keeps everything already added for Hana Sato. Anyone with the link can join and add expenses.")
        let friend = InvitePersonModel(groupID: fixture.group.id, invitee: .person(fixture.sam), services: fixture.services)
        #expect(friend.footer(sendsTo: nil) == "The link is made for Sam. Anyone with the link can join and add expenses.")
        #expect(friend.footer(sendsTo: "sam@example.com") == "The link is made for Sam. Anyone with the link can join and add expenses. Send Invite writes to sam@example.com.")
    }
}
