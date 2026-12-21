import SwiftUI

/// Archiving puts a group away for everyone who has it, because the group itself is shared. So a group
/// other people have asks first, and one that is only yours is archived at once.
enum GroupArchiving {
    /// The one rule, for the Groups list and Group Settings. `sharedWithMe` and `sharedByMe` are sync's
    /// answers, which hold with no network. The share state catches a share sync has read, such as one
    /// with people who joined.
    static func asksFirst(share: GroupShareState, sharedWithMe: Bool, sharedByMe: Bool) -> Bool {
        if sharedWithMe || sharedByMe { return true }
        if case .shared = share { return true }
        return false
    }
}

extension View {
    /// Asks before archiving a group other people have. `item` is the one waiting for an answer.
    func archiveConfirmation<Item>(for item: Binding<Item?>, archive: @escaping (Item) -> Void) -> some View {
        confirmationDialog(
            "Archive Group?",
            isPresented: Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } }),
            titleVisibility: .visible,
            presenting: item.wrappedValue
        ) { pending in
            Button("Archive Group") { archive(pending) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Archives the group for everyone in it.")
        }
    }
}
