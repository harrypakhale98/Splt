import SwiftUI

/// What the iCloud row says for each sync state.
enum SyncStatusPresentation {
    static func detail(for status: SyncStatus) -> String {
        switch status {
        case .noAccount:
            String(localized: "To share groups with friends, open the Settings app, tap your name, choose iCloud and turn it on. Until then your groups stay on this iPhone.")
        default:
            status.detail
        }
    }

    /// Whether the status is a problem worth marking outside Account. Having no iCloud is a choice, not a problem.
    static func needsAttention(_ status: SyncStatus) -> Bool {
        if case .error = status { true } else { false }
    }

    /// Whether the row has the status's icon: only while groups are not syncing, so it catches the eye when there
    /// is something to know. No other row of Account has one.
    static func showsIcon(for status: SyncStatus) -> Bool {
        switch status {
        case .idle, .idleWithLocalGroups, .syncing, .waitingToSend: false
        case .error, .offline, .noAccount, .restricted, .unavailable: true
        }
    }

    static func tint(for status: SyncStatus) -> Color {
        switch status {
        case .error: Ink.owe
        case .idle, .idleWithLocalGroups, .offline, .noAccount, .restricted, .unavailable, .syncing, .waitingToSend:
            Ink.secondary
        }
    }
}

/// The Sync section of Settings, showing the live state of iCloud sync.
struct SyncStatusSection: View {
    private let runtime = SyncRuntime.shared

    var body: some View {
        SyncStatusSectionContent(status: runtime.status)
    }
}

struct SyncStatusSectionContent: View {
    let status: SyncStatus

    var body: some View {
        Section {
            LabeledContent {
                Text(status.title)
            } label: {
                if SyncStatusPresentation.showsIcon(for: status) {
                    Label {
                        Text("iCloud Sync")
                    } icon: {
                        Image(systemName: status.symbolName)
                            .foregroundStyle(SyncStatusPresentation.tint(for: status))
                    }
                    .labelStyle(.cardRow)
                } else {
                    Text("iCloud Sync")
                }
            }
            .accessibilityElement(children: .combine)
            .raisedRow()
        } header: {
            SectionHeader("Sync").paperHeader()
        } footer: {
            Text(SyncStatusPresentation.detail(for: status))
                .paperFooter()
        }
        .paperSection()
    }
}

#Preview("Up to date") {
    Form { SyncStatusSectionContent(status: .idle) }
}

#Preview("No account") {
    Form { SyncStatusSectionContent(status: .noAccount) }
}

#Preview("Unavailable") {
    Form { SyncStatusSectionContent(status: .unavailable(.simulator)) }
}

#Preview("Error") {
    Form { SyncStatusSectionContent(status: .error("iCloud storage is full.")) }
}
