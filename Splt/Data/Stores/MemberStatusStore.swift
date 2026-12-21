import Foundation
import Observation
import SpltCore

/// Who has each group, for the member rows and the invite screens. Sync fills it from the groups' iCloud
/// shares and empties it when iCloud stops, and screens that read it redraw when it changes. With nothing
/// in it, as in the simulator, tests and with iCloud off, nobody on Splt gets a label.
@MainActor
@Observable
final class MemberStatusStore {
    private(set) var shares: [GroupID: GroupShareState] = [:]
    /// What holds for a group sync has no zone for yet: one made on this phone that is still on its way to iCloud.
    private(set) var unlisted: GroupShareState = .unknown

    func share(for group: GroupID) -> GroupShareState {
        shares[group] ?? unlisted
    }

    func status(of person: Person, in group: GroupID) -> MemberStatus {
        share(for: group).status(of: person)
    }

    /// The members still waiting to get the group, in the order given: everyone added by name, and on
    /// the owner's phone also the people on Splt who have not joined it.
    func waiting(among members: [Person], in group: GroupID) -> [Person] {
        share(for: group).waiting(among: members)
    }

    /// For "2 of 5 joined". Nil when this phone cannot tell for at least one member.
    func summary(of members: [Person], in group: GroupID) -> JoinedSummary? {
        share(for: group).summary(of: members)
    }

    // MARK: Written by sync

    func publish(_ shares: [GroupID: GroupShareState], unlisted: GroupShareState) {
        // only a real change, so screens are not redrawn for every batch sync applies
        if self.shares != shares { self.shares = shares }
        if self.unlisted != unlisted { self.unlisted = unlisted }
    }

    func clear() {
        publish([:], unlisted: .unknown)
    }
}
