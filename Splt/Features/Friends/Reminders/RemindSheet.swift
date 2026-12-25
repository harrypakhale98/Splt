import SpltCore
import SwiftUI

/// Asks a friend to pay you back: remind them in Splt when you share a group, share a short
/// message, or schedule a reminder for yourself.
struct RemindSheet: View {
    let friend: Person
    /// What the friend owes you, one amount per currency.
    let owed: [Money]
    let groupNames: [String]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(Router.self) private var router
    @Environment(\.dataServices) private var services
    @Environment(\.groupSharing) private var sharing
    @State private var inApp: InAppReminder.State = .unavailable
    @State private var inAppFailed = false
    /// The reminder already set for this friend, if any, and how setting one went.
    @State private var reminder: FriendReminderModel
    @State private var opensAccount = false
    @State private var showsSettingsPrompt = false

    init(friend: Person, owed: [Money], groupNames: [String] = []) {
        self.friend = friend
        self.owed = owed
        self.groupNames = groupNames
        _reminder = State(initialValue: FriendReminderModel(friend: friend))
    }

    private var message: String {
        let text = ReminderMessage.shareText(friendName: friend.name, amounts: owed, groupNames: groupNames, locale: locale)
        guard let line = AccountProfile.shared.paymentLine else { return AppStoreLink.signed(text) }
        return AppStoreLink.signed(text + "\n\n" + line)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RaisedRows {
                        // at the largest text the words alone fill the screen, so the ways to send them come first
                        if !typeSize.isAccessibilitySize { words }
                        if inApp != .unavailable {
                            Button("Remind in Splt", systemImage: "bell", action: remindInApp)
                                .disabled(!inApp.isReady)
                        }
                        ShareLink(item: message, subject: Text("A quick reminder")) {
                            Label("Send Reminder", systemImage: "paperplane")
                        }
                        if typeSize.isAccessibilitySize { words }
                    }
                    .labelStyle(.cardRow)
                } header: {
                    SectionHeader("Message").paperHeader()
                } footer: {
                    if let inAppNote {
                        Text(inAppNote).paperFooter()
                    }
                }
                .raisedSection()
                Section {
                    RaisedRows {
                        ForEach(ReminderDelay.allCases) { delay in
                            Button(delay.title) { schedule(delay) }
                        }
                        // last, so the choices stay put and a second tap on one can't land here
                        if reminder.fireDate != nil {
                            Button("Cancel Reminder", action: cancelReminder)
                        }
                    }
                } header: {
                    reminderHeader.paperHeader()
                } footer: {
                    footer.paperFooter()
                }
                .raisedSection()
            }
            .paperBackground()
            .navigationTitle("Remind \(ReminderMessage.firstName(friend.name))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", role: .close) { dismiss() }
                }
            }
            // Account is a sheet too, so it opens only once this one has gone
            .onDisappear {
                if opensAccount { router.openAccount() }
            }
            .task { await loadInApp() }
            // also when the app comes back, as the reminder may have fired or notifications been turned off
            .task(id: scenePhase) {
                if scenePhase == .active { await reminder.refresh() }
            }
            // a reminder goes when the friend has paid you back
            .task(id: balance) { await reminder.refresh() }
            .task(id: reminder.fireDate) { await refreshWhenDue() }
            .alert("Couldn't Send", isPresented: $inAppFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The reminder couldn't be saved. Try again.")
            }
            .alert("Turn On Notifications?", isPresented: $showsSettingsPrompt) {
                // it opens Account, where the switch is, so it says so
                Button("Open Account") {
                    opensAccount = true
                    dismiss()
                }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text("Reminders need notifications turned on in Account.")
            }
        }
        .halfHeightSheet()
    }

    private var words: some View {
        Text(message)
            .textSelection(.enabled)
    }

    /// What the friend owes you now. `owed` stays as it was when the Friends list opened the sheet.
    private var balance: [Money]? {
        services?.friendsStore.summaries.first { $0.id == friend.id }?.balance
    }

    @ViewBuilder
    private var reminderHeader: some View {
        if let date = reminder.fireDate {
            SectionHeader("Reminder set for \(ReminderMessage.fireTime(date, locale: locale))")
        } else {
            SectionHeader("Remind me")
        }
    }

    /// Follows sync, so a reminder that hasn't left this iPhone never says it was sent.
    private var inAppNote: String? {
        inApp.note(name: ReminderMessage.firstName(friend.name), status: SyncRuntime.shared.status)
    }

    private func loadInApp() async {
        guard let services else { return }
        var synced = await sharing.groupsSharedWithMe()
        // archived groups too, as the reminder state and the balance count them
        let groups = (try? services.groups.groups(includeArchived: true)) ?? []
        for group in groups where group.memberIDs.contains(friend.id) && !synced.contains(group.id) {
            if await sharing.isSharedByMe(groupID: group.id) { synced.insert(group.id) }
        }
        inApp = InAppReminder(services: services).state(for: friend, synced: synced)
    }

    private func remindInApp() {
        guard let services, case .ready(let targets) = inApp else { return }
        do {
            try InAppReminder(services: services).send(to: friend.id, targets: targets)
            inApp = .sent
            Haptics.play(.success)
            if let inAppNote { AccessibilityNotification.Announcement(inAppNote).post() }
        } catch {
            inAppFailed = true
        }
    }

    @ViewBuilder
    private var footer: some View {
        switch reminder.outcome {
        case .notAllowed:
            NotificationsOffNote()
        case .blocked:
            Text("You blocked this person, so there's no reminder.")
        default:
            Text("Only you get this notification.")
        }
    }

    /// Reads the reminder again once it is due, so one that fires while the sheet is open doesn't stay.
    private func refreshWhenDue() async {
        guard let due = reminder.fireDate else { return }
        try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow) + 1))
        guard !Task.isCancelled else { return }
        await reminder.refresh()
    }

    private func schedule(_ delay: ReminderDelay) {
        Task {
            let result = await reminder.schedule(owed: owed, after: delay)
            if case .scheduled(let date) = result {
                let time = ReminderMessage.fireTime(date, locale: locale)
                AccessibilityNotification.Announcement(String(localized: "Reminder set for \(time)")).post()
            }
            if result == .turnedOffInSettings { showsSettingsPrompt = true }
        }
    }

    private func cancelReminder() {
        Task {
            guard await reminder.cancel() else { return }
            AccessibilityNotification.Announcement(String(localized: "Reminder canceled")).post()
        }
    }
}

#if DEBUG
#Preview {
    RemindSheet(
        friend: Person(name: "Maya Chen"),
        owed: [Money(minorUnits: 4_250, currencyCode: "EUR")],
        groupNames: ["Lisbon Trip"]
    )
    .environment(Router())
}
#endif
