import SwiftUI

/// The preference, sync, import, backup and about sections of the Account screen.
struct SettingsSections: View {
    /// Whether Import, pushed from here, holds matching that isn't imported yet.
    @Binding var importHoldsWork: Bool
    @Environment(Router.self) private var router
    @Environment(AppLock.self) private var lock
    @Environment(\.scenePhase) private var scenePhase
    @State private var permission = NotificationPermission()
    @State private var lockKind = BiometricKind.faceID
    @State private var lockAvailable = true
    private let preferences = Preferences()

    var body: some View {
        Section {
            RaisedRows {
                NavigationLink {
                    CurrencyPickerView()
                } label: {
                    LabeledContent(
                        "Default Currency",
                        value: CurrencyCatalog.name(for: preferences.defaultCurrencyCode)
                    )
                }
                Picker("Appearance", selection: preferences.$appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .tint(Ink.text)
                Toggle("Haptics", isOn: preferences.$hapticsEnabled)
                    .tint(Ink.switchOn)
                Toggle("Notifications", isOn: preferences.$notificationsEnabled)
                    .tint(Ink.switchOn)
                    .task(id: preferences.notificationsEnabled) { await permission.check() }
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active {
                            Task { await permission.check() }
                            refreshLock()
                        }
                    }
                Toggle("Require \(lockKind.name)", isOn: lockBinding)
                    .tint(Ink.switchOn)
                    // a phone without a passcode can't lock anything, but one already on can still be turned off
                    .disabled(!lockAvailable && !preferences.biometricLockEnabled)
                    .accessibilityIdentifier("account.biometricLock")
                    .onAppear(perform: refreshLock)
            }
        } header: {
            SectionHeader("Preferences").plainListHeader()
        } footer: {
            // nothing at all when there is nothing to say, so no empty element is left for VoiceOver
            if permission.isBlocked || !lockAvailable || preferences.biometricLockEnabled {
                VStack(alignment: .leading, spacing: 0) {
                    // turning the toggle on can't work until notifications are allowed in the Settings app
                    if permission.isBlocked { NotificationsOffNote() }
                    if !lockAvailable {
                        Text("Set a passcode on your iPhone to lock Splt with \(lockKind.name).")
                            .font(.footnote)
                            .sectionFooterStyle()
                    } else if preferences.biometricLockEnabled {
                        Text("Splt asks for \(lockKind.name) when you open it, and again if you have been away for more than \(Int(AppLock.gracePeriod)) seconds.")
                            .font(.footnote)
                            .sectionFooterStyle()
                    }
                }
                .listRowBackground(Ink.paper)
                .listRowSeparator(.hidden)
            }
        }
        .paperSection()

        SyncStatusSection()

        Section {
            RaisedRows {
                NavigationLink("Catch Payments") {
                    PaymentCaptureSetupView()
                }
                .accessibilityIdentifier("account.catchPayments")
                NavigationLink("Import") {
                    GroupImportView(hasUnsavedWork: $importHoldsWork)
                }
            }
        } header: {
            SectionHeader("Data").plainListHeader()
        }
        .paperSection()

        BackupSection()

        Section {
            RaisedRows {
                LabeledContent("Version", value: AppInfo.versionDescription)
                LabeledContent("License") {
                    Text("All rights reserved")
                }
                Link("Support", destination: AppInfo.supportURL)
                    .foregroundStyle(Ink.text)
                Link("Privacy Policy", destination: AppInfo.privacyURL)
                    .foregroundStyle(Ink.text)
                Button("Show Welcome Tour") {
                    router.showWelcomeTour()
                }
                .foregroundStyle(Ink.text)
                .accessibilityIdentifier("account.welcomeTour")
            }
        } header: {
            SectionHeader("About").plainListHeader()
        }
        .paperSection()
    }

    /// Turning it on or off asks for Face ID first: on, so the lock is never on without a way to open it,
    /// off, so a borrowed unlocked phone can't switch it off.
    private var lockBinding: Binding<Bool> {
        Binding(
            get: { preferences.biometricLockEnabled },
            set: { isOn in
                guard isOn else {
                    Task {
                        if await lock.confirmDisabling() { preferences.biometricLockEnabled = false }
                    }
                    return
                }
                Task {
                    if await lock.confirmEnabling() { preferences.biometricLockEnabled = true }
                }
            }
        )
    }

    private func refreshLock() {
        lockKind = lock.kind
        lockAvailable = lock.isAvailable
    }
}

extension View {
    /// A plain List section without the lines around it. It sets no row background, which would replace the
    /// card behind raised rows, so a footer brings its own: `.listRowBackground(Ink.paper)` and
    /// `.listRowSeparator(.hidden)`. Without them a plain list in a sheet backs it with a lighter band.
    func paperSection() -> some View {
        listSectionSeparator(.hidden)
    }
}

extension View {
    /// Plays feedback for toggles and asks for notification permission when it is turned on.
    func settingsBehavior() -> some View {
        modifier(SettingsBehavior())
    }
}

private struct SettingsBehavior: ViewModifier {
    @Environment(\.dataServices) private var services
    private let preferences = Preferences()

    func body(content: Content) -> some View {
        content
            .haptic(.selection, trigger: preferences.hapticsEnabled)
            .onChange(of: preferences.notificationsEnabled) { _, isOn in
                let unread = (try? services?.activity.unreadCount()) ?? 0
                guard isOn else {
                    // reminders, payment nudges, the evening summary and trip wrap-ups scheduled while it was on would still arrive
                    Task {
                        await ReminderScheduler().cancelAll()
                        await PaymentNotifier.cancelAll()
                        await AppIconBadge().show(unread: unread)
                    }
                    return
                }
                Task {
                    if await SyncRuntime.shared.requestNotificationAuthorization() == false {
                        preferences.notificationsEnabled = false
                    }
                    await AppIconBadge().show(unread: unread)
                }
            }
    }
}

