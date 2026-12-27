import Foundation
import SpltCore

/// What a friend's one-to-one group is called. It is stored under the friend's name as whoever made it
/// typed it, so shown as it is stored, the friend would see their own name at the top of the screen.
enum DirectGroupName {
    /// In the app: the other person's name as it is now. Any other group's own name.
    static func title(of group: SplitGroup, me: PersonID?, people: [PersonID: Person]) -> String {
        guard group.kind == .friend else { return group.name }
        let other = group.memberIDs.first { $0 != me }.flatMap { people[$0]?.name.tidied } ?? ""
        return other.isEmpty ? SettleLeg.displayName(of: group) : other
    }

    /// In what the other person is sent: your name. Splt until you have picked one, since "You" would read
    /// as the friend.
    static func sent(by me: Person?) -> String {
        guard let name = me?.name.tidied, !name.isEmpty, name != String(localized: "You") else { return "Splt" }
        return name
    }
}

extension BalanceSnapshot {
    /// Names a one-to-one group in a link after who sends it, not after the friend who reads it. The page calls
    /// every link named after someone in it "Shared expenses" (`isDirect` in `website/b/`), so keep it a name.
    mutating func nameAfterSender(_ me: Person?) {
        groupName = Self.clipped(DirectGroupName.sent(by: me), limit: Self.titleLimit, fallback: "Splt")
    }
}
