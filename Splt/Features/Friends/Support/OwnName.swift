import Foundation

/// Tells your own name from a friend's where people are added, so nobody ends up in their list twice.
enum OwnName {
    /// True for your whole name, and for "You", which is what you are called until you pick one.
    static func matches(_ name: String, me: Person?) -> Bool {
        let typed = name.tidied.matchKey
        guard !typed.isEmpty else { return false }
        return typed == String(localized: "You").matchKey || me?.name.tidied.matchKey == typed
    }
}
