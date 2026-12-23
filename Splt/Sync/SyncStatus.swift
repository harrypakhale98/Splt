import Foundation

/// What sync is doing, in terms Settings can show to a person.
enum SyncStatus: Hashable, Sendable {
    /// Nothing waits to be sent and nothing is being sent or fetched.
    case idle
    /// As `idle`, but some groups are kept on this iPhone only and never sync: another iCloud account
    /// left them here, or their data was deleted from iCloud. The hidden group behind a friend is one
    /// of them only while it holds an expense or payment that is not deleted.
    case idleWithLocalGroups
    case syncing
    /// Changes made here have not reached iCloud, for longer than a send takes, and nothing is wrong
    /// that the person could fix: sync tries again by itself.
    case waitingToSend
    case offline
    case noAccount
    case restricted
    /// A problem that needs attention. The text is already friendly.
    case error(String)
    /// Sync isn't running, for a reason the person can't fix from their iCloud account.
    case unavailable(UnavailableReason)

    /// Why sync isn't running, so Settings can say something specific.
    enum UnavailableReason: Hashable, Sendable {
        /// The first moments after launch, before the iCloud account has been checked.
        case starting
        /// The Simulator, where CloudKit's pushes and sharing don't work.
        case simulator
        /// Tests and Xcode previews.
        case developerBuild
        /// A build signed without the iCloud capability.
        case notSetUp
    }

    var title: String {
        switch self {
        case .idle, .idleWithLocalGroups: String(localized: "Up to Date")
        case .syncing: String(localized: "Syncing")
        case .waitingToSend: String(localized: "Waiting to Send")
        case .offline: String(localized: "Offline")
        case .noAccount: String(localized: "No iCloud Account")
        case .restricted: String(localized: "Restricted")
        case .error: String(localized: "Needs Attention")
        case .unavailable(.starting): String(localized: "Checking")
        case .unavailable(.simulator): String(localized: "Off in Simulator")
        case .unavailable(.developerBuild), .unavailable(.notSetUp): String(localized: "Off")
        }
    }

    var detail: String {
        switch self {
        case .idle:
            String(localized: "Your groups are in sync across your devices and the people you share with.")
        case .idleWithLocalGroups:
            String(localized: "Some groups or expenses are only on this iPhone.")
        case .syncing:
            String(localized: "Sending and receiving changes.")
        case .waitingToSend:
            String(localized: "Some changes haven't reached iCloud yet. Splt keeps trying.")
        case .offline:
            String(localized: "Changes are saved on this iPhone and will sync when you're back online.")
        case .noAccount:
            String(localized: "Sign in to iCloud in the Settings app to share groups with friends.")
        case .restricted:
            String(localized: "iCloud is restricted on this iPhone, so groups stay here.")
        case .error(let message):
            message
        case .unavailable(.starting):
            String(localized: "Checking your iCloud account.")
        case .unavailable(.simulator):
            String(localized: "Sync runs on iPhone. In the Simulator, your groups stay here.")
        case .unavailable(.developerBuild):
            String(localized: "Sync is off while testing. Your groups stay on this iPhone.")
        case .unavailable(.notSetUp):
            String(localized: "This copy was built without iCloud, so your groups stay on this iPhone.")
        }
    }

    var symbolName: String {
        switch self {
        case .idle, .idleWithLocalGroups: "checkmark.icloud"
        case .syncing: "arrow.triangle.2.circlepath.icloud"
        case .waitingToSend: "icloud.and.arrow.up"
        case .offline: "icloud.slash"
        case .noAccount: "person.crop.circle.badge.exclamationmark"
        case .restricted: "lock.icloud"
        case .error: "exclamationmark.icloud"
        case .unavailable(.starting): "icloud"
        case .unavailable: "icloud.slash"
        }
    }

    /// True when changes can reach other devices right now or soon. Changes that are still waiting
    /// to be sent do not stand in the way of anything else, such as inviting someone.
    var isConnected: Bool {
        switch self {
        case .idle, .idleWithLocalGroups, .syncing, .waitingToSend: true
        case .offline, .noAccount, .restricted, .error, .unavailable: false
        }
    }
}
