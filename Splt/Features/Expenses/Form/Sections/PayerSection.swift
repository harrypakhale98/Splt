import SpltCore
import SwiftUI

struct PayerSection: View {
    @Bindable var model: ExpenseFormModel

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Section {
            RaisedRows {
                if !model.payer.isMultiple {
                    Picker("Paid by", selection: Binding(
                        get: { model.payer.single ?? model.me?.id },
                        set: { if let id = $0 { model.selectPayer(id) } }
                    )) {
                        ForEach(model.payerChoices) { person in
                            Text(model.displayName(for: person.id)).tag(Optional(person.id))
                        }
                    }
                }

                Toggle("Several People Paid", isOn: Binding(
                    get: { model.payer.isMultiple },
                    set: { on in Motion.perform { model.setMultiplePayers(on) } }
                ))
                    .tint(Ink.switchOn)

                if model.payer.isMultiple {
                    ForEach(model.payerChoices) { person in
                        let paid = model.payer.selected.contains(person.id)
                        PersonSwitch(
                            person: person, name: model.displayName(for: person.id), members: model.members.map(\.id), isOn: paid
                        ) {
                            // each payer's amount comes and goes with the same motion as the switch above
                            Motion.perform { model.togglePayer(person.id) }
                        }
                        if paid { amountField(for: person) }
                    }
                    if let remaining = model.payerRemaining {
                        RemainingRow(remaining: remaining)
                    }
                    if model.payer.selected.count > 1 {
                        Button("Split Evenly Between Payers", action: model.splitPaymentsEvenly)
                    }
                }
            }
        }
        // no header: the first row already says "Paid by"
        .raisedSection()
    }

    /// What one of several people paid, under their switch and in line with their name.
    private func amountField(for person: Person) -> some View {
        LabeledContent("Amount") {
            TextField("Amount", text: Binding(
                get: { model.payer.amounts[person.id, default: ""] },
                set: { model.setPayerAmount($0, for: person.id) }
            ), prompt: Text("0"))
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            // typed here, so not the grey of a value that is only read
            .foregroundStyle(Ink.text)
            .accessibilityLabel("Amount paid by \(model.displayName(for: person.id))")
        }
        .padding(.leading, typeSize.isAccessibilitySize ? 0 : 40)
    }
}

/// Shows how much is left to assign, as an amount or as part of 100%. The icon says whether it is too
/// little or too much, and VoiceOver says it in words.
struct RemainingRow: View {
    enum Remaining: Equatable {
        case money(Money)
        /// Hundredths of a percent, so 10_000 is everything.
        case percent(Int64)

        var isZero: Bool {
            switch self {
            case .money(let money): money.isZero
            case .percent(let value): value == 0
            }
        }

        var isNegative: Bool {
            switch self {
            case .money(let money): money.isNegative
            case .percent(let value): value < 0
            }
        }

        /// The amount without a sign, since the icon and the spoken words say which way it is off.
        func text(locale: Locale) -> String {
            switch self {
            case .money(let money):
                MoneyFormatting.magnitudeString(money, locale: locale)
            case .percent(let value):
                (Double(value.magnitude) / 10_000).formatted(.percent.locale(locale).precision(.fractionLength(0...2)))
            }
        }

        /// "All assigned", "$5.00 left to assign" or "12.5% over".
        func spoken(locale: Locale) -> String {
            if isZero { return String(localized: "All assigned") }
            let amount = text(locale: locale)
            return isNegative ? String(localized: "\(amount) over") : String(localized: "\(amount) left to assign")
        }
    }

    let remaining: Remaining
    let title: LocalizedStringKey

    @Environment(\.locale) private var locale

    init(remaining: Money, title: LocalizedStringKey = "Left to assign") {
        self.remaining = .money(remaining)
        self.title = title
    }

    /// `percentRemaining` in hundredths of a percent.
    init(percentRemaining: Int64) {
        remaining = .percent(percentRemaining)
        title = "Left to assign"
    }

    var body: some View {
        LabeledContent(title) {
            // not a Label: as the value of a list row it measures too tall and leaves a gap under the words
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if remaining.isZero {
                    Image(systemName: "checkmark.circle")
                    Text("All assigned")
                } else {
                    Image(systemName: remaining.isNegative ? "minus.circle.fill" : "exclamationmark.circle.fill")
                    amount
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(remaining.spoken(locale: locale))
    }

    @ViewBuilder
    private var amount: some View {
        switch remaining {
        case .money(let money):
            MoneyLabel(money: money).font(Typeface.figure)
        case .percent:
            Text(remaining.text(locale: locale))
                .font(Typeface.figure)
                .monospacedDigit()
        }
    }
}
