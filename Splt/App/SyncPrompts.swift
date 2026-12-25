import Foundation
import Observation
import SpltCore
import SwiftUI

/// The questions and alerts sync raises, shown one at a time: the join confirmation, why joining failed,
/// "Which One Are You?", the name question, the one-time notifications question, then the groups that
/// were taken away. Each waits until the one before has left the screen.
@MainActor
@Observable
final class SyncPrompts {
    enum Kind {
        case confirmJoin, joinFailed, whichOne, name, notifications, takenAway
    }

    enum Prompt: Hashable {
        case confirmJoin(JoinInvite)
        case joinFailed(String)
        case whichOne(JoinClaim)
        case name(NameQuestion)
        case notifications
        case takenAway([TakenAwayGroup])

        var kind: Kind {
            switch self {
            case .confirmJoin: .confirmJoin
            case .joinFailed: .joinFailed
            case .whichOne: .whichOne
            case .name: .name
            case .notifications: .notifications
            case .takenAway: .takenAway
            }
        }

        /// Whether it also waits for any sheet a screen opened itself, which the router can't see. The join
        /// link that asks its question closes those sheets as it opens, and an alert raised while one is
        /// still closing can be lost.
        var waitsForClearScreen: Bool {
            switch self {
            case .confirmJoin, .joinFailed, .name, .takenAway: true
            case .whichOne, .notifications: false
            }
        }

        var invite: JoinInvite? { if case .confirmJoin(let invite) = self { invite } else { nil } }
        var failure: String? { if case .joinFailed(let message) = self { message } else { nil } }
        var claim: JoinClaim? { if case .whichOne(let claim) = self { claim } else { nil } }
        var nameQuestion: NameQuestion? { if case .name(let question) = self { question } else { nil } }
        var takenAwayGroups: [TakenAwayGroup]? { if case .takenAway(let groups) = self { groups } else { nil } }
    }

    private(set) var showing: Prompt?
    /// True from when one is answered until it has left the screen.
    private(set) var isClosing = false

    /// A join link waiting for the person to say yes. Anyone can send one, so nothing is joined, and
    /// no name is taken from it, until they do.
    var confirming: JoinInvite?
    /// What iCloud's own record of each invite says about it, which the question shows.
    private var details: [JoinInvite: JoinDetails] = [:]
    /// Why the last invitation couldn't be accepted.
    var failure: String?
    /// True when the invitation that failed was kept, so the alert offers to try it again.
    private(set) var failureCanBeRetried = false
    /// Groups that went from this phone without the person leaving them.
    var takenAway: [TakenAwayGroup] = []

    private var claim: JoinClaim?
    private var name: NameQuestion?
    /// Joining is when changes from other people start to arrive.
    private var asksAboutNotifications = false

    /// Whether this person still has no name to share. Asked when its turn comes, because "Which One Are
    /// You?" can give them one.
    @ObservationIgnored var needsName: @MainActor () -> Bool = { false }
    @ObservationIgnored private let shouldAskNotifications: @MainActor () -> Bool

    init(shouldAskNotifications: @escaping @MainActor () -> Bool = { NotificationAsk.shouldAsk() }) {
        self.shouldAskNotifications = shouldAskNotifications
    }

    /// An invite link was read from iCloud: ask whether to join, with what the share says about itself.
    func ask(_ invite: JoinInvite, details: JoinDetails) {
        self.details[invite] = details
        confirming = invite
    }

    /// The group's name and who shared it, for an invite that was read. Empty for one that was not.
    func details(for invite: JoinInvite?) -> JoinDetails {
        invite.flatMap { details[$0] } ?? JoinDetails()
    }

    /// An invitation could not be read or joined. `canRetry` when it was kept to be tried again.
    func failed(_ message: String, canRetry: Bool) {
        failure = message
        failureCanBeRetried = canRetry
    }

    /// A group was just joined: ask which one they are when `claim` has someone, then the rest.
    func joined(claim: JoinClaim?, name: NameQuestion) {
        self.claim = claim
        self.name = name
        asksAboutNotifications = true
    }

    /// What to show next. Nil while one is up or still closing.
    var next: Prompt? {
        guard showing == nil, !isClosing else { return nil }
        if let confirming { return .confirmJoin(confirming) }
        if let failure { return .joinFailed(failure) }
        if let claim { return .whichOne(claim) }
        if let name, needsName() { return .name(name) }
        if asksAboutNotifications, shouldAskNotifications() { return .notifications }
        return takenAway.isEmpty ? nil : .takenAway(takenAway)
    }

    /// What is on the screen that a prompt may have to wait for.
    struct Screen {
        var isTourUp = false
        var hasUnsavedForm = false
        var hasSheet = false
        /// The app is active and not behind the Face ID lock.
        var isInFront = true
    }

    /// The prompt to show now, or nil while it has to wait. Nothing can show over the welcome tour's
    /// cover, and what is about a group just joined waits with the group for a form holding typed work.
    func due(on screen: Screen) -> Prompt? {
        guard !screen.isTourUp, let next else { return nil }
        switch next {
        case .confirmJoin, .joinFailed:
            return next
        case .whichOne, .notifications:
            return screen.hasUnsavedForm ? nil : next
        case .name, .takenAway:
            return screen.isInFront && !screen.hasSheet && !screen.hasUnsavedForm ? next : nil
        }
    }

    func show(_ prompt: Prompt) {
        guard showing == nil, !isClosing else { return }
        showing = prompt
    }

    /// The one showing was answered or put away, and is on its way off the screen.
    func close() {
        guard let shown = showing else { return }
        // only what was shown: something newer may have come in meanwhile
        switch shown {
        case .confirmJoin(let invite):
            if confirming == invite {
                confirming = nil
                details[invite] = nil
            }
        case .joinFailed(let message): if failure == message { failure = nil }
        case .whichOne(let asked): if claim == asked { claim = nil }
        case .name(let asked): if name == asked { name = nil }
        case .notifications: asksAboutNotifications = false
        case .takenAway(let groups): takenAway.removeAll { groups.contains($0) }
        }
        showing = nil
        isClosing = true
    }

    /// It has left the screen, so the next one can show.
    func didClose() {
        isClosing = false
    }

    /// For an alert or a question: true while one of this kind is up. Any answer closes it.
    func isShowing(_ kind: Kind) -> Binding<Bool> {
        Binding(
            get: { self.showing?.kind == kind },
            set: { isPresented in
                guard !isPresented, self.showing?.kind == kind else { return }
                self.close()
                Task { @MainActor in
                    await PresentedScreens.waitForAlertToClose()
                    self.didClose()
                }
            }
        )
    }
}

/// What a group's own share says about an invite to it: the group's name and who shared it. It is read
/// from iCloud before the person is asked to join, and never taken from the link, which anyone can write.
struct JoinDetails: Hashable, Sendable {
    var groupName: String?
    var sharedBy: String?

    var title: String {
        guard let groupName else { return String(localized: "Join This Group?") }
        return String(localized: "Join “\(groupName)”?")
    }

    var message: String {
        guard let sharedBy else {
            return String(localized: "Only join groups from people you know. They'll see your iCloud name, and the group's expenses will appear in Splt.")
        }
        return String(localized: "\(sharedBy) shared this group. Only join groups from people you know. They'll see your iCloud name, and the group's expenses will appear in Splt.")
    }
}

/// "What's Your Name?", asked after joining a group by someone who never gave one. Without it their
/// profile is called "You", which is never sent, so the others can't tell who they are.
struct NameQuestion: Hashable, Sendable {
    /// The group's name or, for a group for two, the other person's.
    let place: String
    let isDirectGroup: Bool

    init(place: String, isDirectGroup: Bool) {
        self.place = place
        self.isDirectGroup = isDirectGroup
    }

    @MainActor
    init(group: GroupID, services: DataServices) {
        let joined = JoinGroupModel(claim: JoinClaim(group: group, person: nil), services: services)
        self.init(place: joined.groupName, isDirectGroup: joined.isDirectGroup)
    }

    var message: String {
        isDirectGroup
            ? String(localized: "So \(place) knows who you are.")
            : String(localized: "So the others in \(place) know who you are.")
    }

    @MainActor
    static func isNeeded(services: DataServices, profile: AccountProfile = .shared) -> Bool {
        guard !profile.hasChosenName else { return false }
        // they joined as a name that becomes theirs as soon as iCloud has taken this phone's word
        guard !services.claimedPlaceholders.hasNameWanted else { return false }
        let name = (try? services.people.me())?.name ?? ""
        return name.isEmpty || name == String(localized: "You")
    }
}

/// The words of the alert about groups that were taken away.
enum TakenAwayText {
    static func title(for groups: [TakenAwayGroup]) -> String {
        guard groups.count != 1, !groups.isEmpty else {
            return String(localized: "“\(groups.first?.name ?? "")” Is No Longer Shared With You")
        }
        return String(localized: "Groups No Longer Shared With You")
    }

    static func message(for groups: [TakenAwayGroup]) -> String {
        guard groups.count > 1 else {
            return String(localized: "The person who shared it may have deleted it, stopped sharing or removed you, or you left it on another device. Ask them for a new invite if you still need it.")
        }
        let names = groups.map(\.name).formatted(.list(type: .and))
        return String(localized: "\(names). The people who shared them may have deleted them, stopped sharing or removed you, or you left them on another device. Ask for a new invite to any you still need.")
    }
}
