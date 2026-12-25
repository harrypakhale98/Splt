import SpltCore
import SwiftUI

struct SplitSection: View {
    @Bindable var model: ExpenseFormModel

    var body: some View {
        Section {
            RaisedRows {
                // through the model, so the split is carried over as it is from the switcher above the bar
                SplitMethodSwitcher(selection: model.split.method) { method in
                    Motion.perform(Motion.snappy) { model.selectMethod(method) }
                }

                // in Items the people come from the items, so there is no one to add or take out here
                if model.split.method != .itemized {
                    ForEach(model.members) { person in
                        PersonSwitch(
                            person: person, name: model.displayName(for: person.id), members: model.members.map(\.id),
                            isOn: model.participants.contains(person.id)
                        ) {
                            // the editor's rows below come and go as the picker above moves them
                            Motion.perform(Motion.snappy) { model.toggleParticipant(person.id) }
                        }
                    }
                }
            }
        } header: {
            SectionHeader("Split").paperHeader()
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                // a method that would move money is turned down, and this says why
                if let notice = model.methodNotice { Text(notice) }
                Text(model.split.method.explanation)
            }
            .paperFooter()
        }
        .raisedSection()

        editor
        SharePreviewSection(model: model)
    }

    @ViewBuilder
    private var editor: some View {
        switch model.split.method {
        case .equal:
            EmptyView()
        case .exact:
            ExactSplitEditor(model: model)
        case .percentage:
            PercentSplitEditor(model: model)
        case .shares:
            SharesSplitEditor(model: model)
        case .adjustment:
            AdjustmentSplitEditor(model: model)
        case .itemized:
            ItemizedSplitEditor(model: model)
        }
    }
}

/// What each person owes, as the calculator works it out right now.
struct SharePreviewSection: View {
    let model: ExpenseFormModel

    var body: some View {
        let rows = model.sharePreview
        if !rows.isEmpty {
            Section {
                RaisedRows {
                    ForEach(rows, id: \.person.id) { row in
                        HStack(spacing: 12) {
                            AvatarView(person: row.person, members: model.members.map(\.id), size: 28)
                            Text(model.displayName(for: row.person.id))
                            Spacer(minLength: 8)
                            // a refund's shares are money back, so they keep their minus sign
                            SignedAmount(money: row.amount)
                                .font(Typeface.figure)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .layoutPriority(1)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Self.spokenRow(name: model.displayName(for: row.person.id), amount: row.amount, locale: model.locale))
                    }
                }
            } header: {
                SectionHeader("Each person pays").paperHeader()
            }
            .raisedSection()
        }
    }

    /// One row for VoiceOver, with "minus" on a refund's share.
    static func spokenRow(name: String, amount: Money, locale: Locale) -> String {
        String(localized: "\(name) pays \(SignedAmount.spoken(amount, locale: locale))")
    }
}
