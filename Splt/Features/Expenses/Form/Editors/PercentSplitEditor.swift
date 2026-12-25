import SwiftUI

struct PercentSplitEditor: View {
    @Bindable var model: ExpenseFormModel

    var body: some View {
        Section {
            RaisedRows {
                ForEach(model.participantList) { person in
                    PersonFieldRow(person: person, name: model.displayName(for: person.id), members: model.members.map(\.id), fieldWidth: 120) {
                        HStack {
                            TextField("Percent", text: Binding(
                                get: { model.split.percent[person.id, default: ""] },
                                set: { model.split.percent[person.id] = $0 }
                            ), prompt: Text("0"))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .accessibilityLabel("Percent for \(model.displayName(for: person.id))")
                            Text("%").foregroundStyle(Ink.secondary).accessibilityHidden(true)
                        }
                    }
                }
                if let remaining = model.percentRemaining {
                    RemainingRow(percentRemaining: remaining)
                }
                Button("Split Percentages Evenly") { model.fillPercentagesEvenly() }
            }
        } header: {
            SectionHeader("Percentages").paperHeader()
        }
        .raisedSection()
    }
}
