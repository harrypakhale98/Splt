import SpltCore
import SwiftUI

/// Tap a segment of the bar to nudge that person's share one step at a time.
struct FineTuneSheet: View {
    let model: ExpenseFormModel
    let personID: PersonID
    var onDone: () -> Void

    @Environment(\.locale) private var locale
    @State private var steps = 0

    var body: some View {
        NavigationStack {
            // centered when it fits; on small phones and at large text it is taller than the sheet, so it scrolls
            ViewThatFits(in: .vertical) {
                content.frame(maxHeight: .infinity)
                ScrollView { content }
            }
            .paperBackground()
            .navigationTitle("Fine Tune")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: onDone) }
            }
            .haptics(.tick, trigger: steps)
        }
    }

    private var content: some View {
        VStack(spacing: 20) {
            if let segment = model.barData?.segments.first(where: { $0.id == personID }), let data = model.barData {
                AvatarView(name: segment.person.name, id: segment.id, members: model.members.map(\.id), size: 40)
                Text(model.displayName(for: segment.id)).font(.title3)
                if let amount = segment.amount {
                    HeroAmount(amount, showsSign: false)
                }
                Text(SplitBarLabels.percent(segment, scale: data.scale, locale: locale))
                    .font(.headline.weight(.regular))
                    .foregroundStyle(Ink.secondary)
                    .monospacedDigit()

                if data.canDrag {
                    HStack(spacing: 28) {
                        stepButton(systemImage: "minus", label: "Less", increase: false)
                        stepButton(systemImage: "plus", label: "More", increase: true)
                    }
                }
                if model.split.method != .itemized {
                    Button(role: .destructive) {
                        Motion.perform(Motion.snappy) { model.toggleParticipant(segment.id) }
                        onDone()
                    } label: {
                        Text(SplitShareList.removeTitle(name: segment.person.name, isYou: segment.id == model.me?.id))
                            .foregroundStyle(Ink.owe)
                    }
                    .frame(minHeight: 44)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
    }

    private func stepButton(systemImage: String, label: LocalizedStringKey, increase: Bool) -> some View {
        Button {
            if model.adjustShare(of: personID, increase: increase) { steps += 1 }
        } label: {
            Image(systemName: systemImage)
                .font(.title)
                .frame(width: 56, height: 56)
                .overlay { Circle().strokeBorder(Ink.hairline) }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
