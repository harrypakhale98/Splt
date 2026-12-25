import SpltCore
import SwiftUI

/// The bar as a plain list: every person, their amount and percentage, and buttons to change it.
/// The alternative for VoiceOver and for the largest text sizes.
struct SplitShareList: View {
    let data: SplitBarData
    let members: [PersonID]
    let currentPerson: PersonID?
    var onStep: (PersonID, Bool) -> Void
    /// Takes a person out of the split, offered from a long press and to VoiceOver. Nil where people can't be taken out.
    var onRemove: ((PersonID) -> Void)?
    /// Fixed hues for people the color book has never seen, as on the bar.
    var hues: [PersonID: Int]?

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Grows with the symbol, so large text never pushes it out of its circle.
    @ScaledMetric(relativeTo: .footnote) private var stepSize: CGFloat = 32

    var body: some View {
        VStack(spacing: 0) {
            ForEach(data.segments) { segment in
                row(segment)
                if segment.id != data.segments.last?.id { Rectangle().fill(Ink.hairline).frame(height: 1) }
            }
        }
        // the figures roll as the bar's labels do
        .motion(Motion.snappy, value: data.weights)
    }

    private func row(_ segment: SplitBarSegment) -> some View {
        let name = segment.id == currentPerson ? String(localized: "You") : segment.person.name
        let percent = data.scale > 0 ? Double(segment.weight) / Double(data.scale) * 100 : 0
        return Group {
            // every row the same way at the largest text, or a short name alone would sit beside its amount
            if typeSize.isAccessibilitySize {
                stackedRow(segment, name: name, percent: percent)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        identity(segment, name: name)
                        Spacer(minLength: 8)
                        amounts(segment, percent: percent, alignment: .trailing)
                        if data.canDrag { steppers(segment, name: name) }
                    }
                    stackedRow(segment, name: name, percent: percent)
                }
            }
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(spoken(segment, percent: percent))
        .adjustable(when: data.canDrag) { increase in onStep(segment.id, increase) }
        .contentShape(.rect)
        .contextMenu {
            if let onRemove {
                Button(removeTitle(segment), systemImage: "person.badge.minus", role: .destructive) {
                    onRemove(segment.id)
                }
            }
        }
        .accessibilityActions {
            if let onRemove {
                Button(removeTitle(segment)) { onRemove(segment.id) }
            }
        }
    }

    private func removeTitle(_ segment: SplitBarSegment) -> String {
        Self.removeTitle(name: segment.person.name, isYou: segment.id == currentPerson)
    }

    /// The button that takes someone out of the split, which for the reader is "Yourself".
    static func removeTitle(name: String, isYou: Bool) -> String {
        isYou ? String(localized: "Take Yourself Out of the Split") : String(localized: "Take \(name) Out of the Split")
    }

    private func stackedRow(_ segment: SplitBarSegment, name: String, percent: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            identity(segment, name: name)
            amounts(segment, percent: percent, alignment: .leading)
            if data.canDrag { steppers(segment, name: name) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func identity(_ segment: SplitBarSegment, name: String) -> some View {
        HStack(spacing: 12) {
            if let hue = hues?[segment.id] {
                AvatarView(name: segment.person.name, hue: hue, size: 28)
            } else {
                AvatarView(name: segment.person.name, id: segment.id, members: members, size: 28)
            }
            Text(name)
        }
    }

    private func amounts(_ segment: SplitBarSegment, percent: Double, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            if let amount = segment.amount {
                SignedAmount(money: amount).font(Typeface.figure)
                    .contentTransition(.numericText(value: Double(amount.minorUnits)))
            }
            Text(SplitBarLabels.percent(segment, scale: data.scale, locale: locale))
                .font(.caption)
                .foregroundStyle(Ink.secondary)
                .monospacedDigit()
                .contentTransition(.numericText(value: percent))
        }
    }

    private func steppers(_ segment: SplitBarSegment, name: String) -> some View {
        HStack(spacing: 4) {
            Button { onStep(segment.id, false) } label: { stepLabel("minus") }
                .accessibilityLabel("Less for \(name)")
            Button { onStep(segment.id, true) } label: { stepLabel("plus") }
                .accessibilityLabel("More for \(name)")
        }
        .buttonStyle(.plain)
    }

    /// QuietButtonStyle's hairline outline, as a small circle that fits beside the amounts.
    private func stepLabel(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.footnote)
            .foregroundStyle(Ink.text)
            .frame(width: stepSize, height: stepSize)
            .overlay { Circle().strokeBorder(Ink.hairline) }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
    }

    private func spoken(_ segment: SplitBarSegment, percent: Double) -> String {
        // the same figure the row and the bar show
        let percentText = percent.formatted(.number.locale(locale).precision(.fractionLength(0...1)))
        guard let amount = segment.amount else { return String(localized: "\(percentText) percent") }
        return String(localized: "\(SignedAmount.spoken(amount, locale: locale)), \(percentText) percent")
    }
}
