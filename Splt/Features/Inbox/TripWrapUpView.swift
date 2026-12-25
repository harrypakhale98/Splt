import SpltCore
import SwiftUI

/// Every payment from a finished trip with a switch, all on but the ones that look added already. Turn off the
/// ones that were only yours, and the rest go to the trip in one tap, paid by you and split the group's usual way.
struct TripWrapUpView: View {
    let wrapUp: InboxReview.WrapUp
    let controller: InboxController

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(Router.self) private var router
    @State private var choices: WrapUpChoices
    /// The payments listed: every one, then only those still to decide once a try has stopped part way.
    @State private var payments: [PendingPayment]
    @State private var confirmsDiscard = false

    init(wrapUp: InboxReview.WrapUp, controller: InboxController) {
        self.wrapUp = wrapUp
        self.controller = controller
        _choices = State(initialValue: WrapUpChoices(payments: wrapUp.payments, added: controller.alreadyAdded(in: wrapUp)))
        _payments = State(initialValue: wrapUp.payments)
    }

    private var footer: String {
        let text = String(localized: "Turn off anything that was only yours. The rest is added to \(wrapUp.trip.name), paid by you and split the group's usual way.")
        guard payments.contains(where: { choices.added[$0.id] != nil }) else { return text }
        return text + " " + String(localized: "Anything that looks already added is off. It leaves To Split without being added again.")
    }

    var body: some View {
        // large text has no room beside the shop, so the amount goes underneath it
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        NavigationStack {
            List {
                Section {
                    RaisedRows {
                        ForEach(payments) { payment in
                            Toggle(isOn: binding(for: payment.id)) {
                                layout {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(payment.merchant)
                                            .foregroundStyle(Ink.text)
                                        Text(PaymentWhen.textWithTime(for: payment))
                                            .font(.footnote)
                                            .foregroundStyle(Ink.secondary)
                                        if let match = choices.added[payment.id] {
                                            Text("Looks already added as “\(match.expense.title)”")
                                                .font(.footnote)
                                                .foregroundStyle(Ink.secondary)
                                        }
                                    }
                                    if !stacked { Spacer(minLength: 8) }
                                    Text(MoneyFormatting.magnitudeString(payment.amount))
                                        .font(Typeface.figure)
                                        .foregroundStyle(Ink.text)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.6)
                                        .layoutPriority(1)
                                }
                            }
                            .tint(Ink.switchOn)
                        }
                    }
                } footer: {
                    Text(footer)
                        .paperFooter()
                }
                .paperSection()
            }
            .listStyle(.plain)
            .paperBackground()
            // the text below names the trip, whose name rarely fits beside the two buttons
            .navigationTitle("Wrap Up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) {
                        if choices.isChanged { confirmsDiscard = true } else { dismiss() }
                    }
                    // on Cancel itself, so the question points at the button that asked
                    .confirmationDialog("Discard Changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                        Button("Discard Changes", role: .destructive) { dismiss() }
                        Button("Keep Editing", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, action: finish)
                        .accessibilityIdentifier("wrapUp.split")
                }
            }
            // here and not on the list behind, whose alert would close this sheet and lose what was turned off
            .alert("Couldn't Split", isPresented: errorShown) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(controller.wrapUpError ?? "")
            }
        }
        // once anything has been turned on or off, closing the sheet would lose that
        .guardsUnsavedWork { choices.isChanged }
    }

    private var confirmTitle: String {
        let amounts = payments.filter { choices.kept.contains($0.id) }.map(\.amount)
        guard !amounts.isEmpty else { return String(localized: "Done") }
        return String(localized: "Split \(amounts.count) · \(MoneyFormatting.total(amounts))")
    }

    private var errorShown: Binding<Bool> {
        Binding(get: { controller.wrapUpError != nil }, set: { if !$0 { controller.wrapUpError = nil } })
    }

    private func binding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { choices.kept.contains(id) },
            set: { isOn in if isOn { choices.kept.insert(id) } else { choices.kept.remove(id) } }
        )
    }

    private func finish() {
        guard controller.wrapUp(wrapUp, choices: &choices) else {
            // what this try saved before it stopped is done, so only the rest stays, each as it was left
            Motion.perform(Motion.smooth) { payments = controller.undecided(in: wrapUp, choices: choices) }
            return
        }
        let trip = wrapUp.trip.id.rawValue
        let splitAny = !choices.kept.isEmpty
        dismiss()
        // a link that waited for this sheet opens now, and wins over the trip's page
        guard !router.formWasSaved(), splitAny else { return }
        // the trip's own page has the recap, now with everything in it
        router.open(.group(trip))
    }
}

/// Which payments of a wrap-up are on, and which look added already. Those start off, and one left that way is
/// linked to its expense when the trip is wrapped up, never marked Mine.
struct WrapUpChoices: Equatable {
    var kept: Set<UUID>
    private(set) var added: [UUID: AlreadyAdded.Match]
    /// The expense each try has made so far, by payment, so trying again never makes one a second time.
    var made: [UUID: Expense] = [:]
    /// What would be on if the person had touched nothing.
    private var untouched: Set<UUID>

    /// True once the person has turned something on or off, which closing the sheet would lose.
    var isChanged: Bool { kept != untouched }

    init(payments: [PendingPayment], added: [UUID: AlreadyAdded.Match] = [:]) {
        kept = Set(payments.map(\.id)).subtracting(added.keys)
        untouched = kept
        self.added = added
    }

    /// Takes in what looks added now. One found since the sheet opened is turned off. One whose expense has gone is
    /// turned on again if it still waits, since nobody said it was only theirs. True when any was turned on or off.
    mutating func update(added latest: [UUID: AlreadyAdded.Match], waiting: Set<UUID>) -> Bool {
        let before = kept
        let found = Set(latest.keys).subtracting(added.keys)
        let gone = Set(added.keys).subtracting(latest.keys).intersection(waiting)
        kept = kept.subtracting(found).union(gone)
        // Splt turned these, not the person
        untouched = untouched.subtracting(found).union(gone)
        added = latest
        return kept != before
    }
}
