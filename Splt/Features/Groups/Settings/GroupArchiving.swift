import SpltCore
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
    /// Asks before archiving a group other people have. It goes on the row or button that asks, so the
    /// question comes from there.
    func archiveConfirmation(isPresented: Binding<Bool>, archive: @escaping () -> Void) -> some View {
        confirmationDialog("Archive Group?", isPresented: isPresented, titleVisibility: .visible) {
            Button("Archive Group", action: archive)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Archives the group for everyone in it.")
        }
        .dropsQuestionWhenGone(isPresented)
    }

    /// Takes a question back when the row or button it came from goes, as when a sync removes the group.
    /// Otherwise it would come up again by itself if the row or button came back.
    func dropsQuestionWhenGone(_ isPresented: Binding<Bool>) -> some View {
        onDisappear {
            if isPresented.wrappedValue { isPresented.wrappedValue = false }
        }
    }
}

extension Binding where Value == GroupID? {
    /// True only for the row of the group being asked about, and closing one row's question leaves any other alone.
    @MainActor
    func isAsking(about id: GroupID) -> Binding<Bool> {
        Binding<Bool>(
            get: { wrappedValue == id },
            set: { if !$0, wrappedValue == id { wrappedValue = nil } }
        )
    }
}
