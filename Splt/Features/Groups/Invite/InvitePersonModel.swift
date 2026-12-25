import Foundation
import Observation
import SpltCore

/// Who an invite is for: one person still waiting to join, or anyone, with everyone in the group who is
/// still waiting to pick from.
enum Invitee: Identifiable, Hashable {
    case person(Person)
    case everyone

    var id: String {
        switch self {
        case .person(let person): person.id.rawValue.uuidString
        case .everyone: "everyone"
        }
    }
}

/// Builds an invite for people who don't have the group yet: the group's iCloud invite plus who it is for,
/// on the invite page, so they see their balance before installing and join as themselves. Someone added
/// by name takes that name over when they join. A friend already on Splt joins as they are.
@MainActor
@Observable
final class InvitePersonModel {
    enum State: Equatable {
        case loading
        /// The group is shared and only invited people can join. Nothing was changed.
        case inviteOnly
        case ready(Links)
        /// iCloud is off, so there is no invite anyone else can open.
        case needsICloud
        case failed(String)
    }

    /// The link to send, and a shorter one without recent expenses for the QR code, which a camera reads
    /// more easily the less it holds.
    struct Links: Equatable {
        var send: URL
        var scan: URL
    }

    /// Where Send Invite goes straight to, for someone added from Contacts.
    enum Recipient: Equatable {
        case phone(String)
        case email(String)

        init?(contactHint: String?) {
            guard let hint = contactHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty else { return nil }
            if hint.contains("@") {
                self = .email(hint)
            } else if hint.filter(\.isNumber).count >= 5 {
                // a text can't go to an extension
                self = .phone(ContactNumber.main(hint))
            } else {
                return nil
            }
        }

        var address: String {
            switch self {
            case .phone(let number): number
            case .email(let address): address
            }
        }
    }

    let groupID: GroupID
    let invitee: Invitee
    private(set) var groupName = ""
    /// Everyone still waiting to join, for an invite to all of them: the people added by name, and on the
    /// phone of the person who owns the group also the friends on Splt who have not joined it
    /// (`MemberStatus`). A phone that cannot tell lists only the people added by name.
    private(set) var waiting: [Person] = []
    /// The group's members in order, so a disc has the color it has everywhere in the group.
    private(set) var memberIDs: [PersonID] = []
    private(set) var state: State = .loading
    /// Whether the link and the QR code let whoever opens them send an expense, a payment or item picks
    /// back. On each time the sheet opens, as for a balance link. Off, neither of them carries a reply code.
    var allowsReplies = true {
        didSet {
            guard allowsReplies != oldValue, case .ready = state, let made else { return }
            remake(from: made)
        }
    }

    /// What the links on the screen were made from, so the switch changes them without asking iCloud again.
    private struct Contents {
        var shareURL: URL
        var group: SplitGroup
        var me: PersonID?
        var people: [PersonID: Person]
        var expenses: [Expense]
        var balances: GroupBalances?
        var share: GroupShareState
        var madeAt: Date
    }

    @ObservationIgnored private var made: Contents?
    @ObservationIgnored private let services: DataServices
    /// Remembers the reply code in each link, so what a friend without an iPhone sends back can be added here.
    @ObservationIgnored private let replies: BalanceReplyStore
    @ObservationIgnored private let now: () -> Date
    /// A friend's direct group, which is named after the friend, so the invite never says its name.
    @ObservationIgnored private let isDirect: Bool

    init(
        groupID: GroupID, invitee: Invitee, services: DataServices, replies: BalanceReplyStore = BalanceReplyStore(),
        now: @escaping () -> Date = Date.init
    ) {
        self.groupID = groupID
        self.services = services
        self.replies = replies
        self.now = now
        let group = try? services.groups.group(id: groupID)
        let me = try? services.people.me()
        let isDirect = group?.kind == .friend
        self.isDirect = isDirect
        // there is only one person a one-to-one invite can be for, so it is always theirs
        let other = isDirect ? group?.memberIDs.first { $0 != me?.id }.flatMap { try? services.people.person(id: $0) } : nil
        self.invitee = other.map(Invitee.person) ?? invitee
        // the friend joins you, not a group named after them
        groupName = isDirect ? DirectGroupName.sent(by: me) : (group?.name ?? "")
        waiting = Self.waiting(in: group, services: services)
        memberIDs = group?.memberIDs ?? []
    }

    private static func waiting(in group: SplitGroup?, services: DataServices) -> [Person] {
        guard let group, let members = try? services.people.people(ids: group.memberIDs) else { return [] }
        return services.memberStatus.waiting(among: members, in: group.id)
    }

    /// Your one-to-one expenses with a friend, rather than a group.
    var isDirectGroup: Bool { isDirect }

    var person: Person? {
        if case .person(let person) = invitee { return person }
        return nil
    }

    var firstName: String { person.map { ReminderMessage.firstName($0.name) } ?? "" }

    var title: String {
        person == nil ? String(localized: "Invite People") : String(localized: "Invite \(firstName)")
    }

    /// Under the message: who the link is for, and where Send Invite writes to when it writes to someone.
    func footer(sendsTo address: String?) -> String {
        let anyone = String(localized: "Anyone with the link can join and add expenses.")
        guard let person else {
            if waiting.isEmpty { return anyone }
            return String(localized: "Send it to the group chat. People added by name pick that name when they join, so they keep everything already added for them.")
                + " " + anyone
        }
        // only someone added by name has expenses waiting for whoever joins as them
        let base = services.memberStatus.status(of: person, in: groupID) == .notOnSplt
            ? String(localized: "The link is made for \(firstName), so joining keeps everything already added for \(person.name).")
            : String(localized: "The link is made for \(firstName).")
        let footer = base + " " + anyone
        guard let address else { return footer }
        return footer + " " + String(localized: "Send Invite writes to \(address).")
    }

    /// The words sent with the link. The link goes after them. They hold for anyone who sends or gets it:
    /// a member can pass on an invite to someone another member added, who may owe or be owed.
    var message: String {
        // the page the link opens shows balances in any browser, but only an iPhone can join
        words + " " + String(localized: "Joining needs an iPhone, but the link shows the balances on any phone.")
    }

    private var words: String {
        if person == nil {
            // a direct group has no name of its own to join
            if isDirect { return String(localized: "Join me on Splt to see who owes what and add expenses too.") }
            // nobody was added, so there is nobody to say it to and no name to pick
            if waiting.isEmpty {
                return String(localized: "Join \(groupName) on Splt to see who owes what and add expenses too.")
            }
            return String(localized: "Hi everyone, join \(groupName) on Splt to see who owes what and add expenses too. If it asks, pick your name.")
        }
        if isDirect {
            return String(localized: "Hi \(firstName), join me on Splt to see who owes what and add expenses too.")
        }
        return String(localized: "Hi \(firstName), join \(groupName) on Splt to see who owes what and add expenses too.")
    }

    /// The message and the link, as Copy Message and Messages send them.
    func text(with link: URL) -> String {
        message + "\n" + link.absoluteString
    }

    var recipient: Recipient? { Recipient(contactHint: person?.contactHint) }

    func load(using sharing: any GroupSharing) async {
        state = .loading
        do {
            if try await sharing.isInviteOnly(groupID: groupID) {
                state = .inviteOnly
            } else {
                state = try await links(sharing: sharing)
            }
        } catch {
            state = .failed(Self.message(for: error))
        }
    }

    /// The owner asked for a link anyone can use, so the share is opened and the invite made.
    func openToAnyone(using sharing: any GroupSharing) async {
        state = .loading
        do {
            state = try await links(sharing: sharing)
        } catch {
            state = .failed(Self.message(for: error))
        }
    }

    private static func message(for error: any Error) -> String {
        // someone who joined can pass the link on, but only while the owner keeps it open
        if case SyncError.linkNotOpen = error {
            return String(localized: "This group's invite link is off. Ask the person who shared the group to send the invite.")
        }
        return SyncFailure.message(for: error)
    }

    private func links(sharing: any GroupSharing) async throws -> State {
        var shareURL = try await sharing.inviteURL(for: groupID, groupName: groupName)
        if shareURL.scheme == DeepLink.scheme {
            #if DEBUG
            // the sample trip has no iCloud, so it gets a stand-in invite to show the screens with
            if ProcessInfo.processInfo.arguments.contains("-sampledata"), let sample = URL(string: Self.sampleShareURL) {
                shareURL = sample
            } else {
                return .needsICloud
            }
            #else
            return .needsICloud
            #endif
        }
        guard let group = try services.groups.group(id: groupID) else { throw DataError.notFound("group \(groupID)") }
        // asked again now: making the invite reads the share, which can be the first time this phone learns who has joined
        waiting = Self.waiting(in: group, services: services)
        // everyone, not only members: someone who left can still have paid a recent expense or be owed
        let people = try services.people.allPeople()
        let contents = Contents(
            shareURL: shareURL,
            group: group,
            me: try services.people.me()?.id,
            people: Dictionary(people.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            expenses: try services.expenses.expenses(in: groupID),
            balances: try? services.groups.balances(for: groupID),
            share: services.memberStatus.share(for: groupID),
            madeAt: now()
        )
        made = contents
        return .ready(try links(from: contents))
    }

    private func remake(from contents: Contents) {
        do {
            state = .ready(try links(from: contents))
        } catch {
            state = .failed(Self.message(for: error))
        }
    }

    private func links(from contents: Contents) throws -> Links {
        // A friend without an iPhone can send an expense or a payment back from the page, as from a balance
        // link. Both links number the same people, so one code answers for either.
        let replyToken = allowsReplies ? replies.token(
            for: groupID,
            people: BalanceSnapshot.memberOrder(
                group: contents.group, expenses: contents.expenses, balances: contents.balances
            ),
            listed: BalanceSnapshot.listedExpenses(contents.expenses),
            afterRemoval: services.lastRemoval(in: groupID)
        ) : nil
        func link(withExpenses: Bool) throws -> URL {
            var snapshot = BalanceSnapshot(
                group: contents.group,
                me: contents.me,
                people: contents.people,
                expenses: contents.expenses,
                balances: contents.balances,
                includesExpenses: withExpenses,
                now: contents.madeAt,
                invite: person.map { (contents.shareURL, $0.id) },
                inviteEveryone: person == nil ? (contents.shareURL, waiting.map(\.id)) : nil,
                replyToken: replyToken,
                share: contents.share
            )
            if isDirect { snapshot.nameAfterSender(contents.me.flatMap { contents.people[$0] }) }
            return try BalanceLink.url(for: snapshot)
        }
        return Links(send: try link(withExpenses: true), scan: try link(withExpenses: false))
    }

    static let sampleShareURL = "https://www.icloud.com/share/0SampleInviteForTheSampleTrip"
}
