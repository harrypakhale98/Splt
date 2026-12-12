import Foundation

/// The name To Split, its notifications and widget give the group a payment would go to.
/// A friend's direct group is named after the friend, since "Direct expenses" says nothing there.
@MainActor
enum SplitTargetName {
    static func of(_ group: SplitGroup, services: DataServices) -> String {
        guard group.kind == .friend else { return group.name }
        let me = (try? services.people.me())?.id
        if let other = group.memberIDs.first(where: { $0 != me }),
           let name = (try? services.people.person(id: other))?.name,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return SettleLeg.displayName(of: group)
    }
}
