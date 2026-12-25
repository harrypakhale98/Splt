import Foundation

/// Keeps Siri and Shortcuts from reading or changing Splt's data past the Face ID lock. They run
/// without the app's lock screen, so with the lock on they ask for Face ID themselves.
enum IntentLock {
    /// While the lock is on, Siri and Shortcuts are given no friend's or group's name, since they show and say names
    /// without asking for Face ID.
    static func hidesNames(store: UserDefaults = .standard) -> Bool {
        NotificationPrivacy.isHidingDetails(store: store)
    }

    @MainActor
    static func requireUnlocked(
        store: UserDefaults = .standard, authenticator: any OwnerAuthenticating = BiometricAuth()
    ) async throws {
        guard store.bool(forKey: Preferences.Key.biometricLockEnabled) else { return }
        // a phone that lost its passcode drops the lock, as in the app, rather than strand its owner
        if authenticator.isPasscodeMissing() { return }
        guard await authenticator.authenticate(reason: String(localized: "Unlock Splt")) else {
            throw IntentError.locked
        }
    }
}
