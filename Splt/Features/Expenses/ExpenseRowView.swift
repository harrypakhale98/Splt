import SpltCore
import SwiftUI

/// What an expense's row says, worked out in plain code so it can be tested.
struct ExpenseRowSummary: Equatable {
    var payerText: String
    /// The people who paid, for the colored markers.
    var payers: [PersonID]
    /// What you paid minus what you owe, or on a friend's page what it left between the two of you. Nil when
    /// you are not part of the expense.
    var yourNet: Money?
    /// False when the balances can't use the expense, such as when its payers don't add up to its total.
    var isCounted: Bool

    init(expense: Expense, currentPerson: PersonID?, names: [PersonID: String]) {
        payerText = ExpenseSummary.payerText(expense.payers, currentPerson: currentPerson, names: names)
        payers = expense.payers.keys.sorted()
        yourNet = nil
        let nets = try? expense.netBalances()
        isCounted = nets != nil
        guard let currentPerson, expense.participants.contains(currentPerson), let nets else { return }
        yourNet = nets[currentPerson] ?? .zero(currencyCode: expense.total.currencyCode)
    }

    /// For a friend's page: `withFriend` is what the friend owes you for it (positive) or you owe them (negative).
    init(expense: Expense, currentPerson: PersonID?, names: [PersonID: String], withFriend: Money?) {
        self.init(expense: expense, currentPerson: currentPerson, names: names)
        yourNet = withFriend
    }

    var caption: String? {
        guard let yourNet else { return nil }
        if yourNet.minorUnits > 0 { return String(localized: "you lent") }
        if yourNet.minorUnits < 0 { return String(localized: "you owe") }
        return String(localized: "even")
    }

    /// The short line under the total: "you owe $12.00", "you lent $20.00" or "even".
    func detail(locale: Locale) -> String? {
        guard let yourNet, let caption else { return nil }
        if yourNet.isZero { return caption }
        let amount = MoneyFormatting.magnitudeString(yourNet, locale: locale)
        return yourNet.minorUnits > 0 ? String(localized: "you lent \(amount)") : String(localized: "you owe \(amount)")
    }
}

/// One expense in any list, in a group, with a friend or in Search: a quiet category glyph, who paid with their
/// color, what it came to, and what it means for you.
struct ExpenseRowView: View {
    let expense: Expense
    /// Worked out once by the screen's model, not on every redraw.
    let summary: ExpenseRowSummary
    /// The members of the expense's group, so payers get their color within it.
    var memberIDs: [PersonID] = []
    /// The row says its day in every list where no day heading does.
    var showsDate = false

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Image(systemName: expense.category.symbolName)
                .font(.body)
                .foregroundStyle(Ink.secondary)
                .frame(minWidth: 28, minHeight: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(expense.title)
                    .font(.body)
                    .foregroundStyle(Ink.text)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                HStack(spacing: 6) {
                    payerMarkers(summary.payers)
                    Text(payerLine(summary))
                        .font(.footnote)
                        .foregroundStyle(Ink.secondary)
                }
            }
            // the title takes the room first, so short names stay on one line. Stacked, that would squeeze the
            // amounts under it to their smallest size
            .layoutPriority(typeSize.isAccessibilitySize ? 0 : 1)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            // amounts keep their natural width rather than squeezing the title
            trailing(summary)
                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityText(expense: expense, summary: summary, locale: locale))
    }

    private func trailing(_ summary: ExpenseRowSummary) -> some View {
        Group {
            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 3) {
                // a refund keeps its minus sign, so the rows add up to the day's total
                Text(MoneyFormatting.string(expense.total, locale: locale, showsSign: expense.isRefund))
                    .font(Typeface.figure)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let net = summary.yourNet, let detail = summary.detail(locale: locale) {
                    Text(detail)
                        .font(.caption)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        // nothing to show the direction of, so quiet like "not involved"
                        .foregroundStyle(net.isZero ? Ink.secondary : Ink.direction(of: net.minorUnits))
                } else if !summary.isCounted {
                    Text("can't be counted")
                        .font(.caption)
                        .foregroundStyle(Ink.secondary)
                } else {
                    Text("not involved")
                        .font(.caption)
                        .foregroundStyle(Ink.secondary)
                }
            }
        }
        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
    }

    /// "Dimitri paid", or "Dimitri paid · Nov 14" when the row says its day.
    private func payerLine(_ summary: ExpenseRowSummary) -> String {
        guard showsDate else { return summary.payerText }
        return String(localized: "\(summary.payerText) · \(ListDates.unbrokenDay(expense.date, locale: locale))")
    }

    private func payerMarkers(_ ids: [PersonID]) -> some View {
        let _ = PersonColorRevision.shared.value
        return HStack(spacing: -3) {
            ForEach(ids.prefix(3), id: \.self) { id in
                Circle()
                    .fill(PersonPalette.color(for: id, in: memberIDs))
                    .frame(width: 10, height: 10)
                    .overlay { Circle().strokeBorder(Ink.sheet, lineWidth: 1.5) }
            }
        }
        .accessibilityHidden(true)
    }

    /// The row in one sentence for VoiceOver, which says "refund" rather than a minus sign.
    static func accessibilityText(expense: Expense, summary: ExpenseRowSummary, locale: Locale) -> String {
        let amount = MoneyFormatting.magnitudeString(expense.total, locale: locale)
        let total = expense.isRefund ? String(localized: "refund \(amount)") : amount
        var parts = [expense.title, "\(summary.payerText) \(total)"]
        if let detail = summary.detail(locale: locale) {
            parts.append(detail)
        } else if !summary.isCounted {
            parts.append(String(localized: "This expense can't be counted"))
        } else {
            parts.append(String(localized: "You're not involved"))
        }
        parts.append(expense.date.formatted(date: .long, time: .omitted))
        return parts.joined(separator: ". ")
    }
}

/// A category symbol, flat and quiet.
struct CategoryBadge: View {
    let category: ExpenseCategory
    @ScaledMetric(relativeTo: .body) private var scaledSide: CGFloat = 28

    private var side: CGFloat { min(scaledSide, 40) }

    var body: some View {
        Image(systemName: category.symbolName)
            .font(.system(size: side * 0.6))
            .foregroundStyle(Ink.secondary)
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview("Rows") {
    let services = SampleData.previewServices()
    let trip = (try? services.groups.groups(includeArchived: false).first { $0.name == "Lisbon Trip" }) ?? nil
    let me = try? services.people.me()
    let expenses = trip.flatMap { try? services.expenses.expenses(in: $0.id) } ?? []
    List(expenses.prefix(6)) { expense in
        ExpenseRowView(
            expense: expense, summary: ExpenseRowSummary(expense: expense, currentPerson: me?.id, names: [:]),
            memberIDs: trip?.memberIDs ?? [], showsDate: true
        )
    }
}

#Preview("Large text") {
    let services = SampleData.previewServices()
    let trip = (try? services.groups.groups(includeArchived: false).first { $0.name == "Lisbon Trip" }) ?? nil
    let me = try? services.people.me()
    let expenses = trip.flatMap { try? services.expenses.expenses(in: $0.id) } ?? []
    List(expenses.prefix(3)) { expense in
        ExpenseRowView(
            expense: expense, summary: ExpenseRowSummary(expense: expense, currentPerson: me?.id, names: [:]),
            memberIDs: trip?.memberIDs ?? []
        )
    }
    .dynamicTypeSize(.accessibility3)
}
#endif
