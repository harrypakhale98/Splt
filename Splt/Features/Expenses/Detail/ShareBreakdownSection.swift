import SpltCore
import SwiftUI

/// Each person's share. Itemized bills open up to show items, tax, tip and discount.
struct ShareBreakdownSection: View {
    let model: ExpenseDetailModel
    let expense: Expense
    @Environment(\.locale) private var locale

    var body: some View {
        Section {
            RaisedRows {
                ForEach(model.shareLines) { line in
                    if let breakdown = line.breakdown {
                        ExpandableShareRow(model: model, line: line, breakdown: breakdown)
                    } else {
                        PersonAmountRow(person: line.person, members: model.memberIDs, name: line.name, money: line.share)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(line.spokenText(locale: locale))
                    }
                }
            }
        } header: {
            SectionHeader("Split · \(SplitMethod(expense.split).title)").paperHeader()
        }
    }
}

/// One person and an amount: their share, or what they paid. A refund keeps its minus sign.
struct PersonAmountRow: View {
    let person: Person
    let members: [PersonID]
    let name: String
    let money: Money
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // large text has no room beside the name, so the amount goes underneath it
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
        HStack(spacing: 12) {
            AvatarView(person: person, members: members, size: 28)
            layout {
                Text(name)
                if !stacked { Spacer(minLength: 8) }
                SignedAmount(money: money).font(Typeface.figure)
            }
            if stacked { Spacer(minLength: 0) }
        }
    }
}

/// A share that opens in place to show its breakdown. A List's DisclosureGroup would put the
/// breakdown in rows of its own, outside the card.
private struct ExpandableShareRow: View {
    let model: ExpenseDetailModel
    let line: ShareLine
    let breakdown: ShareBreakdown
    @State private var isExpanded = false
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Motion.perform(Motion.smooth) { isExpanded.toggle() }
            } label: {
                HStack {
                    PersonAmountRow(person: line.person, members: model.memberIDs, name: line.name, money: line.share)
                    RowChevron()
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.spokenText(locale: locale))
            .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
            .accessibilityHint("Shows the breakdown")
            .accessibilityAddTraits(.isButton)

            if isExpanded {
                VStack(spacing: 6) {
                    LabeledContent("Items") { SignedAmount(money: breakdown.items) }
                    if !breakdown.tax.isZero { LabeledContent("Tax") { SignedAmount(money: breakdown.tax) } }
                    if !breakdown.tip.isZero { LabeledContent("Tip") { SignedAmount(money: breakdown.tip) } }
                    if !breakdown.discount.isZero {
                        // a discount takes off the share, so it reads as a minus
                        LabeledContent("Discount") { SignedAmount(money: breakdown.discount, isDeduction: true) }
                    }
                }
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
                // under the name: the disc's 28 points and the gap after it
                .padding(.leading, 40)
            }
        }
    }
}

/// An amount with a minus sign when it takes money off: a refund's share, or a discount.
/// `MoneyLabel` shows the size only, which would make a refund read as spending.
struct SignedAmount: View {
    let money: Money
    /// Whether the amount is taken off, like a discount, rather than added.
    var isDeduction = false
    @Environment(\.locale) private var locale

    var body: some View {
        Text(Self.text(money, isDeduction: isDeduction, locale: locale))
            .monospacedDigit()
            .foregroundStyle(Ink.text)
            // never broken across lines, as `MoneyLabel`: neighbors wrap first, then it shrinks a little
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .layoutPriority(1)
            .accessibilityLabel(Self.spoken(money, isDeduction: isDeduction, locale: locale))
    }

    /// The amount as shown, with a minus sign when it takes money off.
    nonisolated static func text(_ money: Money, isDeduction: Bool = false, locale: Locale) -> String {
        let magnitude = MoneyFormatting.magnitudeString(money, locale: locale)
        return isNegative(money, isDeduction: isDeduction) ? MoneyFormatting.minus + magnitude : magnitude
    }

    /// The amount as VoiceOver reads it, saying "minus" where the text shows the sign.
    nonisolated static func spoken(_ money: Money, isDeduction: Bool = false, locale: Locale) -> String {
        let magnitude = MoneyFormatting.magnitudeString(money, locale: locale)
        return isNegative(money, isDeduction: isDeduction) ? String(localized: "minus \(magnitude)") : magnitude
    }

    /// A deduction flips the sign: a positive discount takes off, a negative one adds back.
    nonisolated static func isNegative(_ money: Money, isDeduction: Bool) -> Bool {
        isDeduction ? money.minorUnits > 0 : money.minorUnits < 0
    }
}
