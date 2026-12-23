import Foundation
import SpltCore
import Testing
@testable import Splt

/// The order of what sync asks and says, and that only one of them is ever up.
@MainActor
@Suite("Questions after joining")
struct SyncPromptsTests {
    private let claim = JoinClaim(group: GroupID(), person: nil)
    private let question = NameQuestion(place: "Lisbon Trip", isDirectGroup: false)

    private func prompts(needsName: Bool, asksNotifications: Bool = true) -> SyncPrompts {
        let prompts = SyncPrompts(shouldAskNotifications: { asksNotifications })
        prompts.needsName = { needsName }
        return prompts
    }

    /// Shows what is next, then answers it and lets it leave the screen.
    private func answerNext(_ prompts: SyncPrompts) -> SyncPrompts.Prompt? {
        guard let next = prompts.next else { return nil }
        prompts.show(next)
        prompts.close()
        prompts.didClose()
        return next
    }

    @Test func joiningWithNoNameAsksWhichOneThenTheNameThenNotifications() {
        let prompts = prompts(needsName: true)
        prompts.joined(claim: claim, name: question)
        #expect(answerNext(prompts) == .whichOne(claim))
        #expect(answerNext(prompts) == .name(question))
        #expect(answerNext(prompts) == .notifications)
        #expect(prompts.next == nil)
    }

    @Test func aNameTakenFromWhichOneAreYouIsNotAskedForAgain() {
        let prompts = prompts(needsName: true)
        prompts.joined(claim: claim, name: question)
        prompts.show(.whichOne(claim))
        prompts.needsName = { false }
        prompts.close()
        prompts.didClose()
        #expect(prompts.next == .notifications)
    }

    @Test func aSkippedNameIsAskedForAgainAtTheNextJoin() {
        let prompts = prompts(needsName: true, asksNotifications: false)
        prompts.joined(claim: nil, name: question)
        #expect(answerNext(prompts) == .name(question))
        #expect(prompts.next == nil)
        prompts.joined(claim: nil, name: question)
        #expect(prompts.next == .name(question))
    }

    @Test func nothingShowsWhileAnotherIsUpOrClosing() {
        let prompts = prompts(needsName: true)
        prompts.joined(claim: claim, name: question)
        prompts.show(.whichOne(claim))
        #expect(prompts.next == nil)
        prompts.show(.name(question))
        #expect(prompts.showing == .whichOne(claim))
        prompts.close()
        #expect(prompts.showing == nil)
        #expect(prompts.next == nil)
        prompts.didClose()
        #expect(prompts.next == .name(question))
    }

    @Test func aSecondJoinDuringTheFirstQuestionIsStillAsked() {
        let prompts = prompts(needsName: false, asksNotifications: false)
        let second = JoinClaim(group: GroupID(), person: nil)
        prompts.joined(claim: claim, name: question)
        prompts.show(.whichOne(claim))
        prompts.joined(claim: second, name: question)
        prompts.close()
        prompts.didClose()
        #expect(prompts.next == .whichOne(second))
    }

    // MARK: Whether a name is needed

    @Test func onlySomeoneStillCalledYouIsAsked() throws {
        let services = try DataServices.inMemory()
        let profile = AccountProfile(defaults: isolatedDefaults(), deviceName: "iPhone")
        #expect(NameQuestion.isNeeded(services: services, profile: profile))
        try services.people.ensureMe(name: String(localized: "You"))
        #expect(NameQuestion.isNeeded(services: services, profile: profile))
        // Save does this
        try profile.takeInvitedName("  Hana ", people: services.people)
        #expect(try services.people.me()?.name == "Hana")
        #expect(!NameQuestion.isNeeded(services: services, profile: profile))
    }

    @Test func aNameFromAnotherDeviceIsEnough() throws {
        let services = try DataServices.inMemory()
        try services.people.ensureMe(name: "Hana")
        let profile = AccountProfile(defaults: isolatedDefaults(), deviceName: "iPhone")
        #expect(!NameQuestion.isNeeded(services: services, profile: profile))
    }

    @Test func theQuestionSaysWhoItIsFor() throws {
        #expect(question.message == "So the others in Lisbon Trip know who you are.")
        let fixture = try Fixture()
        #expect(NameQuestion(group: fixture.group.id, services: fixture.services).message == "So the others in Flat know who you are.")
        // a group for two is named after the person joining it, so it says who added them instead
        let direct = SplitGroup(name: "Me", currencyCode: "USD", kind: .friend, memberIDs: [fixture.sam.id, fixture.me.id])
        try fixture.services.groups.create(direct)
        #expect(NameQuestion(group: direct.id, services: fixture.services).message == "So Sam knows who you are.")
    }

    // MARK: Groups that were taken away

    private func gone(_ name: String) -> TakenAwayGroup {
        TakenAwayGroup(id: GroupID(), name: name, date: utcDate(2026, 5, 20))
    }

    @Test func aGroupTakenAwayIsSaidAfterTheQuestions() {
        let prompts = prompts(needsName: true)
        let trip = gone("Lisbon Trip")
        prompts.takenAway = [trip]
        prompts.joined(claim: nil, name: question)
        #expect(answerNext(prompts) == .name(question))
        #expect(answerNext(prompts) == .notifications)
        #expect(answerNext(prompts) == .takenAway([trip]))
        #expect(prompts.next == nil)
    }

    @Test func oneTakenAwayWhileTheAlertIsUpIsSaidNext() {
        let prompts = prompts(needsName: false)
        let trip = gone("Lisbon Trip"), flat = gone("Flat")
        prompts.takenAway = [trip]
        prompts.show(.takenAway([trip]))
        prompts.takenAway = [trip, flat]
        prompts.close()
        prompts.didClose()
        #expect(prompts.next == .takenAway([flat]))
    }

    @Test func theAlertNamesOneGroupOrListsSeveral() {
        let one = [gone("Lisbon Trip")]
        #expect(TakenAwayText.title(for: one) == "“Lisbon Trip” Is No Longer Shared With You")
        #expect(TakenAwayText.message(for: one) == "The person who shared it may have deleted it, stopped sharing or removed you, or you left it on another device. Ask them for a new invite if you still need it.")
        let two = one + [gone("Flat")]
        #expect(TakenAwayText.title(for: two) == "Groups No Longer Shared With You")
        #expect(TakenAwayText.message(for: two).hasPrefix("Lisbon Trip and Flat. The people who shared them "))
    }

    @Test func aGroupTakenAwayIsSaidOnlyOnAClearUnlockedScreen() {
        let prompts = prompts(needsName: false, asksNotifications: false)
        prompts.takenAway = [gone("Flat")]
        #expect(prompts.due(on: .init())?.kind == .takenAway)
        #expect(prompts.due(on: .init(isTourUp: true)) == nil)
        #expect(prompts.due(on: .init(hasUnsavedForm: true)) == nil)
        #expect(prompts.due(on: .init(hasSheet: true)) == nil)
        #expect(prompts.due(on: .init(isInFront: false)) == nil)
    }

    @Test func theNameQuestionWaitsAsATakenAwayGroupDoes() {
        let prompts = prompts(needsName: true)
        prompts.joined(claim: nil, name: question)
        #expect(prompts.due(on: .init())?.kind == .name)
        #expect(prompts.due(on: .init(isTourUp: true)) == nil)
        #expect(prompts.due(on: .init(hasUnsavedForm: true)) == nil)
        #expect(prompts.due(on: .init(hasSheet: true)) == nil)
        #expect(prompts.due(on: .init(isInFront: false)) == nil)
    }

    @Test func whatWasJustAskedForWaitsLess() {
        let prompts = prompts(needsName: false)
        prompts.joined(claim: claim, name: question)
        #expect(prompts.due(on: .init(hasSheet: true))?.kind == .whichOne)
        #expect(prompts.due(on: .init(hasUnsavedForm: true)) == nil)
        // the answer to a tapped link comes before the rest, held back here only by the tour
        prompts.failure = "No"
        #expect(prompts.due(on: .init(hasUnsavedForm: true, hasSheet: true))?.kind == .joinFailed)
        #expect(prompts.due(on: .init(isTourUp: true)) == nil)
    }

    /// The link closes the sheets that are up, and an alert raised while one is still closing can be lost.
    /// This one would then count as showing for good, and nothing after it would ever be asked.
    @Test func theJoinQuestionWaitsForTheSheetsItsLinkCloses() throws {
        let invite = JoinInvite(shareURL: try #require(URL(string: "https://www.icloud.com/share/0AbCdEfGhIjKlMnOp")), personID: nil)
        let prompts = prompts(needsName: false)
        prompts.confirming = invite
        #expect(prompts.due(on: .init(hasSheet: true)) == .confirmJoin(invite))
        #expect(SyncPrompts.Prompt.confirmJoin(invite).waitsForClearScreen)
    }

    /// Joining takes a moment, long enough to open something, and this alert under it would be lost the same way.
    @Test func theReasonAJoinFailedWaitsForAClearScreen() {
        #expect(SyncPrompts.Prompt.joinFailed("No").waitsForClearScreen)
    }

    @Test func theTwoThatCanComeAnyTimeWaitForAClearScreen() {
        #expect(SyncPrompts.Prompt.name(question).waitsForClearScreen)
        #expect(SyncPrompts.Prompt.takenAway([gone("Flat")]).waitsForClearScreen)
    }
}
