import SpltCore
import SwiftUI

/// A friend with what they owe you or what you owe them, one line per currency. A caption says the
/// direction, or that you are settled up, unless the section's header already does.
struct FriendRow: View {
    let summary: FriendSummary
    /// Whether the row sits under a header that names its state: "Owes you", "You owe" or "Settled up".
    var isUnderHeader = false

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    var body: some View {
        let lines = BalanceLine.lines(for: summary.balance)
        let isSettled = lines.isEmpty && summary.isSettled
        HStack(spacing: 12) {
            AvatarView(person: summary.person, size: 28)
                .accessibilityHidden(true)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    nameText
                    balanceBlock(lines)
                }
            } else {
                nameText
                    // keeps a word readable: past this the amount scales down instead of taking more width
                    .frame(minWidth: 110, alignment: .leading)
                Spacer(minLength: 8)
                balanceBlock(lines)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isSettled && isUnderHeader ? Text("Settled up") : Text(verbatim: ""))
    }

    private var nameText: some View {
        Text(summary.person.name)
            .font(.body)
            .foregroundStyle(Ink.text)
            .lineLimit(2)
    }

    @ViewBuilder
    private func balanceBlock(_ lines: [BalanceLine]) -> some View {
        if lines.isEmpty {
            // not settled when what is owed each way cancels out, but each group still has to be settled
            if !summary.isSettled || !isUnderHeader {
                Text(summary.isSettled ? "Settled up" : "Not settled up")
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
            }
        } else {
            let saysDirection = Self.saysDirection(lines, isUnderHeader: isUnderHeader)
            // side by side the largest text would break the words over two lines
            let pair = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                ForEach(lines) { line in
                    pair {
                        if saysDirection {
                            Text(caption(for: line.direction))
                                .font(.footnote)
                                .foregroundStyle(Ink.secondary)
                                .accessibilityHidden(true)
                        }
                        Text(MoneyFormatting.string(line.money, locale: locale, showsSign: false))
                            .font(Typeface.figure)
                            .foregroundStyle(Ink.direction(of: line.money.minorUnits))
                            // an amount never breaks across lines, as in MoneyLabel: the name wraps first
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .accessibilityLabel(spoken(line))
                    }
                }
            }
            .layoutPriority(1)
        }
    }

    /// Color is never the only sign of who owes whom: without a header to say it, or with money going
    /// both ways, each amount says it in words.
    static func saysDirection(_ lines: [BalanceLine], isUnderHeader: Bool) -> Bool {
        let isMixed = lines.contains { $0.direction == .owed } && lines.contains { $0.direction == .owes }
        return isMixed || !isUnderHeader
    }

    private func spoken(_ line: BalanceLine) -> String {
        let amount = MoneyFormatting.magnitudeString(line.money, locale: locale)
        return line.direction == .owed
            ? String(localized: "owes you \(amount)") : String(localized: "you owe \(amount)")
    }

    private func caption(for direction: BalanceDirection) -> String {
        switch direction {
        case .owed: String(localized: "owes you")
        case .owes: String(localized: "you owe")
        case .settled: String(localized: "settled up")
        }
    }
}
