import SwiftUI

/// How to send payments to Splt: a Wallet automation, bank texts and emails, screenshots and pasting.
/// Shortcuts has no way for an app to make the automation itself, so this shows the steps and then
/// confirms the first payment that arrives.
struct PaymentCaptureSetupView: View {
    /// True in a sheet of its own, which needs a way out.
    var showsClose = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var inbox = PaymentInbox.shared
    @State private var notificationsOn = Preferences().notificationsEnabled
    @State private var permission = NotificationPermission()

    var body: some View {
        List {
            Section {
                Text("Splt can catch payments as you make them and keep them in To Split until you decide. They stay on this iPhone, and Splt never asks for your bank login.")
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
                    // on the edge the headers and footers below keep
                    .padding(.horizontal, Depth.pageMargin + 4)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            .paperSection()

            Section {
                RaisedRows {
                    step(1, "Open Shortcuts, tap Automation, then the + button.")
                    step(2, "Choose Wallet, pick your cards and turn on Run Immediately. It's easy to miss.")
                    step(3, "Tap Next, then New Blank Automation, and add Splt's Log Payment action.")
                    step(4, "Set Merchant to Shortcut Input › Merchant and Amount to Shortcut Input › Amount.")
                    if let url = URL(string: "shortcuts://") {
                        Link(destination: url) {
                            Label("Open Shortcuts", systemImage: "arrow.up.forward.app")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityIdentifier("setup.openShortcuts")
                    }
                    status
                }
            } header: {
                SectionHeader("Apple Pay").plainListHeader()
            } footer: {
                footnote("Not every till tells Wallet about a payment, and Mac and iPad payments aren't sent, so add anything missed by hand.")
            }
            .paperSection()

            if !notificationsOn || permission.isBlocked {
                Section {
                    RaisedRows {
                        if permission.isBlocked {
                            // the button can't work until notifications are allowed in the Settings app
                            NotificationsOffNote()
                        } else {
                            Button("Turn On Notifications") {
                                Task {
                                    await NotificationAsk.turnOn()
                                    notificationsOn = Preferences().notificationsEnabled
                                    await permission.check()
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } header: {
                    SectionHeader("Reminders").plainListHeader()
                } footer: {
                    footnote("Splt sends one list in the evening, and a nudge a while after a big or shared-looking payment. On a trip, the nudge comes right away.")
                }
                .paperSection()
            }

            Section {
                RaisedRows {
                    step(1, "In Shortcuts, make an automation for Message, or Email, from your bank.")
                    step(2, "Set Message Contains to a word your bank uses, like debited or spent, and turn on Run Immediately.")
                    step(3, "Add Splt's Log Payment from Text action and give it the message.")
                }
            } header: {
                SectionHeader("Bank texts and emails").plainListHeader()
            } footer: {
                footnote("Splt skips one-time codes, offers and refunds, and never keeps the text, only the shop and the amount.")
            }
            .paperSection()

            Section {
                RaisedRows {
                    Label("Share a screenshot of a payment or receipt to Splt.", systemImage: "square.and.arrow.up")
                        .frame(minHeight: 44, alignment: .leading)
                    Label("Copy a bank text. In a new expense, tap the wand next to the title and choose Paste.", systemImage: "doc.on.clipboard")
                        .frame(minHeight: 44, alignment: .leading)
                    Label("Say “Split my last payment in Splt” to Siri.", systemImage: "mic")
                        .frame(minHeight: 44, alignment: .leading)
                }
                .font(.subheadline)
                .foregroundStyle(Ink.text)
            } header: {
                SectionHeader("Other ways").plainListHeader()
            }
            .paperSection()

            let muted = inbox.state.merchants.filter(\.value.isMuted).keys.sorted()
            if !muted.isEmpty {
                Section {
                    RaisedRows {
                        ForEach(muted, id: \.self) { key in
                            HStack {
                                Text(key.capitalized)
                                    .foregroundStyle(Ink.text)
                                Spacer()
                                Button {
                                    inbox.setMuted(false, merchantKey: key)
                                } label: {
                                    // the label fills a 44 point tall target, so a tap finds the button and not just its word
                                    Text("Unmute").frame(minHeight: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                            }
                            .frame(minHeight: 44)
                        }
                    }
                } header: {
                    SectionHeader("Muted").plainListHeader()
                } footer: {
                    footnote("Payments from these places still arrive, under Everything Else, without a nudge.")
                }
                .paperSection()
            }
        }
        .listStyle(.plain)
        .paperBackground()
        .navigationTitle("Catch Payments")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsClose {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", role: .close) { dismiss() }
                }
            }
        }
        .onAppear { inbox.reload() }
        // also when the person comes back from the Settings app
        .task(id: scenePhase) {
            if scenePhase == .active { await permission.check() }
        }
    }

    @ViewBuilder
    private var status: some View {
        if let last = inbox.state.lastWalletCaptureAt {
            Label("Working. Last payment caught \(last.formatted(.relative(presentation: .named))).", systemImage: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(Ink.owed)
                .frame(minHeight: 44, alignment: .leading)
        } else {
            Label("Waiting for your first tap. Pay with Apple Pay anywhere to try it.", systemImage: "wave.3.right")
                .font(.subheadline)
                .foregroundStyle(Ink.secondary)
                .frame(minHeight: 44, alignment: .leading)
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(number, format: .number)
                .font(.headline.monospacedDigit())
                .foregroundStyle(Ink.text)
                .frame(minWidth: 20)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(Ink.text)
        }
        .accessibilityElement(children: .combine)
    }

    private func footnote(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.footnote)
            .sectionFooterStyle()
            // a plain list gives a footer its own backing and line, which show on paper
            .listRowBackground(Ink.paper)
            .listRowSeparator(.hidden)
    }
}
