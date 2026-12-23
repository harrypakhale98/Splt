import SpltCore
import SwiftUI

/// Every payment from a finished trip as a checklist, all ticked but the ones that look added already. Untick the
/// ones that were only yours, and the rest go to the trip in one tap, paid by you and split the group's usual way.
struct TripWrapUpView: View {
    let wrapUp: InboxReview.WrapUp
    let controller: InboxController

    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router
    @State private var choices: WrapUpChoices

    init(wrapUp: InboxReview.WrapUp, controller: InboxController) {
        self.wrapUp = wrapUp
        self.controller = controller
        _choices = State(initialValue: WrapUpChoices(payments: wrapUp.payments, added: controller.alreadyAdded(in: wrapUp)))
    }

    private var footer: String {
        let text = String(localized: "Untick anything that was only yours. The rest is added to \(wrapUp.trip.name), paid by you and split the group's usual way.")
        guard !choices.added.isEmpty else { return text }
        return text + " " + String(localized: "Anything that looks already added is unticked, so it isn't added twice.")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    RaisedRows {
                        ForEach(wrapUp.payments) { payment in
                            Toggle(isOn: binding(for: payment.id)) {
                                HStack(alignment: .firstTextBaseline) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(payment.merchant)
                                            .foregroundStyle(Ink.text)
                                        Text(payment.date.formatted(date: .abbreviated, time: .shortened))
                                            .font(.footnote)
                                            .foregroundStyle(Ink.secondary)
                                        if choices.added[payment.id] != nil {
                                            Text("Looks already added")
                                                .font(.footnote)
                                                .foregroundStyle(Ink.secondary)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Text(MoneyFormatting.magnitudeString(payment.amount))
                                        .monospacedDigit()
                                        .foregroundStyle(Ink.text)
                                }
                            }
                            .tint(Ink.switchOn)
                        }
                    }
                } footer: {
                    Text(footer)
                        .font(.footnote)
                        .sectionFooterStyle()
                        .padding(.horizontal, Depth.pageMargin)
                }
                .paperSection()
            }
            .listStyle(.plain)
            .paperBackground()
            .navigationTitle("Wrap Up \(wrapUp.trip.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, action: finish)
                        .accessibilityIdentifier("wrapUp.split")
                }
            }
        }
    }

    private var confirmTitle: String {
        let amounts = wrapUp.payments.filter { choices.kept.contains($0.id) }.map(\.amount)
        guard !amounts.isEmpty else { return String(localized: "Done") }
        return String(localized: "Split \(amounts.count) · \(MoneyFormatting.total(amounts))")
    }

    private func binding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { choices.kept.contains(id) },
            set: { isOn in if isOn { choices.kept.insert(id) } else { choices.kept.remove(id) } }
        )
    }

    private func finish() {
        guard controller.wrapUp(wrapUp, choices: &choices) else { return }
        let trip = wrapUp.trip.id.rawValue
        let splitAny = !choices.kept.isEmpty
        dismiss()
        // the trip's own page has the recap, now with everything in it
        if splitAny { router.open(.group(trip)) }
    }
}

/// Which payments of a wrap-up are ticked, and which look added already. Those start unticked, and one left that
/// way is linked to its expense when the trip is wrapped up, never marked Mine.
struct WrapUpChoices: Equatable {
    var kept: Set<UUID>
    private(set) var added: [UUID: AlreadyAdded.Match]

    init(payments: [PendingPayment], added: [UUID: AlreadyAdded.Match] = [:]) {
        kept = Set(payments.map(\.id)).subtracting(added.keys)
        self.added = added
    }

    /// Takes in what looks added now. One found since the sheet opened is unticked. One whose expense has gone is
    /// ticked again if it still waits, since nobody said it was only theirs. True when a tick changed.
    mutating func update(added latest: [UUID: AlreadyAdded.Match], waiting: Set<UUID>) -> Bool {
        let before = kept
        kept.subtract(Set(latest.keys).subtracting(added.keys))
        kept.formUnion(Set(added.keys).subtracting(latest.keys).intersection(waiting))
        added = latest
        return kept != before
    }
}
