import SpltCore
import SwiftUI

/// The one way a balance is written big: words that say which way it goes, then the figure, with no plus or
/// minus. Money in other currencies follows as quiet lines, each with its own words, so there is one big figure
/// on a screen. The top of the Groups and Friends tabs, a group and a friend all use it.
struct BalanceStatement: View {
    struct Line: Identifiable, Equatable {
        /// "You're owed", or "Maya owes you".
        var words: String
        var money: Money

        var id: String { "\(words)-\(money.currencyCode)" }
    }

    let main: Line
    var others: [Line] = []

    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(main.words)
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
                HeroAmount(main.money, showsSign: false)
            }
            .accessibilityElement(children: .combine)
            ForEach(others) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(line.words)
                        .font(.subheadline)
                        .foregroundStyle(Ink.secondary)
                    Text(MoneyFormatting.magnitudeString(line.money, locale: locale))
                        .font(Typeface.figure)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// What stands where the big figure would when there is none, such as "All settled up", as big as the figure and
/// pressed into the page like it.
struct SettledStatement: View {
    let words: String

    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = HeroAmount.baseSize

    var body: some View {
        Text(words)
            .font(Typeface.hero(size: min(size, HeroAmount.maxSize)))
            .minimumScaleFactor(0.5)
            .lineLimit(1)
            .letterpress()
    }
}

/// Someone money is owed to or by, for the strip under a balance.
struct BalanceParty: Identifiable, Equatable {
    var person: Person
    /// What they owe you (positive) or you owe them (negative), by currency.
    var amounts: [Money]

    var id: PersonID { person.id }
}

/// The strip under the big number on the Groups and Friends tabs: who the money is between, each as wide as what
/// is owed between you. Whoever owes you comes first, and the biggest leads on each side.
struct BalanceStrip: Equatable {
    let people: [PersonID]
    /// Nil when nothing is left to weigh, and everyone gets the same width.
    let weights: [Double]?

    /// `unitValues` is what one unit of each currency is worth in a common one, as in `NetPosition`.
    init(owedBy: [BalanceParty], owedTo: [BalanceParty], unitValues: [String: Double] = [:]) {
        let weigh = NetPosition.weigher(for: (owedBy + owedTo).flatMap(\.amounts), unitValues: unitValues)
        func sized(_ parties: [BalanceParty]) -> [(id: PersonID, size: Double)] {
            parties.map { (id: $0.id, size: $0.amounts.reduce(0) { $0 + weigh($1) }) }
                .enumerated()
                // the order they came in decides a tie, so the strip never reshuffles by itself
                .sorted { $0.element.size != $1.element.size ? $0.element.size > $1.element.size : $0.offset < $1.offset }
                .map(\.element)
        }
        let all = sized(owedBy) + sized(owedTo)
        let total = all.reduce(0) { $0 + $1.size }
        people = all.map(\.id)
        // nobody is too small to see, as on a group's strip
        weights = total > 0 ? all.map { max($0.size, total * PaidStrip.sliver) } : nil
    }
}

#if DEBUG
#Preview {
    BalanceStatement(
        main: .init(words: "You're owed", money: Money(minorUnits: 60_000, currencyCode: "EUR")),
        others: [.init(words: "You owe", money: Money(minorUnits: 1_500, currencyCode: "USD"))]
    )
    .padding()
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Ink.paper)
}
#endif
