import SpltCore
import SwiftUI

/// One expense in a list: category symbol, title, who paid, the current person's share and the date.
struct ExpenseRowView: View {
    let expense: Expense
    let currentPerson: PersonID?
    /// Names for the payers. Anyone missing is looked up from the app's data.
    var people: [Person]

    @Environment(\.dataServices) private var services
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var fetched: [PersonID: Person] = [:]

    init(expense: Expense, currentPerson: PersonID?, people: [Person] = []) {
        self.expense = expense
        self.currentPerson = currentPerson
        self.people = people
    }

    init(expense: Expense, currentPerson: Person, people: [Person] = []) {
        self.init(expense: expense, currentPerson: currentPerson.id, people: people + [currentPerson])
    }

    private var summary: ExpenseSummary {
        var names = Dictionary(fetched.map { ($0.key, $0.value.name) }, uniquingKeysWith: { first, _ in first })
        for person in people { names[person.id] = person.name }
        return ExpenseSummary(expense: expense, currentPerson: currentPerson, names: names)
    }

    private var unresolvedPayers: [PersonID] {
        let known = Set(people.map(\.id)).union(fetched.keys)
        return expense.payers.keys.filter { !known.contains($0) && $0 != currentPerson }.sorted()
    }

    var body: some View {
        let summary = summary
        HStack(spacing: 12) {
            CategoryBadge(category: expense.category)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    details(summary)
                    shareText(summary)
                }
            } else {
                details(summary)
                Spacer(minLength: 8)
                shareText(summary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .strikethrough(expense.isDeleted)
        .opacity(expense.isDeleted ? 0.6 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityText(expense: expense, summary: summary, locale: locale))
        .task(id: unresolvedPayers) { await resolvePayers() }
    }

    private func details(_ summary: ExpenseSummary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(expense.title)
                .font(.headline)
            Text("\(summary.paidBy) \(MoneyFormatting.string(expense.total, locale: locale, showsSign: expense.isRefund))")
                .font(.subheadline)
                .foregroundStyle(Ink.secondary)
            Text(expense.date, format: .dateTime.day().month(.abbreviated).year())
                .font(.caption)
                .foregroundStyle(Ink.secondary)
        }
    }

    @ViewBuilder
    private func shareText(_ summary: ExpenseSummary) -> some View {
        if expense.isDeleted {
            Text("Deleted")
                .font(.subheadline)
                .foregroundStyle(Ink.secondary)
        } else if let share = summary.myShare {
            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                // a refund's share is money back, so it keeps its minus sign
                SignedAmount(money: share)
                    .font(Typeface.figure)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .layoutPriority(1)
                Text("Your share")
                    .font(.caption)
                    .foregroundStyle(Ink.secondary)
            }
        } else if !summary.isCounted {
            Text("Can't be counted")
                .font(.subheadline)
                .foregroundStyle(Ink.secondary)
        } else {
            Text("Not involved")
                .font(.subheadline)
                .foregroundStyle(Ink.secondary)
        }
    }

    static func accessibilityText(expense: Expense, summary: ExpenseSummary, locale: Locale) -> String {
        let amount = MoneyFormatting.magnitudeString(expense.total, locale: locale)
        let total = expense.isRefund ? String(localized: "refund \(amount)") : amount
        let date = expense.date.formatted(date: .long, time: .omitted)
        var parts = [expense.title, "\(summary.paidBy) \(total)"]
        if expense.isDeleted {
            parts.append(String(localized: "Deleted"))
        } else if let share = summary.myShare {
            let amount = SignedAmount.spoken(share, locale: locale)
            parts.append(String(localized: "Your share \(amount)"))
        } else if !summary.isCounted {
            parts.append(String(localized: "This expense can't be counted"))
        } else {
            parts.append(String(localized: "You are not involved"))
        }
        parts.append(date)
        return parts.joined(separator: ". ")
    }

    private func resolvePayers() async {
        guard let services, !unresolvedPayers.isEmpty else { return }
        let found = (try? services.people.people(ids: unresolvedPayers)) ?? []
        for person in found { fetched[person.id] = person }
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
    let expenses = trip.flatMap { try? services.expenses.expenses(in: $0.id, includeDeleted: true) } ?? []
    NavigationStack {
        List(expenses) { expense in
            ExpenseRowView(expense: expense, currentPerson: me?.id)
        }
        .navigationTitle("Lisbon Trip")
    }
    .environment(\.dataServices, services)
}

#Preview("Large text") {
    let services = SampleData.previewServices()
    let trip = (try? services.groups.groups(includeArchived: false).first { $0.name == "Lisbon Trip" }) ?? nil
    let me = try? services.people.me()
    let expenses = trip.flatMap { try? services.expenses.expenses(in: $0.id) } ?? []
    NavigationStack {
        List(expenses.prefix(3)) { expense in
            ExpenseRowView(expense: expense, currentPerson: me?.id)
        }
    }
    .environment(\.dataServices, services)
    .dynamicTypeSize(.accessibility3)
}
#endif
