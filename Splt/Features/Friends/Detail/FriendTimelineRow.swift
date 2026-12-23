import SpltCore
import SwiftUI

/// One shared expense on the timeline: what it was, who paid, and what it came to.
struct FriendTimelineRow: View {
    let expense: Expense
    /// "You and Jonas Weber paid", as in the group's list.
    let payerText: String
    /// What the friend owes you for it (positive) or you owe them (negative).
    let withFriend: Money?
    /// Under month headings the row says its day; under day headings the heading says it.
    var showsDate = true

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                // Large text has no room beside the title, so the amounts go underneath it.
                VStack(alignment: .leading, spacing: 4) {
                    details
                    amounts(alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    details
                    Spacer(minLength: 8)
                    amounts(alignment: .trailing)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(expense.title)
                .font(.body)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            Text(payerLine)
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
        }
    }

    private func amounts(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            // a refund keeps its minus sign, as in the group's list
            Text(MoneyFormatting.string(expense.total, locale: locale, showsSign: expense.isRefund))
                .font(Typeface.figure)
            if let withFriend = withFriendText {
                Text(withFriend)
                    .font(.footnote)
                    .foregroundStyle(Ink.direction(of: self.withFriend?.minorUnits ?? 0))
                    .monospacedDigit()
            }
        }
    }

    /// "You and Sam paid", with the day when the row says it.
    private var payerLine: String {
        guard showsDate else { return payerText }
        return String(localized: "\(payerText) · \(ListDates.day(expense.date, locale: locale))")
    }

    /// "you lent $10.00" or "you owe $3.00". Nil when the two of you are even on it.
    private var withFriendText: String? {
        guard let withFriend, !withFriend.isZero else { return nil }
        let amount = magnitude(withFriend)
        return withFriend.isPositive ? String(localized: "you lent \(amount)") : String(localized: "you owe \(amount)")
    }

    /// The row in one sentence for VoiceOver, which says "refund" rather than a minus sign.
    private var accessibilityText: String {
        let amount = magnitude(expense.total)
        let total = expense.isRefund ? String(localized: "refund \(amount)") : amount
        var parts = [expense.title, payerLine, total]
        if let withFriendText { parts.append(withFriendText) }
        return parts.joined(separator: ". ")
    }

    private func magnitude(_ money: Money) -> String {
        MoneyFormatting.magnitudeString(money, locale: locale)
    }
}
