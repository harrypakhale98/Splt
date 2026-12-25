import SwiftUI

/// What every delete does once it worked, whether an expense, a group, a friend or a comment went.
enum DeletionFeedback {
    /// Plays the warning haptic and has VoiceOver say what is gone, such as "Expense deleted". Not for a
    /// delete that failed: its alert says so.
    @MainActor
    static func give(_ announcement: String) {
        Haptics.play(.warning)
        AccessibilityNotification.Announcement(announcement).post()
    }
}
