import SpltCore
import SwiftUI

/// The top of an expense, on paper: what it came to, who paid and when, and everyone's share as a strip. Its name is
/// the screen's title, so it isn't said again here.
struct ExpenseHeaderSection: View {
    let model: ExpenseDetailModel
    let expense: Expense

    var body: some View {
        Section {
            VStack(spacing: 8) {
                // a refund keeps its minus sign so it never reads as spending
                HeroAmount(cost: expense.total)
                Text(quietLine)
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.center)
                ShareStrip(
                    people: model.shareLines.map(\.person.id),
                    members: model.memberIDs,
                    weights: model.shareLines.map { Double(max($0.share.minorUnits, 0)) },
                    isGrooved: true
                )
                .padding(.top, 8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
            .paperRow()
        }
    }

    private var quietLine: String {
        var parts = [payerText, ListDates.unbrokenDay(expense.date)]
        if expense.isRefund { parts.append(String(localized: "Refund")) }
        return parts.joined(separator: " \u{00B7} ")
    }

    private var payerText: String {
        ExpenseSummary.payerText(
            Dictionary(uniqueKeysWithValues: model.payerLines.map { ($0.person.id, $0.amount) }),
            currentPerson: model.me?.id, names: model.people.mapValues(\.name)
        )
    }
}

struct PaidBySection: View {
    let model: ExpenseDetailModel
    @Environment(\.locale) private var locale

    var body: some View {
        if model.payerLines.count > 1 {
            Section {
                RaisedRows {
                    ForEach(model.payerLines, id: \.person.id) { line in
                        PersonAmountRow(person: line.person, members: model.memberIDs, name: line.name, money: line.amount)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            String(localized: "\(line.name) paid \(SignedAmount.spoken(line.amount, locale: locale))")
                        )
                    }
                }
            } header: {
                SectionHeader("Paid by").paperHeader()
            }
        }
    }
}
