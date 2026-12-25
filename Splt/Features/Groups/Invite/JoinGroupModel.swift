import Foundation
import Observation
import SpltCore

/// The state behind "Which One Are You?", shown right after joining from an invite. Choosing someone
/// added by name moves everything added for them over to you, the way Merge does. An invite made for one
/// person puts them first; one for the whole group chat, or a plain iCloud link, lists everyone still waiting.
@MainActor
@Observable
final class JoinGroupModel {
    let groupName: String
    /// A group for two, which has no name of its own to show.
    let isDirectGroup: Bool
    /// The person the invite was made for, while they are still waiting to be claimed.
    private(set) var invited: Person?
    /// What the invited person owes or is owed in this group, in one line.
    private(set) var invitedLine: String?
    /// Everyone else in the group who isn't on Splt yet.
    private(set) var others: [Person] = []
    private(set) var didJoin = false
    var errorMessage: String?

    @ObservationIgnored private let services: DataServices
    @ObservationIgnored private let group: GroupID
    @ObservationIgnored private let merger: any PlaceholderMerging
    @ObservationIgnored private let profile: AccountProfile

    init(
        claim: JoinClaim, services: DataServices, merger: (any PlaceholderMerging)? = nil,
        profile: AccountProfile = .shared
    ) {
        self.services = services
        self.group = claim.group
        self.merger = merger ?? LivePlaceholderMerger(services: services)
        self.profile = profile
        let group = try? services.groups.group(id: claim.group)
        let members = (try? services.people.people(ids: group?.memberIDs ?? [])) ?? []
        let me = try? services.people.me()
        isDirectGroup = group?.kind == .friend
        if let group, group.kind == .friend {
            // a direct group is named after the friend joining it, so it is called after who added them:
            // someone on Splt, which a name nobody has joined as never is
            let inviter = members.first { !$0.isWithoutTheApp && $0.id != me?.id }
            groupName = inviter?.name ?? group.name
        } else {
            groupName = group?.name ?? ""
        }
        // An invite made for someone already on Splt is for them as they are. Taking over a name is only
        // for people added by name, so nobody is offered. A name someone else has joined as is that person
        // now, and is never offered either. One you joined as yourself, from another device or before a
        // reinstall, still is.
        let isForSomeoneOnSplt = claim.person.flatMap { try? services.people.person(id: $0) }
            .map { !services.canBeTakenOver($0, in: claim.group, by: me) } ?? false
        let waiting = isForSomeoneOnSplt ? [] : members.filter { services.canBeTakenOver($0, in: claim.group, by: me) }
        invited = claim.person.flatMap { person in waiting.first { $0.id == person } }
        others = waiting.filter { $0.id != invited?.id }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if let invited {
            let names = Dictionary(members.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let debts = (try? services.groups.balances(for: claim.group).suggestedSettlements) ?? []
            invitedLine = Self.line(for: invited.id, debts: debts, names: names)
        }
    }

    /// Nobody here is waiting to be claimed, so there is nothing to ask.
    var isEmpty: Bool { invited == nil && others.isEmpty }

    func join(as person: Person) {
        do {
            guard let me = try services.people.me() else {
                errorMessage = String(localized: "Something went wrong. Try again.")
                return
            }
            // Someone else may have joined as them here while this was on the screen. The name can still be
            // free in another group, where taking it is not what was asked.
            if let current = try services.people.person(id: person.id), !services.canBeTakenOver(current, in: group, by: me) {
                throw MergeError.notAPlaceholder
            }
            try merger.merge(person.id, into: me.id)
            // someone who never chose a name keeps the one the group knows them by, not "You"
            if !profile.hasChosenName || me.name == String(localized: "You") {
                // Two people can pick the same name at the same moment, and only one of them gets it. So the
                // name waits until iCloud has taken this phone's word, and sync gives it to them then. With
                // nothing to wait for, it is theirs at once.
                let waits = !profile.hasChosenName && services.claimedPlaceholders.noteNameWanted(
                    person.name, earlier: me.name, in: group.description, for: person.id.rawValue
                )
                if !waits { try? profile.takeInvitedName(person.name, people: services.people) }
            }
            didJoin = true
            errorMessage = nil
        } catch let error as MergeError {
            errorMessage = error.joiningMessage(as: person.name)
        } catch {
            errorMessage = String(localized: "Something went wrong. Try again.")
        }
    }

    static func line(for person: PersonID, debts: [Debt], names: [PersonID: String]) -> String {
        let owes = debts.filter { $0.debtor == person }
        let owed = debts.filter { $0.creditor == person }
        if owes.count == 1, let debt = owes.first {
            return String(localized: "You owe \(names[debt.creditor] ?? "") \(debt.amount.formatted())")
        }
        if owes.count > 1 { return String(localized: "You owe \(owes.count) people") }
        if owed.count == 1, let debt = owed.first {
            return String(localized: "\(names[debt.debtor] ?? "") owes you \(debt.amount.formatted())")
        }
        if owed.count > 1 { return String(localized: "\(owed.count) people owe you") }
        return String(localized: "Settled up")
    }
}

extension JoinClaim {
    /// What to ask right after joining `group`, or nil when there is nothing to ask: nobody in it is
    /// waiting to be claimed, so the sheet would open with no one to pick. Every plain iCloud link
    /// leads here (`JoinAs.fromSystem`), and most groups it opens have nobody added by name.
    @MainActor
    static func asking(_ claim: JoinAs, in group: GroupID, services: DataServices) -> JoinClaim? {
        let asked: JoinClaim = switch claim {
        case .person(let person): JoinClaim(group: group, person: person)
        case .askWho: JoinClaim(group: group, person: nil)
        }
        return JoinGroupModel(claim: asked, services: services).isEmpty ? nil : asked
    }
}
