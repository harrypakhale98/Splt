import SpltCore
import SwiftUI

/// Records a payment, or every payment you have to make or get in a group. Presented with a `SettleRoute`.
struct SettleUpSheet: View {
    let route: SettleRoute

    @Environment(\.dataServices) private var services
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let services {
            SettleUpContent(route: route, services: services)
        } else {
            NavigationStack {
                EmptyStateView.dataUnavailable
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", role: .close) { dismiss() }
                        }
                    }
            }
        }
    }
}

private struct SettleUpContent: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.settleUndo) private var undoCenter
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverOn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale

    @State private var model: SettleModel
    @State private var ceremony = SettleCeremony.idle
    @State private var payWithFailed = false
    @State private var confirmsDiscard = false
    @State private var detent = PresentationDetent.large
    /// Set once the undo banner is up, so closing the sheet can't show it twice.
    @State private var bannerShown = false

    @Environment(\.dynamicTypeSize) private var typeSize

    /// A short sheet for the receipt, or the full height when large text needs the room.
    private var receiptDetent: PresentationDetent {
        typeSize.isAccessibilitySize ? .large : .fraction(0.72)
    }

    init(route: SettleRoute, services: DataServices) {
        _model = State(initialValue: SettleModel(route: route, services: services))
    }

    private var hasRecorded: Bool { model.receipt != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    SettleHeroCard(model: model, ceremony: ceremony)
                    if ceremony.finished {
                        SettleDoneCard(model: model)
                            .motionTransition(.opacity)
                    } else if !hasRecorded {
                        SettleControls(model: model, onPayWith: { url in Task { await payWith(url) } })
                            .motionTransition(.opacity)
                    }
                    // a payment recorded offline is kept here and sent later, which this says quietly
                    if let offline = OfflineNote.current {
                        offline
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .paperBackground()
            .navigationTitle("Settle Up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !hasRecorded {
                    recordBar
                        .motionTransition(.opacity)
                }
            }
            .task(id: model.receipt?.id) { await runCeremony() }
            .alert(errorTitle, isPresented: errorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .alert("Can't Open \(model.method.title)", isPresented: $payWithFailed) {
                payWithFallbackActions
            } message: {
                Text("\(model.method.title) isn't installed or can't be opened here. You can copy the amount to use somewhere else, or record the payment now and pay later.")
            }
        }
        .guardsUnsavedWork { model.hasUnsavedWork }
        // A swipe down or the VoiceOver escape gesture closes the sheet without Done.
        .onDisappear { showBanner() }
        .presentationDetents([.large, receiptDetent], selection: $detent)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if !hasRecorded {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) {
                    if model.hasUnsavedWork { confirmsDiscard = true } else { dismiss() }
                }
                // on Cancel itself, so the question points at the button that asked
                .confirmationDialog("Discard Changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                    Button("Discard Changes", role: .destructive) { dismiss() }
                    Button("Keep Editing", role: .cancel) {}
                }
            }
        } else if ceremony.finished, voiceOverOn {
            // The sheet closes by itself, except under VoiceOver, which needs a way out.
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: finish)
            }
        }
    }

    /// Counted from the debts, since a sync can bring several down to one while the sheet is open.
    private var recordTitle: LocalizedStringKey {
        model.debts.count > 1 ? "Record \(model.debts.count) Payments" : "Record Payment"
    }

    private var errorTitle: LocalizedStringKey {
        model.debts.count > 1 ? "Couldn't Record Payments" : "Couldn't Record Payment"
    }

    /// The button rides on paper, so the form scrolls underneath it instead of showing through.
    private var recordBar: some View {
        Button(action: record) {
            Text(recordTitle)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .buttonStyle(PrimaryButtonStyle())
        .disabled(!model.canRecord)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(Ink.paper, ignoresSafeAreaEdges: .bottom)
        .overlay(alignment: .top) { Divider().overlay(Ink.hairline) }
    }

    // MARK: Ceremony

    /// Plays the settle moment when a payment is recorded, then closes by itself. Undoing resets it.
    private func runCeremony() async {
        guard let receipt = model.receipt else {
            Motion.perform(Motion.smooth) {
                ceremony = .idle
                detent = .large
            }
            return
        }
        Motion.perform(Motion.smooth) { detent = receiptDetent }
        await SettleCeremony.play(on: $ceremony, reduceMotion: reduceMotion)
        AccessibilityNotification.Announcement(receipt.message).post()
        guard !voiceOverOn else { return }
        try? await Task.sleep(for: SettleTiming.confirmation)
        if model.receipt?.id == receipt.id { finish() }
    }

    private var payWithFallbackActions: some View {
        Group {
            if let amount = model.amount {
                Button("Copy Amount") {
                    UIPasteboard.general.string = amount.plainString(locale: locale)
                }
            }
            if let website = model.method.websiteURL {
                Button("Open \(model.method.title) Website") {
                    model.wentToPay = true
                    openURL(website)
                }
            }
            if model.canRecord {
                Button("Record Payment") {
                    Task {
                        // a failure shows an alert of its own, which would be lost while this one closes
                        await PresentedScreens.waitForAlertToClose()
                        record()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func payWith(_ url: URL) async {
        if await PayWithLauncher().launch(url) == .unavailable {
            payWithFailed = true
        } else {
            model.wentToPay = true
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }

    /// The controls and the record bar fade out together as the ceremony begins.
    private func record() {
        Motion.perform(Motion.smooth) { model.record() }
    }

    private func finish() {
        showBanner()
        dismiss()
    }

    /// Offers the undo banner for the recorded payment, once, however the sheet closes.
    private func showBanner() {
        guard !bannerShown, let receipt = model.receipt else { return }
        bannerShown = true
        undoCenter?.show(receipt)
        ReviewPrompt.shared.settleRecorded()
    }
}

#if DEBUG
#Preview("One payment") {
    let services = SampleData.previewServices()
    let debt = (try? services.groups.balances(for: GroupID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000102")!)).suggestedSettlements.first) ?? nil
    SettleUpSheet(route: SettleRoute(groupID: GroupID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000102")!), debts: debt.map { [$0] } ?? []))
        .environment(\.dataServices, services)
}

#Preview("Several payments") {
    let services = SampleData.previewServices()
    let id = GroupID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000101")!)
    let me = (try? services.people.me()) ?? nil
    let debts = ((try? services.groups.balances(for: id).suggestedSettlements) ?? [])
        .filter { debt in me.map { debt.involves($0.id) } ?? false }
    SettleUpSheet(route: SettleRoute(groupID: id, debts: debts))
        .environment(\.dataServices, services)
}
#endif
