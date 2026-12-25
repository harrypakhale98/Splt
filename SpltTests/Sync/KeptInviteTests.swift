import CloudKit
import Foundation
import SpltCore
import Testing
@testable import Splt

/// A join link someone opened: it is read from iCloud, the person is asked, and only then is anything
/// joined. One that cannot be read or joined for a reason that can pass is kept to try again.
@MainActor
@Suite("A kept invite")
struct KeptInviteTests {
    private let link = URL(string: "https://www.icloud.com/share/0abcDEF#Lisbon_Trip")!
    private let hana = PersonID()

    @MainActor
    private final class Scene {
        let fake: FakeSyncEngine
        let store: KeptInvitationStore
        let runtime: SyncRuntime
        var read: [ShareInvitation] = []
        var failures: [String] = []

        init(store: KeptInvitationStore? = nil, retryLimit: Int = 30) {
            let engine = FakeSyncEngine()
            let kept = store ?? KeptInvitationStore(defaults: isolatedDefaults())
            fake = engine
            self.store = kept
            runtime = SyncRuntime(
                liveServices: { nil }, leftGroups: isolatedLeftGroups(), invitationRetry: .milliseconds(5),
                invitationRetryLimit: retryLimit, keptInvitations: kept, makeEngine: { _ in engine }
            )
            runtime.onInvitationRead = { [unowned self] invitation in self.read.append(invitation) }
            runtime.onInvitationFailed = { [unowned self] message in self.failures.append(message) }
        }

        func start() async throws {
            await runtime.start(services: try DataServices.inMemory())
        }
    }

    /// Holds answers from iCloud back until it is opened.
    @MainActor
    private final class Gate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func open() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    // MARK: Asking first

    @Test func openingALinkReadsWhatTheShareSaysAndJoinsNothing() async throws {
        let scene = Scene()
        scene.fake.readInvitation = { url, claim in
            ShareInvitation(shareURL: url, claim: claim, groupName: "Lisbon Trip", sharedBy: "Alice Rossi")
        }
        // before sync has started, as when the link is what opened the app
        scene.runtime.open(ShareInvitation(shareURL: link, claim: .person(hana)))
        try await scene.start()

        #expect(await eventually { scene.read.count == 1 })
        let asked = try #require(scene.read.first)
        #expect(asked.groupName == "Lisbon Trip")
        #expect(asked.sharedBy == "Alice Rossi")
        #expect(asked.shareURL == link)
        #expect(asked.claim == .person(hana))
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.fake.accepted.isEmpty)
        #expect(scene.failures.isEmpty)

        // the person says yes: it is joined, as who the link was for, without being read again
        scene.runtime.receive(ShareInvitation(shareURL: link, claim: .person(hana)))
        #expect(await eventually { scene.fake.accepted.count == 1 })
        #expect(scene.fake.accepted.first?.claim == .person(hana))
        #expect(scene.fake.accepted.first?.groupName == "Lisbon Trip")
        #expect(scene.fake.readLinks == [link])
        #expect(scene.runtime.keptInvitation == nil)
    }

    @Test func sayingNoJoinsNothingAndKeepsNothing() async throws {
        let scene = Scene()
        try await scene.start()
        scene.runtime.open(ShareInvitation(shareURL: link, claim: .askWho))
        #expect(await eventually { scene.read.count == 1 })
        scene.runtime.decline(link)
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.fake.accepted.isEmpty)
        #expect(scene.runtime.keptInvitation == nil)
    }

    @Test func theQuestionNamesTheGroupAndWhoSharedIt() {
        let named = JoinDetails(groupName: "Lisbon Trip", sharedBy: "Alice Rossi")
        #expect(named.title == "Join “Lisbon Trip”?")
        #expect(named.message.hasPrefix("Alice Rossi shared this group. Only join groups from people you know."))
        // a share that says neither is asked about as before
        let bare = JoinDetails()
        #expect(bare.title == "Join This Group?")
        #expect(bare.message.hasPrefix("Only join groups from people you know."))
        #expect(JoinDetails(groupName: "Lisbon Trip", sharedBy: nil).message == bare.message)
        #expect(JoinDetails(groupName: nil, sharedBy: "Alice Rossi").title == bare.title)
    }

    @Test func whatALinkSaysAboutItsGroupIsNeverShown() {
        // a link carries a name for the person it was made for, and anyone can write a link
        let invite = JoinInvite(shareURL: link, personID: hana, name: "Your Bank")
        let prompts = SyncPrompts(shouldAskNotifications: { false })
        prompts.ask(invite, details: JoinDetails(groupName: "Lisbon Trip", sharedBy: "Alice Rossi"))
        #expect(prompts.next == .confirmJoin(invite))
        let details = prompts.details(for: invite)
        #expect(!details.title.contains("Your Bank"))
        #expect(!details.message.contains("Your Bank"))
        #expect(details.title == "Join “Lisbon Trip”?")

        // once answered, nothing about it is left for the next invite
        prompts.show(.confirmJoin(invite))
        prompts.close()
        prompts.didClose()
        #expect(prompts.next == nil)
        #expect(prompts.details(for: invite) == JoinDetails())
    }

    @Test func aNameFromAShareIsCutToOneShortLine() {
        let read = ShareInvitation(
            shareURL: link, claim: .askWho, groupName: "  Lisbon\nTrip  ", sharedBy: String(repeating: "a", count: 500)
        )
        #expect(read.groupName == "Lisbon Trip")
        #expect(read.sharedBy?.count == 60)
        #expect(ShareInvitation(shareURL: link, claim: .askWho, groupName: " \n ", sharedBy: "").groupName == nil)
        #expect(ShareInvitation(shareURL: link, claim: .askWho, groupName: nil, sharedBy: "").sharedBy == nil)
    }

    /// One character can carry enough combining marks to stop the app when drawn. A name cut down to nothing
    /// is not shown, and one that starts with ordinary letters keeps them.
    @Test func aNameFromAShareThatIsOneVeryLongCharacterIsDropped() {
        let long = "\u{0627}" + String(repeating: "\u{064E}", count: 11_000)
        let read = ShareInvitation(shareURL: link, claim: .askWho, groupName: long, sharedBy: long)
        #expect(read.groupName == nil)
        #expect(read.sharedBy == nil)
        let mixed = ShareInvitation(shareURL: link, claim: .askWho, groupName: "Lisbon" + long, sharedBy: nil)
        #expect(mixed.groupName == "Lisbon")
    }

    /// The owner writes both, so neither can hold what turns the question around or breaks it up.
    @Test func aNameFromAShareHoldsNothingThatChangesHowTheQuestionReads() {
        func shown(_ text: String) -> String? {
            ShareInvitation(shareURL: link, claim: .askWho, groupName: text, sharedBy: nil).groupName
        }
        // each mark that sets, embeds, overrides or isolates a direction
        let marks: [Unicode.Scalar] = [
            "\u{061C}", "\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
            "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}",
        ]
        for mark in marks {
            #expect(shown("Lis\(mark)bon\(mark)") == "Lisbon", "U+\(String(mark.value, radix: 16)) is still there")
            #expect(shown(String(Character(mark))) == nil)
        }
        #expect(shown("Lisbon\u{0}\u{7}\u{1B}Trip") == "Lisbon Trip")
        #expect(shown("Lisbon\u{2028}Trip\u{2029}\u{85}now\r\n\tthen") == "Lisbon Trip now then")
        #expect(shown("\u{FEFF}Lis\u{200B}bon") == "Lisbon")

        // what people do write stays: right-to-left names, joined letters and emoji
        for name in ["דירה בתל אביב", "رحلة لشبونة", "می‌خواهم", "👨‍👩‍👧 Family", "🏴󠁧󠁢󠁳󠁣󠁴󠁿 Trip", "Zoë & Søren"] {
            #expect(shown(name) == name)
        }
    }

    // MARK: Kept to try again

    @Test func aLinkThatCannotBeReadOfflineIsKeptAndTriedAgainOnlyWhenAsked() async throws {
        let scene = Scene()
        scene.fake.readError = CKError(.networkUnavailable)
        try await scene.start()
        scene.runtime.open(ShareInvitation(shareURL: link, claim: .person(hana)))
        #expect(await eventually { scene.failures.count == 1 })
        #expect(scene.failures == ["You're offline. Try again when you're back online."])
        #expect(scene.runtime.keptInvitation?.shareURL == link)
        #expect(scene.runtime.keptInvitation?.claim == .person(hana))

        // online again: nothing is read or joined until the person asks
        scene.fake.readError = nil
        try await Task.sleep(for: .milliseconds(60))
        #expect(scene.read.isEmpty)
        #expect(scene.fake.accepted.isEmpty)

        // "Try Again" reads it and asks, and still joins nothing
        scene.runtime.tryKeptInvitation()
        #expect(await eventually { scene.read.count == 1 })
        #expect(scene.read.first?.claim == .person(hana))
        try await Task.sleep(for: .milliseconds(40))
        #expect(scene.fake.accepted.isEmpty)

        // they say yes
        scene.runtime.receive(ShareInvitation(shareURL: link, claim: .person(hana)))
        #expect(await eventually { scene.fake.accepted.count == 1 })
        #expect(scene.runtime.keptInvitation == nil)
        #expect(scene.failures.count == 1)
    }

    @Test func aJoinThatFailsOfflineIsKeptToo() async throws {
        let scene = Scene()
        scene.fake.acceptError = CKError(.networkFailure)
        try await scene.start()
        scene.runtime.open(ShareInvitation(shareURL: link, claim: .askWho))
        #expect(await eventually { scene.read.count == 1 })
        scene.runtime.receive(ShareInvitation(shareURL: link, claim: .askWho))
        #expect(await eventually { scene.failures.count == 1 })
        #expect(scene.runtime.keptInvitation?.shareURL == link)
        #expect(scene.runtime.keptInvitation?.claim == .askWho)

        // it is not joined behind the person's back once the network is there again
        scene.fake.acceptError = nil
        try await Task.sleep(for: .milliseconds(60))
        #expect(scene.fake.accepted.isEmpty)
    }

    @Test func aLinkOpenedWithNobodySignedInToICloudIsKept() async throws {
        let scene = Scene()
        scene.fake.readError = SyncError.noAccount
        try await scene.start()
        scene.runtime.open(ShareInvitation(shareURL: link, claim: .askWho))
        #expect(await eventually { scene.failures.count == 1 })
        #expect(scene.failures == [SyncError.noAccount.localizedDescription])
        #expect(scene.runtime.keptInvitation?.shareURL == link)
    }

    @Test func aLinkGivenUpWhileSyncNeverStartsIsKeptAndNotTriedAgainByItself() async throws {
        let scene = Scene(retryLimit: 3)
        scene.fake.readError = SyncError.notReady
        scene.runtime.open(ShareInvitation(shareURL: link, claim: .askWho))
        try await scene.start()
        #expect(await eventually { scene.failures.count == 1 })
        #expect(scene.failures == [SyncError.notReady.localizedDescription])
        #expect(scene.runtime.keptInvitation?.shareURL == link)

        scene.fake.readError = nil
        try await Task.sleep(for: .milliseconds(60))
        #expect(scene.read.isEmpty)
        #expect(scene.failures.count == 1)
    }

    @Test func aKeptInviteIsAskedAboutAtTheNextLaunchAndNeverJoinedByItself() async throws {
        let store = KeptInvitationStore(defaults: isolatedDefaults())
        store.keep(KeptInvitation(shareURL: link, claim: .person(hana)))
        let scene = Scene(store: store)
        try await scene.start()
        #expect(await eventually { scene.read.count == 1 })
        #expect(scene.read.first?.claim == .person(hana))
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.fake.accepted.isEmpty)
        // coming back to the app while the question is up does not ask twice
        scene.runtime.resumeKeptInvitation()
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.read.count == 1)

        // "Cancel" is the end of it
        scene.runtime.decline(link)
        #expect(store.invitation == nil)
        scene.runtime.resumeKeptInvitation()
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.read.count == 1)
    }

    @Test func aKeptInviteThatStillCannotBeReadIsNotComplainedAboutAgain() async throws {
        let store = KeptInvitationStore(defaults: isolatedDefaults())
        store.keep(KeptInvitation(shareURL: link, claim: .askWho))
        let scene = Scene(store: store)
        scene.fake.readError = CKError(.networkUnavailable)
        try await scene.start()
        #expect(await eventually { scene.fake.readLinks.count == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.failures.isEmpty)
        #expect(store.invitation?.shareURL == link)
    }

    @Test func anInviteThatCanNeverWorkIsNotKept() async throws {
        let scene = Scene()
        scene.fake.readError = SyncError.invalidInvitation
        try await scene.start()
        scene.runtime.open(ShareInvitation(shareURL: link, claim: .askWho))
        #expect(await eventually { scene.failures.count == 1 })
        #expect(scene.runtime.keptInvitation == nil)

        // one that was kept and has stopped being valid since is let go, without another alert
        scene.store.keep(KeptInvitation(shareURL: link, claim: .askWho))
        scene.runtime.resumeKeptInvitation()
        #expect(await eventually { scene.store.invitation == nil })
        #expect(scene.failures.count == 1)
    }

    /// Nothing says an error this version doesn't know would ever pass.
    @Test func anInviteThatFailedForAnUnknownReasonIsNotKept() async throws {
        let scene = Scene()
        scene.fake.readError = CKError(.internalError)
        try await scene.start()
        scene.runtime.open(ShareInvitation(shareURL: link, claim: .askWho))
        #expect(await eventually { scene.failures.count == 1 })
        #expect(scene.runtime.keptInvitation == nil)

        // nor is one that was kept for being offline, once it fails that way
        scene.store.keep(KeptInvitation(shareURL: link, claim: .askWho))
        scene.runtime.resumeKeptInvitation()
        #expect(await eventually { scene.store.invitation == nil })
        #expect(scene.failures.count == 1)
    }

    // MARK: Let go

    @Test func aKeptInviteIsLetGoAfterAWeek() async throws {
        let clock = TestClock()
        let defaults = isolatedDefaults()
        let store = KeptInvitationStore(defaults: defaults, now: clock.reading)
        store.keep(KeptInvitation(shareURL: link, claim: .askWho))
        clock.advance(by: KeptInvitationStore.lifetime - 60)
        #expect(store.invitation?.shareURL == link)
        clock.advance(by: 60)
        #expect(store.invitation == nil)

        // and nothing is read or asked about at the next launch
        let scene = Scene(store: store)
        try await scene.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.fake.readLinks.isEmpty)
        #expect(scene.read.isEmpty)

        // a clock that was moved back does not keep one for longer
        store.keep(KeptInvitation(shareURL: link, claim: .askWho))
        clock.advance(by: -2 * KeptInvitationStore.lifetime)
        #expect(store.invitation == nil)
    }

    @Test func onlyThePersonAskingAgainGivesAKeptInviteAnotherWeek() async throws {
        let clock = TestClock()
        let store = KeptInvitationStore(defaults: isolatedDefaults(), now: clock.reading)
        store.keep(KeptInvitation(shareURL: link, claim: .askWho))
        let scene = Scene(store: store)
        scene.fake.readError = CKError(.networkUnavailable)

        // looked at by itself at a launch five days on: it still goes at the end of its week
        clock.advance(by: 5 * 86_400)
        try await scene.start()
        #expect(await eventually { scene.fake.readLinks.count == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.store.invitation != nil)
        clock.advance(by: 86_400)
        // tried again by the person on the sixth day, it starts over
        scene.runtime.tryKeptInvitation()
        #expect(await eventually { scene.failures.count == 1 })
        clock.advance(by: 5 * 86_400)
        #expect(store.invitation?.shareURL == link)
        clock.advance(by: 2 * 86_400)
        #expect(store.invitation == nil)

        store.keep(KeptInvitation(shareURL: link, claim: .askWho))
        clock.advance(by: 5 * 86_400)
        scene.runtime.resumeKeptInvitation()
        #expect(await eventually { scene.fake.readLinks.count == 3 })
        try await Task.sleep(for: .milliseconds(50))
        clock.advance(by: 2 * 86_400)
        #expect(store.invitation == nil)
    }

    @Test func aKeptInviteIsNotOfferedToSomeoneElseWhoSignsIn() async throws {
        let store = KeptInvitationStore(defaults: isolatedDefaults())
        store.keep(KeptInvitation(shareURL: link, claim: .person(hana)))
        let scene = Scene(store: store)
        let gate = Gate()
        scene.fake.whileReading = { await gate.wait() }
        try await scene.start()
        #expect(await eventually { scene.fake.readLinks.count == 1 })

        // another account signs in while the invite is being looked at
        scene.runtime.accountChanged()
        #expect(scene.runtime.keptInvitation == nil)
        gate.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.read.isEmpty)
        #expect(scene.runtime.keptInvitation == nil)
        #expect(scene.failures.isEmpty)
    }

    // MARK: Read and asked about once

    @Test func aKeptInviteBeingReadIsNotReadOrAskedAboutASecondTime() async throws {
        let store = KeptInvitationStore(defaults: isolatedDefaults())
        store.keep(KeptInvitation(shareURL: link, claim: .askWho))
        let scene = Scene(store: store)
        let gate = Gate()
        scene.fake.whileReading = { await gate.wait() }
        try await scene.start()
        #expect(await eventually { scene.fake.readLinks.count == 1 })

        // the app comes back to the front while iCloud has yet to answer
        scene.runtime.resumeKeptInvitation()
        scene.runtime.resumeKeptInvitation()
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.fake.readLinks.count == 1)
        gate.open()
        #expect(await eventually { scene.read.count == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.read.count == 1)
        #expect(scene.fake.readLinks.count == 1)
    }

    @Test func openingALinkThatIsAlreadyBeingReadAsksOnceForTheLatestOpening() async throws {
        let store = KeptInvitationStore(defaults: isolatedDefaults())
        store.keep(KeptInvitation(shareURL: link, claim: .askWho))
        let scene = Scene(store: store)
        let gate = Gate()
        scene.fake.whileReading = { await gate.wait() }
        try await scene.start()
        #expect(await eventually { scene.fake.readLinks.count == 1 })

        scene.runtime.open(ShareInvitation(shareURL: link, claim: .person(hana)))
        #expect(await eventually { scene.fake.readLinks.count == 2 })
        gate.open()
        #expect(await eventually { scene.read.count == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.read.count == 1)
        #expect(scene.read.first?.claim == .person(hana))
    }

    @Test func aKeptInviteBeingJoinedIsNotAskedAbout() async throws {
        let scene = Scene()
        try await scene.start()
        let gate = Gate()
        scene.fake.whileReading = { await gate.wait() }
        // said yes to, and being read to join, when the app comes back to the front
        scene.runtime.receive(ShareInvitation(shareURL: link, claim: .askWho))
        #expect(await eventually { scene.fake.readLinks.count == 1 })
        scene.store.keep(KeptInvitation(shareURL: link, claim: .askWho))
        scene.runtime.resumeKeptInvitation()
        gate.open()
        #expect(await eventually { scene.fake.accepted.count == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.read.isEmpty)
        #expect(scene.runtime.keptInvitation == nil)
    }

    @Test func onlyWhatMayPassIsWorthKeeping() {
        #expect(SyncRuntime.mayWorkLater(CKError(.networkUnavailable)))
        #expect(SyncRuntime.mayWorkLater(CKError(.networkFailure)))
        #expect(SyncRuntime.mayWorkLater(CKError(.serviceUnavailable)))
        #expect(SyncRuntime.mayWorkLater(CKError(.notAuthenticated)))
        #expect(SyncRuntime.mayWorkLater(SyncError.noAccount))
        #expect(SyncRuntime.mayWorkLater(SyncError.notReady))
        #expect(!SyncRuntime.mayWorkLater(SyncError.invalidInvitation))
        #expect(!SyncRuntime.mayWorkLater(SyncError.unavailable))
        #expect(!SyncRuntime.mayWorkLater(SyncError.restricted))
        #expect(!SyncRuntime.mayWorkLater(CKError(.unknownItem)))
        #expect(!SyncRuntime.mayWorkLater(CKError(.zoneNotFound)))
        #expect(!SyncRuntime.mayWorkLater(CKError(.permissionFailure)))
        #expect(!SyncRuntime.mayWorkLater(CKError(.internalError)))
        #expect(!SyncRuntime.mayWorkLater(CKError(.badContainer)))
        #expect(!SyncRuntime.mayWorkLater(URLError(.unknown)))
    }

    @Test func theKeptInviteSurvivesBeingWrittenDown() {
        let store = KeptInvitationStore(defaults: isolatedDefaults())
        #expect(store.invitation == nil)
        for claim in [JoinAs.person(hana), .askWho, nil] {
            store.keep(KeptInvitation(shareURL: link, claim: claim))
            #expect(store.invitation?.shareURL == link)
            #expect(store.invitation?.claim == claim)
        }
        store.clear()
        #expect(store.invitation == nil)
    }

    @Test func aFailureSaysWhetherItCanBeTriedAgain() {
        let prompts = SyncPrompts(shouldAskNotifications: { false })
        prompts.failed("You're offline. Try again when you're back online.", canRetry: true)
        #expect(prompts.next == .joinFailed("You're offline. Try again when you're back online."))
        #expect(prompts.failureCanBeRetried)
        prompts.failed("This invite isn't valid anymore. Ask for a new one.", canRetry: false)
        #expect(!prompts.failureCanBeRetried)
    }

    // MARK: The name an invite was made for

    @Test func aTourCutShortByAnInviteSavesNoName() throws {
        let services = try DataServices.inMemory()
        let profile = AccountProfile(defaults: isolatedDefaults(), deviceName: "Priya's iPhone")
        profile.endTour(savingName: false, people: services.people)
        // neither the invite's name nor the guess from the device is theirs yet
        #expect(!profile.hasChosenName)
        #expect(try services.people.me() == nil)

        // so the name the group knows them by can still be taken once they join as that person
        try profile.takeInvitedName("Hana Sato", people: services.people)
        #expect(try services.people.me()?.name == "Hana Sato")
    }

    @Test func aTourThatShowedTheNamePageSavesIt() throws {
        let services = try DataServices.inMemory()
        let profile = AccountProfile(defaults: isolatedDefaults(), deviceName: "Priya's iPhone")
        profile.endTour(savingName: true, people: services.people)
        #expect(profile.hasChosenName)
        #expect(try services.people.me()?.name == "Priya")
    }

    @Test func theInvitedNameIsOnlyTakenOnJoiningAsThatPerson() throws {
        let fixture = try Fixture()
        var you = fixture.me
        you.name = "You"
        try fixture.services.people.update(you)
        let hana = Person(name: "Hana Sato", kind: .placeholder, avatarSeed: 4)
        try fixture.services.people.add(hana)
        try fixture.services.groups.addMember(hana.id, to: fixture.group.id)
        let profile = AccountProfile(defaults: isolatedDefaults(), deviceName: "iPhone")

        // the question is up, and nothing has been answered: no name yet
        let model = JoinGroupModel(
            claim: JoinClaim(group: fixture.group.id, person: hana.id), services: fixture.services, profile: profile
        )
        #expect(model.invited?.id == hana.id)
        #expect(!profile.hasChosenName)
        #expect(try fixture.services.people.me()?.name == "You")

        model.join(as: hana)
        #expect(model.didJoin)
        #expect(profile.displayName == "Hana Sato")
        #expect(try fixture.services.people.me()?.name == "Hana Sato")
    }
}
