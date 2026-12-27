import SpltCore
import SwiftUI

/// Who paid, as one plain line under the title. Choose one person, or mark others who also paid.
struct PaidByMenu: View {
    let model: ExpenseFormModel
    var onChange: () -> Void = {}

    var body: some View {
        let isAutomatic = model.filledFields.contains(.payer)
        Menu {
            Section("Paid by") {
                ForEach(model.payerChoices) { person in
                    choice(person, isOn: !model.payer.isMultiple && model.isPayer(person.id)) {
                        model.makeSolePayer(person.id)
                    }
                }
            }
            Section("Also paid") {
                ForEach(model.payerChoices) { person in
                    choice(person, isOn: model.payer.isMultiple && model.isPayer(person.id)) {
                        model.toggleAlsoPaid(person.id)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                if isAutomatic { FilledSparkle() }
                RowChevron(kind: .choices)
            }
            .font(.subheadline)
            .foregroundStyle(Ink.secondary)
            .frame(minHeight: 44)
            .contentShape(.rect)
            .motion(Motion.quick, value: isAutomatic)
        }
        .accessibilityLabel(title)
        .accessibilityValue(isAutomatic ? Text("Picked automatically") : Text(""))
        .accessibilityHint("Choose who paid")
        .accessibilityIdentifier("expense-paid-by")
    }

    /// A name the menu ticks by itself, so every name starts on one edge. It is a toggle and not a picker, since
    /// choosing the name Splt picked, which keeps it, has to count as a choice too.
    private func choice(_ person: Person, isOn: Bool, choose: @escaping () -> Void) -> some View {
        Toggle(model.displayName(for: person.id), isOn: Binding(get: { isOn }, set: { _ in
            choose()
            onChange()
        }))
        .tint(Ink.switchOn)
    }

    private var title: String {
        if model.payer.isMultiple {
            return String(localized: "Paid by \(model.payer.selected.count) people")
        }
        guard let single = model.payer.single else { return String(localized: "Choose who paid") }
        if single == model.me?.id { return String(localized: "Paid by you") }
        return String(localized: "Paid by \(model.displayName(for: single))")
    }
}
