import SwiftUI

/// One quiet line while sync is offline, where money moves: under the group screen's picker and in the
/// settle sheet. It says what Account says about being offline. No banner and no color, since nothing is
/// wrong: changes are kept on this phone. The Account button's badge stays for errors only.
struct OfflineNote: View {
    let text: String

    /// The line for sync's status now, or nil when it isn't offline. Callers leave it out when nil, so a
    /// list gets no empty row.
    @MainActor
    static var current: OfflineNote? {
        text(for: SyncRuntime.shared.status).map(OfflineNote.init)
    }

    static func text(for status: SyncStatus) -> String? {
        status == .offline ? status.detail : nil
    }

    /// Why iCloud can't be checked for groups yet, on a phone that hasn't read them from it before: it is
    /// offline or in trouble, so nothing is on its way and a spinner would wait for good. Nil otherwise.
    static func groupsNotChecked(for status: SyncStatus) -> String? {
        switch status {
        case .offline: String(localized: "You're offline, so Splt can't check iCloud for your groups yet.")
        case .error: String(localized: "Splt can't reach iCloud right now, so your groups may not all be here yet.")
        case .idle, .idleWithLocalGroups, .syncing, .waitingToSend, .noAccount, .restricted, .unavailable: nil
        }
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Ink.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("offline.note")
    }
}
