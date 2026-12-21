import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Member status")
struct MemberStatusTests {
    private let me = Person(id: CloudIdentity.personID(forUserRecordName: "_me"), name: "Me", kind: .me, claimedByCloudUserID: "_me")
    private let owner = Person(id: CloudIdentity.personID(forUserRecordName: "_owner"), name: "Olu", kind: .friend)
    private let sam = Person(id: CloudIdentity.personID(forUserRecordName: "_sam"), name: "Sam", kind: .friend)
    private let priya = Person(id: CloudIdentity.personID(forUserRecordName: "_priya"), name: "Priya", kind: .friend)
    private let hana = Person(name: "Hana", kind: .placeholder)

    private func shared(_ accepted: Set<String>, isOwner: Bool) -> GroupShareState {
        .shared(accepted: AcceptedParticipants(accepted), isOwner: isOwner)
    }

    private var everyState: [GroupShareState] {
        [.unknown, .notShared, shared([], isOwner: true), shared(["_me", "_sam"], isOwner: true), shared(["_owner"], isOwner: false)]
    }

    // MARK: The rule

    @Test func youHaveAlwaysJoined() {
        for state in everyState {
            #expect(MemberStatus.of(me, share: state) == .joined)
        }
        // also before iCloud gave this phone's profile its id
        let local = Person(name: "Me", kind: .me)
        #expect(MemberStatus.of(local, share: shared(["_someone"], isOwner: false)) == .joined)
    }

    @Test func someoneAddedByNameIsNeverOnSplt() {
        for state in everyState {
            #expect(MemberStatus.of(hana, share: state) == .notOnSplt)
        }
    }

    @Test func theOwnerHasJoinedOnAPhoneThatJoinedTheirGroup() {
        // the share lists the owner without saying they accepted anything
        let reading = ShareReading(
            participants: [
                ParticipantSnapshot(userRecordName: "_owner", displayName: nil, contactHints: [], isCurrentUser: false, hasJoined: false, isOwner: true),
                ParticipantSnapshot(userRecordName: nil, displayName: nil, contactHints: [], isCurrentUser: true, hasJoined: true),
            ],
            isOwner: false, myUserRecordName: "_me", modifiedAt: nil
        )
        #expect(reading.accepted == ["_owner", "_me"])
        #expect(MemberStatus.of(owner, share: reading.state) == .joined)
    }

    @Test func aFriendWhoAcceptedHasJoined() {
        #expect(MemberStatus.of(sam, share: shared(["_me", "_sam"], isOwner: true)) == .joined)
        #expect(MemberStatus.of(sam, share: shared(["_owner", "_me", "_sam"], isOwner: false)) == .joined)
    }

    @Test func aFriendWhoHasNotAcceptedHasNotJoinedOnTheOwnersPhone() {
        #expect(MemberStatus.of(priya, share: shared(["_me", "_sam"], isOwner: true)) == .notJoinedYet)
    }

    @Test func theSameFriendIsUnknownOnAPhoneThatOnlyJoined() {
        // someone who joined may not be shown every participant, so their phone says nothing
        #expect(MemberStatus.of(priya, share: shared(["_owner", "_me", "_sam"], isOwner: false)) == .unknown)
    }

    @Test func nobodyOnSpltIsLabelledBeforeTheShareWasRead() {
        #expect(MemberStatus.of(sam, share: .unknown) == .unknown)
        #expect(MemberStatus.of(owner, share: .unknown) == .unknown)
    }

    @Test func aGroupOfYourOwnWithNoShareIsOneNobodyElseHas() {
        #expect(MemberStatus.of(sam, share: .notShared) == .notJoinedYet)
        #expect(MemberStatus.of(hana, share: .notShared) == .notOnSplt)
    }

    @Test func someoneWhoTookOverANameCountsByTheirICloudUser() {
        // a person added by name who was later tied to an iCloud user keeps the id they were added with
        let claimed = Person(name: "Hana", kind: .friend, claimedByCloudUserID: "_hana")
        #expect(MemberStatus.of(claimed, share: shared(["_me", "_hana"], isOwner: true)) == .joined)
        #expect(MemberStatus.of(claimed, share: shared(["_me"], isOwner: true)) == .notJoinedYet)
        #expect(MemberStatus.of(claimed, share: shared(["_owner", "_me"], isOwner: false)) == .unknown)
    }

    @Test func aPlaceholderThatWasClaimedIsThePersonWhoClaimedIt() throws {
        let fixture = try Fixture()
        let people = fixture.services.people
        let placeholder = Person(name: "Hana Sato", kind: .placeholder)
        let joiner = Person(id: CloudIdentity.personID(forUserRecordName: "_hana"), name: "Hana", kind: .friend, claimedByCloudUserID: "_hana")
        try people.add(placeholder)
        try people.add(joiner)
        try fixture.services.groups.addMember(placeholder.id, to: fixture.group.id)
        try fixture.services.groups.addMember(joiner.id, to: fixture.group.id)
        let state = shared(["_me", "_hana"], isOwner: true)
        #expect(MemberStatus.of(placeholder, share: state) == .notOnSplt)

        try PlaceholderClaimer(tracker: fixture.services.makeChangeTracker()).claim(placeholder: placeholder.id, by: joiner.id)

        let group = try #require(try fixture.services.groups.group(id: fixture.group.id))
        let members = try people.people(ids: group.memberIDs)
        #expect(!members.contains { $0.id == placeholder.id })
        let hana = try #require(members.first { $0.id == joiner.id })
        #expect(MemberStatus.of(hana, share: state) == .joined)
        // the fixture's other friends have ids no iCloud user could have, so this phone cannot say they are waiting
        #expect(state.waiting(among: members).isEmpty)
    }

    /// A record still marked as added by name, once it names an iCloud user, is a person on iCloud like
    /// any other: the share says whether they have the group.
    @Test func aNameSomeoneJoinedAsIsJudgedByTheShare() {
        let claimed = Person(name: "Hana", kind: .placeholder, claimedByCloudUserID: "_hana")
        #expect(!claimed.isWithoutTheApp)
        #expect(MemberStatus.of(claimed, share: shared(["_me", "_hana"], isOwner: true)) == .joined)
        #expect(MemberStatus.of(claimed, share: shared(["_me"], isOwner: true)) == .notJoinedYet)
        #expect(MemberStatus.of(claimed, share: .notShared) == .notJoinedYet)
        #expect(MemberStatus.of(claimed, share: shared(["_owner", "_me"], isOwner: false)) == .unknown)
        #expect(MemberStatus.of(claimed, share: .unknown) == .unknown)
        // and never reads as "not on Splt"
        for state in everyState {
            #expect(MemberStatus.of(claimed, share: state) != .notOnSplt)
        }
    }

    /// A friend record from an older version: a real person, with no iCloud user and an id that was not
    /// made from one. No participant of a share can ever be matched to it, so "not joined yet" would stay
    /// on it for good.
    @Test func aFriendNoShareCouldEverMatchIsNeverSaidToBeWaiting() {
        let old = Person(name: "Dev", kind: .friend)
        #expect(!CloudIdentity.isDerived(old.id))
        for state in everyState + [shared(["_me"], isOwner: true)] {
            #expect(MemberStatus.of(old, share: state) == .unknown)
        }
        #expect(shared(["_me"], isOwner: true).waiting(among: [old, sam, hana]) == [sam, hana])
        #expect(shared(["_me"], isOwner: true).summary(of: [me, old]) == nil)
        // an id made from an iCloud user is told apart from a random one
        #expect(CloudIdentity.isDerived(sam.id))
        #expect(CloudIdentity.isDerived(CloudIdentity.personID(forUserRecordName: "")))
        #expect((0..<200).allSatisfy { _ in !CloudIdentity.isDerived(PersonID()) })
    }

    @Test func picksFromALinkAreOnlyForPeopleWhoCannotOpenTheGroup() {
        let onICloud = Person(name: "Sam", kind: .friend, claimedByCloudUserID: "_sam")
        let unseen = Person(name: "Dev", kind: .friend)
        #expect(MemberStatus.joined.picksOnlyInApp(onICloud))
        #expect(!MemberStatus.notJoinedYet.picksOnlyInApp(onICloud))
        #expect(!MemberStatus.notOnSplt.picksOnlyInApp(hana))
        // where this phone cannot tell, anyone on iCloud is taken to have the group
        #expect(MemberStatus.unknown.picksOnlyInApp(onICloud))
        #expect(!MemberStatus.unknown.picksOnlyInApp(unseen))
        // an id made from an iCloud user says so too, whatever the record was made to say
        #expect(sam.claimedByCloudUserID == nil)
        #expect(MemberStatus.unknown.picksOnlyInApp(sam))
        #expect(!MemberStatus.notJoinedYet.picksOnlyInApp(sam))
    }

    /// Any member can rewrite a person's record, and only iCloud says who accepted the share. A record
    /// made to look like a name nobody joined as must not hide someone the share has, or picks could be
    /// saved in their name.
    @Test func theShareOutranksARecordMadeToLookLikeAName() {
        var rewritten = sam
        rewritten.kind = .placeholder
        rewritten.claimedByCloudUserID = nil
        #expect(rewritten.isWithoutTheApp)
        for state in [shared(["_me", "_sam"], isOwner: true), shared(["_owner", "_me", "_sam"], isOwner: false)] {
            #expect(MemberStatus.of(rewritten, share: state) == .joined)
            #expect(state.status(of: rewritten).picksOnlyInApp(rewritten))
            #expect(!state.waiting(among: [rewritten]).contains(rewritten))
        }
        // someone who joined as a name, and accepted, has joined whichever phone asks
        let claimed = Person(name: "Hana", kind: .placeholder, claimedByCloudUserID: "_hana")
        #expect(MemberStatus.of(claimed, share: shared(["_owner", "_me", "_hana"], isOwner: false)) == .joined)
        // where the share does not have them, a name is still a name
        #expect(MemberStatus.of(hana, share: shared(["_me", "_sam"], isOwner: true)) == .notOnSplt)
        #expect(MemberStatus.of(rewritten, share: shared(["_me"], isOwner: true)) == .notOnSplt)
    }

    @Test func anICloudUserIsMatchedByTheIDMadeFromItOrByTheRecord() {
        let accepted = AcceptedParticipants(["_sam"])
        #expect(accepted.contains(sam))
        #expect(accepted.contains(Person(name: "Sam", kind: .friend, claimedByCloudUserID: "_sam")))
        #expect(!accepted.contains(Person(name: "Sam", kind: .friend)))
        #expect(!accepted.contains(priya))
    }

    // MARK: Reading a share

    @Test func onlyPeopleWhoAcceptedAreKept() {
        func participant(_ name: String?, joined: Bool, current: Bool = false, owner: Bool = false) -> ParticipantSnapshot {
            ParticipantSnapshot(
                userRecordName: name, displayName: nil, contactHints: [], isCurrentUser: current, hasJoined: joined, isOwner: owner
            )
        }
        let reading = ShareReading(
            participants: [
                participant(nil, joined: true, current: true, owner: true),
                participant("_sam", joined: true),
                participant("_pending", joined: false),
                // invited by address and never opened: iCloud has no user for them yet
                participant(nil, joined: false),
            ],
            isOwner: true, myUserRecordName: "_me", modifiedAt: Date(timeIntervalSince1970: 10)
        )
        #expect(reading.isShared)
        #expect(reading.isOwner)
        #expect(reading.accepted == ["_me", "_sam"])
        #expect(reading.state == shared(["_me", "_sam"], isOwner: true))
        #expect(ShareReading.notShared.state == .notShared)
    }

    // MARK: Who is waiting, and how many joined

    @Test func waitingIsEveryoneAddedByNameAndOnTheOwnersPhoneFriendsWhoHaveNotJoined() {
        let members = [me, sam, hana, priya]
        #expect(shared(["_me", "_sam"], isOwner: true).waiting(among: members) == [hana, priya])
        #expect(GroupShareState.notShared.waiting(among: members) == [sam, hana, priya])
        #expect(shared(["_owner", "_me"], isOwner: false).waiting(among: members) == [hana])
        #expect(GroupShareState.unknown.waiting(among: members) == [hana])
    }

    @Test func theCountIsOnlyGivenWhenNothingIsUnknown() {
        let members = [me, sam, hana, priya]
        #expect(shared(["_me", "_sam"], isOwner: true).summary(of: members) == JoinedSummary(joined: 2, total: 4))
        #expect(GroupShareState.notShared.summary(of: members) == JoinedSummary(joined: 1, total: 4))
        #expect(GroupShareState.unknown.summary(of: members) == nil)
        // a phone that joined can count once it sees everyone on Splt as accepted
        #expect(shared(["_owner", "_me", "_sam"], isOwner: false).summary(of: members) == nil)
        #expect(shared(["_me", "_sam", "_priya"], isOwner: false).summary(of: members) == JoinedSummary(joined: 3, total: 4))
        // a group of people added by name can be counted anywhere
        #expect(GroupShareState.unknown.summary(of: [me, hana]) == JoinedSummary(joined: 1, total: 2))
        let everyone = shared(["_me", "_sam"], isOwner: true).summary(of: [me, sam])
        #expect(everyone?.isEveryone == true)
    }

    // MARK: The store the screens read

    @Test func withNothingFromSyncNobodyOnSpltIsLabelled() throws {
        let fixture = try Fixture()
        let store = fixture.services.memberStatus
        #expect(store.share(for: fixture.group.id) == .unknown)
        #expect(store.status(of: fixture.sam, in: fixture.group.id) == .unknown)
        #expect(store.status(of: fixture.me, in: fixture.group.id) == .joined)
        #expect(store.waiting(among: [fixture.me, fixture.sam, hana], in: fixture.group.id) == [hana])
        #expect(store.summary(of: [fixture.me, fixture.sam], in: fixture.group.id) == nil)
    }

    @Test func theStoreAnswersPerGroupAndFallsBackForAGroupNotInICloudYet() {
        let store = MemberStatusStore()
        let trip = GroupID(), flat = GroupID(), new = GroupID()
        store.publish([trip: shared(["_me", "_sam"], isOwner: true), flat: .unknown], unlisted: .notShared)
        #expect(store.status(of: sam, in: trip) == .joined)
        #expect(store.status(of: priya, in: trip) == .notJoinedYet)
        #expect(store.status(of: sam, in: flat) == .unknown)
        // made on this phone a moment ago: nobody else can have it
        #expect(store.status(of: sam, in: new) == .notJoinedYet)
        #expect(store.summary(of: [me, sam, priya], in: trip) == JoinedSummary(joined: 2, total: 3))

        store.clear()
        #expect(store.status(of: priya, in: trip) == .unknown)
        #expect(store.status(of: sam, in: new) == .unknown)
    }

    // MARK: Where it is kept

    @Test func whatWasReadIsKeptPerGroupWithSyncsOwnBookkeeping() throws {
        let trip = GroupID(), flat = GroupID(), old = GroupID(), unread = GroupID()
        var metadata = SyncMetadata(userRecordName: "_me")
        metadata.zones = [
            trip.description: ZoneInfo(ownerName: "__defaultOwner__", scope: .privateDatabase),
            flat.description: ZoneInfo(ownerName: "_owner", scope: .sharedDatabase),
            unread.description: ZoneInfo(ownerName: "__defaultOwner__", scope: .privateDatabase),
        ]
        metadata.detachedZones = [old.description]
        metadata.shareReadings = [
            trip.description: ShareReading(isShared: true, isOwner: true, accepted: ["_me", "_sam"], modifiedAt: nil),
            flat.description: ShareReading(isShared: true, isOwner: false, accepted: ["_owner", "_me"], modifiedAt: nil),
        ]
        let states = metadata.shareStates()
        #expect(states[trip] == shared(["_me", "_sam"], isOwner: true))
        #expect(states[flat] == shared(["_owner", "_me"], isOwner: false))
        // a group this version has not read the share of, and one kept as a local copy
        #expect(states[unread] == .unknown)
        #expect(states[old] == .unknown)

        let read = try JSONDecoder().decode(SyncMetadata.self, from: try JSONEncoder().encode(metadata))
        #expect(read == metadata)

        metadata.forget(zoneName: trip.description)
        #expect(metadata.shareReadings?[trip.description] == nil)
        #expect(metadata.shareStates()[trip] == nil)
    }

    @Test func metadataSavedBeforeReadingsExistedStillLoads() throws {
        let saved = #"{"userRecordName":"_me","zones":{},"personCopies":{},"personQueue":[]}"#
        let metadata = try JSONDecoder().decode(SyncMetadata.self, from: Data(saved.utf8))
        #expect(metadata.userRecordName == "_me")
        #expect(metadata.shareReadings == nil)
        #expect(metadata.shareStates().isEmpty)
    }
}
